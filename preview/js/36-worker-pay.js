/*
   صرف أجور الصنايعية
   ==========================================================================
   شاشة الصرف المستقلة: تختار الصنايعي، تشوف إيصالاته المفتوحة، وتصرف.

   ليه شاشة مش زرار: الزرار السريع في شاشة الصنايعية كان بيصرف بـrpc_post_cash
   اللي بيطلّع الفلوس من الخزنة وبس — مفيش صف في worker_payments، والمستحق
   بيفضل زي ما هو. يعني الصنايعي يتصرف له مرتين على نفس الشغل. الشاشة دي
   بتستخدم rpc_pay_worker اللي بيسجل الدفعة ويوزّعها على الإيصالات.

   الصرف على إيصالات محددة هو الأصل للشغل بالقطعة: الدفعة من غير توزيع سلفة،
   والسلفة مش بتقفل إيصال — فبتفضل مستحقة تاني. الصنايعي بالراتب (شهري/يومي)
   مالوش إيصالات، فبيتصرف له على المستحق المحسوب من التعاقد والحضور.
   ========================================================================== */

/* مفتاح الصرف payKey معرّف في النواة المشتركة (00-core.js): تشغيل مرتبات
   الشهر في شاشة الصنايعية بيحتاجه من غير ما تكون شاشة صرف الأجور اتفتحت. */

/* ترتيب الحالات: المعتمد الأول وفيه الصرف، بعده المسلّم المستني اعتماد،
   وبعده الشغل اللي لسه في إيد الصنايعي. */
const WORKER_PAY_TABS = [
  ['approved', 'تم اعتماده'],
  ['submitted', 'تم تسليمه'],
  ['holding', 'لسه في إيد الصنايعي'],
];

/* التقسيم الأول حسب طريقة الحساب: القطعة من قالب الإنتاج، والثابت راتب. */
const PAY_KIND_TABS = [
  ['piece', 'بتتحاسب بالقطعة'],
  ['fixed', 'بتتحاسب راتب'],
];
const FIXED_BASIS_AR = {
  weekly: 'راتب أسبوعي ثابت', monthly: 'راتب شهري ثابت', daily: 'أجر يومي ثابت',
};

/* توزيع الدفعة على الإيصالات المختارة. بدون إيصالات (الراتب الثابت) ترجع
   توزيعًا فارغًا، وده الفرق بين دفعة صحيحة وخطأ «المبلغ أكبر من المختار». */
/* تفصيل الأجر: المسجّل، والمسدد، والسلف اللي اتخصمت. الشاشة كانت بتعرض
   «المتبقي» بس، فصنايعي واخد سلفة كان الأجر بيبان أقل من حقيقته — السلفة
   متخصومة فعلًا في القاعدة، بس مفيش سطر بيقول كده. */
function workerPayBreakdown(rows) {
  const sum = (key) => (rows || []).reduce((total, row) => total + Number(row[key] || 0), 0);
  const earned = sum('amount');
  const settled = sum('paid_amount');
  const advance = sum('advance_applied');
  return {
    earned, settled, advance,
    remaining: Math.max(0, Number((earned - settled - advance).toFixed(2))),
  };
}

function allocateWorkerPayment(openReceipts, picked, amt) {
  if (!openReceipts.length) return { lines: [], left: 0 };
  let left = amt;
  const lines = [];
  picked.forEach((c) => {
    if (left <= 0.005) return;
    const open = Number(c.dataset.open || 0);
    const take = Math.min(open, left);
    if (take > 0.005) {
      lines.push({ receipt_id: c.dataset.receipt, amount: Number(take.toFixed(2)) });
      left = Number((left - take).toFixed(2));
    }
  });
  return { lines, left };
}

async function pageWorkerPay() {
  if (!can('worker.payroll.view')) {
    app.innerHTML = `${pageHead('صرف الأجور', 'الشاشة دي متاحة للمستخدمين المصرح لهم بإدارة الأجور فقط.')}
      <section class="card"><p class="hint">مش معاك صلاحية عرض سجل صرف الأجور.</p></section>`;
    return;
  }
  loading();
  /* جاي من زرار صرف جنب صنايعي؟ نبدأ من «تم اعتماده» اللي فيه الصرف. */
  if (window.__workerPayEmp) window.__workerPayTab = 'approved';
  if (!WORKER_PAY_TABS.some(([k]) => k === window.__workerPayTab)) window.__workerPayTab = 'approved';
  const tab = window.__workerPayTab;
  /* أي مصدر يفشل، الصفحة لازم تقول — مش تعرض صفر. صفر كاذب في شاشة فلوس
     أسوأ من رسالة خطأ، لأن المستخدم بيصرف على أساسه. */
  const [workers, receipts, payments, submissions, queueRes, payTerms] = await Promise.all([
    view('workers'),
    view('worker_receipts'),
    table('worker_payments', { order: 'payment_date.desc' }).catch(() => []),
    view('work_submissions').catch(() => []),
    view('bundle_queue').then((rows) => ({ rows, ok: true })).catch(() => ({ rows: [], ok: false })),
    table('employee_pay_terms', { order: 'effective_from.desc' }).catch(() => []),
  ]);

  const payDateFilter = window.__workerPayDateFilter || (window.__workerPayDateFilter = { from: '', to: '', period: '', offset: 0 });
  const inPayPeriod = (row, key) => inRange(row[key], payDateFilter.from, payDateFilter.to);
  const shownSubmissions = submissions.filter((row) => inPayPeriod(row, 'submit_date'))
    .slice().sort((a, b) => String(b.submit_date || '').localeCompare(String(a.submit_date || '')));
  const shownReceipts = receipts.filter((row) => inPayPeriod(row, 'receipt_date'))
    .slice().sort((a, b) => String(b.receipt_date || '').localeCompare(String(a.receipt_date || '')));
  const due = workers.filter((w) => Number(w.remaining_due) > 0);
  const totalDue = due.reduce((s, w) => s + Number(w.remaining_due), 0);
  /* العدد واحد بياخد صيغة مفرد، وإلا المستخدم بيشوف «صنايعية» فوق رقم 1. */
  const dueWorkersLabel = due.length === 1 ? 'صنايعي ليه مستحق' : 'صنايعية ليهم مستحقات';
  const dueWorkersPhrase = due.length === 1 ? 'صنايعي واحد ليه مستحق' : `${num(due.length)} صنايعي ليهم مستحقات`;
  /* الإيصالات اللي بتتفتح في نوافذ الصرف هي اللي ظاهرة بالفترة الحالية بس،
     زي جدول المعتمد بالضبط — وإلا نافذة الصرف تعرض شغل بره الفترة المختارة. */
  const openByEmp = new Map();
  shownReceipts.forEach((r) => {
    if (!openByEmp.has(r.employee_id)) openByEmp.set(r.employee_id, []);
    openByEmp.get(r.employee_id).push(r);
  });

  const recent = payments.filter((payment) => ['active', 'void'].includes(payment.status) && inPayPeriod(payment, 'payment_date'))
    .slice().sort((a, b) => String(b.payment_date || '').localeCompare(String(a.payment_date || ''))).slice(0, 25);
  /* worker_payments فيها employee_id بس. من غير الخريطة دي الجدول بيعرض
     UUID، والاسم موجود في workers اللي اقرأناه فوق بالفعل. */
  const nameById = new Map(workers.map((w) => [w.id, w.name]));
  /* نوع أجر كل صنايعي من أحدث شرط ساري — الشاشة بتفرّق بيه بين تاب القطعة وتاب الرواتب. */
  /* زي السيرفر بالضبط: أحدث شرط ساري بتاريخ النهارده أو قبله بس. شرط
     مستقبلي لسه ما بدأش ما يغيّرش تصنيف النهارده، ومن غير شرط ساري
     الصنايعي بالقطعة من قالب الإنتاج (نفس افتراض fn_worker_due). */
  const termByEmp = new Map();
  (payTerms || []).slice()
    .sort((a, b) => String(b.effective_from || '').localeCompare(String(a.effective_from || ''))
      || String(b.created_at || '').localeCompare(String(a.created_at || '')))
    .forEach((t) => {
      if (!termByEmp.has(t.employee_id) && String(t.effective_from || '').slice(0, 10) <= todayIso()) {
        termByEmp.set(t.employee_id, t);
      }
    });
  /* من غير شرط متسجل = بالقطعة من قالب الإنتاج (نفس افتراض حساب المستحق). */
  const basisOf = (w) => (termByEmp.get(w.id) || {}).pay_basis || 'piece';
  if (!PAY_KIND_TABS.some(([k]) => k === window.__workerPayKind)) window.__workerPayKind = 'piece';
  if (window.__workerPayEmp) {
    const w0 = workers.find((x) => x.id === window.__workerPayEmp);
    window.__workerPayKind = w0 && basisOf(w0) !== 'piece' ? 'fixed' : 'piece';
  }
  const payKind = window.__workerPayKind;
  /* الشغل الجاري: تعيين مفتوح بصنايعي ولسه ما سلّمهوش (من غير تسليم منتظر). */
  const holding = (queueRes.rows || []).filter((r) => r.open_assignment && r.current_holder && !r.submission_id);
  /* أصحاب الرواتب الثابتة ليهم تاب لوحدهم في الشاشة دي. */
  const fixedDue = due.filter((w) => basisOf(w) !== 'piece')
    .slice().sort((a, b) => Number(b.remaining_due) - Number(a.remaining_due));

  /* الضغط على مربع مؤشر بيفتح تفاصيل الرقم: المستحق على مين بالظبط،
     ومستني الاعتماد متقسم على أنهي تسليمات (نفس جدول التاب). */
  const openKpiDetails = (kind) => {
    document.querySelectorAll('.kpi-details-mask').forEach((m) => m.remove());
    const isPending = kind === 'pending';
    const body = isPending ? submittedTable() : tbl([
      { label: 'الكود', render: (w) => `<span class="mono">${esc(w.code)}</span>` },
      { label: 'الصنايعي', render: (w) => esc(w.name) },
      { label: 'الوظيفة', render: (w) => esc(w.job_title || '—') },
      { label: 'المستحق', num: true, render: (w) => amount(w.remaining_due) },
      { label: 'إيصالات مفتوحة', num: true, render: (w) => { const n = (openByEmp.get(w.id) || []).length; return n ? num(n) : 'راتب'; } },
    ], [...due].sort((a, b) => Number(b.remaining_due) - Number(a.remaining_due)),
      'مفيش مستحقات.', null, [['', '<b>الإجمالي</b>', '', `<b>${amount(totalDue)}</b>`, '']]);
    const title = isPending ? 'تفاصيل «مستني اعتماد»'
      : kind === 'dueTotal' ? 'تفاصيل إجمالي المستحق' : `تفاصيل «${dueWorkersLabel}»`;
    const mask = document.createElement('div');
    mask.className = 'mask kpi-details-mask';
    mask.innerHTML = `<div class="modal modal-wide"><div class="modal-head"><h3>${title}</h3><button type="button" class="modal-x" data-close aria-label="إغلاق">✕</button></div>${body}<div class="acts"><button type="button" class="btn btn-ghost" data-close>إغلاق</button></div></div>`;
    openMask(mask);
    const close = () => mask.remove();
    mask.querySelectorAll('[data-close]').forEach((b) => { b.onclick = close; });
    mask.onclick = (e) => { if (e.target === mask) close(); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
  };

  const who = (r) => esc(r.employee_name || nameById.get(r.employee_id) || '—');

  const submittedTable = () => tbl([
    { label: 'الشنطة', render: (s) => `<span class="mono">${esc(s.bundle_code)}</span>` },
    { label: 'الصنايعي', render: who },
    { label: 'المرحلة', render: (s) => esc(s.stage_name || stageAr(s.stage_code)) },
    { label: 'سلّم', num: true, render: (s) => num(s.submitted_qty) },
    { label: 'متوقّع', num: true, render: (s) => amount(s.expected_amount) },
    { label: 'تاريخ التسليم', render: (s) => esc(dateAr(s.submit_date)) },
  ], shownSubmissions, 'مفيش شغل مستني اعتماد — بيظهر هنا لما الصنايعي يسلّمه، وبيبقى فلوس لما يتعتمد.');

  /* سطر واحد لكل صنايعي بإجمالي معتمده المفتوح في الفترة المعروضة،
     والتفاصيل بالإيصالات بتتفتح من السطر نفسه. */
  const approvedGroups = () => {
    const byEmp = new Map();
    shownReceipts.forEach((r) => {
      if (!(Number(r.open_amount) > 0)) return;
      if (!byEmp.has(r.employee_id)) {
        byEmp.set(r.employee_id, {
          empId: r.employee_id,
          name: r.employee_name || nameById.get(r.employee_id) || '—',
          receipts: [], total: 0, lastDate: '',
        });
      }
      const g = byEmp.get(r.employee_id);
      g.receipts.push(r);
      g.total += Number(r.open_amount || 0);
      if (String(r.receipt_date || '') > g.lastDate) g.lastDate = String(r.receipt_date || '');
    });
    return [...byEmp.values()].sort((a, b) => b.total - a.total);
  };

  const approvedTable = () => tbl([
    { label: 'الصنايعي', render: (g) => `<button type="button" class="link emp-details" data-emp="${esc(g.empId)}"><b>${esc(g.name)}</b></button>` },
    { label: 'إيصالات مفتوحة', num: true, render: (g) => num(g.receipts.length) },
    { label: 'إجمالي المعتمد المفتوح', num: true, render: (g) => amount(g.total) },
    { label: 'آخر معتمد', render: (g) => esc(dateAr(g.lastDate)) },
    /* الصرف من سطر الصنايعي بيفتح نافذة الصرف الحالية على كل إيصالاته. */
    { label: '', render: (g) => `<button type="button" class="btn btn-primary btn-sm pay-group" data-emp="${esc(g.empId)}" data-name="${esc(g.name)}">صرف</button>` },
  ], approvedGroups(), 'مفيش فلوس معتمدة مفتوحة للصرف. المستحق بيتكوّن لما رئيس العمال يعتمد شغل الصنايعي.', null, null, { tbodyId: 'approvedGroupsRows' });

  /* تفاصيل الشغل المعتمد لصنايعي واحد: إيصالاته المفتوحة بالشنطة والمرحلة،
     وصرف على إيصال واحد أو على الكل من نفس نافذة الصرف الحالية. */
  const openApprovedDetails = (empId) => {
    document.querySelectorAll('.approved-details-mask').forEach((m) => m.remove());
    const w = workers.find((x) => x.id === empId);
    if (!w) return;
    const list = shownReceipts.filter((r) => r.employee_id === empId && Number(r.open_amount) > 0)
      .slice().sort((a, b) => String(b.receipt_date || '').localeCompare(String(a.receipt_date || '')));
    const total = list.reduce((s, r) => s + Number(r.open_amount || 0), 0);
    const mask = document.createElement('div');
    mask.className = 'mask approved-details-mask';
    mask.innerHTML = `<div class="modal modal-wide">
      <div class="modal-head"><h3>الشغل المعتمد — ${esc(w.name)}</h3><button type="button" class="modal-x" data-close aria-label="إغلاق">✕</button></div>
      <p class="hint">إيصالات الشغل المعتمد المفتوحة لحد دلوقتي. «صرف الإيصال ده بس» بيفتح نافذة الصرف على الإيصال نفسه، و«صرف الكل» بيفتحها على كل الإيصالات.</p>
      ${tbl([
        { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
        { label: 'المرحلة', render: (r) => esc(r.stage_name || stageAr(r.stage_code)) },
        { label: 'مقبول', num: true, render: (r) => num(r.accepted) },
        { label: 'متبقي', num: true, render: (r) => amount(r.open_amount) },
        { label: 'التاريخ', render: (r) => esc(dateAr(r.receipt_date)) },
        { label: '', render: (r) => `<button type="button" class="btn btn-primary btn-sm pay-detail-receipt" data-receipt="${esc(r.id)}">صرف الإيصال ده بس</button>` },
      ], list, 'مفيش إيصالات معتمدة مفتوحة.', null, [['', '', '', '<b>الإجمالي</b>', `<b>${amount(total)}</b>`, '']])}
      <div class="acts">
        <button type="button" class="btn btn-primary" data-pay-all>صرف الكل (${amount(total)})</button>
        <button type="button" class="btn btn-ghost" data-close>إغلاق</button>
      </div>
    </div>`;
    openMask(mask);
    const close = () => mask.remove();
    mask.querySelectorAll('[data-close]').forEach((b) => { b.onclick = close; });
    mask.onclick = (e) => { if (e.target === mask) close(); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
    mask.querySelector('[data-pay-all]').onclick = () => {
      close();
      openPayWorker(w.id, w.name, openByEmp.get(w.id) || [], Number(w.remaining_due));
    };
    mask.querySelectorAll('.pay-detail-receipt').forEach((btn) => {
      btn.onclick = () => {
        close();
        openPayWorker(w.id, w.name, openByEmp.get(w.id) || [], Number(w.remaining_due), btn.dataset.receipt);
      };
    });
  };

  const holdingTable = () => tbl([
    { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
    { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
    { label: 'الصنايعي', render: (r) => esc(r.current_holder || '—') },
    { label: 'المرحلة', render: (r) => esc(r.stage_name || stageAr(r.stage_code)) },
    { label: 'العدد', num: true, render: (r) => num(r.open_quantity) },
    { label: 'الحالة', render: () => '<span class="chip">لسه في إيده</span>' },
  ], holding, queueRes.ok
    ? 'مفيش شغل لسه في إيد صنايعي دلوقتي — كله اتسلّم أو اتعتمد.'
    : 'تعذّر تحميل الشغل الجاري دلوقتي. جرّب تحديث الصفحة.');

  const approvedContent = `<p class="hint">سطر لكل صنايعي بإجمالي معتمده المفتوح — دوس الاسم أو السطر نفسه لعرض تفاصيل إيصالاته، وزرار «صرف» بيفتح نافذة الصرف.</p>`
    + approvedTable();

  /* تاب الرواتب: سطر لكل واحد بياخد راتب ثابت، مستحقه من التعاقد أو
     الحضور، وصرفه من نفس نافذة الصرف من غير جدول إيصالات قطعة. */
  const fixedContent = `<p class="hint">الناس دول بيتحاسبوا راتب ثابت (أسبوعي/يومي/شهري) — مستحقهم من التعاقد أو الحضور، وبيتصرف لهم من زرار «صرف».</p>`
    + tbl([
      { label: 'الصنايعي', render: (w) => `<b>${esc(w.name)}</b> <span class="mono hint">${esc(w.code)}</span>` },
      { label: 'نوع الأجر', render: (w) => esc(FIXED_BASIS_AR[basisOf(w)] || basisOf(w)) },
      { label: 'الوظيفة', render: (w) => esc(w.job_title || '—') },
      { label: 'المستحق', num: true, render: (w) => amount(w.remaining_due) },
      { label: '', render: (w) => `<button type="button" class="btn btn-primary btn-sm pay-fixed" data-emp="${esc(w.id)}" data-name="${esc(w.name)}">صرف</button>` },
    ], fixedDue, 'مفيش رواتب ثابتة مستحقة دلوقتي — بتظهر هنا لما يستحق لحد راتب أسبوعي أو يومي أو شهري.');

  app.innerHTML = `
    ${pageHead('صرف الأجور', dueWorkersPhrase)}
    <div class="period-btns" role="group" aria-label="فترة سجل الأجور">
      ${datePeriodButtons(payDateFilter.period || '', false, payDateFilter.from, payDateFilter.to)}
      <button class="btn btn-sm btn-ghost" id="workerPayDateClear" type="button">مسح الفترة</button>
    </div>
    <div class="period-dates">
      <label><span class="label">من</span><input class="input date-in" id="workerPayFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(payDateFilter.from))}"></label>
      <label><span class="label">إلى</span><input class="input date-in" id="workerPayTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(payDateFilter.to))}"></label>
    </div>
    <div class="kpi-row">
      ${[['dueTotal', 'إجمالي المستحق', amount(totalDue)], ['dueWorkers', dueWorkersLabel, num(due.length)], ['pending', 'مستني اعتماد', num(shownSubmissions.length)]]
        .map(([k, l, v]) => `<button type="button" class="kpi kpi-link" data-kpi="${k}" style="text-align:start"><span class="lbl" style="display:block">${l}</span><span class="val" style="display:block">${v}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>`).join('')}
    </div>

    <section class="card">
      <div class="card-head">
        <h2>الشغل والأجور</h2>
      </div>
      <div style="margin-bottom:12px">
        ${segFilter('worker-pay-kind', PAY_KIND_TABS, payKind)}
      </div>

      ${payKind === 'fixed' ? fixedContent : `
      <div style="margin-bottom:16px">
        ${segFilter('worker-pay', WORKER_PAY_TABS, tab)}
      </div>

      ${tab === 'submitted'
        ? '<p class="hint">الصنايعي سلّم الشغل ولسه مستني اعتماد رئيس العمال — ما اتصرفش عليه حاجة لحد ما يتعتمد في تبويب «تم اعتماده».</p>' + submittedTable()
        : tab === 'holding'
        ? '<p class="hint">الشغل ده لسه في إيد الصنايعي وما سلّمهوش — لسه ما بقاش فلوس، ومفيهوش صرف. الحالة الجارية مش بتتفلتر بفترة التاريخ فوق.</p>' + holdingTable()
        : approvedContent}`}
    </section>

    <section class="card">
      <div class="card-head"><h2>آخر عمليات الصرف</h2></div>
      ${recent.length ? `<div class="tbl-wrap">
        <table class="tbl">
          <thead><tr><th>الكود</th><th>الصنايعي</th><th>المبلغ</th><th>التاريخ</th><th>الحالة</th><th>سبب الإلغاء</th><th>ملاحظة</th></tr></thead>
          <tbody>
            ${recent.map((p) => `<tr>
              <td><span class="mono">${esc(p.code)}</span></td>
              <td>${esc(nameById.get(p.employee_id) || '—')}</td>
              <td class="num">${amount(p.amount)}</td>
              <td>${esc(dateAr(p.payment_date))}</td>
              <td>${p.status === 'void' ? 'ملغاة' : 'سارية'}</td>
              <td>${esc(p.void_reason || '—')}</td>
              <td>${esc(p.notes || '—')}</td>
            </tr>`).join('')}
          </tbody>
        </table>
      </div>` : '<p class="hint">مفيش عمليات صرف مسجلة.</p>'}
    </section>`;

  /* صرف سطر الصنايعي في المعتمد: نافذة الصرف الحالية على كل إيصالاته. */
  app.querySelectorAll('.pay-group').forEach((btn) => {
    btn.onclick = () => {
      const w = workers.find((x) => x.id === btn.dataset.emp);
      openPayWorker(btn.dataset.emp, btn.dataset.name,
        openByEmp.get(btn.dataset.emp) || [], Number(w ? w.remaining_due : 0));
    };
  });

  /* صرف راتب ثابت: نفس النافذة من غير إيصالات قطعة. */
  app.querySelectorAll('.pay-fixed').forEach((btn) => {
    btn.onclick = () => {
      const w = workers.find((x) => x.id === btn.dataset.emp);
      openPayWorker(btn.dataset.emp, btn.dataset.name, [], Number(w ? w.remaining_due : 0));
    };
  });

  /* السطر نفسه والاسم بيفتحوا تفاصيل الشغل المعتمد للصنايعي. */
  app.querySelectorAll('.emp-details').forEach((btn) => {
    btn.onclick = () => openApprovedDetails(btn.dataset.emp);
  });
  const grpBody = document.querySelector('#approvedGroupsRows');
  if (grpBody) {
    const groupsNow = approvedGroups();
    [...grpBody.querySelectorAll('tr')].forEach((tr, i) => {
      const g = groupsNow[i];
      if (!g) return;
      tr.style.cursor = 'pointer';
      tr.onclick = (e) => {
        if (e.target.closest('button')) return;
        openApprovedDetails(g.empId);
      };
    });
  }

  app.querySelectorAll('[data-kpi]').forEach((el) => { el.onclick = () => openKpiDetails(el.dataset.kpi); });

  /* الصرف جاي من قائمة الصنايعية لصنايعي بعينه: نفتح نافذة صرفه على طول
     بدل ما المحاسب يدور عليه تاني في الشاشة العامة. */
  if (window.__workerPayEmp) {
    const empId = window.__workerPayEmp;
    window.__workerPayEmp = '';
    const w = due.find((x) => x.id === empId);
    if (w) openPayWorker(w.id, w.name, basisOf(w) === 'piece' ? (openByEmp.get(w.id) || []) : [], Number(w.remaining_due));
  }

  const applyWorkerPayDates = (from, to) => {
    payDateFilter.from = from || ''; payDateFilter.to = to || ''; payDateFilter.period = '';
    pageWorkerPay();
  };
  onDateRangeFilter('#workerPayFrom', '#workerPayTo', applyWorkerPayDates);
  app.querySelectorAll('[data-range-kind]').forEach((button) => {
    button.onclick = () => {
      const kind = button.dataset.rangeKind;
      payDateFilter.offset = payDateFilter.period === kind ? Number(payDateFilter.offset || 0) + 1 : 0;
      payDateFilter.period = kind;
      [payDateFilter.from, payDateFilter.to] = datePeriodRange(kind, payDateFilter.offset);
      pageWorkerPay();
    };
  });
  $('#workerPayDateClear').onclick = () => {
    payDateFilter.from = ''; payDateFilter.to = ''; payDateFilter.period = ''; payDateFilter.offset = 0;
    pageWorkerPay();
  };

  bindSeg('worker-pay', (v) => { window.__workerPayTab = v; pageWorkerPay(); });
  bindSeg('worker-pay-kind', (v) => { window.__workerPayKind = v; pageWorkerPay(); });
}

/* نافذة الصرف. الإيصالات المفتوحة قدام المستخدم لو فيه، وكل واحد عليه متبقي.
   الصنايعي بالراتب مالوش إيصالات — بيتصرف له على المستحق كله، والمبلغ
   الافتراضي هو المستحق زي ما الشاشة عرضته. */
function openPayWorker(employeeId, name, openReceipts, due, preselectReceiptId) {
  const accounts = META.accounts || [];
  const totalOpen = openReceipts.reduce((s, r) => s + Number(r.open_amount || 0), 0);
  const cap = openReceipts.length ? totalOpen : Number(due || 0);
  /* الصرف من المعتمد: تعليم افتراضي على الإيصال المداس بس. */
  const preReceipt = preselectReceiptId ? openReceipts.find((r) => r.id === preselectReceiptId) : null;
  const initialAmt = preReceipt ? Number(preReceipt.open_amount || 0) : cap;

  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal modal-wide">
    <div class="modal-head">
      <h3>صرف أجر — ${esc(name)}</h3>
      <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
    </div>

    <p class="hint">${openReceipts.length
    ? 'المبلغ اللي هيتصرف بيتوزّع على الإيصالات المختارة. اللي تسيبه مش مختار بيفضل مستحق على الحساب، ومش هيتدفع مرتين.'
    : 'مالوش إيصالات معتمدة مفتوحة لحد دلوقتي. المبلغ هيتسجل كدفعة على حسابه ويقلّل المستحق.'}</p>

    <div id="pwBreakdown" hidden></div>

    <div class="modal-grid two">
      <div class="field">
        <label class="label" for="pwAcct">الخزنة اللي هتدفع</label>
        <select class="input" id="pwAcct" required>
          <option value="">اختار…</option>
          ${accounts.map((a) => `<option value="${esc(a.id)}">${esc(a.name)}</option>`).join('')}
        </select>
      </div>
      <div class="field">
        <label class="label" for="pwDate">التاريخ</label>
        <input class="input date-in" id="pwDate" type="text" inputmode="numeric"
          autocomplete="off" dir="ltr" maxlength="10" placeholder="dd/mm/yyyy"
          value="${esc(formatDmy(todayISO()))}">
      </div>
    </div>

    ${openReceipts.length ? `<div class="field">
      <label class="label">الإيصالات المفتوحة</label>
      <div class="tbl-wrap">
        <table class="tbl">
          <thead><tr>
            <th><input type="checkbox" id="pwAll"${preReceipt ? '' : ' checked'}></th>
            <th>الشنطة</th><th>الأمر</th><th>المرحلة</th><th>متبقي</th>
          </tr></thead>
          <tbody>
            ${openReceipts.map((r) => `<tr>
              <td><input type="checkbox" class="pw-pick" data-receipt="${esc(r.id)}"
                data-open="${esc(r.open_amount)}"${!preReceipt || r.id === preReceipt.id ? ' checked' : ''}></td>
              <td><span class="mono">${esc(r.bundle_code)}</span></td>
              <td><span class="mono">${esc(r.order_code || '—')}</span></td>
              <td>${esc(r.stage_name || r.stage_code || '—')}</td>
              <td class="num">${amount(r.open_amount)}</td>
            </tr>`).join('')}
          </tbody>
          <tfoot><tr>
            <td colspan="4"><b>الإجمالي المختار</b></td>
            <td class="num"><b id="pwSum">${amount(initialAmt)}</b></td>
          </tr></tfoot>
        </table>
      </div>
    </div>` : ''}

    <div class="field">
      <label class="label" for="pwAmt">المبلغ المصروف</label>
      <input class="input" id="pwAmt" type="number" min="0.01" step="0.01"
        max="${Number(cap.toFixed(2))}" value="${Number(initialAmt.toFixed(2))}" required>
      <div class="hint">${openReceipts.length
    ? 'تقدر تصرف أقل من المختار — المتبقي بيفضل على الإيصال.'
    : `المستحق ${amount(cap)} — تقدر تصرف أقل، والباقي يفضل مستحق.`}</div>
    </div>

    <div class="field">
      <label class="label" for="pwNotes">ملاحظة</label>
      <input class="input" id="pwNotes" maxlength="200" placeholder="اختياري">
    </div>

    <div class="acts">
      <button type="submit" class="btn btn-primary">صرف</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  openMask(mask);
  /* التفصيل من كل إيصالات الصنايعي — مش من المعروض على الشاشة، لأن فلتر
     الفترة ممكن يخفي الإيصال اللي السلفة اتخصمت منه فيختفي الخصم. */
  const breakdownBox = mask.querySelector('#pwBreakdown');
  view('worker_receipts', { employee_id: employeeId }).then((rows) => {
    if (!mask.isConnected || !breakdownBox) return;
    const b = workerPayBreakdown(rows);
    if (!(b.advance > 0.005) && !(b.settled > 0.005)) return;
    breakdownBox.innerHTML = `<div class="field">
      <label class="label">تفصيل الأجر</label>
      <div class="tbl-wrap"><table class="tbl"><tbody>
        <tr><td>إجمالي الأجر المسجّل</td><td class="num">${amount(b.earned)}</td></tr>
        ${b.settled > 0.005 ? `<tr><td>مسدد قبل كده</td><td class="num">− ${amount(b.settled)}</td></tr>` : ''}
        ${b.advance > 0.005 ? `<tr><td>سلفة اتخصمت من الأجر</td><td class="num">− ${amount(b.advance)}</td></tr>` : ''}
        <tr><td><b>المتبقي المستحق</b></td><td class="num"><b>${amount(b.remaining)}</b></td></tr>
      </tbody></table></div>
      <div class="hint">السلفة بتتخصم تلقائيًا وقت تسجيلها، و«متبقي» في جدول الإيصالات هو الصافي بعد الخصم.</div>
    </div>`;
    breakdownBox.hidden = false;
  }).catch(() => {});

  const form = mask.querySelector('form');
  const close = () => mask.remove();
  const sumBox = form.querySelector('#pwSum');
  const amtBox = form.querySelector('#pwAmt');
  /* المفتاح ثابت طول ما النافذة مفتوحة: إعادة محاولة بعد قطع شبكة بنفس
     المدخلات بترجّع نفس الدفعة من السيرفر بدل دفعها مرتين. أي تغيير في
     المدخلات بيجدّده (نفس نمط شاشة الخزنة). */
  let payRequestKey = null;
  const resetPayKey = () => { payRequestKey = null; };
  form.addEventListener('input', resetPayKey);
  form.addEventListener('change', resetPayKey);

  /* المبلغ بيتظبط على مجموع المختار، لأن الدفعة لازم تساوي أو تقل عن اللي
     بتقفله. لو المستخدم عدّل المبلغ بنفسه، تعديله هو اللي يمشي. */
  const syncSum = () => {
    let sum = 0;
    form.querySelectorAll('.pw-pick').forEach((c) => {
      if (c.checked) sum += Number(c.dataset.open || 0);
    });
    if (sumBox) sumBox.innerHTML = amount(sum);
    amtBox.value = Number(sum.toFixed(2));
    return sum;
  };

  form.querySelectorAll('.pw-pick').forEach((c) => { c.onchange = syncSum; });
  const all = form.querySelector('#pwAll');
  if (all) {
    all.onchange = () => {
      form.querySelectorAll('.pw-pick').forEach((c) => { c.checked = all.checked; });
      syncSum();
    };
  }
  form.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });

  form.onsubmit = async (e) => {
    e.preventDefault();
    const acct = form.querySelector('#pwAcct').value;
    const amt = Number(amtBox.value || 0);
    const picked = [...form.querySelectorAll('.pw-pick')].filter((c) => c.checked);

    if (!acct) { notifyErr('اختار الخزنة اللي هتدفع'); return; }
    if (!(amt > 0)) { notifyErr('المبلغ لازم يكون أكبر من صفر'); return; }
    if (amt > cap + 0.005) {
      notifyErr(`المبلغ أكبر من المستحق (${money(cap)})`);
      return;
    }
    /* جدول الإيصالات موجود بس لما يكون فيه إيصالات مفتوحة. الصنايعي بالراتب
       بيتصرف له بلا سطور، والمبلغ لوحده هو اللي بيروح على حسابه. */
    if (openReceipts.length && !picked.length) {
      notifyErr('اختار إيصال واحد على الأقل');
      return;
    }

    /* التوزيع بيوزّع المبلغ على الإيصالات بالترتيب، وكل إيصال ما بياخدش
       أكتر من المتبقي عليه. لو المبلغ أقل من المجموع، آخر إيصال بياخد
       الجزء الباقي — وده اللي rpc_pay_worker بيتحقق منه. الصنايعي بالراتب
       مالوش إيصالات، فالدفعة بتتسجل من غير توزيع. */
    const { lines, left } = allocateWorkerPayment(openReceipts, picked, amt);

    if (left > 0.005) {
      notifyErr(`المبلغ أكبر من المختار بـ${money(left)} — قلّله أو اختار إيصالات أكتر`);
      return;
    }

    const btn = form.querySelector('button[type=submit]');
    btn.disabled = true;
    try {
      const res = await rpc('rpc_pay_worker', {
        p_employee: employeeId,
        p_amount: amt,
        p_account: acct,
        p_date: dateVal(form.querySelector('#pwDate'), 'التاريخ'),
        p_receipts: lines,
        p_notes: form.querySelector('#pwNotes').value.trim() || null,
        p_key: (payRequestKey = payRequestKey || payKey(employeeId)),
      });
      close();
      notify(`اتصرف ${money(res.amount)} — قفل ${money(res.allocated)} من الإيصالات`);
      pageWorkerPay();
    } catch (err) {
      notifyErr(humanError(err));
      btn.disabled = false;
    }
  };
}

/* ============================================================================ */
