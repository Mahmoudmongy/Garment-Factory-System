   شغلي — شاشة الصنايعي نفسه
   ========================================================================== */
async function pageMyWork() {
  loading();
  const data = await rpc('rpc_my_work');
  const available = data.available || [];
  const holding = data.holding || [];
  const basisAr = { piece: 'بالقطعة', monthly: 'شهري', weekly: 'أسبوعي' };

  app.innerHTML = `
    ${pageHead('شغلي', 'الشنط اللي دورك عليها، واللي في إيدك دلوقتي')}

    <div class="card tight" style="display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap">
      <div>
        <b>طريقة الأجر:</b> ${esc(basisAr[data.pay_basis] || data.pay_basis)}
      </div>
      <button class="btn btn-ghost btn-sm" id="mwRefresh">تحديث</button>
    </div>

    <div class="card" style="margin-top:12px">
      <label class="label" for="mwCode">امسح باركود الشنطة</label>
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        <input id="mwCode" class="input mono" placeholder="BND0001 أو MM0001" autocomplete="off"
               style="flex:1;min-width:180px;font-size:18px;letter-spacing:.08em">
        <button class="btn btn-primary" id="mwFind">بحث</button>
        <button class="btn btn-ghost" id="mwCam">${btnIcon('camera', 'امسح بالكاميرا')}</button>
      </div>
      <div id="mwScan" style="margin-top:12px"></div>
    </div>

    <div id="mwResult"></div>

    <h2 style="display:flex;align-items:center;gap:10px">شغل في إيدك
      <span class="chip">${num(holding.length)}</span></h2>
    ${holding.length ? holding.map((h) => `
      <div class="card">
        <div style="display:flex;justify-content:space-between;gap:12px;flex-wrap:wrap">
          <div>
            <div class="mono" style="font-weight:700">${esc(h.bundle_code)}</div>
            <div class="hint">${esc(h.order_code)} · ${esc(h.model_name)}</div>
          </div>
          <div style="text-align:left">
            <div class="hint">${esc(h.stage_name || stageAr(h.stage_code))}</div>
            <div class="mono">${num(h.quantity)} قطعة</div>
          </div>
        </div>
        <div style="display:flex;gap:8px;flex-wrap:wrap;margin-top:12px">
          ${h.submitted_at
            ? `<span class="chip">سلّمت — مستني رئيس العمال يستلم</span>`
            : `<button class="btn btn-primary btn-sm" data-sub="${esc(h.assignment_id)}"
                     data-qty="${esc(h.quantity)}">تسليم الشغل</button>`}
          <a class="btn btn-ghost btn-sm" href="#order/${esc(h.order_id)}">تفاصيل الأمر</a>
        </div>
      </div>`).join('') : '<div class="card"><div class="empty">مفيش شغل في إيدك دلوقتي</div></div>'}

    <h2>متاح ليك</h2>
    ${tbl([
      { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
      { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
      { label: 'الموديل', key: 'model_name' },
      { label: 'المقاس', key: 'size' },
      { label: 'اللون', render: (r) => esc(colourAr(r.colour_label)) },
      { label: 'العدد', num: true, render: (r) => num(r.quantity) },
      { label: 'المرحلة', render: (r) => esc(r.stage_name || stageAr(r.stage_code)) },
      { label: 'أجرك', num: true, render: (r) => money(Number(r.piece_rate) * Number(r.quantity)) },
      { label: '', render: (r) => `<button class="btn btn-primary btn-sm" data-take="${esc(r.bundle_id)}"
          data-stage="${esc(r.stage_code)}">استلام</button>` },
    ], available, 'مفيش شغل متاح ليك دلوقتي — هتلاقي هنا أول ما تخلص المرحلة اللي قبلك')}`;

  $('#mwRefresh').onclick = () => pageMyWork();
  $('#mwFind').onclick = () => scanMyWork($('#mwCode').value.trim());
  $('#mwCode').addEventListener('keydown', (e) => {
    if (e.key === 'Enter') scanMyWork(e.target.value.trim());
  });
  $('#mwCam').onclick = () => startScan('mwCode', (v) => scanMyWork(v), 'mwScan');

  document.querySelectorAll('[data-take]').forEach((b) => {
    b.onclick = () => claimWork(b.dataset.take, b.dataset.stage);
  });
  document.querySelectorAll('[data-sub]').forEach((b) => {
    b.onclick = () => submitWork(b.dataset.sub, Number(b.dataset.qty));
  });
}

async function claimWork(bundleId, stage) {
  try {
    await rpc('rpc_claim_work', { p_bundle: bundleId, p_stage: stage });
    notify('الشنطة بقت في إيدك');
    pageMyWork();
  } catch (e) { notifyErr(humanError(e)); }
}

async function submitWork(assignmentId, qty) {
  try {
    const picked = await formDialog('تسليم الشغل', [
      { key: 'accepted', label: 'العدد السليم', type: 'number', min: 0, value: String(qty), required: true },
      { key: 'rejected', label: 'المرفوض', type: 'number', min: 0, value: '0' },
      { key: 'rework', label: 'محتاج إعادة', type: 'number', min: 0, value: '0' },
      { key: 'reason', label: 'سبب الرفض', hint: 'لو فيه مرفوض' },
    ]);
    if (!picked) return;
    const acc = Number(picked.accepted || 0);
    const rej = Number(picked.rejected || 0);
    const rew = Number(picked.rework || 0);
    // The database refuses a split that does not add up; saying so here saves a
    // round trip and explains the rule before it is enforced.
    if (acc + rej + rew !== qty) {
      notifyErr(`المقبول والمرفوض والإعادة لازم يساووا ${num(qty)} قطعة`);
      return;
    }
    await rpc('rpc_submit_work', {
      p_assignment: assignmentId, p_accepted: acc, p_rejected: rej,
      p_rework: rew, p_reason: picked.reason || null,
    });
    notify('اتسلّم — مستني رئيس العمال يستلمه');
    pageMyWork();
  } catch (e) { notifyErr(humanError(e)); }
}

/* المسح على شاشة الصنايعي: بيرجّع الشنطة ومراحلها الجاهزة، ومنها يستلم على طول. */
async function scanMyWork(code) {
  const box = $('#mwResult');
  if (!code) { box.innerHTML = '<div class="err">امسح باركود أو اكتب الكود</div>'; return; }
  box.innerHTML = '<div class="empty">بيدوّر…</div>';
  try {
    const res = await rpc('rpc_scan_bundle', { p_code: code });
    const mine = (await rpc('rpc_my_work')).available.filter((r) => r.bundle_id === res.bundle_id);
    const stages = res.ready_stages || [];
    box.innerHTML = `
      <div class="card">
        <b>الشنطة ${esc(String(code).toUpperCase())}</b>
        ${res.held_by
          ? `<p class="hint" style="margin:6px 0 0">مع ${esc(res.held_by)} دلوقتي.</p>`
          : stages.length
            ? `<p class="hint" style="margin:6px 0 0">المراحل الجاهزة: ${stages.map((s) => esc(s.name)).join(' · ')}</p>`
            : '<p class="hint" style="margin:6px 0 0">مفيش مرحلة جاهزة للشنطة دي — لسه مستنية اللي قبلها.</p>'}
        <div style="margin-top:12px;display:flex;gap:8px;flex-wrap:wrap">
          ${mine.map((r) => `<button class="btn btn-primary btn-sm" data-take="${esc(r.bundle_id)}"
              data-stage="${esc(r.stage_code)}">استلام ${esc(r.stage_name || stageAr(r.stage_code))}</button>`).join('')}
          <a class="btn btn-ghost btn-sm" href="#order/${esc(res.order_id)}">تفاصيل الأمر</a>
        </div>
      </div>`;
    box.querySelectorAll('[data-take]').forEach((b) => {
      b.onclick = () => claimWork(b.dataset.take, b.dataset.stage);
    });
  } catch (e) { box.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* ============================================================================
