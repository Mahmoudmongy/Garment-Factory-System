   الرئيسية
   ========================================================================== */
/* أول يوم في الشهر — أساس كل التقارير الدورية في المرجع. */
const monthStart = () => {
  const d = new Date();
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-01`;
};
/* بداية الأسبوع (السبت) — الرئيسية في المرجع بتقيس إنتاج الصنايعية بالأسبوع. */
const weekStart = () => {
  const d = new Date();
  d.setDate(d.getDate() - ((d.getDay() + 1) % 7));
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};
const todayISO = () => new Date().toISOString().slice(0, 10);
const daysBetween = (from, to) => {
  if (!from) return 0;
  const a = new Date(String(from).slice(0, 10) + 'T00:00:00');
  const b = new Date(String(to).slice(0, 10) + 'T00:00:00');
  return Math.floor((b - a) / 86400000);
};

async function pageHome() {
  loading();
  const since = weekStart();
  const [orders, workers, accounts, stages, cashTxns] = await Promise.all([
    view('orders'), view('workers'), view('accounts'),
    view('order_stages'), view('cash'),
  ]);

  const open = orders.filter((o) => o.status === 'open');
  const openPieces = open.reduce((s, o) => s + Number(o.quantity), 0);
  const due = workers.reduce((s, w) => s + Number(w.remaining_due), 0);
  const cash = accounts.reduce((s, a) => s + Number(a.balance), 0);
  /* مدفوعات العملاء مخزّنة بالسالب لأنها بتخرج من الخزنة. */
  const collectedFromCustomers = cashTxns
    .filter((t) => t.category === 'customer_payment' && !t.reverses_id)
    .reduce((s, t) => s + Math.abs(Number(t.amount || 0)), 0);

  /* مستحقات العملاء = قيمة المسلَّم ناقص التحصيلات. مفيش فواتير لسه،
     فالمسلَّم × سعر القطعة هو المستحق، ومدفوعات العملاء بتتخصم منه. */
  const deliveredValue = orders.reduce(
    (s, o) => s + Number(o.delivered_quantity || 0) * Number(o.piece_price || 0), 0);
  const receivables = Math.max(0, deliveredValue - collectedFromCustomers);

  /* المراحل المتأخرة: ميعادها فات والمقبول لسه أقل من المطلوب. */
  const late = stages
    .filter((s) => s.due_date && daysBetween(s.due_date, todayISO()) > 0)
    .filter((s) => Number(s.accepted_qty) < Number(s.cut_quantity || 0))
    .map((s) => ({ ...s, lateDays: daysBetween(s.due_date, todayISO()) }))
    .sort((a, b) => b.lateDays - a.lateDays);

  const byOrder = new Map(orders.map((o) => [o.id, o]));

  const quick = [
    can('production.assignment.create') ? `<a class="btn btn-ghost" href="#foreman">
        ${btnIcon('package', 'تسليم واستلام')}</a>` : '',
    can('production.order.create') ? `<a class="btn btn-primary" href="#order-new">
        ${btnIcon('scissors', 'أمر جديد')}</a>` : '',
    can('inventory.view') ? `<a class="btn btn-ghost" href="#warehouse">
        ${btnIcon('store', 'استلام قماش')}</a>` : '',
  ].filter(Boolean).join('');

  app.innerHTML = `
    ${pageHead(`أهلاً ${PROFILE?.display_name || ''}`, `النهارده ${dateAr(todayISO())}`, quick)}

    <div class="kpis">
      <div class="kpi"><div class="lbl">أوامر مفتوحة</div>
        <div class="val">${num(open.length)}</div></div>
      <div class="kpi"><div class="lbl">قطع في الأوامر المفتوحة</div>
        <div class="val">${num(openPieces)}</div></div>
      <div class="kpi"><div class="lbl">مستحقات على العملاء</div>
        <div class="val">${amount(receivables)}</div></div>
      ${can('account.view') ? `<div class="kpi"><div class="lbl">رصيد الخزنة والبنوك</div>
        <div class="val">${amount(cash)}</div></div>` : ''}
      ${can('worker.financial.view') ? `<div class="kpi"><div class="lbl">مستحق للصنايعية</div>
        <div class="val">${amount(due)}</div></div>` : ''}
    </div>

    ${late.length ? `<section class="card">
        <div class="alerts-head"><h2 style="margin:0">تنبيهات</h2></div>
        <div class="alerts-grid">
          <div class="alert-box">
            <h3>مراحل متأخرة (${num(late.length)})</h3>
            <ul>
              ${late.slice(0, 8).map((s) => {
          const o = byOrder.get(s.order_id);
          const label = `<b dir="ltr">${esc(o?.code || '')}</b>
                  — ${esc(s.name_ar)}: <span class="num">${num(s.accepted_qty)}</span>
                  من <span class="num">${num(s.cut_quantity)}</span>
                  — متأخرة <span class="num">${num(s.lateDays)}</span> يوم`;
          return `<li>${gate('production.order.view',
            `<a href="#order/${esc(s.order_id)}">${label}</a>`, label)}</li>`;
        }).join('')}
            </ul>
          </div>
        </div>
      </section>` : ''}

    <div class="hsplit">
      <section class="card">
        <div class="card-head">
          <h2>تقدّم الأوامر المفتوحة</h2>
          ${gate('production.order.view', '<a class="link" href="#orders">كل الأوامر</a>')}
        </div>
        ${open.length ? `<div class="ogrid">
          ${open.slice(0, 6).map((o) => {
          const pct = Number(o.quantity) ? Math.round(Number(o.cut_quantity) / Number(o.quantity) * 100) : 0;
          return gate('production.order.view',
            `<a class="card order-card" href="#order/${esc(o.id)}">`,
            '<div class="card order-card">') + `
              <div class="order-card-top">
                <div class="order-card-title"><span dir="ltr">${esc(o.code)}</span>
                  <span>— ${esc(o.customer_name)} — ${esc(o.model_name || '')}</span></div>
                <div class="order-card-meta">
                  <span class="num">${num(o.cut_quantity)}</span> /
                  <span class="num">${num(o.quantity)}</span> اتقص${o.due_date
                    ? `<span class="ms">التسليم ${dateAr(o.due_date)}</span>` : ''}
                </div>
              </div>
              <div class="order-card-bar">
                <div class="bar" style="flex:1"><i style="width:${pct}%"></i></div>
                <span class="num pct">${pct}%</span>
              </div>
            ` + (can('production.order.view') ? '</a>' : '</div>');
        }).join('')}
        </div>` : emptyState('box', 'مفيش أوامر مفتوحة', 'ابدأ بأمر جديد من الزرار فوق')}
      </section>

      <section class="card">
        <div class="card-head">
          <h2>إنتاج كل صنايعي (من ${dateAr(since)})</h2>
        </div>
        ${(() => {
          const rows = workers.filter((w) => w.kind === 'worker' && Number(w.accepted_total) > 0);
          if (!rows.length) return emptyState('worker', 'مفيش شغل اتسلّم الأسبوع ده', 'الاستلام من شاشة رئيس العمال');
          return tbl([
            { label: 'الصنايعي', render: (r) => `<a class="link" href="#worker/${r.id}">${esc(r.name)}</a>` },
            { label: 'مقبول', num: true, render: (r) => num(r.accepted_total) },
            { label: 'مرفوض', num: true, render: (r) => num(r.rejected_total) },
            { label: 'الأجر', num: true, render: (r) => amount(r.earned_total) },
          ], rows, 'مفيش شغل');
        })()}
      </section>
    </div>`;
}

/* ============================================================================
