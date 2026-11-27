   شغلي — شاشة الصنايعي نفسه

   كل حاجة هنا بتقرا من القاعدة مباشرةً، مفيش شكل مخترع في الواجهة:
   rpc_my_work بترجّع {available[], holding[], pay_basis}، وrpc_bundle_lookup
   بترجّع {bundle, stages}. الشاشة القديمة كانت بتقرا حقول مش موجودة
   (ready_stages, held_by) فكانت بتفضل فاضية أو ترسم undefined — وده كان
   سبب الشاشة المكسورة.
   ========================================================================== */
async function pageMyWork() {
  loading();
  const data = await rpc('rpc_my_work');
  const available = data.available || [];
  const holding = data.holding || [];
  const submitted = data.submitted || [];
  const basisAr = { piece: 'بالقطعة', monthly: 'شهري', weekly: 'أسبوعي' };
  const tab = window.__myWorkTab || 'holding';

  /* الأجر المقبول هو اللي بيتحسب فعلًا؛ المتوقّع بيتعرض جنبه مكتوب عليه
     «مستني اعتماد» عشان الصنايعي يفرّق بين الرقمين قبل ما يقبض. */
  const earnedAccepted = Number(data.earned_accepted || 0);
  const pendingAmount = Number(data.pending_amount || 0);

  /* الصنايعي لازم يعرف إن الشاشة بتتحدّث لوحدها لما حد يستلم شغل، بدل ما
     يدوس «تحديث» كل شوية ويظن إن فيه حاجة بايظة. */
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
      <div class="kpi-cell">
        <div class="kpi-lbl">أجرك المقبول</div>
        <div class="kpi-val">${money(earnedAccepted)}</div>
        <p class="hint" style="margin:4px 0 0">بيتحسب على القطع اللي اتقبلت بس</p>
      </div>
      <div class="kpi-cell">
        <div class="kpi-lbl">مستني اعتماد</div>
        <div class="kpi-val">${money(pendingAmount)}</div>
        <p class="hint" style="margin:4px 0 0">شغل سلّمته ورئيس العمال لسه ما اعتمدوش</p>
      </div>
    </div>

    <div class="tabs" role="tablist" style="margin-top:14px">
      <a role="tab" class="tab${tab === 'holding' ? ' on' : ''}" href="#my-work" id="tabHolding">
        في إيدك (${num(holding.length)})</a>
      <a role="tab" class="tab${tab === 'submitted' ? ' on' : ''}" href="#my-work" id="tabSubmitted">
        اللي سلّمته (${num(submitted.length)})</a>
    </div>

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
        /* submitted_at معناها إن الصنايعي سلّم بنفسه — الشغل بقى مستني اعتماد،
           فالزرار بيتشال عشان مايتسلّمش مرتين. */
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
    ` : `
      <h2 style="margin-top:16px">اللي سلّمته</h2>
      <p class="hint" style="margin:-6px 0 10px">
        كل شنطة سلّمتها، والقطع اللي اتقبلت واللي اترفضت، والأجر اللي اتحسب عليها.
      </p>
      ${tbl([
        { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
        { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
        { label: 'المرحلة', render: (r) => esc(r.stage_name || stageAr(r.stage_code)) },
        { label: 'المقاس', render: (r) => esc(r.size || '—') },
        { label: 'سلّمت', num: true, render: (r) => num(r.quantity) },
        { label: 'مقبول', num: true, render: (r) => `<b>${num(r.accepted)}</b>` },
        { label: 'مرفوض', num: true, render: (r) => (Number(r.rejected) ? num(r.rejected) : '—') },
        { label: 'إعادة تشغيل', num: true, render: (r) => (Number(r.rework) ? num(r.rework) : '—') },
        { label: 'السعر', num: true, render: (r) => money(Number(r.piece_rate)) },
        { label: 'أجرك', num: true, render: (r) => `<b>${money(Number(r.amount))}</b>` },
        { label: 'التاريخ', render: (r) => dateAr(r.receipt_date || r.approved_at) },
      ], submitted, 'لسه ما سلّمتش شغل — كل تسليم بيتسجل هنا بأجره')}
    `}`;

  $('#mwRefresh').onclick = () => pageMyWork();
  const tabH = $('#tabHolding');
  if (tabH) tabH.onclick = (e) => { e.preventDefault(); window.__myWorkTab = 'holding'; pageMyWork(); };
  const tabS = $('#tabSubmitted');
  if (tabS) tabS.onclick = (e) => { e.preventDefault(); window.__myWorkTab = 'submitted'; pageMyWork(); };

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
      { key: 'reason', label: 'سبب الرفض', hint: 'لو فيه مرفوض' },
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
    /* p_reject_reasons هو اللي الدالة بتقراه؛ p_reason مش في توقيعها وكان
       بيتبعت ويتجاهل بصمت. */
    const reasons = rej > 0
      ? [{ reason_code: String(picked.reason || 'other').trim().toLowerCase().replace(/\s+/g, '_') || 'other',
           qty: rej }]
      : [];

    await rpc('rpc_submit_work', {
      p_assignment: assignmentId,
      p_accepted: acc,
      p_rejected: rej,
      p_rework: rew,
      p_reject_reasons: reasons,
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

/* ============================================================================
