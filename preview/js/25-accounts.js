/* ============================================================================
   الخزنة والبنوك — كل حركة مستندية تمر من دفترها الفرعي حتى لا تتكرر
   ========================================================================= */
async function pageAccounts() {
  loading();
  const accounts = await view('accounts');
  const sel = window.__acctSel || (accounts[0] && accounts[0].id) || '';
  const cashDateFilter = window.__cashDateFilter || (window.__cashDateFilter = { from: '', to: '' });
  const cur = accounts.find((a) => a.id === sel) || accounts[0];
  const firstPage = cur
    ? await OB.viewPage('cash', { account_id: sel }, { limit: 100, dateRange: cashDateFilter })
    : { rows: [], nextCursor: null, hasMore: false };
  const mine = firstPage.rows.slice();
  let cursor = firstPage.nextCursor;
  let hasMore = firstPage.hasMore;
  let loadingMore = false;

  const cashCols = [
    { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
    { label: 'البيان', render: (r) => esc(r.description || txnCategoryAr(r.category)) },
    { label: 'نوع الحركة', render: (r) => {
      const labels = {
        customer_payment: 'تحصيل عميل', supplier_payment: 'سداد مورد',
        worker_payment: 'دفعة أجر / سلفة', expense: 'مصروف',
        purchase: 'مشتريات', transfer: 'تحويل', manual: 'يدوي',
        opening: 'رصيد افتتاحي', reversal: 'عكس حركة',
      };
      return esc(labels[r.source_type] || txnCategoryAr(r.category) || 'حركة مالية');
    } },
    { label: 'المبلغ', num: true, render: (r) =>
      `<span style="color:${Number(r.amount) < 0 ? 'var(--bad)' : 'var(--good)'}">${money(r.amount)}</span>` },
    { label: '', render: (r) => (r.reverses_id ? '<span class="chip chip-idle">عكس</span>'
      : r.source_type === 'manual' && !r.source_id
        ? `<button class="btn btn-sm btn-ghost" data-rev="${esc(r.id)}">عكس</button>`
        : '<span class="chip chip-idle">مرتبط بمستند</span>') },
  ];

  app.innerHTML = `
    ${pageHead('الخزنة والبنوك', '',
      `<button class="btn btn-primary" id="aNew">${btnIcon('plus', 'حساب جديد')}</button>`)}
    <div class="acct-grid">
      ${accounts.map((a) => `<button type="button" class="acct-card${a.id === sel ? ' on' : ''}"
        data-acct="${esc(a.id)}">
        <div class="acct-top">
          <span class="acct-name">${esc(a.name)}</span>
          <span class="chip">${(a.kind || a.account_type) === 'bank' ? 'بنك' : (a.kind || a.account_type) === 'wallet' ? 'محفظة إلكترونية' : (a.kind || a.account_type) === 'other' ? 'أخرى' : 'كاش'}</span>
        </div>
        <div class="acct-val">${money(a.balance)}</div>
      </button>`).join('') || '<div class="empty">مفيش حسابات لسه</div>'}
    </div>

    ${cur ? `
    <section class="card">
      <div class="card-head"><h2>تسجيل حركة — ${esc(cur.name)}</h2></div>
      <p class="hint">تحصيل العميل وسداد المورد وصرف الأجر الأساسي بيتم من شاشاتهم المخصصة — النموذج ده للحركات اليدوية والحالات الخاصة بس.</p>
      <form class="acct-form" id="tForm">
        <div class="span-all">
          <label class="label" for="tType">نوع الحركة</label>
          <select id="tType" class="input">
            <option value="manual_in">إيداع يدوي</option>
            <option value="manual_out">صرف يدوي</option>
            <option value="customer_receipt">تحصيل دفعة من عميل</option>
            <option value="supplier_payment">سداد دفعة لمورد</option>
            <option value="worker_advance">سلفة لموظف</option>
            <option value="worker_wage">صرف دفعة من الأجر</option>
          </select>
        </div>
        <div id="tPartyBox" class="span-all" hidden></div>
        <div id="tInvoiceBox" class="span-all" hidden></div>
        <div><label class="label" for="tAmt">المبلغ</label>
          <input id="tAmt" class="input" type="number" step="0.01" min="0.01" required></div>
        <div><label class="label" for="tDate">التاريخ</label>
          <input id="tDate" class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(todayISO()))}"></div>
        <div class="span-all"><label class="label" for="tDesc">ملاحظات / البيان</label>
          <input id="tDesc" class="input" maxlength="200" placeholder="اختياري"></div>
        <div class="span-all"><p class="hint" id="tHint">الحركة اليدوية تسجل في دفتر الخزنة فقط.</p></div>
        <div class="span-all"><button type="submit" class="btn btn-primary" id="tSave">تسجيل الحركة</button></div>
      </form>
    </section>

    <section class="card">
      <div class="card-head"><h2>حركات ${esc(cur.name)}</h2></div>
      <div class="period-btns" role="group" aria-label="فترة حركات الحساب">
        ${datePeriodButtons(window.__cashPeriod || '', false, cashDateFilter.from, cashDateFilter.to)}
        <button class="btn btn-sm btn-ghost" id="cashDateClear" type="button">مسح الفترة</button>
      </div>
      <div class="period-dates">
        <label><span class="label">من</span><input class="input date-in" id="cashFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(cashDateFilter.from))}"></label>
        <label><span class="label">إلى</span><input class="input date-in" id="cashTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(cashDateFilter.to))}"></label>
      </div>
      ${tbl(cashCols, mine, 'مفيش حركات', null, null, { tbodyId: 'cashRows' })}
      <div style="display:flex;justify-content:center;margin-top:12px">
        <button class="btn btn-ghost" id="cashMore" ${hasMore ? '' : 'hidden'}>تحميل المزيد</button>
      </div>
    </section>` : ''}`;

  if (cur) {
    const applyCashDates = (from, to) => {
      window.__cashDateFilter = { from: from || '', to: to || '' };
      window.__cashPeriod = ''; pageAccounts();
    };
    onDateRangeFilter('#cashFrom', '#cashTo', applyCashDates);
    app.querySelectorAll('[data-range-kind]').forEach((button) => {
      button.onclick = () => {
        const kind = button.dataset.rangeKind;
        window.__cashOffset = window.__cashPeriod === kind ? Number(window.__cashOffset || 0) + 1 : 0;
        window.__cashPeriod = kind;
        const [from, to] = datePeriodRange(kind, window.__cashOffset);
        window.__cashDateFilter = { from, to }; pageAccounts();
      };
    });
    $('#cashDateClear').onclick = () => {
      window.__cashDateFilter = { from: '', to: '' }; window.__cashPeriod = ''; window.__cashOffset = 0;
      pageAccounts();
    };
  }

  app.querySelectorAll('[data-acct]').forEach((b) => {
    b.onclick = () => { window.__acctSel = b.dataset.acct; pageAccounts(); };
  });

  // Load only the lookup data required by the selected movement type.
  let customers = null, invoiceStatus = null, suppliers = null, workers = null;
  let supplierPurchases = [], supplierPayments = [], workerReceipts = [];
  let typeLoadSeq = 0, customerLoadSeq = 0, supplierLoadSeq = 0;
  const typeBox = $('#tType');
  const partyBox = $('#tPartyBox');
  const invoiceBox = $('#tInvoiceBox');
  const hintBox = $('#tHint');
  const amountBox = $('#tAmt');

  const renderParty = (type) => {
    partyBox.hidden = false;
    invoiceBox.hidden = true;
    if (type === 'customer_receipt') {
      partyBox.innerHTML = `<label class="label" for="tParty">العميل</label>
        <select class="input" id="tParty" required><option value="">اختار العميل…</option>
          ${(customers || []).filter((x) => x.is_active !== false).map((x) =>
            `<option value="${esc(x.id)}">${esc(x.name)} — ${esc(x.code || '')}</option>`).join('')}
        </select>`;
      invoiceBox.hidden = false;
      invoiceBox.innerHTML = `<label class="label" for="tInvoice">الفاتورة (اختياري)</label>
        <select class="input" id="tInvoice"><option value="">توزيع تلقائي على المديونية</option></select>`;
      hintBox.textContent = 'التحصيل يسجل إيصال عميل ويربطه بالفاتورة المختارة. لو لم تختر فاتورة يوزّع النظام الدفعة على المديونية المتاحة.';
    } else if (type === 'supplier_payment') {
      partyBox.innerHTML = `<label class="label" for="tParty">المورد</label>
        <select class="input" id="tParty" required><option value="">اختار المورد…</option>
          ${(suppliers || []).filter((x) => x.is_active !== false).map((x) =>
            `<option value="${esc(x.id)}">${esc(x.name)} — ${esc(x.code || '')}</option>`).join('')}
        </select>`;
      invoiceBox.hidden = false;
      invoiceBox.innerHTML = `<label class="label" for="tInvoice">فاتورة الشراء (اختياري)</label>
        <select class="input" id="tInvoice"><option value="">دفعة على حساب المورد</option></select>`;
      hintBox.textContent = 'السداد يسجل في دفتر المورد والخزنة معًا. يمكنك تخصيصه لفاتورة شراء محددة أو تسجيله على حساب المورد.';
    } else if (type === 'worker_advance' || type === 'worker_wage') {
      partyBox.innerHTML = `<label class="label" for="tParty">الموظف / الصنايعي</label>
        <select class="input" id="tParty" required><option value="">اختار الموظف…</option>
          ${(workers || []).filter((x) => x.is_active !== false).map((x) =>
            `<option value="${esc(x.id)}" data-due="${esc(x.remaining_due || 0)}">${esc(x.name)} — مستحق ${money(x.remaining_due || 0)}</option>`).join('')}
        </select>`;
      invoiceBox.hidden = true;
      hintBox.textContent = type === 'worker_advance'
        ? 'السلفة تسجل كدفعة للعامل وتخصم من مستحقاته دون إغلاق إيصال بعينه.'
        : 'دفعة الأجر تسجل في حساب العامل وتوزع تلقائيًا على أقدم إيصالاته المفتوحة إن وجدت. الرواتب الثابتة لا تحتاج إيصالات.';
    } else {
      partyBox.hidden = true;
      invoiceBox.hidden = true;
      hintBox.textContent = type === 'manual_in'
        ? 'إيداع يدوي غير مرتبط بمستند عميل أو مورد.'
        : 'صرف يدوي غير مرتبط بمستند. استخدم نوع الحركة المخصص عند سداد عميل أو مورد أو عامل.';
    }
  };

  const loadType = async () => {
    const type = typeBox.value;
    const seq = ++typeLoadSeq;
    partyBox.hidden = true;
    invoiceBox.hidden = true;
    if (type === 'customer_receipt') {
      customers = customers || await view('customers');
    } else if (type === 'supplier_payment') {
      suppliers = suppliers || await view('suppliers');
    } else if (type === 'worker_advance' || type === 'worker_wage') {
      workers = workers || await view('workers');
    }
    if (seq !== typeLoadSeq || typeBox.value !== type) return;
    renderParty(type);
  };

  if (typeBox) typeBox.onchange = () => { loadType().then(bindParty).catch((e) => notifyErr(humanError(e))); };

  const bindParty = () => {
    const type = typeBox.value;
    const party = $('#tParty');
    if (!party) return;
    if (type === 'customer_receipt') {
      const fillInvoices = async () => {
        const selected = party.value;
        const seq = ++customerLoadSeq;
        const select = $('#tInvoice');
        if (!select) return;
        if (!selected) {
          select.innerHTML = '<option value="">اختار العميل أولًا</option>';
          return;
        }
        select.innerHTML = '<option value="">جاري تحميل فواتير العميل…</option>';
        try {
          const loadedInvoices = await view('invoice_status', { customer_id: selected });
          if (seq !== customerLoadSeq || party.value !== selected) return;
          invoiceStatus = loadedInvoices;
          const rows = (invoiceStatus || []).filter((r) =>
            r.customer_id === selected && r.status === 'active' && Number(r.remaining_amount || 0) > 0);
          select.innerHTML = '<option value="">توزيع تلقائي على المديونية</option>' + rows.map((r) =>
            `<option value="${esc(r.id)}">${esc(r.code)} — متبقي ${money(r.remaining_amount)}</option>`).join('');
        } catch (error) {
          if (seq !== customerLoadSeq || party.value !== selected) return;
          select.innerHTML = '<option value="">توزيع تلقائي على المديونية (تعذر تحميل القائمة)</option>';
          notifyErr(humanError(error));
        }
      };
      party.onchange = fillInvoices;
      fillInvoices();
    } else if (type === 'supplier_payment') {
      const fillPurchases = async () => {
        const supplierId = party.value;
        const seq = ++supplierLoadSeq;
        const select = $('#tInvoice');
        if (!select) return;
        select.innerHTML = '<option value="">دفعة على حساب المورد</option>';
        if (!supplierId) return;
        try {
          const [loadedPurchases, loadedPayments] = await Promise.all([
            table('purchases', { supplier_id: supplierId }),
            table('supplier_payments', { supplier_id: supplierId }),
          ]);
          if (seq !== supplierLoadSeq || party.value !== supplierId) return;
          supplierPurchases = loadedPurchases;
          supplierPayments = loadedPayments;
          const paidByPurchase = new Map();
          supplierPayments.filter((p) => p.status === 'active' && p.purchase_id).forEach((p) => {
            paidByPurchase.set(p.purchase_id, (paidByPurchase.get(p.purchase_id) || 0) + Number(p.amount || 0));
          });
          const rows = supplierPurchases.filter((p) => p.status === 'active' && p.supplier_id === supplierId)
            .map((p) => ({ ...p, due: Number(p.items_total || 0) + Number(p.shipping || 0)
              - Number(p.paid_now || 0) - Number(paidByPurchase.get(p.id) || 0) }))
            .filter((p) => p.due > 0.005)
            .sort((a, b) => String(b.purchase_date).localeCompare(String(a.purchase_date)));
          select.innerHTML = '<option value="">دفعة على حساب المورد</option>' + rows.map((p) =>
            `<option value="${esc(p.id)}" data-due="${p.due}">${esc(p.code)} — ${dateAr(p.purchase_date)} — متبقي ${money(p.due)}</option>`).join('');
        } catch (e) { notifyErr(humanError(e)); }
      };
      party.onchange = fillPurchases;
      fillPurchases();
    } else if (type === 'worker_advance' || type === 'worker_wage') {
      const loadReceipts = async () => {
        if (!party.value) { workerReceipts = []; return; }
        try { workerReceipts = await view('worker_receipts', { employee_id: party.value }); }
        catch (e) { workerReceipts = []; notifyErr(humanError(e)); }
      };
      party.onchange = loadReceipts;
    }
  };

  if (typeBox) { await loadType(); bindParty(); }

  const form = $('#tForm');
  let requestKey = null;
  let shareTarget = null;
  if (form) {
    form.addEventListener('input', () => { requestKey = null; });
    form.addEventListener('change', () => { requestKey = null; });
    form.onsubmit = async (e) => {
      e.preventDefault();
      const type = typeBox.value;
      const amount = Number(amountBox.value || 0);
      if (!(amount > 0)) { notifyErr('اكتب مبلغ أكبر من صفر'); return; }
      let date;
      try { date = dateVal($('#tDate'), 'التاريخ'); }
      catch (error) { notifyErr(humanError(error)); return; }
      if (!date) { notifyErr('التاريخ مطلوب'); return; }
      const notes = $('#tDesc').value.trim() || null;
      const button = $('#tSave');
      button.disabled = true;
      requestKey = requestKey || ('cash-movement-' + cur.id + '-' + Date.now());
      try {
        if (type === 'manual_in' || type === 'manual_out') {
          await rpc('rpc_post_cash', {
            p_account: cur.id, p_amount: type === 'manual_in' ? amount : -amount,
            p_category: 'other', p_description: notes || (type === 'manual_in' ? 'إيداع يدوي' : 'صرف يدوي'),
            p_date: date, p_key: requestKey,
          });
        } else if (type === 'customer_receipt') {
          const customerId = $('#tParty').value;
          if (!customerId) { notifyErr('اختار العميل'); button.disabled = false; return; }
          await rpc('rpc_record_payment', {
            p_customer: customerId, p_account: cur.id, p_amount: amount,
            p_date: date, p_receipt_no: null, p_notes: notes,
            p_invoice: $('#tInvoice').value || null, p_key: requestKey,
          });
          shareTarget = ['customer', customerId];
        } else if (type === 'supplier_payment') {
          const supplierId = $('#tParty').value;
          if (!supplierId) { notifyErr('اختار المورد'); button.disabled = false; return; }
          const purchaseId = $('#tInvoice').value || null;
          const selectedInvoice = $('#tInvoice').selectedOptions[0];
          const invoiceDue = selectedInvoice?.dataset.due ? Number(selectedInvoice.dataset.due) : null;
          if (invoiceDue !== null && amount > invoiceDue + 0.005) {
            notifyErr('المبلغ أكبر من المتبقي في فاتورة الشراء المختارة'); button.disabled = false; return;
          }
          await rpc('rpc_pay_supplier', { p: {
            supplier: supplierId, account: cur.id, amount, date,
            notes, method: 'cash', purchase_id: purchaseId,
          }, p_key: requestKey });
          shareTarget = ['supplier', supplierId];
        } else {
          const employeeId = $('#tParty').value;
          if (!employeeId) { notifyErr('اختار الموظف'); button.disabled = false; return; }
          let receipts = [];
          if (type === 'worker_wage') {
            workerReceipts = await view('worker_receipts', { employee_id: employeeId });
          }
          if (type === 'worker_wage' && workerReceipts.length) {
            let left = amount;
            const open = workerReceipts.filter((r) => Number(r.open_amount || 0) > 0)
              .sort((a, b) => String(a.receipt_date).localeCompare(String(b.receipt_date)) || String(a.id).localeCompare(String(b.id)));
            for (const receipt of open) {
              if (left <= 0.005) break;
              const applied = Math.min(left, Number(receipt.open_amount || 0));
              if (applied > 0) { receipts.push({ receipt_id: receipt.id, amount: Number(applied.toFixed(2)) }); left -= applied; }
            }
            if (left > 0.005) { notifyErr('المبلغ أكبر من مستحقات الأجر المسجلة بالإيصالات'); button.disabled = false; return; }
          }
          await rpc('rpc_pay_worker', {
            p_employee: employeeId, p_amount: amount, p_account: cur.id,
            p_date: date, p_receipts: receipts,
            p_notes: notes || (type === 'worker_advance' ? 'سلفة' : 'دفعة أجر'),
            p_key: requestKey,
          });
          shareTarget = ['worker', employeeId];
        }
        requestKey = null;
        notify('تم تسجيل الحركة وربطها بدفترها');
        pageAccounts();
        if (shareTarget) openStatementShare(shareTarget[0], shareTarget[1]);
      } catch (err) { notifyErr(humanError(err)); button.disabled = false; }
    };
  }

  const bindReverseButtons = () => app.querySelectorAll('[data-rev]').forEach((b) => {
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
  bindReverseButtons();

  const cashMore = $('#cashMore');
  if (cashMore) cashMore.onclick = async () => {
    if (loadingMore || !hasMore) return;
    loadingMore = true;
    cashMore.disabled = true;
    cashMore.textContent = 'بيحمّل…';
    try {
      const next = await OB.viewPage('cash', { account_id: sel }, { limit: 100, cursor });
      mine.push(...next.rows);
      cursor = next.nextCursor;
      hasMore = next.hasMore;
      tblAppendRows($('#cashRows'), cashCols, next.rows);
      bindReverseButtons();
      cashMore.hidden = !hasMore;
    } catch (error) {
      notifyErr(humanError(error));
    } finally {
      loadingMore = false;
      if ($('#cashMore')) {
        $('#cashMore').disabled = false;
        $('#cashMore').textContent = 'تحميل المزيد';
      }
    }
  };

  $('#aNew').onclick = async () => {
    const v = await formDialog('حساب جديد', [
      { key: 'name', label: 'الاسم', placeholder: 'خزنة فرعية', required: true },
      { key: 'kind', label: 'النوع', value: 'cash', options: [
        { value: 'cash', label: 'خزنة' }, { value: 'bank', label: 'بنك' },
        { value: 'wallet', label: 'محفظة إلكترونية' }, { value: 'other', label: 'أخرى' }] },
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

/* ============================================================================ */
