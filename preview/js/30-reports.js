/*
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
const REPORT_PAGE_SIZE = 50;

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
  const iso = (d) => localDateIso(d);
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

/* أنواع التقارير التي لها عقد RPC مطابق لبيانات الشاشة الحالية.
   التقارير الأخرى تظل على مسارها القديم لحين إثبات تطابق معناها المحاسبي. */
const REPORT_RPC_COLUMNS = {
  orders: [
    { label: 'الأمر', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
    { label: 'العميل', key: 'customer_name' },
    { label: 'الموديل', key: 'model_name' },
    { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
    { label: 'اتقص', num: true, render: (r) => num(r.cut_quantity) },
    { label: 'الحالة', render: (r) => chip(r.status) },
  ],
  cost: [
    { label: 'الأمر', key: 'code' },
    { label: 'الإيراد المتوقع', num: true, render: (r) => money(r.expected_revenue) },
    { label: 'الإيراد الفعلي', num: true, render: (r) => money(r.actual_revenue) },
    { label: 'التكلفة', num: true, render: (r) => money(r.total_cost) },
    { label: 'الربح', num: true, render: (r) => money(r.profit) },
  ],
  customer_collect: [
    { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
    { label: 'العميل', key: 'customer_name' },
    { label: 'البيان', render: (r) => esc(r.description || '—') },
    { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
  ],
};
const REPORT_RPC_EMPTY = {
  orders: 'مفيش أوامر في الفترة دي',
  cost: 'مفيش بيانات في الفترة دي',
  customer_collect: 'مفيش تحصيلات في الفترة دي',
};

function mapReportRpcRows(key, rows) {
  if (key === 'orders') return rows.map((r) => ({
    ...r, customer_name: r.customer, model_name: r.model,
    quantity: r.ordered, cut_quantity: r.cut,
  }));
  if (key === 'cost') return rows.map((r) => ({ ...r, profit: r.actual_profit }));
  if (key === 'customer_collect') return rows.map((r) => ({
    ...r, txn_date: r.date, customer_name: r.customer,
    description: 'تحصيل من عميل: ' + r.code,
  }));
  return rows;
}


async function pageReports() {
  loading();
  const period = window.__repPeriod || 'this_month';
  const [defFrom, defTo] = periodRange(period);
  const from = window.__repFrom || defFrom;
  const to = window.__repTo || defTo;
  const sel = window.__report || 'worker';

  const selectedLabel = (REPORTS.find(([k]) => k === sel) || [, 'التقرير'])[1];
  app.innerHTML = `
    ${pageHead('التقارير', 'تقارير الإنتاج والتشغيل والحسابات — اختار التقرير والفترة المطلوبة',
      `<button class="btn btn-ghost" id="repXls">${btnIcon('file', 'تصدير Excel')}</button>
       <button class="btn btn-ghost" id="repPrint">${btnIcon('printer', 'طباعة')}</button>`)}

    <section class="card report-control-card">
      <div class="report-section-head">
        <div><h2>التقرير المطلوب</h2><p class="hint">اختار نوع التقرير لعرض البيانات والتفاصيل</p></div>
        <span class="report-count">${num(REPORTS.length)} تقرير</span>
      </div>
      <div class="rep-pick" role="group" aria-label="اختيار نوع التقرير">
        ${REPORTS.map(([k, l]) =>
    `<button type="button" class="rep-option ${k === sel ? 'is-active' : ''}"
          data-rep="${esc(k)}" aria-pressed="${k === sel ? 'true' : 'false'}">
          <span>${esc(l)}</span><span class="rep-option-mark" aria-hidden="true">${k === sel ? '✓' : '›'}</span>
        </button>`).join('')}
      </div>
      <div class="report-period-area">
        <div class="report-section-head compact">
          <div><h2>الفترة الزمنية</h2><p class="hint">حدد فترة جاهزة أو أدخل تاريخ البداية والنهاية</p></div>
          <span class="report-selected">${esc(selectedLabel)}</span>
        </div>
        <div class="rep-period" role="group" aria-label="اختيار الفترة">
          ${PERIODS.map(([k, l]) =>
    `<button type="button" class="btn btn-sm ${k === period ? 'btn-primary' : 'btn-ghost'}"
          data-per="${esc(k)}" aria-pressed="${k === period ? 'true' : 'false'}">${esc(l)}</button>`).join('')}
        </div>
        <div class="rep-dates">
          <label class="block"><span class="label">من تاريخ</span>
            <input class="input date-in" id="repFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(from))}"></label>
          <label class="block"><span class="label">إلى تاريخ</span>
            <input class="input date-in" id="repTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="يوم/شهر/سنة" maxlength="10" value="${esc(formatDmy(to))}"></label>
        </div>
      </div>
    </section>

    <div id="rBody"><div class="card report-loading"><span class="spin"></span> جاري تجهيز التقرير…</div></div>`;

  app.querySelectorAll('[data-rep]').forEach((b) => {
    b.onclick = () => {
      window.__reportPageNumber = 0;
      window.__reportPageState = null;
      window.__report = b.dataset.rep;
      pageReports();
    };
  });
  app.querySelectorAll('[data-per]').forEach((b) => {
    b.onclick = () => {
      window.__repPeriod = b.dataset.per;
      window.__reportPageNumber = 0;
      window.__reportPageState = null;
      window.__repFrom = null;
      window.__repTo = null;
      pageReports();
    };
  });
  onDateFilter('#repFrom', (v) => {
    window.__reportPageNumber = 0;
    window.__reportPageState = null;
    window.__repFrom = v;
    pageReports();
  });
  onDateFilter('#repTo', (v) => {
    window.__reportPageNumber = 0;
    window.__reportPageState = null;
    window.__repTo = v;
    pageReports();
  });
  $('#repPrint').onclick = () => window.print();
  $('#repXls').onclick = () => exportTableCsv();

  renderReport(sel, from, to, { pageNumber: window.__reportPageNumber || 0 });
}

/* التقارير ذات الـRPC تصدّر كل الصفحات، وليس الصفحة المفتوحة فقط. */
async function exportTableCsv() {
  const key = window.__report || 'worker';
  if (Object.prototype.hasOwnProperty.call(REPORT_RPC_COLUMNS, key)) {
    const [defaultFrom, defaultTo] = periodRange(window.__repPeriod || 'this_month');
    const from = window.__repFrom || defaultFrom;
    const to = window.__repTo || defaultTo;
    const rows = [];
    let cursor = null;
    let hasMore = true;
    try {
      notify('جاري تجهيز كل صفحات التقرير للتصدير…');
      while (hasMore && rows.length < 100000) {
        const page = await OB.reportRows(key, from, to, 100, cursor, 'next');
        rows.push(...page.rows);
        cursor = page.last_cursor;
        hasMore = page.has_next;
      }
      if (hasMore) {
        notify('التقرير أكبر من حد التصدير الآمن (100000 صف). قلّل الفترة ثم أعد التصدير.');
        return;
      }
      const csvCell = (value) => `"${String(value == null ? '' : value).replace(/"/g, '""')}"`;
      const columns = REPORT_RPC_COLUMNS[key];
      const values = rows.map((row) => columns.map((column) => {
        if (!column.render) return csvCell(row[column.key]);
        const node = document.createElement('span');
        node.innerHTML = column.render(row);
        return csvCell(node.textContent || '');
      }).join(','));
      const lines = [columns.map((column) => csvCell(column.label)).join(','), ...values];
      const blob = new Blob(['\uFEFF' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
      const url = URL.createObjectURL(blob);
      const a = document.createElement('a');
      a.href = url;
      a.download = `تقرير-${key}-${localDateIso(new Date())}.csv`;
      a.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
      notify(`تم تجهيز التقرير بعدد ${num(rows.length)} صف`);
      return;
    } catch (e) {
      notify(humanError(e));
      return;
    }
  }

  const table = document.querySelector('#rBody table');
  if (!table) { notify('مفيش جدول للتصدير'); return; }
  const lines = [...table.querySelectorAll('tr')].map((tr) =>
    [...tr.querySelectorAll('th,td')].map((cell) => csvCellText(cell.innerText)).join(','));
  const blob = new Blob(['\uFEFF' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = `تقرير-${localDateIso(new Date())}.csv`;
  a.click();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

function csvCellText(value) {
  return `"${String(value == null ? '' : value).replace(/\s+/g, ' ').trim().replace(/"/g, '""')}"`;
}

async function renderReport(key, from, to, pageRequest) {
  const body = $('#rBody');
  if (!body) return;
  const requestId = (window.__reportRenderToken || 0) + 1;
  window.__reportRenderToken = requestId;
  const paging = pageRequest || { pageNumber: 0, cursor: null, direction: 'next' };
  body.innerHTML = '<div class="empty">بيحمّل…</div>';
  const title = (REPORTS.find(([k]) => k === key) || [, key])[1];
  const head = `<section class="card">
    <div class="card-head">
      <h2>${esc(title)}</h2>
      <span class="hint">من ${dateAr(from)} لحد ${dateAr(to)}</span>
    </div>`;
  const tail = '</section>';

  try {
    const serverPage = await OB.reportRows(
      key, from, to, REPORT_PAGE_SIZE, paging.cursor || null, paging.direction || 'next');
    if (requestId !== window.__reportRenderToken) return;
    if (serverPage !== null) {
      const rows = serverPage.rows;
      const total = Number(serverPage.total_count || 0);
      const pageNumber = Number(paging.pageNumber || 0);
      window.__reportPageNumber = pageNumber;
      window.__reportPageState = { ...serverPage, pageNumber, key, from, to };
      const footer = key === 'customer_collect'
        ? [['الإجمالي', '', '', money(serverPage.total_amount || 0)]] : null;
      const first = total ? (pageNumber * REPORT_PAGE_SIZE) + 1 : 0;
      const last = Math.min((pageNumber + 1) * REPORT_PAGE_SIZE, total);
      const pages = Math.max(1, Math.ceil(total / REPORT_PAGE_SIZE));
      const pagingBar = `<div class="card-head report-pagination">
        <span class="hint">عرض ${num(first)}–${num(last)} من ${num(total)} — صفحة ${num(pageNumber + 1)} من ${num(pages)}</span>
        <div>
          <button type="button" class="btn btn-sm btn-ghost" id="repPagePrev"
            ${serverPage.has_previous ? '' : 'disabled'}>السابق</button>
          <button type="button" class="btn btn-sm btn-ghost" id="repPageNext"
            ${serverPage.has_next ? '' : 'disabled'}>التالي</button>
        </div>
      </div>`;
      body.innerHTML = head + tbl(
        REPORT_RPC_COLUMNS[key], rows, REPORT_RPC_EMPTY[key], null, footer)
        + pagingBar + tail;
      const prev = $('#repPagePrev');
      const next = $('#repPageNext');
      if (prev) prev.onclick = () => renderReport(key, from, to, {
        cursor: serverPage.first_cursor, direction: 'prev',
        pageNumber: Math.max(0, pageNumber - 1),
      });
      if (next) next.onclick = () => renderReport(key, from, to, {
        cursor: serverPage.last_cursor, direction: 'next', pageNumber: pageNumber + 1,
      });
      return;
    }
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
  } catch (e) { if (requestId === window.__reportRenderToken) body.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* ============================================================================
