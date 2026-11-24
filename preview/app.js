'use strict';

/* ============================================================================
   نظام المصنع — تطبيق الواجهة
   كل شاشة تقرأ من عرض (view) في قاعدة البيانات وتكتب عن طريق دوال rpc_*،
   فالواجهة ما بتقررش أي قاعدة عمل بنفسها.
   ========================================================================== */

const $ = (s) => document.querySelector(s);
const app = $('#app');

/* ---------------------------------------------------------------- تنسيق */
/* null يعني «مش مسموح تشوفه» (الـ view بيرجّعه فاضي)، مش صفر. */
const money = (v) => (v === null || v === undefined ? '—'
  : Number(v || 0).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 }) + 'ج.م');
/* نفس تنسيق المرجع: الرقم LTR ثابت العرض، والعملة أصغر منه (0.62em). */
const amount = (v) => (v === null || v === undefined ? '<span class="muted">—</span>'
  : `<span class="num">${Number(v || 0).toLocaleString('en-US',
    { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</span><span class="cur">ج.م</span>`);
const num = (v) => Number(v || 0).toLocaleString('en-US', { maximumFractionDigits: 2 });
const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) =>
  ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
/* كل تاريخ في البرنامج يُعرض dd/mm/yyyy بعدّادات إنجليزية. */
const dateAr = (d) => {
  if (!d) return '—';
  const x = new Date(String(d).length <= 10 ? d + 'T00:00:00' : d);
  if (isNaN(x)) return '—';
  return `${String(x.getDate()).padStart(2, '0')}/${String(x.getMonth() + 1).padStart(2, '0')}/${x.getFullYear()}`;
};

/* بدون السنة: بيستخدمه عنوان الأسبوع في لوحة المدير لأن الطرفين في نفس السنة. */
const dateShort = (d) => {
  if (!d) return '—';
  const x = new Date(String(d).length <= 10 ? d + 'T00:00:00' : d);
  if (isNaN(x)) return '—';
  return `${String(x.getDate()).padStart(2, '0')}/${String(x.getMonth() + 1).padStart(2, '0')}`;
};

/* حقل التاريخ نصّي بصيغة ثابتة: <input type="date"> بيرسم الشكل بلغة الجهاز،
   فبيطلع شهر/يوم/سنة على أجهزة en-US ويلخبط اللي بيكتب 05/03. */
const formatDmy = (iso) => {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(iso || ''));
  return m ? `${m[3]}/${m[2]}/${m[1]}` : '';
};

/* بترجّع YYYY-MM-DD أو null. بتقبل 5/3 و05/03/2026 و05032026. */
const parseDmy = (text) => {
  const s = String(text || '').trim().replace(/[\s-]/g, '/');
  if (!s) return null;
  let d; let m; let y;
  let r = /^(\d{1,2})\/(\d{1,2})\/(\d{4})$/.exec(s);
  if (r) [, d, m, y] = r;
  else if ((r = /^(\d{1,2})\/(\d{1,2})$/.exec(s))) {
    [, d, m] = r;
    y = String(new Date().getFullYear());
  } else if ((r = /^(\d{1,2})(\d{1,2})(\d{4})$/.exec(s))) [, d, m, y] = r;
  else return null;
  const day = Number(d); const mon = Number(m); const year = Number(y);
  if (mon < 1 || mon > 12 || day < 1 || year < 1900 || year > 2200) return null;
  const probe = new Date(Date.UTC(year, mon - 1, day));
  if (probe.getUTCMonth() !== mon - 1 || probe.getUTCDate() !== day) return null;
  const p = (n) => String(n).padStart(2, '0');
  return `${year}-${p(mon)}-${p(day)}`;
};

/* قيمة حقل تاريخ جاهزة للـRPC، وبتنبّه لو الصيغة غلط بدل ما تبعتها فاضية. */
const dateVal = (el, label) => {
  if (!el) return null;
  const raw = el.value;
  if (!String(raw).trim()) return null;
  const iso = parseDmy(raw);
  if (!iso) throw new Error(`${label || 'التاريخ'} غير صحيح — اكتبه يوم/شهر/سنة، مثال 05/03/2026`);
  return iso;
};

/* حقل تاريخ بيبعت ISO لأي فلتر. Enter بيشتغل زي الخروج من الحقل عشان
   اللي بيكتب بالكيبورد ما يحتاجش يدوس بره. */
const onDateFilter = (sel, apply) => {
  const el = $(sel);
  if (!el) return;
  const run = () => {
    const iso = parseDmy(el.value);
    if (el.value.trim() && !iso) {
      notifyErr('التاريخ غير صحيح — اكتبه يوم/شهر/سنة، مثال 05/03/2026');
      el.focus();
      return;
    }
    apply(iso || '');
  };
  el.onchange = run;
  el.onkeydown = (e) => { if (e.key === 'Enter') { e.preventDefault(); run(); } };
};

/* تاريخ اليوم ISO بالتوقيت المحلي، مش UTC — عشان الحدود الزمنية تتحسب صح. */
const todayIso = () => {
  const d = new Date();
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
};

/* وقت واسم جدول بالعربي — سجل التعديلات بيعرضهم للمستخدم مش للمطوّر. */
const tsAr = (d) => {
  if (!d) return '—';
  const x = new Date(String(d));
  if (isNaN(x)) return '—';
  const p = (n) => String(n).padStart(2, '0');
  return `${dateAr(d)}, ${p(x.getHours())}:${p(x.getMinutes())}`;
};

const TABLE_AR = {
  production_orders: 'أمر تشغيل', production_order_stages: 'مرحلة أمر',
  workflow_templates: 'قالب مراحل', workflow_template_stages: 'مرحلة قالب',
  bundles: 'شنطة', work_assignments: 'استلام شغل', work_receipts: 'استلام شغل',
  work_receipt_rejects: 'رفض شغل', deliveries: 'إذن تسليم',
  customers: 'عميل', fabric_movements: 'حركة قماش', fabric_movement_lines: 'سطر قماش',
  items: 'صنف', warehouses: 'مخزن', inventory_transactions: 'حركة مخزن',
  machines: 'ماكينة', machine_maintenance: 'صيانة', expenses: 'مصروف',
  expense_categories: 'بند مصروف', financial_transactions: 'حركة خزنة',
  financial_accounts: 'خزنة', employees: 'موظف', worker_payments: 'قبض صنايعي',
  profiles: 'مستخدم', roles: 'دور', permissions: 'صلاحية',
  role_permissions: 'صلاحية دور', user_roles: 'دور مستخدم',
  user_permissions: 'صلاحية مستخدم',
  reject_reasons: 'سبب رفض', audit_events: 'سجل التعديلات',
  invoices: 'فاتورة', invoice_lines: 'سطر فاتورة', credit_notes: 'إشعار دائن',
  customer_payments: 'دفعة عميل', payment_allocations: 'توزيع دفعة',
  purchases: 'مشتريات', purchase_lines: 'سطر مشتريات',
  code_counters: 'عدّاد أكواد', rpc_idempotency: 'منع التكرار',
};
const tableAr = (t) => TABLE_AR[t] || t;

/* ---------------------------------------------------------------- API */
/* التنفيذ في db.js — بيضرب Supabase مباشرة بجلسة المستخدم. */
const view = (name, params) => OB.view(name, params);
const table = (name, params) => OB.table(name, params);
const rpc = (fn, args) => OB.rpc(fn, args);
const meta = () => OB.meta();

/* أكواد الأخطاء الثابتة اللي بترفعها قاعدة البيانات. */
const ERRORS = {
  E_PERM: 'مالكش صلاحية للعملية دي',
  E_NAME_REQUIRED: 'اكتب الاسم', E_LETTER_TAKEN: 'حرف التشغيل ده مستخدم قبل كده',
  E_LETTERS_EXHAUSTED: 'خلصت الحروف المتاحة', E_NOT_FOUND: 'مش موجود',
  E_QTY_POSITIVE: 'الكمية لازم تكون أكبر من صفر', E_AMOUNT_POSITIVE: 'المبلغ لازم يكون أكبر من صفر',
  E_WHOLE_PIECES: 'القطع لازم تكون أعداد صحيحة', E_COLOUR_REQUIRED: 'اكتب اللون',
  E_COLOUR_SIZE_REQUIRED: 'اللون والمقاس مطلوبين', E_NOTHING_TO_CUT: 'مفيش كميات للقص',
  E_OVER_CUT: 'الكمية أكبر من الباقي في الأمر', E_ORDER_NOT_OPEN: 'الأمر مش مفتوح',
  E_ORDER_NOT_FINISHED: 'لسه فيه قطع ما خلصتش — اقفل الأمر بعد ما كل الشنط تخلص',
  E_FABRIC_SHORT: 'الرصيد مش كفاية — راجع أمتار العميل للون ده',
  E_STAGE_LOCKED: 'المرحلة دي بدأت خلاص — سعرها مش بيتعدّل بعد ما الشغل اتسجّل عليها',
  E_PRICE_NEGATIVE: 'سعر القطعة مش ممكن يكون بالسالب',
  E_NOT_A_RECEIPT: 'الحركة دي مش استلام قماش فمش بتتعدل من هنا',
  E_USERNAME_REQUIRED: 'اكتب اسم المستخدم', E_USERNAME_TAKEN: 'اسم المستخدم ده محجوز',
  E_USERNAME_INVALID: 'اسم المستخدم لازم ٣ حروف على الأقل، حروف إنجليزي صغيرة وأرقام و . _ - بس',
  E_EMPLOYEE_HAS_LOGIN: 'الصنايعي ده ليه حساب دخول بالفعل',
  E_EMPLOYEE_INACTIVE: 'الصنايعي موقوف، مش ممكن نعمل له حساب',
  E_ROLE_REQUIRED: 'لازم دور واحد على الأقل',
  E_CANNOT_DISABLE_SELF: 'مش ممكن توقف حسابك انت',
  E_CANNOT_EDIT_OWN_PERMS: 'مش ممكن تعدّل صلاحياتك انت — ده بيسمح بالترقية الذاتية',
  E_CANNOT_EDIT_OWN_ROLES: 'مش ممكن تعدّل أدوارك انت — ده بيسمح بالترقية الذاتية',
  E_BUNDLE_NOT_FOUND: 'الشنطة مش موجودة', E_BUNDLE_CANCELLED: 'الشنطة ملغية',
  E_BUNDLE_IN_FLIGHT: 'الشنطة مع صنايعي دلوقتي — استلمها الأول قبل التقسيم',
  E_BUNDLE_DELIVERED: 'الشنطة اتسلّمت للعميل، مش ممكن تتقسم',
  E_SPLIT_QUANTITY: 'عدد القطع في الشنطة الجديدة لازم يكون أقل من الإجمالي وأكبر من صفر',
  E_SPLIT_CODES: 'أكواد التشغيل مش متطابقة مع الكمية المطلوب تقسيمها',
  E_STAGE_UNKNOWN: 'المرحلة مش موجودة في الأمر', E_STAGE_NOT_READY: 'المراحل السابقة لسه ما خلصتش',
  E_STAGE_CODE_DUP: 'في كود مرحلة مكرر — كل مرحلة ليها كود مختلف',
  E_STAGE_CODE_REQUIRED: 'كل مرحلة محتاجة كود إنجليزي',
  E_STAGE_NAME_REQUIRED: 'كل مرحلة محتاجة اسم',
  E_STAGE_DEP_UNKNOWN: 'مرحلة معتمدة على كود مش موجود في القالب',
  E_STAGE_DEP_CYCLE: 'المراحل معتمدة على بعض في دايرة — مفيش مرحلة هتقدر تبدأ',
  E_STAGE_MULTI_FINAL: 'مرحلة نهائية واحدة بس مسموحة في القالب',
  E_STAGES_REQUIRED: 'ضيف مرحلة واحدة على الأقل', E_NAME_REQUIRED: 'اكتب الاسم',
  E_ASSIGNMENT_OPEN_NOT_FOUND: 'مفيش تسليم مفتوح للشنطة دي',
  E_QTY_MISMATCH: 'المقبول والمرفوض والإعادة لازم يساووا الكمية',
  E_REJECT_REASON_REQUIRED: 'اكتب سبب الرفض', E_REASON_REQUIRED: 'اكتب السبب',
  E_NO_EMPLOYEE_LINKED: 'الحساب ده مش مربوط بصنايعي — كلّم مسؤول النظام يربطه',
  E_STAGE_NOT_YOUR_CRAFT: 'المرحلة دي مش من شغلك — شوف مراحلك في بياناتك',
  E_BUNDLE_ALREADY_TAKEN: 'الشنطة دي اتاخدت خلاص — حد تاني شغال عليها',
  E_NOT_YOUR_WORK: 'الشغل ده مش بتاعك',
  E_ALREADY_SUBMITTED: 'انت سلّمت الشغل ده خلاص — مستني استلام رئيس العمال',
  E_CODE_REQUIRED: 'امسح باركود أو اكتب الكود',
  E_PAY_BASIS_INVALID: 'نوع الأجر لازم يكون بالقطعة أو شهري أو أسبوعي',
  E_SALARY_HAS_NO_STAGE: 'المرتب بيتحدد للصنايعي كله، مش لمرحلة واحدة',
  E_AMOUNT_NEGATIVE: 'المبلغ مش ممكن يكون بالسالب',
  E_DESCRIPTION_REQUIRED: 'اكتب الوصف', E_ALREADY_REVERSED: 'العملية دي اتعملها عكس قبل كده',
  E_ALREADY_REVERSAL: 'دي عملية عكس ومينفعش تتعكس', E_CUSTOMER_NOT_FOUND: 'العميل مش موجود',
  E_OVER_DELIVERY: 'الكمية أكبر من الجاهز للتسليم', E_ORDER_REQUIRED: 'اختار الأمر',
  E_OVER_ISSUE: 'الكمية أكبر من المتاح في المخزن',
  E_CUSTOMER_EXISTS: 'العميل ده متسجّل قبل كده — نفس الاسم أو نفس التليفون',
  E_FUNCTION_UNREACHABLE: 'خدمة إنشاء الحسابات مش متاحة على السرفر — إضافة المستخدمين متوقفة مؤقتاً، كلّم مسؤول النظام',
  E_PASSWORD_SHORT: 'كلمة السر لازم ٨ حروف على الأقل',
  E_USER_CREATE_FAILED: 'مش قادرين نعمل الحساب دلوقتي — حاول تاني، ولو المشكلة فضلت كلّم مسؤول النظام',
  E_METHOD_NOT_ALLOWED: 'طلب غير مدعوم',
  E_NOT_IN_SYSTEM: 'العملية دي مش موجودة في النظام',
  E_UNKNOWN_TABLE: 'الجدول مش موجود في قاعدة البيانات',
  E_UNKNOWN_VIEW: 'الشاشة دي مش مربوطة ببيانات',

  /* الأكواد اللي القاعدة بترميها ومالهاش ترجمة كانت بتظهر إنجليزي للمستخدم
     (this category already exists، the account balance is not enough …). */
  E_DUPLICATE: 'ده متسجّل قبل كده — غيّر الاسم وحاول تاني',
  E_REQUIRED: 'فيه خانة مطلوبة فاضية — كمّلها وحاول تاني',
  E_INVALID: 'البيانات اللي دخلتها مش مقبولة — راجعها وحاول تاني',
  E_FORBIDDEN: 'مالكش صلاحية للعملية دي',
  E_INSUFFICIENT_FUNDS: 'الرصيد في الحساب مش كفاية للعملية دي',
  E_INSUFFICIENT_STOCK: 'الكمية في المخزن مش كفاية',
  E_QUANTITY_MISMATCH: 'الكميات مش متطابقة — راجع الأرقام وحاول تاني',
  E_ALREADY_ASSIGNED: 'الشغل ده متسلّم لحد تاني خلاص',
  E_ALREADY_VOID: 'العملية دي ملغية قبل كده',
  E_HAS_OPEN_WORK: 'فيه شغل مفتوح على السجل ده — اقفله الأول',
  E_IDEMPOTENCY_CONFLICT: 'الطلب ده اتنفّذ قبل كده ببيانات مختلفة — حدّث الشاشة وحاول تاني',
  E_INVOICE_HAS_PAYMENTS: 'الفاتورة دي عليها دفعات — لازم تتشال الأول',
  E_PERIOD_TOO_LONG: 'الفترة طويلة أوي — اختار فترة أقصر',
  E_STAGE_INCOMPLETE: 'لسه فيه مراحل ما خلصتش',
};
/* المستخدم في المصنع مش لازم يشوف إنجليزي ولا أسماء جداول ولا أكواد.
   القاعدة بترمي رسايل إنجليزي (this category already exists) وأخطاء PostgREST
   بترمي أسماء أعمدة وعلاقات — كل دي بتتترجم لكلام مفهوم، والتفاصيل الخام
   بتفضل في الكونسول لمين بيصلّح. */
const humanError = (e) => {
  /* fetch بيرمي TypeError من غير أي كود لما الشبكة تقطع. الرسالة الخام
     "Failed to fetch" مش مفهومة لمستخدم في المصنع. */
  if (e instanceof TypeError && !e.status) {
    return navigator.onLine === false
      ? 'مفيش نت على الجهاز. البيانات بتيجي من السرفر، فوصّل الواي فاي أو الداتا وحاول تاني'
      : 'السرفر مش راد. النت شغال بس مش بنوصل للسرفر — استنى شوية وحاول تاني';
  }

  const raw = String((e && e.message) || '');
  const [code, detail] = raw.split('|');
  /* التفاصيل اللي جوه detail جاية من القاعدة بالإنجليزي (this category already
     exists). بتتسجّل في الكونسول بس — مش بتتعرض جنب الرسالة العربية. */
  if (ERRORS[code]) return ERRORS[code];

  /* الخطأ ممكن يوصل بصيغ مختلفة حسب الطبقة اللي رمته. */
  const probe = (code || '') + ' ' + (detail || '');
  if (/^E_/.test(code || '')) {
    /* كود معروف الشكل بس مش مترجم — منسيبش الكود يظهر للمستخدم. */
    return 'حصل خطأ ومقدرناش نكمّل. جرّب تاني، ولو فضلت المشكلة كلّم مسؤول النظام';
  }
  if (/does not exist|schema cache|Could not find the/i.test(probe)) {
    return 'الشاشة دي محتاجة تحديث في السرفر — كلّم مسؤول النظام';
  }
  if (/duplicate key|already exists/i.test(probe)) {
    return 'البيانات دي متسجّلة قبل كده';
  }
  if (/permission denied|row-level security|insufficient privilege/i.test(probe)) {
    return 'مالكش صلاحية للعملية دي';
  }
  if (/violates foreign key|still referenced/i.test(probe)) {
    return 'مش ممكن تتم العملية — فيه بيانات تانية مربوطة بالسجل ده';
  }
  if (/violates not-null|null value/i.test(probe)) {
    return 'فيه خانة مطلوبة فاضية — كمّلها وحاول تاني';
  }
  if (/invalid input syntax|out of range/i.test(probe)) {
    return 'القيمة اللي دخلتها مش مقبولة في الخانة دي';
  }
  if (/network|failed to fetch|load failed/i.test(probe)) {
    return 'الاتصال بالسرفر اتقطع — حاول تاني';
  }
  /* أي حاجة تانية: رسالة عامة بدل ما نرمي إنجليزي على المستخدم. */
  return 'حصل خطأ ومقدرناش نكمّل. جرّب تاني، ولو فضلت المشكلة كلّم مسؤول النظام';
};

/* ---------------------------------------------------------------- القائمة */
const NAV = [
  { group: 'الشغل اليومي', items: [
    { key: 'home', label: 'الرئيسية', icon: 'home' },
    { key: 'my-work', label: 'شغلي', icon: 'worker', perm: 'production.self_assign', hideFor: 'production.order.view' },
    { key: 'foreman', label: 'رئيس العمال', icon: 'package', perm: 'production.assignment.create' },
    { key: 'orders', label: 'أوامر التشغيل', icon: 'scissors', perm: 'production.order.view' },
    { key: 'warehouse', label: 'المخزن', icon: 'store', perm: 'inventory.view' },
    { key: 'help', label: 'المساعدة', icon: 'help' },
  ]},
  { group: 'الحسابات', items: [
    { key: 'customers', label: 'العملاء', icon: 'users', perm: 'customer.view' },
    { key: 'workers', label: 'الصنايعية والحسابات', icon: 'worker', perm: 'employee.view' },
    { key: 'accounts', label: 'الخزنة والبنوك', icon: 'wallet', perm: 'account.view' },
    { key: 'expenses', label: 'المصروفات', icon: 'receipt', perm: 'expense.view' },
    { key: 'suppliers', label: 'الموردين', icon: 'store', perm: 'supplier.view' },
    { key: 'supplies', label: 'المستلزمات', icon: 'supplies', perm: 'inventory.view' },
  ]},
  { group: 'الإدارة', items: [
    { key: 'machines', label: 'الماكينات', icon: 'cog', perm: 'machine.view' },
    { key: 'analytics', label: 'لوحة المدير', icon: 'chart', perm: 'reports.view' },
    { key: 'reports', label: 'التقارير', icon: 'file', perm: 'reports.view' },
    { key: 'users', label: 'المستخدمين والصلاحيات', icon: 'lock', perm: 'system.user.manage' },
    { key: 'import', label: 'استيراد البيانات', icon: 'upload', perm: 'system.user.manage' },
    { key: 'audit', label: 'سجل التعديلات', icon: 'history', perm: 'audit.view' },
    { key: 'errors', label: 'سجل الأخطاء', icon: 'alert', perm: 'audit.view' },
  ]},
];
const TABS = [
  ['home', 'الرئيسية', 'home'], ['foreman', 'التسليم', 'package'],
  ['orders', 'الأوامر', 'scissors'], ['customers', 'العملاء', 'users'], ['more', 'المزيد', 'menu'],
];

let PROFILE = null;
let META = { stages: [], accounts: [], permissions: [], roles: [] };

// The database is the authority; this only decides what the screen offers.
function can(code) {
  if (PROFILE?.is_superuser) return true;
  return (META.granted || []).includes(code);
}

function renderShell(activeKey) {
  const initial = (PROFILE?.display_name || 'م').trim().charAt(0);
  $('#sidebar').innerHTML = `
    <div class="sb-brand">
      <div class="sb-logo">
        <svg viewBox="0 0 24 24" fill="none" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <circle cx="6" cy="6" r="3"></circle><circle cx="6" cy="18" r="3"></circle>
          <path d="M8.1 8.1 20 20M8.1 15.9 20 4"></path>
        </svg>
      </div>
      <div>
        <div class="sb-title">نظام المصنع</div>
      </div>
    </div>
    <div class="sb-nav">
    ${NAV.map((g) => {
      const items = g.items.filter((i) => (!i.perm || can(i.perm))
        && !(i.hideFor && can(i.hideFor)));
      if (!items.length) return '';
      return `<div class="sb-group">${esc(g.group)}</div>
      ${items.map((i) => `
        <a class="sb-link${i.key === activeKey ? ' active' : ''}" href="#${i.key}">
          ${icon(i.icon)}${esc(i.label)}
        </a>`).join('')}`;
    }).join('')}
    </div>
    <div class="sb-foot">
      <div class="sb-avatar">${esc(initial)}</div>
      <div>
        <div class="sb-user">${esc(PROFILE?.display_name || 'المدير')}</div>
        <div class="sb-role">${esc(PROFILE?.is_superuser ? 'مدير النظام' : 'مستخدم')}</div>
      </div>
      <button class="sb-out" id="sbOut" title="خروج">${icon('logout', 15)}</button>
    </div>`;

  $('#tabbar').innerHTML = TABS.map(([k, label, ic]) =>
    `<button data-go="${k}" class="${k === activeKey ? 'active' : ''}">
       ${icon(ic, 20)}${label}</button>`).join('');

  const out = $('#sbOut');
  if (out) out.onclick = signOut;
}

async function signOut() {
  try { await OB.signOut(); } catch (e) { /* الخروج المحلي كفاية */ }
  try { sessionStorage.clear(); } catch (e) { /* التخزين ممكن يكون مقفول */ }
  location.reload();
}

/* ---------------------------------------------------------------- الدخول */
/* أول حاجة بتظهر. مفيش بيانات بتيجي من القاعدة قبل نجاح الدخول. */
function renderLogin() {
  const root = $('#app');
  $('#sidebar').innerHTML = '';
  const tabbar = $('#tabbar');
  if (tabbar) tabbar.innerHTML = '';
  document.body.classList.add('auth-locked');

  root.innerHTML = `
    <div class="login-wrap">
      <form class="login-card" id="loginForm" autocomplete="on">
        <div class="login-brand">
          <div class="login-logo">${icon('scissors', 28)}</div>
          <h1>نظام المصنع</h1>
          <p>سجّل دخولك عشان تكمّل</p>
        </div>
        <label for="lgUser">اسم المستخدم</label>
        <input id="lgUser" name="username" autocapitalize="none" autocorrect="off"
               spellcheck="false" dir="ltr" required>
        <label for="lgPass">كلمة السر</label>
        <input id="lgPass" name="password" type="password" dir="ltr" required>
        <div class="login-err" id="lgErr" role="alert"></div>
        <button class="login-btn" id="lgBtn" type="submit">دخول</button>
        <p class="login-foot">لو مش عندك حساب، كلّم مدير النظام.</p>
      </form>
    </div>`;

  const form = $('#loginForm');
  const err = $('#lgErr');
  const btn = $('#lgBtn');

  form.onsubmit = async (e) => {
    e.preventDefault();
    err.textContent = '';
    const username = $('#lgUser').value.trim();
    const password = $('#lgPass').value;
    if (!username || !password) { err.textContent = 'اكتب اسم المستخدم وكلمة السر'; return; }
    btn.disabled = true;
    const label = btn.textContent;
    btn.textContent = 'جاري الدخول...';
    try {
      await OB.signIn(username, password);
      location.reload();
    } catch (ex) {
      const m = String(ex.message || '');
      err.textContent = /invalid|credentials|400/i.test(m)
        ? 'اسم المستخدم أو كلمة السر غلط'
        : 'تعذر الدخول: ' + m;
      btn.disabled = false;
      btn.textContent = label;
    }
  };

  $('#lgUser').focus();
}

/* ---------------------------------------------------------------- عناصر */
function tbl(cols, rows, emptyText, emptyIcon, foot) {
  if (!rows || !rows.length) {
    return `<div class="tbl-wrap">${emptyIcon
      ? emptyState(emptyIcon, emptyText || 'مفيش بيانات')
      : `<div class="empty">${esc(emptyText || 'مفيش بيانات')}</div>`}</div>`;
  }
  return `<div class="tbl-wrap"><table class="rtable">
    <thead><tr>${cols.map((c) => `<th class="${c.num ? 'th-num' : ''}">${esc(c.label)}</th>`).join('')}</tr></thead>
    <tbody>${rows.map((r) => `<tr>${cols.map((c) => {
      const v = c.render ? c.render(r) : esc(r[c.key] == null ? '—' : r[c.key]);
      return `<td data-label="${esc(c.label)}" class="${c.num ? 'num' : ''}${c.wrap ? ' wrap' : ''}">${v}</td>`;
    }).join('')}</tr>`).join('')}</tbody>
    ${foot && foot.length ? `<tfoot>${foot.map((cells) => `<tr>${cells.map((v, i) =>
      `<td class="${cols[i] && cols[i].num ? 'num' : ''}">${v}</td>`).join('')}</tr>`).join('')}</tfoot>` : ''}
  </table></div>`;
}

/* Stage codes live in the DB; the UI always speaks Arabic. */
let STAGE_NAMES = {};
const stageAr = (code) => (code ? (STAGE_NAMES[code] || code) : '—');
/* أسماء المراحل اللي في نفس صفوف القالب، لأن كود المرحلة ممكن يكون اسم بديل
   (stage1) مش موجود في خريطة المراحل العامة. */
const depListIn = (deps, rows) => {
  const byCode = new Map(rows.map((r) => [r.stage_code, r.name_ar]));
  const list = Array.isArray(deps) ? deps : [];
  return list.length
    ? list.map((c) => byCode.get(c) || stageAr(c)).join('، ')
    : 'من البداية';
};

/* One bundle as one line of text: code, size, colour (only when there is one), pieces. */
const bundleLabel = (q) => `${q.bundle_code} — ${q.size}`
  + (q.colour ? ' · ' + colourAr(q.colour_label || q.colour) : '')
  + ` (${num(q.quantity)})`;

/* An order cut by size alone has no colour; never show an empty cell. */
const colourAr = (v) => (v == null || String(v).trim() === '' ? '—' : String(v));

/* XS → S → M → L → XL … so bundles read in a familiar order. */
const SIZE_ORDER = ['XXS', 'XS', 'S', 'M', 'L', 'XL', 'XXL', '2XL', '3XL', '4XL', '5XL', '6XL'];
const sizeRank = (s) => {
  const i = SIZE_ORDER.indexOf(String(s || '').trim().toUpperCase());
  if (i >= 0) return i;
  return /^\d+$/.test(String(s || '').trim()) ? 100 + Number(s) : 90;
};
const sizeCmp = (a, b) => sizeRank(a) - sizeRank(b) || String(a).localeCompare(String(b));

/* Bundle order: colours first (when the order has any), then sizes within each. */
function sortBundles(rows) {
  return rows.slice().sort((a, b) => {
    const ca = a.colour || '', cb = b.colour || '';
    if (ca !== cb) return ca.localeCompare(cb, 'ar');
    return sizeCmp(a.size, b.size) || String(a.code).localeCompare(String(b.code));
  });
}

/* Group bundles for display: by colour then size when colours exist, else by size. */
function groupBundles(rows) {
  const hasColour = rows.some((b) => b.colour);
  const groups = new Map();
  rows.forEach((b) => {
    const key = hasColour ? `${b.colour}||${b.size}` : b.size;
    if (!groups.has(key)) {
      groups.set(key, {
        colour: hasColour ? (b.colour || null) : null, size: b.size,
        colour_label: hasColour ? (b.colour_label || b.colour || null) : null,
        bundles: [], quantity: 0, first_code: b.first_code, last_code: b.last_code,
      });
    }
    const g = groups.get(key);
    g.bundles.push(b);
    g.quantity += Number(b.quantity);
    if (b.first_code && (!g.first_code || b.first_code < g.first_code)) g.first_code = b.first_code;
    if (b.last_code && (!g.last_code || b.last_code > g.last_code)) g.last_code = b.last_code;
  });
  const list = [...groups.values()];
  list.sort((a, b) => (a.colour || '').localeCompare(b.colour || '', 'ar') || sizeCmp(a.size, b.size));
  return { hasColour, groups: list };
}

const STATUS = {
  open: ['chip-open', 'مفتوح'], completed: ['chip-done', 'مكتمل'], cancelled: ['chip-bad', 'ملغي'],
  pending: ['chip-idle', 'لسه'], in_progress: ['chip-warn', 'شغال'], done: ['chip-done', 'خلص'],
  finished: ['chip-done', 'جاهز'], delivered: ['chip-done', 'اتسلّم'],
  held: ['chip-warn', 'موقوفة'],
};

/* Movement / warehouse kinds are stored as English codes. */
const MOVES = {
  receive: 'استلام قماش', cut: 'قص', issue: 'صرف', return: 'مرتجع للعميل',
  in: 'دخول', out: 'خروج', adjust: 'تسوية', transfer: 'تحويل',
  purchase: 'شراء', customer_receipt: 'استلام من عميل',
  transfer_in: 'تحويل وارد', transfer_out: 'تحويل صادر', adjustment: 'تسوية جرد',
  receipt: 'استلام', consumption: 'صرف', opening: 'رصيد افتتاحي',
};
const moveAr = (m) => (m ? (MOVES[m] || m) : '—');
const WAREHOUSE_KINDS = {
  main: 'رئيسي', customer: 'عميل', factory: 'مصنع', scrap: 'هالك',
  customer_fabric: 'قماش العملاء', factory_consumables: 'مستلزمات المصنع',
  finished_goods: 'التام', raw_materials: 'خامات',
  customer_supplies: 'مستلزمات العملاء', returns: 'مرتجعات',
};
const warehouseKindAr = (k) => (k ? (WAREHOUSE_KINDS[k] || k) : '—');

const RETURN_DISP = { rework: 'يتعاد تشغيله', scrap: 'يتعدم', stock: 'يرجع للمخزن' };
const returnDispAr = (d) => (d ? (RETURN_DISP[d] || d) : '—');

/* Must match items_category_check exactly — anything outside this set is
   rejected by the database with 23514. */
const ITEM_CATEGORIES = {
  fabric: 'قماش', thread: 'خيوط', button: 'أزرار', zipper: 'سحابات',
  lining: 'بطانة', packaging: 'تغليف', spare_part: 'قطعة غيار', other: 'أخرى',
};
const itemCategoryAr = (c) => (c ? (ITEM_CATEGORIES[c] || c) : '—');

/* Must match financial_transactions_category_check exactly — anything outside
   this set is rejected by the database with 23514. */
const TXN_CATEGORIES = {
  expense: 'مصروف',
  purchase: 'شراء مستلزمات',
  customer_payment: 'تحصيل من عميل',
  worker_payment: 'صرف أجر صنايعي',
  transfer: 'تحويل',
  manual: 'حركة يدوية',
  opening: 'رصيد افتتاحي',
  reversal: 'عكس حركة',
  salary: 'مرتبات',
};
const txnCategoryAr = (c) => (c ? (TXN_CATEGORIES[c] || c) : '—');
/* بنود مصروفات المصنع زي المرجع — بتتستخدم كاقتراحات في الفلتر والفورم.
   الواجهة عربية بالكامل، فمفيش أكواد إنجليزية بتتعرض جنب اسم البند. */
const EXPENSE_CATS = [
  'كهربا', 'مياه', 'إيجار', 'صيانة', 'نقل وشحن',
  'مرتبات إدارية', 'بوفيه ونظافة', 'أخرى',
];
const EXPENSE_NAMES = EXPENSE_CATS;
/* نفس البند بيتكتب بأشكال مختلفة (كهربا/كهرباء) — التطبيع بيمنع
   ما يظهرش البند مرتين في الفلتر أو في عدّ البنود. */
const normCat = (c) => String(c || '').trim()
  .replace(/[أإآ]/g, 'ا').replace(/ى/g, 'ي')
  .replace(/ة$/, 'ه').replace(/[ء]$/, '').replace(/\s+/g, ' ');
const catLabel = (c) => {
  const hit = EXPENSE_CATS.find((x) => normCat(x) === normCat(c));
  return hit || c;
};
/* البنود اللي بتتحسب شحن في تاب التكلفة. الفورم بيكتب «نقل وشحن» و«شحن»
   الاتنين، فلازم الاتنين يتطابقوا بدل ما الشحن يفضل صفر. */
const SHIPPING_CATS = ['شحن', 'نقل وشحن'];
const categoryOptions = (selected) => Object.entries(TXN_CATEGORIES).map(([k, v]) =>
  `<option value="${k}"${k === selected ? ' selected' : ''}>${v}</option>`).join('');
/* ---------------------------------------------------------------- أيقونات */
/* مسارات بنفس نمط المرجع (خطوط 24×24، سماكة 1.75، أطراف مدوّرة).
   الإيموجي بتختلف من جهاز لجهاز وبتطلع ملوّنة وسط واجهة هادية — الخطوط
   بتاخد اللون من النص، فبتشتغل مع الحالات (نشط/موقوف) من غير كود زيادة. */
const ICONS = {
  home: '<path d="M3 10.5 12 3l9 7.5"/><path d="M5.5 9.5V20h13V9.5"/><path d="M9.5 20v-5.5h5V20"/>',
  package: '<path d="M12 2.8 20.5 7v10L12 21.2 3.5 17V7z"/><path d="M3.5 7 12 11.2 20.5 7"/><path d="M12 11.2v10"/>',
  scissors: '<circle cx="6" cy="6" r="2.6"/><circle cx="6" cy="18" r="2.6"/><path d="M8.1 8.1 20 20M8.1 15.9 20 4"/>',
  store: '<path d="M3.5 9.5V20h17V9.5"/><path d="M2 9.5 4.5 4h15L22 9.5a3 3 0 0 1-5 1 3 3 0 0 1-5 0 3 3 0 0 1-5 0 3 3 0 0 1-5-1z"/><path d="M9.5 20v-6h5v6"/>',
  help: '<circle cx="12" cy="12" r="9"/><path d="M9.5 9.5a2.6 2.6 0 1 1 3.4 2.5c-.6.2-.9.8-.9 1.4v.4"/><path d="M12 17.2h.01"/>',
  users: '<circle cx="9" cy="8" r="3.2"/><path d="M2.8 20c0-3.4 2.8-5.6 6.2-5.6s6.2 2.2 6.2 5.6"/><path d="M16.5 5.2a3.2 3.2 0 0 1 0 6.1"/><path d="M17.8 14.6c2.1.5 3.4 2.1 3.4 4.4"/>',
  worker: '<path d="M4 13a8 8 0 0 1 16 0"/><path d="M2.8 13h18.4"/><path d="M9.5 13v3.5a2.5 2.5 0 0 0 5 0V13"/><path d="M12 5V3.2"/>',
  wallet: '<path d="M3.5 7.5A2.5 2.5 0 0 1 6 5h11.5A2.5 2.5 0 0 1 20 7.5v9A2.5 2.5 0 0 1 17.5 19H6a2.5 2.5 0 0 1-2.5-2.5z"/><path d="M3.5 9.5h17"/><circle cx="16.5" cy="14" r="1.1"/>',
  receipt: '<path d="M5.5 3h13v18l-2.2-1.6-2.2 1.6-2.1-1.6-2.2 1.6-2.1-1.6L5.5 21z"/><path d="M9 8h6M9 12h6M9 16h3.5"/>',
  supplies: '<path d="M8.5 3.5h7v3h-7z"/><path d="M6 6.5h12v14H6z"/><path d="M10 11.5h4M12 9.5v4"/>',
  cog: '<circle cx="12" cy="12" r="3.2"/><path d="M12 2.8v2.4M12 18.8v2.4M4.6 7.2l2 1.2M17.4 15.6l2 1.2M4.6 16.8l2-1.2M17.4 8.4l2-1.2"/>',
  chart: '<path d="M4 20V4"/><path d="M4 20h16"/><path d="M8.5 20v-6.5M13 20V8.5M17.5 20v-9.5"/>',
  file: '<path d="M6 3h7.5L19 8.5V21H6z"/><path d="M13.5 3v5.5H19"/><path d="M9.5 13h7M9.5 16.5h4.5"/>',
  lock: '<rect x="4.5" y="10.5" width="15" height="10.5" rx="2"/><path d="M8 10.5V7.8a4 4 0 0 1 8 0v2.7"/><path d="M12 15v2.2"/>',
  upload: '<path d="M12 16.5V4.5"/><path d="M7.5 9 12 4.5 16.5 9"/><path d="M4.5 15v4.5h15V15"/>',
  history: '<path d="M3.8 12a8.2 8.2 0 1 0 2.5-5.9"/><path d="M3.5 4v4.2h4.2"/><path d="M12 8v4.4l3.2 1.9"/>',
  camera: '<path d="M3.5 8.5h3l1.6-2.4h7.8L17.5 8.5h3v11h-17z"/><circle cx="12" cy="14" r="3.4"/>',
  printer: '<path d="M7 8.5V3.5h10v5"/><rect x="3.5" y="8.5" width="17" height="7.5" rx="2"/><path d="M7 16h10v4.5H7z"/>',
  tag: '<path d="M12.6 3.2H21v8.4l-9.2 9.2-8.4-8.4z"/><circle cx="16.8" cy="7.2" r="1.3"/>',
  pencil: '<path d="M4 20h4L20 8l-4-4L4 16z"/><path d="M14.5 5.5 18.5 9.5"/>',
  return: '<path d="M9 5.5 4.5 10 9 14.5"/><path d="M4.5 10h9.5a5 5 0 0 1 0 10H11"/>',
  check: '<path d="M4.5 12.5 9.5 17.5 19.5 6.5"/>',
  menu: '<path d="M4 7h16M4 12h16M4 17h16"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  search: '<circle cx="10.5" cy="10.5" r="6.5"/><path d="M15.4 15.4 20.5 20.5"/>',
  close: '<path d="M6 6l12 12M18 6 6 18"/>',
  alert: '<path d="M12 3.5 21.5 20.5h-19z"/><path d="M12 9.5v4.6"/><path d="M12 17.4h.01"/>',
  truck: '<path d="M2.5 6.5h10.5v10H2.5z"/><path d="M13 10h4l3 3v3.5h-7z"/><circle cx="6.5" cy="18.5" r="1.8"/><circle cx="16.5" cy="18.5" r="1.8"/>',
  chevron: '<path d="M14.5 6 8.5 12l6 6"/>',
  arrow: '<path d="M20 12H4.5"/><path d="M10 5.5 4 12l6 6.5"/>',
  logout: '<path d="M9.5 4.5H5v15h4.5"/><path d="M14 8l4 4-4 4"/><path d="M18 12H9.5"/>',
  barcode: '<path d="M3.5 5.5v13M6.5 5.5v13M10 5.5v13M13.5 5.5v13M16.5 5.5v13M20.5 5.5v13"/>',
  box: '<path d="M4 7.5 12 3.5l8 4v9l-8 4-8-4z"/><path d="M4 7.5 12 11.5l8-4"/>',
  clock: '<circle cx="12" cy="12" r="8.5"/><path d="M12 7.5V12l3 1.8"/>',
};

/* أيقونة داخل النص: بترث الحجم من حجم الخط لو مفيش مقاس. */
const icon = (name, size) => {
  const d = ICONS[name] || ICONS.box;
  return `<svg class="ico-svg" viewBox="0 0 24 24" fill="none" stroke="currentColor"
    stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"
    ${size ? `style="width:${size}px;height:${size}px"` : ''} aria-hidden="true">${d}</svg>`;
};

/* زر بأيقونة في الأول. الأيقونة لوحدها مش مفهومة، والنص لوحده مش سريع —
   الاتنين مع بعض. */
const btnIcon = (name, label, cls) => `<span class="ico-svg-wrap">${icon(name, 18)}</span>${esc(label)}`;

/* رأس صفحة موحّد: العنوان والشروح على اليمين، الأزرار على الشمال. */
const pageHead = (title, sub, actions) => `
  <div class="phead">
    <div><h1>${esc(title)}</h1>${sub ? `<p class="sub">${esc(sub)}</p>` : ''}</div>
    ${actions ? `<div class="phead-acts">${actions}</div>` : ''}
  </div>`;

/* حالة الفراغ بتيقول للمستخدم يعمل إيه، مش بس إن مفيش بيانات. */
const emptyState = (iconName, title, hint) => `
  <div class="empty">
    <div class="empty-ico">${icon(iconName, 22)}</div>
    <div><b>${esc(title)}</b></div>
    ${hint ? `<div class="hint" style="margin-top:4px">${esc(hint)}</div>` : ''}
  </div>`;

/* فلتر مقسّم زي المرجع: خيار واحد ظاهر كنشط. */
const segFilter = (name, options, active) => `
  <div class="seg" role="group">
    ${options.map(([k, label]) => `<button data-seg="${esc(name)}" data-val="${esc(k)}"
      aria-pressed="${k === active}">${esc(label)}</button>`).join('')}
  </div>`;

/* بيربط كل أزرار الفلتر اللي في الصفحة الحالية بمستدعى واحد. */
const bindSeg = (name, onChange) => {
  app.querySelectorAll(`[data-seg="${name}"]`).forEach((b) => {
    b.onclick = () => onChange(b.dataset.val);
  });
};

/* هيكل عظمي بشكل الصفحة اللي جاية، عشان ما يحصلش قفزة في التخطيط. */
const skeleton = (kind) => {
  if (kind === 'cards') {
    return `<div class="grid g4">${'<div class="skel" style="height:78px;border-radius:.75rem"></div>'.repeat(4)}</div>`;
  }
  const rows = '<div class="skel skel-line"></div>'.repeat(6);
  return `<div class="card"><div class="skel skel-line" style="width:35%;height:16px"></div>
    <div style="margin-top:14px">${rows}</div></div>`;
};

/* ---------------------------------------------------------------- تنبيهات */
/* alert() بيقفل الواجهة كلها ويبان إنه بتاع المتصفح مش بتاع التطبيق.
   التنبيه الجانبي بيمشي مع باقي الواجهة، وبيختفي لوحده. */
function toast(message, kind) {
  let box = $('#toasts');
  if (!box) {
    box = document.createElement('div');
    box.id = 'toasts';
    box.className = 'toasts';
    box.setAttribute('role', 'status');
    box.setAttribute('aria-live', 'polite');
    document.body.appendChild(box);
  }
  const t = document.createElement('div');
  t.className = `toast toast-${kind || 'ok'}`;
  t.innerHTML = `<span class="toast-ico">${icon(kind === 'err' ? 'alert' : 'check', 16)}</span>
    <span>${esc(message)}</span>`;
  box.appendChild(t);

  const close = () => {
    t.classList.add('toast-out');
    setTimeout(() => t.remove(), 200);
  };
  t.onclick = close;
  setTimeout(close, kind === 'err' ? 6500 : 3800);
}

/* نفس توقيع alert عشان الاستبدال يبقى ميكانيكي وآمن. */
const notify = (msg) => toast(msg, 'ok');
const notifyErr = (msg) => toast(msg, 'err');

/* الطبقة بتحمّل 500 صف كحد أقصى. لو فيه أكتر، بدل ما الصف الزايد يختفي
   من غير ما حد يحس، بنقول للمستخدم إن القايمة مقطوعة. */
window.addEventListener('ob:truncated', () => {
  toast('القايمة كبيرة — الظاهر أول 2000 سطر بس. ضيّق بالفلتر عشان تشوف الباقي.', 'err');
});

/* الزرار بيقفل نفسه وقت الإرسال عشان الضغط مرتين مايعملش عمليتين. */
async function withBusy(btn, label, fn) {
  if (!btn) return fn();
  const original = btn.innerHTML;
  btn.disabled = true;
  btn.setAttribute('aria-busy', 'true');
  if (label) btn.innerHTML = `<span class="spin"></span>${esc(label)}`;
  try {
    return await fn();
  } finally {
    btn.disabled = false;
    btn.removeAttribute('aria-busy');
    btn.innerHTML = original;
  }
}

const statusAr = (s) => (s ? (STATUS[s] || [null, s])[1] : '—');

const chip = (s) => {
  const [cls, label] = STATUS[s] || ['chip-idle', s || '—'];
  return `<span class="chip ${cls}">${esc(label)}</span>`;
};

function loading() { app.innerHTML = '<div class="empty">بيحمّل…</div>'; }
function fail(e) {
  /* أي خطأ بيوقف شاشة بيتسجّل، مش بس اللي جوه rpc. ده اللي بيخلي السجل
     اليومي شامل: المستخدم شاف «ظهر خطأ»، والسجل عنده السبب. */
  try { OB.logError((e && e.code) || 'E_UNKNOWN', (location.hash || '').slice(1).split('/')[0], 'render', humanError(e)); } catch (_) { /* التسجيل ما بيعطّلش الشاشة */ }
  app.innerHTML = `<div class="err">${esc(humanError(e))}</div>
    <button class="btn btn-ghost" onclick="location.reload()">إعادة تحميل</button>`;
}
const go = (h) => { location.hash = h; };

/* نموذج تعديل بسيط: بيرجّع قيم الحقول أو null لو المستخدم قفل.
   الحقول: {key, label, value, type?} */
/* الحقول اللي عليها required لازم تتكتب. التحقق في المتصفح بيرفض الإرسال
   ويوريك رسالة عربية بدل ما تبعت قيمة فاضية للسرفر وترجع بخطأ مش مفهوم. */
function formDialog(title, fields) {
  return new Promise((resolve) => {
    const mask = document.createElement('div');
    mask.className = 'mask';
    const field = (f) => {
      const dateInput = `<input class="input date-in" id="fd-${esc(f.key)}" name="${esc(f.key)}"
          type="text" inputmode="numeric" autocomplete="off" dir="ltr" maxlength="10"
          placeholder="يوم/شهر/سنة" value="${esc(formatDmy(f.value))}" ${f.required ? 'required' : ''}>`;
      return `<div class="field">
        <label class="label" for="fd-${esc(f.key)}">${esc(f.label)}</label>
        ${f.type === 'dmy' ? dateInput : f.options ? `<select class="input" id="fd-${esc(f.key)}" name="${esc(f.key)}">
          ${f.options.map((o) => `<option value="${esc(o.value)}"
            ${String(o.value) === String(f.value ?? '') ? 'selected' : ''}>${esc(o.label)}</option>`).join('')}
        </select>` : f.type === 'textarea' ? `<textarea class="input" id="fd-${esc(f.key)}" name="${esc(f.key)}"
          rows="3" ${f.required ? 'required' : ''}>${esc(f.value ?? '')}</textarea>` : `<input class="input" id="fd-${esc(f.key)}" name="${esc(f.key)}"
          type="${esc(f.type || 'text')}" value="${esc(f.value ?? '')}"
          ${f.dir ? `dir="${esc(f.dir)}"` : ''}
          ${f.min !== undefined ? `min="${esc(String(f.min))}"` : ''}
          ${f.step !== undefined ? `step="${esc(String(f.step))}"` : ''}
          ${f.placeholder ? `placeholder="${esc(f.placeholder)}"` : ''}
          ${f.required ? 'required' : ''}>`}
        ${f.hint ? `<div class="hint">${esc(f.hint)}</div>` : ''}
      </div>`;
    };

    /* الحقول المتجاورة اللي عليها half بتتجوّز اتنين اتنين في صف واحد،
       زي نوافذ المرجع؛ الباقي بعرض النافذة. */
    let body = '';
    for (let i = 0; i < fields.length; i += 1) {
      const f = fields[i];
      const next = fields[i + 1];
      if (f.half && next && next.half) {
        body += `<div class="modal-grid two">${field(f)}${field(next)}</div>`;
        i += 1;
      } else body += field(f);
    }

    mask.innerHTML = `<form class="modal">
      <div class="modal-head">
        <h3>${esc(title)}</h3>
        <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
      </div>
      ${body}
      <div class="acts">
        <button type="submit" class="btn btn-primary">حفظ</button>
        <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
      </div>
    </form>`;
    document.body.appendChild(mask);

    const form = mask.querySelector('form');
    const close = (val) => { mask.remove(); resolve(val); };

    form.onsubmit = (e) => {
      e.preventDefault();
      const out = {};
      for (const f of fields) {
        const raw = form.elements[f.key].value.trim();
        if (f.type !== 'dmy') { out[f.key] = raw; continue; }
        if (!raw) { out[f.key] = ''; continue; }
        const iso = parseDmy(raw);
        if (!iso) {
          notifyErr(`${f.label}: اكتب التاريخ يوم/شهر/سنة — مثال 05/03/2026`);
          form.elements[f.key].focus();
          return;
        }
        out[f.key] = iso;
      }
      close(out);
    };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
    form.elements[fields[0].key].focus();
  });
}

/* Escape على مستوى المستند: التركيز جوه <select> بيبلع المفتاح قبل ما
   يوصل للماسك، فبنقفل آخر نافذة مفتوحة من هنا. */
document.addEventListener('keydown', (e) => {
  if (e.key !== 'Escape') return;
  const masks = document.querySelectorAll('.mask');
  if (!masks.length) return;
  const top = masks[masks.length - 1];
  top.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: false }));
});

/* رسالة المتصفح الافتراضية إنجليزي ("Please fill out this field").
   بقت عربية عشان الشاشة كلها عربي. */
document.addEventListener('invalid', (e) => {
  const el = e.target;
  if (!el || !el.validity) return;
  if (el.validity.valueMissing) el.setCustomValidity('اكتب القيمة هنا');
  else if (el.validity.rangeUnderflow) el.setCustomValidity(`أقل قيمة مسموحة ${el.min}`);
  else if (el.validity.badInput) el.setCustomValidity('اكتب رقم صحيح');
  else el.setCustomValidity('');
}, true);

document.addEventListener('input', (e) => {
  if (e.target && e.target.setCustomValidity) e.target.setCustomValidity('');
}, true);

/* ============================================================================
   الباركود — Code128B بحساب التحقق، مرسوم SVG
   ========================================================================== */
const C128 = ('212222,222122,222221,121223,121322,131222,122213,122312,132212,221213,' +
  '221312,231212,112232,122132,122231,113222,123122,123221,223211,221132,' +
  '221231,213212,223112,312131,311222,321122,321221,312212,322112,322211,' +
  '212123,212321,232121,111323,131123,131321,112313,132113,132311,211313,' +
  '231113,231311,112133,112331,132131,113123,113321,133121,313121,211331,' +
  '231131,213113,213311,213131,311123,311321,331121,312113,312311,332111,' +
  '314111,221411,431111,111224,111422,121124,121421,141122,141221,112214,' +
  '112412,122114,122411,142112,142211,241211,221114,413111,241112,134111,' +
  '111242,121142,121241,114212,124112,124211,411212,421112,421211,212141,' +
  '214121,412121,111143,111341,131141,114113,114311,411113,411311,113141,' +
  '114131,311141,411131,211412,211214,211232,2331112').split(',');

/* يرجّع مصفوفة أطوال: بار، فراغ، بار، فراغ… */
function code128B(text) {
  const codes = [104];
  for (const ch of String(text)) {
    const c = ch.charCodeAt(0);
    if (c < 32 || c > 126) continue;
    codes.push(c - 32);
  }
  let sum = 104;
  codes.forEach((c, i) => { if (i > 0) sum += c * i; });
  codes.push(sum % 103);
  codes.push(106);

  const widths = [];
  codes.forEach((c) => {
    for (const d of C128[c]) widths.push(Number(d));
  });
  return widths;
}

/* باركود SVG. العرض بيتحسب من عدد الوحدات عشان يفضل مقروء. */
function barcodeSVG(text, opts) {
  const o = Object.assign({ height: 46, unit: 1.7, quiet: 10 }, opts || {});
  const widths = code128B(text);
  const totalUnits = widths.reduce((a, b) => a + b, 0);
  const w = totalUnits * o.unit + o.quiet * 2;
  let x = o.quiet;
  let bars = '';
  widths.forEach((wid, i) => {
    const px = wid * o.unit;
    if (i % 2 === 0) bars += `<rect x="${x.toFixed(2)}" y="0" width="${px.toFixed(2)}" height="${o.height}" fill="#000"/>`;
    x += px;
  });
  return `<svg class="barcode" width="${w.toFixed(0)}" height="${o.height}" viewBox="0 0 ${w.toFixed(0)} ${o.height}"
    xmlns="http://www.w3.org/2000/svg" role="img" aria-label="باركود ${esc(text)}">
    <rect width="100%" height="100%" fill="#fff"/>${bars}</svg>`;
}

/* ============================================================================
   PDF — بنطبع مستند في نافذة مستقلة، والمتصفح بيحوّله PDF بحفظ الصفحة
   ========================================================================== */
function printDoc(title, bodyHtml, opts) {
  const o = Object.assign({ back: '#faf8f4' }, opts || {});
  const w = window.open('', '_blank');
  if (!w) { notify('المتصفح منع فتح النافذة — اسمح بالنوافذ المنبثقة عشان تطبع'); return; }
  w.document.write(`<!DOCTYPE html><html lang="ar" dir="rtl"><head><meta charset="utf-8">
  <title>${esc(title)}</title>
  <style>
    @page{size:A4;margin:14mm}
    *{box-sizing:border-box}
    body{margin:0;font-family:"Times New Roman",Times,serif;color:#1c2430;background:#fff;
      font-size:13px;line-height:1.55}
    .sheet{max-width:190mm;margin:0 auto;padding:6mm 0}
    header.doc{display:flex;justify-content:space-between;align-items:flex-start;
      border-bottom:2px solid #0f5c50;padding-bottom:10px;margin-bottom:14px}
    .doc-brand{display:flex;gap:10px;align-items:center}
    .doc-logo{width:40px;height:40px;border-radius:8px;background:#0f5c50;color:#fff;
      display:grid;place-items:center;font-weight:700;font-size:18px}
    .doc-name{font-size:18px;font-weight:700}
    .doc-meta{font-size:11px;color:#4a5566}
    h1.doc-title{font-size:19px;margin:0 0 2px}
    .doc-code{font-size:12px;color:#4a5566}
    .party{display:flex;gap:24px;flex-wrap:wrap;margin:14px 0}
    .party div{font-size:12px}
    .party b{display:block;font-size:11px;color:#636c7d;font-weight:700;margin-bottom:2px}
    table{width:100%;border-collapse:collapse;margin-top:8px;font-size:12px}
    th,td{border:1px solid var(--line-strong);padding:6px 8px;text-align:start}
    th{background:${o.back};font-size:11px}
    td.num,th.num{text-align:end}
    tfoot td{font-weight:700;background:${o.back}}
    .totals{margin-top:10px;margin-inline-start:auto;width:62%}
    .totals tr td{border:none;padding:3px 8px}
    .totals tr td:last-child{text-align:end;font-variant-numeric:tabular-nums}
    .totals tr.grand td{border-top:1.5px solid #1c2430;font-size:14px;font-weight:700;padding-top:6px}
    .sign{display:flex;justify-content:space-between;margin-top:34px;font-size:12px}
    .sign div{width:42%;border-top:1px dashed var(--dash);padding-top:6px;text-align:center;color:var(--ink-soft)}
    .foot{margin-top:22px;font-size:10px;color:#636c7d;text-align:center;border-top:1px solid #e3ded3;padding-top:8px}
    .bar-area{text-align:center;margin-top:14px}
    .bar-area svg{max-width:100%}
    @media print{ .noprint{display:none!important} }
    .toolbar{position:fixed;top:10px;inset-inline-start:10px;display:flex;gap:8px;z-index:9}
    .toolbar button{font-family:inherit;font-size:13px;font-weight:700;padding:8px 14px;
      border-radius:8px;border:1px solid #0f5c50;background:#0f5c50;color:#fff;cursor:pointer}
    .toolbar button.alt{background:#fff;color:#0f5c50}
  </style></head><body>
  <div class="toolbar noprint">
    <button onclick="window.print()">طباعة / حفظ PDF</button>
    <button class="alt" onclick="window.close()">إغلاق</button>
  </div>
  <div class="sheet">${bodyHtml}</div>
  </body></html>`);
  w.document.close();
  w.focus();
}

const docHeader = (title, code) => `
  <header class="doc">
    <div class="doc-brand">
      <div class="doc-logo">م</div>
      <div>
        <div class="doc-name">مصنع الملابس</div>
        <div class="doc-meta">نظام المصنع · تشغيل وإنتاج</div>
      </div>
    </div>
    <div style="text-align:end">
      <h1 class="doc-title">${esc(title)}</h1>
      ${code ? `<div class="doc-code">${esc(code)}</div>` : ''}
      <div class="doc-meta">${dateAr(new Date().toISOString())}</div>
    </div>
  </header>`;

/* ============================================================================
   الرئيسية
   ========================================================================== */
/* أول يوم في الشهر — أساس كل التقارير الدورية في المرجع. */
const monthStart = () => {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-01`;
};
/* بداية الأسبوع (السبت) — الرئيسية في المرجع بتقيس إنتاج الصنايعية بالأسبوع. */
const weekStart = () => {
  const d = new Date();
  d.setDate(d.getDate() - ((d.getDay() + 1) % 7));
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};
const todayISO = () => new Date().toISOString().slice(0, 10);
const daysBetween = (from, to) => {
  if (!from) return 0;
  const a = new Date(String(from).slice(0, 10) + 'T00:00:00');
  const b = new Date(String(to).slice(0, 10) + 'T00:00:00');
  return Math.floor((b - a) / 86400000);
};

async function pageHome() {
  loading();
  const since = weekStart();
  const [orders, workers, accounts, stages, cashTxns] = await Promise.all([
    view('orders'), view('workers'), view('accounts'),
    view('order_stages'), view('cash'),
  ]);

  const open = orders.filter((o) => o.status === 'open');
  const openPieces = open.reduce((s, o) => s + Number(o.quantity), 0);
  const due = workers.reduce((s, w) => s + Number(w.remaining_due), 0);
  const cash = accounts.reduce((s, a) => s + Number(a.balance), 0);
  /* مدفوعات العملاء مخزّنة بالسالب لأنها بتخرج من الخزنة. */
  const collectedFromCustomers = cashTxns
    .filter((t) => t.category === 'customer_payment' && !t.reverses_id)
    .reduce((s, t) => s + Math.abs(Number(t.amount || 0)), 0);

  /* مستحقات العملاء = قيمة المسلَّم ناقص التحصيلات. مفيش فواتير لسه،
     فالمسلَّم × سعر القطعة هو المستحق، ومدفوعات العملاء بتتخصم منه. */
  const deliveredValue = orders.reduce(
    (s, o) => s + Number(o.delivered_quantity || 0) * Number(o.piece_price || 0), 0);
  const receivables = Math.max(0, deliveredValue - collectedFromCustomers);

  /* المراحل المتأخرة: ميعادها فات والمقبول لسه أقل من المطلوب. */
  const late = stages
    .filter((s) => s.due_date && daysBetween(s.due_date, todayISO()) > 0)
    .filter((s) => Number(s.accepted_qty) < Number(s.cut_quantity || 0))
    .map((s) => ({ ...s, lateDays: daysBetween(s.due_date, todayISO()) }))
    .sort((a, b) => b.lateDays - a.lateDays);

  const byOrder = new Map(orders.map((o) => [o.id, o]));

  const quick = [
    can('production.receive') ? `<a class="btn btn-ghost" href="#foreman">
        ${btnIcon('package', 'تسليم واستلام')}</a>` : '',
    can('production.order.create') ? `<a class="btn btn-primary" href="#order-new">
        ${btnIcon('scissors', 'أمر جديد')}</a>` : '',
    can('production.fabric.receive') ? `<a class="btn btn-ghost" href="#warehouse">
        ${btnIcon('store', 'استلام قماش')}</a>` : '',
  ].filter(Boolean).join('');

  app.innerHTML = `
    ${pageHead(`أهلاً ${PROFILE?.display_name || ''}`, `النهارده ${dateAr(todayISO())}`, quick)}

    <div class="kpis">
      <div class="kpi"><div class="lbl">أوامر مفتوحة</div>
        <div class="val">${num(open.length)}</div></div>
      <div class="kpi"><div class="lbl">قطع في الأوامر المفتوحة</div>
        <div class="val">${num(openPieces)}</div></div>
      <div class="kpi"><div class="lbl">مستحقات على العملاء</div>
        <div class="val">${amount(receivables)}</div></div>
      ${can('account.view') ? `<div class="kpi"><div class="lbl">رصيد الخزنة والبنوك</div>
        <div class="val">${amount(cash)}</div></div>` : ''}
      ${can('worker.financial.view') ? `<div class="kpi"><div class="lbl">مستحق للصنايعية</div>
        <div class="val">${amount(due)}</div></div>` : ''}
    </div>

    ${late.length ? `<section class="card">
        <div class="alerts-head"><h2 style="margin:0">تنبيهات</h2></div>
        <div class="alerts-grid">
          <div class="alert-box">
            <h3>مراحل متأخرة (${num(late.length)})</h3>
            <ul>
              ${late.slice(0, 8).map((s) => {
          const o = byOrder.get(s.order_id);
          return `<li><a href="#order/${esc(s.order_id)}"><b dir="ltr">${esc(o?.code || '')}</b>
                  — ${esc(s.name_ar)}: <span class="num">${num(s.accepted_qty)}</span>
                  من <span class="num">${num(s.cut_quantity)}</span>
                  — متأخرة <span class="num">${num(s.lateDays)}</span> يوم</a></li>`;
        }).join('')}
            </ul>
          </div>
        </div>
      </section>` : ''}

    <div class="hsplit">
      <section class="card">
        <div class="card-head">
          <h2>تقدّم الأوامر المفتوحة</h2>
          <a class="link" href="#orders">كل الأوامر</a>
        </div>
        ${open.length ? `<div class="ogrid">
          ${open.slice(0, 6).map((o) => {
          const pct = Number(o.quantity) ? Math.round(Number(o.cut_quantity) / Number(o.quantity) * 100) : 0;
          return `<a class="card order-card" href="#order/${esc(o.id)}">
              <div class="order-card-top">
                <div class="order-card-title"><span dir="ltr">${esc(o.code)}</span>
                  <span>— ${esc(o.customer_name)} — ${esc(o.model_name || '')}</span></div>
                <div class="order-card-meta">
                  <span class="num">${num(o.cut_quantity)}</span> /
                  <span class="num">${num(o.quantity)}</span> اتقص${o.due_date
                    ? `<span class="ms">التسليم ${dateAr(o.due_date)}</span>` : ''}
                </div>
              </div>
              <div class="order-card-bar">
                <div class="bar" style="flex:1"><i style="width:${pct}%"></i></div>
                <span class="num pct">${pct}%</span>
              </div>
            </a>`;
        }).join('')}
        </div>` : emptyState('box', 'مفيش أوامر مفتوحة', 'ابدأ بأمر جديد من الزرار فوق')}
      </section>

      <section class="card">
        <div class="card-head">
          <h2>إنتاج كل صنايعي (من ${dateAr(since)})</h2>
        </div>
        ${(() => {
          const rows = workers.filter((w) => w.kind === 'worker' && Number(w.accepted_total) > 0);
          if (!rows.length) return emptyState('worker', 'مفيش شغل اتسلّم الأسبوع ده', 'الاستلام من شاشة رئيس العمال');
          return tbl([
            { label: 'الصنايعي', render: (r) => `<a class="link" href="#worker/${r.id}">${esc(r.name)}</a>` },
            { label: 'مقبول', num: true, render: (r) => num(r.accepted_total) },
            { label: 'مرفوض', num: true, render: (r) => num(r.rejected_total) },
            { label: 'الأجر', num: true, render: (r) => amount(r.earned_total) },
          ], rows, 'مفيش شغل');
        })()}
      </section>
    </div>`;
}

/* ============================================================================
   رئيس العمال — مسح الباركود بالكاميرا + تسليم/استلام
   ========================================================================== */
let scanStream = null;
let scanTimer = null;

async function pageForeman() {
  loading();
  const workers = await view('workers');
  window.__workers = workers.filter((w) => w.kind === 'worker' && w.is_active);
  const tab = window.__foremanTab || 'available';

  app.innerHTML = `
    ${pageHead('رئيس العمال', 'اكتب كود الشنطة وسلّم أو استلم الشغل')}

    <div class="help-col">
    <div class="card">
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        <input id="fCode" class="input mono" placeholder="اكتب كود الشنطة" autocomplete="off"
               aria-label="كود الشنطة" dir="ltr" autocapitalize="characters" spellcheck="false"
               style="flex:1;min-width:10rem;height:56px;text-align:center;font-size:24px;font-weight:700;letter-spacing:.1em">
        <button class="btn btn-primary" id="fFind" style="height:56px;padding:0 24px;font-size:18px">بحث</button>
        <button class="btn btn-ghost" id="fCam" style="height:56px;padding:0 16px;font-size:18px">${btnIcon('camera', 'امسح بالكاميرا')}</button>
        <button class="btn btn-ghost" id="fQuick" style="height:56px;padding:0 16px;font-size:18px">${btnIcon('check', 'استلام سريع')}</button>
      </div>
      <div id="camBox" style="margin-top:12px"></div>
    </div>

    <div id="fResult"></div>

    <section class="card">
      <div class="card-head">
        <h2>الشغل مع الصنايعية</h2>
        <button class="btn btn-ghost btn-sm" id="fRefresh">تحديث</button>
      </div>
      <div style="margin-bottom:16px">
        ${segFilter('foreman', [['available', 'المتاح للتسليم'], ['received', 'تم استلامه']], tab)}
      </div>
      <div id="fQueue"><div class="empty">بيحمّل…</div></div>
    </section>
    </div>`;

  $('#fFind').onclick = () => lookupBundle($('#fCode').value.trim());
  $('#fCode').addEventListener('keydown', (e) => { if (e.key === 'Enter') lookupBundle(e.target.value.trim()); });
  $('#fCam').onclick = () => startScan();
  $('#fQuick').onclick = () => quickReceive();
  $('#fRefresh').onclick = () => loadQueue(tab);
  $('#fCode').focus();
  bindSeg('foreman', (v) => { window.__foremanTab = v; pageForeman(); });
  loadQueue(tab);
}

/* الطابور: «المتاح» = شنطة عند صنايعي ومستنية الاستلام،
   «تم استلامه» = خلصت مرحلة وبقت جاهزة تروح للمرحلة اللي بعدها. */
async function loadQueue(tab) {
  const box = $('#fQueue');
  if (!box) return;
  try {
    const rows = await view('bundle_queue');
    const picked = tab === 'received'
      ? rows.filter((r) => r.stage_done && !r.open_assignment)
      : rows.filter((r) => r.open_assignment && r.current_holder);
    box.innerHTML = tbl([
      { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
      { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
      { label: 'المقاس', key: 'size' },
      { label: 'اللون', render: (r) => esc(colourAr(r.colour_label)) },
      { label: 'العدد', num: true, render: (r) => num(r.quantity) },
      { label: 'المرحلة', render: (r) => esc(stageAr(r.stage_code)) },
      { label: 'عند', render: (r) => esc(r.current_holder || '—') },
      { label: '', render: (r) => (tab === 'available'
        ? `<button class="btn btn-ghost btn-sm" data-rec="${esc(r.open_assignment)}">استلام</button>`
        : `<a class="btn btn-ghost btn-sm" href="#order/${esc(r.order_id)}">فتح الأمر</a>`) },
    ], picked, tab === 'available' ? 'مفيش شغل مع الصنايعية دلوقتي' : 'مفيش شغل اتستلم لسه');

    box.querySelectorAll('[data-rec]').forEach((b) => {
      b.onclick = () => receiveAssignment(b.dataset.rec);
    });
  } catch (e) { box.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

async function receiveAssignment(assignmentId) {
  try {
    const picked = await formDialog('استلام الشغل', [
      { key: 'accepted', label: 'العدد المقبول', type: 'number', min: 0, required: true },
      { key: 'rejected', label: 'المرفوض', type: 'number', min: 0, value: '0' },
      { key: 'reason', label: 'سبب الرفض', hint: 'لو فيه مرفوض' },
    ]);
    if (!picked) return;
    await rpc('rpc_receive_work', {
      p_assignment: assignmentId,
      p_accepted: Number(picked.accepted || 0),
      p_rejected: Number(picked.rejected || 0),
      p_rework: 0,
      p_reason: picked.reason || null,
    });
    notify('اتسجل الاستلام');
    loadQueue(window.__foremanTab || 'available');
  } catch (e) { notifyErr(humanError(e)); }
}

/* استلام سريع: بنستلم كل الشغل المتاح بالعدد المطلوب من غير ما نفتح شنطة شنطة. */
async function quickReceive() {
  const box = $('#fQueue');
  if (!box) return;
  const rows = await view('bundle_queue');
  const ready = rows.filter((r) => r.open_assignment && r.current_holder);
  if (!ready.length) { notify('مفيش شغل متاح للاستلام'); return; }

  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal modal-wide">
    <h3>استلام سريع</h3>
    <p class="hint">كل شنطة هتتسجل بالعدد الكامل مقبول. عدّل اللي تحبه.</p>
    <div class="tbl-wrap"><table class="tbl">
      <thead><tr><th>الشنطة</th><th>المرحلة</th><th>عند</th><th>العدد</th><th>مقبول</th><th>مرفوض</th></tr></thead>
      <tbody>${ready.map((r) => `<tr>
        <td><span class="mono">${esc(r.bundle_code)}</span></td>
        <td>${esc(stageAr(r.stage_code))}</td>
        <td>${esc(r.current_holder || '—')}</td>
        <td class="num">${num(r.quantity)}</td>
        <td><input class="input input-sm" type="number" min="0" value="${Number(r.quantity)}"
          data-acc="${esc(r.open_assignment)}"></td>
        <td><input class="input input-sm" type="number" min="0" value="0"
          data-rej="${esc(r.open_assignment)}"></td>
      </tr>`).join('')}</tbody>
    </table></div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">استلام الكل</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  const form = mask.querySelector('form');
  const close = () => mask.remove();

  form.onsubmit = async (e) => {
    e.preventDefault();
    close();
    let ok = 0, failed = 0;
    for (const r of ready) {
      const accEl = form.querySelector(`[data-acc="${r.open_assignment}"]`);
      const rejEl = form.querySelector(`[data-rej="${r.open_assignment}"]`);
      const acc = accEl ? Number(accEl.value || 0) : Number(r.quantity);
      const rej = rejEl ? Number(rejEl.value || 0) : 0;
      if (!acc && !rej) continue;
      try {
        await rpc('rpc_receive_work', {
          p_assignment: r.open_assignment, p_accepted: acc, p_rejected: rej, p_rework: 0,
        });
        ok += 1;
      } catch (err) { failed += 1; }
    }
    notify(failed ? `اتسجل ${ok} — فشل ${failed}` : `اتسجل استلام ${ok} شنطة`);
    loadQueue(window.__foremanTab || 'available');
  };
  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
}

/* The camera box, the input it fills and what to do with the value differ per
   screen, so they are parameters rather than assumptions about the foreman page. */
async function startScan(inputId = 'fCode', onFound = null, boxId = 'camBox') {
  const box = $('#' + boxId);
  if (!('BarcodeDetector' in window)) {
    box.innerHTML = `<div class="note">المتصفح ده مش بيدعم قراءة الباركود بالكاميرا.
      استخدم كروم على أندرويد، أو اكتب الكود في الخانة فوق.</div>`;
    return;
  }
  if (scanStream) { stopScan(boxId); return; }
  try {
    scanStream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' } });
  } catch (e) {
    box.innerHTML = `<div class="note">مش قادر أفتح الكاميرا (${esc(e.name)}). لازم تسمح بالكاميرا أو تستخدم HTTPS.</div>`;
    return;
  }
  box.innerHTML = `
    <div style="position:relative;border-radius:12px;overflow:hidden;background:#000;max-width:420px">
      <video id="camVideo" autoplay playsinline muted style="width:100%;display:block"></video>
      <div style="position:absolute;inset:14% 8%;border:2px solid var(--scan-frame);border-radius:10px;pointer-events:none"></div>
    </div>
    <div style="margin-top:8px"><button class="btn btn-ghost btn-sm" id="camStop">إيقاف الكاميرا</button></div>`;
  const video = $('#camVideo');
  video.srcObject = scanStream;
  $('#camStop').onclick = () => stopScan(boxId);

  const detector = new BarcodeDetector({ formats: ['code_128', 'code_39', 'ean_13', 'qr_code'] });
  scanTimer = setInterval(async () => {
    if (!scanStream || video.readyState < 2) return;
    try {
      const found = await detector.detect(video);
      if (found.length) {
        const value = found[0].rawValue;
        stopScan(boxId);
        const input = $('#' + inputId);
        if (input) input.value = value;
        if (onFound) onFound(value); else lookupBundle(value);
      }
    } catch (e) { /* إطار مش مقروء — نكمل */ }
  }, 250);
}

/* Called with no argument when leaving a screen: whichever page was scanning, its
   preview box has to be emptied, so both known boxes are cleared. */
function stopScan(boxId = null) {
  if (scanTimer) { clearInterval(scanTimer); scanTimer = null; }
  if (scanStream) {
    scanStream.getTracks().forEach((t) => t.stop());
    scanStream = null;
  }
  (boxId ? ['#' + boxId] : ['#camBox', '#mwScan'])
    .forEach((sel) => { const box = $(sel); if (box) box.innerHTML = ''; });
}

async function lookupBundle(code) {
  const box = $('#fResult');
  if (!code) { box.innerHTML = '<div class="err">اكتب كود الشنطة</div>'; return; }
  box.innerHTML = '<div class="empty">بيدوّر…</div>';
  const up = code.toUpperCase();

  const bundles = await view('bundles');
  let b = bundles.find((r) => String(r.code).toUpperCase() === up
    || String(r.barcode || '').toUpperCase() === up
    || String(r.op_code || '').toUpperCase() === up);

  if (!b) { box.innerHTML = `<div class="err">مفيش شنطة أو قطعة بالكود ${esc(up)}</div>`; return; }

  const stages = (await view('order_stages', { order_id: b.order_id })).filter((s) => s.order_id === b.order_id);
  // Gating is per bundle: a stage opens only when its own predecessors were
  // received for this bundle, not just somewhere in the order.
  const queue = await view('bundle_queue', { order_id: b.order_id });
  const mine = queue.filter((q) => q.bundle_id === b.id);
  const openStage = mine.find((q) => q.open_assignment);
  const available = mine.filter((q) => q.deps_done && !q.stage_done && !q.open_assignment);
  const stageName = (c) => (stages.find((s) => s.code === c) || {}).name_ar || c;

  box.innerHTML = `
    <div class="card">
      <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:12px;flex-wrap:wrap">
        <div>
          <div style="font-size:1.3rem;font-weight:700" class="mono">${esc(b.code)}</div>
          <div class="hint">${esc(b.order_code)} · ${esc(b.model_name)} · ${esc(b.customer_name)}</div>
        </div>
        ${chip(b.status)}
      </div>
      <div class="grid g4" style="margin-top:14px">
        <div class="kpi"><div class="lbl">المقاس</div><div class="val">${esc(b.size)}</div></div>
        <div class="kpi"><div class="lbl">اللون</div><div class="val" style="font-size:1rem">${esc(colourAr(b.colour_label))}</div></div>
        <div class="kpi"><div class="lbl">عدد القطع</div><div class="val">${num(b.quantity)}</div></div>
        <div class="kpi"><div class="lbl">المرحلة الحالية</div>
          <div class="val" style="font-size:1rem">${esc(b.current_stage ? stageName(b.current_stage) : '—')}</div></div>
      </div>
      <div style="margin-top:14px;text-align:center">
        ${barcodeSVG(b.barcode || b.code, { height: 52, unit: 1.9 })}
        <div class="hint mono" style="margin-top:4px">${esc(b.barcode || b.code)}</div>
      </div>
      <p class="hint" style="margin:10px 0 0">أكواد التشغيل: <b class="mono">${esc(b.first_code || '—')}</b> →
         <b class="mono">${esc(b.last_code || '—')}</b> (${num(b.code_count)} قطعة)</p>
    </div>

    ${b.current_stage ? `<div class="card" style="border-color:var(--warn-line);background:var(--warn-bg)">
        <b>الشنطة مع ${esc(b.current_holder || '—')}</b>
        <p class="hint" style="margin:6px 0 0">المرحلة: ${esc(stageName(b.current_stage))} — العدد ${num(b.quantity)}</p>
      </div>` : ''}

    <div id="fAction"></div>`;

  if (openStage) renderReceive(b);
  else renderAssign(b, available);
}

/* بعد كل تسليم أو استلام الخانة بتفضى والنتيجة بتتشال، عشان رئيس العمال
   يمسح الشنطة اللي بعدها على طول بدل ما يمسح الكود القديم بإيده. */
function resetForNextBag(message) {
  if (message) notify(message);
  const code = $('#fCode');
  if (code) { code.value = ''; code.focus(); }
  const res = $('#fResult');
  if (res) res.innerHTML = '<div class="empty">جاهز للشنطة اللي بعدها — امسح الكود أو اكتبه</div>';
  loadQueue(window.__foremanTab || 'available');
}

function renderAssign(b, available) {
  const box = $('#fAction');
  const workers = window.__workers || [];
  if (!available.length) {
    box.innerHTML = '<div class="card"><div class="empty">كل المراحل المتاحة للشنطة دي خلصت</div></div>';
    return;
  }
  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">تسليم شنطة لصنايعي</h2>
      <div class="grid g2">
        <div><label class="label">المرحلة</label>
          <select id="aStage">${available.map((s) =>
            `<option value="${esc(s.stage_code)}">${esc(s.stage_name)} — ${money(s.piece_price)}/قطعة</option>`).join('')}</select></div>
        <div><label class="label">الصنايعي</label>
          <select id="aEmp">${workers.map((w) =>
            `<option value="${esc(w.id)}">${esc(w.name)}${w.job_title ? ' — ' + esc(w.job_title) : ''}</option>`).join('')}</select></div>
      </div>
      <div style="margin-top:12px;display:flex;gap:8px;flex-wrap:wrap">
        <button class="btn btn-primary" id="aGo">سلّم الشنطة</button>
        ${PROFILE?.employee_id ? '<button class="btn btn-ghost" id="aSelf">استلمها لنفسي</button>' : ''}
      </div>
    </div>`;

  $('#aGo').onclick = async () => {
    try {
      await rpc('rpc_assign_bundle', {
        p_code: b.code, p_stage: $('#aStage').value, p_employee: $('#aEmp').value,
      });
      resetForNextBag('اتسلّمت الشنطة');
    } catch (e) { notifyErr(humanError(e)); }
  };

  const selfBtn = $('#aSelf');
  if (selfBtn) selfBtn.onclick = async () => {
    try {
      /* Handing a bundle to yourself is still an assignment; v2 has no separate
         self-claim RPC, so it goes through the same one with your own employee id. */
      await rpc('rpc_assign_bundle', {
        p_code: b.code, p_stage: $('#aStage').value, p_employee: PROFILE.employee_id,
      });
      resetForNextBag('الشنطة بقت في إيدك');
    } catch (e) { notifyErr(humanError(e)); }
  };
}

function renderReceive(b) {
  const box = $('#fAction');
  const qty = Number(b.quantity);
  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">استلام الشغل</h2>
      <p class="hint">الكمية المسلّمة: <b>${num(qty)}</b> قطعة</p>
      <div class="grid g3" style="margin-top:10px">
        <div><label class="label">المقبول</label><input id="rAcc" class="input" type="number" min="0" value="${qty}"></div>
        <div><label class="label">المرفوض</label><input id="rRej" class="input" type="number" min="0" value="0"></div>
        <div><label class="label">الإعادة</label><input id="rRew" class="input" type="number" min="0" value="0"></div>
      </div>
      <div style="margin-top:10px"><label class="label">سبب الرفض</label>
        <input id="rWhy" class="input" placeholder="خياطة، قص، بقعة…"></div>
      <p class="hint" id="rSum" style="margin:10px 0 0"></p>
      <div style="margin-top:12px"><button class="btn btn-primary" id="rGo">استلام الشغل</button></div>
    </div>`;

  const sum = () => {
    const a = Number($('#rAcc').value || 0), r = Number($('#rRej').value || 0), w = Number($('#rRew').value || 0);
    const t = a + r + w;
    const el = $('#rSum');
    el.textContent = `المجموع ${num(t)} من ${num(qty)}` + (t === qty ? ' ✓' : ' — لازم يساوي الكمية');
    el.style.color = t === qty ? 'var(--good)' : 'var(--bad)';
  };
  ['#rAcc', '#rRej', '#rRew'].forEach((s) => { $(s).oninput = sum; });
  sum();

  $('#rGo').onclick = async () => {
    try {
      const rows = await view('assignments', { bundle_id: b.id });
      const open = rows.find((r) => !r.received_at);
      if (!open) throw new Error('E_ASSIGNMENT_OPEN_NOT_FOUND');
      await rpc('rpc_receive_work', {
        p_assignment: open.id,
        p_accepted: Number($('#rAcc').value || 0),
        p_rejected: Number($('#rRej').value || 0),
        p_rework: Number($('#rRew').value || 0),
        p_reason: $('#rWhy').value.trim() || null,
      });
      resetForNextBag('اتسجل الاستلام');
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* ============================================================================
   أوامر التشغيل
   ========================================================================== */
async function pageOrders() {
  loading();
  const orders = await view('orders');
  const filter = window.__orderFilter || 'open';
  const rows = filter === 'all' ? orders : orders.filter((o) => o.status === filter);

  app.innerHTML = `
    ${pageHead('أوامر التشغيل', '',
      `<a class="btn btn-ghost" href="#templates">${btnIcon('file', 'قوالب المراحل')}</a>
       <a class="btn btn-primary" href="#order-new">${btnIcon('plus', 'أمر جديد')}</a>`)}

    <div class="card">
      <h2>الأوامر</h2>
      <div style="margin-bottom:14px">
        ${segFilter('order', [['open', 'مفتوح'], ['completed', 'مكتمل'],
          ['cancelled', 'ملغي'], ['all', 'الكل']], filter)}
      </div>

      ${tbl([
        { label: 'الكود', render: (r) => `<a class="link mono" href="#order/${r.id}">${esc(r.code)}</a>` },
        { label: 'العميل', key: 'customer_name' },
        { label: 'الموديل', key: 'model_name' },
        { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
        { label: 'اتقص', num: true, render: (r) => num(r.cut_quantity) },
        { label: 'الشنط', num: true, render: (r) => num(r.bundle_count) },
        { label: 'الحالة', render: (r) => chip(r.status) },
        { label: 'ميعاد التسليم', render: (r) => dateAr(r.due_date) },
        { label: 'التقدم', render: (r) => `<div style="display:flex;align-items:center;gap:8px">
            <div class="bar" style="width:70px"><i style="width:${r.cut_percent}%"></i></div>
            <span class="hint">${r.cut_percent}%</span></div>` },
      ], rows, 'مفيش أوامر في التصنيف ده')}
    </div>`;

  bindSeg('order', (v) => { window.__orderFilter = v; pageOrders(); });
}

async function pageOrderNew() {
  loading();
  const [customers, templates, m] = await Promise.all([
    view('customers'), table('workflow_templates').catch(() => []), meta(),
  ]);
  const active = customers.filter((c) => c.is_active);
  /* لو القوالب مش مقروءة تحت الصلاحيات الحالية، بنكمل بالمراحل الافتراضية
     اللي meta() بيرجّعها، عشان إنشاء الأمر مايتعطّلش. */
  const tplList = templates.length ? templates : [{ id: '', name_ar: 'القالب الافتراضي', is_default: true }];
  let stageRows = [];

  app.innerHTML = `
    ${pageHead('إنشاء الأمر', '')}

    <h2>بيانات الأمر</h2>
    <div class="card">
      <div class="grid g2">
        <div><label class="label" for="oCustomer">العميل</label>
          <select id="oCustomer" class="input"><option value="">— اختار —</option>
            ${active.map((c) => `<option value="${esc(c.id)}">${esc(c.name)}</option>`).join('')}
          </select></div>
      </div>
      <div class="grid g2" style="margin-top:12px">
        <div><label class="label" for="oModel">الموديل</label>
          <input id="oModel" class="input" placeholder="جاكيت تومي"></div>
        <div><label class="label" for="oPrice">سعر التصنيع للقطعة</label>
          <input id="oPrice" class="input" type="number" min="0" step="0.01" value="0"></div>
      </div>
      <div style="margin-top:12px">
        <label class="label">صورة الموديل</label>
        <div style="display:flex;align-items:center;gap:10px;flex-wrap:wrap">
          <label class="btn btn-ghost btn-sm" for="oModelPhoto">
            ${btnIcon('camera', 'اختار صورة')}</label>
          <input id="oModelPhoto" type="file" accept="image/*" style="display:none">
          <span class="hint" id="oModelPhotoHint">مش مطلوبة — بتساعد الصنايعي يشوف الشكل</span>
        </div>
        <div id="oModelPhotoPreview" style="margin-top:8px"></div>
      </div>
      <div class="grid g2" style="margin-top:12px">
        <div><label class="label" for="oQty">عدد القطع</label>
          <input id="oQty" class="input" type="number" min="1" value="0"></div>
        <div><label class="label" for="oDue">ميعاد التسليم</label>
          <input class="input date-in" id="oDue" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10"></div>
      </div>
      <p class="hint">الألوان والمقاسات بتتحدد عند القص</p>
      <div style="margin-top:12px"><label class="label" for="oNotes">ملاحظات</label>
        <input id="oNotes" class="input"></div>
    </div>

    <h2>مراحل التشغيل</h2>
    <div class="card tight" style="margin-bottom:10px">
      <label class="label" for="oTemplate">قالب المراحل</label>
      <select id="oTemplate" class="input">
        ${tplList.map((t) => `<option value="${esc(t.id)}"
          ${t.is_default ? 'selected' : ''}>${esc(t.name_ar || t.name)}</option>`).join('')}
      </select>
      <div class="hint"><a class="link" href="#templates">تعديل القوالب</a></div>
    </div>
    <div id="tplStages"><div class="empty">بيحمّل…</div></div>

    <div style="margin-top:16px;display:flex;gap:8px">
      <button class="btn btn-primary" id="oSave">إنشاء الأمر</button>
      <a class="btn btn-ghost" href="#orders">إلغاء</a>
    </div>`;

  /* المراحل بتتعرض كصفوف قابلة للتعديل: سعر وميعاد لكل مرحلة،
     زي المرجع بالظبط. القالب بيحدد المراحل والاعتماديات. */
  const loadStages = async () => {
    const tpl = $('#oTemplate').value;
    stageRows = tpl
      ? await view('template_stages', { template_id: tpl })
      : (m.stages || []);
    stageRows = [...stageRows].sort((a, b) => Number(a.seq) - Number(b.seq));

    $('#tplStages').innerHTML = stageRows.length ? `<div class="card">
      <div class="stage-list">
        ${stageRows.map((s, i) => `<div class="stage-row">
          <div class="stage-num">${num(s.seq)}</div>
          <div class="stage-name"><b>${esc(s.name_ar)}</b>
            <div class="hint">${Array.isArray(s.depends_on) && s.depends_on.length
              ? 'بعد: ' + esc(depListIn(s.depends_on, stageRows)) : 'من البداية'}</div></div>
          <div><label class="label">سعر القطعة</label>
            <input class="input input-sm" type="number" min="0" step="0.01"
              data-price="${i}" value="${Number(s.piece_price || 0)}"></div>
          <div><label class="label">الميعاد</label>
            <input class="input input-sm date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" data-due="${i}"
              value="${esc(formatDmy(s.due_date))}"></div>
        </div>`).join('')}
      </div>
    </div>` : '<div class="empty">مفيش مراحل في القالب ده</div>';
  };
  $('#oTemplate').onchange = loadStages;
  loadStages();

  /* الصورة بتتعرض من الملف المحلي قبل الرفع — الرفع نفسه بيحصل بعد إنشاء
     الأمر، لأن مسار التخزين فيه كود الأمر اللي مش معروف غير بعد الحفظ. */
  let modelPhoto = null;
  const photoInput = $('#oModelPhoto');
  photoInput.onchange = () => {
    const f = photoInput.files && photoInput.files[0];
    const box = $('#oModelPhotoPreview');
    if (!f) { modelPhoto = null; box.innerHTML = ''; return; }
    if (!f.type.startsWith('image/')) {
      notifyErr('الملف لازم يكون صورة');
      photoInput.value = '';
      box.innerHTML = '';
      modelPhoto = null;
      return;
    }
    modelPhoto = f;
    box.innerHTML = `<img alt="صورة الموديل" src="${esc(URL.createObjectURL(f))}"
      style="max-width:180px;border-radius:8px;border:1px solid var(--paper-line)">`;
    $('#oModelPhotoHint').textContent = 'هتترفع مع الأمر';
  };

  $('#oSave').onclick = async () => {
    try {
      const cust = $('#oCustomer').value;
      if (!cust) { notifyErr('اختار العميل الأول'); return; }

      const r = await rpc('rpc_create_production_order', {
        p_customer: cust,
        p_model: $('#oModel').value.trim(),
        p_quantity: Number($('#oQty').value || 0),
        p_piece_price: Number($('#oPrice').value || 0),
        p_template: $('#oTemplate').value || null,
        p_due_date: dateVal($('#oDue'), 'ميعاد التسليم'),
        p_notes: $('#oNotes').value.trim() || null,
        /* The order keeps its own copy of the stage list; the RPC does not read
           the template, so the chosen stages travel with the request. */
        p_stages: stageRows.map((s) => ({
          stage_code: s.stage_code,
          name_ar: s.name_ar,
          rate: Number(s.rate || 0),
          depends_on: s.depends_on || [],
        })),
      });

      /* الأسعار والميعاد اللي المستخدم عدّلها بتروح للأمر بعد الإنشاء،
         لأن الإنشاء بينسخ القالب زي ما هو. */
      const edits = stageRows.map((s, i) => ({
        seq: s.seq, code: s.code,
        piece_price: Number($(`[data-price="${i}"]`).value || 0),
        due_date: dateVal($(`[data-due="${i}"]`), 'ميعاد المرحلة'),
      })).filter((e, i) => {
        const orig = stageRows[i];
        return e.piece_price !== Number(orig.piece_price || 0)
          || e.due_date !== (orig.due_date || null);
      });

      if (edits.length) {
        try {
          await rpc('rpc_update_order_stages', { p_order: r.id, p_stages: edits });
        } catch (err) { notifyErr(humanError(err)); }
      }

      /* الأمر اتعمل خلاص، والصورة خطوة تانية. لو فشلت الرفع بنقول للمستخدم
         ونوديه لتفاصيل الأمر — مايصحّش نضيّع أمر كامل عشان صورة. */
      if (modelPhoto) {
        try {
          const path = await OB.uploadOrderModelImage(modelPhoto, r.code);
          await rpc('rpc_set_order_model_image', { p_order: r.id, p_path: path });
        } catch (err) {
          notifyErr('الأمر اتعمل بس الصورة ما اترفعتش: ' + humanError(err));
          go('#order/' + r.id);
          return;
        }
      }
      go('#order/' + r.id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

async function pageTemplates() {
  loading();
  const templates = await table('workflow_templates');
  if (!templates.length) {
    app.innerHTML = `
      ${pageHead('قوالب المراحل',
        'المراحل وأسعار القطعة لكل موديل — الأمر بياخد نسخة وقت إنشاؤه',
        `<a class="btn btn-ghost" href="#orders">رجوع</a>
         <button class="btn btn-primary" id="newTpl">${btnIcon('plus', 'قالب جديد')}</button>`)}
      ${emptyState('file', 'مفيش قوالب لسه', 'اعمل قالب جديد وحدّد مراحله وأسعاره')}`;
    $('#newTpl').onclick = () => renderTemplateEditor(null, []);
    return;
  }

  const list = await Promise.all(templates.map(async (t) => ({
    t, stages: await view('template_stages', { template_id: t.id }),
  })));

  const wanted = String(location.hash.split('/')[1] || '');
  const active = list.find((x) => x.t.id === wanted) || list.find((x) => x.t.is_default) || list[0];

  app.innerHTML = `
    ${pageHead('قوالب المراحل',
      'المراحل وأسعار القطعة لكل موديل — الأمر بياخد نسخة وقت إنشاؤه',
      `<a class="btn btn-ghost" href="#orders">رجوع</a>
       <button class="btn btn-primary" id="newTpl">${btnIcon('plus', 'قالب جديد')}</button>`)}
    <div class="chips" id="tplTabs">
      ${list.map(({ t }) => `<button class="chip ${t.id === active.t.id ? 'chip-open' : 'chip-idle'}"
        data-tab="${esc(t.id)}">${esc(t.name_ar)}${t.is_default ? ' ★' : ''}</button>`).join('')}
    </div>
    <div id="tplBody"></div>`;

  $('#newTpl').onclick = () => renderTemplateEditor(null, []);
  app.querySelectorAll('[data-tab]').forEach((b) => {
    b.onclick = () => {
      location.hash = 'templates/' + b.dataset.tab;
      pageTemplates();
    };
  });

  renderTemplateEditor(active.t, active.stages, list);
}

/* كل مرحلة ليها كارت وأزرار ترتيب، والاعتماديات بتتحدد من المراحل الموجودة بدل كتابة الأكواد يدوي. */
function renderTemplateEditor(tpl, stages, allTemplates) {
  const box = $('#tplBody') || app;
  const rows = stages.length
    ? stages.map((s) => ({
        name_ar: s.name_ar || '', code: s.code || '',
        piece_price: s.piece_price ?? 0,
        depends_on: Array.isArray(s.depends_on) ? s.depends_on.slice() : [],
        is_operations: !!s.is_operations,
        is_final: !!s.is_final,
      }))
    : [blankStage()];

  const draw = () => {
    box.innerHTML = `
      <div class="card">
        <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap">
          <h2 style="margin:0">${tpl ? 'مراحل «' + esc(tpl.name_ar) + '»' : 'قالب جديد'}</h2>
          <div style="display:flex;gap:8px;flex-wrap:wrap">
            ${tpl ? `<button class="btn btn-ghost btn-sm" id="renameTpl">تغيير الاسم</button>` : ''}
            ${tpl && !tpl.is_default
              ? `<button class="btn btn-ghost btn-sm" id="defaultTpl">خليها الافتراضي</button>` : ''}
            ${tpl && tpl.is_active
              ? `<button class="btn btn-danger btn-sm" id="stopTpl">إيقاف القالب</button>` : ''}
          </div>
        </div>
        ${tpl ? `<p class="hint" style="margin:8px 0 0">${tpl.is_default
          ? 'القالب الافتراضي — هو اللي بيتحمّل تلقائي في أوامر التشغيل الجديدة.'
          : 'قالب شغّال. تقدر تخليه الافتراضي أو توقفه.'}</p>` : ''}
        <div id="stageList" style="margin-top:14px"></div>
        <div style="display:flex;gap:8px;margin-top:12px;flex-wrap:wrap">
          <button class="btn btn-ghost" id="addStage">${btnIcon('plus', 'مرحلة')}</button>
          <button class="btn btn-primary" id="saveTpl">حفظ المراحل</button>
        </div>
      </div>`;

    paintStages();

    $('#addStage').onclick = () => { rows.push(blankStage()); paintStages(); };
    const renameBtn = $('#renameTpl');
    if (renameBtn) renameBtn.onclick = () => renameTemplate(tpl);
    const defBtn = $('#defaultTpl');
    if (defBtn) defBtn.onclick = () => withBusy(defBtn, 'بيتعيّن…', async () => {
      try {
        await rpc('rpc_set_default_workflow_template', { p_template: tpl.id });
        notify('«' + tpl.name_ar + '» بقت القالب الافتراضي');
        pageTemplates();
      } catch (e) { notifyErr(humanError(e)); }
    });
    const stopBtn = $('#stopTpl');
    if (stopBtn) stopBtn.onclick = () => deactivateTemplate(tpl);
    $('#saveTpl').onclick = () => saveTemplate(tpl, rows, allTemplates);
  };

  /* كل مرحلة بتترسم لوحدها، والاعتماديات بتتبني من المراحل اللي فوقيها. */
  const paintStages = () => {
    const host = $('#stageList');
    host.innerHTML = rows.map((r, i) => stageCard(r, i, rows)).join('') ||
      '<div class="empty">ضيف مرحلة واحدة على الأقل</div>';

    host.querySelectorAll('[data-f]').forEach((inp) => {
      inp.oninput = () => {
        const i = Number(inp.dataset.i);
        const f = inp.dataset.f;
        rows[i][f] = inp.type === 'number' ? Number(inp.value || 0) : inp.value;
        /* الكود هو مفتاح الاعتماديات، فتغييره بيعيد رسم المربعات. */
        if (f === 'code') {
          const caret = inp.selectionStart;
          paintStages();
          const again = host.querySelector(`[data-f="code"][data-i="${i}"]`);
          if (again) { again.focus(); again.setSelectionRange(caret, caret); }
        }
      };
    });

    host.querySelectorAll('[data-dep]').forEach((cb) => {
      cb.onchange = () => {
        const i = Number(cb.dataset.i);
        const code = cb.dataset.dep;
        const set = new Set(rows[i].depends_on);
        if (cb.checked) set.add(code); else set.delete(code);
        rows[i].depends_on = Array.from(set);
      };
    });

    host.querySelectorAll('[data-up]').forEach((b) => {
      b.onclick = () => {
        const i = Number(b.dataset.up);
        if (i === 0) return;
        [rows[i - 1], rows[i]] = [rows[i], rows[i - 1]];
        paintStages();
      };
    });
    host.querySelectorAll('[data-down]').forEach((b) => {
      b.onclick = () => {
        const i = Number(b.dataset.down);
        if (i >= rows.length - 1) return;
        [rows[i + 1], rows[i]] = [rows[i], rows[i + 1]];
        paintStages();
      };
    });
    host.querySelectorAll('[data-del]').forEach((b) => {
      b.onclick = () => {
        const i = Number(b.dataset.del);
        const gone = rows[i].code;
        rows.splice(i, 1);
        /* مرحلة اتشالت ما ينفعش تفضل مطلوبة عند غيرها. */
        rows.forEach((r) => { r.depends_on = r.depends_on.filter((c) => c !== gone); });
        paintStages();
      };
    });
  };

  draw();
}

const blankStage = () => ({
  name_ar: '', code: '', piece_price: 0, depends_on: [],
  is_operations: false, is_final: false,
});

function stageCard(r, i, rows) {
  const picked = Array.isArray(r.depends_on) ? r.depends_on : [];
  /* الخيارات: المراحل اللي قبلها. ولو المرحلة كانت معتمدة على مرحلة تانية
     واتحركت لفوق، بنفضل نعرضها — وإلا الاعتمادية تختفي من الشاشة وتفضل
     متسجّلة من غير ما حد يشوفها أو يقدر يشيلها. */
  const earlier = rows.slice(0, i).filter((x) => x.code && x.code.trim());
  const earlierCodes = new Set(earlier.map((x) => x.code));
  const orphans = picked
    .filter((c) => !earlierCodes.has(c))
    .map((c) => rows.find((x) => x.code === c) || { code: c, name_ar: c });
  const before = earlier.concat(orphans);
  const deps = before.length
    ? `<div class="grid g4" style="margin-top:10px;align-items:end">
         <div style="grid-column:1/-1;font-weight:700;font-size:.9rem;margin-bottom:2px">بتبدأ بعد</div>
         ${before.map((x) => `
           <label class="label" style="display:flex;gap:6px;align-items:center;font-weight:400">
             <input type="checkbox" data-dep="${esc(x.code)}" data-i="${i}"
               ${picked.includes(x.code) ? 'checked' : ''}>
             ${esc(x.name_ar || x.code)}
           </label>`).join('')}
       </div>
       <p class="hint" style="margin:6px 0 0">${picked.length
         ? 'مش هتتسلّم غير بعد ما اللي متعلّم عليها يخلص'
         : 'مش معتمدة على حاجة — تتسلّم في أي وقت بعد القص'}</p>`
    : '<p class="hint" style="margin:10px 0 0">مش معتمدة على حاجة — تتسلّم في أي وقت بعد القص</p>';

  return `<div class="card" style="margin-bottom:10px;background:var(--surface-2)">
    <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:8px">
      <b>${num(i + 1)}. ${esc(r.name_ar || 'المرحلة ' + num(i + 1))}</b>
      <div style="display:flex;gap:4px">
        <button class="btn btn-ghost btn-sm" data-up="${i}" title="فوق" ${i === 0 ? 'disabled' : ''}>↑</button>
        <button class="btn btn-ghost btn-sm" data-down="${i}" title="تحت"
          ${i === rows.length - 1 ? 'disabled' : ''}>↓</button>
        <button class="btn btn-ghost btn-sm" data-del="${i}" title="حذف">✕</button>
      </div>
    </div>
    <div class="grid g3" style="align-items:end">
      <div><label class="label">الاسم</label>
        <input class="input" data-f="name_ar" data-i="${i}" value="${esc(r.name_ar)}" placeholder="اللياقات"></div>
      <div><label class="label">الكود (إنجليزي)</label>
        <input class="input mono" data-f="code" data-i="${i}" value="${esc(r.code)}" placeholder="collar"></div>
      <div><label class="label">سعر القطعة</label>
        <input class="input" type="number" min="0" step="0.01" data-f="piece_price" data-i="${i}"
          value="${esc(r.piece_price ?? 0)}"></div>
    </div>
    ${deps}
  </div>`;
}

/* الحفظ بيستبدل كل مراحل القالب، فلازم تغيير الاسم يبعت المراحل الحالية عشان ما تتمسحش. */
async function renameTemplate(tpl) {
  const v = await formDialog('تغيير اسم القالب', [
    { key: 'name_ar', label: 'اسم القالب', value: tpl.name_ar, required: true },
  ]);
  if (!v || !v.name_ar.trim()) return;
  const current = await view('template_stages', { template_id: tpl.id });
  const stages = current.map((s, i) => ({
    seq: i + 1, name_ar: s.name_ar, code: s.code,
    piece_price: s.piece_price, depends_on: s.depends_on || [],
    is_operations: !!s.is_operations, is_final: !!s.is_final,
  }));
  try {
    await rpc('rpc_save_stage_template', {
      p_template: tpl.id, p_name: v.name_ar.trim(), p_stages: stages,
    });
    pageTemplates();
  } catch (e) { notifyErr(humanError(e)); }
}

/* الإيقاف مالوش رجعة من الشاشة، فبياخد سبب وبيتأكد إن مفيش أوامر مفتوحة شغالة عليه. */
async function deactivateTemplate(tpl) {
  const open = await view('orders', { template_id: tpl.id }).catch(() => []);
  const busy = open.filter((o) => o.status === 'open');
  if (busy.length) {
    notifyErr(`مش ينفع توقف القالب: فيه ${num(busy.length)} أمر تشغيل مفتوح بيستخدمه`);
    return;
  }
  const v = await formDialog('إيقاف القالب', [
    {
      key: 'reason', label: 'سبب الإيقاف', type: 'textarea', required: true,
      hint: 'هيتسجّل في سجل التعديلات مع اسمك.',
    },
  ]);
  if (!v || !v.reason.trim()) return;
  try {
    await rpc('rpc_deactivate_workflow_template', {
      p_template: tpl.id, p_reason: v.reason.trim(),
    });
    notify('اتوقف القالب');
    location.hash = 'templates';
    pageTemplates();
  } catch (e) { notifyErr(humanError(e)); }
}

async function saveTemplate(tpl, rows, allTemplates) {
  const name = tpl ? tpl.name_ar : null;
  const payload = [];
  for (let i = 0; i < rows.length; i += 1) {
    const r = rows[i];
    const nm = String(r.name_ar || '').trim();
    const code = String(r.code || '').trim();
    if (!nm && !code) continue;
    if (!nm || !code) { notify('كل مرحلة محتاجة اسم وكود'); return; }
    payload.push({
      seq: payload.length + 1, name_ar: nm, code,
      piece_price: Number(r.piece_price || 0),
      depends_on: (r.depends_on || []).filter(Boolean),
      is_operations: !!r.is_operations,
      is_final: !!r.is_final,
    });
  }
  if (!payload.length) { notify('ضيف مرحلة واحدة على الأقل'); return; }

  const codes = payload.map((s) => s.code);
  if (new Set(codes).size !== codes.length) { notify('في كود مكرر — كل مرحلة ليها كود مختلف'); return; }
  const bad = payload.find((s) => s.depends_on.some((d) => !codes.includes(d)));
  if (bad) { notify('مرحلة «' + bad.name_ar + '» معتمدة على مرحلة مش موجودة'); return; }

  let id = tpl && tpl.id;
  let tplName = name;
  if (!id) {
    const v = await formDialog('قالب جديد', [
      { key: 'name_ar', label: 'اسم القالب', value: '', required: true },
    ]);
    if (!v || !v.name_ar.trim()) return;
    tplName = v.name_ar.trim();
  }

  try {
    const res = await rpc('rpc_save_stage_template', {
      p_template: id || null, p_name: tplName, p_stages: payload,
    });
    id = (res && res.id) || id;
    notify('اتحفظ القالب');
    location.hash = id ? 'templates/' + id : 'templates';
    pageTemplates();
  } catch (e) { notifyErr(humanError(e)); }
}

/* ------------------------------------------------------------------ الشنط */
/* Bundles read colour → size when the order has colours, size only otherwise. */
function bundlesTable(bundles, order) {
  const live = (bundles || []).filter((b) => b.status !== 'cancelled');
  if (!live.length) return '<div class="empty">لسه ما اتعملش قص</div>';

  const { hasColour, groups } = groupBundles(sortBundles(live));
  const head = `<thead><tr>
      <th>الكود التشغيلي</th><th>الكود</th><th>المقاس</th>
      ${hasColour ? '<th>اللون</th>' : ''}
      <th class="th-num">الكمية</th><th>المرحلة</th><th>الحالة</th><th></th>
    </tr></thead>`;

  const body = groups.map((g) => {
    // A bundle cut by size alone has no colour, so the title is just its size.
    const title = g.colour
      ? `${esc(g.colour_label)} — مقاس ${esc(g.size)}`
      : `مقاس ${esc(g.size)}`;
    const rows = g.bundles.map((b) => `<tr>
        <td><span class="mono hint">${esc(b.first_code || '—')}</span></td>
        <td><span class="mono">${esc(b.code)}</span></td>
        <td>${esc(b.size)}</td>
        ${hasColour ? `<td>${esc(colourAr(b.colour_label))}</td>` : ''}
        <td class="num">${num(b.quantity)}</td>
        <td>${esc(b.current_stage_name || (b.current_stage ? stageName(b.current_stage) : '—'))}</td>
        <td>${chip(b.status)}</td>
        <td class="actions">
          <button class="btn btn-ghost btn-sm" data-label="${esc(b.code)}">${btnIcon('tag', 'باركود')}</button>
          <button class="btn btn-ghost btn-sm" data-split="${esc(b.id)}"
            data-qty="${esc(b.quantity)}" data-code="${esc(b.code)}">تقسيم</button>
        </td>
      </tr>`).join('');

    return `<tr class="grp"><td colspan="${hasColour ? 8 : 7}"
        style="background:var(--bg-soft);font-weight:700">
        ${title} · <span class="hint">${num(g.bundles.length)} شنطة · ${num(g.quantity)} قطعة</span>
      </td></tr>${rows}`;
  }).join('');

  return `<div class="tbl-wrap"><table class="rtable">${head}<tbody>${body}</tbody></table></div>`;
}

/* Which buttons a stage row offers: hand over, or receive what came back. */
function stageAction(s) {
  const inFlight = Number(s.in_flight_qty) > 0;
  const done = s.status === 'done';
  const btns = [];
  if (inFlight) {
    btns.push(`<button class="btn btn-primary btn-sm" data-act="receive"
      data-stage="${esc(s.code)}">استلم</button>`);
  }
  if (s.deps_done && !done) {
    btns.push(`<button class="btn btn-ghost btn-sm" data-act="assign"
      data-stage="${esc(s.code)}">سلّم</button>`);
  }
  return btns.length ? `<div style="display:flex;gap:6px">${btns.join('')}</div>` : '—';
}

/* ------------------------------------------------------------------ تفاصيل الأمر
   خمس تبويبات زي المرجع: الإنتاج · الشنط · التسليم والمرتجعات · التكلفة · السجل.
   التبويب بيتحفظ في الهاش (#order/<id>/<tab>) عشان تحديث الصفحة يرجّعك لنفس المكان. */
const ORDER_TABS = [
  ['production', 'الإنتاج'],
  ['bundles', 'الشنط'],
  ['delivery', 'التسليم والمرتجعات'],
  ['costing', 'التكلفة'],
  ['log', 'السجل'],
];

/* مصفوفة التسليم: صف لكل (لون/مقاس) وسبع خانات زي المرجع.
   المطلوب من أمر التشغيل، واتقص من الشنط، وجاهز من الشنط اللي عدّت آخر مرحلة،
   واتسلّم من أذون التسليم، والمرتجع من مرتجعات العميل. */
function deliveryMatrix(order, bundles, deliveries, returns, hasColour) {
  const key = (c, s) => (c || '') + '||' + (s || '');
  const rows = new Map();
  const touch = (c, s) => {
    const k = key(c, s);
    if (!rows.has(k)) {
      rows.set(k, { colour: c || '', size: s || '', required: 0, cut: 0,
        ready: 0, delivered: 0, returned: 0 });
    }
    return rows.get(k);
  };

  bundles.forEach((b) => {
    const r = touch(b.colour || '', b.size || '');
    r.cut += Number(b.quantity || 0);
    if (b.status === 'finished' || b.status === 'delivered') r.ready += Number(b.quantity || 0);
  });

  deliveries.forEach((d) => {
    (d.lines || []).forEach((l) => {
      touch(l.colour || '', l.size || '').delivered += Number(l.quantity || 0);
    });
  });

  returns.forEach((r) => {
    touch(r.colour || '', r.size || '').returned += Number(r.quantity || 0);
  });

  if (!rows.size) return '<div class="empty">لسه ما اتعملش قص</div>';

  const list = [...rows.values()].sort((a, b) => {
    if (a.colour !== b.colour) return a.colour.localeCompare(b.colour, 'ar');
    return sizeCmp(a.size, b.size);
  });

  /* المتاح = الجاهز − اللي اتسلّم. المرتجع بيتحسب لو رجع للتشغيل،
     لأن المرتجع اللي اتخزن في المخزن مش بيتسلّم تاني. */
  const available = (r) => Math.max(0, r.ready - r.delivered);
  const tot = list.reduce((a, r) => ({
    required: a.required + r.required, cut: a.cut + r.cut, ready: a.ready + r.ready,
    delivered: a.delivered + r.delivered, returned: a.returned + r.returned,
  }), { required: 0, cut: 0, ready: 0, delivered: 0, returned: 0 });

  const head = `<thead><tr>
    <th>${hasColour ? 'اللون / المقاس' : 'المقاس'}</th>
    <th class="th-num">المطلوب</th><th class="th-num">اتقص</th><th class="th-num">جاهز</th>
    <th class="th-num">اتسلّم</th><th class="th-num">مرتجع</th><th class="th-num">متاح للتسليم</th>
  </tr></thead>`;

  const body = list.map((r) => `<tr>
    <td><b>${esc(hasColour ? colourAr(r.colour) : r.size)}</b>${
    hasColour ? ` <span class="hint">/ ${esc(r.size)}</span>` : ''}</td>
    <td class="num">${num(r.required)}</td>
    <td class="num">${num(r.cut)}</td>
    <td class="num">${num(r.ready)}</td>
    <td class="num">${num(r.delivered)}</td>
    <td class="num">${r.returned ? num(r.returned) : '<span class="muted">—</span>'}</td>
    <td class="num"><b>${num(available(r))}</b></td>
  </tr>`).join('');

  return `<div class="tbl-wrap"><table class="rtable">${head}<tbody>${body}
    <tr class="grp">
      <td>الإجمالي</td>
      <td class="num">${num(tot.required)}</td><td class="num">${num(tot.cut)}</td>
      <td class="num">${num(tot.ready)}</td><td class="num">${num(tot.delivered)}</td>
      <td class="num">${num(tot.returned)}</td>
      <td class="num"><b>${num(tot.ready - tot.delivered)}</b></td>
    </tr>
    </tbody></table></div>`;
}

function sizeMatrix(rows, hasColour) {
  const sizes = [...new Set(rows.map((r) => r.size))].sort(sizeCmp);
  if (!sizes.length) return '<div class="empty">لسه ما اتعملش قص</div>';

  const colours = hasColour
    ? [...new Set(rows.map((r) => r.colour || ''))].sort((a, b) => a.localeCompare(b, 'ar'))
    : [''];
  // Split bundles produce several rows for the same colour+size, so the cells
  // must add up — a plain Map over rows keeps only the last one.
  const cell = new Map();
  rows.forEach((r) => {
    const k = (r.colour || '') + '||' + r.size;
    cell.set(k, (cell.get(k) || 0) + Number(r.cut_qty));
  });
  const total = rows.reduce((s, r) => s + Number(r.cut_qty), 0);

  const head = `<thead><tr><th>${hasColour ? 'اللون' : 'المقاس'}</th>
    ${sizes.map((s) => `<th class="th-num">${esc(s)}</th>`).join('')}
    <th class="th-num">الإجمالي</th></tr></thead>`;

  const body = colours.map((c) => {
    const vals = sizes.map((s) => cell.get(c + '||' + s) || 0);
    const rowTotal = vals.reduce((a, b) => a + b, 0);
    return `<tr>
      <td><b>${esc(hasColour ? colourAr(c) : (c || 'الكل'))}</b></td>
      ${vals.map((v) => `<td class="num">${v ? num(v) : '<span class="muted">—</span>'}</td>`).join('')}
      <td class="num"><b>${num(rowTotal)}</b></td>
    </tr>`;
  }).join('');

  return `<div class="tbl-wrap"><table class="rtable">${head}<tbody>${body}
    <tr class="grp"><td colspan="${sizes.length + 2}">
      الإجمالي <b>${num(total)}</b> قطعة</td></tr>
    </tbody></table></div>`;
}

/* تفصيل التكلفة: 12 بند زي المرجع، وكل بند بيتحسب من الحركات الحقيقية. */
function costingRows(o, cost, extra) {
  const expectedRevenue = Number(o.quantity) * Number(o.piece_price);
  const actualRevenue = Number(cost.actual_revenue || 0);
  const invoiced = Number(extra.invoiced || 0);
  const wages = Number(cost.wages || 0);
  const materials = Number(extra.materials || 0);
  const shipping = Number(extra.shipping || 0);
  const direct = Number(extra.direct != null ? extra.direct : cost.direct_expenses || 0);
  const overhead = Number(extra.overhead || 0);
  const totalCost = wages + materials + shipping + direct + overhead;
  const delivered = Number(cost.delivered_qty || 0);
  const perPiece = delivered > 0 ? totalCost / delivered : null;

  return [
    ['الإيراد المتوقع', expectedRevenue, ''],
    ['الإيراد الفعلي', actualRevenue, 'المسلَّم ناقص المرتجع × سعر القطعة'],
    ['المفوتر', invoiced, 'اللي اترصد على العميل من فواتير على الأمر ده'],
    ['الأجور', wages, 'مجموع أجور المراحل المسلَّمة'],
    ['الخامات والمستلزمات', materials, 'المستلزمات المصروفة على الأمر'],
    ['الشحن', shipping, 'مصروفات تصنيفها شحن'],
    ['مصروفات مباشرة', direct, 'مصروفات مسجّلة على الأمر'],
    ['نصيب المصروفات العامة والمراتب', overhead, 'بيتوزّع على القطع الجاهزة'],
    ['إجمالي التكلفة', totalCost, ''],
    ['تكلفة القطعة', perPiece, 'إجمالي التكلفة ÷ المسلَّم'],
    ['الربح المتوقع', expectedRevenue - totalCost, ''],
    ['الربح الفعلي', actualRevenue - totalCost, ''],
  ];
}

/* بنود التكلفة اللي ليها سطور بتفتح على تفصيلها بالتواريخ. البنود المجمّعة
   (الإجمالي، الأرباح) مش بتتفتح لأن مفيش تحتها حركة واحدة تتعرض. */
const COST_DRILL = new Set(['الأجور', 'الخامات والمستلزمات', 'الشحن',
  'مصروفات مباشرة', 'نصيب المصروفات العامة والمراتب', 'المفوتر']);

function costLines(label, ctx) {
  const { o, exps } = ctx;
  if (label === 'الأجور') {
    return (ctx.assigns || []).filter((a) => Number(a.wage_amount || 0) > 0).map((a) => ({
      date: a.received_at, what: a.stage_name || a.stage_code,
      qty: Number(a.accepted_qty || 0), amount: Number(a.wage_amount || 0),
      note: a.employee_name || '',
    }));
  }
  if (label === 'الخامات والمستلزمات') {
    return (ctx.stockMoves || [])
      .filter((m) => m.production_order_id === o.id && !m.reverses_id)
      .map((m) => {
        const qty = Math.abs(Number(m.quantity || 0));
        return {
          date: m.txn_date || m.transaction_date || m.created_at,
          what: m.notes || m.movement || m.txn_type || 'صرف مستلزمات',
          qty, amount: qty * Number(m.unit_cost || 0), note: '',
        };
      });
  }
  if (label === 'الشحن') {
    return (ctx.purchases || []).filter((p) => p.production_order_id === o.id
      && Number(p.shipping || 0) > 0).map((p) => ({
      date: p.purchase_date || p.created_at, what: p.supplier_name || p.code || 'شحنة',
      qty: null, amount: Number(p.shipping || 0), note: p.notes || '',
    }));
  }
  if (label === 'مصروفات مباشرة') {
    return exps.filter((e) => e.production_order_id === o.id && !e.reverses_id).map((e) => ({
      date: e.expense_date || e.created_at, what: e.category || e.description || 'مصروف',
      qty: null, amount: Number(e.amount || 0), note: e.notes || '',
    }));
  }
  if (label === 'نصيب المصروفات العامة والمراتب') {
    return exps.filter((e) => !e.production_order_id && !e.reverses_id)
      .map((e) => ({
        date: e.expense_date || e.created_at,
        what: e.category || e.description || 'مصروف عام',
        qty: null, amount: Number(e.amount || 0),
        note: 'بيتوزّع على القطع الجاهزة',
      }));
  }
  if (label === 'المفوتر') {
    return (ctx.invoices || []).filter((i) => i.order_id === o.id).map((i) => ({
      date: i.issued_on || i.invoice_date || i.created_at,
      what: i.code || 'فاتورة', qty: null, amount: Number(i.subtotal || i.total || 0), note: '',
    }));
  }
  return [];
}

function costDetailBlock(label, ctx) {
  const lines = costLines(label, ctx);
  const total = lines.reduce((s, l) => s + l.amount, 0);
  if (!lines.length) {
    return `<div class="card" style="margin-top:12px"><h2 style="margin:0 0 6px">تفاصيل ${esc(label)}</h2>
      <p class="hint" style="margin:0">مفيش سطور مسجّلة على البند ده لسه.</p></div>`;
  }
  return `<div class="card" id="costDetail" style="margin-top:12px">
    <h2 style="margin:0 0 10px">تفاصيل ${esc(label)}</h2>
    ${tbl([
    { label: 'التاريخ', render: (r) => dateAr(r.date) },
    { label: 'البند', render: (r) => `${esc(r.what)}${r.note ? `<div class="hint" style="margin:2px 0 0">${esc(r.note)}</div>` : ''}` },
    { label: 'القطع', num: true, render: (r) => (r.qty == null ? '—' : num(r.qty)) },
    { label: 'المبلغ', num: true, render: (r) => amount(r.amount) },
  ], lines, 'مفيش سطور', null, [[
    '<b>الإجمالي</b>', '', '', `<b>${amount(total)}</b>`,
  ]])}
  </div>`;
}

async function pageOrder(id, tab) {
  loading();
  const [orders, stages, bundles, costing, timeline, deliveries, returns, exps, assigns, invoices, stockMoves, purchases] =
    await Promise.all([
      view('orders'), view('order_stages', { order_id: id }), view('bundles', { order_id: id }),
      view('costing'), view('timeline', { order_id: id }), table('deliveries', { order_id: id }),
      view('fabric_moves', { order_id: id }), view('expenses'),
      view('assignments', { order_id: id }), view('invoices', { order_id: id }),
      view('stock_moves', { production_order_id: id }),
      table('purchases'),
    ]);
  const o = orders.find((x) => x.id === id);
  if (!o) { app.innerHTML = '<div class="err">الأمر مش موجود</div>'; return; }

  /* سطور التسليم بتتجاب لكل إذن على حدة: مفيش فلتر على مستوى الأمر في
     delivery_lines، وسحب الجدول كله مع كل صفحة كان بيهدّي تحميل الصفحة. */
  const dlvLines = (await Promise.all(
    deliveries.map((d) => table('deliveries', { order_id: id }))
  )).flat();
  deliveries.forEach((d) => {
    d.lines = dlvLines.filter((l) => l.delivery_id === d.id);
  });

  const st = stages.filter((s) => s.order_id === id);
  const tl = timeline.filter((t) => t.order_id === id);
  const cost = costing.find((c) => c.id === id || c.order_id === id) || {};
  const remaining = Number(o.quantity) - Number(o.cut_quantity);
  const active = ORDER_TABS.some(([k]) => k === tab) ? tab : 'production';

  const liveBundles = bundles.filter((b) => b.status !== 'cancelled');
  const readyQty = Number(o.ready_quantity || 0);

  /* مصفوفة القص بتتبني من الشنط: كل شنطة بتعرف لونها ومقاسها وكميتها،
     ومجموعها هو اللي اتقص فعلًا. */
  const cutRows = liveBundles.map((b) => ({
    colour: b.colour || '', size: b.size || '', cut_qty: Number(b.quantity || 0),
  }));
  const hasColour = cutRows.some((r) => r.colour);

  /* الخامات والشحن والمصروفات المباشرة بتيجي جاهزة من v_order_costing.
     لو حسبناها هنا كمان كنا هنحسب المشتريات مرتين: مرة كمشتريات ومرة
     كمصروف، وده كان بيضاعف تكلفة الأمر. المصروفات العامة بس هي اللي
     لسه بتتوزّع في الواجهة لأنها مش مرتبطة بأمر. */
  const directExps = Number(cost.direct_expenses || 0);
  const shipping = Number(cost.shipping || 0);
  const allOverhead = exps.filter((e) => !e.production_order_id && !e.reverses_id)
    .reduce((s, e) => s + Number(e.amount || 0), 0);
  const totalReady = orders.reduce((s, x) => s + Number(x.ready_quantity || 0), 0);
  const overhead = totalReady > 0 ? allOverhead * readyQty / totalReady : 0;

  app.innerHTML = `
    <div class="phead">
      <div>
        <h1>أمر ${esc(o.code)}</h1>
        <p class="sub" style="margin:4px 0 0">${esc(o.customer_name)} · ${esc(o.model_name)}</p>
      </div>
      <div class="phead-acts">
        <a class="btn btn-ghost" href="#orders">رجوع</a>
        ${o.status === 'open' && can('production.order.edit')
      ? `<button class="btn btn-ghost" id="editBtn">تعديل الأمر</button>` : ''}
        ${o.status === 'open' && can('production.order.close')
      ? `<button class="btn btn-ghost" id="closeBtn">إقفال الأمر</button>` : ''}
        ${o.status === 'open' ? `<button class="btn btn-danger" id="cancelBtn">إلغاء الأمر</button>` : ''}
        <button class="btn btn-ghost" id="printOrder">${btnIcon('printer', 'طباعة')}</button>
      </div>
    </div>

    <div class="grid g4" style="margin:14px 0">
      <div class="kpi"><div class="lbl">الحالة</div>
        <div class="val" style="font-size:1rem">${chip(o.status)}</div></div>
      <div class="kpi"><div class="lbl">سعر التصنيع للقطعة</div>
        <div class="val" style="font-size:1.1rem">${amount(o.piece_price)}</div></div>
      <div class="kpi"><div class="lbl">تاريخ الأمر</div>
        <div class="val" style="font-size:1rem">${dateAr(o.order_date)}</div></div>
      <div class="kpi"><div class="lbl">ميعاد التسليم</div>
        <div class="val" style="font-size:1rem">${dateAr(o.due_date)}</div></div>
    </div>
    ${o.notes ? `<div class="card tight"><span class="hint">ملاحظات: </span>${esc(o.notes)}</div>` : ''}

    <div class="card tight" id="modelPhotoCard" style="margin-top:12px">
      <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap">
        <div>
          <b>صورة الموديل</b>
          <p class="hint" style="margin:2px 0 0" id="modelPhotoHint">
            ${o.model_image_path ? 'الرابط مؤقت — الصورة مش متاحة لغير المسجلين.' : 'مفيش صورة للموديل ده.'}</p>
        </div>
        ${can('production.order.edit') ? `<label class="btn btn-ghost btn-sm" for="oPhotoInput">
          ${btnIcon('camera', o.model_image_path ? 'استبدل الصورة' : 'ارفع صورة')}</label>
        <input id="oPhotoInput" type="file" accept="image/*" style="display:none">` : ''}
      </div>
      <div id="modelPhotoBox" style="margin-top:10px"></div>
    </div>

    <div class="tabs" role="tablist">
      ${ORDER_TABS.map(([k, label]) => `<a role="tab" class="tab${k === active ? ' on' : ''}"
        aria-selected="${k === active}" href="#order/${esc(id)}/${k}">${esc(label)}${
      k === 'bundles' && liveBundles.length ? ` (${num(liveBundles.length)})` : ''}</a>`).join('')}
    </div>

    <div id="tabBody">
      ${active === 'production' ? `
        <h2>الكميات</h2>
        <p class="hint" style="margin:-6px 0 10px">اتقص ${num(o.cut_quantity)} من ${num(o.quantity)}</p>
        ${sizeMatrix(cutRows, hasColour)}

        <h2>مسار التشغيل</h2>
        ${tbl([
      { label: 'المرحلة', render: (r) => `<b>${esc(r.name_ar)}</b>
            ${Number(r.accepted_qty) < Number(r.cut_quantity) && r.due_date
          && daysBetween(r.due_date, todayISO()) > 0
          ? `<div class="chip chip-bad" style="margin-top:4px">متأخر</div>` : ''}` },
      { label: 'المقبول / المقصوص', num: true,
        render: (r) => `<span class="num">${num(r.accepted_qty)}</span> / <span class="num">${num(r.cut_quantity)}</span>` },
      { label: 'المرفوض', num: true, render: (r) => num(r.rejected_qty) },
      { label: 'تحت التشغيل', num: true, render: (r) => num(r.in_flight_qty) },
      { label: 'التقدم', render: (r) => {
        const cut = Number(r.cut_quantity);
        const pct = cut ? Math.round(Number(r.accepted_qty) / cut * 100) : 0;
        return `<div style="display:flex;align-items:center;gap:8px">
              <div class="bar" style="width:64px"><i style="width:${pct}%"></i></div>
              <span class="num">${pct}%</span></div>`;
      } },
      { label: 'الميعاد', render: (r) => dateAr(r.due_date) },
      { label: '', render: (r) => stageAction(r) },
    ], st.filter((s) => s.deps_done || Number(s.accepted_qty) > 0
      || Number(s.in_flight_qty) > 0), 'مفيش مراحل')}

        ${remaining > 0 && o.status === 'open' ? `
          <div id="cutInline"></div>` : ''}
      ` : ''}

      ${active === 'bundles' ? `
        <div class="phead-acts" style="margin-bottom:10px">
          <h2 style="margin:0">الشنط والأكواد</h2>
          <span style="flex:1"></span>
          ${liveBundles.length ? `
            <button class="btn btn-primary btn-sm" id="printAllLabels">${btnIcon('printer', 'طباعة كل الليبلات')}</button>
            <button class="btn btn-ghost btn-sm" id="labelSetup">إعداد الطابعة (ورق A4 · 50×30)</button>` : ''}
        </div>
        ${bundlesTable(liveBundles, o)}
      ` : ''}

      ${active === 'delivery' ? `
        <h2>البضاعة التامة والتسليم</h2>
        <p class="hint" style="margin:-6px 0 10px">
          جاهز ${num(readyQty)} · اتسلّم ${num(o.delivered_quantity)} ·
          متاح ${num(Math.max(0, readyQty - Number(o.delivered_quantity)))}
        </p>
        <p class="hint" style="margin:-6px 0 10px">
          الجاهز = اللي عدّى آخر مرحلة (الجودة النهائية والتعبئة). المتاح للتسليم =
          الجاهز − اللي اتسلّم + المرتجع اللي رجع للتشغيل أو المخزن.
        </p>
        ${deliveryMatrix(o, liveBundles, deliveries, returns, hasColour)}

        <h2>أذونات التسليم</h2>
        ${tbl([
        { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'التاريخ', render: (r) => dateAr(r.delivered_on) },
        { label: 'ملاحظات', render: (r) => esc(r.notes || '—') },
        { label: '', render: (r) => `<button class="btn btn-ghost btn-sm" data-doc="${esc(r.id)}">${btnIcon('printer', 'إذن')}</button>` },
      ], deliveries, 'لسه مفيش تسليم')}

        <h2>مرتجع العميل</h2>
        ${tbl([
        { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'التاريخ', render: (r) => dateAr(r.returned_on) },
        { label: 'اللون', render: (r) => esc(colourAr(r.colour)) },
        { label: 'المقاس', render: (r) => esc(r.size || '—') },
        { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
        { label: 'السبب', render: (r) => esc(r.reason || '—') },
        { label: 'التصرف', render: (r) => esc(returnDispAr(r.disposition)) },
      ], returns, 'مفيش مرتجعات')}

        <div style="display:flex;gap:8px;flex-wrap:wrap;margin-top:16px">
          ${readyQty > 0 ? '<button class="btn btn-primary" id="deliverBtn">إنشاء إذن تسليم</button>' : ''}
          ${Number(o.delivered_quantity) > 0
        ? `<button class="btn btn-ghost" id="returnBtn">${btnIcon('return', 'مرتجع من العميل')}</button>` : ''}
        </div>
      ` : ''}

      ${active === 'costing' ? `
        <h2>التكلفة والربحية</h2>
        <p class="hint" style="margin:-6px 0 10px">
          ${o.status === 'open' ? 'مبدئي' : 'نهائي'} · المطلوب ${num(o.quantity)} ·
          جاهز ${num(readyQty)} · اتسلّم ${num(o.delivered_quantity)} · مرتجع ${num(cost.returned_qty)}
        </p>
        ${tbl([
        { label: '', render: (r) => (COST_DRILL.has(r[0])
          ? `<button class="btn btn-ghost btn-sm cost-drill" data-cost="${esc(r[0])}"
               style="font-weight:700;justify-content:flex-start;text-align:start">${esc(r[0])}</button>`
          : `<b>${esc(r[0])}</b>`) },
        { label: '', num: true, render: (r) => (r[1] == null ? '—' : amount(r[1])) },
        { label: '', render: (r) => `<span class="hint">${esc(r[2])}</span>` },
      ], costingRows(o, cost, {
        materials: Number(cost.materials || 0),
        invoiced: Number(cost.invoiced || 0),
        shipping, overhead, direct: directExps,
      }), 'مفيش بيانات تكلفة')}
        <p class="hint" style="margin-top:10px">
          دوس على أي بند تكلفة عشان تشوف سطوره بالتواريخ.
          الأرقام مبدئية لحد ما الأمر يتقفل. نصيب المصروفات العامة بيتوزّع على القطع الجاهزة.
        </p>
        <div id="costDetailMount"></div>
      ` : ''}

      ${active === 'log' ? `
        <h2>التايم لاين</h2>
        ${tbl([
        { label: 'الوقت', render: (r) => esc(tsAr(r.at)) },
        { label: 'الحدث', key: 'description', wrap: true },
        { label: 'بواسطة', render: (r) => esc(r.actor || '—') },
      ], tl, 'مفيش أحداث')}
      ` : ''}
    </div>

    <div id="actionBox" style="margin-top:14px"></div>`;

  const printBtn = $('#printOrder');
  if (printBtn) printBtn.onclick = () => printOrderDoc(o, st, bundles);

  app.querySelectorAll('[data-act]').forEach((b) => {
    b.onclick = () => {
      const stage = b.dataset.stage;
      if (b.dataset.act === 'assign') renderStageAssign(o, stage, bundles);
      else renderStageReceive(o, stage, st, bundles);
    };
  });

  app.querySelectorAll('[data-label]').forEach((b) => {
    b.onclick = () => printLabels(o, bundles.find((x) => x.code === b.dataset.label));
  });

  const costCtx = { o, exps, assigns, invoices, stockMoves, purchases };
  app.querySelectorAll('.cost-drill').forEach((b) => {
    b.onclick = () => {
      const mount = $('#costDetailMount');
      if (!mount) return;
      const label = b.dataset.cost;
      mount.innerHTML = costDetailBlock(label, costCtx);
      const card = $('#costDetail');
      if (card) card.scrollIntoView({ behavior: 'smooth', block: 'nearest' });
    };
  });

  const printAll = $('#printAllLabels');
  if (printAll) printAll.onclick = () => printAllLabels(o, bundles);

  const setup = $('#labelSetup');
  if (setup) setup.onclick = () => printDoc('إعداد الطابعة', `
    ${docHeader('إعداد الطابعة', 'ورق A4 · ليبل 50×30 مم')}
    <p class="hint">اضبط إعدادات الطباعة كده عشان الليبلات تطلع على قد الورق بالظبط:</p>
    <table>
      <tbody>
        <tr><th>حجم الورق</th><td>A4</td></tr>
        <tr><th>الهوامش</th><td>بدون هوامش (None)</td></tr>
        <tr><th>المقاس</th><td>100% — مش «ملاءمة الصفحة»</td></tr>
        <tr><th>عدد الليبلات في الصف</th><td>3 ليبلات × 50×30 مم</td></tr>
        <tr><th>الاتجاه</th><td>طولي (Portrait)</td></tr>
      </tbody>
    </table>
    <p class="hint">بعد الطباعة الأولى، قيس الليبل بالمسطرة — لو الفرق أكبر من 2 مم غيّر «المقاس» بنسبة بسيطة.</p>`);

  app.querySelectorAll('[data-split]').forEach((b) => {
    b.onclick = async () => {
      if (b.dataset.busy) return;
      const total = Number(b.dataset.qty);
      const v = await formDialog(`تقسيم الشنطة ${b.dataset.code}`, [
        { key: 'quantity', label: 'عدد القطع في الشنطة الجديدة', type: 'number', required: true,
          hint: `الشنطة فيها ${num(total)} قطعة — الباقي هيفضل في ${b.dataset.code}` },
      ]);
      if (!v || !v.quantity) return;
      // One key per confirmation: a retried submit replays instead of splitting twice.
      const key = `split-${b.dataset.split}-${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
      b.dataset.busy = '1';
      try {
        const r = await rpc('rpc_split_bundle', {
          p_bundle: b.dataset.split, p_quantity: Number(v.quantity), p_key: key,
        });
        notify(`اتقسمت — الشنطة الجديدة ${r.bundle} فيها ${num(r.quantity)} قطعة`);
        pageOrder(id, 'bundles');
      } catch (e) { notifyErr(humanError(e)); } finally { delete b.dataset.busy; }
    };
  });
  app.querySelectorAll('[data-doc]').forEach((b) => {
    b.onclick = async () => {
      const d = deliveries.find((x) => x.id === b.dataset.doc);
      const lines = await table('deliveries', { order_id: id });
      printDeliveryDoc(o, d, lines);
    };
  });

  const cb = $('#cancelBtn');
  if (cb) cb.onclick = async () => {
    const v = await formDialog('إلغاء أمر التشغيل', [
      { key: 'why', label: 'سبب الإلغاء', required: true,
        hint: 'السبب بيتسجل في سجل التعديلات — اكتب حاجة تفرّق بيها الأمر بعدين' },
    ]);
    if (!v || !v.why) return;
    try { await rpc('rpc_cancel_production_order', { p_id: o.id, p_reason: v.why }); pageOrder(id); }
    catch (e) { notifyErr(humanError(e)); }
  };

  const closeBtn = $('#closeBtn');
  if (closeBtn) closeBtn.onclick = () => withBusy(closeBtn, 'بيقفل…', async () => {
    try {
      await rpc('rpc_close_production_order', { p_id: o.id });
      notify('الأمر اتقفل');
      pageOrder(id, 'costing');
    } catch (e) { notifyErr(humanError(e)); }
  });

  /* التعديل متاح طول ما الأمر مفتوح، حتى لو الكمية نزلت تحت اللي اتقص:
     غلطة القصة بتحصل فعلاً والتصحيح لازم يكون ممكن. */
  const editBtn = $('#editBtn');
  if (editBtn) editBtn.onclick = async () => {
    const v = await formDialog('تعديل الأمر — ' + o.code, [
      { key: 'quantity', label: 'الكمية المطلوبة', value: String(o.quantity), type: 'number',
        hint: `اتقص ${num(o.cut_quantity)} من ${num(o.quantity)} — تقدر تصحح الكمية حتى لو أقل` },
      { key: 'piece_price', label: 'سعر التصنيع للقطعة', value: String(o.piece_price), type: 'number' },
      { key: 'model', label: 'الموديل', value: o.model_name || '' },
      { key: 'order_date', label: 'تاريخ الأمر', value: (o.order_date || '').slice(0, 10), type: 'dmy' },
      { key: 'due_date', label: 'ميعاد التسليم', value: (o.due_date || '').slice(0, 10), type: 'dmy' },
      { key: 'notes', label: 'ملاحظات', value: o.notes || '', type: 'textarea' },
    ]);
    if (!v) return;
    try {
      await rpc('rpc_update_order', {
        p_id: o.id,
        p_quantity: v.quantity === '' ? null : Number(v.quantity),
        p_piece_price: v.piece_price === '' ? null : Number(v.piece_price),
        p_model: v.model || null,
        p_order_date: v.order_date || null,
        p_due_date: v.due_date || null,
        p_notes: v.notes || null,
      });
      notify('الأمر اتعدل');
      pageOrder(id);
    } catch (e) { notifyErr(humanError(e)); }
  };

  if ($('#cutInline')) renderCutForm(o, remaining, $('#cutInline'));

  /* الصورة بتتعرض برابط موقّع بيخلص بعد ٥ دقايق، فمفيش رابط دائم يتسرّب. */
  const showModelPhoto = async () => {
    const box = $('#modelPhotoBox');
    if (!box) return;
    if (!o.model_image_path) { box.innerHTML = ''; return; }
    try {
      const url = await OB.signedOrderImageUrl(o.model_image_path);
      box.innerHTML = url
        ? `<a href="${esc(url)}" target="_blank" rel="noopener">
             <img alt="موديل ${esc(o.model_name || o.code)}" src="${esc(url)}"
               style="max-width:260px;border-radius:8px;border:1px solid var(--paper-line)"></a>`
        : '';
    } catch (e) {
      box.innerHTML = '<div class="hint">مش قادر أعرض الصورة</div>';
    }
  };
  showModelPhoto();

  const photoInput = $('#oPhotoInput');
  if (photoInput) photoInput.onchange = async () => {
    const f = photoInput.files && photoInput.files[0];
    if (!f) return;
    if (!f.type.startsWith('image/')) { notifyErr('الملف لازم يكون صورة'); return; }
    try {
      const path = await OB.uploadOrderModelImage(f, o.code);
      await rpc('rpc_set_order_model_image', { p_order: o.id, p_path: path });
      notify('اتحفظت صورة الموديل');
      pageOrder(id, active);
    } catch (e) { notifyErr(humanError(e)); }
  };

  const delBtn = $('#deliverBtn');
  if (delBtn) delBtn.onclick = () => renderDeliveryForm(o, bundles);

  const retBtn = $('#returnBtn');
  if (retBtn) retBtn.onclick = () => renderReturnForm(o, bundles);
}

/* Customer returns come back per colour/size, so the form lists the pairs that
   were actually delivered on this order. */
function renderReturnForm(order, bundles) {
  const box = $('#actionBox');
  const pairs = [];
  bundles.forEach((b) => {
    const key = (b.colour || '') + '|' + (b.size || '');
    if (!pairs.find((p) => p.key === key)) {
      pairs.push({ key, colour: b.colour || '', size: b.size || '' });
    }
  });

  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">مرتجع من العميل</h2>
      <div class="grid g4">
        <div><label class="label">اللون / المقاس</label>
          <select id="rtPair">${pairs.map((p, i) =>
            `<option value="${i}">${esc(colourAr(p.colour))} · مقاس ${esc(p.size || '—')}</option>`).join('')}</select></div>
        <div><label class="label">الكمية</label>
          <input id="rtQty" class="input" type="number" min="1" step="1" value="1"></div>
        <div><label class="label">السبب</label>
          <input id="rtReason" class="input" placeholder="مقاس غلط"></div>
        <div><label class="label">التصرف</label>
          <select id="rtDisp">
            <option value="rework">يتعاد تشغيله</option>
            <option value="scrap">يتعدم</option>
            <option value="stock">يرجع للمخزن</option>
          </select></div>
      </div>
      <div style="display:flex;gap:8px;margin-top:12px">
        <button class="btn btn-primary" id="rtGo">تسجيل المرتجع</button>
        <button class="btn btn-ghost" id="rtCancel">إلغاء</button>
      </div>
    </div>`;

  $('#rtCancel').onclick = () => { box.innerHTML = ''; };
  $('#rtGo').onclick = async () => {
    const qty = Number($('#rtQty').value || 0);
    if (!qty || qty <= 0) { notify('اكتب كمية صحيحة'); return; }
    /* The reference app returns finished garments against an order. v2 only models
       fabric returns from a customer (rpc_return_customer_fabric: customer + metres),
       so there is no document to write here. Say so instead of posting fabric. */
    notifyErr(humanError(new Error(
      'E_NOT_IN_SYSTEM|مرتجع القطع الجاهزة لسه مش مسجّل في قاعدة البيانات — المتاح دلوقتي مرتجع القماش من شاشة المخزن')));
  };
}

/* ------------------------------------------------------------------ تسليم/استلام من شاشة الأمر */
/* A stage is handed over bundle by bundle; the dialog lists only the bundles that
   can actually start this stage right now. */
async function renderStageAssign(order, stage, bundles) {
  const box = $('#actionBox');
  const workers = (await view('workers')).filter((w) => w.kind === 'worker' && w.is_active);
  const queue = await view('bundle_queue', { order_id: order.id });
  // The queue has one row per (bundle, stage); keep one row per bundle here.
  const ready = queue.filter((q) => q.stage_code === stage && q.deps_done
    && !q.stage_done && !q.open_assignment)
    .filter((q, i, all) => all.findIndex((x) => x.bundle_id === q.bundle_id) === i);

  if (!ready.length) {
    box.innerHTML = `<div class="card"><div class="empty">مفيش شنط جاهزة للمرحلة دي دلوقتي</div></div>`;
    return;
  }

  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">تسليم ${esc(stageAr(stage))}</h2>
      <div class="grid g2">
        <div><label class="label">الشنطة</label>
          <select id="sBundle">${ready.map((q) => `<option value="${esc(q.bundle_id)}">${
            esc(bundleLabel(q))}</option>`).join('')}</select></div>
        <div><label class="label">الصنايعي</label>
          <select id="sEmp">${workers.map((w) => `<option value="${esc(w.id)}">${
            esc(w.name + (w.job_title ? ' — ' + w.job_title : ''))}</option>`).join('')}</select></div>
      </div>
      <div style="margin-top:12px;display:flex;gap:8px">
        <button class="btn btn-primary" id="sGo">سلّم</button>
        <button class="btn btn-ghost" id="sCancel">إلغاء</button>
      </div>
    </div>`;

  $('#sCancel').onclick = () => { box.innerHTML = ''; };
  $('#sGo').onclick = async () => {
    const picked = ready.find((q) => q.bundle_id === $('#sBundle').value);
    try {
      await rpc('rpc_assign_bundle', {
        p_code: picked ? picked.code : $('#sBundle').value,
        p_stage: stage, p_employee: $('#sEmp').value,
      });
      pageOrder(order.id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* Receiving what came back. Rejected pieces need a reason, so the form asks. */
async function renderStageReceive(order, stage, stages, bundles) {
  const box = $('#actionBox');
  const rows = await view('bundle_queue', { order_id: order.id });
  const out = rows.filter((q) => q.stage_code === stage && q.open_assignment);
  if (!out.length) {
    box.innerHTML = `<div class="card"><div class="empty">مفيش شغل خارج للمرحلة دي</div></div>`;
    return;
  }

  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">استلام ${esc(stageAr(stage))}</h2>
      <div class="grid g2">
        <div><label class="label">الشنطة</label>
          <select id="rPick">${out.map((q) => `<option value="${esc(q.open_assignment)}">${
            esc(bundleLabel(q) + ' مع ' + (q.current_holder || '—'))}</option>`).join('')}</select></div>
        <div><label class="label">الكمية المسلّمة</label>
          <input id="rQtyShow" class="input" disabled value="${num(out[0].quantity)}"></div>
      </div>
      <div class="grid g3" style="margin-top:12px">
        <div><label class="label">المقبول</label><input id="rAcc" class="input" type="number" min="0"></div>
        <div><label class="label">المرفوض</label><input id="rRej" class="input" type="number" min="0" value="0"></div>
        <div><label class="label">الإعادة</label><input id="rRew" class="input" type="number" min="0" value="0"></div>
      </div>
      <div style="margin-top:10px"><label class="label">سبب الرفض</label>
        <input id="rWhy" class="input" placeholder="خياطة، قص، بقعة…"></div>
      <p class="hint" id="rSum" style="margin:10px 0 0"></p>
      <div style="margin-top:12px;display:flex;gap:8px">
        <button class="btn btn-primary" id="rGo">استلام الشغل</button>
        <button class="btn btn-ghost" id="rCancel">إلغاء</button>
      </div>
    </div>`;

  const picked = () => out.find((q) => q.open_assignment === $('#rPick').value) || out[0];
  const qtyOf = () => Number(picked().quantity);

  const reset = () => {
    $('#rQtyShow').value = num(qtyOf());
    $('#rAcc').value = qtyOf();
    $('#rRej').value = 0; $('#rRew').value = 0; $('#rWhy').value = '';
    sum();
  };
  const sum = () => {
    const a = Number($('#rAcc').value || 0), r = Number($('#rRej').value || 0), w = Number($('#rRew').value || 0);
    const t = a + r + w;
    const el = $('#rSum');
    el.textContent = `المجموع ${num(t)} من ${num(qtyOf())}` + (t === qtyOf() ? ' ✓' : ' — لازم يساوي الكمية');
    el.style.color = t === qtyOf() ? 'var(--good)' : 'var(--bad)';
  };

  ['#rAcc', '#rRej', '#rRew'].forEach((s) => { $(s).oninput = sum; });
  $('#rPick').onchange = reset;
  $('#rCancel').onclick = () => { box.innerHTML = ''; };
  reset();

  $('#rGo').onclick = async () => {
    try {
      await rpc('rpc_receive_work', {
        p_assignment: $('#rPick').value,
        p_accepted: Number($('#rAcc').value || 0),
        p_rejected: Number($('#rRej').value || 0),
        p_rework: Number($('#rRew').value || 0),
        p_reason: $('#rWhy').value.trim() || null,
      });
      pageOrder(order.id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* ------------------------------------------------------------------ القص */
/* Two ways to cut: by size alone, or by colour × size. The operator writes the
   count once per colour (عدد اللون) or once per size (عدد المقاس), and the grid
   shows exactly which bundles will come out before anything is saved. */
function renderCutForm(order, remaining, container) {
  const box = container || $('#actionBox');
  let mode = 'size';            // 'size' = بالمقاسات فقط، 'colour' = مقاسات وألوان
  let sizes = [];
  let colours = [];
  const qty = {};               // "colour||size" → number

  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">قص وعمل شنط</h2>
      <p class="hint">الباقي من الأمر <b>${num(remaining)}</b> قطعة · اكتب المقاسات والألوان واضغط تطبيق</p>

      <div style="display:flex;gap:6px;margin:12px 0">
        <button class="btn btn-sm" id="mSize">بالمقاسات فقط</button>
        <button class="btn btn-sm" id="mColour">بالمقاسات والألوان</button>
      </div>

      <div class="grid g2">
        <div>
          <label class="label">المقاسات</label>
          <div style="display:flex;gap:6px">
            <input id="cSizes" class="input" placeholder="M, L, XL">
            <button class="btn btn-ghost" id="cApplySizes">تطبيق</button>
          </div>
          <p class="hint" style="margin:4px 0 0">مثلاً: M, L, XL أو 38, 40, 42</p>
        </div>
        <div id="cColourWrap">
          <label class="label">الألوان</label>
          <div style="display:flex;gap:6px">
            <input id="cColours" class="input" placeholder="أبيض، كحلي">
            <button class="btn btn-ghost" id="cApplyColours">تطبيق</button>
          </div>
          <p class="hint" style="margin:4px 0 0">مثلاً: أبيض، أزرق فاتح، كحلي</p>
        </div>
      </div>

      <div class="grid g3" style="margin-top:12px">
        <div><label class="label">عدد اللون</label>
          <input id="cPerColour" class="input" type="number" min="0" value="0">
          <p class="hint" style="margin:4px 0 0">عدد القطع لكل لون</p></div>
        <div><label class="label">عدد المقاس</label>
          <input id="cPerSize" class="input" type="number" min="0" value="0">
          <p class="hint" style="margin:4px 0 0">عدد القطع لكل مقاس</p></div>
        <div><label class="label">قطع في الشنطة</label>
          <input id="cBundle" class="input" type="number" min="1" value="40"></div>
      </div>

      <div id="cGrid" style="margin-top:14px"></div>

      <div style="margin-top:14px;display:flex;gap:8px;align-items:center;flex-wrap:wrap">
        <button class="btn btn-primary" id="cGo">قص وعمل الشنط</button>
        <span class="hint" id="cSum"></span>
      </div>
    </div>`;

  const perColour = () => Number($('#cPerColour').value || 0);
  const perSize = () => Number($('#cPerSize').value || 0);

  const paintMode = () => {
    const byColour = mode === 'colour';
    $('#mSize').className = 'btn btn-sm ' + (byColour ? 'btn-ghost' : 'btn-primary');
    $('#mColour').className = 'btn btn-sm ' + (byColour ? 'btn-primary' : 'btn-ghost');
    $('#cColourWrap').style.display = byColour ? '' : 'none';
    $('#cPerColour').disabled = !byColour;
    $('#cPerSize').disabled = byColour;
    $('#cPerColour').style.opacity = byColour ? 1 : .45;
    $('#cPerSize').style.opacity = byColour ? .45 : 1;
    if (!byColour) colours = [''];
    draw();
  };

  /* Fill writes values into the existing inputs instead of re-rendering, so the
     box the operator is typing in keeps focus and the caret. */
  const fill = () => {
    const v = mode === 'colour' ? perColour() : perSize();
    if (v) {
      if (mode === 'colour') {
        colours.forEach((c) => sizes.forEach((s) => { qty[c + '||' + s] = v; }));
      } else {
        sizes.forEach((s) => { qty['||' + s] = v; });
      }
    }
    sync();
  };

  const sync = () => {
    box.querySelectorAll('.qCell').forEach((inp) => {
      const k = inp.dataset.c + '||' + inp.dataset.s;
      inp.value = qty[k] || 0;
    });
    if (mode === 'colour') {
      box.querySelectorAll('tr[data-row]').forEach((tr) => {
        const c = tr.dataset.row;
        const t = sizes.reduce((u, s) => u + Number(qty[c + '||' + s] || 0), 0);
        tr.querySelector('.rowTotal').textContent = num(t);
      });
    }
    updateSum();
  };

  function draw() {
    if (!sizes.length) {
      $('#cGrid').innerHTML = '<div class="empty">اكتب المقاسات واضغط تطبيق</div>';
      $('#cSum').textContent = '';
      return;
    }

    if (mode === 'size') {
      // One row per size: the operator reads a size and writes its count.
      const body = sizes.map((s) => `<tr>
          <td><b>${esc(s)}</b></td>
          <td class="num"><input class="input qCell" data-c="" data-s="${esc(s)}" type="number"
            min="0" value="${qty['||' + s] || 0}" style="width:96px;text-align:center"></td>
        </tr>`).join('');
      $('#cGrid').innerHTML = `<div class="tbl-wrap"><table class="rtable">
        <thead><tr><th>المقاس</th><th class="th-num">عدد المقاس</th></tr></thead>
        <tbody>${body}</tbody></table></div>`;
    } else {
      const head = `<thead><tr><th>اللون</th>
          ${sizes.map((s) => `<th class="th-num">${esc(s)}</th>`).join('')}
          <th class="th-num">الإجمالي</th></tr></thead>`;
      const body = colours.map((c) => {
        const cells = sizes.map((s) => `<td class="num">
            <input class="input qCell" data-c="${esc(c)}" data-s="${esc(s)}" type="number"
              min="0" value="${qty[c + '||' + s] || 0}" style="width:82px;text-align:center">
          </td>`).join('');
        const total = sizes.reduce((t, s) => t + Number(qty[c + '||' + s] || 0), 0);
        return `<tr data-row="${esc(c)}"><td>${esc(c)}</td>${cells}
          <td class="num"><b class="rowTotal">${num(total)}</b></td></tr>`;
      }).join('');
      $('#cGrid').innerHTML = `<div class="tbl-wrap"><table class="rtable">${head}<tbody>${body}</tbody></table></div>`;
    }

    box.querySelectorAll('.qCell').forEach((inp) => {
      inp.oninput = () => {
        qty[inp.dataset.c + '||' + inp.dataset.s] = Number(inp.value || 0);
        sync();
      };
    });
    sync();
  }

  function updateSum() {
    const rows = mode === 'colour' ? colours : [''];
    const total = rows.reduce((t, c) => t + sizes.reduce((u, s) => u + Number(qty[c + '||' + s] || 0), 0), 0);
    const per = Number($('#cBundle').value || 40);
    const bundles = total ? Math.ceil(total / per) : 0;
    const over = total > remaining;
    $('#cSum').innerHTML = total
      ? `الإجمالي <b>${num(total)}</b> قطعة · حوالي <b>${num(bundles)}</b> شنطة`
        + (over ? ` — <span style="color:var(--bad)">أكبر من الباقي (${num(remaining)})</span>` : '')
      : '';
  }

  const parseList = (v) => v.split(/[,،\n]/).map((x) => x.trim()).filter(Boolean);

  $('#mSize').onclick = () => { mode = 'size'; paintMode(); };
  $('#mColour').onclick = () => { mode = 'colour'; paintMode(); };
  $('#cApplySizes').onclick = () => {
    sizes = parseList($('#cSizes').value);
    if (!sizes.length) { notify('اكتب المقاسات'); return; }
    Object.keys(qty).forEach((k) => { if (!sizes.includes(k.split('||')[1])) delete qty[k]; });
    fill();
  };
  $('#cApplyColours').onclick = () => {
    colours = parseList($('#cColours').value);
    if (!colours.length) { notify('اكتب الألوان'); return; }
    fill();
  };
  /* Redraw on `change`, not on every keystroke: the redraw replaces the input
     the operator is typing in. */
  $('#cPerColour').onchange = () => { if (mode === 'colour') fill(); };
  $('#cPerSize').onchange = () => { if (mode === 'size') fill(); };
  $('#cBundle').oninput = updateSum;

  $('#cGo').onclick = async () => {
    const rows = mode === 'colour' ? colours : [''];
    const lines = [];
    rows.forEach((c) => sizes.forEach((s) => {
      const q = Number(qty[c + '||' + s] || 0);
      if (q > 0) lines.push({ colour: c, size: s, quantity: q });
    }));
    if (!lines.length) { notify('اكتب الكميات في الجدول'); return; }
    const per = Math.max(1, Number($('#cBundle').value || 40));
    /* v2 takes explicit bundles rather than a size/colour grid plus a bundle size,
       so the split happens here: each grid cell is cut into ceil(qty/per) bundles.
       The remainder rides on the last bundle of the cell. The size travels with
       the bundle — the old program cut by size and colour, and the cutting table
       on the order screen is built from the bundles. */
    const bundles = [];
    lines.forEach((l) => {
      let left = l.quantity;
      while (left > 0) {
        const take = Math.min(per, left);
        bundles.push({ quantity: take, color: l.colour || null, size: l.size || null });
        left -= take;
      }
    });
    try {
      const r = await rpc('rpc_execute_cutting', {
        p_order: order.id, p_bundles: bundles,
      });
      notify(`اتعمل ${r.bundles} شنطة و ${num(r.pieces)} قطعة`);
      pageOrder(order.id);
    } catch (e) { notifyErr(humanError(e)); }
  };

  paintMode();
}

function renderDeliveryForm(order, bundles) {
  const box = $('#actionBox');
  const byGroup = {};
  // Only bundles that cleared the order's final stage are ready to ship.
  bundles.forEach((b) => {
    if (b.status !== 'finished') return;
    const k = (b.colour || '') + '|' + b.size;
    byGroup[k] = byGroup[k] || { colour: b.colour || '', size: b.size, qty: 0,
      label: colourAr(b.colour_label) };
    byGroup[k].qty += Number(b.quantity);
  });
  const groups = Object.values(byGroup)
    .sort((a, b) => (a.colour || '').localeCompare(b.colour || '', 'ar') || sizeCmp(a.size, b.size));
  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">إذن تسليم جديد</h2>
      <p class="hint">الجاهز للتسليم: <b>${num(order.ready_quantity)}</b> قطعة</p>
      ${groups.length ? `<div class="tbl-wrap" style="margin-top:10px"><table class="rtable">
        <thead><tr><th>اللون</th><th>المقاس</th><th class="th-num">المتاح</th><th class="th-num">الكمية</th></tr></thead>
        <tbody>${groups.map((g, i) => `<tr>
          <td>${esc(g.label)}</td><td>${esc(g.size)}</td><td class="num">${num(g.qty)}</td>
          <td class="num"><input class="input d-qty" data-i="${i}" type="number" min="0" value="0" style="max-width:110px"></td>
        </tr>`).join('')}</tbody></table></div>` : '<div class="empty">مفيش شنط جاهزة</div>'}
      <div style="margin-top:12px"><label class="label">ملاحظات</label><input id="dNotes" class="input"></div>
      <div style="margin-top:12px;display:flex;gap:8px">
        <button class="btn btn-primary" id="dGo">إنشاء الإذن</button>
        <button class="btn btn-ghost" id="dCancel">إلغاء</button>
      </div>
    </div>`;

  $('#dCancel').onclick = () => { box.innerHTML = ''; };
  $('#dGo').onclick = async () => {
    const lines = [];
    box.querySelectorAll('.d-qty').forEach((inp) => {
      const q = Number(inp.value || 0);
      if (q > 0) {
        const g = groups[Number(inp.dataset.i)];
        lines.push({ colour: g.colour, size: g.size, quantity: q });
      }
    });
    if (!lines.length) { notify('اكتب كمية واحدة على الأقل'); return; }
    /* A v2 delivery is one document with one total quantity; the colour/size grid
       is presentation. Sum it and hand the total over. */
    const total = lines.reduce((s, l) => s + Number(l.quantity || 0), 0);
    try {
      const r = await rpc('rpc_create_delivery', {
        p_order: order.id, p_quantity: total, p_notes: $('#dNotes').value.trim() || null,
      });
      notify('اتعمل الإذن ' + (r.code || ''));
      printDeliveryDoc({ ...order }, r, []);
      pageOrder(order.id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* ---------------------------------------------------------------- مستندات */
function printOrderDoc(o, stages, bundles) {
  printDoc(`أمر تشغيل ${o.code}`, `
    ${docHeader('أمر تشغيل', o.code)}
    <div class="party">
      <div><b>العميل</b>${esc(o.customer_name)}</div>
      <div><b>الموديل</b>${esc(o.model_name)}</div>
      <div><b>الكمية</b>${num(o.quantity)} قطعة</div>
      <div><b>سعر القطعة</b>${money(o.piece_price)}</div>
      <div><b>ميعاد التسليم</b>${dateAr(o.due_date)}</div>
      <div><b>الحالة</b>${esc(statusAr(o.status))}</div>
    </div>
    <table>
      <thead><tr><th>المرحلة</th><th>بتبدأ بعد</th><th class="th-num">سعر القطعة</th><th class="th-num">مقبول</th><th class="th-num">مرفوض</th></tr></thead>
      <tbody>${stages.map((s) => `<tr>
        <td>${esc(s.name_ar)}</td>
        <td>${esc(depListIn(s.depends_on, stages))}</td>
        <td class="num">${money(s.piece_price)}</td>
        <td class="num">${num(s.accepted_qty)}</td>
        <td class="num">${num(s.rejected_qty)}</td></tr>`).join('')}</tbody>
    </table>
    <h1 class="doc-title" style="margin-top:18px;font-size:14px">الشنط</h1>
    <table>
      <thead><tr><th>الكود</th><th>المقاس</th><th>اللون</th><th class="th-num">العدد</th><th>أكواد التشغيل</th></tr></thead>
      <tbody>${bundles.map((b) => `<tr>
        <td>${esc(b.code)}</td><td>${esc(b.size)}</td><td>${esc(colourAr(b.colour_label))}</td>
        <td class="num">${num(b.quantity)}</td>
        <td>${esc(b.first_code || '—')} → ${esc(b.last_code || '—')}</td></tr>`).join('')}</tbody>
    </table>
    <div class="sign"><div>توقيع رئيس العمال</div><div>توقيع الإدارة</div></div>
    <div class="foot">نظام المصنع — ${dateAr(new Date().toISOString())}</div>`);
}

function printLabels(order, bundle) {
  if (!bundle) return;
  printLabelSheet(order, [bundle]);
}

/* طباعة كل الليبلات: شنطة ورا شنطة على نفس الورقة، بنفس تنسيق الليبل الواحد. */
function printAllLabels(order, bundles) {
  const live = (bundles || []).filter((b) => b.status !== 'cancelled');
  if (!live.length) return;
  printLabelSheet(order, live);
}

function bundleCodes(bundle) {
  const n = Math.min(Number(bundle.quantity), 60);
  const codes = [];
  const first = String(bundle.first_code || '');
  const m = first.match(/^([A-Za-z]+)(\d+)$/);
  if (m) {
    const prefix = m[1], start = Number(m[2]);
    for (let i = 0; i < n; i++) codes.push(prefix + String(start + i).padStart(m[2].length, '0'));
  } else {
    for (let i = 0; i < n; i++) codes.push(bundle.code + '-' + (i + 1));
  }
  return codes;
}

function printLabelSheet(order, bundles) {
  const cells = [];
  bundles.forEach((bundle) => {
    bundleCodes(bundle).forEach((c) => {
      cells.push(`
    <div class="lbl-cell">
      <div class="lbl-top">${esc(order.model_name)} · ${esc(order.customer_name)}</div>
      <div class="lbl-mid">مقاس ${esc(bundle.size)} · ${esc(colourAr(bundle.colour_label))}</div>
      <div class="lbl-bar">${barcodeSVG(c, { height: 38, unit: 1.5, quiet: 6 })}</div>
      <div class="lbl-code mono">${esc(c)}</div>
      <div class="lbl-ord">${esc(order.code)} · ${esc(bundle.code)}</div>
    </div>`);
    });
  });

  const title = bundles.length === 1 ? `ليبلات ${bundles[0].code}` : 'ليبلات كل الشنط';
  printDoc(title, `
    ${docHeader('ليبلات قطع', bundles.length === 1 ? bundles[0].code : order.code)}
    <p class="hint">${num(cells.length)} ليبل من ${num(bundles.reduce((s, b) => s + Number(b.quantity), 0))} قطعة</p>
    <div class="labels">${cells.join('')}</div>
    <style>
      .labels{display:grid;grid-template-columns:repeat(3,1fr);gap:5mm;margin-top:6mm}
      .lbl-cell{border:1px dashed var(--dash);border-radius:4px;padding:3mm;text-align:center;
        page-break-inside:avoid;break-inside:avoid}
      .lbl-top{font-size:8px;color:var(--ink-soft)}
      .lbl-mid{font-size:10px;font-weight:700;margin:1mm 0}
      .lbl-bar svg{max-width:100%}
      .lbl-code{font-size:11px;font-weight:700;letter-spacing:.1em}
      .lbl-ord{font-size:7px;color:var(--ink-faint)}
      @media print{ .labels{grid-template-columns:repeat(3,1fr)} }
    </style>`);
}

function printDeliveryDoc(order, delivery, lines) {
  const total = lines.reduce((s, l) => s + Number(l.quantity), 0);
  printDoc(`إذن تسليم ${delivery.code}`, `
    ${docHeader('إذن تسليم', delivery.code)}
    <div class="party">
      <div><b>العميل</b>${esc(order.customer_name)}</div>
      <div><b>الأمر</b>${esc(order.code)} · ${esc(order.model_name)}</div>
      <div><b>التاريخ</b>${dateAr(delivery.delivered_on)}</div>
      <div><b>إجمالي القطع</b>${num(total)}</div>
    </div>
    <table>
      <thead><tr><th>اللون</th><th>المقاس</th><th class="th-num">الكمية</th></tr></thead>
      <tbody>${lines.map((l) => `<tr><td>${esc(l.colour)}</td><td>${esc(l.size)}</td>
        <td class="num">${num(l.quantity)}</td></tr>`).join('')}</tbody>
      <tfoot><tr><td colspan="2">الإجمالي</td><td class="num">${num(total)}</td></tr></tfoot>
    </table>
    ${delivery.notes ? `<p class="hint">ملاحظات: ${esc(delivery.notes)}</p>` : ''}
    <div class="bar-area">${barcodeSVG(delivery.code, { height: 48, unit: 1.8 })}</div>
    <div class="sign"><div>توقيع المستلم</div><div>توقيع المصنع</div></div>
    <div class="foot">نظام المصنع — ${dateAr(new Date().toISOString())}</div>`);
}

/* ============================================================================
   المخزن
   ========================================================================== */
async function pageWarehouse() {
  loading();
  const [fabric, customers, moves] = await Promise.all([
    view('fabric'), view('customers'), view('fabric_moves'),
  ]);
  const custFilter = window.__whCust || '';
  const shown = custFilter ? fabric.filter((f) => f.customer_id === custFilter) : fabric;
  const sortedMoves = [...moves].sort((a, b) =>
    String(b.txn_date || b.created_at).localeCompare(String(a.txn_date || a.created_at)));
  const shownMoves = custFilter
    ? sortedMoves.filter((m) => m.customer_id === custFilter) : sortedMoves;

  app.innerHTML = `
    ${pageHead('المخزن', 'قماش العملاء',
      `<button class="btn btn-primary" id="whReceive">${btnIcon('plus', 'استلام قماش')}</button>
       <button class="btn btn-ghost" id="whReturn">${btnIcon('return', 'مرتجع للعميل')}</button>`)}

    <section class="card">
      <label class="label" for="whCustFilter">العميل</label>
      <select id="whCustFilter" class="input">
        <option value="">كل العملاء</option>
        ${customers.map((c) => `<option value="${esc(c.id)}"
          ${c.id === custFilter ? 'selected' : ''}>${esc(c.name)}</option>`).join('')}
      </select>

      <h2>الأرصدة</h2>
      ${tbl([
        { label: 'العميل', key: 'customer_name' },
        { label: 'نوع القماش', render: (r) => esc(r.fabric_type || '—') },
        { label: 'اللون', key: 'colour' },
        { label: 'الرصيد', num: true, render: (r) =>
          `<b style="color:${Number(r.balance) < 0 ? 'var(--bad)' : 'inherit'}">${num(r.balance)}م</b>` },
      ], shown, 'مفيش قماش في المخزن')}
    </section>

    <section class="card">
      <h2 style="margin-top:0">آخر الحركات</h2>
      ${tbl([
        { label: 'التاريخ', render: (r) => dateAr(r.txn_date || r.created_at) },
        { label: 'الحركة', render: (r) => esc(moveAr(r.movement || r.kind)) },
        { label: 'العميل', render: (r) =>
          esc(r.customer_name || customers.find((c) => c.id === r.customer_id)?.name || '—') },
        { label: 'نوع القماش', render: (r) => esc(r.fabric_type || '—') },
        { label: 'اللون', key: 'colour' },
        { label: 'الكمية', num: true, render: (r) => `${num(Math.abs(r.quantity))}م` },
        { label: 'ملاحظات', render: (r) => esc(r.notes || '—') },
        { label: '', render: (r) => (r.movement === 'receive' && can('production.fabric.receive')
          ? `<button class="btn btn-sm btn-ghost" data-fabric="${esc(r.id)}">تعديل</button>` : '') },
      ], shownMoves.slice(0, 40), 'مفيش حركات')}
    </section>`;

  $('#whCustFilter').onchange = (e) => {
    window.__whCust = e.target.value;
    pageWarehouse();
  };

  app.querySelectorAll('[data-fabric]').forEach((b) => {
    b.onclick = async () => {
      const m = moves.find((x) => x.id === b.dataset.fabric);
      const v = await formDialog('تعديل استلام القماش', [
        { key: 'colour', label: 'اللون', value: m.colour || '' },
        { key: 'quantity', label: 'الكمية (متر)', value: String(Math.abs(m.quantity)), type: 'number' },
        { key: 'txn_date', label: 'التاريخ', value: (m.txn_date || '').slice(0, 10), type: 'dmy' },
        { key: 'notes', label: 'ملاحظات', value: m.notes || '', type: 'textarea' },
      ]);
      if (!v) return;
      try {
        await rpc('rpc_update_fabric_receipt', {
          p_id: m.id,
          p_quantity: v.quantity === '' ? null : Number(v.quantity),
          p_colour: v.colour || null,
          p_date: v.txn_date || null,
          p_notes: v.notes || null,
        });
        notify('الاستلام اتعدل');
        pageWarehouse();
      } catch (e) { notifyErr(humanError(e)); }
    };
  });

  $('#whReceive').onclick = () => fabricDialog('receive', customers, fabric, () => {
    window.__whCust = '';
    pageWarehouse();
  });
  $('#whReturn').onclick = () => fabricDialog('return', customers, fabric, () => {
    window.__whCust = '';
    pageWarehouse();
  });
}

/* استلام ومرتجع القماش بيشاركوا نفس الحوار؛ الفرق في الدالة اللي بتتنادى. */
function fabricDialog(kind, customers, fabric, done) {
  const isReturn = kind === 'return';
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal">
    <h3>${isReturn ? 'مرتجع قماش للعميل' : 'استلام قماش'}</h3>
    <div class="field">
      <label class="label" for="fbCust">العميل</label>
      <select class="input" id="fbCust">
        ${customers.map((c) => `<option value="${esc(c.id)}">${esc(c.name)}</option>`).join('')}
      </select>
    </div>

    <div id="fbLines"></div>
    <button type="button" class="btn btn-ghost" data-add-line>+ لون تاني</button>
    <datalist id="fbColours">
      ${[...new Set(fabric.map((f) => f.colour))].map((c) =>
        `<option value="${esc(c)}"></option>`).join('')}
    </datalist>
    <datalist id="fbTypes">
      ${[...new Set(fabric.map((f) => f.fabric_type).filter(Boolean))].map((t) =>
        `<option value="${esc(t)}"></option>`).join('')}
    </datalist>

    <div class="field">
      <label class="label" for="fbNotes">ملاحظات</label>
      <input class="input" id="fbNotes">
    </div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">${isReturn ? 'ترجيع' : 'استلام'}</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);

  const form = mask.querySelector('form');
  const close = () => mask.remove();
  const linesBox = mask.querySelector('#fbLines');
  const custSelect = mask.querySelector('#fbCust');

  /* في المرتجع بنورّي رصيد العميل للون والنوع المختارين عشان مايحاولش يرجّع
     أكتر منه. النوع جزء من المفتاح: نفس اللون بنوعين رصيدين مختلفين. */
  const showBalance = (row) => {
    const hint = row.querySelector('.fbBal');
    if (!isReturn) { hint.textContent = ''; return; }
    const colour = row.querySelector('.fbColour').value.trim();
    const type = row.querySelector('.fbType').value.trim();
    const match = fabric.find((f) => f.customer_id === custSelect.value
      && f.colour === colour
      && (f.fabric_type || '') === type);
    hint.textContent = colour
      ? (match ? `الرصيد المتاح ${num(match.balance)} متر` : 'مفيش رصيد للون والنوع دول')
      : '';
  };

  const addLine = () => {
    const row = document.createElement('div');
    row.className = 'pb-line';
    row.innerHTML = `<div class="pb-line-grid">
        <div class="field">
          <label class="label">نوع القماش</label>
          <input class="input fbType" list="fbTypes" autocomplete="off"
                 placeholder="قطن، بوليستر…">
        </div>
        <div class="field">
          <label class="label">اللون</label>
          <input class="input fbColour" list="fbColours" autocomplete="off">
        </div>
        <div class="field">
          <label class="label">عدد الأمتار</label>
          <input class="input fbQty" type="number" min="0.01" step="0.01">
        </div>
        <div class="field">
          <label class="label">&nbsp;</label>
          <button type="button" class="btn btn-sm btn-ghost fbDel">حذف</button>
        </div>
      </div>
      <div class="hint fbBal"></div>`;
    linesBox.appendChild(row);
    row.querySelector('.fbDel').onclick = () => {
      if (linesBox.children.length > 1) row.remove();
    };
    if (isReturn) {
      row.querySelector('.fbType').oninput = () => showBalance(row);
      row.querySelector('.fbColour').oninput = () => showBalance(row);
    }
  };

  mask.querySelector('[data-add-line]').onclick = addLine;
  addLine();

  /* السطور الفاضية بتتساب برة؛ اللي بيتحفظ هو اللي فيه لون وكمية. */
  const readLines = () => [...linesBox.querySelectorAll('.pb-line')].map((r) => ({
    color: r.querySelector('.fbColour').value.trim(),
    fabric_type: r.querySelector('.fbType').value.trim() || null,
    meters: Number(r.querySelector('.fbQty').value || 0),
  })).filter((l) => l.color && l.meters > 0);

  form.onsubmit = async (e) => {
    e.preventDefault();
    const lines = readLines();
    if (!lines.length) { notify('اكتب لون وكمية على الأقل'); return; }
    const payload = {
      p_customer: custSelect.value,
      p_lines: lines,
      p_notes: mask.querySelector('#fbNotes').value.trim() || null,
    };
    try {
      await rpc(isReturn ? 'rpc_return_fabric' : 'rpc_receive_fabric', payload);
      close();
      done();
    } catch (err) { notifyErr(humanError(err)); }
  };
  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
  linesBox.querySelector('.fbType').focus();
}

/* ============================================================================
   العملاء + فاتورة PDF
   ========================================================================== */
async function pageCustomers() {
  loading();
  const [customers, accounts] = await Promise.all([
    view('customers'), view('customer_accounts').catch(() => []),
  ]);
  /* الأرصدة في view منفصل، فبنلزّقها بالعميل بدل ما نعمل استعلام لكل صف. */
  const byCustomer = new Map(accounts.map((a) => [a.customer_id, a]));
  const withMoney = customers.map((c) => ({ ...c, ...(byCustomer.get(c.id) || {}) }));
  const q = (window.__custQ || '').trim();
  const filtered = q
    ? withMoney.filter((c) => `${c.name} ${c.code} ${c.phone || ''}`.includes(q))
    : withMoney;

  app.innerHTML = `
    ${pageHead('العملاء', `${num(customers.length)} عميل`,
      `<button class="btn btn-primary" id="newCust">${btnIcon('plus', 'عميل جديد')}</button>`)}

    <section class="card">
      <div class="card-head">
        <h2>كل العملاء</h2>
        <input class="input card-search" id="custSearch" type="search"
               placeholder="بالاسم أو الكود أو التليفون"
               value="${esc(q)}" autocomplete="off">
      </div>
      ${filtered.length ? `<div class="cust-list">${filtered.map((c) => `
        <div class="cust-row">
          <a class="btn btn-ghost btn-sm cust-open" href="#customer/${esc(c.id)}">فتح الحساب</a>
          <div class="cust-money">
            <div><span class="cust-lbl">إجمالي الفواتير</span><b>${money(c.invoiced_total || 0)}</b></div>
            <div><span class="cust-lbl">المدفوع</span><b>${money(c.paid_total || 0)}</b></div>
            <div><span class="cust-lbl">المتبقي</span>
              <b class="${Number(c.outstanding_total || 0) > 0 ? 'cust-due' : ''}">${money(c.outstanding_total || 0)}</b></div>
          </div>
          <div class="cust-who">
            <div class="cust-name">${esc(c.name)}</div>
            <div class="cust-meta">
              <span class="mono">${esc(c.code)}</span>
              ${c.operating_letter ? `<span class="chip chip-open mono">${esc(c.operating_letter)}</span>` : ''}
              ${c.phone ? `<span dir="ltr">${esc(c.phone)}</span>` : ''}
              ${c.is_active ? '' : '<span class="chip chip-bad">موقوف</span>'}
            </div>
          </div>
        </div>`).join('')}</div>` : `<div class="empty">${q ? 'مفيش عميل بالاسم ده' : 'مفيش عملاء لسه'}</div>`}
    </section>`;

  const search = $('#custSearch');
  search.oninput = () => {
    window.__custQ = search.value;
    const caret = search.value;
    pageCustomers().then(() => {
      const el = $('#custSearch');
      if (el) { el.focus(); el.setSelectionRange(caret.length, caret.length); }
    });
  };

  $('#newCust').onclick = async () => {
    const v = await formDialog('عميل جديد', [
      { key: 'name', label: 'اسم العميل', required: true },
      { key: 'letter', label: 'حرف التشغيل', maxlength: 2,
        hint: 'حرف واحد أو اتنين بيبدأ بيهم كود الشنط بتاعة العميل — سيبه فاضي والنظام يختار.' },
      { key: 'phone', label: 'التليفون (اختياري)', type: 'tel' },
      { key: 'address', label: 'العنوان (اختياري)', type: 'textarea' },
    ]);
    if (!v || !v.name.trim()) return;
    try {
      await rpc('rpc_create_customer', {
        p_name: v.name.trim(),
        p_letter: (v.letter || '').trim().toUpperCase() || null,
        p_phone: v.phone || null,
        p_address: v.address || null,
      });
      notify('اتضاف العميل');
      pageCustomers();
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* ============================================================================
   الموردين — كل مورد له حساب جاري.
   الشراء ممكن يكون كاش أو بالأجل؛ المتبقي بيتجمع في v_supplier_balances من
   المستندات نفسها، فمفيش رصيد مخزَّن يتناقض مع الحركات.
   ========================================================================== */
async function pageSuppliers() {
  loading();
  const suppliers = await view('suppliers');
  const q = (window.__supQ || '').trim();
  const filtered = q
    ? suppliers.filter((x) => `${x.name} ${x.code} ${x.phone || ''}`.includes(q))
    : suppliers;
  const owed = suppliers.reduce((sum, x) => sum + Number(x.outstanding_balance || 0), 0);

  app.innerHTML = `
    ${pageHead('الموردين', `${num(suppliers.length)} مورد`,
      can('supplier.create')
        ? `<button class="btn btn-primary" id="newSup">${btnIcon('plus', 'مورد جديد')}</button>` : '')}

    ${owed > 0 ? `<div class="card tight" style="margin-bottom:12px">
      <div style="display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap">
        <b>إجمالي اللي على المصنع للموردين</b>
        <b style="font-size:1.2rem;color:var(--bad)">${money(owed)}</b>
      </div>
    </div>` : ''}

    <section class="card">
      <div class="card-head">
        <h2>كل الموردين</h2>
        <input class="input card-search" id="supSearch" type="search"
               placeholder="بالاسم أو الكود أو التليفون" value="${esc(q)}" autocomplete="off">
      </div>
      ${filtered.length ? `<div class="cust-list">${filtered.map((x) => `
        <div class="cust-row">
          <button class="btn btn-ghost btn-sm cust-open" data-pay="${esc(x.id)}"
            ${Number(x.outstanding_balance || 0) <= 0 || !can('supplier.payment.create') ? 'disabled' : ''}>سداد</button>
          <div class="cust-money">
            <div><span class="cust-lbl">المشتريات</span><b>${money(x.purchases_total || 0)}</b></div>
            <div><span class="cust-lbl">المدفوع</span><b>${money(x.paid_total || 0)}</b></div>
            <div><span class="cust-lbl">المتبقي</span>
              <b class="${Number(x.outstanding_balance || 0) > 0 ? 'cust-due' : ''}">${money(x.outstanding_balance || 0)}</b></div>
          </div>
          <div class="cust-who">
            <div class="cust-name">${esc(x.name)}</div>
            <div class="cust-meta">
              <span class="mono">${esc(x.code)}</span>
              ${x.phone ? `<span dir="ltr">${esc(x.phone)}</span>` : ''}
              ${x.is_active ? '' : '<span class="chip chip-bad">موقوف</span>'}
            </div>
          </div>
        </div>`).join('')}</div>` : `<div class="empty">${q ? 'مفيش مورد بالاسم ده' : 'مفيش موردين لسه'}</div>`}
    </section>`;

  const search = $('#supSearch');
  search.oninput = () => {
    window.__supQ = search.value;
    const caret = search.value;
    pageSuppliers().then(() => {
      const el = $('#supSearch');
      if (el) { el.focus(); el.setSelectionRange(caret.length, caret.length); }
    });
  };

  const newBtn = $('#newSup');
  if (newBtn) newBtn.onclick = async () => {
    const v = await formDialog('مورد جديد', [
      { key: 'name', label: 'اسم المورد', required: true },
      { key: 'phone', label: 'التليفون', type: 'tel', half: true },
      { key: 'phone2', label: 'تليفون تاني', type: 'tel', half: true },
      { key: 'address', label: 'العنوان', type: 'textarea' },
      { key: 'notes', label: 'ملاحظات' },
    ]);
    if (!v || !v.name.trim()) return;
    try {
      await rpc('rpc_create_supplier', { p: v });
      notify('اتضاف المورد');
      pageSuppliers();
    } catch (e) { notifyErr(humanError(e)); }
  };

  app.querySelectorAll('[data-pay]').forEach((b) => {
    b.onclick = () => openSupplierPayment(suppliers.find((x) => x.id === b.dataset.pay), pageSuppliers);
  });
}

/* سداد للمورد: بيخرج من الخزنة وبيقلّل المتبقي في نفس اللحظة. */
function openSupplierPayment(sup, onDone) {
  if (!sup) return;
  table('financial_accounts').then((accounts) => {
    const mask = document.createElement('div');
    mask.className = 'mask';
    mask.innerHTML = `<form class="modal">
      <div class="modal-head">
        <h3>سداد للمورد — ${esc(sup.name)}</h3>
        <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
      </div>
      <div class="card tight" style="margin-bottom:12px">
        <div style="display:flex;justify-content:space-between">
          <span>المتبقي للمورد</span><b style="color:var(--bad)">${money(sup.outstanding_balance || 0)}</b>
        </div>
      </div>
      <label class="block"><span class="label">المبلغ</span>
        <input class="input" id="spAmt" type="number" min="0" step="0.01"
               value="${Number(sup.outstanding_balance || 0).toFixed(2)}" required></label>
      <label class="block"><span class="label">من حساب</span>
        <select class="input" id="spAcct" required><option value="">اختار…</option>
          ${(accounts || []).map((a) => `<option value="${esc(a.id)}">${esc(a.name)}</option>`).join('')}
        </select></label>
      <label class="block"><span class="label">التاريخ</span>
        <input class="input date-in" id="spDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(todayIso()))}"></label>
      <label class="block"><span class="label">ملاحظات</span>
        <input class="input" id="spNotes"></label>
      <div class="acts">
        <button type="submit" class="btn btn-primary">تسجيل السداد</button>
        <button type="button" class="btn btn-ghost" data-cancel>رجوع</button>
      </div>
    </form>`;
    document.body.appendChild(mask);
    mask.tabIndex = -1; mask.focus();
    const close = () => mask.remove();
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
    mask.onclick = (e) => { if (e.target === mask) close(); };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });

    mask.querySelector('form').onsubmit = async (e) => {
      e.preventDefault();
      const amount = Number(mask.querySelector('#spAmt').value || 0);
      const account = mask.querySelector('#spAcct').value;
      if (!(amount > 0)) { notify('اكتب مبلغ أكبر من صفر'); return; }
      if (!account) { notify('اختار الحساب اللي هيدفع'); return; }
      const btn = mask.querySelector('button[type=submit]');
      btn.disabled = true;
      try {
        await rpc('rpc_pay_supplier', { p: {
          supplier: sup.id, account, amount,
          date: dateVal(mask.querySelector('#spDate'), 'التاريخ'),
          notes: mask.querySelector('#spNotes').value.trim() || null,
          method: 'cash',
        } });
        notify('اتسجل السداد');
        close();
        onDone();
      } catch (err) { notifyErr(humanError(err)); btn.disabled = false; }
    };
  }).catch((e) => notifyErr(humanError(e)));
}

/* ============================================================================
   شاشة العميل — 4 مؤشرات + 5 تابات، نفس هيكل المرجع.
   كل رقم هنا مجموع من المستندات نفسها؛ مفيش رصيد مخزَّن، فإلغاء أي مستند
   بيصحّح المؤشرات فورًا بدل ما يسب وراه رقم قديم.
   ========================================================================== */
const CUST_TABS = [
  ['statement', 'كشف حساب'],
  ['invoices', 'الفواتير'],
  ['payments', 'الدفعات'],
  ['credits', 'إشعار دائن'],
  ['orders', 'أوامر الإنتاج'],
];

const invoiceChip = (s) => (s === 'void'
  ? '<span class="chip chip-bad">ملغية</span>'
  : '<span class="chip chip-open">مفتوحة</span>');

async function pageCustomer(id, tab) {
  loading();
  const [customers, orders, fabric, accounts, invStatus, invoices, payments, allocs,
    notes, acctRows] = await Promise.all([
    view('customers'), view('orders'), view('fabric'), view('accounts'),
    view('invoice_status'), view('invoices', { customer_id: id }),
    view('payments', { customer_id: id }), table('payment_allocations'),
    table('credit_notes', { customer_id: id }), table('financial_accounts'),
  ]);

  const c = customers.find((x) => x.id === id);
  if (!c) { app.innerHTML = '<div class="err">العميل مش موجود</div>'; return; }

  const myOrders = orders.filter((o) => o.customer_id === id);
  const myFabric = fabric.filter((f) => f.customer_id === id);
  const myInv = invoices.filter((i) => i.customer_id === id);
  const myPay = payments.filter((p) => p.customer_id === id);
  const myNotes = notes.filter((n) => n.customer_id === id);
  const myInvIds = new Set(myInv.map((i) => i.id));
  const myPayIds = new Set(myPay.map((p) => p.id));
  const myAllocs = allocs.filter((a) => myInvIds.has(a.invoice_id) || myPayIds.has(a.payment_id));

  const invById = Object.fromEntries(myInv.map((i) => [i.id, i]));
  const payById = Object.fromEntries(myPay.map((p) => [p.id, p]));

  /* نفس الأرقام الأربعة اللي في المرجع، محسوبة من المستندات المفتوحة بس. */
  const openInv = myInv.filter((i) => i.status === 'active');
  const openPay = myPay.filter((p) => p.status === 'active');
  const openNotes = myNotes.filter((n) => n.status === 'active');
  const openAllocs = myAllocs.filter((a) => payById[a.payment_id]
    && payById[a.payment_id].status === 'active'
    && invById[a.invoice_id] && invById[a.invoice_id].status === 'active');

  const sum = (arr, f) => arr.reduce((s, x) => s + Number(f(x) || 0), 0);
  const invoicedTotal = sum(openInv, (i) => i.amount);
  const paidTotal = sum(openPay, (p) => p.amount);
  const allocTotal = sum(openAllocs, (a) => a.amount);
  const creditedTotal = sum(openNotes, (n) => n.amount);
  const unallocated = paidTotal - allocTotal;
  const outstanding = invoicedTotal - allocTotal - creditedTotal;

  const active = CUST_TABS.some(([k]) => k === tab) ? tab : 'statement';
  const canInv = can('customer.invoice.create');
  const canPay = can('customer.payment.create');
  const canCn = can('customer.creditnote.create');

  app.innerHTML = `
    <a class="link" href="#customers">${icon('chevron', 14)} العملاء</a>
    <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:12px;flex-wrap:wrap;margin-top:8px">
      <div>
        <h1 style="margin:0">${esc(c.name)}</h1>
        <p class="sub" style="margin:4px 0 0">
          <span class="mono">${esc(c.code)}</span> · حرف التشغيل
          <span class="chip chip-open mono">${esc(c.operating_letter)}</span>
          ${c.is_active ? '<span class="chip chip-done">شغال</span>'
    : '<span class="chip chip-bad">موقوف</span>'}
          ${c.phone ? ' · <span dir="ltr">' + esc(c.phone) + '</span>' : ''}
        </p>
      </div>
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        <button class="btn btn-ghost" id="editCust">${btnIcon('pencil', 'تعديل')}</button>
        ${c.is_active ? '<button class="btn btn-ghost" id="toggleCust">إيقاف</button>'
    : '<button class="btn btn-ghost" id="toggleCust">تشغيل</button>'}
      </div>
    </div>
    <div id="custEditBox"></div>

    <div class="grid g4" style="margin:14px 0">
      <div class="kpi"><div class="lbl">إجمالي الفواتير</div>
        <div class="val">${money(invoicedTotal)}</div></div>
      <div class="kpi"><div class="lbl">المدفوع</div>
        <div class="val">${money(paidTotal)}</div></div>
      <div class="kpi"><div class="lbl">سلفة غير مخصصة</div>
        <div class="val">${money(unallocated)}</div></div>
      <div class="kpi"><div class="lbl">المتبقي</div>
        <div class="val" style="color:${outstanding > 0 ? 'var(--bad)' : 'var(--good)'}">${money(outstanding)}</div></div>
    </div>

    <div class="tabs" role="tablist">
      ${CUST_TABS.map(([k, label]) => `<a role="tab" class="tab${k === active ? ' on' : ''}"
        aria-selected="${k === active}" href="#customer/${esc(id)}/${k}">${esc(label)}</a>`).join('')}
    </div>

    <div id="tabBody">${customerTab(active, {
    id, c, myOrders, myFabric, myInv, myPay, myNotes, myAllocs, invById, payById,
    acctRows, accounts, invStatus, canInv, canPay, canCn,
  })}</div>`;

  wireCustomerTab(active, {
    id, c, myOrders, myInv, myPay, myNotes, myAllocs, invById, payById, acctRows,
  });
}

/* التابات الخمسة. كل تاب بيقرأ من نفس المستندات، فمفيش نسختين من الحقيقة. */
function customerTab(active, ctx) {
  const { myOrders, myFabric, myInv, myPay, myNotes, myAllocs, invById, payById,
    acctRows, accounts, invStatus, canInv, canPay, canCn } = ctx;

  if (active === 'orders') {
    return `
      <h2>أوامر الإنتاج</h2>
      ${tbl([
    { label: 'الكود', render: (r) => `<a class="link" href="#order/${r.id}">${esc(r.code)}</a>` },
    { label: 'الموديل', key: 'model_name' },
    { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
    { label: 'سعر القطعة', num: true, render: (r) => money(r.piece_price) },
    { label: 'الإجمالي', num: true, render: (r) => money(Number(r.quantity) * Number(r.piece_price)) },
    { label: 'الحالة', render: (r) => chip(r.status) },
  ], myOrders, 'مفيش أوامر')}
      <h2>قماش العميل</h2>
      ${tbl([
    { label: 'اللون', key: 'colour' },
    { label: 'الرصيد', num: true, render: (r) => num(r.balance) + ' متر' },
  ], myFabric, 'مفيش قماش')}`;
  }

  if (active === 'invoices') {
    const rows = myInv.slice().sort((a, b) => String(b.invoice_date).localeCompare(String(a.invoice_date)));
    const st = Object.fromEntries((invStatus || []).map((r) => [r.id, r]));
    return `
      ${canInv ? `<div class="card">
        <h2 style="margin-top:0">فاتورة جديدة</h2>
        <div class="grid g3">
          <div><label class="label" for="invDate">التاريخ</label>
            <input class="input date-in" id="invDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(todayIso()))}"></div>
          <div><label class="label" for="invAmount">المبلغ</label>
            <input class="input" id="invAmount" type="number" min="0" step="0.01"></div>
          <div><label class="label" for="invDesc">البيان</label>
            <input class="input" id="invDesc" placeholder="مثلاً: دفعة جاكيت تومي"></div>
        </div>
        <div class="field" style="margin-top:10px">
          <label class="label" for="invOrders">على أوامر (اختياري)</label>
          <select class="input" id="invOrders" multiple size="${Math.min(4, Math.max(2, myOrders.length))}">
            ${myOrders.filter((o) => o.status === 'open').map((o) =>
    `<option value="${esc(o.id)}">${esc(o.code)} — ${esc(o.model_name || '')} — ${money(Number(o.quantity) * Number(o.piece_price))}</option>`).join('')}
          </select>
          <div class="hint">اختار أمر أو أكثر والمبلغ بيتوزّع عليهم بالتساوي، والتكلفة بتعرف المفوتر.</div>
        </div>
        <div style="margin-top:12px"><button class="btn btn-primary" id="invSave">تسجيل الفاتورة</button></div>
      </div>` : ''}
      <h2>الفواتير</h2>
      ${tbl([
    { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
    { label: 'التاريخ', render: (r) => dateAr(r.invoice_date) },
    { label: 'البيان', render: (r) => esc(r.description || '—'), wrap: true },
    { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
    { label: 'المسدد', num: true, render: (r) => money((st[r.id] || {}).paid_amount) },
    { label: 'المتبقي', num: true, render: (r) => money((st[r.id] || {}).remaining_amount) },
    { label: 'الحالة', render: (r) => invoiceChip(r.status) },
    { label: '', render: (r) => (r.status === 'active' && can('customer.invoice.void')
      ? `<button class="btn btn-ghost btn-sm" data-void-inv="${esc(r.id)}">إلغاء</button>` : '') },
  ], rows, 'مفيش فواتير')}`;
  }

  if (active === 'payments') {
    const rows = myPay.slice().sort((a, b) => String(b.payment_date).localeCompare(String(a.payment_date)));
    const openInv = myInv.filter((i) => i.status === 'active');
    return `
      ${canPay ? `<div class="card">
        <h2 style="margin-top:0">تسجيل دفعة</h2>
        <div class="grid g3">
          <div><label class="label" for="payAcct">الخزنة / البنك</label>
            <select class="input" id="payAcct">
              <option value="">اختار…</option>
              ${(acctRows || []).map((a) => `<option value="${esc(a.id)}">${esc(a.name)}</option>`).join('')}
            </select></div>
          <div><label class="label" for="payAmount">المبلغ</label>
            <input class="input" id="payAmount" type="number" min="0" step="0.01"></div>
          <div><label class="label" for="payDate">التاريخ</label>
            <input class="input date-in" id="payDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(todayIso()))}"></div>
          <div><label class="label" for="payReceipt">رقم الإيصال (اختياري)</label>
            <input class="input" id="payReceipt" dir="ltr"></div>
          <div><label class="label" for="payNotes">ملاحظات</label>
            <input class="input" id="payNotes"></div>
          <div><label class="label" for="payInv">تخصيص على فاتورة</label>
            <select class="input" id="payInv">
              <option value="">من غير تخصيص</option>
              ${openInv.map((i) => `<option value="${esc(i.id)}">${esc(i.code)} — ${money(i.amount)}</option>`).join('')}
            </select>
            <div class="hint">سيّبها فاضية والدفعة تفضل سلفة غير مخصصة</div></div>
        </div>
        <div style="margin-top:12px"><button class="btn btn-primary" id="paySave">تسجيل الدفعة</button></div>
      </div>` : ''}
      <h2>الدفعات</h2>
      ${tbl([
    { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
    { label: 'التاريخ', render: (r) => dateAr(r.payment_date) },
    { label: 'الخزنة', render: (r) => esc(acctName(r.account_id)) },
    { label: 'الإيصال', render: (r) => `<span dir="ltr">${esc(r.receipt_no || '—')}</span>` },
    { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
    { label: 'المخصص', num: true, render: (r) => money(allocOf(r.id)) },
    { label: 'الحالة', render: (r) => invoiceChip(r.status) },
    { label: '', render: (r) => (r.status === 'active' && can('customer.payment.void')
      ? `<button class="btn btn-ghost btn-sm" data-void-pay="${esc(r.id)}">إلغاء</button>` : '') },
  ], rows, 'مفيش دفعات')}
      <h2>التخصيصات</h2>
      ${tbl([
    { label: 'الدفعة', render: (r) => esc((payById[r.payment_id] || {}).code || '—') },
    { label: 'الفاتورة', render: (r) => esc((invById[r.invoice_id] || {}).code || '—') },
    { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
  ], myAllocs, 'مفيش تخصيصات')}`;
  }

  if (active === 'credits') {
    const rows = myNotes.slice().sort((a, b) => String(b.note_date).localeCompare(String(a.note_date)));
    const openInv = myInv.filter((i) => i.status === 'active');
    return `
      ${canCn ? `<div class="card">
        <h2 style="margin-top:0">إشعار دائن جديد</h2>
        <div class="grid g3">
          <div><label class="label" for="cnInv">على فاتورة</label>
            <select class="input" id="cnInv">
              <option value="">من غير فاتورة</option>
              ${openInv.map((i) => `<option value="${esc(i.id)}">${esc(i.code)} — ${money(i.amount)}</option>`).join('')}
            </select></div>
          <div><label class="label" for="cnAmount">المبلغ</label>
            <input class="input" id="cnAmount" type="number" min="0" step="0.01"></div>
          <div><label class="label" for="cnDate">التاريخ</label>
            <input class="input date-in" id="cnDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(todayIso()))}"></div>
          <div style="grid-column:span 3"><label class="label" for="cnReason">السبب</label>
            <input class="input" id="cnReason" placeholder="مثلاً: خصم على 20 قطعة"></div>
        </div>
        <div style="margin-top:12px"><button class="btn btn-primary" id="cnSave">تسجيل الإشعار</button></div>
      </div>` : ''}
      <h2>إشعارات الدائن</h2>
      ${tbl([
    { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
    { label: 'التاريخ', render: (r) => dateAr(r.note_date) },
    { label: 'الفاتورة', render: (r) => esc((invById[r.invoice_id] || {}).code || '—') },
    { label: 'السبب', render: (r) => esc(r.reason || '—'), wrap: true },
    { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
    { label: 'الحالة', render: (r) => invoiceChip(r.status) },
    { label: '', render: (r) => (r.status === 'active' && can('customer.creditnote.void')
      ? `<button class="btn btn-ghost btn-sm" data-void-cn="${esc(r.id)}">إلغاء</button>` : '') },
  ], rows, 'مفيش إشعارات دائن')}`;
  }

  /* كشف حساب: كل حركة مؤثرة في رصيد العميل، مرتبة بالتاريخ، برصيد تراكمي. */
  const events = [];
  myInv.forEach((i) => {
    if (i.status !== 'active') return;
    events.push({ d: i.invoice_date, t: 'فاتورة', ref: i.code, desc: i.description,
      debit: Number(i.amount), credit: 0, seq: 1 });
  });
  myPay.forEach((p) => {
    if (p.status !== 'active') return;
    events.push({ d: p.payment_date, t: 'دفعة', ref: p.code,
      desc: p.receipt_no ? 'إيصال ' + p.receipt_no : (p.notes || ''),
      debit: 0, credit: Number(p.amount), seq: 2 });
  });
  myNotes.forEach((n) => {
    if (n.status !== 'active') return;
    events.push({ d: n.note_date, t: 'إشعار دائن', ref: n.code, desc: n.reason,
      debit: 0, credit: Number(n.amount), seq: 3 });
  });
  events.sort((a, b) => String(a.d).localeCompare(String(b.d)) || a.seq - b.seq);
  let run = 0;
  const stmt = events.map((e) => {
    run += e.debit - e.credit;
    return { ...e, balance: run };
  });

  return `
    <h2>كشف حساب</h2>
    <p class="hint" style="margin:-6px 0 10px">مدين = اللي على العميل، دائن = اللي اتحصّل أو اتخصم.</p>
    ${tbl([
    { label: 'التاريخ', render: (r) => dateAr(r.d) },
    { label: 'النوع', render: (r) => `<span class="chip chip-open">${esc(r.t)}</span>` },
    { label: 'المستند', render: (r) => `<span class="mono">${esc(r.ref)}</span>` },
    { label: 'البيان', render: (r) => esc(r.desc || '—'), wrap: true },
    { label: 'مدين', num: true, render: (r) => (r.debit ? money(r.debit) : '—') },
    { label: 'دائن', num: true, render: (r) => (r.credit ? money(r.credit) : '—') },
    { label: 'الرصيد', num: true, render: (r) => money(r.balance) },
  ], stmt, 'مفيش حركات')}`;

  function allocOf(payId) {
    return myAllocs.filter((a) => a.payment_id === payId)
      .reduce((s, a) => s + Number(a.amount), 0);
  }
  function acctName(aid) {
    const a = (acctRows || []).find((x) => x.id === aid)
      || (accounts || []).find((x) => x.id === aid || x.account_id === aid);
    return a ? a.name : '—';
  }
}

/* ربط أزرار التاب. منفصل عن الرسم عشان الدوال تتعرّف مرة واحدة بس. */
function wireCustomerTab(active, ctx) {
  const { id, c, myInv, acctRows } = ctx;

  const editBtn = $('#editCust');
  if (editBtn) {
    editBtn.onclick = () => {
      $('#custEditBox').innerHTML = `
        <div class="card">
          <h2 style="margin-top:0">تعديل بيانات العميل</h2>
          <div class="grid g4">
            <div><label class="label">الاسم</label>
              <input id="ceName" class="input" value="${esc(c.name)}"></div>
            <div><label class="label">التليفون</label>
              <input id="cePhone" class="input" dir="ltr" value="${esc(c.phone || '')}"></div>
            <div><label class="label">ملاحظات</label>
              <input id="ceNotes" class="input" value="${esc(c.notes || '')}"></div>
            <div><label class="label">الحالة</label>
              <select id="ceActive">
                <option value="true"${c.is_active ? ' selected' : ''}>نشط</option>
                <option value="false"${c.is_active ? '' : ' selected'}>موقوف</option>
              </select></div>
          </div>
          <div style="display:flex;gap:8px;margin-top:12px">
            <button class="btn btn-primary" id="ceSave">حفظ</button>
            <button class="btn btn-ghost" id="ceCancel">إلغاء</button>
          </div>
        </div>`;
      $('#ceCancel').onclick = () => { $('#custEditBox').innerHTML = ''; };
      $('#ceSave').onclick = async () => {
        const name = $('#ceName').value.trim();
        if (!name) { notify('اكتب اسم العميل'); return; }
        try {
          await rpc('rpc_update_customer', {
            p_id: c.id, p_name: name,
            p_phone: $('#cePhone').value.trim() || null,
            p_notes: $('#ceNotes').value.trim() || null,
            p_is_active: $('#ceActive').value === 'true',
          });
          pageCustomer(id, active);
        } catch (e) { notifyErr(humanError(e)); }
      };
    };
  }

  const toggle = $('#toggleCust');
  if (toggle) {
    toggle.onclick = async () => {
      try {
        await rpc('rpc_set_customer_active', { p_id: c.id, p_active: !c.is_active });
        pageCustomer(id, active);
      } catch (e) { notifyErr(humanError(e)); }
    };
  }

  const invSave = $('#invSave');
  if (invSave) {
    invSave.onclick = async () => {
      const amount = Number($('#invAmount').value || 0);
      if (!(amount > 0)) { notify('المبلغ لازم يكون أكبر من صفر'); return; }
      invSave.disabled = true;
      try {
        const picked = [...$('#invOrders').selectedOptions].map((o) => o.value);
        await rpc('rpc_create_invoice', {
          p_customer: id, p_amount: amount,
          p_description: $('#invDesc').value.trim() || null,
          p_date: dateVal($('#invDate'), 'التاريخ'),
          p_orders: picked,
        });
        notify('اتسجلت الفاتورة');
        pageCustomer(id, 'invoices');
      } catch (e) { notifyErr(humanError(e)); invSave.disabled = false; }
    };
  }

  const paySave = $('#paySave');
  if (paySave) {
    paySave.onclick = async () => {
      const acct = $('#payAcct').value;
      const amount = Number($('#payAmount').value || 0);
      if (!acct) { notify('اختار الخزنة'); return; }
      if (!(amount > 0)) { notify('المبلغ لازم يكون أكبر من صفر'); return; }
      paySave.disabled = true;
      try {
        await rpc('rpc_record_payment', {
          p_customer: id, p_account: acct, p_amount: amount,
          p_date: dateVal($('#payDate'), 'التاريخ'),
          p_receipt_no: $('#payReceipt').value.trim() || null,
          p_notes: $('#payNotes').value.trim() || null,
          p_invoice: $('#payInv').value || null,
        });
        notify('اتسجلت الدفعة');
        pageCustomer(id, 'payments');
      } catch (e) { notifyErr(humanError(e)); paySave.disabled = false; }
    };
  }

  const cnSave = $('#cnSave');
  if (cnSave) {
    cnSave.onclick = async () => {
      const amount = Number($('#cnAmount').value || 0);
      const reason = $('#cnReason').value.trim();
      if (!(amount > 0)) { notify('المبلغ لازم يكون أكبر من صفر'); return; }
      if (!reason) { notify('السبب مطلوب'); return; }
      cnSave.disabled = true;
      try {
        await rpc('rpc_create_credit_note', {
          p_customer: id, p_amount: amount, p_reason: reason,
          p_invoice: $('#cnInv').value || null,
          p_date: dateVal($('#cnDate'), 'التاريخ'),
        });
        notify('اتسجل الإشعار');
        pageCustomer(id, 'credits');
      } catch (e) { notifyErr(humanError(e)); cnSave.disabled = false; }
    };
  }

  /* الإلغاء بيطلب سبب، زي أي تعديل مستند في النظام. */
  const voidWithReason = async (fn, rowId, reloadTab, label) => {
    const v = await formDialog(`إلغاء ${label}`, [
      { key: 'reason', label: 'السبب (مطلوب)', required: true },
    ]);
    if (!v || !v.reason.trim()) return;
    try {
      await rpc(fn, { p_id: rowId, p_reason: v.reason.trim() });
      notify('اتلغى');
      pageCustomer(id, reloadTab);
    } catch (e) { notifyErr(humanError(e)); }
  };

  app.querySelectorAll('[data-void-inv]').forEach((b) => {
    b.onclick = () => voidWithReason('rpc_void_invoice', b.dataset.voidInv, 'invoices', 'الفاتورة');
  });
  app.querySelectorAll('[data-void-pay]').forEach((b) => {
    b.onclick = () => voidWithReason('rpc_void_payment', b.dataset.voidPay, 'payments', 'الدفعة');
  });
  app.querySelectorAll('[data-void-cn]').forEach((b) => {
    b.onclick = () => voidWithReason('rpc_void_credit_note', b.dataset.voidCn, 'credits', 'الإشعار');
  });
}

function printInvoice(c, orders, fabric) {
  const rows = orders.map((o) => ({
    code: o.code, model: o.model_name, qty: Number(o.quantity),
    price: Number(o.piece_price), total: Number(o.quantity) * Number(o.piece_price),
  }));
  const grand = rows.reduce((s, r) => s + r.total, 0);

  printDoc(`فاتورة ${c.name}`, `
    ${docHeader('فاتورة', 'INV-' + c.code)}
    <div class="party">
      <div><b>العميل</b>${esc(c.name)}</div>
      <div><b>الكود</b>${esc(c.code)}</div>
      <div><b>التليفون</b><span dir="ltr">${esc(c.phone || '—')}</span></div>
      <div><b>حرف التشغيل</b>${esc(c.operating_letter)}</div>
    </div>
    <table>
      <thead><tr><th>الأمر</th><th>الموديل</th><th class="th-num">الكمية</th>
        <th class="th-num">سعر القطعة</th><th class="th-num">الإجمالي</th></tr></thead>
      <tbody>${rows.map((r) => `<tr>
        <td>${esc(r.code)}</td><td>${esc(r.model)}</td>
        <td class="num">${num(r.qty)}</td>
        <td class="num">${money(r.price)}</td>
        <td class="num">${money(r.total)}</td></tr>`).join('')}</tbody>
      <tfoot><tr><td colspan="4">الإجمالي</td><td class="num">${money(grand)}</td></tr></tfoot>
    </table>

    ${fabric.length ? `
      <h1 class="doc-title" style="margin-top:16px;font-size:13px">رصيد القماش</h1>
      <table>
        <thead><tr><th>اللون</th><th class="th-num">الرصيد (متر)</th></tr></thead>
        <tbody>${fabric.map((f) => `<tr><td>${esc(f.colour)}</td>
          <td class="num">${num(f.balance)}</td></tr>`).join('')}</tbody>
      </table>` : ''}

    <div class="sign"><div>توقيع العميل</div><div>توقيع المصنع</div></div>
    <div class="foot">نظام المصنع — ${dateAr(new Date().toISOString())}</div>`);
}

/* ============================================================================
   الصنايعية + كشف حساب PDF
   ========================================================================== */
/* تسجيل مرتبات الشهر: كل الصنايعية اللي ليهم مستحقات في جدول واحد،
   والمبلغ الافتراضي هو المستحق. اللي يتصفّر ما بيتصرفش له. */
function openPayroll(workers) {
  const due = workers.filter((w) => Number(w.remaining_due) > 0);
  if (!due.length) { notify('مفيش مستحقات على حد الشهر ده'); return; }

  const total = due.reduce((s, w) => s + Number(w.remaining_due), 0);
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal modal-wide">
    <h3>تسجيل مرتبات الشهر</h3>
    <p class="hint">المبلغ الافتراضي هو المستحق بالكامل. عدّل اللي تحبه، وسيبه صفر لو مش هتصرفه دلوقتي.</p>
    <div class="tbl-wrap">
      <table class="tbl">
        <thead><tr><th>الكود</th><th>الاسم</th><th>الوظيفة</th><th>المستحق</th><th>المبلغ</th></tr></thead>
        <tbody>
          ${due.map((w) => `<tr>
            <td><span class="mono">${esc(w.code)}</span></td>
            <td>${esc(w.name)}</td>
            <td>${esc(w.job_title || '—')}</td>
            <td class="num">${amount(w.remaining_due)}</td>
            <td><input class="input input-sm" type="number" min="0" step="0.01"
              name="pay-${esc(w.id)}" value="${Number(w.remaining_due)}" data-due="${Number(w.remaining_due)}"></td>
          </tr>`).join('')}
        </tbody>
        <tfoot><tr>
          <td colspan="3"><b>الإجمالي</b></td>
          <td class="num"><b>${amount(total)}</b></td>
          <td class="num"><b id="paySum">${amount(total)}</b></td>
        </tr></tfoot>
      </table>
    </div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">صرف المبالغ</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);

  const form = mask.querySelector('form');
  const close = () => mask.remove();

  form.querySelectorAll('input[type=number]').forEach((inp) => {
    inp.oninput = () => {
      let sum = 0;
      form.querySelectorAll('input[type=number]').forEach((i) => {
        const v = Math.min(Number(i.value) || 0, Number(i.dataset.due));
        sum += Math.max(0, v);
      });
      mask.querySelector('#paySum').innerHTML = amount(sum);
    };
  });

  form.onsubmit = async (e) => {
    e.preventDefault();
    const cash = (META.accounts || [])[0];
    if (!cash) { notifyErr('مفيش خزنة معرّفة'); return; }

    const rows = [];
    form.querySelectorAll('input[type=number]').forEach((inp) => {
      const w = due.find((x) => inp.name === `pay-${x.id}`);
      const amt = Math.min(Number(inp.value) || 0, Number(inp.dataset.due));
      if (w && amt > 0) rows.push({ w, amt });
    });
    if (!rows.length) { notify('مفيش مبالغ محددة'); return; }

    close();
    let ok = 0, failed = 0;
    for (const { w, amt } of rows) {
      try {
        await rpc('rpc_post_cash', {
          p_account: cash.id, p_amount: -Math.abs(amt),
          p_category: 'worker_payment', p_description: 'مرتب شهر — ' + w.name,
          p_employee: w.id,
        });
        ok += 1;
      } catch (err) { failed += 1; }
    }
    notify(failed ? `اتصرف ${ok} — فشل ${failed}` : `اتصرف مرتب ${ok} صنايعي`);
    pageWorkers();
  };

  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
}

/* ============================================================================
   إضافة موظف — نفس حقول المرجع: الاسم، الوظيفة، الصنعة، تليفونين، تاريخ التعيين
   ========================================================================== */
/* الصنعة بتحدد المراحل اللي الصنايعي بيشوف شغلها. فاضية = كل المراحل،
   وده سلوك المرجع بالظبط، عشان كده مفيش مفتاح تاني بيقول «الكل». */
function employeeDialog(onDone) {
  const stageOpts = (META.stages || []);
  const today = new Date().toISOString().slice(0, 10);
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal">
    <h3>إضافة موظف جديد</h3>
    <div class="field">
      <label class="label" for="emName">الاسم</label>
      <input class="input" id="emName" name="name" autofocus>
    </div>
    <div class="field">
      <label class="label" for="emJob">الوظيفة</label>
      <input class="input" id="emJob" name="job" placeholder="خياط، قصاص، أوفر…">
    </div>
    ${stageOpts.length ? `<div class="field">
      <label class="label">الصنعة (المراحل اللي بيشتغلها)</label>
      <div class="chips" id="emStages">
        ${stageOpts.map((s) => `<label class="chip">
          <input type="checkbox" value="${esc(s.code)}"> ${esc(s.name_ar)}</label>`).join('')}
      </div>
      <div class="hint">لو مااخترتش حاجة هيشوف شغل كل المراحل</div>
    </div>` : ''}
    <div class="grid g2">
      <div class="field">
        <label class="label" for="emPhone">تليفون أساسي</label>
        <input class="input" id="emPhone" name="phone" dir="ltr" inputmode="tel">
        <div class="hint" id="emPhoneErr" style="display:none;color:var(--bad)">رقم غير صحيح</div>
      </div>
      <div class="field">
        <label class="label" for="emPhone2">تليفون تاني</label>
        <input class="input" id="emPhone2" name="phone2" dir="ltr" inputmode="tel">
        <div class="hint" id="emPhone2Err" style="display:none;color:var(--bad)">رقم غير صحيح</div>
      </div>
    </div>
    <div class="field">
      <label class="label" for="emStart">تاريخ التعيين</label>
      <input class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" id="emStart" name="start" value="${esc(formatDmy(today))}">
    </div>
    <div class="field">
      <label class="label" for="emIdPhoto">صورة البطاقة</label>
      <input class="input" id="emIdPhoto" type="file" accept="image/*" capture="environment">
      <div class="hint">صوّر البطاقة بالكاميرا أو اختار صورة من الجهاز — بتتحفظ في ملف الموظف ومحدش يشوفها غير اللي معاه صلاحية الموظفين.</div>
      <div id="emIdPreview" style="margin-top:8px"></div>
    </div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">إضافة الموظف</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);

  const form = mask.querySelector('form');
  const close = () => mask.remove();
  const PHONE = /^\+?[0-9]{8,15}$/;
  const bare = (v) => String(v || '').replace(/\s/g, '');

  const checkPhone = (input, err) => {
    const v = bare(input.value);
    const bad = v !== '' && !PHONE.test(v);
    err.style.display = bad ? '' : 'none';
    return !bad;
  };
  /* معاينة محلية قبل الرفع — الصورة بتترفع بعد ما الموظف يتسجل، عشان
     المسار يبقى فيه كود الموظف بدل اسم مؤقت. */
  const photo = mask.querySelector('#emIdPhoto');
  const preview = mask.querySelector('#emIdPreview');
  let pickedFile = null;
  photo.onchange = () => {
    const f = photo.files && photo.files[0];
    pickedFile = f || null;
    if (!f) { preview.innerHTML = ''; return; }
    if (!f.type.startsWith('image/')) {
      preview.innerHTML = '<div class="hint" style="color:var(--bad)">الملف لازم يكون صورة</div>';
      pickedFile = null;
      return;
    }
    const url = URL.createObjectURL(f);
    preview.innerHTML = `<img alt="معاينة البطاقة" src="${esc(url)}"
      style="max-width:180px;border-radius:8px;border:1px solid var(--paper-line)">`;
  };

  const p1 = mask.querySelector('#emPhone');
  const p2 = mask.querySelector('#emPhone2');
  const e1 = mask.querySelector('#emPhoneErr');
  const e2 = mask.querySelector('#emPhone2Err');
  p1.oninput = () => checkPhone(p1, e1);
  p2.oninput = () => checkPhone(p2, e2);

  form.onsubmit = async (e) => {
    e.preventDefault();
    const name = form.elements.name.value.trim();
    if (!name) { notify('اكتب اسم الموظف'); return; }
    if (!checkPhone(p1, e1) || !checkPhone(p2, e2)) return;

    const craft = [...mask.querySelectorAll('#emStages input:checked')].map((i) => i.value);
    const btn = form.querySelector('[type=submit]');
    btn.disabled = true;
    try {
      const created = await rpc('rpc_create_employee', {
        p_full_name: name,
        p_job_title: form.elements.job.value.trim() || null,
        p_craft_stages: craft,
        p_phone: bare(p1.value) || null,
        p_phone2: bare(p2.value) || null,
        p_start_date: dateVal(form.elements.start, 'تاريخ التعيين'),
      });

      /* الصورة بترفع بعد الإنشاء، فلو الرفع فشل الموظف يبقى متسجل ونقول
         للمستخدم يضيفها من ملفه بدل ما نضيّع بياناته كلها. */
      if (pickedFile && created && created.id) {
        try {
          const path = await OB.uploadEmployeeDocument(pickedFile, created.code);
          await rpc('rpc_update_employee', { p_id: created.id, p_patch: { id_document_path: path } });
        } catch (upErr) {
          notifyErr('اتضاف الموظف بس الصورة مش اترفعت: ' + humanError(upErr));
          close();
          if (onDone) onDone();
          return;
        }
      }

      close();
      notify('اتضاف ' + name);
      if (onDone) onDone();
    } catch (err) {
      btn.disabled = false;
      notifyErr(humanError(err));
    }
  };

  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
}

async function pageWorkers() {
  loading();
  const workers = await view('workers');
  const seePay = can('worker.financial.view');
  const q = String(window.__workerQ || '').trim().toLowerCase();
  const digits = q.replace(/\s/g, '');
  const rows = q
    ? workers.filter((w) => String(w.code || '').toLowerCase().includes(q)
        || String(w.name || '').toLowerCase().includes(q)
        || (digits && String(w.phone || '').includes(digits)))
    : workers;

  app.innerHTML = `
    ${pageHead('الصنايعية والحسابات', '',
      `${seePay ? `<button class="btn btn-ghost" id="payrollBtn">${btnIcon('wallet', 'تسجيل مرتبات الشهر')}</button>` : ''}
       ${can('employee.create') ? `<button class="btn btn-primary" id="newEmp">${btnIcon('plus', 'إضافة موظف جديد')}</button>` : ''}`)}
    <div class="card tight" style="margin-bottom:12px">
      <input id="wSearch" class="input" placeholder="دوّر بالكود أو الاسم أو التليفون"
        value="${esc(window.__workerQ || '')}">
    </div>
    <section class="card" style="padding:8px 16px">
      ${tbl([
        { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'الاسم', render: (r) => `<a class="link" href="#worker/${r.id}">${esc(r.name)}</a>` },
        { label: 'الوظيفة', render: (r) => esc(r.job_title || '—') },
        { label: 'التليفون', render: (r) => `<span class="mono" dir="ltr">${esc(r.phone || '—')}</span>` },
        { label: 'الحالة', render: (r) => (r.is_active ? '<span class="chip chip-done">شغال</span>'
      : '<span class="chip">موقوف</span>') },
        ...(seePay ? [{ label: 'المتبقي له', num: true,
          render: (r) => `<b>${amount(r.remaining_due)}</b>` }] : []),
        { label: '', render: (r) => `
          ${seePay && Number(r.remaining_due) > 0 ? `<button class="btn btn-sm btn-ghost" data-pay="${esc(r.id)}"
            data-name="${esc(r.name)}" data-due="${esc(r.remaining_due)}">صرف</button>` : ''}
          ${can('employee.edit') ? `<button class="btn btn-sm btn-ghost" data-emp="${esc(r.id)}"
            data-job="${esc(r.job_title || '')}">تعديل</button>` : ''}` },
      ], rows, q ? 'مفيش نتايج للبحث ده' : 'مفيش صنايعية لسه')}
    </section>`;

  const search = $('#wSearch');
  search.oninput = () => {
    window.__workerQ = search.value;
    /* إعادة الرسم بتفقد التركيز، فبنرجّعه لآخر مكان كان فيه المؤشر. */
    const caret = search.selectionStart;
    pageWorkers().then(() => {
      const again = $('#wSearch');
      if (again) { again.focus(); again.setSelectionRange(caret, caret); }
    });
  };

  app.querySelectorAll('[data-emp]').forEach((b) => {
    b.onclick = async () => {
      const w = workers.find((x) => x.id === b.dataset.emp);
      const v = await formDialog('تعديل الصنايعي', [
        { key: 'name', label: 'اسم الصنايعي', value: w.name },
        { key: 'job', label: 'الوظيفة', value: w.job_title || '' },
        { key: 'phone', label: 'تليفون أساسي', value: w.phone || '', dir: 'ltr' },
        { key: 'phone2', label: 'تليفون تاني', value: w.phone2 || '', dir: 'ltr' },
      ]);
      if (!v) return;
      try {
        await rpc('rpc_update_employee', {
          p_id: w.id,
          p_name: v.name,
          p_job_title: v.job || null,
          p_phone: v.phone || null,
          p_patch: { phone2: v.phone2 || null },
        });
        pageWorkers();
      } catch (e) { notifyErr(humanError(e)); }
    };
  });

  const newEmp = $('#newEmp');
  if (newEmp) newEmp.onclick = () => employeeDialog(() => pageWorkers());

  const payrollBtn = $('#payrollBtn');
  if (payrollBtn) payrollBtn.onclick = () => openPayroll(workers);

  app.querySelectorAll('[data-pay]').forEach((btn) => {
    btn.onclick = async () => {
      const due = Number(btn.dataset.due);
      if (due <= 0) { notify('مفيش مستحقات'); return; }
      const v = await formDialog(`صرف أجر — ${btn.dataset.name}`, [
        { key: 'amt', label: 'المبلغ (ج.م)', type: 'number', value: String(due),
          min: '0.01', step: '0.01', required: true,
          hint: `المستحق ${money(due)} — تقدر تصرف أقل، والمتبقي بيفضل على الحساب` },
      ]);
      if (!v) return;
      const amt = Number(v.amt);
      if (!Number.isFinite(amt) || amt <= 0) { notify('اكتب مبلغ أكبر من صفر'); return; }
      try {
        const cash = (META.accounts || [])[0];
        await rpc('rpc_post_cash', {
          p_account: cash.id, p_amount: -Math.abs(amt),
          p_category: 'worker_payment', p_description: 'صرف أجر ' + btn.dataset.name,
          p_employee: btn.dataset.pay,
        });
        pageWorkers();
      } catch (e) { notifyErr(humanError(e)); }
    };
  });
}

async function pageWorker(id) {
  loading();
  const [workers, assignments, cash, rates] = await Promise.all([
    view('workers'), view('assignments'), view('cash', { employee_id: id }),
    table('worker_payments', { employee_id: id }),
  ]);
  const w = workers.find((x) => x.id === id);
  if (!w) { app.innerHTML = '<div class="err">الصنايعي مش موجود</div>'; return; }
  const mine = assignments.filter((a) => a.employee_id === id);
  const myCash = cash.filter((t) => t.employee_id === id);

  app.innerHTML = `
    <a class="link" href="#workers">${icon('chevron', 14)} الصنايعية</a>
    <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:12px;flex-wrap:wrap;margin-top:8px">
      <div>
        <h1 style="margin:0">${esc(w.name)}</h1>
        <p class="sub" style="margin:4px 0 0">
          <span class="mono">${esc(w.code)}</span>${w.job_title ? ' · ' + esc(w.job_title) : ''}
          ${w.phone ? ' · <span dir="ltr">' + esc(w.phone) + '</span>' : ''}
        </p>
      </div>
      <button class="btn btn-primary" id="pdfBtn">${btnIcon('printer', 'كشف حساب PDF')}</button>
    </div>

    <div class="card tight" style="margin-top:12px">
      <div style="display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap">
        <div>
          <b>حساب الدخول</b>
          <p class="hint" style="margin:2px 0 0">
            ${w.has_login
              ? `عنده حساب باسم <code class="mono">${esc(w.login_username || '')}</code> — يشوف شغله وقبضه هو بس.`
              : 'مفيش حساب دخول للصنايعي ده. اعمل له حساب عشان يشوف شغله وقبضه من الموبايل.'}
          </p>
        </div>
        ${w.has_login
          ? `<a class="btn btn-ghost btn-sm" href="#users">إدارة الحسابات</a>`
          : `<button class="btn btn-primary btn-sm" id="mkLogin">+ إنشاء حساب دخول</button>`}
      </div>
    </div>

    <div class="card tight" style="margin-top:12px">
      <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap">
        <div>
          <b>صورة البطاقة</b>
          <p class="hint" style="margin:2px 0 0">
            ${w.id_document_path ? 'الصورة محفوظة في ملف الموظف — الرابط مؤقت ومحدش يشوفه غير المسجلين.' : 'مفيش صورة بطاقة للموظف ده.'}
          </p>
        </div>
        ${can('employee.edit') ? `<label class="btn btn-ghost btn-sm" for="widPhoto">
          ${btnIcon('camera', w.id_document_path ? 'استبدل الصورة' : 'ارفع صورة')}</label>
        <input id="widPhoto" type="file" accept="image/*" capture="environment" style="display:none">` : ''}
      </div>
      <div id="widPreview" style="margin-top:10px"></div>
    </div>

    <div class="grid g4" style="margin:16px 0">
      <div class="kpi"><div class="lbl">قطع مقبولة</div><div class="val">${num(w.accepted_total)}</div></div>
      <div class="kpi"><div class="lbl">قطع مرفوضة</div><div class="val">${num(w.rejected_total)}</div></div>
      <div class="kpi"><div class="lbl">إجمالي الأجر</div><div class="val" style="font-size:1.1rem">${money(w.earned_total)}</div></div>
      <div class="kpi"><div class="lbl">اتصرف</div><div class="val" style="font-size:1.1rem">${money(w.paid_total)}</div></div>
      <div class="kpi"><div class="lbl">المتبقي له</div><div class="val" style="font-size:1.1rem">${money(w.remaining_due)}</div></div>
    </div>

    <h2>الشغل المستلم</h2>
    ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.received_at || r.assigned_at) },
      { label: 'المرحلة', render: (r) => esc(stageAr(r.stage_code)) },
      { label: 'مسلّم', num: true, render: (r) => num(r.quantity) },
      { label: 'مقبول', num: true, render: (r) => num(r.accepted_qty) },
      { label: 'مرفوض', num: true, render: (r) => num(r.rejected_qty) },
      { label: 'إعادة', num: true, render: (r) => num(r.rework_qty) },
      { label: 'الأجر', num: true, render: (r) => money(r.wage_amount) },
      { label: 'السبب', render: (r) => esc(r.reject_reason || '—') },
    ], mine, 'مفيش شغل مسجل')}

    <h2>الأجر</h2>
    <div class="card tight">
      <div class="grid g3">
        <div><label class="label">طريقة الأجر</label>
          <select id="pbBasis">
            <option value="piece">بالقطعة</option>
            <option value="monthly">شهري</option>
            <option value="weekly">أسبوعي</option>
          </select></div>
        <div><label class="label">المبلغ</label>
          <input id="pbAmount" class="input" type="number" min="0" step="0.01" value="0"></div>
        <div id="pbStageBox"><label class="label">المرحلة</label><select id="pbStage"></select></div>
      </div>
      <p class="hint" id="pbHint" style="margin:8px 0 0"></p>
      <button class="btn btn-primary" id="pbGo" style="margin-top:10px">تحديث الأجر</button>
    </div>
    ${tbl([
      { label: 'الطريقة', render: (r) => esc({ piece: 'بالقطعة', monthly: 'شهري', weekly: 'أسبوعي' }[r.pay_basis] || r.pay_basis) },
      { label: 'المرحلة', render: (r) => esc(r.stage_key ? stageAr(r.stage_key) : 'كل المراحل') },
      { label: 'المبلغ', num: true, render: (r) =>
        money(r.pay_basis === 'monthly' ? r.monthly_salary
          : r.pay_basis === 'weekly' ? r.weekly_salary : r.piece_rate) },
      { label: 'من تاريخ', render: (r) => dateAr(r.effective_from) },
    ], rates, 'مفيش أجور مسجلة')}

    <h2>الحركات المالية</h2>
    ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
      { label: 'البيان', key: 'description' },
      { label: 'المبلغ', num: true, render: (r) =>
        `<span style="color:${Number(r.amount) < 0 ? 'var(--bad)' : 'var(--good)'}">${money(r.amount)}</span>` },
    ], myCash, 'مفيش حركات')}`;

  $('#pdfBtn').onclick = () => printWorkerStatement(w, mine, myCash);

  /* الصورة بتتعرض برابط موقّع بيخلص بعد ٥ دقايق، فمفيش رابط دائم يتسرّب. */
  const showDoc = async () => {
    const box = $('#widPreview');
    if (!box) return;
    if (!w.id_document_path) { box.innerHTML = ''; return; }
    try {
      const url = await OB.signedDocumentUrl(w.id_document_path);
      box.innerHTML = url
        ? `<a href="${esc(url)}" target="_blank" rel="noopener">
             <img alt="بطاقة ${esc(w.name)}" src="${esc(url)}"
               style="max-width:220px;border-radius:8px;border:1px solid var(--paper-line)"></a>`
        : '';
    } catch (e) {
      box.innerHTML = '<div class="hint">مش قادر أعرض الصورة</div>';
    }
  };
  showDoc();

  const docInput = $('#widPhoto');
  if (docInput) {
    docInput.onchange = async () => {
      const f = docInput.files && docInput.files[0];
      if (!f) return;
      if (!f.type.startsWith('image/')) { notifyErr('الملف لازم يكون صورة'); return; }
      try {
        const path = await OB.uploadEmployeeDocument(f, w.code);
        await rpc('rpc_update_employee', { p_id: w.id, p_patch: { id_document_path: path } });
        notify('اتحفظت صورة البطاقة');
        pageWorker(id);
      } catch (e) { notifyErr(humanError(e)); }
    };
  }

  const mk = $('#mkLogin');
  if (mk) {
    mk.onclick = async () => {
      const suggested = 'w' + String(w.code || '').toLowerCase().replace(/[^a-z0-9]/g, '');
      const v = await formDialog('إنشاء حساب دخول لـ ' + w.name, [
        { key: 'username', label: 'اسم المستخدم (إنجليزي)', value: suggested },
        { key: 'password', label: 'كلمة السر (٨ حروف على الأقل)', value: '', type: 'password' },
      ]);
      if (!v || !v.username) return;
      if (!v.password || v.password.length < 8) {
        notify('كلمة السر لازم ٨ حروف على الأقل'); return;
      }
      try {
        await OB.adminCreateUser({
          username: v.username, password: v.password,
          display_name: w.name, employee_id: w.id, roles: ['worker'],
        });
        pageWorker(id);
      } catch (e) { notifyErr(humanError(e)); }
    };
  }

  $('#pbStage').innerHTML = (META.stages || []).map((s) =>
    `<option value="${esc(s.code)}">${esc(s.name_ar)}</option>`).join('');

  // A salary belongs to the person, a piece rate to one stage, so the stage picker
  // appears and disappears with the basis instead of being silently ignored.
  const syncBasis = () => {
    const basis = $('#pbBasis').value;
    const isPiece = basis === 'piece';
    $('#pbStageBox').style.display = isPiece ? '' : 'none';
    $('#pbHint').textContent = isPiece
      ? 'السعر بيتحدد لكل مرحلة على حدة. بيسري من تاريخ النهارده، والشغل القديم بيفضل بسعره.'
      : 'المرتب بيتحدد للصنايعي كله. لو كان له سعر قطع قديم بيتوقف، عشان مايتقبضش مرتين.';
  };
  $('#pbBasis').onchange = syncBasis;
  syncBasis();

  $('#pbGo').onclick = async () => {
    const basis = $('#pbBasis').value;
    const amount = Number($('#pbAmount').value || 0);
    if (amount < 0) { notify('المبلغ مش ممكن يكون سالب'); return; }
    try {
      await rpc('rpc_set_pay_terms', {
        p_employee: id, p_basis: basis, p_amount: amount,
        p_stage: basis === 'piece' ? $('#pbStage').value : null,
      });
      pageWorker(id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

function printWorkerStatement(w, assignments, cash) {
  const received = assignments.filter((a) => a.received_at);
  const rows = received.map((a) => ({
    date: a.received_at, stage: a.stage_code, qty: Number(a.quantity),
    accepted: Number(a.accepted_qty || 0), rejected: Number(a.rejected_qty || 0),
    wage: Number(a.wage_amount || 0),
  }));
  const totalWage = rows.reduce((s, r) => s + r.wage, 0);
  const totalPaid = cash.filter((t) => Number(t.amount) < 0)
    .reduce((s, t) => s + Math.abs(Number(t.amount)), 0);

  printDoc(`كشف حساب ${w.name}`, `
    ${docHeader('كشف حساب صنايعي', w.code)}
    <div class="party">
      <div><b>الاسم</b>${esc(w.name)}</div>
      <div><b>التعريش</b>${esc(w.job_title || '—')}</div>
      <div><b>التليفون</b><span dir="ltr">${esc(w.phone || '—')}</span></div>
    </div>

    <h1 class="doc-title" style="font-size:13px">الشغل المستلم</h1>
    <table>
      <thead><tr><th>التاريخ</th><th>المرحلة</th><th class="th-num">مسلّم</th>
        <th class="th-num">مقبول</th><th class="th-num">مرفوض</th><th class="th-num">الأجر</th></tr></thead>
      <tbody>${rows.map((r) => `<tr>
        <td>${dateAr(r.date)}</td><td>${esc(stageAr(r.stage))}</td>
        <td class="num">${num(r.qty)}</td><td class="num">${num(r.accepted)}</td>
        <td class="num">${num(r.rejected)}</td><td class="num">${money(r.wage)}</td></tr>`).join('')}</tbody>
    </table>

    <table class="totals">
      <tr><td>إجمالي الأجر المستحق</td><td>${money(totalWage)}</td></tr>
      <tr><td>إجمالي المصروف</td><td>${money(totalPaid)}</td></tr>
      <tr class="grand"><td>المتبقي له</td><td>${money(totalWage - totalPaid)}</td></tr>
    </table>

    <div class="sign"><div>توقيع الصنايعي</div><div>توقيع الإدارة</div></div>
    <div class="foot">نظام المصنع — ${dateAr(new Date().toISOString())}</div>`);
}

/* ============================================================================
   الخزنة والبنوك
   ========================================================================== */
async function pageAccounts() {
  loading();
  const [accounts, txns] = await Promise.all([view('accounts'), view('cash')]);
  const sel = window.__acctSel || (accounts[0] && accounts[0].id) || '';
  const cur = accounts.find((a) => a.id === sel) || accounts[0];
  const mine = txns.filter((t) => t.account_id === sel);

  app.innerHTML = `
    ${pageHead('الخزنة والبنوك', '',
      `<button class="btn btn-primary" id="aNew">${btnIcon('plus', 'حساب جديد')}</button>`)}

    <div class="acct-grid">
      ${accounts.map((a) => `<button type="button" class="acct-card${a.id === sel ? ' on' : ''}"
        data-acct="${esc(a.id)}">
        <div class="acct-top">
          <span class="acct-name">${esc(a.name)}</span>
          <span class="chip">${a.kind === 'bank' ? 'بنك' : 'كاش'}</span>
        </div>
        <div class="acct-val">${money(a.balance)}</div>
      </button>`).join('') || '<div class="empty">مفيش حسابات لسه</div>'}
    </div>

    ${cur ? `
    <section class="card">
      <div class="card-head"><h2>حركة يدوية — ${esc(cur.name)}</h2></div>
      <form class="acct-form" id="tForm">
        <div>
          <span class="label">النوع</span>
          <div class="seg-pair">
            <button type="button" class="seg on" data-dir="in">داخل</button>
            <button type="button" class="seg" data-dir="out">خارج</button>
          </div>
        </div>
        <div><label class="label" for="tAmt">المبلغ</label>
          <input id="tAmt" class="input" type="number" step="0.01" min="0" required></div>
        <div><label class="label" for="tDate">التاريخ</label>
          <input id="tDate" class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(todayISO()))}"></div>
        <div><label class="label" for="tDesc">البيان</label>
          <input id="tDesc" class="input"></div>
        <div class="span-all"><button type="submit" class="btn btn-primary">تسجيل الحركة</button></div>
      </form>
    </section>

    <section class="card">
      <div class="card-head"><h2>حركات ${esc(cur.name)}</h2></div>
      ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
      { label: 'البيان', render: (r) => esc(r.description || txnCategoryAr(r.category)) },
      { label: 'المبلغ', num: true, render: (r) =>
        `<span style="color:${Number(r.amount) < 0 ? 'var(--bad)' : 'var(--good)'}">${money(r.amount)}</span>` },
      { label: '', render: (r) => (r.reverses_id ? '<span class="chip chip-idle">عكس</span>'
        : `<button class="btn btn-sm btn-ghost" data-rev="${esc(r.id)}">عكس</button>`) },
    ], mine.slice(0, 60), 'مفيش حركات')}
    </section>` : ''}`;

  let dir = 'in';
  app.querySelectorAll('[data-dir]').forEach((b) => {
    b.onclick = () => {
      dir = b.dataset.dir;
      app.querySelectorAll('[data-dir]').forEach((x) => x.classList.toggle('on', x === b));
    };
  });
  app.querySelectorAll('[data-acct]').forEach((b) => {
    b.onclick = () => { window.__acctSel = b.dataset.acct; pageAccounts(); };
  });

  const form = $('#tForm');
  if (form) {
    form.onsubmit = async (e) => {
      e.preventDefault();
      const amt = Math.abs(Number($('#tAmt').value || 0));
      if (!amt) { notify('اكتب مبلغ صحيح'); return; }
      try {
        await rpc('rpc_post_cash', {
          p_account: cur.id,
          p_amount: dir === 'in' ? amt : -amt,
          p_category: 'other',
          p_description: $('#tDesc').value.trim(),
          p_date: dateVal($('#tDate'), 'التاريخ'),
        });
        pageAccounts();
      } catch (err) { notifyErr(humanError(err)); }
    };
  }

  app.querySelectorAll('[data-rev]').forEach((b) => {
    b.onclick = async () => {
      const v = await formDialog('عكس الحركة', [
        { key: 'why', label: 'سبب العكس', required: true,
          hint: 'العكس مش بيمسح الحركة الأصلية — بيسجل حركة معاكسة، والسبب بيفضل موثّق' },
      ]);
      if (!v || !v.why) return;
      try { await rpc('rpc_reverse_cash', { p_id: b.dataset.rev, p_reason: v.why }); pageAccounts(); }
      catch (err) { notifyErr(humanError(err)); }
    };
  });

  $('#aNew').onclick = async () => {
    const v = await formDialog('حساب جديد', [
      { key: 'name', label: 'الاسم', placeholder: 'خزنة فرعية', required: true },
      { key: 'kind', label: 'النوع', value: 'cash', options: [
        { value: 'cash', label: 'خزنة' }, { value: 'bank', label: 'بنك' }] },
      { key: 'opening', label: 'رصيد افتتاحي', type: 'number', value: '0' },
    ]);
    if (!v || !v.name) return;
    try {
      await rpc('rpc_create_account', {
        p_name: v.name, p_kind: v.kind || 'cash',
        p_opening: Number(v.opening || 0),
      });
      pageAccounts();
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* ============================================================================
   المصروفات
   ========================================================================== */
async function pageExpenses() {
  loading();
  const [expenses, orders, catRows, machines] = await Promise.all([
    view('expenses'), view('orders'),
    table('expense_categories').catch(() => []), view('machines').catch(() => []),
  ]);
  const f = window.__expFilter || { from: '', to: '', cat: '', order: '' };

  /* البنود بتيجي من الجدول، وأي بند قديم متسجل على مصروف ومالوش صف
     بيتضاف للقائمة عشان الفلتر يفضل شامل. */
  const used = expenses.map((e) => e.category).filter(Boolean).map(catLabel);
  const cats = [...new Set([
    ...(catRows || []).filter((c) => c.is_active !== false).map((c) => c.name_ar),
    ...EXPENSE_NAMES, ...used,
  ])];

  const inRange = (d) => {
    const day = String(d || '').slice(0, 10);
    if (f.from && day < f.from) return false;
    if (f.to && day > f.to) return false;
    return true;
  };
  const rows = expenses.filter((e) => inRange(e.expense_date)
    && (!f.cat || normCat(catLabel(e.category)) === normCat(f.cat))
    && (!f.order || e.order_id === f.order));
  const total = rows.reduce((s, e) => s + Number(e.amount || 0), 0);

  app.innerHTML = `
    ${pageHead('المصروفات', '',
      `<button class="btn btn-primary" id="xNew">${btnIcon('plus', 'مصروف جديد')}</button>`)}

    <div class="filters-grid">
        <div><label class="label" for="xfFrom">من</label>
          <input id="xfFrom" class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(f.from))}"></div>
        <div><label class="label" for="xfTo">إلى</label>
          <input id="xfTo" class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(f.to))}"></div>
        <div><label class="label" for="xfCat">البند</label>
          <select id="xfCat" class="input">
            <option value="">كل البنود</option>
            ${cats.map((c) => `<option value="${esc(c)}" ${normCat(f.cat) === normCat(c) ? 'selected' : ''}>${esc(catLabel(c))}</option>`).join('')}
          </select></div>
        <div><label class="label" for="xfOrder">أمر الإنتاج</label>
          <select id="xfOrder" class="input">
            <option value="">كل الأوامر</option>
            ${orders.map((o) => `<option value="${esc(o.id)}" ${f.order === o.id ? 'selected' : ''}>${esc(o.code)} — ${esc(o.customer_name)}${o.model_name ? ' — ' + esc(o.model_name) : ''}</option>`).join('')}
          </select></div>
      <div class="card filter-total-card">
        <div class="ftc-lbl">إجمالي المصروفات</div>
        <div class="ftc-val"><span class="nowrap">${amount(total)}</span></div>
      </div>
    </div>

    <section class="card">
      <div class="card-head"><h2>المصروفات</h2></div>
      ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.expense_date) },
      { label: 'البند', render: (r) => esc(catLabel(r.category)) },
      { label: 'الوصف', render: (r) => esc(r.description || '—') },
      { label: 'الأمر', render: (r) => {
        const o = orders.find((x) => x.id === r.order_id);
        return o ? `<a class="link mono" href="#order/${esc(o.id)}">${esc(o.code)}</a>` : '<span class="hint">—</span>';
      } },
      { label: 'الماكينة', render: (r) => {
        const m = (machines || []).find((x) => x.id === r.machine_id);
        return m ? esc(m.name) : '<span class="hint">—</span>';
      } },
      { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
    ], rows, 'مفيش مصروفات في الفترة دي')}
    </section>

    <section class="card">
      <div class="card-head"><h2>بنود المصروفات</h2></div>
      <div class="cat-chips">
        ${cats.map((c) => `<span class="chip chip-idle">${esc(catLabel(c))}</span>`).join('')}
      </div>
    </section>`;

  const applyFilter = () => {
    window.__expFilter = {
      from: parseDmy($('#xfFrom').value) || '', to: parseDmy($('#xfTo').value) || '',
      cat: $('#xfCat').value, order: $('#xfOrder').value,
    };
    pageExpenses();
  };
  ['#xfFrom', '#xfTo', '#xfCat', '#xfOrder'].forEach((sel) => {
    $(sel).onchange = applyFilter;
  });

  $('#xNew').onclick = () => openExpenseForm({
    cats, orders, accounts: META.accounts || [], machines: machines || [],
    presetCat: f.cat, onDone: () => pageExpenses(),
  });
}

/* نافذة نص صغيرة — بتستخدم بدل prompt() عشان تفضل بنفس شكل التطبيق. */
function askText(title, label, hint) {
  return new Promise((resolve) => {
    const mask = document.createElement('div');
    mask.className = 'mask';
    mask.innerHTML = `<form class="modal modal-sm">
      <div class="modal-head">
        <h3>${esc(title)}</h3>
        <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
      </div>
      <div class="field">
        <label class="label" for="atVal">${esc(label)}</label>
        <input class="input" id="atVal" autocomplete="off">
        ${hint ? `<div class="hint">${esc(hint)}</div>` : ''}
      </div>
      <div class="acts">
        <button type="submit" class="btn btn-primary">حفظ</button>
        <button type="button" class="btn btn-ghost" data-cancel>رجوع</button>
      </div>
    </form>`;
    document.body.appendChild(mask);
    const form = mask.querySelector('form');
    const close = (v) => { mask.remove(); resolve(v); };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
    form.onsubmit = (e) => {
      e.preventDefault();
      const v = form.querySelector('#atVal').value.trim();
      if (!v) return;
      close(v);
    };
    form.querySelector('#atVal').focus();
  });
}

/* نافذة المصروف: البند جنبه زرار «+ بند جديد»، والماكينة اختيارية —
   الاتنين زي المرجع بالظبط. */
function openExpenseForm({ cats, orders, accounts, machines, presetCat, onDone }) {
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal">
    <div class="modal-head">
      <h3>مصروف جديد</h3>
      <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
    </div>

    <div class="field">
      <label class="label" for="xeCat">البند</label>
      <div class="row-gap">
        <select class="input" id="xeCat" required>
          <option value="">اختار…</option>
          ${cats.map((c) => `<option value="${esc(c)}"${c === presetCat ? ' selected' : ''}>${esc(c)}</option>`).join('')}
        </select>
        <button type="button" class="btn btn-ghost nowrap" id="xeNewCat">+ بند جديد</button>
      </div>
    </div>

    <div class="modal-grid two">
      <div class="field">
        <label class="label" for="xeAcct">الحساب اللي هيدفع</label>
        <select class="input" id="xeAcct" required>
          <option value="">اختار…</option>
          ${accounts.map((a) => `<option value="${esc(a.id)}">${esc(a.name)}</option>`).join('')}
        </select>
      </div>
      <div class="field">
        <label class="label" for="xeAmt">المبلغ</label>
        <input class="input" id="xeAmt" type="number" min="0" step="0.01" required>
      </div>
    </div>

    <div class="field">
      <label class="label" for="xeDate">التاريخ</label>
      <input class="input date-in" id="xeDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(todayISO()))}">
    </div>

    <div class="field">
      <label class="label" for="xeDesc">بيان المصروف</label>
      <input class="input" id="xeDesc">
    </div>

    <div class="modal-grid two">
      <div class="field">
        <label class="label" for="xeOrder">للأمر (اختياري)</label>
        <select class="input" id="xeOrder">
          <option value="">—</option>
          ${orders.map((o) => `<option value="${esc(o.id)}">${esc(o.code)} — ${esc(o.customer_name)}${o.model_name ? ' — ' + esc(o.model_name) : ''}</option>`).join('')}
        </select>
      </div>
      <div class="field">
        <label class="label" for="xeMachine">للماكينة (اختياري)</label>
        <select class="input" id="xeMachine">
          <option value="">—</option>
          ${machines.map((m) => `<option value="${esc(m.id)}">${esc(m.code || '')}${m.code ? ' — ' : ''}${esc(m.name)}</option>`).join('')}
        </select>
      </div>
    </div>

    <div class="acts">
      <button type="submit" class="btn btn-primary">حفظ المصروف</button>
      <button type="button" class="btn btn-ghost" data-cancel>رجوع</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  mask.tabIndex = -1;
  mask.focus();

  const form = mask.querySelector('form');
  const close = () => mask.remove();
  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };

  /* بند جديد بيتسجل في الجدول على طول وبيتحدد في الـselect،
     فالفلتر والشاشة بيشوفوه بعد كده. */
  mask.querySelector('#xeNewCat').onclick = async () => {
    const name = await askText('بند جديد', 'اسم البند', 'زي: كهربا، إيجار، صيانة');
    if (!name) return;
    try {
      await rpc('rpc_create_expense_category', { p_name: name });
      const sel = mask.querySelector('#xeCat');
      const opt = document.createElement('option');
      opt.value = name;
      opt.textContent = name;
      sel.appendChild(opt);
      sel.value = name;
      notify('اتضاف البند');
    } catch (e) { notifyErr(humanError(e)); }
  };

  form.onsubmit = async (e) => {
    e.preventDefault();
    const cat = form.querySelector('#xeCat').value;
    const acct = form.querySelector('#xeAcct').value;
    const amt = Number(form.querySelector('#xeAmt').value || 0);
    if (!cat) { notify('اختار البند'); return; }
    if (!acct) { notify('اختار الحساب اللي هيدفع'); return; }
    if (!(amt > 0)) { notify('المبلغ لازم يكون أكبر من صفر'); return; }

    const btn = form.querySelector('button[type=submit]');
    btn.disabled = true;
    try {
      await rpc('rpc_create_expense', {
        p_account: acct,
        p_category: cat,
        p_description: form.querySelector('#xeDesc').value.trim() || cat,
        p_amount: amt,
        p_date: dateVal(form.querySelector('#xeDate'), 'التاريخ'),
        p_order: form.querySelector('#xeOrder').value || null,
        p_machine: form.querySelector('#xeMachine').value || null,
      });
      notify('اتسجل المصروف');
      close();
      onDone();
    } catch (err) { notifyErr(humanError(err)); btn.disabled = false; }
  };
}

/* ============================================================================
   المستلزمات
   ========================================================================== */
async function pageSupplies() {
  loading();
  const [items, warehouses, moves, stock, customers, purchasesDocs, orders, fabric] = await Promise.all([
    table('items'), table('warehouses'), view('stock_moves'),
    view('stock'), view('customers'), table('purchases'), view('orders'), view('fabric'),
  ]);

  const supQ = (window.__supQ || '').trim();
  const factoryStock = stock
    .filter((r) => Number(r.quantity) !== 0)
    .filter((r) => !supQ || String(r.name || r.item_name || '').includes(supQ));
  const customerStock = fabric.filter((r) => Number(r.quantity) !== 0);
  const itemName = (id) => items.find((i) => i.id === id)?.name || '—';
  const orderCode = (oid) => orders.find((o) => o.id === oid)?.code || '—';
  const purchases = purchasesDocs.slice().sort((a, b) =>
    String(b.purchase_date).localeCompare(String(a.purchase_date))).slice(0, 20);

  app.innerHTML = `
    ${pageHead('المستلزمات',
      'خيط وزراير وسوست وتغليف وقطع غيار — بتاعة المصنع واللي جاية من العملاء')}

    <div class="toolbar">
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        <button class="btn btn-primary" id="sBuy">شراء مستلزمات</button>
        <button class="btn btn-ghost" id="sRecv">استلام من عميل</button>
        <button class="btn btn-ghost" id="sIssue">صرف مستلزمات</button>
      </div>
    </div>

    <section class="card">
      <div class="card-head">
        <h2>الرصيد</h2>
        <input class="input input-sm" id="sSearch" type="search"
               placeholder="دوّر على صنف…" value="${esc(window.__supQ || '')}">
      </div>
      ${tbl([
      { label: 'الصنف', render: (r) => `<div>${esc(r.name || r.item_name || '—')}</div>
        ${r.code ? `<div class="hint mono">${esc(r.code)}</div>` : ''}` },
      { label: 'الرصيد', num: true, render: (r) => `${num(r.quantity)}<span class="cur">${esc(r.base_unit || '')}</span>` },
    ], factoryStock, 'مفيش مستلزمات لسه')}
    </section>

    <section class="card">
      <div class="card-head">
        <h2>مستلزمات العملاء</h2>
        <span class="hint">بتتصرف على أوامر العميل نفسه بس، ومن غير تكلفة</span>
      </div>
      ${tbl([
      { label: 'العميل', render: (r) => esc(r.customer_name || '—') },
      { label: 'الصنف', render: (r) => `<div>${esc(r.item_name || r.name || '—')}</div>
        ${r.code ? `<div class="hint mono">${esc(r.code)}</div>` : ''}` },
      { label: 'الرصيد', num: true, render: (r) => `${num(r.quantity)}<span class="cur">${esc(r.base_unit || '')}</span>` },
    ], customerStock, 'مفيش مستلزمات عملاء')}
    </section>

    <section class="card">
      <div class="card-head"><h2>آخر المشتريات</h2></div>
      ${tbl([
      { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
      { label: 'التاريخ', render: (r) => dateAr(r.purchase_date) },
      { label: 'المورد', render: (r) => esc(r.supplier || '—') },
      { label: 'لأمر', render: (r) => (r.production_order_id
        ? `<a class="link" href="#order/${esc(r.production_order_id)}">${esc(orderCode(r.production_order_id))}</a>`
        : '<span class="hint">عام</span>') },
      { label: 'الشحن', num: true, render: (r) => money(r.shipping) },
      { label: 'الحالة', render: (r) => invoiceChip(r.status) },
    ], purchases, 'مفيش مشتريات لسه')}
    </section>`;

  const opts = (rows, label, blank) => (blank ? `<option value="">${esc(blank)}</option>` : '')
    + rows.map((r) => `<option value="${esc(r.id)}">${esc(label(r))}</option>`).join('');

  const supSearch = $('#sSearch');
  if (supSearch) {
    supSearch.oninput = () => {
      window.__supQ = supSearch.value;
      pageSupplies().then(() => {
        const el = $('#sSearch');
        if (el) { el.focus(); el.setSelectionRange(window.__supQ.length, window.__supQ.length); }
      });
    };
  }

  $('#sBuy').onclick = () => openPurchaseForm(items, customers, () => pageSupplies());

  $('#sRecv').onclick = () => openReceiveForm({ items, warehouses, customers, orders,
    onDone: () => pageSupplies() });

  $('#sIssue').onclick = async () => {
    const orders = await view('orders');
    const v = await formDialog('صرف مستلزمات', [
      { key: 'item', label: 'الصنف', options: items.map((i) => ({ value: i.id, label: i.name })) },
      { key: 'quantity', label: 'الكمية', type: 'number', min: 0, step: '0.001', required: true },
      { key: 'ownership', label: 'الملكية', options: [
        { value: 'factory', label: 'مستلزمات المصنع' },
        { value: 'customer', label: 'مستلزمات عميل' },
      ] },
      { key: 'order', label: 'الأمر', required: true, options: orders.map((o) =>
        ({ value: o.id, label: `${o.code} · ${o.model_name || ''}` })) },
      { key: 'notes', label: 'ملاحظات', hint: 'المخزن بيتحدد من الملكية: مستلزمات المصنع أو قماش العملاء' },
    ]);
    if (!v) return;
    try {
      await rpc('rpc_issue_supplies', {
        p_order: v.order,
        p_date: new Date().toISOString().slice(0, 10),
        p_lines: [{ item_id: v.item, quantity: Number(v.quantity || 0), owner: v.ownership }],
        p_notes: v.notes || null,
      });
      notify('اتسجل الصرف');
      pageSupplies();
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* استلام مستلزمات من عميل — سطور متعددة، كل سطر صنفه ووحدته وكميته،
   زي المرجع. الصرف نفسه بيتعمل من «صرف مستلزمات»، فالأمر هنا للمتابعة بس. */
function openReceiveForm({ items, warehouses, customers, orders, onDone }) {
  const UNITS = ['قطعة', 'كيلو', 'متر'];
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal">
    <div class="modal-head">
      <h3>استلام مستلزمات من عميل</h3>
      <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
    </div>

    <div class="modal-grid two">
      <div class="field">
        <label class="label" for="rcCust">العميل</label>
        <select class="input" id="rcCust" required>
          <option value="">اختار…</option>
          ${customers.map((c) => `<option value="${esc(c.id)}">${esc(c.name)}</option>`).join('')}
        </select>
      </div>
      <div class="field">
        <label class="label" for="rcDate">التاريخ</label>
        <input class="input date-in" id="rcDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(todayISO()))}">
      </div>
    </div>

    <div class="field">
      <label class="label" for="rcOrder">لأمر (اختياري)</label>
      <select class="input" id="rcOrder">
        <option value="">—</option>
        ${orders.map((o) => `<option value="${esc(o.id)}">${esc(o.code)} — ${esc(o.model_name || o.customer_name || '')}</option>`).join('')}
      </select>
      <div class="hint">للمتابعة بس — الصرف بيتعمل من «صرف مستلزمات»</div>
    </div>

    <div id="rcLines"></div>
    <button type="button" class="btn btn-ghost" id="rcAdd">+ صنف تاني</button>

    <div class="field">
      <label class="label" for="rcNotes">ملاحظات</label>
      <input class="input" id="rcNotes">
    </div>

    <div class="acts">
      <button type="submit" class="btn btn-primary">تسجيل الاستلام</button>
      <button type="button" class="btn btn-ghost" data-cancel>رجوع</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  mask.tabIndex = -1;
  mask.focus();

  const linesBox = mask.querySelector('#rcLines');
  const close = () => mask.remove();
  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };

  const addLine = () => {
    const row = document.createElement('div');
    row.className = 'pb-line';
    row.innerHTML = `<div class="pb-line-grid">
        <div class="field col-span-2">
          <label class="label">الصنف</label>
          <input class="input rcItem" list="rcItemList" autocomplete="off" placeholder="اكتب اسم الصنف">
        </div>
        <div class="field">
          <label class="label">الوحدة</label>
          <select class="input rcUnit">
            ${UNITS.map((u) => `<option>${esc(u)}</option>`).join('')}
          </select>
        </div>
        <div class="field">
          <label class="label">الكمية</label>
          <input class="input rcQty" type="number" min="0" step="0.001">
        </div>
      </div>`;
    linesBox.appendChild(row);
  };

  /* الأصناف بتتكتب بالاسم؛ الـdatalist بيساعد بس مش بيجبر —
     والصنف اللي مش موجود بيتعمل تلقائيًا وقت الحفظ. */
  const dl = document.createElement('datalist');
  dl.id = 'rcItemList';
  dl.innerHTML = items.map((i) => `<option value="${esc(i.name)}">`).join('');
  mask.querySelector('form').appendChild(dl);

  mask.querySelector('#rcAdd').onclick = addLine;
  addLine();

  const readLines = () => [...linesBox.querySelectorAll('.pb-line')].map((r) => ({
    name: r.querySelector('.rcItem').value.trim(),
    unit: r.querySelector('.rcUnit').value,
    quantity: Number(r.querySelector('.rcQty').value || 0),
  })).filter((l) => l.name && l.quantity > 0);

  mask.querySelector('form').onsubmit = async (e) => {
    e.preventDefault();
    const cust = mask.querySelector('#rcCust').value;
    const lines = readLines();
    if (!cust) { notify('اختار العميل'); return; }
    if (!lines.length) { notify('ضيف صنف واحد على الأقل بكمية أكبر من صفر'); return; }

    const btn = mask.querySelector('button[type=submit]');
    btn.disabled = true;
    try {
      /* المخزن الافتراضي هو مخزن العميل؛ لو مفيش، أول مخزن متاح. */
      const wh = (warehouses.find((w) => w.kind === 'customer_supplies')
        || warehouses.find((w) => w.kind === 'customer_fabric')
        || warehouses[0] || {}).id;
      if (!wh) throw new Error('E_NOT_FOUND|warehouse');

      const payload = [];
      for (const l of lines) {
        const found = items.find((i) => i.name.trim() === l.name);
        payload.push({
          item_id: found ? found.id : await createItemByName(l.name, l.unit),
          warehouse_id: wh, quantity: l.quantity, unit: l.unit,
        });
      }

      await rpc('rpc_receive_customer_supplies_multi', {
        p_customer: cust,
        p_lines: payload,
        p_date: dateVal(mask.querySelector('#rcDate'), 'التاريخ'),
        p_notes: mask.querySelector('#rcNotes').value.trim() || null,
      });
      notify('اتسجل الاستلام');
      close();
      onDone();
    } catch (err) { notifyErr(humanError(err)); btn.disabled = false; }
  };
}

/* صنف جديد بيتكتب في الفورم بالاسم — بنعمله قبل الاستلام بدل ما نقول
   للمستخدم يروح شاشة تانية. */
async function createItemByName(name, unit) {
  const res = await rpc('rpc_create_item', { p_name: name, p_unit: unit || 'قطعة' });
  return res.id;
}

/* ============================================================================
   فورم شراء المستلزمات — سطور متعددة + اختيار «لأمر» زي المرجع.
   الفرق الجوهري عن النسخة القديمة: لما تختار أمر، البضاعة بتتحسب على تكلفة
   الأمر ده ومش بتدخل مخزن المصنع، وده اللي المرجع نفسه بيقوله في الفورم
   («سيبه فاضي لو الأصناف داخلة المخزن»).
   ========================================================================== */
function openPurchaseForm(items, customers, onDone) {
  view('orders').then((orders) => {
    const mask = document.createElement('div');
    mask.className = 'mask';
    mask.innerHTML = `<form class="modal">
      <div class="modal-head">
        <h3>شراء مستلزمات</h3>
        <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
      </div>

      <div class="pb-head">
        <label class="block"><span class="label">الحساب اللي هيدفع</span>
          <select class="input" id="pbAcct" required><option value="">اختار…</option></select></label>
        <label class="block"><span class="label">التاريخ</span>
          <input class="input date-in" id="pbDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(todayIso()))}"></label>
        <label class="block"><span class="label">المورد</span>
          <select class="input" id="pbSupplier"><option value="">بدون مورد (كاش)</option></select></label>
        <label class="block"><span class="label">للأمر</span>
          <select class="input" id="pbOrder">
            <option value="">عام (مش لأمر معيّن)</option>
            ${orders.map((o) => `<option value="${esc(o.id)}">${esc(o.code)} — ${esc(o.customer_name || '')} — ${esc(o.model_name || '')}</option>`).join('')}
          </select>
          <span class="hint block">سيبه فاضي لو الأصناف داخلة المخزن</span></label>
      </div>

      <div id="pbLines"></div>
      <button type="button" class="btn btn-ghost" id="pbAdd">+ صنف تاني</button>

      <div class="pb-head">
        <label class="block"><span class="label">الشحن</span>
          <input class="input" id="pbShip" type="number" min="0" step="0.01" value="0"></label>
        <label class="block"><span class="label">ملاحظات</span>
          <input class="input" id="pbNotes"></label>
      </div>

      <div class="pb-total"><span>الإجمالي</span><b id="pbTotal">0.00 ج.م</b></div>

      <div class="pb-head" id="pbCreditBox" style="display:none">
        <label class="block"><span class="label">المدفوع دلوقتي</span>
          <input class="input" id="pbPaidNow" type="number" min="0" step="0.01" value="0">
          <span class="hint block">الباقي يتسجل على حساب المورد ويظهر في شاشة الموردين.</span></label>
        <label class="block"><span class="label">المتبقي على المورد</span>
          <div class="input" id="pbRemain" style="background:var(--bg-soft)">0.00 ج.م</div></label>
      </div>

      <div class="acts">
        <button type="submit" class="btn btn-primary">حفظ المشتريات</button>
        <button type="button" class="btn btn-ghost" data-cancel>رجوع</button>
      </div>
    </form>`;
    document.body.appendChild(mask);
    mask.tabIndex = -1;
    mask.focus();

    const close = () => mask.remove();
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
    mask.onclick = (e) => { if (e.target === mask) close(); };
    const linesBox = mask.querySelector('#pbLines');

    const itemOptions = items.map((i) => `<option value="${esc(i.id)}">${esc(i.name)}</option>`).join('');

    const addLine = () => {
      const row = document.createElement('div');
      row.className = 'pb-line';
      row.innerHTML = `
        <div class="pb-line-grid">
          <div class="col-span-2"><label class="label">الصنف</label>
            <select class="input" data-item>${itemOptions}</select></div>
          <label class="block"><span class="label">الكمية</span>
            <input class="input" data-qty type="number" min="0" step="0.001" value="1"></label>
          <label class="block"><span class="label">سعر الوحدة</span>
            <input class="input" data-cost type="number" min="0" step="0.01" value="0"></label>
        </div>
        <div class="pb-line-foot">
          <span>إجمالي السطر: <b data-line-total>0.00 ج.م</b></span>
          <button type="button" class="btn btn-ghost btn-sm" data-del>حذف</button>
        </div>`;
      row.querySelector('[data-del]').onclick = () => { row.remove(); recalc(); };
      row.querySelectorAll('input').forEach((el) => { el.oninput = recalc; });
      linesBox.appendChild(row);
      recalc();
    };

    const readLines = () => [...linesBox.querySelectorAll('.pb-line')].map((r) => ({
      item: r.querySelector('[data-item]').value,
      quantity: Number(r.querySelector('[data-qty]').value || 0),
      unit_cost: Number(r.querySelector('[data-cost]').value || 0),
    })).filter((l) => l.item && l.quantity > 0);

    const recalc = () => {
      let sum = 0;
      linesBox.querySelectorAll('.pb-line').forEach((row) => {
        const qty = Number(row.querySelector('[data-qty]').value || 0);
        const cost = Number(row.querySelector('[data-cost]').value || 0);
        const line = qty * cost;
        sum += line;
        row.querySelector('[data-line-total]').textContent = money(line);
      });
      const ship = Number(mask.querySelector('#pbShip').value || 0);
      const total = sum + ship;
      mask.querySelector('#pbTotal').textContent = money(total);
      const paid = Number(mask.querySelector('#pbPaidNow').value || 0);
      const remain = mask.querySelector('#pbRemain');
      if (remain) remain.textContent = money(Math.max(total - paid, 0));
    };
    mask.querySelector('#pbShip').oninput = recalc;

    /* اختيار مورد بيفتح خانة «المدفوع دلوقتي»؛ من غيره الشراء كاش بالكامل. */
    mask.querySelector('#pbSupplier').onchange = () => {
      const isCredit = !!mask.querySelector('#pbSupplier').value;
      mask.querySelector('#pbCreditBox').style.display = isCredit ? '' : 'none';
      recalc();
    };
    mask.querySelector('#pbPaidNow').oninput = recalc;

    mask.querySelector('#pbAdd').onclick = addLine;
    addLine();

    /* الموردين والخزائن بيتجابوا بعد الرسم عشان الفورم يفتح فورًا. */
    view('suppliers').then((sups) => {
      const sel = mask.querySelector('#pbSupplier');
      if (!sel) return;
      sel.innerHTML = '<option value="">بدون مورد (كاش)</option>'
        + (sups || []).map((x) => `<option value="${esc(x.id)}">${esc(x.name)}</option>`).join('');
    }).catch(() => {});

    table('financial_accounts').then((accts) => {
      const sel = mask.querySelector('#pbAcct');
      if (!sel) return;
      sel.innerHTML = '<option value="">اختار…</option>'
        + (accts || []).map((a) => `<option value="${esc(a.id)}">${esc(a.name)}</option>`).join('');
    }).catch(() => {});

    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });

    mask.querySelector('form').onsubmit = async (e) => {
      e.preventDefault();
      const acct = mask.querySelector('#pbAcct').value;
      const lines = readLines();
      if (!acct) { notify('اختار الحساب اللي هيدفع'); return; }
      if (!lines.length) { notify('ضيف صنف واحد على الأقل بكمية أكبر من صفر'); return; }

      const btn = mask.querySelector('button[type=submit]');
      btn.disabled = true;
      try {
        const supplierId = mask.querySelector('#pbSupplier').value || null;
        const supplierName = supplierId
          ? (mask.querySelector('#pbSupplier').selectedOptions[0] || {}).textContent
          : null;
        await rpc('rpc_create_purchase', {
          p_account: acct,
          p_lines: lines,
          p_supplier: supplierName,
          p_supplier_id: supplierId,
          p_paid_now: supplierId ? Number(mask.querySelector('#pbPaidNow').value || 0) : null,
          p_order: mask.querySelector('#pbOrder').value || null,
          p_shipping: Number(mask.querySelector('#pbShip').value || 0),
          p_date: dateVal(mask.querySelector('#pbDate'), 'التاريخ'),
          p_notes: mask.querySelector('#pbNotes').value.trim() || null,
        });
        notify('اتسجلت المشتريات');
        close();
        onDone();
      } catch (err) { notifyErr(humanError(err)); btn.disabled = false; }
    };
  }).catch((e) => notifyErr(humanError(e)));
}

/* إدارة الأصناف والمخازن والتحويلات — منفصلة عن شاشة الحركة اليومية. */
async function pageSuppliesAdmin() {
  loading();
  const [items, warehouses, moves, accounts] = await Promise.all([
    table('items'), table('warehouses'), view('stock_moves'), view('accounts'),
  ]);
  const itemName = (id) => items.find((i) => i.id === id)?.name || '—';
  const whName = (id) => warehouses.find((w) => w.id === id)?.name || '—';

  app.innerHTML = `
    ${pageHead('إدارة المستلزمات', 'الأصناف والمخازن والتحويلات')}

    <h2>صنف جديد</h2>
    <div class="card tight">
      <div class="grid g4">
        <div><label class="label" for="iName">الاسم</label>
          <input id="iName" class="input" placeholder="خيط أبيض"></div>
        <div><label class="label" for="iCat">التصنيف</label>
          <select id="iCat" class="input">${Object.entries(ITEM_CATEGORIES).map(([k, v]) =>
            `<option value="${k}">${esc(v)}</option>`).join('')}</select></div>
        <div><label class="label" for="iUnit">الوحدة</label>
          <input id="iUnit" class="input" value="قطعة"></div>
        <div style="display:flex;align-items:flex-end">
          <button class="btn btn-primary" id="iGo" style="width:100%">إضافة</button></div>
      </div>
    </div>

    <h2>الأصناف</h2>
    ${tbl([
      { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
      { label: 'الاسم', key: 'name' },
      { label: 'التصنيف', render: (r) => esc(itemCategoryAr(r.category)) },
      { label: 'الوحدة', render: (r) => esc(r.base_unit || '—') },
      { label: 'الحالة', render: (r) => r.is_active
        ? '<span class="chip chip-done">نشط</span>' : '<span class="chip chip-idle">موقوف</span>' },
      { label: '', render: (r) => `<button class="btn btn-sm btn-ghost" data-item="${esc(r.id)}">تعديل</button>` },
    ], items, 'مفيش أصناف')}

    <h2>مخزن جديد</h2>
    <div class="card tight">
      <div class="grid g3">
        <div><label class="label" for="whName">اسم المخزن</label>
          <input id="whName" class="input" placeholder="مخزن التغليف"></div>
        <div><label class="label" for="whKind">النوع</label>
          <select id="whKind" class="input">
            <option value="factory_consumables">مستلزمات المصنع</option>
            <option value="customer_fabric">قماش العملاء</option>
            <option value="customer_supplies">مستلزمات العملاء</option>
            <option value="finished_goods">مخزن التام</option>
            <option value="returns">مرتجعات</option>
          </select></div>
        <div style="display:flex;align-items:flex-end">
          <button class="btn btn-primary" id="whGo" style="width:100%">إضافة مخزن</button></div>
      </div>
    </div>

    <h2>المخازن</h2>
    ${tbl([
      { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
      { label: 'الاسم', key: 'name' },
      { label: 'النوع', render: (r) => esc(warehouseKindAr(r.kind)) },
      { label: '', render: (r) => `<button class="btn btn-sm btn-ghost" data-wh="${esc(r.id)}">تعديل</button>` },
    ], warehouses, 'مفيش مخازن')}

    <h2>تحويل بين المخازن</h2>
    <div class="card tight">
      <div class="grid g4">
        <div><label class="label" for="trItem">الصنف</label><select id="trItem" class="input"></select></div>
        <div><label class="label" for="trFrom">من مخزن</label><select id="trFrom" class="input"></select></div>
        <div><label class="label" for="trTo">إلى مخزن</label><select id="trTo" class="input"></select></div>
        <div><label class="label" for="trQty">الكمية</label>
          <input id="trQty" class="input" type="number" min="0" step="0.001"></div>
      </div>
      <div style="margin-top:12px"><button class="btn btn-primary" id="trGo">تحويل</button></div>
    </div>

    <h2>حركة المستلزمات</h2>
    ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
      { label: 'الصنف', render: (r) => esc(itemName(r.item_id)) },
      { label: 'المخزن', render: (r) => esc(whName(r.warehouse_id)) },
      { label: 'الحركة', render: (r) => esc(moveAr(r.movement)) },
      { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
      { label: 'الملكية', render: (r) => (r.ownership === 'customer' ? 'عميل' : 'مصنع') },
      { label: 'ملاحظات', render: (r) => esc(r.notes || '—') },
    ], moves.slice(0, 40), 'مفيش حركات')}`;

  $('#iGo').onclick = async () => {
    const name = $('#iName').value.trim();
    if (!name) { notify('اكتب اسم الصنف'); return; }
    try {
      await rpc('rpc_create_item', {
        p_name: name, p_category: $('#iCat').value,
        p_unit: $('#iUnit').value.trim() || 'قطعة',
      });
      pageSuppliesAdmin();
    } catch (e) { notifyErr(humanError(e)); }
  };

  $('#whGo').onclick = async () => {
    const name = $('#whName').value.trim();
    if (!name) { notify('اكتب اسم المخزن'); return; }
    try {
      await rpc('rpc_create_warehouse', { p_name: name, p_kind: $('#whKind').value });
      pageSuppliesAdmin();
    } catch (e) { notifyErr(humanError(e)); }
  };

  app.querySelectorAll('[data-item]').forEach((b) => {
    b.onclick = async () => {
      const it = items.find((x) => x.id === b.dataset.item);
      const v = await formDialog('تعديل الصنف', [
        { key: 'name', label: 'اسم الصنف', value: it.name },
        { key: 'category', label: 'التصنيف', value: it.category || '' },
        { key: 'unit', label: 'الوحدة', value: it.base_unit || '' },
      ]);
      if (!v) return;
      try {
        await rpc('rpc_update_item', {
          p_id: it.id, p_name: v.name,
          p_category: v.category || null, p_unit: v.unit || null,
        });
        pageSuppliesAdmin();
      } catch (e) { notifyErr(humanError(e)); }
    };
  });

  app.querySelectorAll('[data-wh]').forEach((b) => {
    b.onclick = async () => {
      const w = warehouses.find((x) => x.id === b.dataset.wh);
      const v = await formDialog('تعديل المخزن', [{ key: 'name', label: 'اسم المخزن', value: w.name }]);
      if (!v) return;
      try {
        await rpc('rpc_update_warehouse', { p_id: w.id, p_name: v.name });
        pageSuppliesAdmin();
      } catch (e) { notifyErr(humanError(e)); }
    };
  });

  const optList = (rows, label) => rows.map((r) =>
    `<option value="${esc(r.id)}">${esc(label(r))}</option>`).join('');
  $('#trItem').innerHTML = optList(items, (i) => i.name);
  $('#trFrom').innerHTML = optList(warehouses, (w) => w.name);
  $('#trTo').innerHTML = optList(warehouses, (w) => w.name);
  if (warehouses.length > 1) $('#trTo').selectedIndex = 1;

  $('#trGo').onclick = async () => {
    const qty = Number($('#trQty').value || 0);
    const from = $('#trFrom').value;
    const to = $('#trTo').value;
    if (!qty || qty <= 0) { notify('اكتب كمية صحيحة'); return; }
    if (from === to) { notify('اختار مخزنين مختلفين'); return; }
    try {
      /* One call moves both sides atomically; v2 writes the two ledger rows itself. */
      await rpc('rpc_move_stock', {
        p_item: $('#trItem').value, p_from: from, p_to: to,
        p_quantity: qty, p_date: new Date().toISOString().slice(0, 10),
      });
      pageSuppliesAdmin();
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* ============================================================================
   الماكينات
   ========================================================================== */
async function pageMachines() {
  loading();
  const [machines, maint] = await Promise.all([table('machines'), view('maintenance')]);
  const q = (window.__machQ || '').trim().toLowerCase();
  const list = q
    ? machines.filter((m) => `${m.name} ${m.code} ${m.model || ''}`.toLowerCase().includes(q))
    : machines;
  const maintOf = (id) => maint.filter((r) => r.machine_id === id);

  app.innerHTML = `
    ${pageHead('الماكينات', '',
      `<button class="btn btn-primary" id="mNew">${btnIcon('plus', 'ماكينة جديدة')}</button>`)}

    <section class="card">
      <div class="card-head">
        <h2>كل الماكينات</h2>
        <input class="input card-search" id="machSearch" type="search"
               placeholder="دوّر بالاسم أو الكود…"
               value="${esc(window.__machQ || '')}" autocomplete="off">
      </div>
      ${list.length ? `<div class="mach-grid">${list.map((m) => {
      const rows = maintOf(m.id);
      const cost = rows.reduce((s, r) => s + Number(r.cost || 0), 0);
      const last = rows.map((r) => r.done_on).filter(Boolean).sort().pop();
      return `<a class="mach-card" href="#machine/${esc(m.id)}">
        <div class="mach-top">
          <div>
            <span class="mach-name">${esc(m.name)}</span>
            <div class="mach-code">${esc(m.code)}${m.model ? ' · ' + esc(m.model) : ''}</div>
          </div>
          <span class="chip ${m.is_active ? 'chip-done' : 'chip-idle'}">${m.is_active ? 'شغال' : 'موقوف'}</span>
        </div>
        <div class="mach-stats">
          <div><div class="mach-lbl">عدد الصيانات</div><b>${num(rows.length)}</b></div>
          <div><div class="mach-lbl">تكلفة الصيانة</div><b>${money(cost)}</b></div>
          <div><div class="mach-lbl">آخر صيانة</div><b>${last ? dateAr(last) : '—'}</b></div>
        </div>
      </a>`;
    }).join('')}</div>` : '<div class="empty">مفيش ماكينات</div>'}
    </section>`;

  const search = $('#machSearch');
  search.oninput = () => {
    window.__machQ = search.value;
    const caret = search.selectionStart;
    pageMachines().then(() => {
      const again = $('#machSearch');
      if (again) { again.focus(); again.setSelectionRange(caret, caret); }
    });
  };

  $('#mNew').onclick = async () => {
    const v = await formDialog('ماكينة جديدة', [
      { key: 'name', label: 'الاسم', required: true },
      { key: 'model', label: 'النوع', hint: 'مثلاً: سنجر، أوفر، مكوة' },
      { key: 'place', label: 'المكان' },
      { key: 'notes', label: 'ملاحظات' },
    ]);
    if (!v || !v.name) return;
    try {
      await rpc('rpc_create_machine', {
        p_name: v.name, p_model: v.model || null, p_purchased_on: v.date || null });
      pageMachines();
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* تفاصيل ماكينة: مؤشرات + تسجيل صيانة + السجل. */
async function pageMachine(id) {
  loading();
  const [machines, maint] = await Promise.all([table('machines'), view('maintenance')]);
  const m = machines.find((x) => x.id === id);
  if (!m) { notifyErr('الماكينة مش موجودة'); return pageMachines(); }
  const rows = maint.filter((r) => r.machine_id === id)
    .sort((a, b) => String(b.done_on || '').localeCompare(String(a.done_on || '')));
  const cost = rows.reduce((s, r) => s + Number(r.cost || 0), 0);

  app.innerHTML = `
    <a class="link" href="#machines">${icon('chevron', 14)} كل الماكينات</a>
    ${pageHead(esc(m.name), `<span class="mono">${esc(m.code)}</span>${m.kind ? ' · ' + esc(m.kind) : ''}${m.location ? ' · ' + esc(m.location) : ''}`, `
      <button class="btn ${m.is_active ? 'btn-danger' : 'btn-primary'}" id="mToggle">${m.is_active ? 'إيقاف الماكينة' : 'تشغيل الماكينة'}</button>
      <button class="btn btn-ghost" id="mEdit">${btnIcon('edit', 'تعديل')}</button>`)}

    <div class="grid g3">
      <div class="kpi"><div class="lbl">عدد الصيانات</div><div class="val">${num(rows.length)}</div></div>
      <div class="kpi"><div class="lbl">تكلفة الصيانة</div><div class="val" style="font-size:1.2rem">${money(cost)}</div></div>
      <div class="kpi"><div class="lbl">آخر صيانة</div>
        <div class="val" style="font-size:1.1rem">${rows[0]?.done_on ? dateAr(rows[0].done_on) : '—'}</div></div>
    </div>

    <h2>تسجيل صيانة</h2>
    <div class="card">
      <div class="grid g4">
        <div><label class="label">التاريخ</label><input id="mtDate" class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10"></div>
        <div><label class="label">البيان</label><input id="mtDesc" class="input" placeholder="تغيير إبرة"></div>
        <div><label class="label">قطعة الغيار</label><input id="mtPart" class="input"></div>
        <div><label class="label">التكلفة</label>
          <input id="mtCost" class="input" type="number" min="0" step="0.01" value="0"></div>
      </div>
      <div style="margin-top:12px"><button class="btn btn-primary" id="mtGo">تسجيل الصيانة</button></div>
    </div>

    <h2>سجل الصيانة</h2>
    ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.done_on) },
      { label: 'البيان', key: 'description', wrap: true },
      { label: 'التكلفة', num: true, render: (r) => money(r.cost) },
    ], rows, 'مفيش صيانات متسجّلة')}`;

  $('#mtGo').onclick = async () => {
    const desc = $('#mtDesc').value.trim();
    if (!desc) { notify('اكتب بيان الصيانة'); return; }
    try {
      await rpc('rpc_log_maintenance', {
        p_machine: id, p_description: desc,
        p_cost: Number($('#mtCost').value || 0), p_date: dateVal($('#mtDate'), 'التاريخ'),
      });
      pageMachine(id);
    } catch (e) { notifyErr(humanError(e)); }
  };

  $('#mToggle').onclick = () => stopOrStartMachine(m, () => pageMachine(id));

  $('#mEdit').onclick = async () => {
    const v = await formDialog('تعديل الماكينة', [
      { key: 'name', label: 'اسم الماكينة', value: m.name, required: true },
      { key: 'kind', label: 'النوع', value: m.kind || '', hint: 'سنجر، أوفر، مكوة…' },
      { key: 'location', label: 'المكان', value: m.location || '' },
      { key: 'notes', label: 'ملاحظات', type: 'textarea', value: m.notes || '' },
    ]);
    if (!v) return;
    if (!v.name.trim()) { notify('اسم الماكينة مطلوب'); return; }
    try {
      await rpc('rpc_update_machine', {
        p_id: id,
        p_patch: {
          name: v.name.trim(),
          kind: v.kind.trim(),
          location: v.location.trim(),
          notes: v.notes.trim(),
        },
      });
      notify('اتحفظت بيانات الماكينة');
      pageMachine(id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* الإيقاف بياخد سبب إجباري؛ التشغيل بيمشي على طول. */
async function stopOrStartMachine(m, done) {
  if (m.is_active) {
    const v = await formDialog('إيقاف «' + m.name + '»', [
      {
        key: 'reason', label: 'سبب الإيقاف', type: 'textarea', required: true,
        hint: 'إجباري — بيتسجّل في سجل التعديلات عشان تعرف بعدين الماكينة وقفت ليه.',
      },
    ]);
    if (!v) return;
    if (!v.reason.trim()) { notify('سبب الإيقاف إجباري'); return; }
    try {
      await rpc('rpc_stop_machine', {
        p_id: m.id, p_active: false, p_reason: v.reason.trim(),
      });
      notify('اتوقفت الماكينة');
      done();
    } catch (e) { notifyErr(humanError(e)); }
    return;
  }
  try {
    await rpc('rpc_stop_machine', { p_id: m.id, p_active: true });
    notify('الماكينة رجعت شغالة');
    done();
  } catch (e) { notifyErr(humanError(e)); }
}

/* ============================================================================
   لوحة المدير
   ========================================================================== */
/* لوحة المدير: نفس بنية المرجع — فترات، 5 مؤشرات، رسم يومي، مراحل وأسباب
   الرفض، أسبوعي خلص/اتسلّم، والأوامر اللي اتقفلت في الفترة. */
const ANALYTICS_PERIODS = [
  ['this_month', 'الشهر ده'],
  ['last30', 'آخر 30 يوم'],
  ['last90', 'آخر 3 شهور'],
  ['custom', 'فترة مخصوصة'],
];

function analyticsRange(key, from, to) {
  if (key === 'custom' && from && to) return [from, to];
  const today = new Date();
  const iso = (d) => d.toISOString().slice(0, 10);
  const back = (n) => { const x = new Date(today); x.setDate(x.getDate() - n); return iso(x); };
  if (key === 'last30') return [back(29), iso(today)];
  if (key === 'last90') return [back(89), iso(today)];
  return [iso(new Date(today.getFullYear(), today.getMonth(), 1)), iso(today)];
}

/* شريط أفقي بسيط بدل مكتبة رسوم: المرجع بيرسم أعمدة يومية،
   وده نفس الشكل من غير أي اعتماد خارجي. */
function barChart(days, height) {
  const max = Math.max(1, ...days.map((d) => d.accepted + d.rejected));
  return `<div class="chart" style="height:${height || 130}px">
    ${days.map((d) => {
      const total = d.accepted + d.rejected;
      const h = Math.round(total / max * 100);
      return `<div class="chart-col" title="${esc(d.label)}: مقبول ${d.accepted}، مرفوض ${d.rejected}">
        <div class="chart-bar" style="height:${h}%">
          ${d.rejected ? `<i class="rej" style="height:${Math.round(d.rejected / Math.max(1, total) * 100)}%"></i>` : ''}
        </div>
        <span class="chart-lbl">${esc(d.tick || '')}</span>
      </div>`;
    }).join('')}
  </div>`;
}

async function pageAnalytics() {
  loading();
  const period = window.__anPeriod || 'this_month';
  const [defFrom, defTo] = analyticsRange(period);
  const from = window.__anFrom || defFrom;
  const to = window.__anTo || defTo;

  const [assigns, orders, costing, deliveries, receipts, bundles] = await Promise.all([
    view('assignments'), view('orders'), view('costing'),
    table('deliveries'), table('work_receipts'), view('bundles'),
  ]);

  const inPeriod = assigns.filter((a) => a.received_at && inRange(a.received_at, from, to));
  const acc = inPeriod.reduce((s, a) => s + Number(a.accepted_qty || 0), 0);
  const rej = inPeriod.reduce((s, a) => s + Number(a.rejected_qty || 0), 0);
  const reworkTotal = inPeriod.reduce((s, a) => s + Number(a.rework_qty || 0), 0);
  const rejPct = acc + rej > 0 ? (rej / (acc + rej) * 100) : 0;

  /* «خلص» = شنط اتسلّمت من الإنتاج في الفترة. «اتسلّم» = أذون التسليم. */
  const ready = bundles
    .filter((b) => b.status === 'finished' || b.status === 'delivered')
    .filter((b) => inRange(b.updated_at || b.cut_date, from, to))
    .reduce((s, b) => s + Number(b.quantity || 0), 0);

  /* A delivery carries its quantity on the document itself; v2 has no line table. */
  const deliveryByDay = {};
  deliveries.filter((d) => inRange(d.delivery_date, from, to)).forEach((d) => {
    const day = String(d.delivery_date).slice(0, 10);
    deliveryByDay[day] = (deliveryByDay[day] || 0) + Number(d.quantity || 0);
  });
  const delivered = Object.values(deliveryByDay).reduce((s, q) => s + q, 0);

  /* Receipts are their own rows, keyed by assignment. */
  const receiptByAssignment = {};
  receipts.forEach((r) => { receiptByAssignment[r.assignment_id] = r; });

  const closed = orders.filter((o) => o.status === 'completed'
    && inRange(o.closed_at || o.order_date, from, to));
  const closedProfit = closed.reduce((s, o) => {
    const c = costing.find((x) => (x.order_id || x.id) === o.id);
    if (!c) return s;
    return s + (Number(c.actual_revenue || 0) - Number(c.total_cost || 0));
  }, 0);

  /* الرسم اليومي: بنملأ كل يوم في الفترة حتى الأيام اللي مافيهاش شغل تبان فاضية. */
  const byDay = {};
  inPeriod.forEach((a) => {
    const r = receiptByAssignment[a.id];
    if (!r) return;
    const d = String(r.receipt_date || a.assigned_at).slice(0, 10);
    byDay[d] = byDay[d] || { accepted: 0, rejected: 0 };
    byDay[d].accepted += Number(r.accepted || 0);
    byDay[d].rejected += Number(r.rejected || 0);
  });
  const dayList = [];
  const cursor = new Date(from + 'T00:00:00');
  const end = new Date(to + 'T00:00:00');
  let guard = 0;
  while (cursor <= end && guard < 400) {
    const key = cursor.toISOString().slice(0, 10);
    const row = byDay[key] || { accepted: 0, rejected: 0 };
    dayList.push({ label: dateAr(key), tick: key.slice(8, 10) + '/' + key.slice(5, 7), ...row });
    cursor.setDate(cursor.getDate() + 1);
    guard += 1;
  }
  const activeDays = dayList.filter((d) => d.accepted + d.rejected > 0);
  const best = dayList.reduce((b, d) => (d.accepted > (b ? b.accepted : -1) ? d : b), null);

  /* المراحل الأكتر رفضاً — نسبة الرفض من إجمالي اللي دخل المرحلة. */
  const stageAgg = {};
  inPeriod.filter((a) => Number(a.rejected_qty) > 0).forEach((a) => {
    stageAgg[a.stage_code] = stageAgg[a.stage_code] || { code: a.stage_code, rej: 0, tot: 0 };
    stageAgg[a.stage_code].rej += Number(a.rejected_qty || 0);
  });
  inPeriod.forEach((a) => {
    if (!stageAgg[a.stage_code]) return;
    stageAgg[a.stage_code].tot += Number(a.accepted_qty || 0) + Number(a.rejected_qty || 0);
  });
  const stageList = Object.values(stageAgg)
    .map((s) => ({ name: stageAr(s.code), rej: s.rej,
      pct: s.tot ? (s.rej / s.tot * 100) : 0 }))
    .sort((a, b) => b.rej - a.rej);

  const reasonAgg = {};
  inPeriod.filter((a) => Number(a.rejected_qty) > 0).forEach((a) => {
    const r = (a.reject_reason || '').trim() || 'من غير سبب مسجّل';
    reasonAgg[r] = (reasonAgg[r] || 0) + Number(a.rejected_qty);
  });
  const reasonList = Object.entries(reasonAgg)
    .map(([reason, qty]) => ({ reason, qty }))
    .sort((a, b) => b.qty - a.qty);

  /* أسابيع الفترة، كل أسبوع بيبدأ السبت. */
  const weeks = [];
  const wCursor = new Date(from + 'T00:00:00');
  const wEnd = new Date(to + 'T00:00:00');
  let wGuard = 0;
  while (wCursor <= wEnd && wGuard < 60) {
    const start = new Date(wCursor);
    const stop = new Date(wCursor);
    stop.setDate(stop.getDate() + (6 - ((start.getDay() + 1) % 7)));
    if (stop > wEnd) stop.setTime(wEnd.getTime());
    const s = start.toISOString().slice(0, 10);
    const e = stop.toISOString().slice(0, 10);
    const dayCount = Math.round((stop - start) / 86400000) + 1;
    const wReady = bundles
      .filter((b) => b.status === 'finished' || b.status === 'delivered')
      .filter((b) => inRange(b.updated_at || b.cut_date, s, e))
      .reduce((sum, b) => sum + Number(b.quantity || 0), 0);
    const wDelivered = Object.entries(deliveryByDay)
      .filter(([day]) => day >= s && day <= e)
      .reduce((sum, [, q]) => sum + q, 0);
    weeks.push({ s, e, ready: wReady, delivered: wDelivered, days: dayCount });
    wCursor.setDate(wCursor.getDate() + dayCount);
    wGuard += 1;
  }

  app.innerHTML = `
    ${pageHead('لوحة المدير', `من ${dateAr(from)} لحد ${dateAr(to)}`)}

    <section class="card">
      <div class="period-btns">
        ${ANALYTICS_PERIODS.map(([k, l]) =>
    `<button type="button" class="btn ${k === period ? 'btn-primary' : 'btn-ghost'}"
          data-period="${esc(k)}">${esc(l)}</button>`).join('')}
      </div>
      ${period === 'custom' ? `<div class="period-dates">
        <label class="block"><span class="label">من</span>
          <input class="input date-in" id="anFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(from))}"></label>
        <label class="block"><span class="label">إلى</span>
          <input class="input date-in" id="anTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(to))}"></label>
      </div>` : ''}
    </section>

    <div class="card kpi-strip">
      <div class="kpi-cell"><div class="kpi-lbl">مقبول</div>
        <div class="kpi-val">${num(acc)}</div></div>
      <div class="kpi-cell"><div class="kpi-lbl">نسبة المرفوض</div>
        <div class="kpi-val">${rejPct.toFixed(1)}%</div></div>
      <div class="kpi-cell"><div class="kpi-lbl">خلص</div>
        <div class="kpi-val">${num(ready)}</div></div>
      <div class="kpi-cell"><div class="kpi-lbl">اتسلّم</div>
        <div class="kpi-val">${num(delivered)}</div></div>
      <div class="kpi-cell"><div class="kpi-lbl">ربح الأوامر المقفولة</div>
        <div class="kpi-val good">${amount(closedProfit)}</div></div>
    </div>

    <section class="card">
      <div class="card-head">
        <h2>الإنتاج اليومي</h2>
        <div class="legend"><span><i class="dot ok"></i>مقبول</span>
          <span><i class="dot bad"></i>مرفوض</span></div>
      </div>
      <p class="hint chart-note">${activeDays.length
    ? `${num(activeDays.length)} يوم فيهم استلام من ${num(dayList.length)}. مقبول ${num(acc)}، مرفوض ${num(rej)} (${rejPct.toFixed(1)}%)، إعادة ${num(reworkTotal)}. أعلى يوم ${esc(best.label)}: ${num(best.accepted)} مقبول.`
    : 'مفيش استلام في الفترة دي'}</p>
      ${barChart(dayList, 160)}
    </section>

    <div class="rej-split">
      <section class="card">
        <div class="card-head"><h2>المراحل الأكتر رفضاً</h2></div>
        ${stageList.length ? tbl([
      { label: 'المرحلة', key: 'name' },
      { label: 'المرفوض', num: true, render: (r) => num(r.rej) },
      { label: 'النسبة', num: true, render: (r) => `${r.pct.toFixed(1)}%` },
    ], stageList) : '<div class="empty">مفيش مرفوض في الفترة دي</div>'}
      </section>
      <section class="card">
        <div class="card-head"><h2>أسباب الرفض</h2></div>
        ${reasonList.length ? tbl([
      { label: 'السبب', render: (r) => esc(r.reason), wrap: true },
      { label: 'العدد', num: true, render: (r) => num(r.qty) },
    ], reasonList) : '<div class="empty">مفيش مرفوض في الفترة دي</div>'}
      </section>
    </div>

    <section class="card">
      <div class="card-head">
        <h2>خلص واتسلّم كل أسبوع</h2>
        <div class="legend"><span><i class="dot ok"></i>خلص</span>
          <span><i class="dot brand"></i>اتسلّم</span></div>
      </div>
      <p class="hint chart-note">خلص ${num(ready)} قطعة واتسلّم ${num(delivered)} على ${num(weeks.length)} أسبوع.</p>
      <div class="wk-list">
        ${weeks.map((w) => `<div class="wk">
          <div class="wk-head"><b>${num(w.ready)}</b> / <b>${num(w.delivered)}</b></div>
          <div class="wk-lbl">${dateShort(w.s)}–${dateShort(w.e)}</div>
        </div>`).join('')}
      </div>
    </section>

    <section class="card">
      <div class="card-head"><h2>الأوامر اللي خلصت في الفترة</h2></div>
      <p class="hint chart-note">الإيراد = المسلَّم ناقص المرتجع × سعر القطعة. التكلفة = الأجور + الخامات + الشحن + المصروفات المباشرة + نصيبه من المصروفات العامة.</p>
      ${tbl([
      { label: 'الأمر', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
      { label: 'العميل', key: 'customer_name' },
      { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
      { label: 'الإيراد', num: true, render: (r) => {
        const c = costing.find((x) => (x.order_id || x.id) === r.id) || {};
        return money(c.actual_revenue);
      } },
      { label: 'التكلفة', num: true, render: (r) => {
        const c = costing.find((x) => (x.order_id || x.id) === r.id) || {};
        return money(c.total_cost);
      } },
      { label: 'الربح', num: true, render: (r) => {
        const c = costing.find((x) => (x.order_id || x.id) === r.id) || {};
        const p = Number(c.actual_revenue || 0) - Number(c.total_cost || 0);
        return `<b style="color:${p >= 0 ? 'var(--good)' : 'var(--bad)'}">${money(p)}</b>`;
      } },
    ], closed, 'مفيش أمر اتقفل في الفترة دي')}
    </section>`;

  app.querySelectorAll('[data-period]').forEach((b) => {
    b.onclick = () => {
      window.__anPeriod = b.dataset.period;
      window.__anFrom = null;
      window.__anTo = null;
      pageAnalytics();
    };
  });
  onDateFilter('#anFrom', (v) => { window.__anFrom = v; pageAnalytics(); });
  onDateFilter('#anTo', (v) => { window.__anTo = v; pageAnalytics(); });
}

/* ============================================================================
   التقارير
   ========================================================================== */
const REPORTS = [
  ['worker', 'إنتاج الصنايعية'],
  ['stage', 'الإنتاج حسب المرحلة'],
  ['stage_reject', 'العيوب حسب المرحلة'],
  ['worker_reject', 'العيوب حسب الصنايعي'],
  ['fabric', 'استهلاك القماش'],
  ['orders', 'أوامر التشغيل'],
  ['cost', 'التكلفة والربحية'],
  ['customer_collect', 'تحصيلات العملاء'],
  ['customer', 'أرصدة العملاء'],
  ['expenses', 'المصروفات'],
  ['cash_in', 'القبض'],
  ['cash', 'حركة الخزنة والبنوك'],
];

/* الفترات الجاهزة. الأسبوع بيبدأ السبت، زي ما المصنع بيشتغل هنا. */
const PERIODS = [
  ['today', 'النهارده'],
  ['yesterday', 'امبارح'],
  ['this_week', 'الأسبوع ده'],
  ['last_week', 'الأسبوع اللي فات'],
  ['this_month', 'الشهر ده'],
  ['last_month', 'الشهر اللي فات'],
  ['this_year', 'السنة دي'],
];

function periodRange(key) {
  const today = new Date();
  const iso = (d) => d.toISOString().slice(0, 10);
  const shift = (d, n) => { const x = new Date(d); x.setDate(x.getDate() + n); return x; };

  if (key === 'today') return [iso(today), iso(today)];
  if (key === 'yesterday') { const y = shift(today, -1); return [iso(y), iso(y)]; }
  if (key === 'this_week') {
    const start = shift(today, -((today.getDay() + 1) % 7));
    return [iso(start), iso(today)];
  }
  if (key === 'last_week') {
    const start = shift(today, -((today.getDay() + 1) % 7) - 7);
    return [iso(start), iso(shift(start, 6))];
  }
  if (key === 'this_month') {
    return [iso(new Date(today.getFullYear(), today.getMonth(), 1)), iso(today)];
  }
  if (key === 'last_month') {
    const first = new Date(today.getFullYear(), today.getMonth() - 1, 1);
    const last = new Date(today.getFullYear(), today.getMonth(), 0);
    return [iso(first), iso(last)];
  }
  return [iso(new Date(today.getFullYear(), 0, 1)), iso(today)];
}

const inRange = (d, from, to) => {
  if (!d) return false;
  const day = String(d).slice(0, 10);
  return day >= from && day <= to;
};

async function pageReports() {
  loading();
  const period = window.__repPeriod || 'this_month';
  const [defFrom, defTo] = periodRange(period);
  const from = window.__repFrom || defFrom;
  const to = window.__repTo || defTo;
  const sel = window.__report || 'worker';

  app.innerHTML = `
    ${pageHead('التقارير', '',
      `<button class="btn btn-ghost" id="repXls">${btnIcon('file', 'تصدير Excel')}</button>
       <button class="btn btn-ghost" id="repPrint">${btnIcon('printer', 'طباعة')}</button>`)}

    <section class="card">
      <div class="card-head"><h2>اختار التقرير</h2></div>

      <div class="rep-pick">
        ${REPORTS.map(([k, l]) =>
    `<button type="button" class="btn ${k === sel ? 'btn-primary' : 'btn-ghost'}"
          data-rep="${esc(k)}">${esc(l)}</button>`).join('')}
      </div>

      <div class="rep-period">
        ${PERIODS.map(([k, l]) =>
    `<button type="button" class="btn btn-sm ${k === period ? 'btn-primary' : 'btn-ghost'}"
          data-per="${esc(k)}">${esc(l)}</button>`).join('')}
      </div>

      <div class="rep-dates">
        <label class="block"><span class="label">من</span>
          <input class="input date-in" id="repFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(from))}"></label>
        <label class="block"><span class="label">إلى</span>
          <input class="input date-in" id="repTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(to))}"></label>
      </div>
    </section>

    <div id="rBody"><div class="empty">بيحمّل…</div></div>`;

  app.querySelectorAll('[data-rep]').forEach((b) => {
    b.onclick = () => { window.__report = b.dataset.rep; pageReports(); };
  });
  app.querySelectorAll('[data-per]').forEach((b) => {
    b.onclick = () => {
      window.__repPeriod = b.dataset.per;
      window.__repFrom = null;
      window.__repTo = null;
      pageReports();
    };
  });
  onDateFilter('#repFrom', (v) => { window.__repFrom = v; pageReports(); });
  onDateFilter('#repTo', (v) => { window.__repTo = v; pageReports(); });
  $('#repPrint').onclick = () => window.print();
  $('#repXls').onclick = () => exportTableCsv();

  renderReport(sel, from, to);
}

/* التصدير بياخد الجدول المعروض زي ما هو، فمهما كان التقرير المختار بيطلع صح. */
function exportTableCsv() {
  const table = document.querySelector('#rBody table');
  if (!table) { notify('مفيش جدول للتصدير'); return; }

  const lines = [...table.querySelectorAll('tr')].map((tr) =>
    [...tr.querySelectorAll('th,td')].map((cell) => {
      const t = cell.innerText.replace(/\s+/g, ' ').trim().replace(/"/g, '""');
      return `"${t}"`;
    }).join(','));
  const blob = new Blob(['\uFEFF' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = `تقرير-${new Date().toISOString().slice(0, 10)}.csv`;
  a.click();
  URL.revokeObjectURL(url);
}

async function renderReport(key, from, to) {
  const body = $('#rBody');
  if (!body) return;
  body.innerHTML = '<div class="empty">بيحمّل…</div>';
  const title = (REPORTS.find(([k]) => k === key) || [, key])[1];
  const head = `<section class="card">
    <div class="card-head">
      <h2>${esc(title)}</h2>
      <span class="hint">من ${dateAr(from)} لحد ${dateAr(to)}</span>
    </div>`;
  const tail = '</section>';

  try {
    if (key === 'worker') {
      const [workers, assigns] = await Promise.all([view('workers'), view('assignments')]);
      const agg = {};
      assigns.filter((a) => a.received_at && inRange(a.received_at, from, to)).forEach((a) => {
        const w = workers.find((x) => x.id === a.employee_id);
        if (!w) return;
        agg[w.id] = agg[w.id] || { code: w.code, name: w.name, acc: 0, rej: 0, redo: 0, wage: 0 };
        agg[w.id].acc += Number(a.accepted_qty || 0);
        agg[w.id].rej += Number(a.rejected_qty || 0);
        agg[w.id].wage += Number(a.wage_amount || 0);
      });
      const rows = Object.values(agg);
      const tot = rows.reduce((s, r) => ({
        acc: s.acc + r.acc, rej: s.rej + r.rej, redo: s.redo + r.redo, wage: s.wage + r.wage,
      }), { acc: 0, rej: 0, redo: 0, wage: 0 });
      body.innerHTML = head + tbl([
        { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'الصنايعي', key: 'name' },
        { label: 'مقبول', num: true, render: (r) => num(r.acc) },
        { label: 'مرفوض', num: true, render: (r) => num(r.rej) },
        { label: 'إعادة', num: true, render: (r) => num(r.redo) },
        { label: 'الأجر', num: true, render: (r) => money(r.wage) },
      ], rows, 'مفيش إنتاج في الفترة دي', null, [
        ['الإجمالي', '', num(tot.acc), num(tot.rej), num(tot.redo), money(tot.wage)],
      ]);
    } else if (key === 'stage') {
      const rows = (await view('order_stages'))
        .filter((r) => inRange(r.due_date || r.created_at, from, to));
      const agg = {};
      rows.forEach((r) => {
        agg[r.stage_code] = agg[r.stage_code] || { code: r.stage_code, acc: 0, rej: 0, fly: 0 };
        agg[r.stage_code].acc += Number(r.accepted_qty || 0);
        agg[r.stage_code].rej += Number(r.rejected_qty || 0);
        agg[r.stage_code].fly += Number(r.in_flight_qty || 0);
      });
      const list = Object.values(agg).map((r) => ({ ...r, name: stageAr(r.code) }));
      body.innerHTML = head + tbl([
        { label: 'المرحلة', key: 'name' },
        { label: 'مقبول', num: true, render: (r) => num(r.acc) },
        { label: 'شغال', num: true, render: (r) => num(r.fly) },
        { label: 'مرفوض', num: true, render: (r) => num(r.rej) },
      ], list, 'مفيش بيانات في الفترة دي');
    } else if (key === 'stage_reject') {
      const rows = (await view('assignments'))
        .filter((a) => Number(a.rejected_qty) > 0 && inRange(a.received_at, from, to));
      const agg = {};
      rows.forEach((a) => {
        agg[a.stage_code] = agg[a.stage_code] || { code: a.stage_code, rej: 0 };
        agg[a.stage_code].rej += Number(a.rejected_qty);
      });
      const list = Object.values(agg).map((r) => ({ ...r, name: stageAr(r.code) }));
      body.innerHTML = head + tbl([
        { label: 'المرحلة', key: 'name' },
        { label: 'المرفوض', num: true, render: (r) => num(r.rej) },
      ], list, 'مفيش عيوب في الفترة دي');
    } else if (key === 'worker_reject') {
      const [workers, assigns] = await Promise.all([view('workers'), view('assignments')]);
      const agg = {};
      assigns.filter((a) => Number(a.rejected_qty) > 0 && inRange(a.received_at, from, to))
        .forEach((a) => {
          const w = workers.find((x) => x.id === a.employee_id);
          if (!w) return;
          agg[w.id] = agg[w.id] || { code: w.code, name: w.name, rej: 0 };
          agg[w.id].rej += Number(a.rejected_qty);
        });
      body.innerHTML = head + tbl([
        { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'الصنايعي', key: 'name' },
        { label: 'المرفوض', num: true, render: (r) => num(r.rej) },
      ], Object.values(agg), 'مفيش عيوب في الفترة دي');
    } else if (key === 'fabric') {
      const [fabric, moves] = await Promise.all([
        view('fabric'), view('fabric_moves'),
      ]);
      const used = {};
      moves.filter((m) => m.movement === 'cut' && inRange(m.txn_date, from, to)).forEach((m) => {
        const k = `${m.customer_id}|${m.colour}`;
        used[k] = (used[k] || 0) + Math.abs(Number(m.quantity || 0));
      });
      const list = fabric.map((f) => ({
        customer_name: f.customer_name, colour: f.colour, balance: f.balance,
        used: used[`${f.customer_id}|${f.colour}`] || 0,
      }));
      body.innerHTML = head + tbl([
        { label: 'العميل', key: 'customer_name' },
        { label: 'اللون', key: 'colour' },
        { label: 'المستهلك', num: true, render: (r) => num(r.used) + 'م' },
        { label: 'الرصيد', num: true, render: (r) => num(r.balance) + 'م' },
      ], list, 'مفيش بيانات');
    } else if (key === 'orders') {
      const rows = (await view('orders')).filter((o) => inRange(o.order_date, from, to));
      body.innerHTML = head + tbl([
        { label: 'الأمر', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'العميل', key: 'customer_name' },
        { label: 'الموديل', key: 'model_name' },
        { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
        { label: 'اتقص', num: true, render: (r) => num(r.cut_quantity) },
        { label: 'الحالة', render: (r) => chip(r.status) },
      ], rows, 'مفيش أوامر في الفترة دي');
    } else if (key === 'cost') {
      const [costing, orders] = await Promise.all([view('costing'), view('orders')]);
      const rows = costing
        .map((c) => ({ ...c, order_date: orders.find((o) => o.id === (c.order_id || c.id))?.order_date }))
        .filter((c) => inRange(c.order_date, from, to));
      body.innerHTML = head + tbl([
        { label: 'الأمر', key: 'code' },
        { label: 'الإيراد المتوقع', num: true, render: (r) => money(r.expected_revenue) },
        { label: 'الإيراد الفعلي', num: true, render: (r) => money(r.actual_revenue) },
        { label: 'التكلفة', num: true, render: (r) => money(r.total_cost) },
        { label: 'الربح', num: true, render: (r) =>
          money(Number(r.actual_revenue || 0) - Number(r.total_cost || 0)) },
      ], rows, 'مفيش بيانات في الفترة دي');
    } else if (key === 'customer_collect') {
      const [txns, customers] = await Promise.all([
        view('cash'), view('customers'),
      ]);
      const rows = txns
        .filter((t) => t.category === 'customer_receipt' && inRange(t.txn_date, from, to))
        .map((t) => ({ ...t, customer_name: customers.find((c) => c.id === t.customer_id)?.name || '—' }));
      const tot = rows.reduce((s, r) => s + Number(r.amount || 0), 0);
      body.innerHTML = head + tbl([
        { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
        { label: 'العميل', key: 'customer_name' },
        { label: 'البيان', render: (r) => esc(r.description || '—') },
        { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
      ], rows, 'مفيش تحصيلات في الفترة دي', null, [['الإجمالي', '', '', money(tot)]]);
    } else if (key === 'customer') {
      /* الرصيد = قيمة المسلَّم (بعد المرتجعات) ناقص التحصيلات. بيُحسب من
         الحركات والأوامر نفسها، مفيش رصيد متخزّن. */
      const [customers, orders, costing, cash] = await Promise.all([
        view('customers'), view('orders'), view('costing'),
        view('cash'),
      ]);
      const costByOrder = Object.fromEntries(costing.map((c) => [c.order_id, c]));
      const rows = customers.map((c) => {
        const mine = orders.filter((o) => o.customer_id === c.id);
        const received = mine.reduce((s, o) => s + Number((costByOrder[o.id] || {}).actual_revenue || 0), 0);
        const paid = cash
          .filter((t) => t.customer_id === c.id && t.category === 'customer_payment'
            && inRange(t.txn_date, from, to))
          .reduce((s, t) => s + Number(t.amount || 0), 0);
        return { ...c, received, paid, balance: received - paid };
      }).filter((r) => r.received || r.paid);
      const tot = rows.reduce((s, r) => s + r.balance, 0);
      body.innerHTML = head + tbl([
        { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'العميل', key: 'name' },
        { label: 'المستحق', num: true, render: (r) => money(r.received) },
        { label: 'المحصّل', num: true, render: (r) => money(r.paid) },
        { label: 'الرصيد', num: true, render: (r) => money(r.balance) },
      ], rows, 'مفيش أرصدة في الفترة دي', null, [['الإجمالي', '', '', '', money(tot)]]);
    } else if (key === 'expenses') {
      const rows = (await view('expenses')).filter((e) => inRange(e.expense_date, from, to));
      const tot = rows.reduce((s, r) => s + Number(r.amount || 0), 0);
      body.innerHTML = head + tbl([
        { label: 'التاريخ', render: (r) => dateAr(r.expense_date) },
        { label: 'التصنيف', render: (r) => esc(r.category || '—') },
        { label: 'الوصف', render: (r) => esc(r.description || '—') },
        { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
      ], rows, 'مفيش مصروفات في الفترة دي', null, [['الإجمالي', '', '', money(tot)]]);
    } else if (key === 'cash_in') {
      const rows = (await view('cash'))
        .filter((t) => Number(t.amount) > 0 && inRange(t.txn_date, from, to));
      const tot = rows.reduce((s, r) => s + Number(r.amount || 0), 0);
      body.innerHTML = head + tbl([
        { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
        { label: 'التصنيف', render: (r) => esc(txnCategoryAr(r.category)) },
        { label: 'البيان', render: (r) => esc(r.description || '—') },
        { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
      ], rows, 'مفيش قبض في الفترة دي', null, [['الإجمالي', '', '', money(tot)]]);
    } else if (key === 'cash') {
      const rows = (await view('cash'))
        .filter((t) => inRange(t.txn_date, from, to));
      const inn = rows.filter((r) => Number(r.amount) > 0)
        .reduce((s, r) => s + Number(r.amount), 0);
      const out = rows.filter((r) => Number(r.amount) < 0)
        .reduce((s, r) => s + Math.abs(Number(r.amount)), 0);
      body.innerHTML = head + tbl([
        { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
        { label: 'التصنيف', render: (r) => esc(txnCategoryAr(r.category)) },
        { label: 'البيان', render: (r) => esc(r.description || '—') },
        { label: 'داخل', num: true, render: (r) =>
          (Number(r.amount) > 0 ? money(r.amount) : '—') },
        { label: 'خارج', num: true, render: (r) =>
          (Number(r.amount) < 0 ? money(Math.abs(r.amount)) : '—') },
      ], rows, 'مفيش حركة في الفترة دي', null,
      [['الإجمالي', '', '', money(inn), money(out)]]);
    }
    body.insertAdjacentHTML('beforeend', tail);
  } catch (e) { body.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* ============================================================================
   المستخدمون والصلاحيات
   ========================================================================== */
async function pageUsers() {
  loading();
  if (!can('system.user.manage')) {
    app.innerHTML = `<h1>المستخدمون والصلاحيات</h1>
      <div class="err">مالكش صلاحية إدارة المستخدمين.</div>`;
    return;
  }
  const users = await view('users');
  const roles = META.roles || [];
  const roleName = Object.fromEntries(roles.map((r) => [r.key, r.name_ar]));

  app.innerHTML = `
    ${pageHead('المستخدمين والصلاحيات',
      'كل واحد بيدخل باسم مستخدم وكلمة سر، والصلاحيات بتتحدد من الدور وتتظبط لشخص معيّن لو احتجت',
      `<button class="btn btn-primary" id="newUser">${btnIcon('plus', 'مستخدم جديد')}</button>`)}

    <section class="card">
      <div class="card-head"><h2>المستخدمين</h2></div>
      ${tbl([
        { label: 'اسم المستخدم', render: (r) => `<b class="mono">${esc(r.username)}</b>` },
        { label: 'الاسم', render: (r) => esc(r.display_name || '—') },
        { label: 'الموظف', render: (r) => (r.employee_name
          ? `${esc(r.employee_name)} <span class="hint mono">${esc(r.employee_code || '')}</span>` : '—') },
        { label: 'الأدوار', render: (r) => ((r.roles || []).length
          ? (r.roles || []).map((k) => `<span class="chip">${esc(roleName[k] || k)}</span>`).join(' ')
          : '<span class="hint">—</span>') },
        { label: 'الحالة', render: (r) => r.is_active
            ? '<span style="color:var(--good)">شغّال</span>'
            : '<span style="color:var(--bad)">موقوف</span>' },
        { label: '', render: (r) =>
          `<button class="btn btn-sm btn-ghost" data-manage="${esc(r.id)}">إدارة</button>` },
      ], users, 'مفيش مستخدمين')}
    </section>`;

  app.querySelectorAll('[data-manage]').forEach((b) => {
    b.onclick = () => manageUser(users.find((u) => u.id === b.dataset.manage), roles);
  });
  $('#newUser').onclick = () => newUser(roles);
}

/* بانل واحد لكل حاجة: الاسم والأدوار وكلمة السر والحالة والصلاحيات،
   زي شاشة المرجع بالظبط — بدل ما المستخدم يتنقل بين ثلاث حوارات. */
async function manageUser(u, roles) {
  if (!u) return;
  const isSelf = u.id === PROFILE?.id;

  const fromRole = new Set();
  (u.roles || []).forEach((k) => {
    const r = roles.find((x) => x.key === k);
    (r?.perms || []).forEach((p) => fromRole.add(p));
  });
  const overrides = u.overrides || {};
  const groups = {};
  (META.permissions || []).forEach((p) => {
    (groups[p.group_ar] = groups[p.group_ar] || []).push(p);
  });

  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal" style="max-width:760px">
    <h3>إدارة ${esc(u.display_name || u.username)}</h3>

    <div class="field">
      <label class="label" for="muReason">السبب (مطلوب لأي تغيير)</label>
      <input class="input" id="muReason" placeholder="مثال: نقل الموظف لقسم الجودة">
    </div>

    <div class="field">
      <label class="label" for="muDisplay">الاسم الظاهر</label>
      <input class="input" id="muDisplay" value="${esc(u.display_name || '')}">
    </div>

    <div class="field">
      <label class="label">الأدوار</label>
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        ${roles.map((r) => `<button type="button" class="btn btn-sm
          ${(u.roles || []).includes(r.key) ? 'btn-primary' : 'btn-ghost'}"
          data-role="${esc(r.key)}">${(u.roles || []).includes(r.key) ? '✓ ' : '+ '}${esc(r.name_ar)}</button>`).join('')}
      </div>
      <div class="hint">الدور بيحدد الصلاحيات الافتراضية، والاستثناءات تحت بتزيد أو تمنع.</div>
    </div>

    <div class="field">
      <label class="label" for="muPass">كلمة سر جديدة</label>
      <input class="input" id="muPass" type="password" autocomplete="new-password"
        placeholder="سيبها فاضية لو مش عايز تغيّرها">
    </div>

    <h2 style="font-size:13px;margin:16px 0 6px">صلاحيات خاصة (فوق الدور)</h2>
    <div class="hint" style="margin-bottom:8px">
      العلامة الفاتحة = جاية من الدور. اضغط علشان تدي صلاحية زيادة أو تمنع صلاحية جاية من الدور.
    </div>
    <div style="max-height:42vh;overflow:auto;padding-inline-end:4px">
      ${Object.entries(groups).map(([g, perms]) => `
        <div style="margin-bottom:12px">
          <div class="hint" style="margin:0 0 4px">${esc(g)}</div>
          <div style="display:flex;gap:6px;flex-wrap:wrap">
            ${perms.map((p) => {
              const inherited = fromRole.has(p.code);
              const on = p.code in overrides ? overrides[p.code] : inherited;
              const extra = on && !inherited;
              return `<button type="button" class="btn btn-sm ${extra ? 'btn-primary' : 'btn-ghost'}"
                data-perm="${esc(p.code)}" data-on="${on ? '1' : '0'}"
                data-inherited="${inherited ? '1' : '0'}"
                title="${inherited ? 'جاية من الدور' : ''}"
                style="${on ? '' : 'opacity:.55'}">${on ? '✓ ' : ''}${esc(p.name_ar)}${inherited ? ' ·' : ''}</button>`;
            }).join('')}
          </div>
        </div>`).join('')}
    </div>

    <div class="acts">
      <button type="submit" class="btn btn-primary">حفظ</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
      <button type="button" class="btn btn-danger" data-toggle-active style="margin-inline-start:auto">
        ${u.is_active ? 'إيقاف المستخدم' : 'تنشيط المستخدم'}</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  mask.tabIndex = -1;
  mask.focus();

  const form = mask.querySelector('form');
  const picked = new Set(u.roles || []);

  form.querySelectorAll('[data-role]').forEach((b) => {
    b.onclick = () => {
      const k = b.dataset.role;
      if (picked.has(k)) { picked.delete(k); b.classList.remove('btn-primary'); b.classList.add('btn-ghost'); b.textContent = '+ ' + b.textContent.slice(2); }
      else { picked.add(k); b.classList.add('btn-primary'); b.classList.remove('btn-ghost'); b.textContent = '✓ ' + b.textContent.slice(2); }
    };
  });

  /* الصلاحيات بتتحسب مقابل الدور المختار حاليًا، مش الدور المحفوظ،
     عشان لو غيّرت الدور البانل يتصرف على الأساس الجديد. */
  const rolePerms = () => {
    const s = new Set();
    picked.forEach((k) => (roles.find((x) => x.key === k)?.perms || []).forEach((p) => s.add(p)));
    return s;
  };
  form.querySelectorAll('[data-perm]').forEach((b) => {
    b.onclick = () => {
      const nowOn = b.dataset.on !== '1';
      b.dataset.on = nowOn ? '1' : '0';
      const inherited = rolePerms().has(b.dataset.perm);
      b.dataset.inherited = inherited ? '1' : '0';
      b.style.opacity = nowOn ? '' : '.55';
      b.classList.toggle('btn-primary', nowOn && !inherited);
      b.classList.toggle('btn-ghost', !(nowOn && !inherited));
      const label = b.textContent.replace(/^[✓+]\s*/, '').replace(/\s*·$/, '');
      b.textContent = (nowOn ? '✓ ' : '') + label + (inherited ? ' ·' : '');
    };
  });

  form.querySelector('[data-toggle-active]').onclick = async () => {
    const reason = form.querySelector('#muReason').value.trim();
    if (!reason) { notifyErr(ERRORS.E_REASON_REQUIRED); return; }
    try {
      await rpc('rpc_set_profile_active', {
        p_profile: u.id, p_active: !u.is_active, p_reason: reason,
      });
      notify(u.is_active ? 'المستخدم اتوقف' : 'المستخدم اتنشط');
      mask.remove();
      pageUsers();
    } catch (e) { notifyErr(humanError(e)); }
  };

  form.onsubmit = async (e) => {
    e.preventDefault();
    const reason = form.querySelector('#muReason').value.trim();
    if (!reason) { notifyErr(ERRORS.E_REASON_REQUIRED); return; }
    const display = form.querySelector('#muDisplay').value.trim();
    const pass = form.querySelector('#muPass').value;
    if (!picked.size) { notifyErr(ERRORS.E_ROLE_REQUIRED); return; }
    if (pass && pass.length < 8) { notify('كلمة السر لازم ٨ حروف على الأقل'); return; }

    const diff = {};
    form.querySelectorAll('[data-perm]').forEach((b) => {
      const code = b.dataset.perm;
      const inherited = rolePerms().has(code);
      const on = b.dataset.on === '1';
      if (on !== inherited) diff[code] = on;
    });

    /* v2 grants and revokes one role and one permission at a time, so the desired
       end state is diffed against what is saved and only the difference is sent.
       Each call is separate: if one fails the earlier ones are already committed,
       so the message has to name the step that stopped. */
    const before = new Set(u.roles || []);
    const overrides = u.overrides || {};
    const rolesToAdd = [...picked].filter((k) => !before.has(k));
    const rolesToDrop = [...before].filter((k) => !picked.has(k));
    const permsToSet = Object.entries(diff)
      .filter(([code, on]) => (overrides[code] === true) !== on)
      .map(([code, on]) => [code, on ? 'grant' : 'deny']);

    let step = 'الاسم';
    try {
      /* rpc_update_profile only edits the signed-in user; another user's display
         name is not writable, so skip it rather than fail the whole save. */
      const me = (META.profile || {}).id;
      if (display && me && u.id === me) {
        await rpc('rpc_update_profile', { p_patch: { display_name: display } });
      }
      step = 'الأدوار';
      for (const code of rolesToDrop) {
        await rpc('rpc_revoke_role', { p_profile: u.id, p_role_code: code, p_reason: reason });
      }
      for (const code of rolesToAdd) {
        await rpc('rpc_assign_role', { p_profile: u.id, p_role_code: code, p_reason: reason });
      }
      step = 'الصلاحيات';
      for (const [code, effect] of permsToSet) {
        await rpc('rpc_set_user_permission', {
          p_profile: u.id, p_key: code, p_effect: effect, p_reason: reason,
        });
      }
      if (pass) {
        step = 'كلمة السر';
        await OB.adminSetPassword({ id: u.id, password: pass });
      }
      mask.remove();
      notify('اتحفظ');
      pageUsers();
    } catch (err) {
      notifyErr(`${step}: ${humanError(err)}`);
    }
  };

  form.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => mask.remove(); });
  mask.onclick = (e) => { if (e.target === mask) mask.remove(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') mask.remove(); };
}

// Roles are the template: ticking one fills the permission grid with what that job
// normally gets, and the operator adjusts from there.
async function newUser(roles) {
  const perms = META.permissions || [];
  const groups = {};
  perms.forEach((p) => {
    const g = String(p.code || p).split('.')[0];
    groups[g] = groups[g] || [];
    groups[g].push(p);
  });
  const groupAr = { account: 'الحسابات', customer: 'العملاء', employee: 'الموظفين',
    expense: 'المصروفات', inventory: 'المخزن', machine: 'الماكينات',
    production: 'الإنتاج', reports: 'التقارير', system: 'النظام', audit: 'السجل' };

  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal">
    <div class="modal-head">
      <h3>مستخدم جديد</h3>
      <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
    </div>
    <div class="field">
      <label class="label" for="nuUser">اسم المستخدم (إنجليزي)</label>
      <input class="input" id="nuUser" dir="ltr" autocomplete="off">
      <div class="hint">حروف صغيرة وأرقام، من 3 لـ30 حرف</div>
    </div>
    <div class="field">
      <label class="label" for="nuName">الاسم اللي يظهر</label>
      <input class="input" id="nuName">
    </div>
    <div class="field">
      <label class="label" for="nuPass">كلمة السر</label>
      <input class="input" id="nuPass" type="password" autocomplete="new-password">
      <div class="hint">10 حروف على الأقل</div>
    </div>
    <div class="field">
      <span class="label">الأدوار</span>
      <div class="chip-pick">
        ${roles.map((r) => `<label class="chip chip-pick-item">
          <input type="checkbox" class="sr-only" value="${esc(r.key)}">
          <span>${esc(r.name_ar)}</span></label>`).join('')}
      </div>
    </div>
    <div class="field">
      <span class="label">صلاحيات إضافية (فوق الدور)</span>
      <div class="perm-box">
        ${Object.entries(groups).map(([g, list]) => `<div class="perm-group">
          <div class="perm-group-head">${esc(groupAr[g] || g)}</div>
          ${list.map((pm) => `<label class="perm-row">
            <input type="checkbox" value="${esc(pm.code || pm)}">
            <span>${esc(pm.name_ar || pm.code || pm)}</span></label>`).join('')}
        </div>`).join('')}
      </div>
    </div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">حفظ</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  mask.querySelector('#nuUser').focus();

  const closed = await new Promise((resolve) => {
    const form = mask.querySelector('form');
    const close = (val) => { mask.remove(); resolve(val); };
    form.onsubmit = (e) => {
      e.preventDefault();
      const pickedRoles = [...form.querySelectorAll('.chip-pick input:checked')]
        .map((i) => i.value);
      if (!pickedRoles.length) { notifyErr(ERRORS.E_ROLE_REQUIRED); return; }
      close({
        username: form.querySelector('#nuUser').value.trim(),
        display: form.querySelector('#nuName').value.trim(),
        password: form.querySelector('#nuPass').value,
        roles: pickedRoles,
      });
    };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
  });
  if (!closed) return;
  if (!closed.username) { notify('اكتب اسم المستخدم'); return; }
  if (!closed.password || closed.password.length < 10) {
    notify('كلمة السر لازم 10 حروف على الأقل'); return;
  }

  try {
    /* تسجيل الدخول نفسه مستخدم auth، وده بس اللي الـ edge function يقدر
       يعمله بالمفتاح الخاص. بعدها بينادي rpc_create_profile بتوكننا،
       فحص الصلاحيات بيفضل شغال في قاعدة البيانات. */
    await OB.adminCreateUser({
      username: closed.username, password: closed.password,
      display_name: closed.display || closed.username, roles: closed.roles,
    });
    pageUsers();
  } catch (e) { notifyErr(humanError(e)); }
}

// A checkbox per role; the caller gets the chosen keys or null when cancelled.
function pickRoles(roles, current) {
  return new Promise((resolve) => {
    const mask = document.createElement('div');
    mask.className = 'mask';
    mask.innerHTML = `<form class="modal">
      <h3>الدور الوظيفي</h3>
      <p class="hint" style="margin-top:0">الدور هو القالب اللي بيحدد الصلاحيات الافتراضية.</p>
      ${roles.map((r) => `<label style="display:flex;gap:8px;align-items:center;padding:7px 0">
        <input type="checkbox" value="${esc(r.key)}"
          ${current.includes(r.key) ? 'checked' : ''}>
        <span>${esc(r.name_ar)}</span>
        <code class="mono hint" style="margin-inline-start:auto">${num((r.perms || []).length)} صلاحية</code>
      </label>`).join('')}
      <div class="acts">
        <button type="submit" class="btn btn-primary">حفظ</button>
        <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
      </div>
    </form>`;
    document.body.appendChild(mask);
    mask.tabIndex = -1;
    mask.focus();
    const form = mask.querySelector('form');
    const close = (val) => { mask.remove(); resolve(val); };
    form.onsubmit = (e) => {
      e.preventDefault();
      const picked = [...form.querySelectorAll('input:checked')].map((i) => i.value);
      if (!picked.length) { notifyErr(ERRORS.E_ROLE_REQUIRED); return; }
      close(picked);
    };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
  });
}

// The permission matrix. A box starts ticked when the role grants it; unticking it
// writes an explicit deny, so the row differs from the template in either direction.
/* ============================================================================
   استيراد البيانات
   ========================================================================== */
/* أقسام الاستيراد: كل قسم ليه أعمدته ومفتاحه ووظيفة التحويل لمعاملات الـ RPC. */
const IMPORT_SECTIONS = [
  {
    key: 'customers',
    title: 'العملاء',
    hint: 'الاسم لازم. حرف التشغيل لو سبته فاضي بيتحدد تلقائي. العميل اللي اسمه أو تليفونه موجود بيتعدّى.',
    cols: ['الاسم', 'التليفون', 'العنوان', 'حرف التشغيل', 'ملاحظات'],
    required: [0],
    sample: 'محمود الجندي,01011550189,القاهرة,M,عميل قديم\nعبد الرحمن الجمل,01000000001,الجيزة,,',
    load: async () => {
      const rows = await view('customers');
      return {
        existing: rows,
        isDup: (c, all) => all.some((r) =>
          (r.name || '').trim() === c[0].trim()
          || (c[1] && (r.phone || '').trim() === c[1].trim())),
        rpc: 'rpc_create_customer',
        args: (c) => ({ p_name: c[0], p_phone: c[1] || null, p_letter: c[3] || null }),
      };
    },
  },
  {
    key: 'employees',
    title: 'الموظفين والصنايعية',
    hint: 'الاسم والتليفون لازم. الموظف اللي تليفونه موجود بيتعدّى. صورة البطاقة بتترفع بعدين من ملف كل موظف.',
    cols: ['الاسم', 'التليفون', 'تليفون تاني', 'الوظيفة', 'القسم', 'تاريخ التعيين', 'ملاحظات'],
    required: [0, 1],
    sample: 'محمد محمود,01011550189,,خياط,الإنتاج,2025-01-15,\nسيد الخياط,01000000002,,لياقات,الإنتاج,,',
    load: async () => {
      const rows = await view('workers');
      return {
        existing: rows,
        isDup: (c, all) => all.some((r) => (r.phone || '').trim() === c[1].trim()),
        rpc: 'rpc_create_employee',
        args: (c) => ({
          p_name: c[0], p_kind: 'worker', p_phone: c[1] || null,
          p_job_title: c[3] || null, p_hired_on: c[5] || null,
        }),
      };
    },
  },
  {
    key: 'fabric',
    title: 'أرصدة القماش الافتتاحية',
    hint: 'سطر لكل لون عند كل عميل. العميل بالكود (CUS0001) أو بالاسم زي ما هو متسجّل. سطور نفس العميل ونفس التاريخ بتتسجّل استلام واحد. العميل اللي اتسجّل له رصيد افتتاحي قبل كده بيتعدّى.',
    cols: ['العميل', 'اللون', 'الأمتار', 'التاريخ'],
    required: [0, 1, 2],
    sample: 'CUS0001,إسود,120,2026-01-01\nمحمود الجندي,كحلي,80,2026-01-01',
    load: async () => {
      const [customers, fabric] = await Promise.all([
        view('customers'), view('fabric'),
      ]);
      return {
        existing: fabric,
        isDup: (c, all, custId) => all.some((r) =>
          r.customer_id === custId && (r.colour || '').trim() === c[1].trim()),
        resolve: (c) => {
          const raw = c[0].trim();
          const byCode = customers.find((x) => (x.code || '').toUpperCase() === raw.toUpperCase());
          const byName = customers.find((x) => (x.name || '').trim() === raw);
          return (byCode || byName || {}).id || null;
        },
        rpc: 'rpc_receive_fabric',
        args: (c, ctx) => ({
          p_customer: ctx.custId, p_colour: c[1],
          p_quantity: Number(c[2]), p_date: c[3] || null,
          p_notes: 'رصيد افتتاحي',
        }),
      };
    },
  },
  {
    key: 'opening_cash',
    title: 'رصيد الخزنة والبنوك الافتتاحي',
    hint: 'سطر لكل حساب، بالاسم زي ما هو في صفحة الخزنة والحسابات. بيتسجّل حركة إيداع وصفها «رصيد افتتاحي». الحساب لازم يكون معمول الأول، والحساب اللي له رصيد افتتاحي قبل كده بيتعدّى.',
    cols: ['الحساب', 'المبلغ', 'التاريخ'],
    required: [0, 1],
    sample: 'الخزنة الرئيسية,50000,2026-01-01\nالبنك الأهلي,120000,2026-01-01',
    load: async () => {
      const [accounts, txns] = await Promise.all([
        view('accounts'), view('cash'),
      ]);
      return {
        existing: txns,
        isDup: (c, all, acctId) => all.some((r) =>
          r.account_id === acctId && (r.description || '').includes('رصيد افتتاحي')),
        resolve: (c) => {
          const raw = c[0].trim();
          return (accounts.find((a) => (a.name || '').trim() === raw)
            || accounts.find((a) => (a.code || '').toUpperCase() === raw.toUpperCase())
            || {}).id || null;
        },
        rpc: 'rpc_post_cash',
        args: (c, ctx) => ({
          p_account: ctx.custId, p_amount: Number(c[1]),
          p_category: 'capital', p_description: 'رصيد افتتاحي',
          p_date: c[2] || null,
        }),
      };
    },
  },
];

/* CSV بسيط: بيحترم علامات التنصيص والفواصل جوه النص. */
function parseCsv(text) {
  const rows = [];
  let row = [], cell = '', quoted = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') { cell += '"'; i += 1; }
      else if (ch === '"') quoted = false;
      else cell += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ',') { row.push(cell); cell = ''; }
    else if (ch === '\n') { row.push(cell); rows.push(row); row = []; cell = ''; }
    else if (ch !== '\r') cell += ch;
  }
  if (cell || row.length) { row.push(cell); rows.push(row); }
  return rows
    .map((r) => r.map((c) => c.trim()))
    .filter((r) => r.some((c) => c !== ''));
}

async function pageImport() {
  const state = window.__importState || {};
  const sections = await Promise.all(IMPORT_SECTIONS.map(async (s) => {
    try { return { ...s, ctx: await s.load() }; }
    catch (e) { return { ...s, ctx: { error: humanError(e) } }; }
  }));

  app.innerHTML = `
    ${pageHead('استيراد البيانات',
      'احفظ شيت Excel بصيغة CSV UTF-8 (ملف ← حفظ باسم) وارفعه. كل سطر بيتراجع قبل ما يتسجّل حاجة، واللي موجود قبل كده بيتعدّى.')}

    ${sections.map((s) => `<div class="card">
      <h2 style="margin-top:0">${esc(s.title)}</h2>
      <p class="hint">${esc(s.hint)}</p>
      <div class="toolbar" style="margin-bottom:8px">
        <div style="display:flex;gap:8px;flex-wrap:wrap">
          <button class="btn btn-ghost btn-sm" data-tpl="${s.key}">تحميل النموذج</button>
          <label class="btn btn-primary btn-sm" style="cursor:pointer">
            اختار ملف CSV
            <input type="file" accept=".csv,text/csv" data-file="${s.key}" hidden>
          </label>
        </div>
      </div>
      <p class="hint" style="margin:0">الأعمدة: ${s.cols.map((c, i) =>
        s.required.includes(i) ? `${esc(c)} (لازم)` : esc(c)).join('، ')}</p>
      <div id="imp-${s.key}" style="margin-top:10px"></div>
    </div>`).join('')}`;

  /* تحميل النموذج: بنكتب CSV بترميز BOM عشان Excel يقرأ العربي صح. */
  app.querySelectorAll('[data-tpl]').forEach((b) => {
    b.onclick = () => {
      const s = sections.find((x) => x.key === b.dataset.tpl);
      const csv = `${s.cols.join(',')}\n${s.sample}\n`;
      const blob = new Blob(['\ufeff' + csv], { type: 'text/csv;charset=utf-8' });
      const a = document.createElement('a');
      a.href = URL.createObjectURL(blob);
      a.download = `نموذج-${s.title}.csv`;
      a.click();
      URL.revokeObjectURL(a.href);
    };
  });

  app.querySelectorAll('[data-file]').forEach((input) => {
    input.onchange = async () => {
      const s = sections.find((x) => x.key === input.dataset.file);
      const file = input.files && input.files[0];
      if (!file) return;
      const text = await file.text();
      const rows = parseCsv(text.replace(/^\ufeff/, ''));
      /* أول صف عناوين لو مش أرقام — بنشيله عشان البيانات بس هي اللي تتسجل. */
      const body = rows.length && !/^\d/.test(rows[0][2] || '')
        && rows[0].some((c) => s.cols.some((col) => col.includes(c) || c.includes(col)))
        ? rows.slice(1) : rows;
      renderPreview(s, body, $(`#imp-${s.key}`));
    };
  });

  function renderPreview(s, rows, box) {
    if (s.ctx.error) { box.innerHTML = `<div class="err">${esc(s.ctx.error)}</div>`; return; }
    if (!rows.length) { box.innerHTML = '<div class="err">الملف فاضي</div>'; return; }

    const checked = rows.map((c) => {
      const missing = s.required.filter((i) => !(c[i] || '').trim());
      if (missing.length) return { c, ok: false, why: 'ناقص: ' + missing.map((i) => s.cols[i]).join('، ') };
      let custId = null;
      if (s.ctx.resolve) {
        custId = s.ctx.resolve(c);
        if (!custId) return { c, ok: false, why: 'مش موجود في النظام' };
      }
      if (s.ctx.isDup(c, s.ctx.existing, custId)) return { c, ok: false, why: 'موجود قبل كده — هيتعدّى' };
      return { c, ok: true, custId };
    });

    const good = checked.filter((r) => r.ok).length;
    box.innerHTML = `
      <div class="tbl-wrap"><table class="tbl">
        <thead><tr><th>#</th>${s.cols.map((c) => `<th>${esc(c)}</th>`).join('')}<th>الحالة</th></tr></thead>
        <tbody>${checked.map((r, i) => `<tr>
          <td class="num">${num(i + 1)}</td>
          ${s.cols.map((_, j) => `<td>${esc(r.c[j] || '')}</td>`).join('')}
          <td>${r.ok ? '<span class="chip chip-done">هيتسجّل</span>'
            : `<span class="chip chip-idle">${esc(r.why)}</span>`}</td>
        </tr>`).join('')}</tbody>
      </table></div>
      <div style="margin-top:12px;display:flex;gap:8px;align-items:center;flex-wrap:wrap">
        <button class="btn btn-primary" id="impGo-${s.key}" ${good ? '' : 'disabled'}>
          استيراد ${num(good)} سطر</button>
        <span class="hint">${num(good)} جاهز · ${num(checked.length - good)} هيتعدّى</span>
      </div>`;

    const goBtn = $(`#impGo-${s.key}`);
    if (!goBtn) return;
    goBtn.onclick = async () => {
      goBtn.disabled = true;
      let ok = 0; const errs = [];
      for (const r of checked.filter((x) => x.ok)) {
        try {
          await rpc(s.ctx.rpc, s.ctx.args(r.c, { custId: r.custId }));
          ok += 1;
        } catch (e) { errs.push(`${r.c[0]} → ${humanError(e)}`); }
      }
      box.innerHTML = `<div class="ok">اتسجل ${num(ok)} سطر</div>
        ${errs.length ? `<div class="err" style="margin-top:8px">${errs.map(esc).join('<br>')}</div>` : ''}`;
      notify(`اتسجل ${ok} سطر`);
    };
  }
}

/* ============================================================================
   سجل التعديلات
   ========================================================================== */
async function pageAudit() {
  loading();
  const PER_PAGE = 50;
  const st = window.__audit || (window.__audit = {
    from: '', to: '', table: '', actor: '', q: '', shown: PER_PAGE,
  });
  const [logs, users] = await Promise.all([table('audit_events'), view('users')]);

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
    deactivate: 'chip-bad', stop: 'chip-bad', activate: 'chip-done', restart: 'chip-done',
  };

  /* The log carries entity_type, not table_name, and names the actor by user_id.
     Reading the columns that are not there left the screen blank. */
  const entityOf = (l) => l.entity_type || '';
  const whenOf = (l) => l.occurred_at;

  /* The dropdown is built from the schema, so it only ever offers names the log
     can actually contain. Empty log still shows the full list. */
  const tables = [...new Set([...logs.map(entityOf), ...Object.keys(TABLE_AR)])]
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
      <div class="audit-filters">
        <label class="block"><span class="label">من</span>
          <input class="input date-in" id="aFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(st.from))}"></label>
        <label class="block"><span class="label">إلى</span>
          <input class="input date-in" id="aTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(st.to))}"></label>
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

  /* Drawing the list on its own is what stops the search box from being rebuilt
     under the caret on every keystroke — the filter box keeps focus and typing. */
  const drawList = () => {
    const rows = logs.slice().sort((a, b) =>
      String(whenOf(b)).localeCompare(String(whenOf(a)))).filter(matches);
    const page = rows.slice(0, st.shown);

    $('#aCount').textContent = rows.length ? `(${num(rows.length)})` : '';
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

    const rest = rows.length - page.length;
    $('#aMoreBox').innerHTML = rest > 0
      ? `<button class="btn btn-ghost" id="aMore">اعرض أكتر (${num(rest)})</button>` : '';
    if ($('#aMore')) $('#aMore').onclick = () => { st.shown += PER_PAGE; drawList(); };
  };

  drawList();

  onDateFilter('#aFrom', (v) => { st.from = v; st.shown = PER_PAGE; drawList(); });
  onDateFilter('#aTo', (v) => { st.to = v; st.shown = PER_PAGE; drawList(); });
  $('#aTable').onchange = (e) => { st.table = e.target.value; st.shown = PER_PAGE; drawList(); };
  $('#aActor').onchange = (e) => { st.actor = e.target.value; st.shown = PER_PAGE; drawList(); };
  $('#aQ').oninput = (e) => { st.q = e.target.value.trim(); st.shown = PER_PAGE; drawList(); };
}

/* ============================================================================
   سجل الأخطاء — مراجعة يومية
   ========================================================================== */
async function pageErrors() {
  loading();
  const PER_PAGE = 50;
  const st = window.__errors || (window.__errors = { show: 'open', q: '', shown: PER_PAGE });

  /* الجدول بيتقرأ مباشرة (RLS بتقصرها على audit.view). لو الشاشة اتفتحت
     والجدول لسه مش متطبّق على السرفر، بنقولها بصراحة بدل شاشة فاضية. */
  let rows;
  try {
    rows = await table('app_errors');
  } catch (e) {
    app.innerHTML = pageHead('سجل الأخطاء', '')
      + `<div class="card"><div class="empty">سجل الأخطاء لسه مش متفعّل على السرفر.
         محتاج ترحيل <b class="mono">0037_app_errors.sql</b> يتطبّق الأول.</div></div>`;
    return;
  }

  const today = new Date().toISOString().slice(0, 10);
  const isOpen = (r) => !r.resolved_at;
  const todayRows = rows.filter((r) => String(r.last_seen_at || '').slice(0, 10) === today);

  const CODE_AR = {
    E_DUPLICATE: 'مكرر', E_REQUIRED: 'خانة مطلوبة', E_INVALID: 'بيانات غلط',
    E_FORBIDDEN: 'بدون صلاحية', E_INSUFFICIENT_FUNDS: 'رصيد مش كفاية',
    E_INSUFFICIENT_STOCK: 'مخزون مش كفاية', E_NOT_FOUND: 'مش موجود',
    E_QUANTITY_MISMATCH: 'كميات مش متطابقة', E_UNKNOWN: 'خطأ غير معروف',
  };
  const codeAr = (c) => CODE_AR[c] || (ERRORS[c] ? ERRORS[c] : 'خطأ في النظام');

  const shown = rows
    .filter((r) => (st.show === 'open' ? isOpen(r) : st.show === 'today'
      ? String(r.last_seen_at || '').slice(0, 10) === today : true))
    .filter((r) => {
      if (!st.q) return true;
      return [r.code, codeAr(r.code), r.screen, r.operation, r.message_ar]
        .join(' ').toLowerCase().includes(st.q.toLowerCase());
    })
    .sort((a, b) => String(b.last_seen_at).localeCompare(String(a.last_seen_at)));

  const page = shown.slice(0, st.shown);

  const row = (r) => `
    <tr>
      <td>
        <div style="font-weight:600">${esc(codeAr(r.code))}</div>
        <div class="hint mono" style="font-size:11px">${esc(r.code)}</div>
      </td>
      <td>${r.screen ? `<span class="chip chip-open">${esc(r.screen)}</span>` : '—'}</td>
      <td class="mono" style="font-size:12px">${esc(r.operation || '—')}</td>
      <td style="text-align:center">
        <b>${Number(r.occurrences || 1)}</b>
      </td>
      <td style="white-space:nowrap">${esc(whenAr(r.last_seen_at))}</td>
      <td style="white-space:nowrap">${esc(whenAr(r.first_seen_at))}</td>
      <td>${isOpen(r)
        ? `<button class="btn btn-ghost btn-sm" data-resolve="${esc(r.id)}">تم الإصلاح</button>`
        : `<span class="chip chip-done">اتصلح</span>`}</td>
    </tr>`;

  app.innerHTML = `
    ${pageHead('سجل الأخطاء', 'كل خطأ حصل في التطبيق اتسجّل هنا أول ما حصل — راجعه كل يوم')}

    <div class="kpis">
      <div class="kpi"><div class="kpi-lbl">أخطاء النهاردة</div>
        <div class="kpi-val">${todayRows.length}</div></div>
      <div class="kpi"><div class="kpi-lbl">مرات التكرار النهاردة</div>
        <div class="kpi-val">${todayRows.reduce((s, r) => s + Number(r.occurrences || 0), 0)}</div></div>
      <div class="kpi"><div class="kpi-lbl">مفتوحة</div>
        <div class="kpi-val">${rows.filter(isOpen).length}</div></div>
    </div>

    <div class="card">
      <div class="filters-grid">
        <div><label class="label" for="eShow">اعرض</label>
          <select id="eShow" class="input">
            <option value="open" ${st.show === 'open' ? 'selected' : ''}>المفتوحة</option>
            <option value="today" ${st.show === 'today' ? 'selected' : ''}>النهاردة</option>
            <option value="all" ${st.show === 'all' ? 'selected' : ''}>الكل</option>
          </select></div>
        <div><label class="label" for="eQ">بحث</label>
          <input id="eQ" class="input" placeholder="كود، شاشة، عملية…" value="${esc(st.q)}"></div>
      </div>

      ${page.length ? `
      <div class="tbl-wrap">
        <table class="tbl">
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

  $('#eShow').onchange = (e) => { st.show = e.target.value; st.shown = PER_PAGE; pageErrors(); };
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
   المساعدة
   ========================================================================== */
function pageHelp() {
  const step = (n, t) => `<li style="display:flex;gap:8px;margin-bottom:6px">
    <b class="chip chip-open" style="flex:0 0 22px;justify-content:center">${n}</b>
    <span>${t}</span></li>`;

  app.innerHTML = `
    ${pageHead('المساعدة', 'إزاي تشتغل على السيستم — خطوة خطوة')}

    <div class="help-col">
    <section class="card">
      <h2>نزّل التطبيق على الموبايل</h2>
      <b>أندرويد (كروم)</b>
      <ol style="list-style:none;padding:0;margin:8px 0 14px">
        ${step(1, 'افتح الموقع على كروم وسجّل دخولك.')}
        ${step(2, 'اضغط زرار «نزّل التطبيق على الموبايل» من القايمة ☰ — أو من نقط كروم الـ ⋮ اختار «تثبيت التطبيق».')}
        ${step(3, 'هتلاقي أيقونة «المصنع» على الشاشة الرئيسية، افتحه منها على طول.')}
      </ol>
      <b>آيفون (سفاري)</b>
      <ol style="list-style:none;padding:0;margin:8px 0 0">
        ${step(1, 'افتح الموقع على سفاري (مش كروم) وسجّل دخولك.')}
        ${step(2, 'اضغط زرار المشاركة ⬆ اللي تحت.')}
        ${step(3, 'اختار «إضافة إلى الشاشة الرئيسية» وبعدين «إضافة».')}
      </ol>
      <p class="hint" style="margin-bottom:0">مسح الباركود بالكاميرا شغّال على كروم أندرويد. على الآيفون اكتب رقم الشنطة بإيدك أو استخدم قارئ باركود.</p>
    </section>

    <section class="card">
      <h2>رئيس العمال: تسليم واستلام الشغل</h2>
      <b>تسليم شنطة لصنايعي</b>
      <ol style="list-style:none;padding:0;margin:8px 0 14px">
        ${step(1, 'افتح «تسليم واستلام» واكتب كود الشنطة (زي <b class="mono">NM0001</b>) أو اضغط «امسح بالكاميرا».')}
        ${step(2, 'السيستم بيقولك العملية الجاية وعدد القطع. اختار المرحلة والصنايعي.')}
        ${step(3, 'اضغط «سلّم الشنطة». الشنطة بقت مع الصنايعي ده لحد ما تستلمها منه.')}
      </ol>
      <b>استلام الشغل</b>
      <ol style="list-style:none;padding:0;margin:8px 0 14px">
        ${step(1, 'امسح نفس الشنطة. هيظهر «تسليم الشغل» وفيه عدد القطع.')}
        ${step(2, 'اكتب المقبول والمرفوض والإعادة — لازم مجموعهم يساوي اللي اتسلّم.')}
        ${step(3, 'لو فيه مرفوض، اكتب سببه (خياطة، قص، بقعة…) — ده بيطلع في تقرير العيوب.')}
        ${step(4, 'اضغط «استلام الشغل». الأجر بيتحسب للصنايعي على المقبول بس.')}
      </ol>
      <p class="hint"><b>استلام سريع ⚡:</b> لو بتستلم شنط كتير ورا بعض، شغّل «استلام سريع» — بعد كل عملية الخانة بتفضى وتستنى الشنطة اللي بعدها.</p>
      <p class="hint"><b>من غير نت:</b> كمّل عادي — العمليات بتتسجّل على الموبايل وبتتبعت لوحدها أول ما النت يرجع.</p>
      <a class="btn btn-ghost" href="#foreman">افتح تسليم واستلام</a>
    </section>

    <section class="card">
      <h2>أمر تشغيل جديد</h2>
      <ol style="list-style:none;padding:0;margin:0 0 12px">
        ${step(1, '«أوامر التشغيل» ← «أمر جديد»: اختار العميل والموديل وسعر القطعة وعدد القطع.')}
        ${step(2, 'اختار قالب المراحل (قميص، بنطلون…) — تقدر تعدّل الأسعار للأمر ده بس.')}
        ${step(3, 'بعد الإنشاء: «قص وعمل شنط» — اكتب المقاسات والألوان واضغط «تطبيق»، وبعدين الكميات وكمية الشنطة.')}
        ${step(4, 'بعدها تبويب «الشنط» واطبع الليبلات.')}
      </ol>
      <p class="hint"><b>من غير نت:</b> لو صفحة الأمر اتفتحت قبل كده على الجهاز تقدر تقص عادي، والقص بيتبعت لما النت يرجع — أكواد الشنط والليبلات بتطلع بعدها.</p>
      <a class="btn btn-ghost" href="#order-new">أمر جديد</a>
      <a class="btn btn-ghost" href="#templates">قوالب المراحل</a>
    </section>

    <section class="card">
      <h2>القبض الأسبوعي</h2>
      <ol style="list-style:none;padding:0;margin:0">
        ${step(1, 'افتح ملف الصنايعي ← «صرف الأجور» واختار الأسبوع (سبت لحد جمعة).')}
        ${step(2, 'راجع الحساب: الشغل والسلف والخصومات والصافي.')}
        ${step(3, 'اختار الخزنة واضغط «تم القبض». لو اتصرف غلط: «إلغاء القبض» من القايمة تحت بسبب.')}
      </ol>
    </section>

    <section class="card">
      <h2>لو حاجة مش شغّالة</h2>
      <p class="hint">لو ظهر شريط أحمر «في بيانات ماتحمّلتش» اضغط «إعادة تحميل».</p>
      <p class="hint">لو الدخول بيقول «السيستم مش بيرد» يبقى المشكلة في النت أو السيرفر مش في كلمة السر.</p>
      <p class="hint" style="margin-bottom:0">أي رسالة خطأ بتقول السبب — اقراها قبل ما تعيد. وأي عملية اتعملت غلط ليها زرار «إلغاء» بسبب.</p>
    </section>
    </div>`;
}

/* ============================================================================
   شغلي — شاشة الصنايعي نفسه
   ========================================================================== */
async function pageMyWork() {
  loading();
  const data = await rpc('rpc_my_work');
  const available = data.available || [];
  const holding = data.holding || [];
  const basisAr = { piece: 'بالقطعة', monthly: 'شهري', weekly: 'أسبوعي' };

  app.innerHTML = `
    ${pageHead('شغلي', 'الشنط اللي دورك عليها، واللي في إيدك دلوقتي')}

    <div class="card tight" style="display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap">
      <div>
        <b>طريقة الأجر:</b> ${esc(basisAr[data.pay_basis] || data.pay_basis)}
      </div>
      <button class="btn btn-ghost btn-sm" id="mwRefresh">تحديث</button>
    </div>

    <div class="card" style="margin-top:12px">
      <label class="label" for="mwCode">امسح باركود الشنطة</label>
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        <input id="mwCode" class="input mono" placeholder="BND0001 أو MM0001" autocomplete="off"
               style="flex:1;min-width:180px;font-size:18px;letter-spacing:.08em">
        <button class="btn btn-primary" id="mwFind">بحث</button>
        <button class="btn btn-ghost" id="mwCam">${btnIcon('camera', 'امسح بالكاميرا')}</button>
      </div>
      <div id="mwScan" style="margin-top:12px"></div>
    </div>

    <div id="mwResult"></div>

    <h2 style="display:flex;align-items:center;gap:10px">شغل في إيدك
      <span class="chip">${num(holding.length)}</span></h2>
    ${holding.length ? holding.map((h) => `
      <div class="card">
        <div style="display:flex;justify-content:space-between;gap:12px;flex-wrap:wrap">
          <div>
            <div class="mono" style="font-weight:700">${esc(h.bundle_code)}</div>
            <div class="hint">${esc(h.order_code)} · ${esc(h.model_name)}</div>
          </div>
          <div style="text-align:left">
            <div class="hint">${esc(h.stage_name || stageAr(h.stage_code))}</div>
            <div class="mono">${num(h.quantity)} قطعة</div>
          </div>
        </div>
        <div style="display:flex;gap:8px;flex-wrap:wrap;margin-top:12px">
          ${h.submitted_at
            ? `<span class="chip">سلّمت — مستني رئيس العمال يستلم</span>`
            : `<button class="btn btn-primary btn-sm" data-sub="${esc(h.assignment_id)}"
                     data-qty="${esc(h.quantity)}">تسليم الشغل</button>`}
          <a class="btn btn-ghost btn-sm" href="#order/${esc(h.order_id)}">تفاصيل الأمر</a>
        </div>
      </div>`).join('') : '<div class="card"><div class="empty">مفيش شغل في إيدك دلوقتي</div></div>'}

    <h2>متاح ليك</h2>
    ${tbl([
      { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
      { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
      { label: 'الموديل', key: 'model_name' },
      { label: 'المقاس', key: 'size' },
      { label: 'اللون', render: (r) => esc(colourAr(r.colour_label)) },
      { label: 'العدد', num: true, render: (r) => num(r.quantity) },
      { label: 'المرحلة', render: (r) => esc(r.stage_name || stageAr(r.stage_code)) },
      { label: 'أجرك', num: true, render: (r) => money(Number(r.piece_rate) * Number(r.quantity)) },
      { label: '', render: (r) => `<button class="btn btn-primary btn-sm" data-take="${esc(r.bundle_id)}"
          data-stage="${esc(r.stage_code)}">استلام</button>` },
    ], available, 'مفيش شغل متاح ليك دلوقتي — هتلاقي هنا أول ما تخلص المرحلة اللي قبلك')}`;

  $('#mwRefresh').onclick = () => pageMyWork();
  $('#mwFind').onclick = () => scanMyWork($('#mwCode').value.trim());
  $('#mwCode').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') scanMyWork(e.target.value.trim());
  });
  $('#mwCam').onclick = () => startScan('mwCode', (v) => scanMyWork(v), 'mwScan');

  document.querySelectorAll('[data-take]').forEach((b) => {
    b.onclick = () => claimWork(b.dataset.take, b.dataset.stage);
  });
  document.querySelectorAll('[data-sub]').forEach((b) => {
    b.onclick = () => submitWork(b.dataset.sub, Number(b.dataset.qty));
  });
}

async function claimWork(bundleId, stage) {
  try {
    await rpc('rpc_claim_work', { p_bundle: bundleId, p_stage: stage });
    notify('الشنطة بقت في إيدك');
    pageMyWork();
  } catch (e) { notifyErr(humanError(e)); }
}

async function submitWork(assignmentId, qty) {
  try {
    const picked = await formDialog('تسليم الشغل', [
      { key: 'accepted', label: 'العدد السليم', type: 'number', min: 0, value: String(qty), required: true },
      { key: 'rejected', label: 'المرفوض', type: 'number', min: 0, value: '0' },
      { key: 'rework', label: 'محتاج إعادة', type: 'number', min: 0, value: '0' },
      { key: 'reason', label: 'سبب الرفض', hint: 'لو فيه مرفوض' },
    ]);
    if (!picked) return;
    const acc = Number(picked.accepted || 0);
    const rej = Number(picked.rejected || 0);
    const rew = Number(picked.rework || 0);
    // The database refuses a split that does not add up; saying so here saves a
    // round trip and explains the rule before it is enforced.
    if (acc + rej + rew !== qty) {
      notifyErr(`المقبول والمرفوض والإعادة لازم يساووا ${num(qty)} قطعة`);
      return;
    }
    await rpc('rpc_submit_work', {
      p_assignment: assignmentId, p_accepted: acc, p_rejected: rej,
      p_rework: rew, p_reason: picked.reason || null,
    });
    notify('اتسلّم — مستني رئيس العمال يستلمه');
    pageMyWork();
  } catch (e) { notifyErr(humanError(e)); }
}

/* المسح على شاشة الصنايعي: بيرجّع الشنطة ومراحلها الجاهزة، ومنها يستلم على طول. */
async function scanMyWork(code) {
  const box = $('#mwResult');
  if (!code) { box.innerHTML = '<div class="err">امسح باركود أو اكتب الكود</div>'; return; }
  box.innerHTML = '<div class="empty">بيدوّر…</div>';
  try {
    const res = await rpc('rpc_scan_bundle', { p_code: code });
    const mine = (await rpc('rpc_my_work')).available.filter((r) => r.bundle_id === res.bundle_id);
    const stages = res.ready_stages || [];
    box.innerHTML = `
      <div class="card">
        <b>الشنطة ${esc(String(code).toUpperCase())}</b>
        ${res.held_by
          ? `<p class="hint" style="margin:6px 0 0">مع ${esc(res.held_by)} دلوقتي.</p>`
          : stages.length
            ? `<p class="hint" style="margin:6px 0 0">المراحل الجاهزة: ${stages.map((s) => esc(s.name)).join(' · ')}</p>`
            : '<p class="hint" style="margin:6px 0 0">مفيش مرحلة جاهزة للشنطة دي — لسه مستنية اللي قبلها.</p>'}
        <div style="margin-top:12px;display:flex;gap:8px;flex-wrap:wrap">
          ${mine.map((r) => `<button class="btn btn-primary btn-sm" data-take="${esc(r.bundle_id)}"
              data-stage="${esc(r.stage_code)}">استلام ${esc(r.stage_name || stageAr(r.stage_code))}</button>`).join('')}
          <a class="btn btn-ghost btn-sm" href="#order/${esc(res.order_id)}">تفاصيل الأمر</a>
        </div>
      </div>`;
    box.querySelectorAll('[data-take]').forEach((b) => {
      b.onclick = () => claimWork(b.dataset.take, b.dataset.stage);
    });
  } catch (e) { box.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* ============================================================================
   الراوتر
   ========================================================================== */
const ROUTES = {
  home: pageHome, 'my-work': pageMyWork, foreman: pageForeman,
  orders: pageOrders, 'order-new': pageOrderNew,
  templates: pageTemplates, warehouse: pageWarehouse, customers: pageCustomers,
  suppliers: pageSuppliers,
  workers: pageWorkers, accounts: pageAccounts, expenses: pageExpenses,
  supplies: pageSupplies, 'supplies-admin': pageSuppliesAdmin,
  machines: pageMachines, machine: pageMachines, analytics: pageAnalytics,
  reports: pageReports, users: pageUsers, import: pageImport, audit: pageAudit,
  errors: pageErrors,
  help: pageHelp,
};

const NAV_KEYS = new Set(NAV.flatMap((g) => g.items.map((i) => i.key)));

/* The sidebar hides what you cannot open, but the hash is still typeable. Without
   this map `#accounts` would render the cash screen for a foreman — the links
   being hidden is not a permission check. Screens reached from another screen
   inherit that screen's permission, so they are listed here too. */
const ROUTE_PERM = {
  foreman: 'production.assignment.create',
  orders: 'production.order.view',
  'order-new': 'production.order.create',
  order: 'production.order.view',
  templates: 'production.order.view',
  warehouse: 'inventory.view',
  supplies: 'inventory.view',
  'supplies-admin': 'inventory.view',
  'my-work': 'production.self_assign',
  customers: 'customer.view',
  customer: 'customer.view',
  suppliers: 'supplier.view',
  workers: 'employee.view',
  worker: 'employee.view',
  accounts: 'account.view',
  expenses: 'expense.view',
  machines: 'machine.view',
  machine: 'machine.view',
  analytics: 'reports.view',
  reports: 'reports.view',
  users: 'system.user.manage',
  import: 'system.user.manage',
  audit: 'audit.view',
  errors: 'audit.view',
};

/* A blocked screen says so and offers a way back, rather than a blank page or a
   silent redirect that looks like a broken link. */
function deniedPage(key) {
  return `<h1>${esc((NAV.flatMap((g) => g.items).find((i) => i.key === key) || {}).label || 'الصفحة')}</h1>
    <div class="card"><div class="err">مالكش صلاحية تدخل الصفحة دي.
      لو محتاجها كلّم مدير النظام.</div>
      <a class="btn btn-ghost" href="#home" style="margin-top:10px">رجوع للرئيسية</a></div>`;
}

function route() {
  stopScan();
  const hash = (location.hash || '#home').slice(1);
  const [key, param, sub] = hash.split('/');

  let navKey = key;
  if (key === 'order' || key === 'order-new' || key === 'templates') navKey = 'orders';
  if (key === 'my-work') navKey = 'my-work';
  if (key === 'customer') navKey = 'customers';
  if (key === 'worker') navKey = 'workers';
  if (key === 'machine') navKey = 'machines';
  renderShell(NAV_KEYS.has(navKey) ? navKey : key);

  $('#sidebar').classList.remove('open');
  $('#scrim').classList.remove('on');

  const need = ROUTE_PERM[key];
  if (need && !can(need)) { app.innerHTML = deniedPage(key); return; }

  let run = ROUTES[key];
  if (key === 'order' && param) run = () => pageOrder(param, sub);
  if (key === 'customer' && param) run = () => pageCustomer(param, sub);
  if (key === 'worker' && param) run = () => pageWorker(param);
  if (key === 'machine' && param) run = () => pageMachine(param);
  if (key === 'reports' && param) window.__report = param;

  if (!run) { app.innerHTML = '<div class="err">الصفحة مش موجودة</div>'; return; }
  Promise.resolve().then(run).then(foldHeadings).catch(fail);
}

/* المرجع بيحط عنوان كل قسم جوه الكارت بتاعه، وإحنا كنا بنطلعه برّا.
   التمريرة دي بتنقل أي <h2> عائم لجوه الكارت اللي بعده عشان الشكل يطابق
   من غير ما نلمس ٣٥ موضع رسم. */
function foldHeadings() {
  [...app.children].forEach((el) => {
    if (el.tagName !== 'H2' || el.dataset.folded) return;
    /* العنوان ممكن يفصله عن الكارت سطر توضيحي — بنشيله معاه. */
    const between = [];
    let next = el.nextElementSibling;
    while (next && next.tagName === 'P' && next.classList.contains('hint')) {
      between.push(next);
      next = next.nextElementSibling;
    }
    if (!next || !(next.classList.contains('card') || next.classList.contains('tbl-wrap'))) return;
    if (next.querySelector('.card-head')) { el.remove(); return; }
    const head = document.createElement('div');
    head.className = 'card-head';
    el.removeAttribute('style');
    head.appendChild(el);
    next.insertBefore(head, next.firstChild);
    between.forEach((hint) => {
      hint.removeAttribute('style');
      hint.classList.add('card-hint');
      next.insertBefore(hint, head.nextSibling);
    });
    if (next.classList.contains('tbl-wrap')) next.classList.add('has-head');
  });
}

window.addEventListener('hashchange', route);

/* الأخطاء اللي بتحصل جوه مستمعي الأحداث (زي onclick) مش بتمر على الراوتر،
   فبتفضل صامتة والمستخدم بيشوف زرار مش بيعمل حاجة. هنا بنحوّلها لتنبيه. */
window.addEventListener('unhandledrejection', (ev) => {
  ev.preventDefault();
  notifyErr(humanError(ev.reason));
});
window.addEventListener('error', (ev) => {
  if (ev.target && ev.target !== window) return;   // أخطاء تحميل الصور مش بتاعتنا
  const e = ev.error;
  const known = e && e.message && ERRORS[String(e.message).split('|')[0]];
  notifyErr(known ? humanError(e) : 'حصل خطأ غير متوقع. حدّث الصفحة وحاول تاني');
});

$('#menuBtn').onclick = () => {
  $('#sidebar').classList.add('open');
  $('#scrim').classList.add('on');
};
$('#scrim').onclick = () => {
  $('#sidebar').classList.remove('open');
  $('#scrim').classList.remove('on');
};
document.addEventListener('click', (e) => {
  const btn = e.target.closest('[data-go]');
  if (btn) go('#' + btn.dataset.go);
});

/* تشغيل — مفيش شاشة تظهر قبل الدخول. */
const boot = async () => {
  if (!OB.currentUser()) { renderLogin(); return; }
  try {
    await OB.refreshIfNeeded();
    const [m, p] = await Promise.all([
      meta(),
      rpc('rpc_my_permissions').catch(() => []),
    ]);
    PROFILE = m.profile || null;
    META = {
      stages: m.stages || [], accounts: m.accounts || [],
      permissions: m.permissions || [], roles: m.roles || [],
      granted: p || [],
    };
    STAGE_NAMES = Object.fromEntries(META.stages.map((x) => [x.code, x.name_ar]));
    document.body.classList.remove('auth-locked');
    route();
  } catch (e) {
    if (String(e.message || '').startsWith('E_NO_SESSION') || e.status === 401) {
      OB.signOut();
      renderLogin();
    } else {
      app.innerHTML = '<div class="err">تعذر تحميل البيانات: ' + esc(e.message) + '</div>';
    }
  }
};

boot();
