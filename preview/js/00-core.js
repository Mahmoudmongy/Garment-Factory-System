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
/* رصيد الصنايعي ممكن يكون سالب: اتصرف له أكتر من اللي عمله. بنقولها صريحة
   بدل ما الرقم السالب يبان كأنه خطأ. */
const dueAmount = (v) => (Number(v) < -0.005
  ? `<span class="muted">مدفوع زيادة</span> <span class="num">${Number(-v).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}</span><span class="cur">ج.م</span>`
  : amount(v));
const esc = (s) => String(s == null ? '' : s).replace(/[&<>"']/g, (c) =>
  ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
/* كل تاريخ في البرنامج يُعرض dd/mm/yyyy بعدّادات إنجليزية. */
const dateAr = (d) => {
  if (!d) return '—';
  const x = new Date(String(d).length <= 10 ? d + 'T00:00:00' : d);
  if (isNaN(x)) return '—';
  return `${String(x.getDate()).padStart(2, '0')}/${String(x.getMonth() + 1).padStart(2, '0')}/${x.getFullYear()}`;
};

const dateTimeAr = (d) => {
  if (!d) return '—';
  const x = new Date(String(d));
  if (isNaN(x)) return '—';
  const p = (n) => String(n).padStart(2, '0');
  const hour = x.getHours();
  return `${dateAr(x)} ${p(hour % 12 || 12)}:${p(x.getMinutes())} ${hour >= 12 ? 'PM' : 'AM'}`;
};

/* بدون السنة: بيستخدمه عنوان الأسبوع في لوحة المدير لأن الطرفين في نفس السنة. */
const dateShort = (d) => {
  if (!d) return '—';
  const x = new Date(String(d).length <= 10 ? d + 'T00:00:00' : d);
  if (isNaN(x)) return '—';
  return `${String(x.getDate()).padStart(2, '0')}/${String(x.getMonth() + 1).padStart(2, '0')}`;
};

/* تنسيق موحّد لكل الطوابع الزمنية: dd/mm/yyyy hh:mm AM/PM. */
const whenAr = (d) => dateTimeAr(d);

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
  if (!iso) throw new Error(`${label || 'التاريخ'} غير صحيح — اكتبه dd/mm/yyyy، مثال 05/03/2026`);
  return iso;
};

/* تقويم موحّد لحقول التاريخ: الاختيار من التقويم أو الكتابة اليدوية بنفس dd/mm/yyyy. */
const datePickerMonthGrid = (year, month) => {
  const first = new Date(year, month, 1);
  const offset = (first.getDay() + 1) % 7; // السبت أول أيام الأسبوع.
  return Array.from({ length: 42 }, (_, index) => {
    const day = new Date(year, month, 1 - offset + index);
    return localDateIso(day);
  });
};

let activeDatePickerInput = null;
let activeDatePickerMonth = null;
let datePickerPopover = null;
const DATE_PICKER_MONTHS = [
  'يناير', 'فبراير', 'مارس', 'أبريل', 'مايو', 'يونيو',
  'يوليو', 'أغسطس', 'سبتمبر', 'أكتوبر', 'نوفمبر', 'ديسمبر',
];
const closeDatePicker = () => {
  if (datePickerPopover) datePickerPopover.remove();
  if (activeDatePickerInput) activeDatePickerInput.setAttribute('aria-expanded', 'false');
  datePickerPopover = null;
  activeDatePickerInput = null;
};
const positionDatePicker = () => {
  if (!datePickerPopover || !activeDatePickerInput || !activeDatePickerInput.isConnected) {
    closeDatePicker(); return;
  }
  const rect = activeDatePickerInput.getBoundingClientRect();
  const width = Math.min(304, window.innerWidth - 20);
  const left = Math.max(10, Math.min(rect.left, window.innerWidth - width - 10));
  datePickerPopover.style.width = width + 'px';
  datePickerPopover.style.left = left + 'px';
  datePickerPopover.style.top = (rect.bottom + 6 + 300 <= window.innerHeight
    ? rect.bottom + 6 : Math.max(10, rect.top - 306)) + 'px';
};
const renderDatePicker = () => {
  if (!datePickerPopover || !activeDatePickerInput || !activeDatePickerMonth) return;
  const { year, month } = activeDatePickerMonth;
  const selected = parseDmy(activeDatePickerInput.value);
  const today = todayIso();
  const days = ['سبت', 'أحد', 'اثنين', 'ثلاثاء', 'أربعاء', 'خميس', 'جمعة'];
  const cells = datePickerMonthGrid(year, month).map((iso) => {
    const [y, m, d] = iso.split('-').map(Number);
    const outside = m !== month + 1;
    const classes = ['date-picker-day', outside ? 'is-outside' : '',
      iso === selected ? 'is-selected' : '', iso === today ? 'is-today' : ''].filter(Boolean).join(' ');
    return `<button type="button" class="${classes}" data-date-pick="${iso}"
      aria-label="${d}/${m}/${y}" ${iso === selected ? 'aria-pressed="true"' : ''}>${d}</button>`;
  }).join('');
  datePickerPopover.innerHTML = `
    <div class="date-picker-head">
      <button type="button" class="date-picker-nav" data-date-month="-1" aria-label="الشهر السابق">‹</button>
      <strong>${DATE_PICKER_MONTHS[month]} ${year}</strong>
      <button type="button" class="date-picker-nav" data-date-month="1" aria-label="الشهر التالي">›</button>
    </div>
    <div class="date-picker-weekdays">${days.map((day) => `<span>${day}</span>`).join('')}</div>
    <div class="date-picker-grid">${cells}</div>
    <div class="date-picker-foot">
      <button type="button" class="date-picker-today" data-date-today>اليوم</button>
      <button type="button" class="date-picker-close" data-date-close>إغلاق</button>
    </div>`;
  positionDatePicker();
};
const openDatePicker = (input) => {
  if (!input || !input.classList.contains('date-in')) return;
  if (activeDatePickerInput === input && datePickerPopover) return;
  closeDatePicker();
  activeDatePickerInput = input;
  const selected = parseDmy(input.value) || todayIso();
  const [year, month] = selected.split('-').map(Number);
  activeDatePickerMonth = { year, month: month - 1 };
  datePickerPopover = document.createElement('div');
  datePickerPopover.className = 'date-picker-popover';
  datePickerPopover.setAttribute('role', 'dialog');
  datePickerPopover.setAttribute('aria-label', 'اختيار التاريخ');
  document.body.appendChild(datePickerPopover);
  input.setAttribute('aria-expanded', 'true');
  renderDatePicker();
};
if (typeof document !== 'undefined' && !document.documentElement.dataset.datePickerBound) {
  document.documentElement.dataset.datePickerBound = 'true';
  document.addEventListener('click', (event) => {
    const input = event.target.closest && event.target.closest('input.date-in');
    if (input) { openDatePicker(input); return; }
    if (datePickerPopover && datePickerPopover.contains(event.target)) {
      const monthButton = event.target.closest('[data-date-month]');
      if (monthButton) {
        const next = new Date(activeDatePickerMonth.year, activeDatePickerMonth.month
          + Number(monthButton.dataset.dateMonth), 1);
        activeDatePickerMonth = { year: next.getFullYear(), month: next.getMonth() };
        renderDatePicker(); return;
      }
      const pick = event.target.closest('[data-date-pick]');
      if (pick && activeDatePickerInput) {
        const input = activeDatePickerInput, iso = pick.dataset.datePick;
        closeDatePicker();
        input.focus();
        input.value = formatDmy(iso);
        input.dispatchEvent(new Event('input', { bubbles: true }));
        input.dispatchEvent(new Event('change', { bubbles: true }));
        return;
      }
      if (event.target.closest('[data-date-today]') && activeDatePickerInput) {
        const input = activeDatePickerInput;
        closeDatePicker();
        input.focus();
        input.value = formatDmy(todayIso());
        input.dispatchEvent(new Event('input', { bubbles: true }));
        input.dispatchEvent(new Event('change', { bubbles: true }));
        return;
      }
      if (event.target.closest('[data-date-close]')) { closeDatePicker(); return; }
      return;
    }
    closeDatePicker();
  });
  document.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && datePickerPopover) {
      const input = activeDatePickerInput;
      closeDatePicker();
      if (input) input.focus();
    }
  });
  window.addEventListener('resize', positionDatePicker);
  window.addEventListener('scroll', positionDatePicker, true);
}

/* حقل تاريخ بيبعت ISO لأي فلتر. Enter بيشتغل زي الخروج من الحقل عشان
   اللي بيكتب بالكيبورد ما يحتاجش يدوس بره. */
const onDateFilter = (sel, apply) => {
  const el = $(sel);
  if (!el) return;
  const run = () => {
    const iso = parseDmy(el.value);
    if (el.value.trim() && !iso) {
      notifyErr('التاريخ غير صحيح — اكتبه dd/mm/yyyy، مثال 05/03/2026');
      el.focus();
      return;
    }
    apply(iso || '');
  };
  el.onchange = run;
  el.onkeydown = (e) => { if (e.key === 'Enter') { e.preventDefault(); run(); } };
};

/* تاريخ اليوم ISO بالتوقيت المحلي، مش UTC — عشان الحدود الزمنية تتحسب صح. */
const localDateIso = (date = new Date()) => {
  const p = (n) => String(n).padStart(2, '0');
  return `${date.getFullYear()}-${p(date.getMonth() + 1)}-${p(date.getDate())}`;
};

const todayIso = () => localDateIso();
/* الاسم القديم لليوم المحلي — مكانه هنا جنب الأصل، مش في شاشة الرئيسية،
   عشان أي وحدة كسولة تعتمد عليه من غير ما تكون الرئيسية اتحمّلت قبلها. */
const todayISO = todayIso;

/* مفتاح منع تكرار لعملية مالية: بيتولّد مرة واحدة لكل محاولة/نافذة، وبيفضل
   ثابت عند إعادة المحاولة بعد انقطاع شبكة، فالسيرفر بيرجّع نفس العملية
   بدل ما ينفّذها مرتين. بيتجدّد بس لما المدخلات تتغيّر أو العملية تنجح. */
const newRequestKey = (prefix) => prefix + '-' +
  (crypto.randomUUID ? crypto.randomUUID() : Date.now() + '-' + Math.random().toString(36).slice(2));
function payKey(employeeId) {
  return newRequestKey('pay-' + employeeId);
}

/* الضغط على أي مربع مؤشر (kpi-link) بيمرّر لقسم التفاصيل بتاعه داخل نفس
   الشاشة — المربع بيحمل data-kpi-scroll بمعرّف القسم. التفويض مرة واحدة هنا
   عشان أي شاشة جديدة تستخدم نفس النمط من غير ربط أحداث متكرر. */
const scrollKpiTo = (id) => {
  const el = id && document.getElementById(id);
  if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
};
if (typeof document !== 'undefined') document.addEventListener('click', (e) => {
  const box = e.target.closest && e.target.closest('[data-kpi-scroll]');
  if (box) scrollKpiTo(box.dataset.kpiScroll);
});

/* فلاتر التاريخ المشتركة: الأسبوع يبدأ السبت، والضغط المتكرر يرجع فترة كاملة
   للخلف؛ الفترة الحالية تنتهي بتاريخ اليوم ولا تعرض أيامًا مستقبلية. */
const datePeriodRange = (kind, offset = 0) => {
  const today = new Date();
  const iso = (d) => localDateIso(d);
  const shift = (d, days) => { const x = new Date(d); x.setDate(x.getDate() + days); return x; };
  if (kind === 'day') {
    const day = shift(today, -offset);
    return [iso(day), iso(day)];
  }
  if (kind === 'week') {
    const start = shift(today, -((today.getDay() + 1) % 7) - (offset * 7));
    return [iso(start), offset === 0 ? iso(today) : iso(shift(start, 6))];
  }
  if (kind === 'month') {
    const first = new Date(today.getFullYear(), today.getMonth() - offset, 1);
    const last = new Date(first.getFullYear(), first.getMonth() + 1, 0);
    return [iso(first), offset === 0 ? iso(today) : iso(last)];
  }
  if (kind === 'year') {
    const first = new Date(today.getFullYear() - offset, 0, 1);
    const last = new Date(first.getFullYear(), 11, 31);
    return [iso(first), offset === 0 ? iso(today) : iso(last)];
  }
  return ['', ''];
};
const datePeriodButtons = (active, withYear = false, from = '', to = '') => {
  const items = [['day', 'اليوم'], ['week', 'الأسبوع'], ['month', 'الشهر']];
  if (withYear) items.push(['year', 'السنة']);
  const quick = items.map(([key, label]) => `<button type="button" class="btn btn-sm ${active === key ? 'btn-primary' : 'btn-ghost'}" data-range-kind="${key}" aria-pressed="${active === key ? 'true' : 'false'}">${label}</button>`).join('');
  const summary = (!active || active === 'custom') && (from || to)
    ? `من ${formatDmy(from) || '…'} إلى ${formatDmy(to) || '…'}` : 'تحديد الفترة';
  return quick + `<button type="button" class="btn btn-sm btn-ghost period-custom-trigger" data-period-toggle aria-expanded="false">${summary}</button>`;
};

/* اختيار الفترة اليدوي: لا نعيد تحميل الشاشة عند تعديل أحد التاريخين منفردًا.
   نتحقق من الاثنين ثم نطبّق النطاق مرة واحدة بزر واضح بجوار الحقول. */
const onDateRangeFilter = (fromSel, toSel, apply) => {
  const from = $(fromSel), to = $(toSel);
  if (!from || !to) return;
  const panel = from.closest('.period-dates, .rep-dates');
  if (!panel) return;
  const controls = panel.previousElementSibling;
  const toggle = controls && controls.querySelector('[data-period-toggle]');
  const updateSummary = () => {
    if (!toggle) return;
    const a = parseDmy(from.value), b = parseDmy(to.value);
    if ((from.value.trim() && !a) || (to.value.trim() && !b)) return;
    toggle.textContent = from.value.trim() || to.value.trim()
      ? `من ${formatDmy(a) || '…'} إلى ${formatDmy(b) || '…'}`
      : 'تحديد الفترة';
  };
  const closePanel = () => {
    panel.classList.remove('is-open');
    if (toggle) toggle.setAttribute('aria-expanded', 'false');
  };
  const run = () => {
    const fromIso = parseDmy(from.value);
    const toIso = parseDmy(to.value);
    if (from.value.trim() && !fromIso) {
      notifyErr('تاريخ البداية غير صحيح — اكتبه dd/mm/yyyy، مثال 05/03/2026');
      from.focus(); return false;
    }
    if (to.value.trim() && !toIso) {
      notifyErr('تاريخ النهاية غير صحيح — اكتبه dd/mm/yyyy، مثال 05/03/2026');
      to.focus(); return false;
    }
    if (fromIso && toIso && fromIso > toIso) {
      notifyErr('تاريخ البداية لازم يكون قبل تاريخ النهاية أو نفس اليوم');
      from.focus(); return false;
    }
    apply(fromIso || '', toIso || '');
    updateSummary();
    closePanel();
    return true;
  };
  [from, to].forEach((el) => {
    el.onchange = () => {};
    el.onkeydown = (e) => { if (e.key === 'Enter') { e.preventDefault(); run(); } };
  });
  if (toggle) {
    toggle.onclick = () => {
      const open = panel.classList.toggle('is-open');
      toggle.setAttribute('aria-expanded', open ? 'true' : 'false');
    };
  }
  if (controls && !controls.dataset.periodSummaryBound) {
    controls.dataset.periodSummaryBound = 'true';
    controls.addEventListener('click', (event) => {
      const button = event.target.closest('button');
      if (button && button.hasAttribute('data-range-kind')) {
        if (toggle) toggle.textContent = 'تحديد الفترة';
      } else if (button && /clear/i.test(button.id)) {
        setTimeout(updateSummary, 0);
      }
    });
  }
  let button = panel.querySelector('[data-period-apply]');
  if (!button) {
    button = document.createElement('button');
    button.type = 'button'; button.className = 'btn btn-primary btn-sm period-apply';
    button.dataset.periodApply = 'true'; button.textContent = 'تطبيق الفترة';
    panel.appendChild(button);
  }
  button.onclick = run;
  updateSummary();
};

/* مقارنة تاريخ YYYY-MM-DD بدون تحويله إلى UTC؛ يحافظ على يوم المصنع المحلي. */
const inRange = (value, from, to) => {
  if (!value) return false;
  const day = String(value).slice(0, 10);
  return (!from || day >= from) && (!to || day <= to);
};

/* وقت واسم جدول بالعربي — سجل التعديلات بيعرضهم للمستخدم مش للمطوّر. */
const tsAr = (d) => {
  if (!d) return '—';
  const x = new Date(String(d));
  if (isNaN(x)) return '—';
  const p = (n) => String(n).padStart(2, '0');
  return dateTimeAr(x);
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
  E_PURGE_BLOCKED: 'لا يمكن الحذف النهائي لوجود شغل أو مستندات أو حركات مرتبطة بهذا العنصر',
  E_QTY_POSITIVE: 'الكمية لازم تكون أكبر من صفر', E_AMOUNT_POSITIVE: 'المبلغ لازم يكون أكبر من صفر',
  E_WHOLE_PIECES: 'القطع لازم تكون أعداد صحيحة', E_COLOUR_REQUIRED: 'اكتب اللون',
  E_COLOUR_SIZE_REQUIRED: 'اللون والمقاس مطلوبين', E_NOTHING_TO_CUT: 'مفيش كميات للقص',
  E_BUNDLE_HAS_WORK: 'الشنطة عليها شغل مسلَّم أو مستلم — مينفعش عددها يتعدّل',
  E_OVER_ORDER_QUANTITY: 'مجموع الشنط أكبر من الكمية المتفق عليها في الأمر',
  E_OVER_CUT: 'الكمية أكبر من الباقي في الأمر', E_ORDER_NOT_OPEN: 'الأمر مش مفتوح',
  E_ORDER_NOT_FINISHED: 'لسه فيه قطع ما خلصتش — اقفل الأمر بعد ما كل الشنط تخلص',
  E_FABRIC_SHORT: 'الرصيد مش كفاية — راجع أمتار العميل للون ده',
  E_STAGE_LOCKED: 'المرحلة دي بدأت خلاص — سعرها مش بيتعدّل بعد ما الشغل اتسجّل عليها',
  E_PRICE_NEGATIVE: 'سعر القطعة مش ممكن يكون بالسالب',
  E_NOT_A_RECEIPT: 'الحركة دي مش استلام قماش فمش بتتعدل من هنا',
  E_USERNAME_REQUIRED: 'اكتب اسم المستخدم', E_USERNAME_TAKEN: 'اسم المستخدم ده محجوز',
  E_USERNAME_INVALID: 'اسم المستخدم لازم من ٣ لـ٣٠ حرف إنجليزي فقط، من غير أرقام أو رموز',
  E_USER_DELETE_FAILED: 'خدمة تسجيل الدخول رفضت حذف الحساب. لم يتم تأكيد الحذف؛ راجع ارتباطات الحساب أو سجل الخدمة',
  E_USER_DELETE_REFERENCED: 'مش ممكن حذف الحساب لأن فيه سجلات مرتبطة به. لازم نراجع الارتباطات قبل الحذف',
  E_DELETE_SERVICE_NOT_DEPLOYED: 'خدمة حذف الحسابات لسه مش محدثة على السرفر. التعديل موجود في المعاينة ويحتاج نشر خدمة الحسابات أولاً',
  E_CANNOT_DELETE_SELF: 'مش ممكن تحذف حسابك اللي انت داخل بيه',
  E_LAST_SUPER_ADMIN: 'مينفعش حذف آخر حساب Super Admin في النظام',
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
  E_STAGES_REQUIRED: 'ضيف مرحلة واحدة على الأقل',
  E_ASSIGNMENT_OPEN_NOT_FOUND: 'مفيش تسليم مفتوح للشنطة دي',
  E_QTY_MISMATCH: 'المقبول والمرفوض والإعادة لازم يساووا الكمية',
  E_REJECT_REASON_REQUIRED: 'اكتب سبب الرفض', E_REASON_REQUIRED: 'اكتب السبب',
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
  E_FUNCTION_UNREACHABLE: 'خدمة إدارة الحسابات مش متاحة على السرفر — جرّب بعد نشر الخدمة أو كلّم مسؤول النظام',
  E_PASSWORD_SHORT: 'كلمة السر لازم ٨ حروف على الأقل',
  E_USER_CREATE_FAILED: 'مش قادرين نعمل الحساب دلوقتي — حاول تاني، ولو المشكلة فضلت كلّم مسؤول النظام',
  E_METHOD_NOT_ALLOWED: 'طلب غير مدعوم',
  E_NOT_IN_SYSTEM: 'العملية دي مش موجودة في النظام',
  E_UNKNOWN_TABLE: 'الجدول مش موجود في قاعدة البيانات',
  E_UNKNOWN_VIEW: 'الشاشة دي مش مربوطة ببيانات',
  E_SCHEMA_OUT_OF_DATE: 'قاعدة البيانات ناقصة تحديث — كلّم مدير النظام يطبّق آخر التحديثات',

  /* الأكواد اللي القاعدة بترميها ومالهاش ترجمة كانت بتظهر إنجليزي للمستخدم
     (this category already exists، the account balance is not enough …). */
  E_DUPLICATE: 'ده متسجّل قبل كده — غيّر الاسم وحاول تاني',
  E_REQUIRED: 'فيه خانة مطلوبة فاضية — كمّلها وحاول تاني',
  E_WAREHOUSE_NOT_CONFIGURED: 'المخزن المطلوب غير مهيأ أو متوقف — كلّم مسؤول النظام',
  E_WAREHOUSE_KIND_MISMATCH: 'لا يمكن نقل مخزون المصنع إلى مخزن مخصص لأمانة العميل',
  E_MISSING: 'فيه إعداد ناقص في النظام — كلّم مسؤول النظام قبل ما تكرر المحاولة',
  E_INVALID: 'البيانات اللي دخلتها مش مقبولة — راجعها وحاول تاني',
  E_FUTURE_DATE: 'التاريخ بعد تاريخ اليوم بتوقيت القاهرة — اختار تاريخ اليوم أو تاريخ أقدم',
  E_FORBIDDEN: 'مالكش صلاحية للعملية دي',
  E_INSUFFICIENT_FUNDS: 'الرصيد في الحساب مش كفاية للعملية دي',
  E_INSUFFICIENT_STOCK: 'الكمية في المخزن مش كفاية',
  E_QUANTITY_MISMATCH: 'الكميات مش متطابقة — راجع الأرقام وحاول تاني',
  E_ALREADY_ASSIGNED: 'الشغل ده متسلّم لحد تاني خلاص',
  E_ALREADY_VOID: 'العملية دي ملغية قبل كده',
  E_HAS_OPEN_WORK: 'فيه شغل مفتوح على السجل ده — اقفله الأول',
  E_HAS_UNREVIEWED_WORK: 'فيه شغل سلّمه الصنايعي ولسه مستني مراجعتك — اعتمده أو ارفضه الأول',
  E_IDEMPOTENCY_CONFLICT: 'الطلب ده اتنفّذ قبل كده ببيانات مختلفة — حدّث الشاشة وحاول تاني',
  E_INVOICE_HAS_PAYMENTS: 'الفاتورة دي عليها دفعات — لازم تتشال الأول',
  E_PERIOD_TOO_LONG: 'الفترة طويلة أوي — اختار فترة أقصر',
  E_STAGE_INCOMPLETE: 'لسه فيه مراحل ما خلصتش',
  E_ALREADY_TAKEN: 'حد تاني استلم الشغل ده قبلك — الشاشة بتتحدّث لوحدها',
  E_STAGE_DONE: 'المرحلة دي خلصت خلاص — مفيش شغل فيها',
  E_NO_EMPLOYEE_LINKED: 'حسابك مش مربوط ببطاقة صنايعي — كلّم مسؤول النظام',
  E_NO_EMPLOYEE: 'حسابك مش مربوط ببطاقة صنايعي — كلّم مسؤول النظام',
  E_OVERPAY: 'المبلغ أكبر من اللي مستحق للصنايعي — راجع الرقم',
  E_QTY_EXCEEDS_ORDER: 'الكمية أكبر من اللي فاضل في الأمر — راجع الأرقام',
  E_LETTER_NOT_LATIN: 'حرف التشغيل لازم يكون حرف إنجليزي (A–Z) — الباركود مش بيقرا العربي',
  E_IMAGE_TOO_BIG: 'الصورة كبيرة أوي — صوّرها تاني بجودة أقل',
  E_UPLOAD_TIMEOUT: 'الرفع خد وقت طويل والنت قطع — جرّب تاني على نت أحسن',
  E_NO_UNINVOICED_DELIVERY: 'أذون التسليم المختارة اتفوترت بالكامل أو مفيهاش كميات متاحة للفوترة',
  E_SOURCE_LINKED: 'الحركة دي مرتبطة بمستند أصلي. ألغِ المستند من شاشته بدل عكس الحركة النقدية وحدها',
  E_MISSING_FINANCIAL_TRANSACTION: 'مش لاقيين حركة الخزنة الأصلية المرتبطة بالدفعة؛ تم إيقاف الإلغاء لحماية الحسابات',
  E_INVALID_FINANCIAL_TRANSACTION: 'حركة الخزنة لا تطابق المستند',
  E_INVOICE_HAS_CREDIT_NOTES: 'ألغِ الإشعار الدائن أولاً',
  E_MISSING_INVENTORY_MOVEMENT: 'تفاصيل الشراء لا تطابق حركات استلام المخزون الأصلية؛ راجع سجل المخزون قبل الإلغاء',
  E_STOCK_INSUFFICIENT: 'لا يمكن إلغاء الشراء لأن الكمية لم تعد متاحة في المخزن الأصلي. أعد الكمية للمخزن أولاً أو راجع حركات المخزون',
  E_INVALID_TRANSFER: 'حركة التحويل غير مكتملة أو غير متطابقة؛ تم إيقاف الإلغاء لحماية أرصدة الحسابات',


  E_LEGACY_DELIVERY_UNALLOCATED: 'فيه إذن تسليم قديم غير موزع على اللون والمقاس. لازم مسؤول النظام يراجع بياناته قبل تسجيل تسليم أو مرتجع جديد',
  E_RETURN_EXCEEDS_DELIVERY: 'كمية المرتجع أكبر من الكمية المتبقية في إذن التسليم الأصلي',
  E_RETURN_ALREADY_USED: 'لا يمكن إلغاء المرتجع؛ كمية المخزون المرتجعة استُخدمت في تسليم لاحق',
  E_RETURN_REWORK_NOT_CREDITABLE: 'مرتجع الإصلاح لا يخصم من حساب العميل',
  E_RETURN_ALREADY_CREDITED: 'تم اعتماد هذه الكمية كإشعار دائن من قبل',
  E_RETURN_HAS_ACTIVE_CREDIT_NOTE: 'ألغِ الإشعار الدائن أولًا قبل عكس المرتجع',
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
    { key: 'home', label: 'الرئيسية', icon: 'home', perm: 'dashboard.view' },
    { key: 'my-work', label: 'شغلي', icon: 'worker', perm: 'production.self_assign', hideFor: 'production.order.view' },
    { key: 'foreman', label: 'رئيس العمال', icon: 'package', perm: 'production.assignment.create' },
    { key: 'orders', label: 'أوامر التشغيل', icon: 'scissors', perm: 'production.order.view' },
    { key: 'warehouse', label: 'المخزن', icon: 'store', perm: 'inventory.view' },
  ]},
  { group: 'الحسابات', items: [
    { key: 'customers', label: 'العملاء', icon: 'users', perm: 'customer.view' },
    { key: 'workers', label: 'الصنايعية والحسابات', icon: 'worker', perm: 'employee.view' },
    { key: 'worker-pay', label: 'صرف الأجور', icon: 'wallet', perm: 'worker.payment.create' },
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
    { key: 'settings', label: 'إعدادات المصنع', icon: 'cog', perm: 'system.settings.manage' },
    { key: 'audit', label: 'سجل التعديلات', icon: 'history', perm: 'audit.view' },
    { key: 'deleted', label: 'المحذوفات', icon: 'history', perm: 'audit.view' },
    { key: 'errors', label: 'سجل الأخطاء', icon: 'alert', perm: 'audit.view' },
  ]},
  { group: 'الدعم', items: [
    { key: 'help', label: 'المساعدة', icon: 'help' },
  ]},
];
const SCREEN_PERM = {
  home: 'screen.home.view', 'my-work': 'screen.my_work.view',
  foreman: 'screen.foreman.view', orders: 'screen.orders.view',
  'order-new': 'screen.orders.view', order: 'screen.orders.view', templates: 'screen.orders.view',
  'cut-orders': 'screen.orders.view', 'cut-order': 'screen.orders.view',
  warehouse: 'screen.warehouse.view', supplies: 'screen.supplies.view',
  'supplies-admin': 'screen.supplies.view', customers: 'screen.customers.view',
  customer: 'screen.customers.view', suppliers: 'screen.suppliers.view',
  workers: 'screen.workers.view', worker: 'screen.workers.view',
  'worker-pay': 'screen.workers.view',
  accounts: 'screen.accounts.view', expenses: 'screen.expenses.view',
  machines: 'screen.machines.view', machine: 'screen.machines.view',
  analytics: 'screen.analytics.view', reports: 'screen.reports.view',
  users: 'screen.users.view', import: 'screen.import.view', settings: 'screen.settings.view',
  audit: 'screen.audit.view', deleted: 'screen.audit.view', errors: 'screen.errors.view', help: 'screen.help.view',
};

// Keep PR previews compatible with the current database until the screen
// permission migration is applied. Once the permission exists, it becomes the
// authoritative per-user screen gate; the legacy permission remains a second
// data/action gate in the router.
const SCREEN_FALLBACK = {
  home: 'dashboard.view', 'my-work': 'production.self_assign',
  foreman: 'production.assignment.create', orders: 'production.order.view',
  'order-new': 'production.order.create', order: 'production.order.view',
  templates: 'production.order.view', warehouse: 'inventory.view',
  supplies: 'inventory.view', 'supplies-admin': 'inventory.item.manage',
  customers: 'customer.view', customer: 'customer.view',
  suppliers: 'supplier.view', workers: 'employee.view', worker: 'employee.view',
  accounts: 'account.view', expenses: 'expense.view', machines: 'machine.view',
  machine: 'machine.view', analytics: 'reports.view', reports: 'reports.view',
  users: 'system.user.manage', import: 'system.user.manage', settings: 'system.settings.manage',
  audit: 'audit.view', deleted: 'audit.view', errors: 'audit.view',
};

const TABS = [
  ['home', 'الرئيسية', 'home', 'dashboard.view'],
  ['my-work', 'شغلي', 'users', 'production.self_assign'],
  ['foreman', 'التسليم', 'package', 'production.assignment.create'],
  ['orders', 'الأوامر', 'scissors', 'production.order.view'],
  ['customers', 'العملاء', 'users', 'customer.view'],
  ['more', 'المزيد', 'menu', null],
];

let PROFILE = null;
let META = { stages: [], accounts: [], permissions: [], roles: [] };

// The database is the authority; this only decides what the screen offers.
function can(code) {
  if (PROFILE?.is_superuser || META?.is_superuser) return true;
  return (META.granted || []).includes(code);
}

function canScreen(key) {
  const permission = SCREEN_PERM[key];
  if (!permission) return true;
  const catalogued = (META.permissions || []).some((p) => (p.code || p) === permission);
  return catalogued ? can(permission) : (SCREEN_FALLBACK[key] ? can(SCREEN_FALLBACK[key]) : true);
}

/* لينك محتاج صلاحية. */
const gate = (perm, link, plain) => (can(perm) ? link : (plain || ''));

/* ===== اسم المصنع والشعار =====
   الاسم كان مكتوب في الكود في مكانين («نظام المصنع» في القائمة والدخول،
   و«مصنع الملابس» في رؤوس المستندات)، فأي تغيير كان محتاج نشر نسخة جديدة.
   بقى صف واحد في قاعدة البيانات، وبنقرأه قبل رسم شاشة الدخول عشان الاسم
   يظهر للزائر كمان. الشاشة الطالعة من الكاش بترسم فورًا والقراءة بتحدّثها. */
const BRAND_DEFAULTS = { app: 'نظام المصنع', doc: 'مصنع الملابس' };
const BRAND_KEY = 'ob.brand.v2';
let BRAND = { name: null, logo: null };
let BRAND_IMAGE = null;

const brandApp = () => BRAND.name || BRAND_DEFAULTS.app;
const brandDoc = () => BRAND.name || BRAND_DEFAULTS.doc;
/* سطر الميتا تحت الاسم: الافتراضي بيقول مين البرنامج، والاسم المخصص بيشغل
   السطر الأول فالميتا بتفضل «تشغيل وإنتاج» بس. */
const brandMeta = () => (BRAND.name ? 'تشغيل وإنتاج' : `${BRAND_DEFAULTS.app} · تشغيل وإنتاج`);

const BRAND_IMG_STYLE = 'width:100%;height:100%;object-fit:contain;display:block';
const brandMark = (cls, fallbackHtml) => (BRAND.logo
  ? `<div class="${cls}" style="overflow:hidden;background:#fff"><img src="${esc(BRAND.logo)}" style="${BRAND_IMG_STYLE}" alt="شعار ${esc(brandApp())}"></div>`
  : `<div class="${cls}">${fallbackHtml}</div>`);

const loadBrandImage = (src) => new Promise((resolve) => {
  if (!src) { resolve(null); return; }
  const img = new Image();
  img.onload = () => resolve(img);
  img.onerror = () => resolve(null);
  img.src = src;
});

/* المانيفست بيتقرأ من الكاش ده وقت الطلب في sw.js، فالاسم بيتغيّر من غير نشر. */
async function publishBrandToSw() {
  try {
    const cache = await caches.open('factory-brand');
    await cache.put('/__brand.json', new Response(JSON.stringify({ name: BRAND.name || null }), {
      headers: { 'Content-Type': 'application/json' },
    }));
  } catch (e) { /* الكاش مش متاح */ }
}

function paintBrand() {
  document.title = brandApp();
  const title = $('#sidebar .sb-title');
  if (title) title.textContent = brandApp();
  /* شريط أعلى الشاشة على الموبايل بيعرض الاسم ده، ومش بيتغيّر مع القائمة. */
  const bar = document.querySelector('.topbar .t-title');
  if (bar) bar.textContent = brandApp();
}

/* الكاش أولًا: شاشة الدخول بتترسم بيه. الزائر ما يقدرش يقرأ الجدول أصلًا
   (القاعدة بترفض anon على مستوى الـschema)، فطلب القراءة قبل الدخول كان
   بيرجّع 401 في الكونسول كل مرة من غير أي فايدة. */
async function paintBrandFromCache() {
  try {
    const cached = JSON.parse(localStorage.getItem(BRAND_KEY) || 'null');
    if (cached) BRAND = { name: cached.name || null, logo: cached.logo || null };
  } catch (e) { /* التخزين ممكن يكون مقفول */ }
  BRAND_IMAGE = await loadBrandImage(BRAND.logo);
  paintBrand();
}

async function loadBrand() {
  await paintBrandFromCache();
  try {
    const rows = await OB.table('brand_settings', { id: 1 });
    const row = (rows && rows[0]) || {};
    BRAND = { name: row.factory_name || null, logo: row.logo_data_url || null };
    try { localStorage.setItem(BRAND_KEY, JSON.stringify(BRAND)); } catch (e) { /* مقفول */ }
  } catch (e) {
    /* الشبكة وقعت أو الهجرة لسه ما اتطبقتش: الاسم الافتراضي هو الصح هنا،
       ومش خطأ يستاهل قفل الشاشة. */
  }
  BRAND_IMAGE = await loadBrandImage(BRAND.logo);
  paintBrand();
  publishBrandToSw();
}

/* بعد الحفظ في شاشة الإعدادات: نحدّث الحالة والكاش ونعيد رسم الهيكل */
async function applyBrandSaved(row) {
  BRAND = { name: (row && row.factory_name) || null, logo: (row && row.logo_data_url) || null };
  try { localStorage.setItem(BRAND_KEY, JSON.stringify(BRAND)); } catch (e) { /* مقفول */ }
  BRAND_IMAGE = await loadBrandImage(BRAND.logo);
  paintBrand();
  publishBrandToSw();
  renderShell($('#sidebar .sb-link.active')?.getAttribute('href')?.slice(1) || 'home');
}

function renderShell(activeKey) {
  const navScrollTop = $('#sidebar .sb-nav')?.scrollTop || 0;
  const initial = (PROFILE?.display_name || 'م').trim().charAt(0);
  $('#sidebar').innerHTML = `
    <div class="sb-brand">
      ${brandMark('sb-logo', `<svg viewBox="0 0 24 24" fill="none" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">
          <circle cx="6" cy="6" r="3"></circle><circle cx="6" cy="18" r="3"></circle>
          <path d="M8.1 8.1 20 20M8.1 15.9 20 4"></path>
        </svg>`)}
      <div>
        <div class="sb-title">${esc(brandApp())}</div>
      </div>
    </div>
    <div class="sb-nav">
    ${NAV.map((g) => {
      const items = g.items.filter((i) => (!i.perm || can(i.perm))
        && canScreen(i.key)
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
        <div class="sb-role">${esc((PROFILE?.is_superuser || META?.is_superuser) ? 'مدير النظام' : 'مستخدم')}</div>
      </div>
      <button class="sb-out" id="sbOut" type="button" aria-label="تسجيل الخروج" title="تسجيل الخروج">${icon('logout', 15)}<span>خروج</span></button>
    </div>`;
  const nextNav = $('#sidebar .sb-nav');
  if (nextNav) nextNav.scrollTop = navScrollTop;

  /* الشريط السفلي حسب صلاحيات المستخدم: شاشة العمل اليومية لكل دور تبقى
     ظاهرة على طول بدل ما تدور عليها جوه «المزيد» — المخزن لأمين المخزن،
     والخزنة وصرف الأجر للمحاسب. الإضافات للأدوار التشغيلية اليومية اللي
     ما عندهمش تبويب رئيس العمال (production.assignment.create) بس، عشان
     شريط المدير/رئيس العمال يفضل زي ما هو وما يتزحمش بتبويبات زيادة؛
     والإضافات نفسها بتتفلتر بالصلاحية زي باقي التبويبات. */
  const baseTabs = TABS.filter(([k]) => k !== 'more');
  const insertAfterTab = (list, afterKey, tab) => {
    const i = list.findIndex(([k]) => k === afterKey);
    list.splice(i < 0 ? list.length : i + 1, 0, tab);
  };
  const visibleTabs = [...baseTabs];
  const dailyOpsRole = !can('production.assignment.create');
  if (dailyOpsRole && can('inventory.view')) insertAfterTab(visibleTabs, 'foreman', ['warehouse', 'المخزن', 'store', 'inventory.view']);
  if (dailyOpsRole && can('account.view')) insertAfterTab(visibleTabs, 'customers', ['accounts', 'الخزنة', 'wallet', 'account.view']);
  if (dailyOpsRole && can('worker.payment.create')) {
    insertAfterTab(visibleTabs, can('account.view') ? 'accounts' : 'customers',
      ['worker-pay', 'صرف الأجر', 'wallet', 'worker.payment.create']);
  }
  visibleTabs.push(TABS.find(([k]) => k === 'more'));
  $('#tabbar').innerHTML = visibleTabs
    .filter(([key, , , perm]) => (!perm || can(perm))
      && canScreen(key)
      && (key !== 'my-work' || !!PROFILE?.employee_id))
    .map(([k, label, ic]) => k === 'more'
      ? `<button type="button" data-menu-open aria-label="فتح القائمة الجانبية">${icon(ic, 20)}${label}</button>`
      : `<button data-go="${k}" class="${k === activeKey ? 'active' : ''}">
         ${icon(ic, 20)}${label}</button>`).join('');

  const out = $('#sbOut');
  if (out) out.onclick = signOut;
}

async function signOut() {
  /* الاتصال لازم يقفل قبل الخروج، وإلا الجلسة القديمة تفضل مشتركة بالتوكن
     اللي اتلغى. */
  if (window.OB.realtime) OB.realtime.stop();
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
          ${brandMark('login-logo', icon('scissors', 28))}
          <h1>${esc(brandApp())}</h1>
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
/* شريط قوة كلمة السر اللي تحت الحقل. بيدي إحساس بالفورمة مش حكم على السر:
   الطول أهم حاجة، بعدين التنوّع — عشان كده النقاط على مراحل مش مجموع. */
function passwordStrength(pw) {
  const s = String(pw || '');
  if (!s) return null;
  const kinds = [/[a-z]/, /[A-Z]/, /\d/, /[^\w\s]/].filter((r) => r.test(s)).length;
  let score;
  if (s.length < 8) score = 1;
  else if (s.length < 10) score = kinds > 1 ? 2 : 1;
  else if (s.length < 12) score = kinds >= 3 ? 4 : kinds >= 2 ? 3 : 2;
  else score = kinds >= 3 ? 4 : 3;
  const label = ['ضعيفة', 'ضعيفة', 'متوسطة', 'قوية', 'قوية جدًا'][score];
  const cls = score <= 1 ? 'is-weak' : score === 2 ? 'is-mid' : score === 3 ? 'is-good' : 'is-best';
  const missing = [];
  if (s.length < 10) missing.push('١٠ حروف');
  else if (s.length < 12) missing.push('١٢ حرف يخليها أقوى');
  if (!/[A-Z]/.test(s)) missing.push('حرف كبير');
  if (!/\d/.test(s)) missing.push('رقم');
  if (!/[^\w\s]/.test(s)) missing.push('رمز');
  return { score, label, cls, hint: missing.length ? 'ينفع تزوّد: ' + missing.join(' · ') : 'تمام كده' };
}

/* بيربط حقل كلمة السر بشريط وبيخفي الشريط لما الحقل يبقى فاضي. */
function bindPassword(input, mount) {
  const paint = () => {
    const st = passwordStrength(input.value);
    if (!st) { mount.innerHTML = ''; mount.className = 'pw-meter'; return; }
    mount.className = 'pw-meter ' + st.cls;
    mount.innerHTML = `<div class="bar"><i style="width:${st.score * 25}%"></i></div>
      <span>${esc(st.label)}</span><em>${esc(st.hint)}</em>`;
  };
  input.addEventListener('input', paint);
  paint();
}

/* A row that opens a screen: the whole <tr> becomes the link target, not just
   the code cell. `href` is a function so each row can decide (or return '' to
   stay inert). Real controls inside the row keep working — the delegated
   handler below ignores clicks that land on them. */
/* الشاشات بتحط لينك التفاصيل جوه خلية الكود، فالضغط عليه بس هو اللي كان بيفتح
   الشاشة. من غير `href` صريح، الصف بياخد هدفه من أول لينك تفاصيل جواه — فالصف
   كله بيبقى لينك، واللينك القديم بيفضل شغال للكيبورد. */
const DETAIL_LINK = /href="#((?:order|customer|worker|cut-order|machine|supplier)\/[^"#?]+)"/;
function tblRowHtml(cols, rows, href) {
  return (rows || []).map((r) => {
    const cells = cols.map((c) => {
      const v = c.render ? c.render(r) : esc(r[c.key] == null ? '—' : r[c.key]);
      return `<td data-label="${esc(c.label)}" class="${c.num ? 'num' : ''}${c.wrap ? ' wrap' : ''}">${v}</td>`;
    }).join('');
    const target = href ? href(r) : ((cells.match(DETAIL_LINK) || [])[1] || '');
    const attrs = target
      ? ` data-row-href="${esc(target)}" class="row-link" tabindex="0" role="link"`
      : '';
    return `<tr${attrs}>${cells}</tr>`;
  }).join('');
}

/* Delegated once per document: rows added by tblAppendRows get the same
   behaviour without rebinding. Enter/Space work too, because the row is
   focusable — clicking a table with the keyboard is not a mouse-only idea. */
document.addEventListener('click', (e) => {
  /* الأزرار واللينكات والمدخلات جوه الصف بتعمل شغلها هي. من غير الشرط ده،
     الضغط على «تسليم» في نفس الصف كان هيفتح شاشة الأمر كمان. */
  if (e.target.closest('a, button, input, select, textarea, label')) return;
  const row = e.target.closest('[data-row-href]');
  if (row) { location.hash = row.dataset.rowHref; return; }
  /* كروت مالهاش شاشة تفاصيل: الضغط على الكارت بينفّذ الزرار اللي جواه
     (كشف حساب المورد مثلًا) بدل ما يبقى الكارت ميت. */
  const card = e.target.closest('[data-row-click]');
  const hit = card && card.querySelector(card.dataset.rowClick);
  if (hit) hit.click();
});
document.addEventListener('keydown', (e) => {
  if (e.key !== 'Enter' && e.key !== ' ') return;
  const row = e.target.closest && e.target.closest('tr[data-row-href]');
  if (!row || e.target !== row) return;
  e.preventDefault();
  location.hash = row.dataset.rowHref;
});


/* صورة الموديل: مصغّر داخل الشاشة، وتكبير مركزي قابل للإغلاق بالنقر خارجها أو Esc. */
let modelPhotoOverlay = null;
function closeModelPhotoPreview() {
  if (!modelPhotoOverlay) return;
  modelPhotoOverlay.remove();
  modelPhotoOverlay = null;
  document.body.style.overflow = '';
}
document.addEventListener('click', (event) => {
  if (modelPhotoOverlay) {
    if (event.target === modelPhotoOverlay || event.target.closest('[data-photo-close]')) {
      closeModelPhotoPreview();
    }
    return;
  }
  const thumb = event.target.closest('[data-photo-preview]');
  if (!thumb) return;
  event.preventDefault();
  modelPhotoOverlay = document.createElement('div');
  modelPhotoOverlay.className = 'photo-preview-mask';
  modelPhotoOverlay.setAttribute('role', 'dialog');
  modelPhotoOverlay.setAttribute('aria-modal', 'true');
  modelPhotoOverlay.setAttribute('aria-label', 'صورة الموديل');
  modelPhotoOverlay.innerHTML = `
    <button type="button" class="photo-preview-close" data-photo-close aria-label="إغلاق">×</button>
    <img class="photo-preview-image" alt="${esc(thumb.alt || 'صورة الموديل')}" src="${esc(thumb.currentSrc || thumb.src)}">
  `;
  document.body.appendChild(modelPhotoOverlay);
  document.body.style.overflow = 'hidden';
  modelPhotoOverlay.querySelector('[data-photo-close]').focus();
});
document.addEventListener('keydown', (event) => {
  if (event.key === 'Escape' && modelPhotoOverlay) closeModelPhotoPreview();
});

function tblAppendRows(tbody, cols, rows, href) {
  if (!tbody || !rows || !rows.length) return;
  tbody.insertAdjacentHTML('beforeend', tblRowHtml(cols, rows, href));
}

function tbl(cols, rows, emptyText, emptyIcon, foot, options = {}) {
  if (!rows || !rows.length) {
    return `<div class="tbl-wrap">${emptyIcon
      ? emptyState(emptyIcon, emptyText || 'مفيش بيانات')
      : `<div class="empty">${esc(emptyText || 'مفيش بيانات')}</div>`}</div>`;
  }
  const bodyId = options.tbodyId ? ` id="${esc(options.tbodyId)}"` : '';
  return `<div class="tbl-wrap"><table class="rtable">
    <thead><tr>${cols.map((c) => `<th class="${c.num ? 'th-num' : ''}">${esc(c.label)}</th>`).join('')}</tr></thead>
    <tbody${bodyId}>${tblRowHtml(cols, rows, options.rowHref)}</tbody>
    ${foot && foot.length ? `<tfoot>${foot.map((cells) => `<tr>${cells.map((v, i) =>
      `<td class="${cols[i] && cols[i].num ? 'num' : ''}">${v}</td>`).join('')}</tr>`).join('')}</tfoot>` : ''}
  </table></div>`;
}

/* Stage codes live in the DB; the UI always speaks Arabic. */
let STAGE_NAMES = {};
const stageAr = (code) => (code ? (STAGE_NAMES[code] || code) : '—');

/* أسباب الرفض بتتخزن بالكود زي المراحل. */
let REASON_NAMES = {};
const reasonAr = (code) => (code ? (REASON_NAMES[code] || code) : '—');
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

const RETURN_DISP = {
  rework: 'إعادة تشغيل (بإنتظار إعادة المعالجة)',
  stock: 'إرجاع للمخزن (متاح لإعادة التسليم)',
  scrap: 'إعدام (لا يصلح)',
};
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
  'مياه', 'إيجار', 'صيانة', 'نقل وشحن',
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
  share: '<circle cx="18" cy="5" r="2.5"/><circle cx="6" cy="12" r="2.5"/><circle cx="18" cy="19" r="2.5"/><path d="M8.2 10.8 15.8 6.2M8.2 13.2l7.6 4.6"/>',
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

/* ===== النوافذ المنبثقة =====
   كل شاشة بتبني .mask وتحطه في الصفحة بنفسها. من غير دور النافذة القارئ الصوتي
   مش عارف إن ده حوار منفصل، والتركيز كان يخرج منها لآخر عنصر في الصفحة اللي
   وراها، وبعد القفل يرجع للصفحة نفسها مش للزرار اللي فتحها.
   openMask هي الطريق الوحيد لتركيب النافذة: بتحط الدور والاسم، بتحبس التركيز
   جواها، وبترجّعه لمكانه لما تتقفل. */
let maskSeq = 0;
function openMask(mask) {
  const dialog = mask.querySelector('.modal') || mask;
  const head = dialog.querySelector('.modal-head h2, .modal-head h3, h2, h3');
  if (head) {
    if (!head.id) head.id = `mask-title-${++maskSeq}`;
    dialog.setAttribute('aria-labelledby', head.id);
  } else if (!dialog.hasAttribute('aria-label')) {
    dialog.setAttribute('aria-label', 'نافذة');
  }
  dialog.setAttribute('role', 'dialog');
  dialog.setAttribute('aria-modal', 'true');
  if (!dialog.hasAttribute('tabindex')) dialog.tabIndex = -1;

  const returnTo = document.activeElement;
  document.body.appendChild(mask);

  const items = () => [...dialog.querySelectorAll('a[href],button,input,select,textarea,[tabindex]')]
    .filter((el) => !el.disabled && el.type !== 'hidden' && el.tabIndex >= 0
      && el.getClientRects().length > 0);

  mask.addEventListener('keydown', (e) => {
    if (e.key !== 'Tab') return;
    const list = items();
    if (!list.length) { e.preventDefault(); dialog.focus(); return; }
    const first = list[0];
    const last = list[list.length - 1];
    const outside = !dialog.contains(document.activeElement);
    if (e.shiftKey && (outside || document.activeElement === first)) {
      e.preventDefault(); last.focus();
    } else if (!e.shiftKey && (outside || document.activeElement === last)) {
      e.preventDefault(); first.focus();
    }
  });

  /* القفل بيتم بـmask.remove() من الشاشة نفسها؛ المراقب ده هو اللي بيعرف إنها
     اتقفلت، فالتركيز بيرجع للزرار اللي فتحها بدل ما يضيع على الصفحة. */
  const watch = new MutationObserver((_, obs) => {
    if (document.body.contains(mask)) return;
    obs.disconnect();
    if (returnTo && returnTo.isConnected) returnTo.focus();
  });
  watch.observe(document.body, { childList: true });
}

/* تأكيد قبل العملية: نفس شكل النماذج، بس بحقل واحد اختياري بدل ما نعتمد على
   window.confirm اللي بيطلع إنجليزي وشكله مختلف عن باقي البرنامج.
   بيرجّع true أو false، ولو الحقل required بيرجّع نص السبب عشان يتسجل. */
function confirmDialog({ title, body, confirmLabel = 'تأكيد', danger = true, reason = null }) {
  const fields = [];
  if (reason) fields.push({ key: 'reason', label: reason, type: 'textarea', required: true });
  return new Promise((resolve) => {
    const mask = document.createElement('div');
    mask.className = 'mask';
    mask.innerHTML = `<form class="modal">
      <div class="modal-head">
        <h3>${esc(title)}</h3>
        <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
      </div>
      <p class="hint">${body}</p>
      ${fields.map((f) => `<div class="field">
        <label class="label" for="cd-reason">${esc(f.label)}</label>
        <textarea class="input" id="cd-reason" rows="3" required></textarea>
      </div>`).join('')}
      <div class="acts">
        <button type="submit" class="btn ${danger ? 'btn-danger' : 'btn-primary'}">${esc(confirmLabel)}</button>
        <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
      </div>
    </form>`;
    openMask(mask);
    const close = (v) => { mask.remove(); resolve(v); };
    const form = mask.querySelector('form');
    form.onsubmit = (e) => {
      e.preventDefault();
      const ta = form.querySelector('textarea');
      if (reason && !ta.value.trim()) { ta.focus(); return; }
      close(reason ? ta.value.trim() : true);
    };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(false); });
    mask.onclick = (e) => { if (e.target === mask) close(false); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(false); };
    const first = form.querySelector('textarea') || form.querySelector('button[type=submit]');
    if (first) first.focus();
  });
}

/* النص الحر كان بيترفض: الجدول مربوط بمفتاح خارجي على الكود. الأسباب بتيجي
   مع الميتا، ولو مش متاحة الحقل يختفي بدل قائمة فاضية. */
function reasonField() {
  const opts = Object.entries(REASON_NAMES).map(([value, label]) => ({ value, label }));
  return opts.length ? [{ key: 'reason', label: 'سبب الرفض', type: 'select', options: opts,
    hint: 'لو فيه مرفوض' }] : [];
}

/* نموذج تعديل بسيط: بيرجّع قيم الحقول أو null لو المستخدم قفل.
   الحقول: {key, label, value, type?}
   الحقول اللي عليها required لازم تتكتب. التحقق في المتصفح بيرفض الإرسال
   ويوريك رسالة عربية بدل ما تبعت قيمة فاضية للسرفر وترجع بخطأ مش مفهوم. */
function formDialog(title, fields) {
  return new Promise((resolve) => {
    const mask = document.createElement('div');
    mask.className = 'mask';
    const field = (f) => {
      const dateInput = `<input class="input date-in" id="fd-${esc(f.key)}" name="${esc(f.key)}"
          type="text" inputmode="numeric" autocomplete="off" dir="ltr" maxlength="10"
          placeholder="dd/mm/yyyy" value="${esc(formatDmy(f.value))}" ${f.required ? 'required' : ''}>`;
      /* الاختيار المتعدد مش زي select: القيمة مصفوفة، فبنرجّع كل المعلّم.
         select بيتيح اختيار واحد بس، والصنعة بتحتاج كذا مرحلة. */
      const chips = `<div class="chip-pick" data-chips="${esc(f.key)}">
          ${(f.options || []).map((o) => `<label class="chip chip-pick-item${(Array.isArray(f.value) && f.value.includes(o.value)) ? ' is-on' : ''}">
            <input type="checkbox" class="sr-only" value="${esc(o.value)}"
              ${(Array.isArray(f.value) ? f.value : []).includes(o.value) ? 'checked' : ''}>
            <span>${esc(o.label)}</span></label>`).join('')}
        </div>`;
      return `<div class="field">
        <label class="label" for="fd-${esc(f.key)}">${esc(f.label)}</label>
        ${f.type === 'chips' ? chips : f.type === 'dmy' ? dateInput : f.options ? `<select class="input" id="fd-${esc(f.key)}" name="${esc(f.key)}">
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
    openMask(mask);

    const form = mask.querySelector('form');
    const close = (val) => { mask.remove(); resolve(val); };

    form.onsubmit = (e) => {
      e.preventDefault();
      const out = {};
      for (const f of fields) {
        if (f.type === 'chips') {
          out[f.key] = [...form.querySelectorAll(`[data-chips="${f.key}"] input:checked`)]
            .map((i) => i.value);
          continue;
        }
        const raw = form.elements[f.key].value.trim();
        if (f.type !== 'dmy') { out[f.key] = raw; continue; }
        if (!raw) { out[f.key] = ''; continue; }
        const iso = parseDmy(raw);
        if (!iso) {
          notifyErr(`${f.label}: اكتب التاريخ dd/mm/yyyy — مثال 05/03/2026`);
          form.elements[f.key].focus();
          return;
        }
        out[f.key] = iso;
      }
      close(out);
    };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    /* تمييز الـchip بيتظبط هنا مش بـCSS :has() — WebViews القديمة في
       تليفونات كتير مش بتدعمها، فالchip يبان مش متعلم والمربع تحته متعلم. */
    form.querySelectorAll('.chip-pick input').forEach((cb) => {
      const wrap = cb.closest('.chip-pick-item');
      if (wrap) wrap.classList.toggle('is-on', cb.checked);
      cb.onchange = () => { if (wrap) wrap.classList.toggle('is-on', cb.checked); };
    });
    /* حقل ممكن يربط خانات تانية عند تغييره (نوع الأجر بيخفي المبلغ للقطعة):
       onchange في تعريف الحقل بيتنفذ مرة عند الفتح وبعدين مع كل تغيير. */
    fields.forEach((f) => {
      if (typeof f.onchange !== 'function') return;
      const el = form.elements[f.key];
      if (!el) return;
      el.onchange = () => f.onchange(el, form);
      f.onchange(el, form);
    });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
    /* أول خانة في النافذة ممكن تكون chips وملهاش input بالاسم ده، فبندوّر
       على أول عنصر قابل للتركيز بدل ما نفترض. */
    const first = form.querySelector('input:not(.sr-only), textarea, select');
    if (first && first.focus) first.focus();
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

/* زرار الرجوع (في التليفون والمتصفح) يقفل آخر نافذة مفتوحة الأول قبل ما
   ينقّل الصفحة: كل نافذة بتتلزق في body (أي .mask أو معاينة صورة) بنسجل
   لها إدخال تاريخ بنفس رابط الصفحة الحالي، فلما الرجوع يوصلنا للخلف
   بنقفل النافذة اللي فوق بنفس سكة Escape من غير ما نسيب الشاشة.
   القفل العادي (زرار إلغاء/حفظ) بيرجع خطوة تاريخ واحدة عشان الإدخال
   يتسحب وميبقاش الرجوع الجاي ضغطة فاضية. */
let modalHistoryDepth = 0;
let modalPopsToIgnore = 0;
let modalBackClosings = 0;
const isModalNode = (node) => node.nodeType === 1 && !!node.classList
  && (node.classList.contains('mask') || node.classList.contains('photo-preview-mask'));
function closeTopModalForBack() {
  const masks = [...document.querySelectorAll('.mask,.photo-preview-mask')];
  if (!masks.length) return false;
  const top = masks[masks.length - 1];
  modalBackClosings += 1;
  if (top.classList.contains('photo-preview-mask')) {
    let closed = false;
    try {
      if (typeof closeActivePhotoPreview === 'function') { closeActivePhotoPreview(); closed = true; }
    } catch (e) { /* بنكمّل بمسار Escape التحتي */ }
    if (!closed) {
      document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: false }));
      if (top.isConnected) top.remove();
    }
  } else {
    top.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: false }));
    if (top.isConnected) {
      const cancel = top.querySelector('[data-cancel]');
      if (cancel) cancel.click(); else top.remove();
    }
  }
  return true;
}
window.addEventListener('popstate', () => {
  if (modalPopsToIgnore > 0) { modalPopsToIgnore -= 1; return; }
  if (modalHistoryDepth > 0) closeTopModalForBack();
});
const watchModalsForBack = () => {
  if (!document.body) return;
  new MutationObserver((records) => {
    for (const rec of records) {
      for (const node of rec.addedNodes) {
        if (!isModalNode(node)) continue;
        try {
          history.pushState({ gfsModal: modalHistoryDepth + 1 }, '', location.href);
          modalHistoryDepth += 1;
        } catch (e) { /* بيئة من غير تاريخ متاح: السلوك القديم يفضل شغال */ }
      }
      for (const node of rec.removedNodes) {
        if (!isModalNode(node)) continue;
        if (modalHistoryDepth <= 0) continue;
        modalHistoryDepth -= 1;
        if (modalBackClosings > 0) { modalBackClosings -= 1; continue; }
        modalPopsToIgnore += 1;
        history.back();
      }
    }
  }).observe(document.body, { childList: true });
};
if (document.body) watchModalsForBack();
else document.addEventListener('DOMContentLoaded', watchModalsForBack, { once: true });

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



/* Search inputs keep their focus while typing. Apply the filter only on Enter or blur. */
(() => {
  const isSearch = (el) => el instanceof HTMLInputElement
    && (el.type === 'search' || /(?:Search|Q)$/.test(el.id || ''));
  const commit = (el) => {
    if (!el || !el.dataset.searchDirty) return;
    delete el.dataset.searchDirty;
    const handler = el.oninput;
    if (typeof handler === 'function') handler.call(el, { target: el, currentTarget: el });
  };
  document.addEventListener('input', (event) => {
    if (!isSearch(event.target)) return;
    event.target.dataset.searchDirty = '1';
    /* البحث بيطبّق عند Enter أو الخروج من الخانة (عشان الشاشة ما تتعيدش
       رسمها كل حرف فيضيع التركيز) — فبنقولها صراحة تحت الخانة أول ما يكتب
       بدل ما يظن إن العنصر مش موجود. */
    if (!event.target.dataset.searchHint && event.target.parentElement) {
      event.target.dataset.searchHint = '1';
      const hint = document.createElement('div');
      hint.className = 'hint';
      hint.textContent = 'بيتطبّق البحث لما تدوس Enter أو تخرج من الخانة';
      event.target.after(hint);
    }
    event.stopImmediatePropagation();
  }, true);
  document.addEventListener('keydown', (event) => {
    if (event.key !== 'Enter' || !isSearch(event.target)) return;
    event.preventDefault(); event.stopImmediatePropagation(); commit(event.target);
  }, true);
  document.addEventListener('focusout', (event) => {
    const el = event.target;
    if (!isSearch(el)) return;
    /* الانتقال لحقل إدخال آخر لا يطبّق البحث قبل أن يكمل المستخدم إدخال
       الفلتر التالي. أما النقر على زر/رابط أو مساحة خارجية فيطبّقه بعد
       انتهاء حدث النقر حتى لا يُزال الزر قبل تنفيذ ضغطته. */
    const next = event.relatedTarget;
    if (next && next.matches && next.matches('input,select,textarea,[contenteditable="true"]')) return;
    setTimeout(() => { if (el.isConnected) commit(el); }, 0);
  }, true);
})();

/* معاينة صورة الموديل: نفس السلوك لمعاينة الملف المحلي في إنشاء الأمر
   وللصورة ذات الرابط الموقّع في تفاصيل الأمر. */
let closeActivePhotoPreview = null;

function openPhotoPreview(src, alt, trigger) {
  if (!src) return;
  if (closeActivePhotoPreview) closeActivePhotoPreview();

  const mask = document.createElement('div');
  mask.className = 'photo-preview-mask';
  mask.setAttribute('role', 'dialog');
  mask.setAttribute('aria-modal', 'true');
  mask.setAttribute('aria-label', alt || 'معاينة صورة الموديل');
  mask.tabIndex = -1;

  const closeButton = document.createElement('button');
  closeButton.type = 'button';
  closeButton.className = 'photo-preview-close';
  closeButton.setAttribute('aria-label', 'إغلاق المعاينة');
  closeButton.textContent = '×';

  const image = document.createElement('img');
  image.className = 'photo-preview-image';
  image.alt = alt || 'صورة الموديل';
  image.src = src;

  const previousOverflow = document.body.style.overflow;
  const close = () => {
    document.removeEventListener('keydown', onKeydown);
    mask.remove();
    document.body.style.overflow = previousOverflow;
    if (closeActivePhotoPreview === close) closeActivePhotoPreview = null;
    if (trigger && typeof trigger.focus === 'function' && trigger.isConnected) trigger.focus();
  };
  const onKeydown = (event) => {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    close();
  };

  closeButton.addEventListener('click', close);
  mask.addEventListener('click', (event) => {
    if (event.target === mask) close();
  });
  mask.append(closeButton, image);
  openMask(mask);
  document.body.style.overflow = 'hidden';
  document.addEventListener('keydown', onKeydown);
  closeActivePhotoPreview = close;
  closeButton.focus();
}

document.addEventListener('click', async (event) => {
  const target = event.target && event.target.closest ? event.target : null;
  const trigger = target && target.closest('[data-photo-preview]');
  if (!trigger) return;
  const image = trigger.tagName === 'IMG' ? trigger : trigger.querySelector('img');
  const src = image && (image.currentSrc || image.src);
  if (!src) return;
  event.preventDefault();

  /* رابط الصورة في تفاصيل الأمر مؤقت (5 دقائق)، فنجدد التوقيع عند
     الضغط حتى تعمل المعاينة حتى لو الشاشة مفتوحة من فترة طويلة. */
  const path = trigger.getAttribute('data-photo-path');
  if (path && typeof OB !== 'undefined' && OB
      && typeof OB.signedOrderImageUrl === 'function') {
    try {
      const freshUrl = await OB.signedOrderImageUrl(path);
      if (!freshUrl || !trigger.isConnected) {
        if (typeof notifyErr === 'function') notifyErr('تعذر تحميل صورة الموديل');
        return;
      }
      image.src = freshUrl;
      openPhotoPreview(freshUrl, image.alt || 'صورة الموديل', trigger);
      return;
    } catch (error) {
      if (typeof notifyErr === 'function') notifyErr('تعذر تحميل صورة الموديل');
      return;
    }
  }
  openPhotoPreview(src, image.alt || 'صورة الموديل', trigger);
});