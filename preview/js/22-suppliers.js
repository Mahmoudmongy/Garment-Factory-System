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
          <div class="cust-open" style="display:flex;gap:6px;flex-wrap:wrap;align-items:center">
            ${Number(x.outstanding_balance || 0) > 0
              ? (can('supplier.payment.create')
                ? `<button class="btn btn-ghost btn-sm" data-pay="${esc(x.id)}">سداد</button>`
                : '<span class="hint">—</span>')
              : '<span class="chip chip-done">مسدّد بالكامل</span>'}
            <button class="btn btn-ghost btn-sm" data-statement="${esc(x.id)}">كشف حساب</button>
          </div>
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
  search.oninput = () => { window.__supQ = search.value; pageSuppliers(); };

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
  app.querySelectorAll('[data-statement]').forEach((b) => {
    b.onclick = () => openStatementShare('supplier', b.dataset.statement);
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
        <input class="input date-in" id="spDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(todayIso()))}"></label>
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

    const payForm = mask.querySelector('form');
    let supplierRequestKey = null;
    const resetSupplierKey = () => { supplierRequestKey = null; };
    payForm.addEventListener('input', resetSupplierKey);
    payForm.addEventListener('change', resetSupplierKey);

    payForm.onsubmit = async (e) => {
      e.preventDefault();
      const amount = Number(mask.querySelector('#spAmt').value || 0);
      const account = mask.querySelector('#spAcct').value;
      if (!(amount > 0)) { notifyErr('اكتب مبلغ أكبر من صفر'); return; }
      if (!account) { notifyErr('اختار الحساب اللي هيدفع'); return; }
      const btn = mask.querySelector('button[type=submit]');
      btn.disabled = true;
      supplierRequestKey = supplierRequestKey || newRequestKey('supplier-payment-' + sup.id);
      try {
        await rpc('rpc_pay_supplier', { p: {
          supplier: sup.id, account, amount,
          date: dateVal(mask.querySelector('#spDate'), 'التاريخ'),
          notes: mask.querySelector('#spNotes').value.trim() || null,
          method: 'cash',
        }, p_key: supplierRequestKey });
        supplierRequestKey = null;
        notify('اتسجل السداد');
        close();
        if (onDone) onDone();
        openStatementShare('supplier', sup.id);
      } catch (err) { notifyErr(humanError(err)); btn.disabled = false; }
    };
  }).catch((e) => notifyErr(humanError(e)));
}

/* ============================================================================
