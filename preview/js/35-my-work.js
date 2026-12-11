/*
شغلي — شاشة الصنايعي نفسه

   كل حاجة هنا بتقرا من القاعدة مباشرةً، مفيش شكل مخترع في الواجهة:
   rpc_my_work بترجّع {available[], holding[], pay_basis}، وrpc_bundle_lookup
   بترجّع {bundle, stages}. الشاشة القديمة كانت بتقرا حقول مش موجودة
   (ready_stages, held_by) فكانت بتفضل فاضية أو ترسم undefined — وده كان
   سبب الشاشة المكسورة.
   ========================================================================== */
const WORK_COLS = [
  { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
  { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
  { label: 'المرحلة', render: (r) => esc(r.stage_name || stageAr(r.stage_code)) },
];

async function pageMyWork() {
  loading();
  const [data, paySummary] = await Promise.all([
    rpc('rpc_my_work'), rpc('rpc_my_pay_summary'),
  ]);
  const tab = window.__myWorkTab === 'submitted' ? 'approvedUnpaid' : (window.__myWorkTab || 'holding');
  const dateFilters = window.__myWorkDateFilters || (window.__myWorkDateFilters = {});
  const stateFor = (key) => dateFilters[key] || (dateFilters[key] = { from: '', to: '', period: '', offset: 0 });
  const dateState = stateFor(tab);
  const filterWorkRows = (rows, key, fallbackKey, state) => (rows || [])
    .filter((row) => inRange(row[key] || (fallbackKey ? row[fallbackKey] : ''), state.from, state.to))
    .slice().sort((a, b) => String(b[key] || (fallbackKey ? b[fallbackKey] : '') || '')
      .localeCompare(String(a[key] || (fallbackKey ? a[fallbackKey] : '') || '')));
  const available = data.available || [];
  /* اللي سلّمه مستني اعتماد مكانه تاب «مستني اعتماد» بس. */
  const holding = filterWorkRows(data.holding, 'assigned_at', null, stateFor('holding'))
    .filter((h) => !h.submitted_at);
  /* اتعتمد ولسه ما اتصرفش — مش «اتسلّم». */
  const approvedUnpaid = filterWorkRows(data.submitted, 'receipt_date', 'approved_at', stateFor('approvedUnpaid'));
  const pending = filterWorkRows(data.pending, 'submit_date', 'submitted_at', stateFor('pending'));
  const halted = filterWorkRows(data.halted, 'halted_at', null, stateFor('halted'));
  const basisAr = { piece: 'بالقطعة', monthly: 'شهري', weekly: 'أسبوعي' };

  /* Accepted is what he actually earns; pending sits next to it so the two
     numbers are never confused before payday. */
  const earnedAccepted = Number(paySummary.remaining_due ?? data.earned_accepted ?? 0);
  const pendingAmount = Number(data.pending_amount || 0);

  /* Tell him the screen is live, so he does not think it is stuck. */
  const live = window.OB && OB.realtime && OB.realtime.isConnected();

  app.innerHTML = `
    ${pageHead('شغلي', 'الشنط اللي دورك عليها، واللي في إيدك دلوقتي')}

    <div class="card tight" style="display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap">
      <div>
        <b>طريقة الأجر:</b> ${esc(basisAr[data.pay_basis] || data.pay_basis)}
        ${live
          ? '<span class="chip" style="margin-inline-start:8px">مزامنة لحظية</span>'
          : '<span class="chip" style="margin-inline-start:8px">اتصال متأخر</span>'}
      </div>
      <button class="btn btn-ghost btn-sm" id="mwRefresh">تحديث</button>
    </div>

    <div class="kpi-strip" style="margin-top:12px">
      <button type="button" class="kpi-cell kpi-link" data-kpi-tab="tabSubmitted">
        <span class="kpi-lbl" style="display:block">المستحق لك من الشغل المعتمد</span>
        <span class="kpi-val" style="display:block">${money(earnedAccepted)}</span>
        <span class="hint" style="display:block;margin:4px 0 0">بعد خصم كل الدفعات المصروفة لك</span>
        <span class="kpi-link-hint">اضغط للتفاصيل</span>
      </button>
      <button type="button" class="kpi-cell kpi-link" data-kpi-tab="tabPending">
        <span class="kpi-lbl" style="display:block">مستني اعتماد</span>
        <span class="kpi-val" style="display:block">${money(pendingAmount)}</span>
        <span class="hint" style="display:block;margin:4px 0 0">شغل سلّمته ورئيس العمال لسه ما اعتمدوش</span>
        <span class="kpi-link-hint">اضغط للتفاصيل</span>
      </button>
    </div>

    <div class="tabs" role="tablist" style="margin-top:14px">
      <a role="tab" class="tab${tab === 'holding' ? ' on' : ''}" href="#my-work" id="tabHolding">
        في إيدك (${num(holding.length)})</a>
      <a role="tab" class="tab${tab === 'pending' ? ' on' : ''}" href="#my-work" id="tabPending">
        مستني اعتماد (${num(pending.length)})</a>
      <a role="tab" class="tab${tab === 'approvedUnpaid' ? ' on' : ''}" href="#my-work" id="tabSubmitted">
        اتعتمد — لسه ما اتصرفش (${num(approvedUnpaid.length)})</a>
      ${halted.length ? `
      <a role="tab" class="tab${tab === 'halted' ? ' on' : ''}" href="#my-work" id="tabHalted">
        موقوف (${num(halted.length)})</a>` : ''}
    </div>

    ${tab !== 'available' ? `<section class="card tight" style="margin-top:12px">
      <div class="period-btns" role="group" aria-label="فترة سجل شغلي">
        ${datePeriodButtons(dateState.period || '', false, dateState.from, dateState.to)}
        <button type="button" class="btn btn-sm btn-ghost" id="myWorkDateClear">مسح الفترة</button>
      </div>
      <div class="period-dates">
        <label><span class="label">من</span><input class="input date-in" id="myWorkFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateState.from))}"></label>
        <label><span class="label">إلى</span><input class="input date-in" id="myWorkTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateState.to))}"></label>
      </div>
    </section>` : ''}

    ${tab === 'holding' ? `
      <div class="card" style="margin-top:12px">
        <label class="label" for="mwCode">امسح باركود الشنطة</label>
        <div style="display:flex;gap:8px;flex-wrap:wrap">
          <input id="mwCode" class="input mono" placeholder="BND0001" autocomplete="off"
                 style="flex:1;min-width:180px;font-size:18px;letter-spacing:.08em">
          <button class="btn btn-primary" id="mwFind">بحث</button>
          <button class="btn btn-ghost" id="mwCam">${btnIcon('camera', 'امسح بالكاميرا')}</button>
        </div>
        <div id="mwScan" style="margin-top:12px"></div>
      </div>

      <div id="mwResult"></div>

      <h2 style="display:flex;align-items:center;gap:10px">شغل في إيدك
        <span class="chip">${num(holding.length)}</span></h2>
      ${holding.length ? holding.map((h) => {
        /* submitted_at means he already handed it in: hide the button so the
           same bundle is not delivered twice. */
        const isSubmitted = !!h.submitted_at;
        const expected = Number(h.piece_rate || 0) * Number(h.quantity || 0);
        return `
        <div class="card">
          <div style="display:flex;justify-content:space-between;gap:12px;flex-wrap:wrap">
            <div>
              <div class="mono" style="font-weight:700">${esc(h.bundle_code)}</div>
              <div class="hint">${esc(h.order_code)} · ${esc(h.model_name)}</div>
            </div>
            <div style="text-align:left">
              <div class="hint">${esc(h.stage_name || stageAr(h.stage_code))}</div>
              <div class="mono">${num(h.quantity)} قطعة</div>
              <div class="hint">أجر متوقّع ${money(expected)}</div>
            </div>
          </div>
          <div style="display:flex;gap:8px;flex-wrap:wrap;margin-top:12px">
            ${h.reject_reason && !isSubmitted
              ? `<div class="note" style="margin:0 0 8px;flex-basis:100%">
                   رئيس الصنايعية رجّع الشغل: ${esc(reasonAr(h.reject_reason))}
                 </div>` : ''}
            ${isSubmitted
              ? '<span class="chip">سلّمت — مستني الاعتماد</span>'
              : `<button class="btn btn-primary btn-sm" data-sub="${esc(h.assignment_id)}"
                       data-qty="${esc(h.quantity)}"
                       data-code="${esc(h.bundle_code)}"
                       data-stage="${esc(h.stage_name || stageAr(h.stage_code))}">تسليم الشغل</button>`}
            ${h.order_id ? gate('production.order.view',
              `<a class="btn btn-ghost btn-sm" href="#order/${esc(h.order_id)}">تفاصيل الأمر</a>`) : ''}
          </div>
        </div>`;
      }).join('') : '<div class="card"><div class="empty">مفيش شغل في إيدك دلوقتي</div></div>'}

      <h2>متاح ليك</h2>
      ${tbl([
        { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
        { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
        { label: 'الموديل', key: 'model_name' },
        { label: 'المقاس', render: (r) => esc(r.size || '—') },
        { label: 'اللون', render: (r) => esc(colourAr(r.colour_label)) },
        { label: 'العدد', num: true, render: (r) => num(r.quantity) },
        { label: 'المرحلة', render: (r) => esc(r.stage_name || stageAr(r.stage_code)) },
        { label: 'أجرك', num: true, render: (r) => money(Number(r.piece_rate) * Number(r.quantity)) },
        { label: '', render: (r) => `<button class="btn btn-primary btn-sm"
            data-take="${esc(r.bundle_id)}" data-stage="${esc(r.stage_code)}"
            data-label="${esc(r.bundle_code)} · ${esc(r.stage_name || stageAr(r.stage_code))}">استلام</button>` },
      ], available, 'مفيش شغل متاح ليك دلوقتي — بيظهر هنا الشغل اللي مرحلته من صنعتك وخلصت المرحلة اللي قبلها')}
    ` : tab === 'pending' ? `
      <h2 style="margin-top:16px">مستني اعتماد</h2>
      <p class="hint" style="margin:-6px 0 10px">
        سلّمته ورئيس الصنايعية لسه بيراجعه. المبلغ المتوقّع مش مضمون.
      </p>
      ${tbl([
        ...WORK_COLS,
        { label: 'سلّمت', num: true, render: (r) => num(r.submitted_qty) },
        { label: 'مرفوض', num: true, render: (r) => (Number(r.rejected_qty) ? num(r.rejected_qty) : '—') },
        { label: 'إعادة', num: true, render: (r) => (Number(r.rework_qty) ? num(r.rework_qty) : '—') },
        { label: 'متوقّع', num: true, render: (r) => money(Number(r.expected_amount)) },
        { label: 'التاريخ', render: (r) => dateAr(r.submit_date) },
      ], pending, 'مفيش شغل مستني اعتماد')}
    ` : tab === 'halted' ? `
      <h2 style="margin-top:16px">شغل موقوف</h2>
      <p class="hint" style="margin:-6px 0 10px">
        ده شغل كان في إيدك وأمره اتلغى أو اتقفل. مش مطلوب منك تكمّله — بنعرضه
        عشان تعرف إيه اللي اتوقف. اللي اعتمده رئيس الصنايعية قبل الإلغاء
        محسوب في أجرك.
      </p>
      ${tbl([
        { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
        { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
        { label: 'الموديل', key: 'model_name' },
        { label: 'المرحلة', render: (r) => esc(r.stage_name || stageAr(r.stage_code)) },
        { label: 'العدد', num: true, render: (r) => num(r.quantity) },
        { label: 'الحالة',
          render: (r) => (r.order_status === 'cancelled' ? 'الأمر اتلغى' : 'الأمر اتقفل') },
        { label: 'التاريخ', render: (r) => dateAr(r.halted_at) },
      ], halted, 'مفيش شغل موقوف')}
    ` : `
      <h2 style="margin-top:16px">اتعتمد — لسه ما اتصرفش</h2>
      <p class="hint" style="margin:-6px 0 10px">
        كل شنطة اعتمدها رئيس الصنايعية ومقبولها ومرفوضها وأجرها. دي فلوسك المستحقة — الصرف بيتم من المحاسب.
      </p>
      ${tbl([
        ...WORK_COLS,
        { label: 'المقاس', render: (r) => esc(r.size || '—') },
        { label: 'سلّمت', num: true, render: (r) => num(r.quantity) },
        { label: 'مقبول', num: true, render: (r) => `<b>${num(r.accepted)}</b>` },
        { label: 'مرفوض', num: true, render: (r) => (Number(r.rejected) ? num(r.rejected) : '—') },
        { label: 'إعادة تشغيل', num: true, render: (r) => (Number(r.rework) ? num(r.rework) : '—') },
        { label: 'السعر', num: true, render: (r) => money(Number(r.piece_rate)) },
        { label: 'أجرك', num: true, render: (r) => `<b>${money(Number(r.amount))}</b>` },
        { label: 'التاريخ', render: (r) => dateAr(r.receipt_date || r.approved_at) },
      ], approvedUnpaid, 'لسه مفيش شغل اتعتمد لك — أول ما رئيس الصنايعية يعتمد شغلك هيظهر هنا بأجره')}
    `}`;

  if (tab !== 'available') {
    const applyWorkDates = (from, to) => {
      dateState.from = from || ''; dateState.to = to || ''; dateState.period = '';
      pageMyWork();
    };
    onDateRangeFilter('#myWorkFrom', '#myWorkTo', applyWorkDates);
    app.querySelectorAll('[data-range-kind]').forEach((button) => {
      button.onclick = () => {
        const kind = button.dataset.rangeKind;
        dateState.offset = dateState.period === kind ? Number(dateState.offset || 0) + 1 : 0;
        dateState.period = kind;
        [dateState.from, dateState.to] = datePeriodRange(kind, dateState.offset);
        pageMyWork();
      };
    });
    $('#myWorkDateClear').onclick = () => {
      dateState.from = ''; dateState.to = ''; dateState.period = ''; dateState.offset = 0;
      pageMyWork();
    };
  }

  $('#mwRefresh').onclick = () => pageMyWork();
  const tabH = $('#tabHolding');
  if (tabH) tabH.onclick = (e) => { e.preventDefault(); window.__myWorkTab = 'holding'; pageMyWork(); };
  const tabP = $('#tabPending');
  if (tabP) tabP.onclick = (e) => { e.preventDefault(); window.__myWorkTab = 'pending'; pageMyWork(); };
  const tabS = $('#tabSubmitted');
  if (tabS) tabS.onclick = (e) => { e.preventDefault(); window.__myWorkTab = 'approvedUnpaid'; pageMyWork(); };
  const tabX = $('#tabHalted');
  if (tabX) tabX.onclick = (e) => { e.preventDefault(); window.__myWorkTab = 'halted'; pageMyWork(); };
  /* مربعا المؤشرات بيفتحوا نفس التاب بتاع تفاصيلهم. */
  document.querySelectorAll('[data-kpi-tab]').forEach((b) => {
    b.onclick = () => { const t = document.getElementById(b.dataset.kpiTab); if (t) t.click(); };
  });

  const findBtn = $('#mwFind');
  if (findBtn) {
    findBtn.onclick = () => scanMyWork($('#mwCode').value.trim());
    $('#mwCode').addEventListener('keydown', (e) => {
      if (e.key === 'Enter') scanMyWork(e.target.value.trim());
    });
    $('#mwCam').onclick = () => startScan('mwCode', (v) => scanMyWork(v), 'mwScan');
  }

  document.querySelectorAll('[data-take]').forEach((b) => {
    b.onclick = () => claimWork(b.dataset.take, b.dataset.stage, b.dataset.label);
  });
  document.querySelectorAll('[data-sub]').forEach((b) => {
    b.onclick = () => submitWork(b.dataset.sub, Number(b.dataset.qty),
                                 b.dataset.code, b.dataset.stage);
  });
}

/* E_ALREADY_TAKEN: بنعيد الرسم عشان الشغل يختفي من «متاح» فورًا. */
async function claimWork(bundleId, stage, label) {
  const name = label || 'الشنطة';
  try {
    await rpc('rpc_claim_work', { p_bundle: bundleId, p_stage: stage });
    notify(`${name} بقت في إيدك`);
    pageMyWork();
  } catch (e) {
    notifyErr(humanError(e));
    if (/E_ALREADY_TAKEN|E_ALREADY_ASSIGNED/.test(String(e && e.message))) pageMyWork();
  }
}

async function submitWork(assignmentId, qty, bundleCode, stageName) {
  try {
    const picked = await formDialog(
      `تسليم ${bundleCode || ''} — ${stageName || ''}`.trim(), [
      { key: 'accepted', label: 'العدد السليم', type: 'number', min: 0,
        value: String(qty), required: true },
      { key: 'rejected', label: 'المرفوض', type: 'number', min: 0, value: '0' },
      { key: 'rework', label: 'محتاج إعادة', type: 'number', min: 0, value: '0' },
      ...reasonField(),
    ]);
    if (!picked) return;
    const acc = Number(picked.accepted || 0);
    const rej = Number(picked.rejected || 0);
    const rew = Number(picked.rework || 0);
    /* القاعدة بترفض أي تقسيمة مش مساوية للعدد؛ قول القاعدة هنا بيوفّر
       رحلة كاملة ترجع بخطأ. */
    if (acc + rej + rew !== qty) {
      notifyErr(`المقبول والمرفوض والإعادة لازم يساووا ${num(qty)} قطعة`);
      return;
    }
    if (rej > 0 && !picked.reason) {
      notifyErr('اختار سبب الرفض');
      return;
    }

    await rpc('rpc_submit_work', {
      p_assignment: assignmentId,
      p_accepted: acc,
      p_rejected: rej,
      p_rework: rew,
      p_reject_reasons: rej > 0 ? [{ reason_code: picked.reason, qty: rej }] : [],
    });
    notify('اتسلّم — مستني الاعتماد');
    pageMyWork();
  } catch (e) { notifyErr(humanError(e)); }
}

/* المسح مش بيمنح صلاحية: بيلاقي الشنطة، وبعدين يعرض الاستلام بس للمراحل
   اللي ظهرت في «متاح ليك» — يعني اللي القاعدة قالت إنها مستحقة للصنايعي ده. */
async function scanMyWork(code) {
  const box = $('#mwResult');
  if (!box) return;
  if (!code) { box.innerHTML = '<div class="err">امسح باركود أو اكتب الكود</div>'; return; }
  box.innerHTML = '<div class="empty">بيدوّر…</div>';
  try {
    const res = await rpc('rpc_scan_bundle', { p_code: String(code).toUpperCase() });
    const bundle = (res && res.bundle) || {};
    const stages = (res && res.stages) || [];
    const avail = (await rpc('rpc_my_work')).available || [];
    const mine = avail.filter((r) => r.bundle_id === bundle.id);

    const hint = mine.length
      ? 'المراحل اللي تقدر تستلمها من الشنطة دي جاهزة تحت.'
      : 'مفيش مرحلة من الشنطة دي متاحة لك دلوقتي — يا إما خلصت، أو لسه مستنية المرحلة اللي قبلها، أو مش من تخصصك.';

    box.innerHTML = `
      <div class="card">
        <b>الشنطة ${esc(bundle.op_code || code)}</b>
        <div class="hint" style="margin-top:4px">
          ${esc(bundle.order_code || '')} · ${esc(bundle.model || '')}${bundle.customer ? ' · ' + esc(bundle.customer) : ''}
        </div>
        <div class="hint" style="margin-top:4px">
          ${num(bundle.quantity || 0)} قطعة · ${esc(colourAr(bundle.color))}
        </div>
        <p class="hint" style="margin:6px 0 0">${hint}</p>
        <div style="margin-top:12px;display:flex;gap:8px;flex-wrap:wrap">
          ${mine.map((r) => `<button class="btn btn-primary btn-sm" data-take="${esc(r.bundle_id)}"
              data-stage="${esc(r.stage_code)}"
              data-label="${esc(r.bundle_code)} · ${esc(r.stage_name || stageAr(r.stage_code))}">
              استلام ${esc(r.stage_name || stageAr(r.stage_code))}</button>`).join('')}
          ${bundle.order_id ? gate('production.order.view',
            `<a class="btn btn-ghost btn-sm" href="#order/${esc(bundle.order_id)}">تفاصيل الأمر</a>`) : ''}
        </div>
        ${stages.length ? `<div style="margin-top:12px">
          <div class="hint">مراحل الأمر:</div>
          <div style="display:flex;gap:6px;flex-wrap:wrap;margin-top:6px">
            ${stages.map((s) => `<span class="chip">${esc(s.name_ar || s.stage_code)}</span>`).join('')}
          </div></div>` : ''}
      </div>`;
    box.querySelectorAll('[data-take]').forEach((b) => {
      b.onclick = () => claimWork(b.dataset.take, b.dataset.stage, b.dataset.label);
    });
  } catch (e) { box.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* ============================================================================ */
