'use strict';

/* Supabase REST/RPC adapter; protected reads use the signed-in JWT and RLS. */

/* ملف واحد بيصدّر window.OB بس — عشان app.js ما يتعارضش معاه في الأسماء. */
(() => {
  const SUPABASE_URL = window.OB_SUPABASE_URL || '';
  const SUPABASE_KEY = window.OB_SUPABASE_KEY || '';

  if (!window.OB_LOCAL && (!SUPABASE_URL || !SUPABASE_KEY)) {
    document.body.innerHTML =
      '<div style="padding:24px;font-family:Times New Roman,Times,serif">إعدادات الاتصال ناقصة (OB_SUPABASE_URL / OB_SUPABASE_KEY).</div>';
    throw new Error('E_NO_CONFIG');
  }

  /* الجلسة: بنحفظ التوكن في localStorage عشان الدخول يفضل بعد إعادة التحميل. */
  const SESSION_KEY = 'ob.session';
  let SESSION = null;
  try { SESSION = JSON.parse(localStorage.getItem(SESSION_KEY) || 'null'); } catch (e) { SESSION = null; }

  const saveSession = (s) => {
    SESSION = s;
    try {
      if (s) localStorage.setItem(SESSION_KEY, JSON.stringify(s));
      else localStorage.removeItem(SESSION_KEY);
    } catch (e) { /* التخزين ممكن يكون مقفول — الجلسة تفضل في الذاكرة */ }
  };

  const accessToken = () => (SESSION && SESSION.access_token) || SUPABASE_KEY;

  let refreshPromise = null;
  const refreshIfNeeded = async (force = false, rejected = null) => {
    if (!SESSION || !SESSION.refresh_token) return;
    if (rejected && SESSION.access_token !== rejected) return;
    if (!force && SESSION.expires_at && Date.now() < SESSION.expires_at - 60000) return;
    if (refreshPromise) return refreshPromise;
    refreshPromise = (async () => {
      try {
        let stored;
        try { stored = JSON.parse(localStorage.getItem(SESSION_KEY) || 'null'); } catch (_) {}
        if (stored && stored.refresh_token && stored.refresh_token !== SESSION.refresh_token) {
          saveSession(stored);
          if (!force && stored.expires_at && Date.now() < stored.expires_at - 60000) return;
          if (rejected && stored.access_token !== rejected) return;
        }
        const response = await fetch(SUPABASE_URL + '/auth/v1/token?grant_type=refresh_token', {
          method: 'POST', headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
          body: JSON.stringify({ refresh_token: SESSION.refresh_token }),
        });
        const body = await response.json().catch(() => ({}));
        if (!response.ok || !body.access_token || !body.refresh_token) {
          const error = new Error('E_NO_SESSION'); error.status = response.status || 401; throw error;
        }
        saveSession({ access_token: body.access_token, refresh_token: body.refresh_token,
          user: body.user || SESSION.user, expires_at: Date.now() + (body.expires_in || 3600) * 1000 });
      } catch (error) {
        if (error && (error.status === 400 || error.status === 401 || error.message === 'E_NO_SESSION')) {
          saveSession(null);
          window.dispatchEvent(new CustomEvent('ob:session-expired'));
          const expired = new Error('E_NO_SESSION'); expired.status = 401; throw expired;
        }
        throw error;
      }
    })().finally(() => { refreshPromise = null; });
    return refreshPromise;
  };
  const authenticatedFetch = async (url, init, retryAuth = true) => {
    await refreshIfNeeded();
    const send = () => fetch(url, { ...init, headers: Object.assign({}, init && init.headers || {},
      { Authorization: 'Bearer ' + accessToken() }) });
    let response = await send();
    if (response.status === 401 && retryAuth && SESSION) {
      const rejected = SESSION.access_token;
      await refreshIfNeeded(true, rejected);
      if (SESSION && SESSION.access_token !== rejected) response = await send();
    }
    return response;
  };
  const rest = (path, opts) => {
    const o = opts || {};
    return authenticatedFetch(SUPABASE_URL + '/rest/v1/' + path, {
      method: o.method || 'GET',
      headers: Object.assign({ apikey: SUPABASE_KEY, 'Content-Type': 'application/json' }, o.headers || {}),
      body: o.body,
    });
  };

    const unwrap = async (res) => {
    const text = await res.text();
    let body = null;
    if (text) { try { body = JSON.parse(text); } catch (e) { body = text; } }
    if (!res.ok) {
      /* الرسالة الخام بتتسجّل هنا: المستخدم بيشوف عربي، واللي بيصلّح بيشوف
         نص الخطأ الحقيقي. من غير السطر ده بيبقى مستحيل نعرف إيه اللي حصل. */
      console.error('[OB]', res.status, text);
      /* fn_raise puts the stable code in the raise's DETAIL (→ `details`), and
         PostgREST reports the SQLSTATE in `code`. Checking `details` first is
         what makes the E_ code reach ERRORS — reading only `error` left every
         Arabic translation in 00-core.js unreachable. */
      const apiError = (body && (body.details || body.error)) || '';
      if (typeof apiError === 'string' && /^E_[A-Z_]+(?:[|\s]|$)/.test(apiError)) {
        const err = new Error(apiError);
        err.status = res.status;
        err.code = apiError.split(/[|\s]/)[0];
        throw err;
      }
      /* 404 على مسار rest/v1 معناه الجدول أو الـview مش موجود في القاعدة —
         الهجرة ماتطبقتش. الرسالة الخام «relation does not exist» إنجليزي
         ومش بتقول للمستخدم يعمل إيه، والدرس من 0074 إن الـview الناقصة
         بتوقف الشاشة من غير ما حد ياخد باله. */
      if (res.status === 404 && /PGRST205|42P01|does not exist/i.test(text)) {
        const err = new Error('E_SCHEMA_OUT_OF_DATE|' + (body && body.message ? body.message : text));
        err.status = res.status;
        err.code = 'E_SCHEMA_OUT_OF_DATE';
        throw err;
      }
      const msg = (body && (body.message || body.error_description || body.hint || body.error)) || ('HTTP ' + res.status);
      const err = new Error(body && body.code ? body.code + '|' + msg : msg);
      err.status = res.status;
      err.code = body && body.code;
      throw err;
    }
    return body;
  };

  /* ---------------------------------------------------------- سجل الأخطاء */
  /* كل خطأ بيتسجّل على السرفر أول ما يحصل، عشان المالك يراجعه كل يوم بدل ما
     المستخدمين يقولوا «ظهر خطأ» وخلاص. التسجيل نفسه ما بيرميش خطأ أبداً:
     لو فشل، العملية اللي المستخدم بيعملها تكمّل عادي. */
  let logQueue = [], logTimer = null;
  const loggedRecently = new Map();

  /* سجل الأخطاء ده للمالك يراجعه ويصلّح. الأكواد اللي تحت مش أعطال: دي
     نتائج متوقعة (باركود مش موجود، صلاحية مش كفاية، كمية أكبر من المتاح)
     والشاشة بتعرضها للمستخدم كرسالة عادية. تسجيلها كان بيغرق العطل الحقيقي
     في ضجيج، فبقى العطل الوحيد اللي في السجل مش باين. */
  const EXPECTED_OUTCOMES = new Set([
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
  /* بوابة التسجيل: البرمجية والمهمة بس. */
  const SOFTWARE_CODES = new Set(['E_UNKNOWN', 'E_SCHEMA_OUT_OF_DATE',
    'E_FUNCTION_UNREACHABLE', 'E_UNKNOWN_VIEW', 'E_UNKNOWN_TABLE',
    'E_REALTIME', 'E_REALTIME_JOIN']);
  const DATA_CODES = new Set(['23502', '23503', '23505', '22P02', '22003']);
  const SCHEMA_CODE_RE = /^(?:42P01|42703|42883|42501|PGRST205|PGRST202)$/;

  const flushErrors = async () => {
    const batch = logQueue; logQueue = []; logTimer = null;
    if (!batch.length || !SESSION) return;
    try {
      await refreshIfNeeded();
      const unique = new Map(batch.map((e) => [[e.p_code, e.p_screen, e.p_operation].join('|'), e]));
      for (const item of unique.values()) {
        const response = await authenticatedFetch(SUPABASE_URL + '/rest/v1/rpc/rpc_log_app_error', {
          method: 'POST', headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
          body: JSON.stringify(item),
        });
        if (!response.ok) break;
      }
    } catch (_) {}
  };
  const logError = (code, screen, operation, messageAr) => {
    if (!SESSION) return;
    const item = {
      p_code: String(code || 'E_UNKNOWN'), p_screen: screen ? String(screen) : null,
      p_operation: operation ? String(operation) : null, p_message_ar: messageAr ? String(messageAr) : null,
    };
    const transientNetwork = item.p_code === 'E_UNKNOWN'
      && /مفيش نت|السرفر مش راد|networkerror|failed to fetch|load failed|connection (?:lost|refused)|timed? ?out/i.test(item.p_message_ar || '');
    /* انقطاع الإنترنت المؤقت يظهر للمستخدم كتنبية قابل لإعادة المحاولة؛
       لا نخلطه بعطل في منطق التطبيق داخل سجل الأخطاء. */
    const errorCode = item.p_code;
    const words = (typeof ERRORS !== 'undefined' && ERRORS) || {};
    const software = SOFTWARE_CODES.has(errorCode) || SCHEMA_CODE_RE.test(errorCode);
    /* كود مترجم معروف أو تشغيلي متوقع: رسالة عادية مش عيب، فما يتسجلش. */
    const operational = EXPECTED_OUTCOMES.has(errorCode) || DATA_CODES.has(errorCode)
      || (!software && !!words[errorCode]);
    if (operational || transientNetwork) return;
    const key = [item.p_code, item.p_screen, item.p_operation].join('|'), now = Date.now();
    if (now - (loggedRecently.get(key) || 0) < 30000) return;
    loggedRecently.set(key, now);
    if (loggedRecently.size > 200) loggedRecently.clear();
    logQueue.push(item);
    if (!logTimer) logTimer = setTimeout(flushErrors, 1000);
  };

  /* ---------------------------------------------------------------- قراءة */
  /* اسم العرض اللي الواجهة بتطلبه -> اسمه الحقيقي في القاعدة.
     الأعمدة القديمة (piece_price / model_name …) موجودة كأسماء بديلة في نفس
     العرض، فالشاشات ما اتغيّرتش. */
  const VIEWS = {
    orders: 'v_ui_orders',
    order_stages: 'v_ui_order_stages',
    bundles: 'v_ui_bundles',
    bundle_queue: 'v_ui_bundle_queue',
    workers: 'v_ui_workers',
    customers: 'v_ui_customers',
    fabric: 'v_ui_fabric',
    accounts: 'v_ui_accounts',
    costing: 'v_ui_costing',
    stock: 'v_ui_stock',
    stock_by_warehouse: 'v_ui_stock_by_warehouse',
    purchase_returns: 'v_ui_purchase_returns',
    stock_adjustments: 'v_ui_stock_adjustments',
    machines: 'v_machine_summary',
    assignments: 'v_ui_assignments',
    expenses: 'v_ui_expenses',
    cash: 'v_ui_cash',
    stock_moves: 'v_ui_stock_moves',
    fabric_moves: 'v_ui_fabric_moves',
    returns: 'v_ui_customer_returns',
    delivery_ready: 'v_ui_delivery_ready',
    payments: 'v_ui_payments',
    users: 'v_ui_users',
    timeline: 'v_order_timeline',
    customer_accounts: 'v_customer_balances',
    customer_deliveries: 'v_ui_customer_deliveries',
    invoice_status: 'v_ui_invoice_status',
    invoices: 'v_ui_invoices',
    maintenance: 'v_ui_machine_maintenance',
    template_stages: 'v_ui_template_stages',
    suppliers: 'v_ui_suppliers',
    supplier_balances: 'v_supplier_balances',
    label_settings: 'label_settings',
    cut_orders: 'v_ui_cut_orders',
    worker_receipts: 'v_ui_worker_receipts',
    work_submissions: 'v_ui_work_submissions',
  };

  /* الجداول المسموح بقراءتها مباشرة. أي كتابة بتمر عبر RPC. */
  const TABLES = new Set([
    'work_assignments', 'work_receipts', 'work_receipt_rejects', 'deliveries', 'delivery_lines',
    'bundles', 'production_order_stages', 'workflow_templates',
    'workflow_template_stages', 'items', 'warehouses', 'inventory_transactions',
    'machines', 'machine_maintenance', 'audit_events', 'expenses',
    'expense_categories', 'financial_transactions', 'financial_accounts',
    'employees', 'employee_pay_terms', 'employee_absences', 'profiles', 'roles', 'permissions', 'role_permissions',
    'user_roles', 'user_permissions', 'invoices', 'invoice_lines',
    'credit_notes', 'customer_payments', 'payment_allocations',
    'purchases', 'purchase_lines', 'worker_payments', 'customers',
    'suppliers', 'supplier_payments',
    'production_orders', 'fabric_movements', 'fabric_movement_lines',
    'reject_reasons', 'rpc_idempotency', 'app_errors', 'brand_settings',
  ]);

  const FILTER_COLS = new Set([
    'id', 'order_id', 'customer_id', 'bundle_id', 'employee_id', 'template_id',
    'delivery_id', 'machine_id', 'item_id', 'warehouse_id', 'code', 'supplier_id',
    'assignment_id', 'stage_code', 'production_order_id',
    'invoice_id', 'payment_id', 'purchase_invoice_id', 'absence_date',
  ]);

  /* الفلاتر المسموحة بس، وبصيغة PostgREST (eq.). لاحقة _gte/_lte/_gt/_lt
     على عمود مسموح بتعمل فلتر مجال من السيرفر بدل سحب الجدول كله وفلترته
     في المتصفح (زي فترة سجل التعديلات). */
  const buildFilters = (params, allow) => {
    const out = [];
    Object.entries(params || {}).forEach(([k, v]) => {
      if (v === undefined || v === null || v === '') return;
      if (allow.has(k)) {
        out.push(encodeURIComponent(k) + '=eq.' + encodeURIComponent(v));
        return;
      }
      const range = String(k).match(/^(.+)_(gte|lte|gt|lt)$/);
      if (range && allow.has(range[1])) {
        out.push(encodeURIComponent(range[1]) + '=' + range[2] + '.' + encodeURIComponent(v));
      }
    });
    return out;
  };

  /* زوائد استعلام محقّقة: أعمدة (select) وترتيب (order) من السيرفر بدل
     جلب كل الأعمدة وترتيبها محليًا. أي قيمة مش مطابقة للنقش بتتسقّط خالص
     بدل ما تتحقن في الـURL. */
  const buildSelect = (select) => {
    const cols = (Array.isArray(select) ? select : String(select || '').split(','))
      .map((c) => String(c || '').trim())
      .filter((c) => /^[A-Za-z_][A-Za-z0-9_]*$/.test(c));
    return cols.length ? 'select=' + encodeURIComponent(cols.join(',')) : null;
  };
  const buildOrder = (order) => {
    const text = String(order || '').trim();
    return /^[\w]+(\.(asc|desc))?(,[\w]+(\.(asc|desc))?)*$/.test(text)
      ? 'order=' + encodeURIComponent(text) : null;
  };
  const buildExtras = (params) => {
    const out = [];
    const sel = buildSelect(params && params.select);
    if (sel) out.push(sel);
    const ord = buildOrder(params && params.order);
    if (ord) out.push(ord);
    return out;
  };

  /* Short in-memory read cache; all writes invalidate it. */
  const CACHE_TTL_MS = 5000;
  const cache = new Map();
  let cacheGen = 0;

  /* Legacy list reads are capped; cursor pages handle larger lists. */
  const VIEW_LIMIT = 2000;
  const TABLE_LIMIT = 2000;
  let truncated = null;

  const noteTruncation = (kind, name) => {
    if (!truncated) {
      truncated = { kind, name };
      window.dispatchEvent(new CustomEvent('ob:truncated', { detail: truncated }));
    }
  };

  const cacheKey = (kind, name, params) =>
    kind + '|' + name + '|' + JSON.stringify(params || {});

  const cacheGet = (key) => {
    const hit = cache.get(key);
    if (!hit) return null;
    if (hit.gen !== cacheGen || Date.now() > hit.exp) { cache.delete(key); return null; }
    return hit.value;
  };

  const cachePut = (key, value, generation = cacheGen) => {
    if (generation !== cacheGen) return;
    /* إخلاء أقدم مدخل واحد بدل مسح الكاش كله — المسح الكلي كان بينزّل
       كل العروض تاني لمجرد إن عدد المدخلات عدّى الستين. */
    if (cache.size > 60) cache.delete(cache.keys().next().value);
    cache.set(key, { value, exp: Date.now() + CACHE_TTL_MS, gen: generation });
  };
  const inflight = new Map();
  const readThrough = (key, loader) => {
    const cached = cacheGet(key);
    if (cached !== null) return Promise.resolve(cached);
    if (inflight.has(key)) return inflight.get(key);
    const generation = cacheGen;
    const pending = Promise.resolve().then(loader).then((value) => {
      cachePut(key, value, generation);
      return value;
    }).finally(() => {
      if (inflight.get(key) === pending) inflight.delete(key);
    });
    inflight.set(key, pending);
    return pending;
  };

  /* أي كتابة بتبطل كل القراءات — أضمن من تتبع أي view اتأثر. */
  const invalidate = () => { cacheGen += 1; cache.clear(); inflight.clear(); };

  /* الكتابة من تاب أو جهاز تاني مش بتمر من هنا، فالكاش ما بيعرفش عنها.
     الرجوع للتاب أو إعادة التركيز على النافذة هي اللحظة اللي المستخدم بيتوقع
     فيها إن اللي قدامه محدّث — بنبطل الكاش عندها بدل ما نوريه رقم قديم.
     بس التبديل السريع بين التطبيقات (كل ثواني) كان بيبطل مدخلات عمرها
     أقل من ثواني وبيعيد تنزيلها كل مرة؛ حد أدنى ٣٠ ثانية بين أي إبطالين
     من النوع ده، وعمر المدخل نفسه ٥ ثواني أصلًا فالبيانات ما بتقعدش. */
  let lastFocusInvalidate = 0;
  const invalidateOnRefocus = () => {
    const now = Date.now();
    if (now - lastFocusInvalidate < 30000) return;
    lastFocusInvalidate = now;
    invalidate();
  };
  if (typeof document !== 'undefined') {
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden) invalidateOnRefocus();
    });
  }
  if (typeof window !== 'undefined') {
    window.addEventListener('focus', invalidateOnRefocus);
  }

  /* بيقصّ النتيجة على السقف ويسجّل إن فيه باقي. */
  const cap = (rows, limit, kind, name) => {
    if (rows.length > limit) {
      noteTruncation(kind, name);
      return rows.slice(0, limit);
    }
    return rows;
  };

  /* الفلاتر المسموحة لكل view. القاعدة: أي مفتاح هنا لازم يكون عمود موجود
     فعلاً في الـview، وإلا PostgREST بيرجّع خطأ. الفلتر اللي مش في القائمة
     بيتسقّط بصمت — وده اللي كان بيخلط مراحل كل القوالب مع بعض. */
  const BASE_FILTER_COLS = ['order_id', 'customer_id', 'bundle_id', 'code', 'stage_code'];
  const VIEW_FILTER_COLS = {
    template_stages: [...BASE_FILTER_COLS, 'template_id'],
    orders: [...BASE_FILTER_COLS, 'id', 'status', 'template_id'],
    expenses: [...BASE_FILTER_COLS, 'production_order_id'],
    worker_receipts: [...BASE_FILTER_COLS, 'employee_id'],
    cash: [...BASE_FILTER_COLS, 'employee_id'],
    stock_moves: [...BASE_FILTER_COLS, 'production_order_id'],
    stock_by_warehouse: [...BASE_FILTER_COLS, 'warehouse_id'],
    purchase_returns: [...BASE_FILTER_COLS, 'supplier_id'],
    customers: [...BASE_FILTER_COLS, 'id'],
    suppliers: [...BASE_FILTER_COLS, 'id'],
    workers: [...BASE_FILTER_COLS, 'id'],
    assignments: [...BASE_FILTER_COLS, 'employee_id'],
  };

  const view = async (name, params) => {
    const tableName = VIEWS[name];
    if (!tableName) throw new Error('E_UNKNOWN_VIEW|' + name);
    const key = cacheKey('v', name, params);
    return readThrough(key, async () => {
      const allow = new Set(VIEW_FILTER_COLS[name] || BASE_FILTER_COLS);
      const parts = [...buildFilters(params, allow), ...buildExtras(params)];
      parts.push('limit=' + (VIEW_LIMIT + 1));
      const res = await rest(tableName + '?' + parts.join('&'));
      return cap((await unwrap(res)) || [], VIEW_LIMIT, 'view', name);
    });
  };
  const table = async (name, params) => {
    if (!TABLES.has(name)) throw new Error('E_UNKNOWN_TABLE|' + name);
    const key = cacheKey('t', name, params);
    return readThrough(key, async () => {
      const parts = [...buildFilters(params, FILTER_COLS), ...buildExtras(params)];
      parts.push('limit=' + (TABLE_LIMIT + 1));
      const res = await rest(name + '?' + parts.join('&'));
      return cap((await unwrap(res)) || [], TABLE_LIMIT, 'table', name);
    });
  };

  /* قراءة صفحة واحدة من السيرفر: أعمدة محددة وترتيب وoffset/limit،
     واختياريًا العدد الكلي المطابق (Prefer: count=exact). دي بديل
     «هات الجدول كله وصفّح في المتصفح» للشاشات الطويلة زي سجل التعديلات. */
  const tablePage = async (name, params = {}, options = {}) => {
    if (!TABLES.has(name)) throw new Error('E_UNKNOWN_TABLE|' + name);
    const key = cacheKey('tp', name, { params, options });
    return readThrough(key, async () => {
      const allow = new Set([...FILTER_COLS, ...((options && options.allow) || [])]);
      const parts = buildFilters(params, allow);
      const sel = buildSelect(options && options.select);
      if (sel) parts.push(sel);
      const ord = buildOrder(options && options.order);
      if (ord) parts.push(ord);
      const limit = Math.max(1, Math.min(500, Math.floor(Number(options && options.limit) || 50)));
      parts.push('limit=' + limit);
      const offset = Math.max(0, Math.floor(Number(options && options.offset) || 0));
      if (offset) parts.push('offset=' + offset);
      const res = await rest(name + '?' + parts.join('&'), {
        headers: options && options.withTotal ? { Prefer: 'count=exact' } : undefined,
      });
      const rows = (await unwrap(res)) || [];
      if (!(options && options.withTotal)) return rows;
      let total = null;
      const range = res.headers && res.headers.get && res.headers.get('content-range');
      const match = range && String(range).match(/\/(\d+)$/);
      if (match) total = Number(match[1]);
      return { rows, total };
    });
  };

  /* Shared cached read seam for the separately loaded keyset pager. */
  const readViewQuery = async (name, query, keyParts) => {
    const tableName = VIEWS[name];
    if (!tableName) throw new Error('E_UNKNOWN_VIEW|' + name);
    const key = cacheKey('vp', name, keyParts);
    return readThrough(key, async () => {
      const response = await rest(tableName + '?' + query);
      return (await unwrap(response)) || [];
    });
  };

  /* ---------------------------------------------------------------- كتابة */
  /* Translate legacy UI RPC calls to the current v2 signatures. */
  const RPC_ALIASES = {
    rpc_create_account: 'rpc_create_financial_account',
    rpc_create_expense: 'rpc_record_expense',
    rpc_create_expense_category: 'rpc_add_expense_category',
    rpc_create_purchase: 'rpc_purchase_supplies',
    rpc_receive_customer_supplies_multi: 'rpc_receive_customer_supplies',
    rpc_post_cash: 'rpc_post_manual_transaction',
    rpc_reverse_cash: 'rpc_reverse_financial_transaction',
    rpc_scan_bundle: 'rpc_bundle_lookup',
    /* No alias for rpc_create_customer_return: v2's return RPC is about fabric
       metres from a customer, not finished garments against an order. Mapping one
       to the other would post a fabric movement. The screen says so instead. */
    /* لا alias لـrpc_submit_work — 0081 عرّفتها بصلاحية production.self_submit. */
    rpc_receive_fabric: 'rpc_receive_customer_fabric',
    rpc_return_fabric: 'rpc_return_customer_fabric',
  };

  /* النداءات اللي بتغيّر شكل الوسائط أثناء الترجمة. */
  /* Adapt legacy screen arguments to v2 JSONB RPC payloads. */
  /* تاريخ اليوم بالتوقيت المحلي زي الواجهة — slice على ISO بيقلب اليوم
     قرب نص الليل. والمفتاح p_key لازم يعدّي زي ما هو: الترجمتان دول كانوا
     بيبنوا الحمولة من الصفر ويسيبوه يضيع، فمنع التكرار في السيرفر ما كانش
     بيشتغل أبدًا من شاشة المخزن. */
  const localTodayIso = () => {
    const d = new Date();
    const p = (n) => String(n).padStart(2, '0');
    return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
  };

  const ARG_FIXUPS = {
    /* Normalize one- and multi-line fabric receipts for the v2 RPC. */
    rpc_receive_fabric: (a) => ({
      p_customer: a.p_customer,
      p_date: a.p_date || localTodayIso(),
      p_lines: a.p_lines || [{
        color: a.p_colour,
        fabric_type: a.p_fabric_type || null,
        meters: Number(a.p_quantity) || 0,
      }],
      p_notes: a.p_notes || null,
      p_key: a.p_key || null,
    }),
    rpc_return_fabric: (a) => ({
      p_customer: a.p_customer,
      p_date: a.p_date || localTodayIso(),
      p_lines: a.p_lines || [{
        color: a.p_colour,
        fabric_type: a.p_fabric_type || null,
        meters: Number(a.p_quantity) || 0,
      }],
      p_notes: a.p_notes || null,
      p_key: a.p_key || null,
    }),
    rpc_submit_work: (a) => ({
      p_assignment: a.p_assignment,
      p_accepted: a.p_accepted,
      p_rejected: a.p_rejected,
      p_rework: a.p_rework || 0,
      p_date: a.p_date,
      p_notes: a.p_notes,
      p_reject_reasons: a.p_reject_reasons
        || (a.p_reason
          ? [{ reason_code: a.p_reason, qty: Number(a.p_rejected || 0) }]
          : []),
    }),
    rpc_receive_work: (a) => ({
      p_assignment: a.p_assignment,
      p_accepted: a.p_accepted,
      p_rejected: a.p_rejected,
      p_rework: a.p_rework || 0,
      p_date: a.p_date,
      /* الدالة بتقرا reason_code و qty. لما كنا بنبعت reason و quantity
         الكمية كانت بتتقرا صفر فسطر الرفض مايتسجلش خالص — الرفض كان بيضيع
         بصمت. */
      p_reject_reasons: a.p_reject_reasons
        || (a.p_reason
          ? [{ reason_code: a.p_reason, qty: Number(a.p_rejected || 0) }]
          : []),
    }),

    /* Wrapped: (p jsonb, p_key) */
    rpc_create_production_order: (a) => ({ p: {
      customer_id: a.p_customer,
      model: a.p_model,
      quantity: a.p_quantity,
      unit_price: a.p_piece_price,
      template_id: a.p_template,
      due_date: a.p_due_date,
      notes: a.p_notes,
      /* template_id alone is only a label: rpc_create_production_order builds the
         order's stages from p.stages and does not copy the template. Without this
         an order is created with zero stages and nothing downstream can start. */
      stages: a.p_stages,
    } }),
    rpc_create_customer: (a) => ({ p: {
      name: a.p_name,
      phone: a.p_phone,
      address: a.p_address,
      notes: a.p_notes,
      /* the order form calls it p_letter, the batch import p_letter too */
      op_letter: a.p_letter ?? a.p_op_letter,
      is_active: a.p_is_active,
    } }),
    rpc_create_employee: (a) => ({ p: {
      full_name: a.p_full_name,
      job_title: a.p_job_title,
      department: a.p_department,
      employment_type: a.p_employment_type,
      phone: a.p_phone,
      phone2: a.p_phone2,
      start_date: a.p_start_date,
      craft_stages: a.p_craft_stages,
    } }),
    rpc_create_item: (a) => ({ p: {
      name: a.p_name,
      category: a.p_category,
      base_unit: a.p_unit ?? a.p_base_unit,
      default_cost: a.p_cost,
      min_quantity: a.p_min,
    } }),
    rpc_create_machine: (a) => ({ p: {
      name: a.p_name,
      /* v1 called it p_model; v2 stores it as kind */
      kind: a.p_kind ?? a.p_model,
      location: a.p_place ?? a.p_location,
      notes: a.p_notes,
      commissioned_on: a.p_commissioned_on || null,
    } }),
    rpc_create_account: (a) => ({ p: {
      name: a.p_name,
      account_type: a.p_kind,
      opening_balance: a.p_opening,
    } }),
    rpc_create_expense: (a) => ({ p: {
      account: a.p_account,
      category: a.p_category,
      description: a.p_description,
      amount: a.p_amount,
      date: a.p_date,
      order: a.p_order,
      machine: a.p_machine,
    } }),

    /* p_patch updaters */
    rpc_update_customer: (a) => ({
      p_id: a.p_id,
      p_patch: {
        name: a.p_name,
        phone: a.p_phone,
        notes: a.p_notes,
        address: a.p_address,
        ...(a.p_letter === undefined ? {} : { op_letter: a.p_letter }),
        ...(a.p_is_active === undefined ? {} : { is_active: a.p_is_active }),
      },
    }),
    rpc_update_employee: (a) => ({
      p_id: a.p_id,
      p_patch: {
        full_name: a.p_name,
        job_title: a.p_job_title,
        department: a.p_department,
        phone: a.p_phone,
        phone2: a.p_phone2,
        ...(a.p_craft_stages === undefined ? {} : { craft_stages: a.p_craft_stages }),
        ...(a.p_patch || {}),
      },
    }),
    /* rpc_update_profile takes ONLY p_patch, and only the signed-in profile can be
       edited with it. Editing someone else is rpc_set_profile_active. */
    rpc_update_profile: (a) => ({ p_patch: {
      display_name: a.p_display,
      ...(a.p_patch || {}),
    } }),
    rpc_set_profile_active: (a) => ({
      p_profile: a.p_profile ?? a.p_id,
      p_active: a.p_is_active ?? a.p_active,
      p_reason: a.p_reason,
    }),

    /* Cash in/out: v2 names the direction instead of signing the amount, and has
       nowhere to put a category or an employee — worker pay is its own document. */
    rpc_post_cash: (a) => ({
      p_account: a.p_account,
      p_direction: Number(a.p_amount) < 0 ? 'out' : 'in',
      p_amount: Math.abs(Number(a.p_amount) || 0),
      p_date: a.p_date,
      p_description: a.p_description,
      p_key: a.p_key || null,
    }),

    /* The payment screen names the receipt and the invoice the way v1 did; the
       RPC keeps those names, so only the empties need normalising to null. */
    rpc_record_payment: (a) => ({
      p_customer: a.p_customer,
      p_account: a.p_account,
      p_amount: a.p_amount,
      p_date: a.p_date,
      p_receipt_no: a.p_receipt_no || null,
      p_notes: a.p_notes || null,
      p_invoice: a.p_invoice || null,
      p_method: a.p_method || 'cash',
      p_key: a.p_key || null,
    }),
  };

  /* شاشات الواجهة فيها أزرار لعمليات النظام المرجعي ما فيهاش. بدل ما النداء
     يروح لـ 404 ويرجع خطأ شبكة مبهم، بيرجع سبب واضح بالعربي. */
  const rpc = async (fn, args) => {
    const target = RPC_ALIASES[fn] || fn;

    const fixup = ARG_FIXUPS[fn];
    const body = fixup ? fixup(args || {}) : (args || {});

    /* '' في معامل uuid بيرمي 22P02 من غير ما يقول أي معامل. نقف هنا برسالة
       مسمّاة بدل عطل غامض في سجل الإنتاج. */
    Object.entries(body).forEach(([k, v]) => {
      if (v === '' && /^p_(assign|employee|order|customer|bundle|template|invoice|item|account|warehouse|profile)/.test(k)) {
        throw new Error('E_REQUIRED|' + k + ' فاضي');
      }
    });

    const res = await rest('rpc/' + target, {
      method: 'POST',
      body: JSON.stringify(body),
    });
    try {
      const out = await unwrap(res);
      /* دوال التقارير والتحليلات قراءة فقط؛ لا تمسح كاش الشاشات بسببها. */
      if (!['rpc_report', 'rpc_report_page', 'rpc_analytics'].includes(target)) invalidate();
      return out;
    } catch (e) {
      /* الشاشة اللي طلبت العملية بتتسجّل مع الخطأ، فالسجل بيقول «فين» مش
         «إيه» بس. location.hash هو الشاشة اللي المستخدم واقف عليها. */
      logError(e.code || 'E_UNKNOWN',
        (typeof location !== 'undefined' ? location.hash.slice(1).split('/')[0] : ''),
        target, '');
      throw e;
    }
  };

  /* إنشاء حساب دخول: لازم service key، فبيمر عبر Edge Function في Supabase.
     الدالة بتتحقق من صلاحية الطالب بنفس الـ JWT بتاعه، فالصلاحية بتتقيّم في القاعدة. */
  const adminCreateUser = async (payload) => {
    await refreshIfNeeded();
    let res;
    try {
      res = await authenticatedFetch(SUPABASE_URL + '/functions/v1/admin-create-user', {
        method: 'POST',
        headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
        body: JSON.stringify(payload || {}),
      });
    } catch (e) {
      /* الـ preflight بيرجع 404 لو الدالة مش منشورة، والمتصفح بيبلّغ عنها
         كأنها شبكة مقطوعة. الرسالة دي بتوجّه لسببها الحقيقي بدل ما تضلّل. */
      const err = new Error('E_FUNCTION_UNREACHABLE');
      err.status = 0;
      throw err;
    }
    const body = await unwrap(res);
    if (body && body.error) throw new Error(body.error);
    return body;
  };

  /* نفس المسار، إجراء مختلف: تغيير كلمة سر مستخدم موجود من شاشة الإدارة. */
  const adminSetPassword = (payload) =>
    adminCreateUser({ ...payload, action: 'set-password', user_id: payload.id });

  /* Delete a login only after the database authorizes and audits the target. */
  const adminDeleteUser = async (payload) => {
    try {
      const result = await adminCreateUser({
        ...payload, action: 'delete-user', user_id: payload.id, username: payload.username,
      });
      invalidate();
      return result;
    } catch (error) {
      // An older deployed Edge Function treats the delete request like user creation
      // and answers E_USERNAME_INVALID because a delete request has no new username.
      if (error && error.message === 'E_USERNAME_INVALID') {
        throw new Error('E_DELETE_SERVICE_NOT_DEPLOYED');
      }
      throw error;
    }
  };

  /* ---------------------------------------------------------------- الهوية */
  const emailFor = (username) => String(username || '').trim().toLowerCase() + '@factory.internal';

  const signIn = async (username, password) => {
    const res = await fetch(SUPABASE_URL + '/auth/v1/token?grant_type=password', {
      method: 'POST',
      headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: emailFor(username), password }),
    });
    const body = await unwrap(res);
    saveSession({ access_token: body.access_token, refresh_token: body.refresh_token,
                  user: body.user, expires_at: Date.now() + (body.expires_in || 3600) * 1000 });
    return body.user;
  };



  const signOut = async () => {
    if (window.OB && window.OB.realtime) window.OB.realtime.stop();
    try {
      if (SESSION && SESSION.access_token) {
        await fetch(SUPABASE_URL + '/auth/v1/logout', {
          method: 'POST',
          headers: { apikey: SUPABASE_KEY, Authorization: 'Bearer ' + SESSION.access_token },
        });
      }
    } catch (e) { /* الخروج محليًا كفاية */ }
    saveSession(null);
  };

  const currentUser = () => (SESSION && SESSION.user) || null;

  /* ---------------------------------------------------------------- الميتا */
  /* نفس شكل /api/meta بالظبط، عشان التشغيل في app.js يفضل زي ما هو. */
  const meta = async () => {
    const me = currentUser();
    const meId = me && me.id;
    if (!meId) throw new Error('E_NO_SESSION');

    /* الشكل اللي app.js مستنيه هو اللي كان بيجي من /api/meta، فبنعيد بناءه من
       الجداول الجديدة بدل ما نغيّر كل شاشة. */
    const [permRows, profileRows, tmplRows, stageRows, acctRows, roleRows, rpRows, myRoleRows,
           reasonRows] =
      await Promise.all([
        rest('permissions?select=key,module,description_ar&order=module,key'),
        rest('profiles?select=id,username,display_name,employee_id&id=eq.' + encodeURIComponent(meId)),
        rest('workflow_templates?select=id&is_default=eq.true&limit=1'),
        rest('workflow_template_stages?select=stage_code,name_ar,rate,depends_on,seq,template_id&order=seq'),
        rest('financial_accounts?select=id,code,name&is_active=eq.true&order=code'),
        rest('roles?select=id,code,name_ar,is_superuser&order=name_ar'),
        rest('role_permissions?select=role_id,permission_key'),
        rest('user_roles?select=role_id&profile_id=eq.' + encodeURIComponent(meId)),
        rest('reject_reasons?select=code,name_ar&order=code'),
      ]);
    const [perms, profiles, tmpl, stages, accts, roles, rp, myRoles, reasons] = await Promise.all(
      [permRows, profileRows, tmplRows, stageRows, acctRows, roleRows, rpRows, myRoleRows, reasonRows].map(unwrap));

    /* القوالب تتغيّر لكل أمر، فالصنعة لازم تختار من كل مرحلة موجودة في أي
       قالب — مش من القالب الافتراضي بس. لما كانت مقصورة على الافتراضي،
       الصنايعي اللي بيشتغل مرحلة في قالب تاني (زي cut/sew) ما كانش يقدر
       يختارها أصلًا، فطابوره يفضل فاضي للأبد. */
    const defaultId = (tmpl && tmpl[0] && tmpl[0].id) || null;
    const seenStage = new Set();
    const myStages = (stages || [])
      .slice()
      .sort((a, b) => {
        const ad = a.template_id === defaultId ? 0 : 1;
        const bd = b.template_id === defaultId ? 0 : 1;
        return ad - bd || (a.seq || 0) - (b.seq || 0);
      })
      .filter((s) => {
        if (seenStage.has(s.stage_code)) return false;
        seenStage.add(s.stage_code);
        return true;
      })
      .map((s) => ({
        code: s.stage_code, name_ar: s.name_ar, piece_price: s.rate,
        depends_on: s.depends_on, seq: s.seq,
      }));

    const byRole = {};
    (rp || []).forEach((r) => {
      (byRole[r.role_id] = byRole[r.role_id] || []).push(r.permission_key);
    });

    const profile = (profiles && profiles[0]) || null;
    const mine = new Set((myRoles || []).map((r) => r.role_id));
    const isSuperuser = (roles || []).some((r) => r.is_superuser && mine.has(r.id));
    if (profile) profile.is_superuser = isSuperuser;

    return {
      is_superuser: isSuperuser,
      permissions: (perms || []).map((p) => ({
        code: p.key, group_ar: p.module, name_ar: p.description_ar,
      })),
      profile,
      stages: myStages,
      accounts: accts || [],
      reasons: (reasons || []).map((r) => ({ code: r.code, name_ar: r.name_ar })),
      roles: (roles || []).map((r) => ({
        key: r.code, name_ar: r.name_ar, perms: (byRole[r.id] || []).sort(),
      })),
    };
  };

  /* ------------------------------------------------------------ التخزين */
  /* مستندات الموظفين في bucket خاص. الرفع بيروح Storage مباشرة بالـ JWT،
     والسياسات في القاعدة هي اللي بتقرر مين يرفع. بنرجّع المسار بس — الشاشة
     بتطلب رابط موقّع مؤقت لما تعرض الصورة. */
  /* بيرجّع المسار بس؛ العرض برابط موقّع. */
  const putObject = async (bucket, file, folder) => {
    const ext = (String(file.name || '').split('.').pop() || 'jpg').toLowerCase();
    const stamp = Date.now() + '-' + Math.random().toString(36).slice(2, 8);
    const path = `${folder || 'new'}/${stamp}.${ext}`;
    const url = SUPABASE_URL + '/storage/v1/object/' + bucket + '/'
      + encodeURIComponent(path).replace(/%2F/g, '/');
    const send = async () => {
      const ctl = new AbortController();
      const timer = setTimeout(() => ctl.abort(), UPLOAD_TIMEOUT_MS);
      try {
        return await authenticatedFetch(url, {
          method: 'POST',
          headers: { apikey: SUPABASE_KEY, 'Content-Type': file.type || 'application/octet-stream', 'x-upsert': 'false' },
          body: file, signal: ctl.signal,
        });
      } finally { clearTimeout(timer); }
    };
    let res;
    for (let i = 0; i < 2; i += 1) {
      try { res = await send(); break; } catch (e) {
        if (e && e.name === 'AbortError') {
          throw new Error('E_UPLOAD_TIMEOUT|' + Math.round(UPLOAD_TIMEOUT_MS / 1000));
        }
        if (i) throw e;
      }
    }
    if (res.status === 413) throw new Error('E_IMAGE_TOO_BIG|6');
    await unwrap(res);
    return path;
  };

  const uploadEmployeeDocument = (file, employeeCode) =>
    putObject('employee-documents', file, employeeCode);

  /* رابط موقّع لعرض الصورة — الـ bucket مش عام. */
  const signedDocumentUrl = async (path, seconds = 300) => {
    if (!path) return null;
    const res = await authenticatedFetch(SUPABASE_URL + '/storage/v1/object/sign/employee-documents/'
      + encodeURIComponent(path).replace(/%2F/g, '/'), {
      method: 'POST',
      headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
      body: JSON.stringify({ expiresIn: seconds }),
    });
    const body = await unwrap(res);
    return body && body.signedURL ? SUPABASE_URL + '/storage/v1' + body.signedURL : null;
  };

  /* صور الموديلات — نفس نمط مستندات الموظفين: bucket خاص، بنخزّن المسار،
     والرابط بيتبني موقّع وقت العرض. الصورة بتتصغّر هنا قبل الرفع لأن صورة
     موبايل خام بتوصل ٥ ميجا وبتاكل التخزين من غير داعي. */
  const MAX_MODEL_IMAGE_EDGE = 1600;
  const MAX_UPLOAD_BYTES = 6 * 1024 * 1024;
  const UPLOAD_TIMEOUT_MS = 45000;

  const shrinkImage = async (file, maxEdge = MAX_MODEL_IMAGE_EDGE) => {
    if (!file.type.startsWith('image/')) return file;
    /* createImageBitmap بيرفض بعض صيغ الموبايل (HEIC على أندرويد قديم)،
       فلو فشل بنرفع الملف زي ما هو بدل ما نمنع المستخدم. */
    let bitmap;
    try { bitmap = await createImageBitmap(file); } catch (e) { return file; }
    const scale = Math.min(1, maxEdge / Math.max(bitmap.width, bitmap.height));
    if (scale === 1 && file.size < 900 * 1024) { bitmap.close(); return file; }
    const canvas = document.createElement('canvas');
    canvas.width = Math.round(bitmap.width * scale);
    canvas.height = Math.round(bitmap.height * scale);
    canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
    bitmap.close();
    const blob = await new Promise((res) => canvas.toBlob(res, 'image/jpeg', 0.82));
    return blob ? new File([blob], 'model.jpg', { type: 'image/jpeg' }) : file;
  };

  const uploadOrderModelImage = async (file, orderCode) => {
    const small = await shrinkImage(file);
    if (small.size > MAX_UPLOAD_BYTES) {
      throw new Error('E_IMAGE_TOO_BIG|' + (small.size / 1048576).toFixed(1) + 'MB');
    }
    return putObject('order-models', small, orderCode);
  };

  const signedOrderImageUrl = async (path, seconds = 300) => {
    if (!path) return null;
    const res = await authenticatedFetch(SUPABASE_URL + '/storage/v1/object/sign/order-models/'
      + encodeURIComponent(path).replace(/%2F/g, '/'), {
      method: 'POST',
      headers: { apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
      body: JSON.stringify({ expiresIn: seconds }),
    });
    const body = await unwrap(res);
    return body && body.signedURL ? SUPABASE_URL + '/storage/v1' + body.signedURL : null;
  };

  const removeOrderModelImage = async (path) => {
    if (!path) return;
    const res = await authenticatedFetch(SUPABASE_URL + '/storage/v1/object/order-models/'
      + encodeURIComponent(path).replace(/%2F/g, '/'), {
      method: 'DELETE', headers: { apikey: SUPABASE_KEY },
    });
    await unwrap(res);
  };

  /* Read adapter for cursor-paginated report RPCs with verified screen parity. */
  const REPORT_RPC_KINDS = {
    orders: 'orders',
    cost: 'profitability',
    customer_collect: 'customer_payments',
  };

  const reportRows = async (key, from, to, limit = 50, cursor = null, direction = 'next') => {
    const kind = REPORT_RPC_KINDS[key];
    if (!kind) return null;
    const page = await rpc('rpc_report_page', {
      p_kind: kind, p_from: from, p_to: to,
      p_limit: limit, p_cursor: cursor, p_direction: direction,
    });
    if (!page || !Array.isArray(page.rows) || !Number.isFinite(Number(page.total_count))) {
      throw new Error('E_REPORT_RESPONSE|شكل بيانات التقرير غير متوقع');
    }
    let rows;
    if (key === 'orders') rows = page.rows.map((r) => ({
      ...r, customer_name: r.customer, model_name: r.model,
      quantity: r.ordered, cut_quantity: r.cut,
    }));
    else if (key === 'cost') rows = page.rows.map((r) => ({ ...r, profit: r.actual_profit }));
    else rows = page.rows.map((r) => ({
      ...r, txn_date: r.date, customer_name: r.customer,
      description: 'تحصيل من عميل: ' + r.code,
    }));
    return { ...page, rows, total_count: Number(page.total_count) };
  };

  window.OB = {
    view, table, tablePage, readViewQuery, rpc, reportRows, meta, adminCreateUser, adminSetPassword, adminDeleteUser,
    uploadEmployeeDocument, signedDocumentUrl,
    uploadOrderModelImage, signedOrderImageUrl, removeOrderModelImage, shrinkImage,
    signIn, signOut, currentUser, refreshIfNeeded, logError, invalidate,
    /* قايمة النتائج المتوقعة مصدرها هنا بس — شاشة سجل التعديلات بتقراها
       عشان ما يحصلش تعارض لو الأكواد اتحدّثت في مكان واحد. */
    expectedOutcomes: EXPECTED_OUTCOMES,
    /* الـrealtime محتاج يعرف عنوان المشروع والتوكن الحالي عشان يشترك بصفة
       المستخدم نفسه، مش بصفة الـanon key. */
    supabaseUrl: SUPABASE_URL,
    supabaseKey: SUPABASE_KEY,
    session: () => SESSION,
    /* الطبقة دي بتسجّل مين بيتعمل له تحديث؛ الشاشة هي اللي تقرر تعيد رسم
       ولا لأ. الفصل هنا مقصود: التحديث بيوصل، والقرار بيتاخد في مكان واحد. */
    onRealtime: null,
  };
})();
