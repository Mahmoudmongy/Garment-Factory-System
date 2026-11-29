   العملاء + فاتورة PDF
   ========================================================================== */
async function pageCustomers() {
  loading();
  const q = (window.__custQ || '').trim();
  const page = await OB.viewPage('customers', {}, {
    limit: 100, search: { value: q, columns: ['name', 'code', 'phone'] },
  });
  let rows = page.rows.slice();
  let cursor = page.nextCursor;
  let hasMore = page.hasMore;
  let busy = false;

  const cardHtml = (list) => list.map((c) => `
    <div class="cust-row">
      <a class="btn btn-ghost btn-sm cust-open" href="#customer/${esc(c.id)}">فتح الحساب</a>
      <div class="cust-money">
        <div><span class="cust-lbl">إجمالي المستحقات</span><b>${money(c.invoiced_total || 0)}</b></div>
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
    </div>`).join('');

  app.innerHTML = `
    ${pageHead('العملاء', `عرض ${num(rows.length)} عميل`,
      gate('customer.create',
        `<button class="btn btn-primary" id="newCust">${btnIcon('plus', 'عميل جديد')}</button>`))}
    <section class="card">
      <div class="card-head">
        <h2>كل العملاء</h2>
        <input class="input card-search" id="custSearch" type="search"
               placeholder="بالاسم أو الكود أو التليفون"
               value="${esc(q)}" autocomplete="off">
      </div>
      <div class="cust-list" id="custRows">${rows.length ? cardHtml(rows) : `<div class="empty">${q ? 'مفيش عميل بالاسم ده' : 'مفيش عملاء لسه'}</div>`}</div>
      <div style="display:flex;justify-content:center;margin-top:12px">
        <button class="btn btn-ghost" id="custMore" ${hasMore ? '' : 'hidden'}>تحميل المزيد</button>
      </div>
    </section>`;

  const loadMore = async () => {
    if (busy || !hasMore) return;
    busy = true;
    const button = $('#custMore');
    button.disabled = true;
    button.textContent = 'بيحمّل…';
    try {
      const next = await OB.viewPage('customers', {}, {
        limit: 100, cursor, search: { value: q, columns: ['name', 'code', 'phone'] },
      });
      rows.push(...next.rows);
      cursor = next.nextCursor;
      hasMore = next.hasMore;
      const box = $('#custRows');
      if (box.querySelector('.empty')) box.innerHTML = '';
      box.insertAdjacentHTML('beforeend', cardHtml(next.rows));
      button.hidden = !hasMore;
    } catch (error) {
      notifyErr(humanError(error));
    } finally {
      busy = false;
      if ($('#custMore')) {
        $('#custMore').disabled = false;
        $('#custMore').textContent = 'تحميل المزيد';
      }
    }
  };
  $('#custMore').onclick = loadMore;

  const search = $('#custSearch');
  search.oninput = () => {
    window.__custQ = search.value;
    clearTimeout(window.__custSearchTimer);
    window.__custSearchTimer = setTimeout(() => pageCustomers(), 250);
  };

  const newCust = $('#newCust');
  if (newCust) newCust.onclick = async () => {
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
