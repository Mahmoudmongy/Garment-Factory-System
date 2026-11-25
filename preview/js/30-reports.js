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
const REPORT_RPC_KINDS = Object.freeze({
  orders: 'orders',
  cost: 'profitability',
  customer_collect: 'customer_payments',
});

function mapReportRpcRows(key, rows) {
  if (key === 'orders') {
    return rows.map((r) => ({
      ...r,
      customer_name: r.customer,
      model_name: r.model,
      quantity: r.ordered,
      cut_quantity: r.cut,
    }));
  }
  if (key === 'cost') {
    return rows.map((r) => ({
      ...r,
      profit: r.actual_profit,
    }));
  }
  if (key === 'customer_collect') {
    return rows.map((r) => ({
      ...r,
      txn_date: r.date,
      customer_name: r.customer,
      description: 'تحصيل من عميل: ' + r.code,
    }));
  }
  return rows;
}

async function loadReportRpcRows(key, from, to) {
  const kind = REPORT_RPC_KINDS[key];
  if (!kind) return null;
  const rows = await rpc('rpc_report', {
    p_kind: kind,
    p_from: from,
    p_to: to,
  });
  if (!Array.isArray(rows)) {
    throw new Error('E_REPORT_RESPONSE|شكل بيانات التقرير غير متوقع');
  }
  return mapReportRpcRows(key, rows);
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
    b.onclick = () => { window.__report = b.dataset.rep; pageReports(); };
  });
  app.querySelectorAll('[data-per]').forEach((b) => {
    b.onclick = () => {
      window.__repPeriod = b.dataset.per;
      window.__repFrom = null;
      window.__repTo = null;
      pageReports();
    };
  });
  onDateFilter('#repFrom', (v) => { window.__repFrom = v; pageReports(); });
  onDateFilter('#repTo', (v) => { window.__repTo = v; pageReports(); });
  $('#repPrint').onclick = () => window.print();
  $('#repXls').onclick = () => exportTableCsv();

  renderReport(sel, from, to);
}

/* التصدير بياخد الجدول المعروض زي ما هو، فمهما كان التقرير المختار بيطلع صح. */
function exportTableCsv() {
  const table = document.querySelector('#rBody table');
  if (!table) { notify('مفيش جدول للتصدير'); return; }

  const lines = [...table.querySelectorAll('tr')].map((tr) =>
    [...tr.querySelectorAll('th,td')].map((cell) => {
      const t = cell.innerText.replace(/\s+/g, ' ').trim().replace(/"/g, '""');
      return `"${t}"`;
    }).join(','));
  const blob = new Blob(['\uFEFF' + lines.join('\r\n')], { type: 'text/csv;charset=utf-8' });
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = `تقرير-${localDateIso(new Date())}.csv`;
  a.click();
  URL.revokeObjectURL(url);
}

async function renderReport(key, from, to) {
  const body = $('#rBody');
  if (!body) return;
  body.innerHTML = '<div class="empty">بيحمّل…</div>';
  const title = (REPORTS.find(([k]) => k === key) || [, key])[1];
  const head = `<section class="card">
    <div class="card-head">
      <h2>${esc(title)}</h2>
      <span class="hint">من ${dateAr(from)} لحد ${dateAr(to)}</span>
    </div>`;
  const tail = '</section>';

  try {
    const serverRows = await loadReportRpcRows(key, from, to);
    if (serverRows !== null) {
      if (key === 'orders') {
        body.innerHTML = head + tbl([
          { label: 'الأمر', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
          { label: 'العميل', key: 'customer_name' },
          { label: 'الموديل', key: 'model_name' },
          { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
          { label: 'اتقص', num: true, render: (r) => num(r.cut_quantity) },
          { label: 'الحالة', render: (r) => chip(r.status) },
        ], serverRows, 'مفيش أوامر في الفترة دي');
      } else if (key === 'cost') {
        body.innerHTML = head + tbl([
          { label: 'الأمر', key: 'code' },
          { label: 'الإيراد المتوقع', num: true, render: (r) => money(r.expected_revenue) },
          { label: 'الإيراد الفعلي', num: true, render: (r) => money(r.actual_revenue) },
          { label: 'التكلفة', num: true, render: (r) => money(r.total_cost) },
          { label: 'الربح', num: true, render: (r) => money(r.profit) },
        ], serverRows, 'مفيش بيانات في الفترة دي');
      } else if (key === 'customer_collect') {
        const total = serverRows.reduce((sum, r) => sum + Number(r.amount || 0), 0);
        body.innerHTML = head + tbl([
          { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
          { label: 'العميل', key: 'customer_name' },
          { label: 'البيان', render: (r) => esc(r.description || '—') },
          { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
        ], serverRows, 'مفيش تحصيلات في الفترة دي', null,
        [['الإجمالي', '', '', money(total)]]);
      }
      body.insertAdjacentHTML('beforeend', tail);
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
    } else if (key === 'orders') {
      const rows = (await view('orders')).filter((o) => inRange(o.order_date, from, to));
      body.innerHTML = head + tbl([
        { label: 'الأمر', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
        { label: 'العميل', key: 'customer_name' },
        { label: 'الموديل', key: 'model_name' },
        { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
        { label: 'اتقص', num: true, render: (r) => num(r.cut_quantity) },
        { label: 'الحالة', render: (r) => chip(r.status) },
      ], rows, 'مفيش أوامر في الفترة دي');
    } else if (key === 'cost') {
      const [costing, orders] = await Promise.all([view('costing'), view('orders')]);
      const rows = costing
        .map((c) => ({ ...c, order_date: orders.find((o) => o.id === (c.order_id || c.id))?.order_date }))
        .filter((c) => inRange(c.order_date, from, to));
      body.innerHTML = head + tbl([
        { label: 'الأمر', key: 'code' },
        { label: 'الإيراد المتوقع', num: true, render: (r) => money(r.expected_revenue) },
        { label: 'الإيراد الفعلي', num: true, render: (r) => money(r.actual_revenue) },
        { label: 'التكلفة', num: true, render: (r) => money(r.total_cost) },
        { label: 'الربح', num: true, render: (r) =>
          money(Number(r.actual_revenue || 0) - Number(r.total_cost || 0)) },
      ], rows, 'مفيش بيانات في الفترة دي');
    } else if (key === 'customer_collect') {
      const [txns, customers] = await Promise.all([
        view('cash'), view('customers'),
      ]);
      const rows = txns
        .filter((t) => t.category === 'customer_receipt' && inRange(t.txn_date, from, to))
        .map((t) => ({ ...t, customer_name: customers.find((c) => c.id === t.customer_id)?.name || '—' }));
      const tot = rows.reduce((s, r) => s + Number(r.amount || 0), 0);
      body.innerHTML = head + tbl([
        { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
        { label: 'العميل', key: 'customer_name' },
        { label: 'البيان', render: (r) => esc(r.description || '—') },
        { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
      ], rows, 'مفيش تحصيلات في الفترة دي', null, [['الإجمالي', '', '', money(tot)]]);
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
  } catch (e) { body.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* ============================================================================
