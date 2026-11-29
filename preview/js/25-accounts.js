   الخزنة والبنوك
   ========================================================================== */
async function pageAccounts() {
  loading();
  const accounts = await view('accounts');
  const sel = window.__acctSel || (accounts[0] && accounts[0].id) || '';
  const cur = accounts.find((a) => a.id === sel) || accounts[0];
  const firstPage = cur
    ? await OB.viewPage('cash', { account_id: sel }, { limit: 100 })
    : { rows: [], nextCursor: null, hasMore: false };
  const mine = firstPage.rows.slice();
  let cursor = firstPage.nextCursor;
  let hasMore = firstPage.hasMore;
  let loadingMore = false;
  const cashCols = [
    { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
    { label: 'البيان', render: (r) => esc(r.description || txnCategoryAr(r.category)) },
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
      ${tbl(cashCols, mine, 'مفيش حركات', null, null, { tbodyId: 'cashRows' })}
      <div style="display:flex;justify-content:center;margin-top:12px">
        <button class="btn btn-ghost" id="cashMore" ${hasMore ? '' : 'hidden'}>تحميل المزيد</button>
      </div>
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

/* ============================================================================
