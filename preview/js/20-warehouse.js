   المخزن
   ========================================================================== */
async function pageWarehouse() {
  loading();
  const [fabric, customers, moves] = await Promise.all([
    view('fabric'), view('customers'), view('fabric_moves'),
  ]);
  const custFilter = window.__whCust || '';
  const moveDateFilter = window.__whDateFilter || (window.__whDateFilter = { from: '', to: '' });
  const shown = custFilter ? fabric.filter((f) => f.customer_id === custFilter) : fabric;
  const sortedMoves = [...moves].sort((a, b) =>
    String(b.txn_date || b.created_at).localeCompare(String(a.txn_date || a.created_at)));
  const shownMoves = sortedMoves.filter((move) => (!custFilter || move.customer_id === custFilter)
    && (!moveDateFilter.from || String(move.txn_date || move.created_at || '').slice(0, 10) >= moveDateFilter.from)
    && (!moveDateFilter.to || String(move.txn_date || move.created_at || '').slice(0, 10) <= moveDateFilter.to));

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
      <h2 style="margin-top:0">حركات المخزن</h2>
      <div class="period-btns" role="group" aria-label="فترة حركات المخزن">
        ${datePeriodButtons(window.__whPeriod || '', false)}
        <button class="btn btn-sm btn-ghost" id="whDateClear" type="button">مسح الفترة</button>
      </div>
      <div class="period-dates">
        <label><span class="label">من</span><input class="input date-in" id="whFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(moveDateFilter.from))}"></label>
        <label><span class="label">إلى</span><input class="input date-in" id="whTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(moveDateFilter.to))}"></label>
      </div>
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

  const applyWarehouseDates = (from, to) => {
    window.__whDateFilter = { from: from || '', to: to || '' };
    window.__whPeriod = ''; pageWarehouse();
  };
  onDateFilter('#whFrom', (value) => applyWarehouseDates(value, moveDateFilter.to));
  onDateFilter('#whTo', (value) => applyWarehouseDates(moveDateFilter.from, value));
  app.querySelectorAll('[data-range-kind]').forEach((button) => {
    button.onclick = () => {
      const kind = button.dataset.rangeKind;
      window.__whOffset = window.__whPeriod === kind ? Number(window.__whOffset || 0) + 1 : 0;
      window.__whPeriod = kind;
      const [from, to] = datePeriodRange(kind, window.__whOffset);
      window.__whDateFilter = { from, to }; pageWarehouse();
    };
  });
  $('#whDateClear').onclick = () => {
    window.__whDateFilter = { from: '', to: '' }; window.__whPeriod = ''; window.__whOffset = 0;
    pageWarehouse();
  };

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
