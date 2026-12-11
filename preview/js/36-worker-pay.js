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

/* المفتاح بيتولّد مرة واحدة لكل محاولة صرف. لو الشبكة قطعت وأعاد المستخدم
   المحاولة بنفس المفتاح، rpc_pay_worker بيرجّع نفس الدفعة بدل ما يعمل تانية. */
function payKey(employeeId) {
  return `pay-${employeeId}-${Date.now()}`;
}

/* ترتيب الحالات: المعتمد الأول وفيه الصرف، بعده المسلّم المستني اعتماد،
   وبعده الشغل اللي لسه في إيد الصنايعي. */
const WORKER_PAY_TABS = [
  ['approved', 'تم اعتماده'],
  ['submitted', 'تم تسليمه'],
  ['holding', 'لسه في إيد الصنايعي'],
];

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
  const openByEmp = new Map();
  receipts.forEach((r) => {
    if (!openByEmp.has(r.employee_id)) openByEmp.set(r.employee_id, []);
    openByEmp.get(r.employee_id).push(r);
  });

  const recent = payments.filter((payment) => payment.status === 'active' && inPayPeriod(payment, 'payment_date'))
    .slice().sort((a, b) => String(b.payment_date || '').localeCompare(String(a.payment_date || ''))).slice(0, 25);
  /* worker_payments فيها employee_id بس. من غير الخريطة دي الجدول بيعرض
     UUID، والاسم موجود في workers اللي اقرأناه فوق بالفعل. */
  const nameById = new Map(workers.map((w) => [w.id, w.name]));
  /* نوع أجر كل صنايعي من أحدث شرط ساري — الشاشة بتفرّق بيه في محاسبة الخميس. */
  const termByEmp = new Map();
  const termFallback = new Map();
  (payTerms || []).forEach((t) => {
    if (!termFallback.has(t.employee_id)) termFallback.set(t.employee_id, t);
    if (!termByEmp.has(t.employee_id) && String(t.effective_from || '').slice(0, 10) <= todayIso()) {
      termByEmp.set(t.employee_id, t);
    }
  });
  termFallback.forEach((t, id) => { if (!termByEmp.has(id)) termByEmp.set(id, t); });
  /* الشغل الجاري: تعيين مفتوح بصنايعي ولسه ما سلّمهوش (من غير تسليم منتظر). */
  const holding = (queueRes.rows || []).filter((r) => r.open_assignment && r.current_holder && !r.submission_id);
  /* صنايعية بالراتب عليهم مستحق من غير إيصالات مفتوحة — صرفهم جوه «تم اعتماده». */
  const salaryDue = due.filter((w) => !(openByEmp.get(w.id) || []).length);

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
      : kind === 'dueTotal' ? 'تفاصيل إجمالي المستحق' : 'تفاصيل «صنايعية عليهم مستحقات»';
    const mask = document.createElement('div');
    mask.className = 'mask kpi-details-mask';
    mask.innerHTML = `<div class="modal modal-wide"><div class="modal-head"><h3>${title}</h3><button type="button" class="modal-x" data-close aria-label="إغلاق">✕</button></div>${body}<div class="acts"><button type="button" class="btn btn-ghost" data-close>إغلاق</button></div></div>`;
    document.body.appendChild(mask);
    const close = () => mask.remove();
    mask.querySelectorAll('[data-close]').forEach((b) => { b.onclick = close; });
    mask.onclick = (e) => { if (e.target === mask) close(); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
  };

  const payRow = (w) => {
    const open = openByEmp.get(w.id) || [];
    const bundles = open.length;
    /* صنايعي بلا إيصالات مفتوحة = راتب شهري/يومي مستحق من التعاقد أو
       الحضور، مش من إيصالات قطعة. بيتصرف من نفس النافذة بلا جدول إيصالات. */
    return `<div class="cust-row">
      <button class="btn btn-primary pay-go" data-emp="${esc(w.id)}"
        data-name="${esc(w.name)}" data-due="${esc(w.remaining_due)}">صرف</button>
      <div class="cust-money">
        <div><span class="cust-lbl">مستحق</span><b>${amount(w.remaining_due)}</b></div>
        <div><span class="cust-lbl">${bundles ? 'إيصالات مفتوحة' : 'نوع الأجر'}</span><b>${bundles ? num(bundles) : 'راتب'}</b></div>
      </div>
      <div class="cust-who">
        <div class="cust-name">${esc(w.name)}</div>
        <div class="cust-meta">
          <span class="mono">${esc(w.code)}</span>
          ${w.job_title ? `<span>${esc(w.job_title)}</span>` : ''}
          ${w.phone ? `<span dir="ltr">${esc(w.phone)}</span>` : ''}
        </div>
      </div>
    </div>`;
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

  /* مجموع المعتمد لازم يساوي إجمالي المستحق فوق — لو اختلفوا فيه عيب. */
  const approvedTable = () => tbl([
    { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
    { label: 'الصنايعي', render: who },
    { label: 'المرحلة', render: (r) => esc(r.stage_name || stageAr(r.stage_code)) },
    { label: 'مقبول', num: true, render: (r) => num(r.accepted) },
    { label: 'متبقي', num: true, render: (r) => amount(r.open_amount) },
    { label: 'التاريخ', render: (r) => esc(dateAr(r.receipt_date)) },
    /* الصرف هنا، على الإيصال المعتمد نفسه. */
    { label: '', render: (r) => `<button type="button" class="btn btn-primary btn-sm pay-approved" data-emp="${esc(r.employee_id)}" data-receipt="${esc(r.id)}" data-name="${esc(r.employee_name || nameById.get(r.employee_id) || '')}">صرف الإيصال ده بس</button>` },
  ], shownReceipts, 'مفيش فلوس معتمدة مفتوحة للصرف. المستحق بيتكوّن لما رئيس العمال يعتمد شغل الصنايعي.');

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

  const approvedContent = `<p class="hint">الصرف بيتم على الشغل المعتمد بس — دوس «صرف الإيصال ده بس» جنب الإيصال اللي هتدفعه.</p>`
    + approvedTable()
    + (salaryDue.length ? `<h3 style="margin-top:16px">رواتب مستحقة من غير إيصالات</h3>
        <p class="hint" style="margin:-6px 0 10px">الصنايعية دول بياخدوا راتب، مالهمش إيصالات شغل — مستحقهم من التعاقد أو الحضور.</p>
        <div class="cust-list">${salaryDue.map(payRow).join('')}</div>` : '');

  /* محاسبة الخميس: كل صنايعي لوحده على المعتمد حتى خميس التسوية. أسبوع
     التسوية من الجمعة (خميس ناقص ٦ أيام) لحد الخميس، وأي متبقي أقدم بيتجمع
     معاه. التوزيع على أقدم الإيصالات، وكل صنايعي دفعة لوحده. */
  const thursdayOnOrBefore = (iso) => {
    const d = new Date(`${iso || todayIso()}T12:00:00`);
    d.setDate(d.getDate() - ((d.getDay() + 3) % 7));
    return localDateIso(d);
  };
  const shiftIso = (iso, days) => {
    const d = new Date(`${iso}T12:00:00`);
    d.setDate(d.getDate() + days);
    return localDateIso(d);
  };
  const openThursdaySettlement = (settleDate) => {
    document.querySelectorAll('.thursday-mask').forEach((m) => m.remove());
    const settle = settleDate || thursdayOnOrBefore();
    const weekStart = shiftIso(settle, -6);
    const rows = due.map((w) => {
      const allOpen = (openByEmp.get(w.id) || []).filter((r) => Number(r.open_amount) > 0);
      const elig = allOpen.filter((r) => !r.receipt_date || String(r.receipt_date).slice(0, 10) <= settle)
        .slice().sort((a, b) => String(a.receipt_date || '').localeCompare(String(b.receipt_date || '')));
      const sum = (list) => list.reduce((s, r) => s + Number(r.open_amount), 0);
      const eligSum = sum(elig);
      const weekSum = sum(elig.filter((r) => String(r.receipt_date || '').slice(0, 10) >= weekStart));
      const salaryPart = Math.max(0, Number(w.remaining_due) - sum(allOpen));
      const cap = Math.min(Number(w.remaining_due), eligSum + salaryPart);
      const basis = (termByEmp.get(w.id) || {}).pay_basis || (eligSum > 0 ? 'piece' : 'weekly');
      /* الشهري بيتصرف آخر الشهر — في محاسبة الخميس مكتوب صفر افتراضيًا. */
      const defAmt = basis === 'monthly' ? 0 : cap;
      return { w, elig, eligSum, weekSum, oldSum: eligSum - weekSum, salaryPart, cap, basis, defAmt };
    }).filter((x) => x.cap > 0);
    if (!rows.length) { notify('مفيش مستحقات حتى الخميس ده تتسوّى'); return; }
    const total = rows.reduce((s, x) => s + x.defAmt, 0);
    const basisArThu = { piece: 'بالقطعة', weekly: 'راتب أسبوعي', monthly: 'راتب شهري', daily: 'باليوم' };
    const mask = document.createElement('div');
    mask.className = 'mask thursday-mask';
    mask.innerHTML = `<form class="modal modal-wide">
      <div class="modal-head"><h3>محاسبة الخميس — ${esc(dateAr(settle))}</h3><button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button></div>
      <p class="hint">كل صنايعي لوحده، على المعتمد حتى الخميس ده (أسبوع ${esc(dateAr(weekStart))} لحد ${esc(dateAr(settle))}). «متبقي من قبل» متجمع مع الأسبوع. الراتب الأسبوعي واليومي بيتصفّوا كل خميس؛ الراتب الشهري مكتوب صفر — سيبه ويتصرف آخر الشهر، أو اكتب مبلغ سلفة. عدّل أو صفّر اللي مش هتدفعه النهارده.</p>
      <div class="modal-grid two">
        <div class="field"><label class="label" for="thuAcct">الخزنة اللي هتدفع</label>
          <select class="input" id="thuAcct" required>
            <option value="">اختار…</option>
            ${(META.accounts || []).map((a) => `<option value="${esc(a.id)}">${esc(a.name)}</option>`).join('')}
          </select></div>
        <div class="field"><label class="label" for="thuDate">خميس التسوية</label>
          <input class="input date-in" id="thuDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" maxlength="10" placeholder="dd/mm/yyyy" value="${esc(formatDmy(settle))}">
          <div class="hint">غيّر التاريخ لو بتسوّي خميس تاني — هيتظبط على الخميس اللي قبله أو هو نفسه.</div></div>
      </div>
      <p class="hint" id="thuCapWarn" style="display:none;color:var(--bad)"></p>
      ${tbl([
        { label: 'الصنايعي', render: (x) => `<b>${esc(x.w.name)}</b> <span class="mono hint">${esc(x.w.code)}</span>` },
        { label: 'نوع الأجر', render: (x) => esc(basisArThu[x.basis] || x.basis || '—') },
        { label: 'معتمد الأسبوع', num: true, render: (x) => (x.weekSum ? amount(x.weekSum) : '—') },
        { label: 'متبقي من قبل', num: true, render: (x) => (x.oldSum ? amount(x.oldSum) : '—') },
        { label: 'راتب', num: true, render: (x) => (x.salaryPart ? amount(x.salaryPart) : '—') },
        { label: 'المبلغ', num: true, render: (x) => `<input class="input input-sm" type="number" min="0" step="0.01" name="thu-${esc(x.w.id)}" value="${Number(x.defAmt.toFixed(2))}" data-cap="${Number(x.cap.toFixed(2))}">` },
      ], rows, 'مفيش مستحقات حتى الخميس ده', null, [['', '', '', '', '<b>الإجمالي اللي هيتصرف</b>', `<b id="thuSum">${amount(total)}</b>`]])}
      <div class="acts">
        <button type="submit" class="btn btn-primary">صرف محاسبة الخميس</button>
        <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
      </div>
    </form>`;
    document.body.appendChild(mask);
    const form = mask.querySelector('form');
    const close = () => mask.remove();
    const syncSum = () => {
      let sum = 0; let excess = 0;
      form.querySelectorAll('input[type=number]').forEach((i) => {
        const raw = Math.max(0, Number(i.value) || 0);
        const cap = Number(i.dataset.cap);
        if (raw > cap) excess += raw - cap;
        sum += Math.min(raw, cap);
      });
      mask.querySelector('#thuSum').innerHTML = amount(sum);
      const warn = mask.querySelector('#thuCapWarn');
      warn.style.display = excess > 0 ? '' : 'none';
      warn.innerHTML = excess > 0 ? `فيه مبلغ أكبر من مستحق صاحبه — الزيادة ${amount(excess)} مش هتتصرف` : '';
    };
    form.querySelectorAll('input[type=number]').forEach((inp) => { inp.oninput = syncSum; });
    form.querySelector('#thuDate').onchange = (e) => {
      let iso = null;
      try { iso = dateVal(e.target, 'خميس التسوية'); } catch (err) { notifyErr(humanError(err)); return; }
      if (!iso) return;
      if (iso > todayIso()) { notifyErr('خميس التسوية مش ممكن يكون في المستقبل'); e.target.value = formatDmy(settle); return; }
      const snapped = thursdayOnOrBefore(iso);
      if (snapped === settle) return;
      close();
      openThursdaySettlement(snapped);
    };
    form.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
    mask.onclick = (e) => { if (e.target === mask) close(); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
    form.onsubmit = async (e) => {
      e.preventDefault();
      const acct = form.querySelector('#thuAcct').value;
      if (!acct) { notifyErr('اختار الخزنة اللي هتدفع'); return; }
      const picks = [];
      rows.forEach((x) => {
        const inp = form.querySelector(`input[name="thu-${x.w.id}"]`);
        const amt = Math.min(Math.max(0, Number(inp ? inp.value : 0) || 0), x.cap);
        if (amt > 0) picks.push({ x, amt: Number(amt.toFixed(2)) });
      });
      if (!picks.length) { notifyErr('مفيش مبالغ محددة — كله متصفّر'); return; }
      close();
      let ok = 0;
      const failedNames = [];
      for (const { x, amt } of picks) {
        let left = amt;
        const lines = [];
        x.elig.forEach((r) => {
          if (left <= 0.005) return;
          const take = Math.min(Number(r.open_amount), left);
          if (take > 0.005) { lines.push({ receipt_id: r.id, amount: Number(take.toFixed(2)) }); left = Number((left - take).toFixed(2)); }
        });
        try {
          await rpc('rpc_pay_worker', {
            p_employee: x.w.id, p_amount: amt, p_account: acct, p_date: settle,
            p_receipts: lines, p_notes: `محاسبة خميس ${formatDmy(settle)} — ${x.w.name}`,
            p_key: `thu-${settle}-${x.w.id}-${Date.now()}`,
          });
          ok += 1;
        } catch (err) { failedNames.push(x.w.name); }
      }
      if (failedNames.length) notifyErr(`اتسوّى لـ ${ok} صنايعي وفشل ${failedNames.length} «${failedNames.join('، ')}» — راجع شاشة صرف الأجور`);
      else notify(`اتسوّت محاسبة الخميس لـ ${ok} صنايعي`);
      pageWorkerPay();
    };
  };

  app.innerHTML = `
    ${pageHead('صرف الأجور', `${num(due.length)} صنايعي عليهم مستحقات`)}
    <div class="period-btns" role="group" aria-label="فترة سجل الأجور">
      ${datePeriodButtons(payDateFilter.period || '', false, payDateFilter.from, payDateFilter.to)}
      <button class="btn btn-sm btn-ghost" id="workerPayDateClear" type="button">مسح الفترة</button>
    </div>
    <div class="period-dates">
      <label><span class="label">من</span><input class="input date-in" id="workerPayFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(payDateFilter.from))}"></label>
      <label><span class="label">إلى</span><input class="input date-in" id="workerPayTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(payDateFilter.to))}"></label>
    </div>
    <div class="kpi-row">
      ${[['dueTotal', 'إجمالي المستحق', amount(totalDue)], ['dueWorkers', 'صنايعية عليهم مستحقات', num(due.length)], ['pending', 'مستني اعتماد', num(shownSubmissions.length)]]
        .map(([k, l, v]) => `<button type="button" class="kpi" data-kpi="${k}" style="text-align:start;cursor:pointer"><span class="lbl">${l}</span><span class="val" style="display:block">${v}</span><span class="hint" style="display:block;margin-top:4px">اضغط للتفاصيل</span></button>`).join('')}
    </div>

    <div style="display:flex;gap:8px;flex-wrap:wrap;margin-bottom:12px">
      ${can('worker.payment.create') ? '<button type="button" class="btn btn-primary" id="thursdayBtn">محاسبة الخميس</button>' : ''}
    </div>

    <section class="card">
      <div class="card-head">
        <h2>الشغل والأجور</h2>
      </div>
      <div style="margin-bottom:16px">
        ${segFilter('worker-pay', WORKER_PAY_TABS, tab)}
      </div>

      ${tab === 'submitted'
        ? '<p class="hint">الصنايعي سلّم الشغل ولسه مستني اعتماد رئيس العمال — ما اتصرفش عليه حاجة لحد ما يتعتمد في تبويب «تم اعتماده».</p>' + submittedTable()
        : tab === 'holding'
        ? '<p class="hint">الشغل ده لسه في إيد الصنايعي وما سلّمهوش — لسه ما بقاش فلوس، ومفيهوش صرف. الحالة الجارية مش بتتفلتر بفترة التاريخ فوق.</p>' + holdingTable()
        : approvedContent}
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

  app.querySelectorAll('.pay-go').forEach((btn) => {
    btn.onclick = () => openPayWorker(
      btn.dataset.emp, btn.dataset.name,
      openByEmp.get(btn.dataset.emp) || [],
      Number(btn.dataset.due || 0),
    );
  });

  /* الصرف من إيصال معتمد: النافذة بتفتح على الإيصال ده متعلّم بس. */
  app.querySelectorAll('.pay-approved').forEach((btn) => {
    btn.onclick = () => {
      const w = workers.find((x) => x.id === btn.dataset.emp);
      openPayWorker(btn.dataset.emp, btn.dataset.name,
        openByEmp.get(btn.dataset.emp) || [], Number(w ? w.remaining_due : 0), btn.dataset.receipt);
    };
  });

  app.querySelectorAll('[data-kpi]').forEach((el) => { el.onclick = () => openKpiDetails(el.dataset.kpi); });

  const thursdayBtn = $('#thursdayBtn');
  if (thursdayBtn) thursdayBtn.onclick = () => openThursdaySettlement();

  /* الصرف جاي من قائمة الصنايعية لصنايعي بعينه: نفتح نافذة صرفه على طول
     بدل ما المحاسب يدور عليه تاني في الشاشة العامة. */
  if (window.__workerPayEmp) {
    const empId = window.__workerPayEmp;
    window.__workerPayEmp = '';
    const w = due.find((x) => x.id === empId);
    if (w) openPayWorker(w.id, w.name, openByEmp.get(w.id) || [], Number(w.remaining_due));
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
    : 'الصنايعي ده بياخد راتب، مالوش إيصالات شغل. المبلغ هيتسجل كدفعة على حسابه ويقلّل المستحق.'}</p>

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
  document.body.appendChild(mask);

  const form = mask.querySelector('form');
  const close = () => mask.remove();
  const sumBox = form.querySelector('#pwSum');
  const amtBox = form.querySelector('#pwAmt');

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
      notifyErr(`المبلغ أكبر من المستحق (${amount(cap)})`);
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
       الجزء الباقي — وده اللي rpc_pay_worker بيتحقق منه. */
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
        p_key: payKey(employeeId),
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
