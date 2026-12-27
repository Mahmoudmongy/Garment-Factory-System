/*
   سجل التعديلات
   ========================================================================== */
async function pageAudit() {
  loading();
  const PER_PAGE = 50;
  const st = window.__audit || (window.__audit = {
    from: '', to: '', table: '', actor: '', q: '', shown: PER_PAGE,
  });
  /* السجل نفسه بيتصفّح من السيرفر صفحة صفحة (تحت في drawList) — هنا
     بنجيب المستخدمين بس عشان قايمة «المستخدم» وأسماء اللي عملوا الحركات. */
  const users = await view('users');

  const userName = (id) => {
    const u = users.find((x) => x.id === id);
    return u ? (u.display_name || u.username) : 'النظام';
  };

  const ACTION_AR = {
    insert: 'إضافة', update: 'تعديل', delete: 'مسح',
    reverse: 'عكس', void: 'إلغاء', cut: 'قص', assign: 'تخصيص',
    receive: 'استلام', return: 'مرتجع', deactivate: 'إيقاف', activate: 'تشغيل',
    stop: 'إيقاف', restart: 'تشغيل',
    set_stages: 'ضبط المراحل', set_permission: 'ضبط صلاحية',
    set_default: 'تعيين افتراضي', assign_role: 'إسناد دور',
    revoke_role: 'سحب دور', post_salaries: 'ترحيل مرتبات',
  };
  const ACTION_CHIP = {
    insert: 'chip-done', update: 'chip-open', delete: 'chip-bad',
    deactivate: 'chip-bad', stop: 'chip-bad', purge: 'chip-bad', activate: 'chip-done', restart: 'chip-done',
  };

  /* The log carries entity_type, not table_name, and names the actor by user_id.
     Reading the columns that are not there left the screen blank. */
  const entityOf = (l) => l.entity_type || '';
  const whenOf = (l) => l.occurred_at;

  /* The dropdown is built from the schema, so it only ever offers names the log
     can actually contain. Empty log still shows the full list. */
  const tables = [...new Set([...(st.table ? [st.table] : []), ...Object.keys(TABLE_AR)])]
    .filter(Boolean).sort();

  const summary = (l) => {
    if (l.action === 'update' && l.old_values && l.new_values) {
      const changed = Object.keys(l.new_values).filter((k) =>
        JSON.stringify(l.new_values[k]) !== JSON.stringify(l.old_values[k]));
      return changed.length ? 'تغيير: ' + changed.slice(0, 4).join('، ') : '';
    }
    return '';
  };

  const matches = (l) => {
    if (st.table && entityOf(l) !== st.table) return false;
    if (st.actor && l.user_id !== st.actor) return false;
    const d = String(whenOf(l) || '').slice(0, 10);
    if (st.from && d < st.from) return false;
    if (st.to && d > st.to) return false;
    if (st.q) {
      const hay = [entityOf(l), tableAr(entityOf(l)), userName(l.user_id),
        l.action, ACTION_AR[l.action], l.reason || '', summary(l)]
        .join(' ').toLowerCase();
      if (!hay.includes(st.q.toLowerCase())) return false;
    }
    return true;
  };

  app.innerHTML = `
    ${pageHead('سجل التعديلات', 'مين عمل إيه وإمتى — الأسعار والأجور بتبان بس للي معاه صلاحيتها')}

    <section class="card">
      <div class="card-head"><h2>فلترة</h2></div>
      <div class="period-btns" role="group" aria-label="فترة سجل التعديلات">
        ${datePeriodButtons(window.__auditPeriod || '', false, st.from, st.to)}
        <button type="button" class="btn btn-sm btn-ghost" id="aClear">مسح الفلاتر</button>
      </div>
      <div class="period-dates">
        <label class="block"><span class="label">من</span>
          <input class="input date-in" id="aFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(st.from))}"></label>
        <label class="block"><span class="label">إلى</span>
          <input class="input date-in" id="aTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(st.to))}"></label>
      </div>
      <div class="audit-filters">
        <label class="block"><span class="label">النوع</span>
          <select class="input" id="aTable">
            <option value="">الكل</option>
            ${tables.map((t) => `<option value="${esc(t)}"${t === st.table ? ' selected' : ''}>${esc(tableAr(t))}</option>`).join('')}
          </select></label>
        <label class="block"><span class="label">المستخدم</span>
          <select class="input" id="aActor">
            <option value="">الكل</option>
            ${users.map((u) => `<option value="${esc(u.id)}"${u.id === st.actor ? ' selected' : ''}>${esc(u.display_name || u.username)}</option>`).join('')}
          </select></label>
        <label class="block"><span class="label">بحث</span>
          <input class="input" id="aQ" placeholder="بحث" value="${esc(st.q)}"></label>
      </div>
    </section>

    <section class="card">
      <div class="card-head"><h2>الحركات <span class="hint" id="aCount"></span></h2></div>
      <div id="aList"></div>
    </section>
    <div style="text-align:center;margin-top:12px" id="aMoreBox"></div>`;

  /* التصفح من السيرفر: النوع والمستخدم والفترة بيترجموا لفلاتر على
     الطلب نفسه (entity_type/user_id/occurred_at)، وكل «اعرض أكتر» بتجيب
     الصفحة الجاية بس — الجدول كله ما بيتنزلش تاني زي الأول. البحث النصي
     بيكمل محليًا على الصفوف المتجمعة لأنه بيقارن أسماء مترجمة. */
  const AUDIT_COLS = ['id', 'occurred_at', 'user_id', 'action', 'entity_type', 'old_values', 'new_values', 'reason'];
  const serverParams = () => ({
    entity_type: st.table || undefined,
    user_id: st.actor || undefined,
    occurred_at_gte: st.from ? st.from + 'T00:00:00' : undefined,
    occurred_at_lte: st.to ? st.to + 'T23:59:59.999' : undefined,
  });
  let fetched = [];
  let serverDone = false;
  let serverTotal = null;
  let drawRun = 0;
  const filteredFetched = () => fetched.filter(matches);

  const ensureRows = async (run) => {
    while (!serverDone && run === drawRun) {
      if (filteredFetched().length >= st.shown) break;
      const page = await OB.tablePage('audit_events', serverParams(), {
        select: AUDIT_COLS, order: 'occurred_at.desc,id.desc',
        allow: ['entity_type', 'user_id', 'occurred_at'],
        limit: PER_PAGE, offset: fetched.length, withTotal: serverTotal === null,
      });
      if (run !== drawRun) return;
      /* tablePage بيرجّع {rows,total} بس مع withTotal، وإلا مصفوفة صفوف
         مباشرة — الصفحات اللي بعد الأولى لازم تتقرا بالشكلين. */
      const pageRows = Array.isArray(page) ? page : (page.rows || []);
      fetched = fetched.concat(pageRows);
      if (!Array.isArray(page) && page.total !== null && page.total !== undefined) serverTotal = page.total;
      if (pageRows.length < PER_PAGE) serverDone = true;
    }
  };

  /* Drawing the list on its own is what stops the search box from being rebuilt
     under the caret on every keystroke — the filter box keeps focus and typing. */
  const drawList = async (reset) => {
    const run = ++drawRun;
    if (reset) { fetched = []; serverDone = false; serverTotal = null; }
    if (!fetched.length && !serverDone) {
      $('#aList').innerHTML = '<div class="empty">جاري التحميل…</div>';
    }
    try {
      await ensureRows(run);
    } catch (e) {
      if (run !== drawRun) return;
      $('#aList').innerHTML = '<div class="empty">تعذّر تحميل سجل التعديلات دلوقتي</div>';
      $('#aMoreBox').innerHTML = '';
      notifyErr(humanError(e));
      return;
    }
    if (run !== drawRun) return;

    const rows = filteredFetched();
    const page = rows.slice(0, st.shown);
    const exactTotal = !st.q && serverTotal !== null;
    const countLabel = exactTotal ? serverTotal : rows.length;
    $('#aCount').textContent = countLabel ? `(${num(countLabel)}${!exactTotal && !serverDone ? '+' : ''})` : '';
    $('#aList').innerHTML = page.length ? page.map((l) => `
      <div class="alog">
        <div class="alog-time hint mono">${esc(tsAr(whenOf(l)))}</div>
        <div><span class="chip ${ACTION_CHIP[l.action] || 'chip-idle'}">${esc(ACTION_AR[l.action] || l.action)}</span></div>
        <div class="alog-body">
          <div>${esc(tableAr(entityOf(l)))}</div>
          ${summary(l) ? `<div class="hint">— ${esc(summary(l))}</div>` : ''}
          ${l.reason ? `<div class="hint">السبب: ${esc(l.reason)}</div>` : ''}
        </div>
        <div class="hint alog-user">${esc(userName(l.user_id))}</div>
      </div>`).join('') : '<div class="empty">مفيش حركات مطابقة</div>';

    const rest = exactTotal ? serverTotal - page.length : rows.length - page.length;
    $('#aMoreBox').innerHTML = (rest > 0 || !serverDone)
      ? `<button class="btn btn-ghost" id="aMore">اعرض أكتر${rest > 0 ? ` (${num(rest)})` : ''}</button>` : '';
    if ($('#aMore')) $('#aMore').onclick = () => { st.shown += PER_PAGE; drawList(false); };
  };

  drawList(true);

  const clearPeriodSelection = () => {
    app.querySelectorAll('[data-range-kind]').forEach((b) => {
      b.classList.remove('btn-primary'); b.classList.add('btn-ghost'); b.setAttribute('aria-pressed', 'false');
    });
  };
  onDateRangeFilter('#aFrom', '#aTo', (from, to) => {
    window.__auditPeriod = ''; window.__auditOffset = 0; st.from = from; st.to = to;
    st.shown = PER_PAGE; clearPeriodSelection(); drawList(true);
  });
  app.querySelectorAll('[data-range-kind]').forEach((b) => {
    b.onclick = () => {
      const kind = b.dataset.rangeKind;
      window.__auditOffset = window.__auditPeriod === kind ? Number(window.__auditOffset || 0) + 1 : 0;
      window.__auditPeriod = kind;
      [st.from, st.to] = datePeriodRange(kind, window.__auditOffset);
      $('#aFrom').value = formatDmy(st.from);
      $('#aTo').value = formatDmy(st.to);
      clearPeriodSelection();
      b.classList.remove('btn-ghost'); b.classList.add('btn-primary'); b.setAttribute('aria-pressed', 'true');
      st.shown = PER_PAGE;
      drawList(true);
    };
  });
  $('#aClear').onclick = () => {
    window.__auditPeriod = ''; window.__auditOffset = 0;
    st.from = ''; st.to = ''; st.table = ''; st.actor = ''; st.q = ''; st.shown = PER_PAGE;
    $('#aFrom').value = ''; $('#aTo').value = '';
    $('#aTable').value = ''; $('#aActor').value = ''; $('#aQ').value = '';
    clearPeriodSelection();
    drawList(true);
  };
  $('#aTable').onchange = (e) => { st.table = e.target.value; st.shown = PER_PAGE; drawList(true); };
  $('#aActor').onchange = (e) => { st.actor = e.target.value; st.shown = PER_PAGE; drawList(true); };
  $('#aQ').oninput = (e) => {
    st.q = e.target.value.trim(); st.shown = PER_PAGE;
    clearTimeout(window.__auditQTimer);
    window.__auditQTimer = setTimeout(() => drawList(false), 250);
  };
}

/* ============================================================================
   سجل الأخطاء — مراجعة يومية
   ========================================================================== */
async function pageErrors() {
  const PER_PAGE = 50;
  app.innerHTML = `
    ${pageHead('سجل الأخطاء', 'الأخطاء البرمجية أو المهمة فقط — التسجيل نفسه بيمنع الباقي، والقديم في فلتر «الكل»')}
    <section class="card error-loading">
      <div class="error-loading-mark"><span class="spin"></span></div>
      <div><strong>جاري تحميل سجل الأخطاء</strong><div class="hint">بنجيب أحدث الأخطاء المسجلة…</div></div>
    </section>`;
  const st = window.__errors || (window.__errors = { show: 'software', q: '', shown: PER_PAGE, from: '', to: '', period: '', offset: 0 });

  /* الجدول بيتقرأ مباشرة (RLS بتقصرها على audit.view). لو الشاشة اتفتحت
     والجدول لسه مش متطبّق على السرفر، بنقولها بصراحة بدل شاشة فاضية. */
  let rows;
  try {
    rows = await table('app_errors');
  } catch (e) {
    app.innerHTML = pageHead('سجل الأخطاء', 'الأخطاء البرمجية أو المهمة فقط — التسجيل نفسه بيمنع الباقي، والقديم في فلتر «الكل»')
      + `<div class="card"><div class="empty">سجل الأخطاء لسه مش متفعّل على السرفر.
         محتاج ترحيل <b class="mono">0037_app_errors.sql</b> يتطبّق الأول.</div></div>`;
    return;
  }

  const today = todayISO();
  const isOpen = (r) => !r.resolved_at;
  const todayRows = rows.filter((r) => String(r.last_seen_at || '').slice(0, 10) === today);

  const CODE_AR = {
    E_DUPLICATE: 'مكرر', E_REQUIRED: 'خانة مطلوبة', E_INVALID: 'بيانات غلط',
    E_FORBIDDEN: 'بدون صلاحية', E_INSUFFICIENT_FUNDS: 'رصيد مش كفاية',
    E_INSUFFICIENT_STOCK: 'مخزون مش كفاية', E_NOT_FOUND: 'مش موجود',
    E_QUANTITY_MISMATCH: 'كميات مش متطابقة', E_UNKNOWN: 'خطأ غير معروف',
  };
  const codeAr = (c) => CODE_AR[c] || (ERRORS[c] ? ERRORS[c] : 'خطأ في النظام');

  /* شرح كل كود بالعربي: معناه إيه، وغالبًا سببه إيه، والمفروض يتعمل إيه.
     الكود لوحده (E_...) مبيقولش حاجة لحد غير المطوّر، والرسالة العامة
     «حصل خطأ ومتقدرناش نكمل» مبتفرّقش بين عطل حقيقي وضجيج شبكة عابر. */
  const CODE_EXPLAIN = {
    E_REALTIME_SOCKET: 'الاتصال الفوري (WebSocket) بين الجهاز والسرفر قطع ووصل محاولاته لحد تسجيله. غالبًا قطع نت مؤقت أو إعادة تشغيل سرفر، والتطبيق بيحاول يرجع لوحده. لو الاتصال رجع والخطأ ما تكررش، فده ضجيج شبكة مش عطل في النظام.',
    E_REALTIME: 'السرفر رفض قناة المزامنة الفورية أو قفلها. التطبيق بيقفل الاتصال وبيعاود المحاولة بوقت متزايد. التكرار المستمر معناه مشكلة في الاشتراك أو الصلاحيات على السرفر.',
    E_REALTIME_JOIN: 'الاتصال اتفتح لكن السرفر رفض انضمام التطبيق لقناة المزامنة الفورية (غير رفض الجلسة المنتهية). يستاهل متابعة لو تكرر، لأنه ممكن يخفي إعداد اشتراك ناقص على السرفر.',
    E_REALTIME_AUTH: 'تجديد جلسة الدخول قبل إعادة الاتصال الفوري فشل. غالبًا الجلسة انتهت أو النت قطع لحظتها؛ لو فضل الحال، المستخدم محتاج يسجل دخول من جديد.',
    E_UNKNOWN: 'حصل خطأ من غير كود معروف، فالتطبيق سجّل الرسالة العامة بس. ممكن يكون عابر (شبكة أو سرفر) أو خطأ تنفيذ في الشاشة المذكورة. لو تكرر على نفس الشاشة والعملية، السبب محتاج مراجعة في الكود ومش هيتصلح بالمسح.',
    E_SCHEMA_OUT_OF_DATE: 'التطبيق طلب جدول أو عرض مش موجود على السرفر — يعني نسخة قاعدة البيانات أقدم من التطبيق وترحيل ناقص. ده محتاج مسؤول نظام يطبّق الترحيل الناقص، ومش بيتصلح من الشاشة.',
    E_FUNCTION_UNREACHABLE: 'خدمة جانبية على السرفر (Edge Function) مش متاحة أو مش منشورة، فالمتصفح شافها كأن النت مقطوع. محتاج مسؤول نظام يراجع نشر الخدمة دي على السرفر.',
    E_UNKNOWN_VIEW: 'الشاشة مربوطة ببيانات (View) مش معرفة في التطبيق، فالقراءة وقفت فورًا. ده عطل ربط في الكود مش بيانات ناقصة.',
    E_UNKNOWN_TABLE: 'الشاشة طلبت جدول (Table) مش معرف في التطبيق، فالقراءة وقفت فورًا. ده عطل ربط في الكود مش بيانات ناقصة.',
    E_DUPLICATE: 'البيانات دي متسجلة قبل كده فعلًا. ده سلوك متوقع يمنع التكرار، ومش عطل — الشاشة بتعرضه للمستخدم كرسالة عادية.',
    E_REQUIRED: 'خانة مطلوبة سابها المستخدم فاضية. ده إدخال ناقص متوقع، ومش عطل — الشاشة بتنبه المستخدم يكملها.',
    E_INVALID: 'بيانات غير مقبولة (قيمة غلط أو خارج النطاق المسموح). غالبًا إدخال مستخدم، ولو تكرر على نفس الخانة يلزم مراجعة التحقق في الشاشة.',
    E_FORBIDDEN: 'المستخدم معندوش صلاحية للعملية دي. ده تطبيق مقصود للصلاحيات — الشاشة بتعرض رسالة واضحة، ولو المفروض العكس، الصلاحية نفسها محتاجة مراجعة من مسؤول النظام.',
    E_NOT_FOUND: 'العنصر المطلوب مش موجود (اتمسح أو اتلغى أو الرابط قديم). غالبًا نتيجة متوقعة لبحث أو باركود مش مسجل.',
    E_INSUFFICIENT_FUNDS: 'رصيد الحساب أو الخزنة مش كفاية لإتمام الحركة. السرفر منع الصرف لحماية الأرصدة — دي مشكلة رصيد حقيقي مش عطل برمجي.',
    E_INSUFFICIENT_STOCK: 'كمية المخزون المطلوبة أكبر من المتاح فعليًا. السرفر منع الحركة لحماية المخزون، والتصرف تشغيلي (مراجعة المخزون) مش برمجي.',
    E_QUANTITY_MISMATCH: 'الكميات المدخلة مش مطابقة للمطلوب أو للمتاح. غالبًا إدخال أو اختيار غلط، ولو تكرر بنفس الشكل على نفس الشاشة يستاهل مراجعة فنية.',
    E_QTY_MISMATCH: 'الكميات المدخلة مش مطابقة للمطلوب أو للمتاح. غالبًا إدخال أو اختيار غلط، ولو تكرر بنفس الشكل على نفس الشاشة يستاهل مراجعة فنية.',
  };
  const explainError = (r) => {
    if (CODE_EXPLAIN[r.code]) return CODE_EXPLAIN[r.code];
    if (ERRORS[r.code]) return `معناه: ${ERRORS[r.code]}. حصل في${r.screen ? ` شاشة «${r.screen}»` : ''}${r.operation ? ` أثناء عملية «${r.operation}»` : ''}. لو تكرر على نفس الشاشة راجعها الأول قبل ما تعلّمه «اتصلح».`;
    return 'كود خطأ التطبيق مش عارفه بالعربي لسه. الشاشة والعملية في الجدول بيقولوا فين حصل بالظبط؛ سيب الخطأ مفتوح وكلّم مسؤول النظام يضيف الكود ده للقايمة بدل ما تعلّمه «اتصلح» قبل ما السبب يبان.';
  };

  /* تصنيف الخطأ: الشاشة دي لعيوب البرمجيات، مش لكل حاجة اتسجلت.
     الأخطاء التشغيلية المتوقعة (رصيد، مخزون، تكرار، صلاحية) وضجيج الاتصال
     العابر مش عيوب كود — بتظهر بس في فلتر «الكل». القوايم هنا بتعكس نفس
     تقسيم المشروع: EXPECTED_OUTCOMES في db.js للأخطاء التشغيلية، وأكواد
     العيوب الصريحة (ربط وسكيما واشتراك) للأخطاء البرمجية. */
  const SOFTWARE_CODES = new Set([
    'E_UNKNOWN', 'E_SCHEMA_OUT_OF_DATE', 'E_FUNCTION_UNREACHABLE',
    'E_UNKNOWN_VIEW', 'E_UNKNOWN_TABLE', 'E_REALTIME', 'E_REALTIME_JOIN',
  ]);
  /* الـRealtime والجلسة: التسجيل نفسه بيحجبهم لعتبة (5 فشل متتالي/فشل تجديد)،
     فوصولهم للسجل يعني المشكلة بقت مهمة تستاهل الظهور هنا. */
  const IMPORTANT_CODES = new Set(['E_REALTIME_SOCKET', 'E_REALTIME_AUTH']);
  const OPERATIONAL_CODES = new Set([
    'E_NOT_FOUND', 'E_CODE_REQUIRED', 'E_REQUIRED', 'E_INVALID', 'E_FUTURE_DATE',
    'E_FORBIDDEN', 'E_NOT_IN_SYSTEM', 'E_DUPLICATE', 'E_CUSTOMER_EXISTS',
    'E_ALREADY_TAKEN', 'E_ALREADY_ASSIGNED', 'E_ALREADY_SUBMITTED',
    'E_ALREADY_REVERSED', 'E_ALREADY_REVERSAL', 'E_ALREADY_VOID',
    'E_OVER_DELIVERY', 'E_OVER_ISSUE', 'E_INSUFFICIENT_STOCK',
    'E_INSUFFICIENT_FUNDS', 'E_QTY_MISMATCH', 'E_QUANTITY_MISMATCH',
    'E_PASSWORD_SHORT', 'E_AMOUNT_NEGATIVE', 'E_PERIOD_TOO_LONG',
    'E_STAGE_NOT_YOUR_CRAFT', 'E_NOT_YOUR_WORK', 'E_PAY_BASIS_INVALID',
    'E_STAGE_DONE', 'E_STAGE_INCOMPLETE', 'E_RETURN_ALREADY_USED',
    'E_SALARY_HAS_NO_STAGE', 'E_HAS_OPEN_WORK', 'E_INVOICE_HAS_PAYMENTS',
    'E_ASSIGNMENT_OPEN_NOT_FOUND', 'E_IDEMPOTENCY_CONFLICT',
    'E_STAGE_NAME_REQUIRED', 'E_STAGE_DEP_UNKNOWN', 'E_STAGE_DEP_CYCLE',
    'E_STAGE_MULTI_FINAL', 'E_STAGES_REQUIRED', 'E_ORDER_REQUIRED',
    'E_REASON_REQUIRED', 'E_REJECT_REASON_REQUIRED', 'E_DESCRIPTION_REQUIRED',
    'E_WAREHOUSE_NOT_CONFIGURED', 'E_WAREHOUSE_KIND_MISMATCH',
  ]);
  /* نفس نمط الشبكة العابرة اللي db.js بيستبعده من التسجيل أصلًا. */
  const TRANSIENT_RE = /مفيش نت|السرفر مش راد|networkerror|failed to fetch|load failed|connection (?:lost|refused)|timed? ?out|websocket error/i;
  const errorKind = (r) => {
    if (SOFTWARE_CODES.has(r.code)) return 'software';
    if (IMPORTANT_CODES.has(r.code)) return 'important';
    if (TRANSIENT_RE.test(r.message_ar || '')) return 'transient';
    if (OPERATIONAL_CODES.has(r.code)) return 'operational';
    if (/^(?:42P01|42703|42883|PGRST205|PGRST202)$/.test(r.code || '')) return 'software';
    /* كود عمل مترجم ومعروف في التطبيق ومش في قوايم العيوب: نتيجة تشغيل. */
    if (ERRORS[r.code]) return 'operational';
    /* مش معروف في أي قايمة: يتعامل كعيب برمجي مشتبه لحد ما يثبت العكس. */
    return 'software';
  };
  const KIND_AR = { software: 'عيب برمجي', important: 'مهم (اتصال)', operational: 'تشغيلي متوقع', transient: 'اتصال عابر' };
  const KIND_CHIP = { software: 'chip-bad', important: 'chip-open', operational: 'chip-idle', transient: 'chip-idle' };

  const shown = rows
    .filter((r) => (st.show === 'software' ? isOpen(r) && ['software', 'important'].includes(errorKind(r))
      : st.show === 'open' ? isOpen(r) : st.show === 'today'
      ? String(r.last_seen_at || '').slice(0, 10) === today : true))
    .filter((r) => inRange(String(r.last_seen_at || '').slice(0, 10), st.from, st.to))
    .filter((r) => {
      if (!st.q) return true;
      return [r.code, codeAr(r.code), KIND_AR[errorKind(r)], explainError(r), r.screen, r.operation, r.message_ar]
        .join(' ').toLowerCase().includes(st.q.toLowerCase());
    })
    .sort((a, b) => String(b.last_seen_at).localeCompare(String(a.last_seen_at)));

  const page = shown.slice(0, st.shown);

  const row = (r) => `
    <tr>
      <td data-label="الخطأ">
        <div style="font-weight:600">${esc(codeAr(r.code))}</div>
        <div class="hint mono" style="font-size:11px">${esc(r.code)}</div>
        <div class="hint">${esc(explainError(r))}</div>
        <div style="margin-top:4px"><span class="chip ${KIND_CHIP[errorKind(r)]}">${esc(KIND_AR[errorKind(r)])}</span></div>
      </td>
      <td data-label="الشاشة">${r.screen ? `<span class="chip chip-open">${esc(r.screen)}</span>` : '—'}</td>
      <td data-label="العملية" class="mono" style="font-size:12px">${esc(r.operation || '—')}</td>
      <td data-label="المرات" style="text-align:center">
        <b>${Number(r.occurrences || 1)}</b>
      </td>
      <td data-label="آخر مرة" style="white-space:nowrap">${esc(whenAr(r.last_seen_at))}</td>
      <td data-label="أول مرة" style="white-space:nowrap">${esc(whenAr(r.first_seen_at))}</td>
      <td data-label="الإجراء">${isOpen(r)
        ? `<button class="btn btn-ghost btn-sm" data-resolve="${esc(r.id)}">تم الإصلاح</button>`
        : `<span class="chip chip-done">اتصلح</span>`}</td>
    </tr>`;

  app.innerHTML = `
    ${pageHead('سجل الأخطاء', 'الأخطاء البرمجية أو المهمة فقط — التسجيل نفسه بيمنع الباقي، والقديم في فلتر «الكل»')}

    <div class="kpis">
      <button type="button" class="kpi kpi-link" data-kpi-filter="today"><span class="kpi-lbl" style="display:block">أخطاء النهاردة</span>
        <span class="kpi-val" style="display:block">${todayRows.length}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi kpi-link" data-kpi-filter="today"><span class="kpi-lbl" style="display:block">مرات التكرار النهاردة</span>
        <span class="kpi-val" style="display:block">${todayRows.reduce((s, r) => s + Number(r.occurrences || 0), 0)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi kpi-link" data-kpi-filter="software"><span class="kpi-lbl" style="display:block">برمجية/مهمة مفتوحة</span>
        <span class="kpi-val" style="display:block">${rows.filter((r) => isOpen(r) && ['software', 'important'].includes(errorKind(r))).length}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
    </div>

    <div class="card">
      <div class="period-btns" role="group" aria-label="فترة سجل الأخطاء">
        ${datePeriodButtons(st.period || '', false, st.from, st.to)}
        <button class="btn btn-sm btn-ghost" id="eDateClear" type="button">مسح الفترة</button>
      </div>
      <div class="period-dates">
        <label><span class="label">من</span><input class="input date-in" id="eFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(st.from))}"></label>
        <label><span class="label">إلى</span><input class="input date-in" id="eTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(st.to))}"></label>
      </div>
      <div class="filters-grid">
        <div><label class="label" for="eShow">اعرض</label>
          <select id="eShow" class="input">
            <option value="software" ${st.show === 'software' ? 'selected' : ''}>برمجية أو مهمة مفتوحة</option>
            <option value="open" ${st.show === 'open' ? 'selected' : ''}>المفتوحة (كل الأنواع)</option>
            <option value="today" ${st.show === 'today' ? 'selected' : ''}>النهاردة</option>
            <option value="all" ${st.show === 'all' ? 'selected' : ''}>الكل</option>
          </select></div>
        <div><label class="label" for="eQ">بحث</label>
          <input id="eQ" class="input" placeholder="كود، شاشة، عملية…" value="${esc(st.q)}"></div>
      </div>

      ${page.length ? `
      <div class="tbl-wrap">
        <table class="tbl rtable">
          <thead><tr>
            <th>الخطأ</th><th>الشاشة</th><th>العملية</th><th>المرات</th>
            <th>آخر مرة</th><th>أول مرة</th><th></th>
          </tr></thead>
          <tbody>${page.map(row).join('')}</tbody>
        </table>
      </div>
      ${shown.length > page.length ? `<button class="btn btn-ghost" id="eMore">اعرض المزيد (${shown.length - page.length})</button>` : ''}
      ` : '<div class="empty">مفيش أخطاء في الفلتر ده — الحمد لله</div>'}
    </div>`;

  const applyErrorDates = (from, to) => {
    st.from = from || ''; st.to = to || ''; st.period = ''; st.shown = PER_PAGE; pageErrors();
  };
  onDateRangeFilter('#eFrom', '#eTo', applyErrorDates);
  app.querySelectorAll('[data-range-kind]').forEach((button) => {
    button.onclick = () => {
      const kind = button.dataset.rangeKind;
      st.offset = st.period === kind ? Number(st.offset || 0) + 1 : 0;
      st.period = kind;
      [st.from, st.to] = datePeriodRange(kind, st.offset);
      st.shown = PER_PAGE; pageErrors();
    };
  });
  $('#eDateClear').onclick = () => {
    st.from = ''; st.to = ''; st.period = ''; st.offset = 0; st.shown = PER_PAGE; pageErrors();
  };

    $('#eShow').onchange = (e) => { st.show = e.target.value; st.shown = PER_PAGE; pageErrors(); };
  /* الضغط على مربع مؤشر بيطبّق فلتر تفاصيله على طول. */
  app.querySelectorAll('[data-kpi-filter]').forEach((b) => {
    b.onclick = () => { st.show = b.dataset.kpiFilter; st.shown = PER_PAGE; pageErrors(); };
  });
  $('#eQ').oninput = (e) => { st.q = e.target.value.trim(); st.shown = PER_PAGE; pageErrors(); };
  if ($('#eMore')) $('#eMore').onclick = () => { st.shown += PER_PAGE; pageErrors(); };

  app.querySelectorAll('[data-resolve]').forEach((b) => {
    b.onclick = async () => {
      b.disabled = true;
      try {
        await rpc('rpc_resolve_app_error', { p_id: b.dataset.resolve });
        toast('اتعلّم إنه اتصلح', 'ok');
        pageErrors();
      } catch (e) {
        toast(humanError(e), 'err');
        b.disabled = false;
      }
    };
  });
}

/* ============================================================================

/* ============================================================================
   المحذوفات — سجل موحد للمستندات الملغاة والمحذوفة/الموقوفة.
   الحذف النهائي متاح فقط لأمر إنتاج ملغي بلا أي سجل تشغيلي أو مالي تابع.
   ========================================================================== */
async function pageDeleted() {
  loading();
  let events;
  try { events = await table('audit_events'); }
  catch (error) {
    app.innerHTML = pageHead('المحذوفات', 'المستندات الملغاة والسجلات المحذوفة')
      + `<div class="card"><div class="err">${esc(humanError(error))}</div></div>`;
    return;
  }

  const users = await view('users').catch(() => []);
  const userName = (id) => {
    const user = users.find((row) => row.id === id);
    return user ? (user.display_name || user.username) : 'النظام';
  };
  const dateFilter = window.__trashDateFilter || (window.__trashDateFilter = { from: '', to: '', period: '', offset: 0 });
  const archivedActions = new Set(['void', 'void_transfer', 'cancel', 'delete', 'deactivate', 'stop', 'reverse']);
  const latest = new Map();
  events.slice().sort((a, b) => String(a.occurred_at).localeCompare(String(b.occurred_at)))
    .forEach((event) => latest.set(event.entity_type + ':' + event.entity_id, event));
  const rows = [...latest.values()]
    .filter((event) => event.entity_id && archivedActions.has(event.action)
      && inRange(String(event.occurred_at || '').slice(0, 10), dateFilter.from, dateFilter.to))
    .sort((a, b) => String(b.occurred_at).localeCompare(String(a.occurred_at)));
  const canPurge = can('system.user.manage');
  const purgeable = (event) => canPurge && event.entity_type === 'production_orders'
    && event.action === 'cancel' && event.new_values?.status === 'cancelled';
  const actionLabel = (action) => ({
    void: 'مستند ملغي', cancel: 'أمر إنتاج ملغي', delete: 'محذوف',
    deactivate: 'موقوف', stop: 'متوقف', reverse: 'حركة معكوسة',
  }[action] || action);
  const codeOf = (event) => event.new_values?.code || event.old_values?.code
    || event.new_values?.name || event.old_values?.name || event.entity_id;
  const selectedIds = () => [...app.querySelectorAll('[data-trash-select]:checked')].map((box) => box.value);
  const selectedRows = () => rows.filter((event) => selectedIds().includes(String(event.id)) && purgeable(event));

  app.innerHTML = `
    ${pageHead('المحذوفات', 'سجل مركزي للمستندات الملغاة والعناصر المحذوفة أو الموقوفة')}
    <div class="notice notice-warn">
      الحذف النهائي متاح لمدير النظام فقط، ولأمر إنتاج ملغي لا يرتبط بأي تشغيل أو تسليم أو حركة مخزنية أو مالية.
      الدفعات والمستندات المالية تظل محفوظة في سجل التدقيق وكشف الحساب لضمان سلامة الأرصدة.
    </div>
    <div class="period-btns" role="group" aria-label="فترة المحذوفات">
      ${datePeriodButtons(dateFilter.period || '', false, dateFilter.from, dateFilter.to)}
      <button class="btn btn-sm btn-ghost" id="trashDateClear" type="button">مسح الفترة</button>
    </div>
    <div class="period-dates">
      <label><span class="label">من</span><input class="input date-in" id="trashFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateFilter.from))}"></label>
      <label><span class="label">إلى</span><input class="input date-in" id="trashTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateFilter.to))}"></label>
    </div>
    <section class="card">
      <div class="card-head">
        <h2>العناصر المؤرشفة <span class="hint" id="trashCount">(${num(rows.length)})</span></h2>
        <label class="inline-check"><input type="checkbox" id="trashSelectAll"> تحديد الكل القابل للحذف</label>
      </div>
      <div class="toolbar" style="justify-content:space-between;align-items:center">
        <span class="hint" id="trashSelectedCount">لم يتم تحديد عناصر</span>
        <button class="btn btn-danger" id="trashPurge" disabled>حذف نهائي للمحدد</button>
      </div>
      ${rows.length ? `<div class="tbl-wrap"><table class="rtable">
        <thead><tr><th>تحديد</th><th>المستند</th><th>النوع</th><th>التاريخ</th><th>السبب</th><th>بواسطة</th><th>الإجراء</th></tr></thead>
        <tbody>${rows.map((event) => `<tr>
          <td data-label="تحديد">${purgeable(event) ? `<input type="checkbox" data-trash-select value="${esc(event.id)}" aria-label="تحديد ${esc(codeOf(event))}">` : '<span class="hint">—</span>'}</td>
          <td data-label="المستند"><b>${esc(codeOf(event))}</b></td>
          <td data-label="النوع"><span class="chip chip-bad">${esc(actionLabel(event.action))}</span><div class="hint">${esc(tableAr(event.entity_type))}</div></td>
          <td data-label="التاريخ">${esc(tsAr(event.occurred_at))}</td>
          <td data-label="السبب">${esc(event.reason || '—')}</td>
          <td data-label="بواسطة">${esc(userName(event.user_id))}</td>
          <td data-label="الإجراء">${purgeable(event) ? '<span class="chip chip-open">قابل للحذف النهائي بعد الفحص</span>' : '<span class="hint">محفوظ لحماية السجل المالي والتشغيلي</span>'}</td>
        </tr>`).join('')}</tbody>
      </table></div>` : '<div class="empty">لا توجد عناصر محذوفة أو ملغاة.</div>'}
    </section>`;

  const applyTrashDates = (from, to) => {
    dateFilter.from = from || ''; dateFilter.to = to || ''; dateFilter.period = '';
    pageDeleted();
  };
  onDateRangeFilter('#trashFrom', '#trashTo', applyTrashDates);
  app.querySelectorAll('[data-range-kind]').forEach((button) => {
    button.onclick = () => {
      const kind = button.dataset.rangeKind;
      dateFilter.offset = dateFilter.period === kind ? Number(dateFilter.offset || 0) + 1 : 0;
      dateFilter.period = kind;
      [dateFilter.from, dateFilter.to] = datePeriodRange(kind, dateFilter.offset);
      pageDeleted();
    };
  });
  $('#trashDateClear').onclick = () => {
    dateFilter.from = ''; dateFilter.to = ''; dateFilter.period = ''; dateFilter.offset = 0;
    pageDeleted();
  };

  const refreshSelection = () => {
    const boxes = [...app.querySelectorAll('[data-trash-select]')];
    const selected = boxes.filter((box) => box.checked).length;
    $('#trashSelectedCount').textContent = selected ? `تم تحديد ${num(selected)} أمر قابل للحذف` : 'لم يتم تحديد عناصر';
    $('#trashPurge').disabled = selected === 0;
    $('#trashSelectAll').checked = boxes.length > 0 && selected === boxes.length;
    $('#trashSelectAll').indeterminate = selected > 0 && selected < boxes.length;
  };
  app.querySelectorAll('[data-trash-select]').forEach((box) => { box.onchange = refreshSelection; });
  $('#trashSelectAll').onchange = (event) => {
    app.querySelectorAll('[data-trash-select]').forEach((box) => { box.checked = event.target.checked; });
    refreshSelection();
  };
  $('#trashPurge').onclick = async () => {
    const selected = selectedRows();
    if (!selected.length) return;
    const reason = await confirmDialog({
      title: 'حذف نهائي',
      body: `سيتم حذف ${num(selected.length)} أمر إنتاج ملغي نهائيًا. لا يمكن التراجع عن العملية. أي أمر له شغل أو تسليم أو حركة مرتبطة سيرفضه الخادم تلقائيًا.`,
      confirmLabel: 'حذف نهائي', danger: true, reason: 'سبب الحذف النهائي',
    });
    if (!reason) return;
    const button = $('#trashPurge');
    button.disabled = true;
    let deleted = 0;
    const blocked = [];
    for (const event of selected) {
      try {
        await rpc('rpc_purge_cancelled_order', { p_id: event.entity_id, p_reason: reason });
        deleted += 1;
      } catch (error) {
        blocked.push(codeOf(event) + ': ' + humanError(error));
      }
    }
    if (deleted) notify(`تم الحذف النهائي لـ ${num(deleted)} أمر`);
    if (blocked.length) notifyErr(`تعذر حذف ${num(blocked.length)} عنصر حفاظًا على ارتباطاته. ${blocked.slice(0, 2).join(' — ')}`);
    pageDeleted();
  };
  refreshSelection();
}
