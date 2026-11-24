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
