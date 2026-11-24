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
  let ref = 0;
  let heartbeat = null;
  let retryMs = 1000;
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
    if (!socket || socket.readyState !== 1) return;
    ref += 1;
    socket.send(JSON.stringify({
      topic: topicName || topic,
      event,
      payload: payload || {},
      ref: String(ref),
      join_ref: '1',
    }));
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
      send('heartbeat', {});
    }, 25000);
  };

  function stopHeartbeat() {
    if (heartbeat) { clearInterval(heartbeat); heartbeat = null; }
  }

  const join = () => {
    joined = false;
    send('phx_join', {
      config: {
        broadcast: { self: false },
        presence: { key: '' },
        postgres_changes: WATCHED.map((t) => ({ event: '*', schema: 'public', table: t })),
      },
      access_token: accessToken(),
    });
  };

  const connect = () => {
    if (stopped || !OB.supabaseUrl || !OB.supabaseKey) return;
    if (typeof WebSocket === 'undefined') return;

    try {
      socket = new WebSocket(url());
    } catch (e) {
      return;
    }

    socket.onopen = () => {
      retryMs = 1000;
      join();
      startHeartbeat();
    };

    socket.onmessage = (m) => {
      let msg;
      try { msg = JSON.parse(String(m.data)); } catch (e) { return; }

      if (msg.event === 'phx_reply') {
        if (msg.payload && msg.payload.status === 'ok') {
          joined = true;
          /* أول ما ننضم، الشاشة ممكن تكون فاتتها أحداث وهي مش متصلة. */
          scheduleFlush('resync');
        }
        return;
      }

      if (msg.event === 'postgres_changes') {
        const rec = msg.payload && msg.payload.data;
        if (!rec || !rec.table) return;
        scheduleFlush(rec.table);
        return;
      }

      /* Supabase بيبلّغ عن مشكلة في الاشتراك كـsystem event. بنسجّلها بدل ما
         نتجاهلها: «الجدول مش في الـpublication» كانت هتبان كسكوت تام. */
      if (msg.event === 'system' && msg.payload && msg.payload.status === 'error') {
        OB.logError && OB.logError('E_REALTIME', 'realtime', topic, String(msg.payload.message || ''));
      }
    };

    socket.onclose = () => {
      joined = false;
      stopHeartbeat();
      if (stopped) return;
      /* إعادة اتصال بتراجع أسّي لحد ٣٠ ثانية. الواجهة بتفضل شغالة على آخر
         بيانات معروفة، و«تحديث» اليدوي بيفضل متاح. */
      setTimeout(connect, retryMs);
      retryMs = Math.min(retryMs * 2, 30000);
    };

    socket.onerror = () => { /* onclose بيتبعها دايمًا وبيعمل إعادة الاتصال */ };
  };

  const start = () => {
    stopped = false;
    connect();
  };

  const stop = () => {
    stopped = true;
    joined = false;
    stopHeartbeat();
    if (socket) { try { socket.close(); } catch (e) { /* already gone */ } }
    socket = null;
  };

  const isConnected = () => joined && !!socket && socket.readyState === 1;

  OB.realtime = { start, stop, isConnected, tables: WATCHED };

  /* التشغيل من هنا بدل ما نعتمد على ترتيب الـboot: الملف ده بيتحمّل بعد
     الراوتر، ولحظة التحميل دي إحنا عارفين هل فيه جلسة ولا لأ. الشاشة اللي
     بتظهر قبل الدخول مش بتفتح اتصال، والـreload بعد الدخول هو اللي بيشغّله. */
  if (OB.currentUser && OB.currentUser()) start();
})();
