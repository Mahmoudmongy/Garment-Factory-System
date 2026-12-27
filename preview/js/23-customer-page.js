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
    notes, acctRows, deliveries] = await Promise.all([
    view('customers'), view('orders'), view('fabric'), view('accounts'),
    view('invoice_status'), view('invoices', { customer_id: id }),
    view('payments', { customer_id: id }), table('payment_allocations'),
    table('credit_notes', { customer_id: id }), table('financial_accounts'),
    view('customer_deliveries', { customer_id: id }),
  ]);

  const c = customers.find((x) => x.id === id);
  if (!c) { app.innerHTML = '<div class="err">العميل مش موجود</div>'; return; }

  const myOrders = orders.filter((o) => o.customer_id === id);
  const myFabric = fabric.filter((f) => f.customer_id === id);
  const myDeliveries = deliveries.filter((d) => d.customer_id === id);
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
  const deliveredTotal = sum(myDeliveries, (d) => d.amount);
  /* الفواتير القديمة غير المرتبطة بتسليمات تظل ضمن الرصيد؛ فاتورة التسليم
     الجديدة مجرد مستند يثبت المديونية ولا يضيفها مرة ثانية. */
  const legacyInvoiceTotal = sum(openInv.filter((i) => !i.has_delivery_lines), (i) => i.amount);
  const receivableTotal = deliveredTotal + legacyInvoiceTotal;
  const paidTotal = sum(openPay, (p) => p.amount);
  const allocTotal = sum(openAllocs, (a) => a.amount);
  const creditedTotal = sum(openNotes, (n) => n.amount);
  const unallocated = paidTotal - allocTotal;
  const outstanding = receivableTotal - paidTotal - creditedTotal;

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
        <button class="btn btn-ghost" id="custStatementShare">${btnIcon('share', 'كشف الحساب واتساب')}</button>
        <button class="btn btn-ghost" id="editCust">${btnIcon('pencil', 'تعديل')}</button>
        ${c.is_active ? '<button class="btn btn-ghost" id="toggleCust">إيقاف</button>'
    : '<button class="btn btn-ghost" id="toggleCust">تشغيل</button>'}
      </div>
    </div>
    <div id="custEditBox"></div>

    <div class="grid g4" style="margin:14px 0">
      <a class="kpi kpi-link" href="#customer/${esc(id)}/statement"><div class="lbl">المتبقي على العميل</div>
        <div class="val" style="color:${outstanding > 0 ? 'var(--bad)' : 'var(--good)'}">${money(outstanding)}</div><span class="kpi-link-hint">اضغط للتفاصيل</span></a>
    </div>

    <div class="tabs" role="tablist">
      ${CUST_TABS.map(([k, label]) => `<a role="tab" class="tab${k === active ? ' on' : ''}"
        aria-selected="${k === active}" href="#customer/${esc(id)}/${k}">${esc(label)}</a>`).join('')}
    </div>

    <div id="tabBody">${customerTab(active, {
    id, c, myOrders, myFabric, myDeliveries, myInv, myPay, myNotes, myAllocs, invById, payById,
    acctRows, accounts, invStatus, canInv, canPay, canCn,
  })}</div>`;

  wireCustomerTab(active, {
    id, c, myOrders, myDeliveries, myInv, myPay, myNotes, myAllocs, invById, payById, acctRows,
    invStatus,
  });
}

/* التابات الخمسة. كل تاب بيقرأ من نفس المستندات، فمفيش نسختين من الحقيقة. */
function customerTab(active, ctx) {
  const { myOrders, myFabric, myDeliveries, myInv, myPay, myNotes, myAllocs, invById, payById,
    acctRows, accounts, invStatus, canInv, canPay, canCn } = ctx;
  const customerFilters = window.__customerDateFilters || (window.__customerDateFilters = {});
  const dateState = customerFilters[active] || (customerFilters[active] = { from: '', to: '', period: '', offset: 0 });
  const dateControls = () => `
    <div class="period-btns" role="group" aria-label="فترة المستندات">
      ${datePeriodButtons(dateState.period || '', false, dateState.from, dateState.to)}
      <button class="btn btn-sm btn-ghost" id="customerDateClear" type="button">مسح الفترة</button>
    </div>
    <div class="period-dates">
      <label><span class="label">من</span><input class="input date-in" id="customerDateFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateState.from))}"></label>
      <label><span class="label">إلى</span><input class="input date-in" id="customerDateTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateState.to))}"></label>
    </div>`;
  const withinCustomerPeriod = (rows, key) => rows.filter((row) => inRange(row[key], dateState.from, dateState.to));

  if (active === 'orders') {
    const orderRows = withinCustomerPeriod(myOrders.filter((order) => order.status !== 'cancelled'), 'order_date').slice().sort((a, b) => String(b.order_date || b.created_at || '').localeCompare(String(a.order_date || a.created_at || '')));
    return `
      <h2>أوامر الإنتاج</h2>
      ${dateControls()}
      ${tbl([
    { label: 'الكود', render: (r) => `<a class="link" href="#order/${r.id}">${esc(r.code)}</a>` },
    { label: 'الموديل', key: 'model_name' },
    { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
    { label: 'سعر القطعة', num: true, render: (r) => money(r.piece_price) },
    { label: 'الإجمالي', num: true, render: (r) => money(Number(r.quantity) * Number(r.piece_price)) },
    { label: 'الحالة', render: (r) => chip(r.status) },
  ], orderRows, 'مفيش أوامر')}
      <h2>قماش العميل</h2>
      ${tbl([
    { label: 'اللون', key: 'colour' },
    { label: 'الرصيد', num: true, render: (r) => num(r.balance) + ' متر' },
  ], myFabric, 'مفيش قماش')}`;
  }

  if (active === 'invoices') {
    const rows = withinCustomerPeriod(myInv.filter((invoice) => invoice.status === 'active'), 'invoice_date').slice().sort((a, b) => String(b.invoice_date).localeCompare(String(a.invoice_date)));
    const st = Object.fromEntries((invStatus || []).map((r) => [r.id, r]));
    return `
      ${canInv ? `<div class="card">
        <h2 style="margin-top:0">فاتورة جديدة</h2>
        <div class="grid g3">
          <div><label class="label" for="invDate">التاريخ</label>
            <input class="input date-in" id="invDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(todayIso()))}"></div>
          <div><label class="label">إجمالي الفاتورة</label>
            <div class="input" id="invAmountPreview" aria-live="polite">0.00 ج.م</div></div>
          <div><label class="label" for="invDesc">البيان</label>
            <input class="input" id="invDesc" placeholder="بيان الفاتورة (اختياري)"></div>
        </div>
        <div class="field" style="margin-top:10px">
          <label class="label" for="invDeliveries">أذون التسليم غير المفوترة</label>
          <select class="input" id="invDeliveries" multiple size="${Math.min(6, Math.max(2, myDeliveries.filter((d) => Number(d.available_quantity) > 0).length))}">
            ${myDeliveries.filter((d) => Number(d.available_quantity) > 0).map((d) =>
    `<option value="${esc(d.id)}" data-amount="${esc(d.available_amount)}">${esc(d.code)} — ${esc(d.order_code)} — ${num(d.available_quantity)} قطعة — ${money(d.available_amount)}</option>`).join('')}
          </select>
          <div class="hint">اختار إذنًا أو أكثر. قيمة الفاتورة تُحسب تلقائيًا من القطع المسلّمة وسعرها المثبت، ولا يمكن تعديلها يدويًا.</div>
        </div>
        <p class="hint">الفاتورة تثبت قيمة التسليمات فقط ولا تضيف مديونية جديدة. الدفعات السابقة غير المخصصة ستُخصم تلقائيًا عند إصدارها، وسيظهر المدفوع والمتبقي في الفاتورة.</p>
        <div style="margin-top:12px"><button class="btn btn-primary" id="invSave">إصدار الفاتورة</button></div>
      </div>` : ''}
      <h2>الفواتير</h2>
      ${dateControls()}
      ${tbl([
    { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
    { label: 'التاريخ', render: (r) => dateAr(r.invoice_date) },
    { label: 'البيان', render: (r) => esc(r.description || '—'), wrap: true },
    { label: 'إجمالي الفاتورة', num: true, render: (r) => money(r.amount) },
    { label: 'دفعات العميل', num: true, render: (r) => money((st[r.id] || {}).paid_amount) },
    { label: 'المتبقي', num: true, render: (r) => money((st[r.id] || {}).remaining_amount) },
    { label: 'الحالة', render: (r) => invoiceChip(r.status) },
    { label: '', render: (r) => `<div class="row-gap">
      <button class="btn btn-ghost btn-sm" data-print-inv="${esc(r.id)}">طباعة</button>
      ${r.status === 'active' && can('customer.invoice.void')
    ? `<button class="btn btn-ghost btn-sm" data-void-inv="${esc(r.id)}">إلغاء</button>` : ''}
    </div>` },
  ], rows, 'مفيش فواتير')}`;
  }

  if (active === 'payments') {
    const rows = withinCustomerPeriod(myPay.filter((payment) => payment.status === 'active'), 'payment_date').slice().sort((a, b) => String(b.payment_date).localeCompare(String(a.payment_date)));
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
            <input class="input date-in" id="payDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(todayIso()))}"></div>
          <div><label class="label" for="payReceipt">رقم الإيصال (اختياري)</label>
            <input class="input" id="payReceipt" dir="ltr"></div>
          <div><label class="label" for="payNotes">ملاحظات</label>
            <input class="input" id="payNotes"></div>
          <div><label class="label" for="payInv">تخصيص على فاتورة</label>
            <select class="input" id="payInv">
              <option value="">من غير تخصيص</option>
              ${openInv.map((i) => `<option value="${esc(i.id)}">${esc(i.code)} — ${money(i.amount)}</option>`).join('')}
            </select>
            <div class="hint">سيّبها فاضية، والدفعة هتتوزع تلقائيًا على أقدم فاتورة مفتوحة؛ والزيادة تفضل سلفة غير مخصصة.</div></div>
        </div>
        <div style="margin-top:12px"><button class="btn btn-primary" id="paySave">تسجيل الدفعة</button></div>
      </div>` : ''}
      <h2>الدفعات</h2>
      ${dateControls()}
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
    const rows = withinCustomerPeriod(myNotes.filter((note) => note.status === 'active'), 'note_date').slice().sort((a, b) => String(b.note_date).localeCompare(String(a.note_date)));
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
            <input class="input date-in" id="cnDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(todayIso()))}"></div>
          <div style="grid-column:span 3"><label class="label" for="cnReason">السبب</label>
            <input class="input" id="cnReason" placeholder="مثلاً: خصم على 20 قطعة"></div>
          <p class="hint" style="grid-column:span 3">إشعار المرتجع يُعتمد من شاشة أمر التشغيل.</p>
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
  myDeliveries.forEach((d) => {
    events.push({ d: d.delivery_date, t: 'تسليم', ref: d.code,
      desc: `أمر ${d.order_code} — ${d.model_name || ''} — ${num(d.delivered_quantity)} قطعة`,
      debit: Number(d.amount), credit: 0, seq: 1 });
  });
  /* المستندات القديمة التي لا ترتبط بتسليمات فقط هي التي تنشئ رصيدًا مستقلًا. */
  myInv.forEach((i) => {
    if (i.status !== 'active' || i.has_delivery_lines) return;
    events.push({ d: i.invoice_date, t: 'فاتورة قديمة', ref: i.code, desc: i.description,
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
  // احسب الرصيد تراكميًا من الأقدم للأحدث، ثم اعرض السطور بالأحدث أولًا.
  events.sort((a, b) => String(a.d).localeCompare(String(b.d)) || a.seq - b.seq);
  let run = 0;
  const stmt = events.map((e) => {
    run += e.debit - e.credit;
    return { ...e, balance: run };
  });
  const shownStatement = withinCustomerPeriod(stmt, 'd').reverse();

  return `
    <h2>كشف حساب</h2>
    ${dateControls()}
    <p class="hint" style="margin:-6px 0 10px">مدين = قيمة التسليم أو المديونية، دائن = الدفعات والإشعارات الدائنة، والرصيد هو المتبقي بعد كل حركة.</p>
    ${tbl([
    { label: 'التاريخ', render: (r) => dateAr(r.d) },
    { label: 'النوع', render: (r) => `<span class="chip chip-open">${esc(r.t)}</span>` },
    { label: 'المستند', render: (r) => `<span class="mono">${esc(r.ref)}</span>` },
    { label: 'البيان', render: (r) => esc(r.desc || '—'), wrap: true },
    { label: 'مدين', num: true, render: (r) => (r.debit ? money(r.debit) : '—') },
    { label: 'دائن', num: true, render: (r) => (r.credit ? money(r.credit) : '—') },
    { label: 'الرصيد', num: true, render: (r) => money(r.balance) },
  ], shownStatement, 'مفيش حركات')}`;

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
  const { id, c, myInv, acctRows, invStatus } = ctx;
  const shareBtn = $('#custStatementShare');
  if (shareBtn) shareBtn.onclick = () => openStatementShare('customer', id);
  if (['statement', 'invoices', 'payments', 'credits', 'orders'].includes(active)) {
    const state = (window.__customerDateFilters || {})[active];
    const apply = (from, to) => {
      state.from = from || ''; state.to = to || ''; state.period = '';
      pageCustomer(id, active);
    };
    onDateRangeFilter('#customerDateFrom', '#customerDateTo', apply);
    app.querySelectorAll('[data-range-kind]').forEach((button) => {
      button.onclick = () => {
        const kind = button.dataset.rangeKind;
        state.offset = state.period === kind ? Number(state.offset || 0) + 1 : 0;
        state.period = kind;
        [state.from, state.to] = datePeriodRange(kind, state.offset);
        pageCustomer(id, active);
      };
    });
    const clear = $('#customerDateClear');
    if (clear) clear.onclick = () => {
      state.from = ''; state.to = ''; state.period = ''; state.offset = 0;
      pageCustomer(id, active);
    };
  }

  const editBtn = $('#editCust');
  if (editBtn) {
    editBtn.onclick = () => {
      $('#custEditBox').innerHTML = `
        <div class="card">
          <h2 style="margin-top:0">تعديل بيانات العميل</h2>
          <div class="grid g4">
            <div><label class="label">الاسم</label>
              <input id="ceName" class="input" value="${esc(c.name)}"></div>
            <div><label class="label">حرف التشغيل (كود الشنط)</label>
              <input id="ceLetter" class="input mono" dir="ltr" maxlength="2"
                     style="text-transform:uppercase"
                     value="${esc(c.operating_letter || '')}"></div>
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
        if (!name) { notifyErr('اكتب اسم العميل'); return; }
        try {
          const letter = ($('#ceLetter').value || '').trim().toUpperCase();
          await rpc('rpc_update_customer', {
            p_id: c.id, p_name: name,
            /* بس لو اتغيّر — الفاضي هيلقط حرف جديد كل حفظ. */
            ...(letter === (c.operating_letter || '') ? {} : { p_letter: letter }),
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

  const invDeliveries = $('#invDeliveries');
  const invPreview = $('#invAmountPreview');
  const updateInvoiceTotal = () => {
    if (!invDeliveries || !invPreview) return;
    const total = [...invDeliveries.selectedOptions]
      .reduce((sum, option) => sum + Number(option.dataset.amount || 0), 0);
    invPreview.textContent = money(total);
  };
  if (invDeliveries) invDeliveries.onchange = updateInvoiceTotal;
  updateInvoiceTotal();

  const invSave = $('#invSave');
  let invoiceRequestKey = null;
  if (invSave) {
    invSave.onclick = async () => {
      const picked = [...(invDeliveries?.selectedOptions || [])].map((o) => o.value);
      if (!picked.length) { notifyErr('اختار إذن تسليم واحدًا على الأقل'); return; }
      invSave.disabled = true;
      invoiceRequestKey = invoiceRequestKey || ('delivery-invoice-' + id + '-' +
        (crypto.randomUUID ? crypto.randomUUID() : Date.now()));
      try {
        await rpc('rpc_create_delivery_invoice', {
          p_customer: id,
          p_deliveries: picked,
          p_description: $('#invDesc').value.trim() || null,
          p_date: dateVal($('#invDate'), 'التاريخ'),
          p_key: invoiceRequestKey,
        });
        invoiceRequestKey = null;
        notify('اتصدرت الفاتورة وتم خصم الدفعات السابقة المتاحة');
        pageCustomer(id, 'invoices');
      } catch (e) { notifyErr(humanError(e)); invSave.disabled = false; }
    };
  }

  /* مفتاح منع التكرار لكل نموذج مالي: ثابت عند إعادة المحاولة بعد قطع
     النت، وبيتجدّد بس لما المدخلات تتغيّر أو العملية تنجح — نفس نمط
     نموذج الفاتورة فوق ونمط شاشة الخزنة. */
  let paymentRequestKey = null;
  let creditRequestKey = null;
  const bindKeyReset = (selector, reset) => {
    const el = $(selector);
    if (!el) return;
    el.addEventListener('input', reset);
    el.addEventListener('change', reset);
  };
  ['#payAmount', '#payAcct', '#payDate', '#payReceipt', '#payNotes', '#payInv']
    .forEach((s) => bindKeyReset(s, () => { paymentRequestKey = null; }));
  ['#cnAmount', '#cnReason', '#cnInv', '#cnDate']
    .forEach((s) => bindKeyReset(s, () => { creditRequestKey = null; }));

  const paySave = $('#paySave');
  if (paySave) {
    paySave.onclick = async () => {
      const acct = $('#payAcct').value;
      const amount = Number($('#payAmount').value || 0);
      if (!acct) { notifyErr('اختار الخزنة'); return; }
      if (!(amount > 0)) { notifyErr('المبلغ لازم يكون أكبر من صفر'); return; }
      paySave.disabled = true;
      paymentRequestKey = paymentRequestKey || newRequestKey('customer-payment-' + id);
      try {
        await rpc('rpc_record_payment', {
          p_customer: id, p_account: acct, p_amount: amount,
          p_date: dateVal($('#payDate'), 'التاريخ'),
          p_receipt_no: $('#payReceipt').value.trim() || null,
          p_notes: $('#payNotes').value.trim() || null,
          p_invoice: $('#payInv').value || null,
          p_key: paymentRequestKey,
        });
        paymentRequestKey = null;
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
      if (!(amount > 0)) { notifyErr('المبلغ لازم يكون أكبر من صفر'); return; }
      if (!reason) { notifyErr('السبب مطلوب'); return; }
      cnSave.disabled = true;
      creditRequestKey = creditRequestKey || newRequestKey('credit-note-' + id);
      try {
        await rpc('rpc_create_credit_note', {
          p_customer: id, p_amount: amount, p_reason: reason,
          p_invoice: $('#cnInv').value || null,
          p_date: dateVal($('#cnDate'), 'التاريخ'),
          p_key: creditRequestKey,
        });
        creditRequestKey = null;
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

  app.querySelectorAll('[data-print-inv]').forEach((b) => {
    b.onclick = () => {
      const inv = myInv.find((i) => i.id === b.dataset.printInv);
      if (!inv) return;
      printInvoice(inv, c, (invStatus || []).find((r) => r.id === inv.id));
    };
  });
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

function printInvoice(invoice, customer, status) {
  const st = status || {};
  const total = Number(invoice.amount || 0);
  const paid = Number(st.paid_amount || 0);
  const credited = Number(st.credited_amount || 0);
  const remaining = Number(st.remaining_amount != null ? st.remaining_amount : total - paid - credited);

  /* الفاتورة مستند مالي: المبلغ والمسدّد والمتبقي هم أصل المستند.
     بند «البيان» يوضّح مصدر المبلغ بدل سرد أوامر ممكن ما تطابقش الرقم. */
  printDoc(`فاتورة ${invoice.code}`, `
    ${docHeader('فاتورة', invoice.code)}
    <div class="party">
      <div><b>العميل</b>${esc(customer.name)}</div>
      <div><b>كود العميل</b>${esc(customer.code)}</div>
      <div><b>التليفون</b><span dir="ltr">${esc(customer.phone || '—')}</span></div>
      <div><b>تاريخ الفاتورة</b>${dateAr(invoice.invoice_date)}</div>
      ${invoice.order_code ? `<div><b>أمر التشغيل</b>${esc(invoice.order_code)}</div>` : ''}
      <div><b>الحالة</b>${invoice.status === 'void' ? 'ملغية' : 'سارية'}</div>
    </div>
    ${invoice.description ? `<p class="doc-meta">البيان: ${esc(invoice.description)}</p>` : ''}
    ${invoice.status === 'void' && invoice.void_reason
    ? `<p class="doc-meta">سبب الإلغاء: ${esc(invoice.void_reason)}</p>` : ''}
    <table class="totals">
      <tr><td>إجمالي الفاتورة</td><td>${money(total)}</td></tr>
      <tr><td>المدفوع</td><td>${money(paid)}</td></tr>
      ${credited ? `<tr><td>إشعارات دائنة</td><td>${money(credited)}</td></tr>` : ''}
      <tr class="grand"><td>المتبقي</td><td>${money(remaining)}</td></tr>
    </table>
    ${invoice.has_delivery_lines
    ? '<p class="doc-meta">الفاتورة صادرة على تسليمات — تفاصيل القطع في إذون التسليم المرفقة.</p>'
    : ''}
    <div class="sign"><div>توقيع العميل</div><div>توقيع المصنع</div></div>
    <div class="foot">${esc(brandApp())} — ${dateAr(new Date().toISOString())}</div>`);
}

/* ============================================================================
