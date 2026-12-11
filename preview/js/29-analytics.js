   لوحة المدير
   ========================================================================== */
/* لوحة المدير: نفس بنية المرجع — فترات، 5 مؤشرات، رسم يومي، مراحل وأسباب
   الرفض، أسبوعي خلص/اتسلّم، والأوامر اللي اتقفلت في الفترة. */
function analyticsRange(key, offset, from, to) {
  if (key === 'custom') return [from || '', to || ''];
  if (key === 'all') return ['', ''];
  return datePeriodRange(key || 'month', offset || 0);
}

/* شريط أفقي بسيط بدل مكتبة رسوم: المرجع بيرسم أعمدة يومية،
   وده نفس الشكل من غير أي اعتماد خارجي. */
function barChart(days, height) {
  const max = Math.max(1, ...days.map((d) => d.accepted + d.rejected));
  return `<div class="chart" style="height:${height || 130}px">
    ${days.map((d) => {
      const total = d.accepted + d.rejected;
      const h = Math.round(total / max * 100);
      return `<div class="chart-col" title="${esc(d.label)}: مقبول ${d.accepted}، مرفوض ${d.rejected}">
        <div class="chart-bar" style="height:${h}%">
          ${d.rejected ? `<i class="rej" style="height:${Math.round(d.rejected / Math.max(1, total) * 100)}%"></i>` : ''}
        </div>
        <span class="chart-lbl">${esc(d.tick || '')}</span>
      </div>`;
    }).join('')}
  </div>`;
}

async function pageAnalytics() {
  loading();
  const period = window.__anPeriod || 'month';
  const offset = Number(window.__anOffset || 0);
  const [from, to] = analyticsRange(period, offset, window.__anFrom, window.__anTo);

  const [assigns, orders, costing, deliveries, receipts, bundles] = await Promise.all([
    view('assignments'), view('orders'), view('costing'),
    table('deliveries'), table('work_receipts'), view('bundles'),
  ]);

  const inPeriod = assigns.filter((a) => a.received_at && inRange(a.received_at, from, to));
  const acc = inPeriod.reduce((s, a) => s + Number(a.accepted_qty || 0), 0);
  const rej = inPeriod.reduce((s, a) => s + Number(a.rejected_qty || 0), 0);
  const reworkTotal = inPeriod.reduce((s, a) => s + Number(a.rework_qty || 0), 0);
  const rejPct = acc + rej > 0 ? (rej / (acc + rej) * 100) : 0;

  /* «خلص» = شنط خلصت إنتاجها في الفترة. حالة الشنطة القانونية «done» —
     قيمتا finished/delivered ما بقوش موجودين فكان المؤشر دايمًا صفر. */
  const ready = bundles
    .filter((b) => b.status === 'done')
    .filter((b) => inRange(b.updated_at || b.cut_date, from, to))
    .reduce((s, b) => s + Number(b.quantity || 0), 0);

  /* A delivery carries its quantity on the document itself; v2 has no line table. */
  const deliveryByDay = {};
  deliveries.filter((d) => inRange(d.delivery_date, from, to)).forEach((d) => {
    const day = String(d.delivery_date).slice(0, 10);
    deliveryByDay[day] = (deliveryByDay[day] || 0) + Number(d.quantity || 0);
  });
  const delivered = Object.values(deliveryByDay).reduce((s, q) => s + q, 0);

  /* Receipts are their own rows, keyed by assignment. */
  const receiptByAssignment = {};
  receipts.forEach((r) => { receiptByAssignment[r.assignment_id] = r; });

  const closed = orders.filter((o) => o.status === 'completed'
    && inRange(o.closed_at || o.order_date, from, to));
  const closedProfit = closed.reduce((s, o) => {
    const c = costing.find((x) => (x.order_id || x.id) === o.id);
    if (!c) return s;
    return s + (Number(c.actual_revenue || 0) - Number(c.total_cost || 0));
  }, 0);

  /* الرسم اليومي: بنملأ كل يوم في الفترة حتى الأيام اللي مافيهاش شغل تبان فاضية. */
  const byDay = {};
  inPeriod.forEach((a) => {
    const r = receiptByAssignment[a.id];
    if (!r) return;
    const d = String(r.receipt_date || a.assigned_at).slice(0, 10);
    byDay[d] = byDay[d] || { accepted: 0, rejected: 0 };
    byDay[d].accepted += Number(r.accepted || 0);
    byDay[d].rejected += Number(r.rejected || 0);
  });
  const dayList = [];
  const cursor = new Date(from + 'T00:00:00');
  const end = new Date(to + 'T00:00:00');
  let guard = 0;
  while (cursor <= end && guard < 400) {
    const key = localDateIso(cursor);
    const row = byDay[key] || { accepted: 0, rejected: 0 };
    dayList.push({ label: dateAr(key), tick: key.slice(8, 10) + '/' + key.slice(5, 7), ...row });
    cursor.setDate(cursor.getDate() + 1);
    guard += 1;
  }
  const activeDays = dayList.filter((d) => d.accepted + d.rejected > 0);
  const best = dayList.reduce((b, d) => (d.accepted > (b ? b.accepted : -1) ? d : b), null);

  /* المراحل الأكتر رفضاً — نسبة الرفض من إجمالي اللي دخل المرحلة. */
  const stageAgg = {};
  inPeriod.filter((a) => Number(a.rejected_qty) > 0).forEach((a) => {
    stageAgg[a.stage_code] = stageAgg[a.stage_code] || { code: a.stage_code, rej: 0, tot: 0 };
    stageAgg[a.stage_code].rej += Number(a.rejected_qty || 0);
  });
  inPeriod.forEach((a) => {
    if (!stageAgg[a.stage_code]) return;
    stageAgg[a.stage_code].tot += Number(a.accepted_qty || 0) + Number(a.rejected_qty || 0);
  });
  const stageList = Object.values(stageAgg)
    .map((stageSummary) => ({ name: stageAr(stageSummary.code), rej: stageSummary.rej,
      pct: stageSummary.tot ? (stageSummary.rej / stageSummary.tot * 100) : 0 }))
    .sort((a, b) => b.rej - a.rej);

  const reasonAgg = {};
  inPeriod.filter((a) => Number(a.rejected_qty) > 0).forEach((a) => {
    const r = (a.reject_reason || '').trim() || 'من غير سبب مسجّل';
    reasonAgg[r] = (reasonAgg[r] || 0) + Number(a.rejected_qty);
  });
  const reasonList = Object.entries(reasonAgg)
    .map(([reason, qty]) => ({ reason, qty }))
    .sort((a, b) => b.qty - a.qty);

  /* أسابيع الفترة، كل أسبوع بيبدأ السبت. */
  const weeks = [];
  const wCursor = new Date(from + 'T00:00:00');
  const wEnd = new Date(to + 'T00:00:00');
  let wGuard = 0;
  while (wCursor <= wEnd && wGuard < 60) {
    const start = new Date(wCursor);
    const stop = new Date(wCursor);
    stop.setDate(stop.getDate() + (6 - ((start.getDay() + 1) % 7)));
    if (stop > wEnd) stop.setTime(wEnd.getTime());
    const s = localDateIso(start);
    const e = localDateIso(stop);
    const dayCount = Math.round((stop - start) / 86400000) + 1;
    const wReady = bundles
      .filter((b) => b.status === 'done')
      .filter((b) => inRange(b.updated_at || b.cut_date, s, e))
      .reduce((sum, b) => sum + Number(b.quantity || 0), 0);
    const wDelivered = Object.entries(deliveryByDay)
      .filter(([day]) => day >= s && day <= e)
      .reduce((sum, [, q]) => sum + q, 0);
    weeks.push({ s, e, ready: wReady, delivered: wDelivered, days: dayCount });
    wCursor.setDate(wCursor.getDate() + dayCount);
    wGuard += 1;
  }

  app.innerHTML = `
    ${pageHead('لوحة المدير', `من ${dateAr(from)} لحد ${dateAr(to)}`)}

    <section class="card analytics-filter-card">
      <div class="card-head"><h2>الفترة الزمنية</h2><span class="hint">اختار الفترة اللي عايز تراجع أداء المصنع خلالها</span></div>
      <div class="period-btns" role="group" aria-label="اختيار الفترة">
        ${datePeriodButtons(period, false, from, to)}
        <button type="button" class="btn btn-sm btn-ghost" id="anClear">مسح الفلاتر</button>
      </div>
      <div class="period-dates">
        <label class="block"><span class="label">من</span>
          <input class="input date-in" id="anFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(from))}"></label>
        <label class="block"><span class="label">إلى</span>
          <input class="input date-in" id="anTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(to))}"></label>
      </div>
    </section>

    <div class="card kpi-strip">
      <button type="button" class="kpi-cell kpi-link" data-kpi-scroll="anDaily"><span class="kpi-lbl" style="display:block">مقبول</span>
        <span class="kpi-val" style="display:block">${num(acc)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi-cell kpi-link" data-kpi-scroll="anReject"><span class="kpi-lbl" style="display:block">نسبة المرفوض</span>
        <span class="kpi-val" style="display:block">${rejPct.toFixed(1)}%</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi-cell kpi-link" data-kpi-scroll="anWeekly"><span class="kpi-lbl" style="display:block">خلص</span>
        <span class="kpi-val" style="display:block">${num(ready)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi-cell kpi-link" data-kpi-scroll="anWeekly"><span class="kpi-lbl" style="display:block">اتسلّم</span>
        <span class="kpi-val" style="display:block">${num(delivered)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi-cell kpi-link" data-kpi-scroll="anClosed"><span class="kpi-lbl" style="display:block">ربح الأوامر المقفولة</span>
        <span class="kpi-val good" style="display:block">${amount(closedProfit)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
    </div>

    <section class="card" id="anDaily">
      <div class="card-head">
        <h2>الإنتاج اليومي</h2>
        <div class="legend"><span><i class="dot ok"></i>مقبول</span>
          <span><i class="dot bad"></i>مرفوض</span></div>
      </div>
      <p class="hint chart-note">${activeDays.length
    ? `${num(activeDays.length)} يوم فيهم استلام من ${num(dayList.length)}. مقبول ${num(acc)}، مرفوض ${num(rej)} (${rejPct.toFixed(1)}%)، إعادة ${num(reworkTotal)}. أعلى يوم ${esc(best.label)}: ${num(best.accepted)} مقبول.`
    : 'مفيش استلام في الفترة دي'}</p>
      ${barChart(dayList, 160)}
    </section>

    <div class="rej-split" id="anReject">
      <section class="card">
        <div class="card-head"><h2>المراحل الأكتر رفضاً</h2></div>
        ${stageList.length ? tbl([
      { label: 'المرحلة', key: 'name' },
      { label: 'المرفوض', num: true, render: (r) => num(r.rej) },
      { label: 'النسبة', num: true, render: (r) => `${r.pct.toFixed(1)}%` },
    ], stageList) : '<div class="empty">مفيش مرفوض في الفترة دي</div>'}
      </section>
      <section class="card">
        <div class="card-head"><h2>أسباب الرفض</h2></div>
        ${reasonList.length ? tbl([
      { label: 'السبب', render: (r) => esc(r.reason), wrap: true },
      { label: 'العدد', num: true, render: (r) => num(r.qty) },
    ], reasonList) : '<div class="empty">مفيش مرفوض في الفترة دي</div>'}
      </section>
    </div>

    <section class="card" id="anWeekly">
      <div class="card-head">
        <h2>خلص واتسلّم كل أسبوع</h2>
        <div class="legend"><span><i class="dot ok"></i>خلص</span>
          <span><i class="dot brand"></i>اتسلّم</span></div>
      </div>
      <p class="hint chart-note">خلص ${num(ready)} قطعة واتسلّم ${num(delivered)} على ${num(weeks.length)} أسبوع.</p>
      <div class="wk-list">
        ${weeks.map((w) => `<div class="wk">
          <div class="wk-head"><b>${num(w.ready)}</b> / <b>${num(w.delivered)}</b></div>
          <div class="wk-lbl">${dateShort(w.s)}–${dateShort(w.e)}</div>
        </div>`).join('')}
      </div>
    </section>

    <section class="card" id="anClosed">
      <div class="card-head"><h2>الأوامر اللي خلصت في الفترة</h2></div>
      <p class="hint chart-note">الإيراد = المسلَّم ناقص المرتجع × سعر القطعة. التكلفة = الأجور + الخامات + الشحن + المصروفات المباشرة + نصيبه من المصروفات العامة.</p>
      ${tbl([
      { label: 'الأمر', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
      { label: 'العميل', key: 'customer_name' },
      { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
      { label: 'الإيراد', num: true, render: (r) => {
        const c = costing.find((x) => (x.order_id || x.id) === r.id) || {};
        return money(c.actual_revenue);
      } },
      { label: 'التكلفة', num: true, render: (r) => {
        const c = costing.find((x) => (x.order_id || x.id) === r.id) || {};
        return money(c.total_cost);
      } },
      { label: 'الربح', num: true, render: (r) => {
        const c = costing.find((x) => (x.order_id || x.id) === r.id) || {};
        const p = Number(c.actual_revenue || 0) - Number(c.total_cost || 0);
        return `<b style="color:${p >= 0 ? 'var(--good)' : 'var(--bad)'}">${money(p)}</b>`;
      } },
    ], closed, 'مفيش أمر اتقفل في الفترة دي')}
    </section>`;

  app.querySelectorAll('[data-range-kind]').forEach((b) => {
    b.onclick = () => {
      const kind = b.dataset.rangeKind;
      window.__anOffset = window.__anPeriod === kind ? Number(window.__anOffset || 0) + 1 : 0;
      window.__anPeriod = kind;
      const [a, z] = datePeriodRange(kind, window.__anOffset);
      window.__anFrom = a; window.__anTo = z;
      pageAnalytics();
    };
  });
  onDateRangeFilter('#anFrom', '#anTo', (from, to) => {
    window.__anPeriod = 'custom'; window.__anFrom = from || null; window.__anTo = to || null; pageAnalytics();
  });
  $('#anClear').onclick = () => {
    window.__anPeriod = 'month'; window.__anOffset = 0;
    window.__anFrom = null; window.__anTo = null;
    pageAnalytics();
  };
}

/* ============================================================================
