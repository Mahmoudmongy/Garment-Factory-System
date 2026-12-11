   المستلزمات
   ========================================================================== */
/* مفتاح صرف المستلزمات بيتحفظ لحد ما العملية تنجح: إعادة محاولة بنفس
   الصنف والكمية والأمر والتاريخ بتبعت نفس المفتاح، فالسيرفر يرجّع نفس
   الصرف بدل صرف المخزون مرتين (نفس أسلوب مفتاح مرتبات الشهر). */
const issueRetryKeys = new Map();

async function pageSupplies() {
  loading();
  const supQ = (window.__supQ || '').trim();
  /* جدول المشتريات محمي بـexpense.view، وأمين المخزن والمراجع والمدير
     التشغيلي معندهمش الصلاحية دي. طلبه معاهم كان بيرجّع 42501 ويفشل الشاشة
     كلها عند الرسم، بدل ما قسم المشتريات يختفي بس. */
  const canSeePurchases = can('expense.view');
  const [items, warehouses, moves, customers, purchasesDocs, orders, fabric] = await Promise.all([
    table('items'), table('warehouses'), view('stock_moves'),
    view('customers'), canSeePurchases ? table('purchases') : Promise.resolve([]),
    view('orders'), view('fabric'),
  ]);
  /* The cursor-paged stock read stays separate from the legacy Promise.all
     adapter so the UI/database contract checker can map every old view read. */
  const stockPage = await OB.viewPage('stock', {}, {
    limit: 100, search: { value: supQ, columns: ['name', 'code'] },
  });

  let factoryStock = stockPage.rows.filter((r) => Number(r.quantity) !== 0);
  let stockCursor = stockPage.nextCursor;
  let stockHasMore = stockPage.hasMore;
  let stockBusy = false;
  const factoryStockCols = [
    { label: 'الصنف', render: (r) => `<div>${esc(r.name || r.item_name || '—')}</div>
      ${r.code ? `<div class="hint mono">${esc(r.code)}</div>` : ''}` },
    { label: 'الرصيد', num: true, render: (r) => `${num(r.quantity)}<span class="cur">${esc(r.base_unit || '')}</span>` },
  ];
  const customerStock = fabric.filter((r) => Number(r.quantity) !== 0);
  const itemName = (id) => items.find((i) => i.id === id)?.name || '—';
  const orderCode = (oid) => orders.find((o) => o.id === oid)?.code || '—';
  const purchaseFilter = window.__purchaseDateFilter || (window.__purchaseDateFilter = { from: '', to: '' });
  const purchases = purchasesDocs.filter((purchase) => purchase.status === 'active'
    && (!purchaseFilter.from || String(purchase.purchase_date || '') >= purchaseFilter.from)
    && (!purchaseFilter.to || String(purchase.purchase_date || '') <= purchaseFilter.to))
    .slice().sort((a, b) => String(b.purchase_date).localeCompare(String(a.purchase_date))).slice(0, 20);

  app.innerHTML = `
    ${pageHead('المستلزمات',
      'خيط وزراير وسوست وتغليف وقطع غيار — بتاعة المصنع واللي جاية من العملاء',
      `${can('inventory.item.manage') ? '<a class="btn btn-ghost" href="#supplies-admin">إدارة الأصناف والمخازن</a>' : ''}`)}

    <div class="toolbar">
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        ${gate('inventory.receive', '<button class="btn btn-primary" id="sBuy">شراء مستلزمات</button>')}
        ${gate('production.fabric.receive', '<button class="btn btn-ghost" id="sRecv">استلام مستلزمات من عميل</button>')}
        ${gate('inventory.issue', '<button class="btn btn-ghost" id="sIssue">صرف مستلزمات</button>')}
      </div>
    </div>

    <section class="card">
      <div class="card-head">
        <h2>الرصيد</h2>
        <input class="input input-sm" id="sSearch" type="search"
               placeholder="دوّر على صنف…" value="${esc(window.__supQ || '')}">
      </div>
      <div id="factoryStockTable">
        ${tbl(factoryStockCols, factoryStock, 'مفيش مستلزمات لسه', null, null, { tbodyId: 'factoryStockRows' })}
      </div>
      <div style="display:flex;justify-content:center;margin-top:12px">
        <button class="btn btn-ghost" id="stockMore" ${stockHasMore ? '' : 'hidden'}>تحميل المزيد</button>
      </div>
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

    ${canSeePurchases ? `
    <section class="card">
      <div class="card-head"><h2>المشتريات</h2></div>
      <div class="period-btns" role="group" aria-label="فترة المشتريات">
        ${datePeriodButtons(window.__purchasePeriod || '', false, purchaseFilter.from, purchaseFilter.to)}
        <button class="btn btn-sm btn-ghost" id="purchaseDateClear" type="button">مسح الفترة</button>
      </div>
      <div class="period-dates">
        <label><span class="label">من</span><input class="input date-in" id="purchaseFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(purchaseFilter.from))}"></label>
        <label><span class="label">إلى</span><input class="input date-in" id="purchaseTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(purchaseFilter.to))}"></label>
      </div>
      ${tbl([
      { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
      { label: 'التاريخ', render: (r) => dateAr(r.purchase_date) },
      { label: 'المورد', render: (r) => esc(r.supplier || '—') },
      { label: 'لأمر', render: (r) => {
        if (!r.production_order_id) return '<span class="hint">عام</span>';
        const code = esc(orderCode(r.production_order_id));
        return gate('production.order.view',
          `<a class="link" href="#order/${esc(r.production_order_id)}">${code}</a>`,
          `<span class="mono">${code}</span>`);
      } },
      { label: 'الشحن', num: true, render: (r) => money(r.shipping) },
      { label: 'الحالة', render: (r) => invoiceChip(r.status) },
    ], purchases, 'مفيش مشتريات لسه')}
    </section>` : ''}`;

  const opts = (rows, label, blank) => (blank ? `<option value="">${esc(blank)}</option>` : '')
    + rows.map((r) => `<option value="${esc(r.id)}">${esc(label(r))}</option>`).join('');

  if (canSeePurchases) {
    const applyPurchaseDates = (from, to) => {
      window.__purchaseDateFilter = { from: from || '', to: to || '' };
      window.__purchasePeriod = '';
      pageSupplies();
    };
    onDateRangeFilter('#purchaseFrom', '#purchaseTo', applyPurchaseDates);
    app.querySelectorAll('[data-range-kind]').forEach((button) => {
      button.onclick = () => {
        const kind = button.dataset.rangeKind;
        window.__purchaseOffset = window.__purchasePeriod === kind ? Number(window.__purchaseOffset || 0) + 1 : 0;
        window.__purchasePeriod = kind;
        const [from, to] = datePeriodRange(kind, window.__purchaseOffset);
        window.__purchaseDateFilter = { from, to };
        pageSupplies();
      };
    });
    $('#purchaseDateClear').onclick = () => {
      window.__purchaseDateFilter = { from: '', to: '' };
      window.__purchasePeriod = ''; window.__purchaseOffset = 0;
      pageSupplies();
    };
  }

  const stockMore = $('#stockMore');
  if (stockMore) stockMore.onclick = async () => {
    if (stockBusy || !stockHasMore) return;
    stockBusy = true;
    stockMore.disabled = true;
    stockMore.textContent = 'بيحمّل…';
    try {
      const next = await OB.viewPage('stock', {}, {
        limit: 100, cursor: stockCursor,
        search: { value: supQ, columns: ['name', 'code'] },
      });
      stockCursor = next.nextCursor;
      stockHasMore = next.hasMore;
      const visible = next.rows.filter((r) => Number(r.quantity) !== 0);
      factoryStock.push(...visible);
      const tbody = $('#factoryStockRows');
      if (tbody) tblAppendRows(tbody, factoryStockCols, visible);
      else if (visible.length) {
        $('#factoryStockTable').innerHTML = tbl(factoryStockCols, factoryStock,
          'مفيش مستلزمات لسه', null, null, { tbodyId: 'factoryStockRows' });
      }
      stockMore.hidden = !stockHasMore;
    } catch (error) {
      notifyErr(humanError(error));
    } finally {
      stockBusy = false;
      if ($('#stockMore')) {
        $('#stockMore').disabled = false;
        $('#stockMore').textContent = 'تحميل المزيد';
      }
    }
  };

  const supSearch = $('#sSearch');
  if (supSearch) supSearch.oninput = () => { window.__supQ = supSearch.value; pageSupplies(); };

  /* الأزرار بتتخفي بغير الصلاحية، فالمستمعين بيتعلقوا بس لو الزر موجود. */
  const buyBtn = $('#sBuy');
  if (buyBtn) buyBtn.onclick = () => openPurchaseForm(items, customers, () => pageSupplies());

  const recvBtn = $('#sRecv');
  if (recvBtn) recvBtn.onclick = () => openReceiveForm({ items, warehouses, customers, orders,
    onDone: () => pageSupplies() });

  const issueBtn = $('#sIssue');
  if (issueBtn) issueBtn.onclick = async () => {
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
    const issueDate = todayIso();
    const issueQty = Number(v.quantity || 0);
    const retryId = [v.order, issueDate, v.item, issueQty, v.ownership, v.notes || ''].join('|');
    if (!issueRetryKeys.has(retryId)) issueRetryKeys.set(retryId, newRequestKey('issue-supplies'));
    try {
      await rpc('rpc_issue_supplies', {
        p_order: v.order,
        p_date: issueDate,
        p_lines: [{ item_id: v.item, quantity: issueQty, owner: v.ownership }],
        p_notes: v.notes || null,
        p_key: issueRetryKeys.get(retryId),
      });
      issueRetryKeys.delete(retryId);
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
        <input class="input date-in" id="rcDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(todayISO()))}">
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
    if (!cust) { notifyErr('اختار العميل'); return; }
    if (!lines.length) { notifyErr('ضيف صنف واحد على الأقل بكمية أكبر من صفر'); return; }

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
          <input class="input date-in" id="pbDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(todayIso()))}"></label>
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
        <label class="block"><span class="label">بيان الشحن</span>
          <input class="input" id="pbShipDesc" placeholder="مثال: شحن من المورد"></label>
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

    /* الصنف بيتكتب بالاسم زي «استلام مستلزمات من عميل» — مش لازم يكون
       متعرّف قبل الشراء. الـdatalist بيقترح الموجود، والاسم الجديد بيتعمل
       صنف تلقائيًا جوه rpc_purchase_supplies. Dropdown كان بيجبر المستخدم
       يخرج من الفورم ويعمل الصنف الأول، والنتيجة إن حد بيشتري بضاعة ويحطها
       على أول صنف في القايمة. */
    const itemNames = [...new Set(items.map((i) => (i.name || '').trim()).filter(Boolean))];
    const dl = document.createElement('datalist');
    dl.id = 'pbItemList';
    dl.innerHTML = itemNames.map((n) => `<option value="${esc(n)}">`).join('');
    mask.querySelector('form').appendChild(dl);

    const addLine = () => {
      const row = document.createElement('div');
      row.className = 'pb-line';
      row.innerHTML = `
        <div class="pb-line-grid">
          <div class="col-span-2"><label class="label">الصنف</label>
            <input class="input" data-item list="pbItemList" autocomplete="off"
                   placeholder="اكتب اسم الصنف"></div>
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
      name: r.querySelector('[data-item]').value.trim(),
      quantity: Number(r.querySelector('[data-qty]').value || 0),
      unit_cost: Number(r.querySelector('[data-cost]').value || 0),
    })).filter((l) => l.name && l.quantity > 0);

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

    /* مفتاح منع التكرار: ثابت عند إعادة المحاولة بنفس المدخلات، وبيتجدّد
       عند أي تغيير فيها — من غيره إعادة المحاولة بعد قطع النت بتسجّل
       المشتريات ونفقة الخزنة والمخزون مرتين. */
    const purchaseForm = mask.querySelector('form');
    let purchaseRequestKey = null;
    const resetPurchaseKey = () => { purchaseRequestKey = null; };
    purchaseForm.addEventListener('input', resetPurchaseKey);
    purchaseForm.addEventListener('change', resetPurchaseKey);

    purchaseForm.onsubmit = async (e) => {
      e.preventDefault();
      const acct = mask.querySelector('#pbAcct').value;
      const lines = readLines();
      if (!acct) { notifyErr('اختار الحساب اللي هيدفع'); return; }
      if (!lines.length) { notifyErr('ضيف صنف واحد على الأقل بكمية أكبر من صفر'); return; }
      const shipping = Number(mask.querySelector('#pbShip').value || 0);
      const shippingDesc = mask.querySelector('#pbShipDesc').value.trim();
      if (shipping > 0 && shippingDesc.length < 3) {
        notifyErr('اكتب بيان الشحن (٣ حروف على الأقل) — الشحن أكبر من صفر');
        mask.querySelector('#pbShipDesc').focus();
        return;
      }

      const btn = mask.querySelector('button[type=submit]');
      btn.disabled = true;
      try {
        const supplierId = mask.querySelector('#pbSupplier').value || null;
        const supplierName = supplierId
          ? (mask.querySelector('#pbSupplier').selectedOptions[0] || {}).textContent
          : null;
        purchaseRequestKey = purchaseRequestKey || newRequestKey('purchase');
        await rpc('rpc_create_purchase', {
          p_account: acct,
          p_lines: lines,
          p_supplier: supplierName,
          p_supplier_id: supplierId,
          p_paid_now: supplierId ? Number(mask.querySelector('#pbPaidNow').value || 0) : null,
          p_order: mask.querySelector('#pbOrder').value || null,
          p_shipping: shipping,
          p_shipping_description: shippingDesc || null,
          p_date: dateVal(mask.querySelector('#pbDate'), 'التاريخ'),
          p_notes: mask.querySelector('#pbNotes').value.trim() || null,
          p_key: purchaseRequestKey,
        });
        purchaseRequestKey = null;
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
    if (!name) { notifyErr('اكتب اسم الصنف'); return; }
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
    if (!name) { notifyErr('اكتب اسم المخزن'); return; }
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
  /* Transfers move factory-owned stock only; customer-fabric stock has its own receipt/return cycle. */
  const transferWarehouses = warehouses.filter((w) =>
    ['factory_consumables', 'finished_goods'].includes(w.kind));
  $('#trFrom').innerHTML = optList(transferWarehouses, (w) => w.name);
  $('#trTo').innerHTML = optList(transferWarehouses, (w) => w.name);
  if (transferWarehouses.length > 1) $('#trTo').selectedIndex = 1;

  let transferKey = null;
  const resetTransferKey = () => { transferKey = null; };
  ['#trItem', '#trFrom', '#trTo'].forEach((selector) =>
    $(selector).addEventListener('change', resetTransferKey));
  $('#trQty').addEventListener('input', resetTransferKey);

  $('#trGo').onclick = async () => {
    const button = $('#trGo');
    if (button.disabled) return;
    const qty = Number($('#trQty').value || 0);
    const from = $('#trFrom').value;
    const to = $('#trTo').value;
    if (!qty || qty <= 0) { notifyErr('اكتب كمية صحيحة'); return; }
    if (from === to) { notifyErr('اختار مخزنين مختلفين'); return; }
    if (!transferKey) {
      transferKey = 'wh-transfer-' + (crypto.randomUUID
        ? crypto.randomUUID() : Date.now() + '-' + Math.random().toString(36).slice(2));
    }
    button.disabled = true;
    try {
      /* One call moves both sides atomically; the server checks source balance and replays retries. */
      await rpc('rpc_move_stock', {
        p_item: $('#trItem').value, p_from: from, p_to: to,
        p_quantity: qty, p_date: todayIso(),
        p_key: transferKey,
      });
      transferKey = null;
      pageSuppliesAdmin();
    } catch (e) { notifyErr(humanError(e)); }
    finally { if (button.isConnected) button.disabled = false; }
  };
}

/* ============================================================================
