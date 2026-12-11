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
const daysBetween = (from, to) => {
  if (!from) return 0;
  const a = new Date(String(from).slice(0, 10) + 'T00:00:00');
  const b = new Date(String(to).slice(0, 10) + 'T00:00:00');
  return Math.floor((b - a) / 86400000);
};

async function pageHome() {
  loading();
  const since = weekStart();
  const po = can('production.order.view');
  const cf = can('customer.financial.view');
  const wp = can('worker.profile.view');
  const wf = can('worker.financial.view');
  const av = can('account.view');
  const sf = can('supplier.view');
  const [orders, workers, accounts, balances, suppliers] = await Promise.all([
    po ? view('orders', { status: 'open' }) : Promise.resolve([]),
    (wp || wf) ? view('workers') : Promise.resolve([]),
    av ? view('accounts') : Promise.resolve([]),
    cf ? view('customer_accounts') : Promise.resolve([]),
    sf ? view('suppliers') : Promise.resolve([]),
  ]);
  // The dashboard only needs open orders; do not fetch every closed order.
  const open = po ? orders : [];
  const due = wf ? workers.reduce((s, w) => s + Number(w.remaining_due), 0) : null;
  const cash = av ? accounts.reduce((s, a) => s + Number(a.balance), 0) : null;
  const receivables = cf ? balances.reduce((s, c) => s + Number(c.outstanding_balance || 0), 0) : null;
  const supplierDue = sf ? suppliers.reduce((s, x) => s + Number(x.outstanding_balance || 0), 0) : null;
  /* كل مربع بيودّي لتفاصيله: الضغطة بتنقّل لشاشة التفاصيل بس لو معاك
     صلاحيتها، وغير كده المربع بيفضل ثابت زي ما هو. */
  const cards = [];
  if (po) cards.push(['أوامر مفتوحة', num(open.length), '#orders', 'production.order.view'], ['قطع في الأوامر المفتوحة', num(open.reduce((s, o) => s + Number(o.quantity), 0)), '#orders', 'production.order.view']);
  if (cf) cards.push(['مستحقات على العملاء', amount(receivables), '#customers', 'customer.view']);
  if (sf) cards.push(['مستحقات للموردين', amount(supplierDue), '#suppliers', 'supplier.view']);
  if (av) cards.push(['رصيد الخزنة والبنوك', amount(cash), '#accounts', 'account.view']);
  if (wf) cards.push(['مستحق للصنايعية', amount(due), '#worker-pay', 'worker.payment.create']);
  const quickBtns = [
    can('production.assignment.create') ? `<a class="btn btn-ghost" href="#foreman">${btnIcon('package', 'تسليم واستلام')}</a>` : '',
    can('production.order.create') ? `<a class="btn btn-primary" href="#order-new">${btnIcon('scissors', 'أمر جديد')}</a>` : '',
    can('inventory.view') ? `<a class="btn btn-ghost" href="#warehouse">${btnIcon('store', 'استلام قماش')}</a>` : '',
  ].join('');
  const quick = quickBtns ? `<div class="home-quick">${quickBtns}</div>` : '';
  const progress = po ? `<section class="card"><div class="card-head"><h2>تقدّم الأوامر المفتوحة</h2>${gate('production.order.view', '<a class="link" href="#orders">كل الأوامر</a>')}</div>
    ${open.length ? `<div class="ogrid">${open.slice(0, 6).map(o => {
      const delivered = Number(o.delivered_quantity || o.delivered || 0);
      const pct = Number(o.quantity) ? Math.max(0, Math.min(100, Math.round(delivered / Number(o.quantity) * 100))) : 0;
      return gate('production.order.view', `<a class="card order-card" href="#order/${esc(o.id)}">`, '<div class="card order-card">') + `<div class="order-card-top">
        <div class="order-card-title"><span dir="ltr">${esc(o.code)}</span><span>— ${esc(o.customer_name)} — ${esc(o.model_name || '')}</span></div>
        <div class="order-card-meta"><span class="num">${num(delivered)}</span> / <span class="num">${num(o.quantity)}</span> اتسلّم
        ${o.due_date ? `<span class="ms">التسليم ${dateAr(o.due_date)}</span>` : ''}</div></div>
        <div class="order-card-bar"><div class="bar" style="flex:1"><i style="width:${pct}%"></i></div><span class="num pct">${pct}%</span></div>` + (can('production.order.view') ? '</a>' : '</div>');
    }).join('')}</div>` : emptyState('box', 'مفيش أوامر مفتوحة')}</section>` : '';
  const production = wp ? `<section class="card"><div class="card-head"><h2>إنتاج الصنايعية (من ${dateAr(since)})</h2></div>
    ${(() => {
      const rows = workers.filter(w => w.kind === 'worker' && Number(w.accepted_total) > 0);
      const cols = [
        {label:'الصنايعي',render:r=>can('employee.view') ? `<a class="link" href="#worker/${r.id}">${esc(r.name)}</a>` : esc(r.name)},
        {label:'مقبول',num:true,render:r=>num(r.accepted_total)},
        {label:'مرفوض',num:true,render:r=>num(r.rejected_total)},
      ];
      if (wf) cols.push({label:'الأجر',num:true,render:r=>amount(r.earned_total)});
      return rows.length ? tbl(cols, rows, 'مفيش شغل') : emptyState('worker', 'مفيش شغل اتسلّم الأسبوع ده');
    })()}</section>` : '';
  app.innerHTML = `${pageHead(`أهلاً ${PROFILE?.display_name || ''}`, `النهارده ${dateAr(todayISO())}`, quick)}
    ${cards.length ? `<div class="kpis">${cards.map(([label, value, href, perm]) => {
      const inner = `<div class="lbl">${label}</div><div class="val">${value}</div>`;
      return href && can(perm)
        ? `<a class="kpi kpi-link" href="${href}">${inner}<span class="kpi-link-hint">اضغط للتفاصيل</span></a>`
        : `<div class="kpi">${inner}</div>`;
    }).join('')}</div>` : ''}
    ${progress}${production}`;
}/* ============================================================================
