'use strict';

/* ============================================================================
   المزامنة الفورية — Supabase Realtime فوق WebSocket مباشرة

   التطبيق بيشتغل من غير أي مكتبة خارجية وبيتعمل caching كـPWA، فإضافة
   supabase-js من CDN كانت هتخلي التطبيق يعتمد على الشبكة عند أول تحميل
   وتبوّظ العمل أوفلاين. البروتوكول هنا هو نفس بروتوكول Phoenix اللي Supabase
   بيستخدمه، مكتوب في حدود اللي التطبيق محتاجه: اتصال، انضمام، نبض، إعادة اتصال.

   الأمان مش هنا: القاعدة بتقيّم RLS لكل صف قبل ما تبعت الحدث. الفلترة في
   الجافاسكريبت (SHOWN) بتقلل الشغل على الشاشة بس — مش هي اللي بتمنع حد من
   رؤية حاجة. لو الاتنين اتعارضوا، القاعدة هي اللي تكسب.
   ========================================================================== */

(() => {
  const OB = window.OB;
  if (!OB) return;

  /* The floor subscribes to floor_signals only. The money-bearing tables
     (work_assignments, work_receipts) are gated on production.order.view, which
     a worker does not hold — subscribing to them would deliver nothing to the
     very person the queue exists for. floor_signals carries no amounts, so the
     payload is identical for every subscriber, and the re-read that follows is
     rpc_my_work, which decides per caller what may be seen. */
  const WATCHED = ['floor_signals'];

  let socket = null;
  let connecting = false;
  let ref = 0;
  let heartbeat = null;
  let reconnectTimer = null;
  let joinRef = null;
  let retryMs = 1000;
  let socketFailures = 0;
  let lastSocketErrorLoggedAt = 0;
  let lastJoinErrorLoggedAt = 0;
  let stopped = false;
  let joined = false;
  const topic = 'realtime:ob';

  /* كل حدث بيتحوّل لتحديث واحد مجمّع: عشر استلامات في ثانية واحدة مايستاهلوش
     عشر إعادات رسم. */
  let flushTimer = null;
  const pending = new Set();

  const scheduleFlush = (table) => {
    pending.add(table);
    if (flushTimer) return;
    flushTimer = setTimeout(() => {
      flushTimer = null;
      const tables = Array.from(pending);
      pending.clear();
      OB.onRealtime && OB.onRealtime(tables);
    }, 250);
  };

  const send = (event, payload, topicName) => {
    if (!socket || socket.readyState !== 1) return null;
    ref += 1;
    const sentRef = String(ref);
    socket.send(JSON.stringify({
      topic: topicName || topic,
      event,
      payload: payload || {},
      ref: sentRef,
      join_ref: joinRef || '1',
    }));
    return sentRef;
  };

  const url = () => {
    const base = String(OB.supabaseUrl || '').replace(/^https/, 'wss').replace(/\/$/, '');
    return base + '/realtime/v1/websocket?apikey=' + encodeURIComponent(OB.supabaseKey) + '&vsn=1.0.0';
  };

  /* التوكن هو توكن المستخدم نفسه، مش الـanon key: ده اللي بيخلي RLS تشوف
     مين اللي اشترك، وبناء عليه تقرر تبعتله الحدث ولا لأ. */
  const accessToken = () => {
    const s = OB.session && OB.session();
    return (s && s.access_token) || OB.supabaseKey;
  };

  const startHeartbeat = () => {
    stopHeartbeat();
    heartbeat = setInterval(() => {
      if (!socket || socket.readyState !== 1) return;
      const before = accessToken();
      Promise.resolve(OB.refreshIfNeeded ? OB.refreshIfNeeded() : null).then(() => {
        if (!socket || socket.readyState !== 1) return;
        const token = accessToken();
        if (token !== before) send('access_token', { access_token: token });
        send('heartbeat', {});
      }).catch(() => { try { socket && socket.close(); } catch (_) {} });
    }, 25000);
  };

  function stopHeartbeat() {
    if (heartbeat) { clearInterval(heartbeat); heartbeat = null; }
  }

  const join = () => {
    joined = false;
    joinRef = send('phx_join', {
      config: {
        broadcast: { self: false },
        presence: { key: '' },
        postgres_changes: WATCHED.map((t) => ({ event: '*', schema: 'public', table: t })),
      },
      access_token: accessToken(),
    });
  };

  const scheduleReconnect = () => {
    if (stopped || reconnectTimer) return;
    const delay = retryMs;
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      connect();
    }, delay);
    retryMs = Math.min(retryMs * 2, 30000);
  };

  /* رسالة الخطأ بتيجي من Phoenix في أشكال مختلفة: نص، أو {reason}, أو
     {reason: {reason: ...}}. String() على الكائن بيرجّع [object Object]،
     وده اللي كان بيتسجل في سجل الأخطاء بدل السبب الحقيقي. */
  const describe = (payload) => {
    const pick = (v) => {
      if (v == null) return '';
      if (typeof v === 'string') return v;
      if (typeof v === 'object') return v.reason || v.message || JSON.stringify(v);
      return String(v);
    };
    return pick(payload && (payload.response || payload.message || payload.reason)) || '';
  };

  /* التوكن المنتهي أو المرفوض مش عطل في النظام: الجلسة بتتجدد والاتصال
     بيرجع لوحده. لو سجّلناه كخطأ، سجل الأخطاء بيتملى بضجيج الشبكة بدل
     الأعطال الحقيقية. بنفرّق بالنص اللي بيرجّعه السرفر. */
  const isAuthRejection = (text) => /token|jwt|expired|unauthori[sz]ed|auth/i.test(text);

  /* قطع الشبكة العابر شائع على الموبايل. لا نملأ سجل الأخطاء بكل onerror؛
     نسجل فقط بعد خمس محاولات متتالية فاشلة، وبحد أقصى مرة كل 15 دقيقة. */
  const noteSocketFailure = (message) => {
    socketFailures += 1;
    const now = Date.now();
    if (socketFailures < 5 || now - lastSocketErrorLoggedAt < 15 * 60 * 1000) return;
    lastSocketErrorLoggedAt = now;
    OB.logError && OB.logError('E_REALTIME_SOCKET', 'realtime', topic,
      `فشل اتصال Realtime بعد ${socketFailures} محاولات متتالية: ${message || 'websocket error'}`);
  };

  const connect = async () => {
    if (stopped || connecting || !OB.supabaseUrl || !OB.supabaseKey) return;
    if (OB.currentUser && !OB.currentUser()) return;
    if (typeof WebSocket === 'undefined') return;
    if (socket && (socket.readyState === 0 || socket.readyState === 1)) return;
    connecting = true;
    try { if (OB.refreshIfNeeded) await OB.refreshIfNeeded(); }
    catch (e) {
      connecting = false;
      OB.logError && OB.logError('E_REALTIME_AUTH', 'realtime', topic, String(e.message || e));
      scheduleReconnect();
      return;
    }
    connecting = false;
    if (stopped || (socket && (socket.readyState === 0 || socket.readyState === 1))) return;
    let current;
    try { current = new WebSocket(url()); }
    catch (e) {
      noteSocketFailure(String(e.message || e));
      scheduleReconnect();
      return;
    }
    socket = current;

    current.onopen = () => {
      if (socket !== current || stopped) { try { current.close(); } catch (e) {} return; }
      join();
      startHeartbeat();
    };

    current.onmessage = (m) => {
      if (socket !== current || stopped) return;
      let msg;
      try { msg = JSON.parse(String(m.data)); } catch (e) { return; }

      if (msg.event === 'phx_reply') {
        const status = msg.payload && msg.payload.status;
        if (status === 'ok' && String(msg.ref) === String(joinRef)) {
          joined = true;
          socketFailures = 0;
          retryMs = 1000;
          /* أول ما ننضم، الشاشة ممكن تكون فاتتها أحداث وهي مش متصلة. */
          scheduleFlush('resync');
        } else if (status === 'error') {
          joined = false;
          const reason = describe(msg.payload) || 'subscription reply failed';
          if (isAuthRejection(reason)) {
            /* جلسة منتهية: التجديد بيحصل في connect()، فالخطأ مش عطل. */
            if (OB.refreshIfNeeded) Promise.resolve(OB.refreshIfNeeded(true)).catch(() => {});
          } else {
            const now = Date.now();
            if (now - lastJoinErrorLoggedAt >= 15 * 60 * 1000) {
              lastJoinErrorLoggedAt = now;
              OB.logError && OB.logError('E_REALTIME_JOIN', 'realtime', topic, reason);
            }
          }
          try { current.close(); } catch (e) {}
        }
        return;
      }

      if (msg.event === 'postgres_changes') {
        if (!joined) return;
        const rec = msg.payload && msg.payload.data;
        if (!rec || !rec.table) return;
        scheduleFlush(rec.table);
        return;
      }

      /* A publication/RLS/join failure must not leave an open but dead socket
         that looks healthy. Close it so the bounded backoff can retry. */
      if ((msg.event === 'system' && msg.payload && msg.payload.status === 'error')
          || msg.event === 'phx_error' || msg.event === 'phx_close') {
        joined = false;
        const reason = describe(msg.payload) || msg.event;
        if (isAuthRejection(reason)) {
          if (OB.refreshIfNeeded) Promise.resolve(OB.refreshIfNeeded(true)).catch(() => {});
        } else {
          OB.logError && OB.logError('E_REALTIME', 'realtime', topic, reason);
        }
        try { current.close(); } catch (e) {}
      }
    };

    current.onclose = () => {
      if (socket !== current) return;
      socket = null;
      joined = false;
      joinRef = null;
      stopHeartbeat();
      if (stopped) return;
      /* Retry grows to 30s and resets only after the channel really joins. */
      scheduleReconnect();
    };

    current.onerror = () => {
      if (socket !== current) return;
      /* المتصفح بينادي onerror كمان على قطع عادي (السرفر بيعيد التشغيل،
         الشبكة بتتبدل من واي فاي لداتا، التاب رجع للخلفية). اللي بيهمنا
         فعلاً هو الفشل والجهاز متصل: onclose هيعيد المحاولة في كل الحالات،
         فمن غير الشرط ده سجل الأخطاء بيتملى بضجيج الشبكة. */
      if (stopped || (typeof navigator !== 'undefined' && navigator.onLine === false)) {
        try { current.close(); } catch (e) {}
        return;
      }
      noteSocketFailure('websocket error');
      try { current.close(); } catch (e) {}
    };
  };

  const start = () => {
    if (socket && (socket.readyState === 0 || socket.readyState === 1)) return;
    stopped = false;
    connect();
  };

  const stop = () => {
    stopped = true;
    joined = false;
    joinRef = null;
    if (reconnectTimer) { clearTimeout(reconnectTimer); reconnectTimer = null; }
    stopHeartbeat();
    if (flushTimer) { clearTimeout(flushTimer); flushTimer = null; }
    pending.clear();
    const current = socket;
    socket = null;
    if (current) { try { current.close(); } catch (e) { /* already gone */ } }
  };

  const isConnected = () => joined && !!socket && socket.readyState === 1;

  OB.realtime = { start, stop, isConnected, tables: WATCHED };

  /* التشغيل من هنا بدل ما نعتمد على ترتيب الـboot: الملف ده بيتحمّل بعد
     الراوتر، ولحظة التحميل دي إحنا عارفين هل فيه جلسة ولا لأ. الشاشة اللي
     بتظهر قبل الدخول مش بتفتح اتصال، والـreload بعد الدخول هو اللي بيشغّله. */
  if (OB.currentUser && OB.currentUser()) start();
})();
