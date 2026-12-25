   رئيس العمال — مسح الباركود بالكاميرا + تسليم/استلام
   ========================================================================== */
let scanStream = null;
let scanTimer = null;
let QUICK_RECEIVE_MODE = false;

async function pageForeman() {
  loading();
  const workers = await view('workers');
  window.__workers = workers.filter((w) => w.kind === 'worker' && w.is_active);
  const tab = window.__foremanTab || 'available';

  app.innerHTML = `
    ${pageHead('رئيس العمال', 'اكتب كود الشنطة وسلّم أو استلم الشغل')}

    <div class="help-col">
    <div class="card">
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        <input id="fCode" class="input mono" placeholder="اكتب كود الشنطة" autocomplete="off"
               aria-label="كود الشنطة" dir="ltr" autocapitalize="characters" spellcheck="false"
               style="flex:1;min-width:10rem;height:56px;text-align:center;font-size:24px;font-weight:700;letter-spacing:.1em">
        <button class="btn btn-primary" id="fFind" style="height:56px;padding:0 24px;font-size:18px">بحث</button>
        <button class="btn btn-ghost" id="fCam" style="height:56px;padding:0 16px;font-size:18px">${btnIcon('camera', 'امسح بالكاميرا')}</button>
        <button class="btn ${QUICK_RECEIVE_MODE ? 'btn-primary' : 'btn-ghost'}" id="fQuick"
          aria-pressed="${QUICK_RECEIVE_MODE ? 'true' : 'false'}"
          style="height:56px;padding:0 16px;font-size:18px">${btnIcon('check', QUICK_RECEIVE_MODE ? 'إيقاف الاستلام السريع' : 'تشغيل الاستلام السريع')}</button>
      </div>
      <div id="camBox" style="margin-top:12px"></div>
    </div>

    <div id="fResult"></div>

    <section class="card">
      <div class="card-head">
        <h2>الشغل مع الصنايعية</h2>
        <button class="btn btn-ghost btn-sm" id="fRefresh">تحديث</button>
      </div>
      <div style="margin-bottom:16px">
        ${segFilter('foreman', [
    ['available', 'الشغل المتاح للتسليم'],
    ['pending', 'مستني قرارك'],
    ['received', 'اعتمدته'],
    ['byworker', 'بالفرد'],
  ], tab)}
      </div>
      <div id="fQueue"><div class="empty">بيحمّل…</div></div>
    </section>
    </div>`;

  $('#fFind').onclick = () => lookupBundle($('#fCode').value.trim());
  $('#fCode').addEventListener('keydown', (e) => { if (e.key === 'Enter') lookupBundle(e.target.value.trim()); });
  $('#fCam').onclick = () => startScan();
  $('#fQuick').onclick = () => quickReceive();
  $('#fRefresh').onclick = () => loadQueue(tab);
  $('#fCode').focus();
  bindSeg('foreman', (v) => { window.__foremanTab = v; pageForeman(); });
  loadQueue(tab);
}

/* ============================================================================
   Tab meanings, and the three filters that follow from them:

   available  — work the foreman can hand out now: the stage before it is done,
                nothing is sitting open with a worker, and the stage itself is
                not finished. This is the only list where «تسليم» makes sense.
   pending    — the worker delivered and is waiting for a decision. «اعتماد» is
                the whole point here; it is the step that pays the worker.
   received   — the stage closed and its quantity moved on.
   ========================================================================== */
async function loadQueue(tab) {
  const box = $('#fQueue');
  if (!box) return;
  if (tab === 'byworker') { loadByWorker(box); return; }
  try {
    const rows = await view('bundle_queue');
    if (tab === 'pending') return loadPendingApproval(box, rows);

    const picked = tab === 'received'
      ? rows.filter((r) => r.stage_done && !r.open_assignment)
      : rows.filter((r) => r.deps_done && !r.stage_done && !r.open_assignment
        && Number(r.remaining_qty || 0) > 0);

    box.innerHTML = tbl([
      { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
      { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
      { label: 'المقاس', key: 'size' },
      { label: 'اللون', render: (r) => esc(colourAr(r.colour_label)) },
      { label: 'المتبقي', num: true, render: (r) => num(r.remaining_qty) },
      { label: 'المرحلة', render: (r) => esc(stageAr(r.stage_code)) },
      { label: 'سعر القطعة', num: true, render: (r) => money(r.piece_price) },
      { label: '', render: (r) => (tab === 'available'
        ? `<button class="btn btn-primary btn-sm" data-assign="${esc(r.bundle_code)}"
            data-stage="${esc(r.stage_code)}" data-rate="${esc(r.piece_price)}">تسليم</button>`
        : gate('production.order.view',
          `<a class="btn btn-ghost btn-sm" href="#order/${esc(r.order_id)}">فتح الأمر</a>`,
          '<span class="hint">—</span>')) },
    ], picked, tab === 'available'
      ? 'مفيش شغل جاهز للتسليم دلوقتي'
      : 'مفيش شغل اعتمدته لسه');

    box.querySelectorAll('[data-assign]').forEach((b) => {
      b.onclick = () => assignStage(b.dataset.assign, b.dataset.stage, b.dataset.rate);
    });
  } catch (e) { box.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* بالفرد: نفس شغل «مستني قرارك» بس مجمّع على صاحب الشغل. رئيس العمال
   بيسأل «إيه اللي مع محمد؟» ويستلمه كله مرة واحدة بدل ما يفتح شنطة شنطة.
   الكميات من open_quantity مش quantity — ده اللي التعيين نفسه بيعدّ عليه. */
async function loadByWorker(box) {
  try {
    const rows = await view('bundle_queue');
    const held = rows.filter((r) => r.open_assignment && r.current_holder);
    if (!held.length) {
      box.innerHTML = '<div class="empty">مفيش شغل مع حد دلوقتي</div>';
      return;
    }
    const byPerson = new Map();
    held.forEach((r) => {
      const key = r.current_holder;
      if (!byPerson.has(key)) byPerson.set(key, []);
      byPerson.get(key).push(r);
    });

    /* «استلام الكل» بيقبل الكمية كاملة — ومينفعش يشتغل على صف الصنايعي سلّمه
       بمرفوض، لأن الإيصال هيسجل ١٢٠ مقبول لتسليم فيه ٢ مرفوضة. عشان كده
       الزرار بيستثني أي صف عليه تسليم ويقول للرئيس يفتحه بنفسه. */
    const cards = [...byPerson.entries()].map(([person, list]) => {
      const plain = list.filter((r) => !r.submission_id);
      const total = list.reduce((n, r) => n + Number(r.open_quantity || 0), 0);
      return `<div class="card" style="margin-bottom:12px">
        <div class="card-head">
          <h3 style="margin:0">${esc(person)}</h3>
          <span style="flex:1"></span>
          <span class="hint">${num(list.length)} شنطة · ${num(total)} قطعة</span>
          ${plain.length
    ? `<button class="btn btn-primary btn-sm" data-recall="${esc(person)}">استلام الكل (${num(plain.length)})</button>`
    : '<span class="hint">كل الشغل مسلَّم — اعتمده من «مستني قرارك»</span>'}
        </div>
        ${tbl([
    { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
    { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
    { label: 'المرحلة', render: (r) => esc(stageAr(r.stage_code)) },
    { label: 'العدد', num: true, render: (r) => num(r.open_quantity) },
    { label: 'سلّم', num: true, render: (r) => (r.submission_id ? num(r.submitted_qty) : '<span class="hint">لسه</span>') },
    { label: '', render: (r) => `<button class="btn ${r.submission_id ? 'btn-primary' : 'btn-ghost'} btn-sm"
      data-recv="${esc(r.open_assignment_id)}"
      data-qty="${esc(r.open_quantity)}"
      data-sub="${r.submission_id ? '1' : '0'}"
      data-acc="${esc(r.submitted_qty ?? '')}"
      data-rej="${esc(r.submitted_rejected_qty ?? '')}">${r.submission_id ? 'اعتماد التسليم' : 'استلام واعتماد'}</button>` },
        ], list, '')}
      </div>`;
    }).join('');

    box.innerHTML = cards;
    box.querySelectorAll('[data-recv]').forEach((b) => {
      b.onclick = () => approveAssignment(
        b.dataset.recv,
        Number(b.dataset.qty || 0),
        b.dataset.sub === '1'
          ? { fromSubmission: true, accepted: Number(b.dataset.acc || 0),
              rejected: Number(b.dataset.rej || 0) }
          : null,
      );
    });
    box.querySelectorAll('[data-recall]').forEach((b) => {
      b.onclick = () => receiveAllFrom(b.dataset.recall, byPerson.get(b.dataset.recall) || []);
    });
  } catch (e) { box.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* استلام الكل من فرد: بيمشي على الشنط واحدة واحدة. لو واحدة فشلت بنكمّل
   الباقي ونقول في الآخر إيه اللي عدّى وإيه اللي لأ — أسوأ حاجة إن الشغل
   يتسجل نصّه والسكرين يقول «تم» من غير ما حد يعرف. */
async function receiveAllFrom(person, list) {
  const plain = list.filter((r) => !r.submission_id);
  if (!plain.length) return;
  const ok = await confirmDialog({
    title: 'استلام الكل',
    body: `استلام <b>${num(plain.length)}</b> شنطة من <b>${esc(person)}</b> بالعدد الكامل مقبول؟`,
    confirmLabel: 'استلام الكل', danger: false,
  });
  if (!ok) return;
  let done = 0;
  const failed = [];
  for (const r of plain) {
    try {
      await rpc('rpc_receive_work', {
        p_assignment: r.open_assignment_id,
        p_accepted: Number(r.open_quantity || 0),
        p_rejected: 0,
        p_rework: 0,
      });
      done += 1;
    } catch (e) { failed.push(`${r.bundle_code}: ${humanError(e)}`); }
  }
  if (failed.length) {
    notifyErr(`اتسجل ${done} وفشل ${failed.length} — ${failed[0]}`);
  } else {
    notify(`اتسجل استلام ${done} شنطة من ${person}`);
  }
  loadQueue(window.__foremanTab || 'available');
}

/* نافذة الاستلام والاعتماد.
   ---------------------------------
   خانة «المقبول» مش بتتكتب بإيد — بتتحسب: الكمية ناقص المرفوض ناقص الإعادة.
   السبب إن rpc_receive_work بيرفض الاستلام لو المقبول + المرفوض + الإعادة
   ما ساويش كمية التعيين، والنافذة القديمة كانت بتسمح بالاتنين يتكتبوا بحرية
   فالسرفر يرفض بعد ما الرئيس يخلص. دلوقتي الرقم بيفضل مظبوط لوحده وطول ما
   هو مظبوط الزرار شغال.

   الزرار اسمه «استلام واعتماد» لأنه بيعمل الخطوتين مع بعض: الاستلام
   (work_receipts) والاعتماد (تحويل التعيين لـ'received') في نداء واحد. */
function receiveApproveDialog({ title, qty, accepted, rejected, rework, showRework }) {
  return new Promise((resolve) => {
    const total = Number(qty) || 0;
    const mask = document.createElement('div');
    mask.className = 'mask';
    mask.innerHTML = `<form class="modal">
      <div class="modal-head">
        <h3>${esc(title)}</h3>
        <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
      </div>
      <p class="hint" style="margin:0 0 12px">الكمية اللي على الصنايعي: <b>${num(total)}</b> قطعة</p>
      <div class="field">
        <label class="label" for="raAcc">العدد المقبول</label>
        <input class="input" id="raAcc" name="accepted" type="number" inputmode="numeric"
               value="${esc(String(accepted))}" readonly
               style="font-size:22px;font-weight:700;height:52px">
        <div class="hint">بيتحسب لوحده: الكمية ناقص المرفوض${showRework ? ' ناقص الإعادة' : ''}</div>
      </div>
      <div class="field">
        <label class="label" for="raRej">المرفوض</label>
        <input class="input" id="raRej" name="rejected" type="number" inputmode="numeric"
               min="0" max="${esc(String(total))}" value="${esc(String(rejected))}" required>
      </div>
      ${showRework ? `<div class="field">
        <label class="label" for="raRew">الإعادة</label>
        <input class="input" id="raRew" name="rework" type="number" inputmode="numeric"
               min="0" max="${esc(String(total))}" value="${esc(String(rework))}">
      </div>` : ''}
      <div class="field" id="raReasonField" style="display:none">
        <label class="label" for="raReason">سبب الرفض</label>
        <select class="input" id="raReason" name="reason">
          <option value="">اختار السبب</option>
          ${Object.entries(REASON_NAMES).map(([code, label]) =>
            `<option value="${esc(code)}">${esc(label)}</option>`).join('')}
        </select>
      </div>
      <p class="hint" id="raSum" style="margin:12px 0 0"></p>
      <div class="acts">
        <button type="submit" class="btn btn-primary" id="raGo">استلام واعتماد</button>
        <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
      </div>
    </form>`;
    document.body.appendChild(mask);

    const accEl = mask.querySelector('#raAcc');
    const rejEl = mask.querySelector('#raRej');
    const rewEl = mask.querySelector('#raRew');
    const reasonEl = mask.querySelector('#raReason');
    const reasonField = mask.querySelector('#raReasonField');
    const sumEl = mask.querySelector('#raSum');
    const goEl = mask.querySelector('#raGo');

    /* المرفوض والإعادة مع بعض ما يعدّوش الكمية. لو عدّوا، بنقصّهم عند الكمية
       بدل ما نسيب الرقم غلط والزرار يتقفل من غير ما الرئيس يفهم ليه. */
    const clamp = () => {
      const r = Math.max(0, Math.min(total, Number(rejEl.value || 0)));
      let w = rewEl ? Math.max(0, Math.min(total, Number(rewEl.value || 0))) : 0;
      if (r + w > total) w = Math.max(0, total - r);
      if (rewEl) rewEl.value = String(w);
      return { r, w };
    };

    const sync = () => {
      const { r, w } = clamp();
      const acc = Math.max(0, total - r - w);
      accEl.value = String(acc);
      if (reasonField) reasonField.style.display = r > 0 ? '' : 'none';
      const ok = acc + r + w === total && acc > 0;
      sumEl.textContent = acc > 0
        ? `المقبول ${num(acc)} + المرفوض ${num(r)}${w ? ` + الإعادة ${num(w)}` : ''} = ${num(acc + r + w)} من ${num(total)}`
        : 'لازم يفضل قطعة واحدة مقبولة على الأقل';
      sumEl.style.color = ok ? 'var(--good)' : 'var(--bad)';
      goEl.disabled = !ok;
      return { acc, r, w };
    };

    [rejEl, rewEl].forEach((el) => { if (el) el.oninput = sync; });
    sync();

    const close = (val) => { mask.remove(); resolve(val); };

    mask.querySelector('form').onsubmit = (e) => {
      e.preventDefault();
      const { acc, r, w } = sync();
      if (acc <= 0) return;
      if (r > 0 && !reasonEl.value) {
        notifyErr('اختار سبب الرفض');
        reasonEl.focus();
        return;
      }
      close({ accepted: acc, rejected: r, rework: w, reason: reasonEl.value || null });
    };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
    rejEl.focus();
    rejEl.select();
  });
}

/* استلام واعتماد في خطوة واحدة. rpc_receive_work هو نفسه اللي بيعتمد:
   بيسجّل الإيصال (والأجر) ويحوّل التعيين لـreceived. مفيش خطوة تانية
   مستنية — ده اللي بيخلي الزرار «استلام واعتماد» مش زرارين.

   الأسباب بتروح في p_reject_reasons (jsonb) مش p_reason. الدالة معندهاش
   معامل اسمه p_reason، وأي نداء بيبعته كان بيرجع 404 من PostgREST والاستلام
   كله يفشل — ده اللي كان بيمنع أي استلام فيه مرفوض من إنه يتسجل. */
async function approveAssignment(assignmentId, qty, prefill) {
  const picked = await receiveApproveDialog({
    title: prefill && prefill.fromSubmission ? 'اعتماد تسليم الصنايعي' : 'استلام الشغل واعتماده',
    qty,
    accepted: prefill ? prefill.accepted : qty,
    rejected: prefill ? prefill.rejected : 0,
    rework: prefill ? prefill.rework || 0 : 0,
    showRework: true,
  });
  if (!picked) return;
  try {
    await rpc('rpc_receive_work', {
      p_assignment: assignmentId,
      p_accepted: picked.accepted,
      p_rejected: picked.rejected,
      p_rework: picked.rework,
      p_reject_reasons: picked.rejected > 0
        ? [{ reason_code: picked.reason, qty: picked.rejected }]
        : [],
    });
    notify(`اتستلم واتعتمد — ${num(picked.accepted)} قطعة مقبولة`);
    loadQueue(window.__foremanTab || 'available');
  } catch (e) { notifyErr(humanError(e)); }
}

async function assignStage(bundleCode, stageCode, defaultRate) {
  const workers = window.__workers || [];
  if (!workers.length) { notifyErr('مفيش صنايعية نشطين'); return; }
  try {
    const picked = await formDialog('تسليم شنطة لصنايعي', [
      { key: 'employee', label: 'الصنايعي', type: 'select', required: true,
        options: workers.map((w) => ({
          value: w.id,
          label: `${w.name}${w.job_title ? ' — ' + w.job_title : ''}`,
        })) },
      { key: 'rate', label: 'سعر القطعة (ج.م)', type: 'number', min: 0, step: '0.01',
        required: true, value: defaultRate,
        hint: 'سعر الخطة الافتراضي. عدّله للسعر المتفق عليه مع الصنايعي ده — التعديل يسري على التسليم ده بس.' },
    ]);
    if (!picked) return;
    const rate = String(picked.rate ?? '').trim();
    await rpc('rpc_assign_bundle', {
      p_code: bundleCode, p_stage: stageCode, p_employee: picked.employee,
      p_rate: rate === '' ? null : Number(rate),
    });
    notify('اتسلّمت الشنطة للصنايعي');
    loadQueue(window.__foremanTab || 'available');
  } catch (e) { notifyErr(humanError(e)); }
}

/* «مستني قرارك»: الشغل اللي على صنايعي ومستني قرار، وقدام كل واحدة
   زرار واحد بيتبدل نصه حسب الحالة (الزراران المنفصلان «استلام» و«اعتماد»
   كانا بينادوا نفس الدالة ونفس النافذة):
   • الصنايعي سلّم على النظام (submission_id موجود) ← «اعتماد تسليم الصنايعي»
     والنافذة متعبّية من تسليمه، وجنبه زرار «رفض» منفصل.
   • الصنايعي لسه ما سلّمش ← «استلام الشغل واعتماده» مع شرح ظاهر إن الرئيس
     هيراجع الشغل بنفسه ويسجّل المقبول والمرفوض (الشغل ممكن يكون خلص بإيده
     بره النظام).

   النافذة هي نفسها في الحالتين: المقبول بيتحسب لوحده من الكمية ناقص المرفوض،
   وزر النافذة «استلام واعتماد» لأنه بيسجّل الإيصال ويعتمد في نداء واحد. */
async function loadPendingApproval(box, cachedRows) {
  try {
    const rows = cachedRows || (await view('bundle_queue'));
    /* «مستني قرار» = عليه تعيين مفتوح. اللي سلّم بيبان فيه submission_id،
       واللي لسه مع الصنايعي بس فيه open_assignment. */
    const held = rows.filter((r) => r.open_assignment && r.current_holder);
    if (!held.length) {
      box.innerHTML = '<div class="empty">مفيش شغل مستني قرارك دلوقتي. سلّم شنطة لصنايعي وهيظهر هنا لما يسلّمها أو تستلمها منه.</div>';
      return;
    }
    box.innerHTML = tbl([
      { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
      { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
      { label: 'المرحلة', render: (r) => esc(stageAr(r.stage_code)) },
      { label: 'الصنايعي', render: (r) => esc(r.current_holder || '—') },
      { label: 'العدد', num: true, render: (r) => num(r.open_quantity) },
      { label: 'سلّم', num: true, render: (r) => (r.submission_id ? num(r.submitted_qty) : '<span class="hint">لسه</span>') },
      { label: 'مرفوض', num: true, render: (r) => (r.submission_id ? num(r.submitted_rejected_qty) : '—') },
      { label: 'من', render: (r) => (r.submit_date ? esc(dateAr(r.submit_date)) : '—') },
      {
        label: '',
        render: (r) => `<div style="display:flex;gap:6px;flex-wrap:wrap;align-items:flex-start">
          <span>
            <button class="btn btn-primary btn-sm" data-recv="${esc(r.open_assignment_id)}"
              data-qty="${esc(r.open_quantity)}"
              data-sub="${r.submission_id ? '1' : '0'}"
              data-acc="${esc(r.submitted_qty ?? '')}"
              data-rej="${esc(r.submitted_rejected_qty ?? '')}">${r.submission_id ? 'اعتماد تسليم الصنايعي' : 'استلام الشغل واعتماده'}</button>
            ${r.submission_id ? '' : '<span class="hint" style="display:block;margin-top:4px">الصنايعي لسه ما سلّم على النظام — راجع الشغل بنفسك وسجّله</span>'}
          </span>
          ${r.submission_id ? `<button class="btn btn-ghost btn-sm" data-reject="${esc(r.open_assignment_id)}"
            title="رفض التسليم كله ورجوعه للصنايعي">رفض</button>` : ''}
        </div>`,
      },
    ], held, 'مفيش شغل مستني قرارك');

    const want = (btn) => ({
      fromSubmission: btn.dataset.sub === '1',
      accepted: Number(btn.dataset.acc || 0),
      rejected: Number(btn.dataset.rej || 0),
    });
    box.querySelectorAll('[data-recv]').forEach((b) => {
      b.onclick = () => approveAssignment(b.dataset.recv, Number(b.dataset.qty || 0), want(b));
    });
    box.querySelectorAll('[data-reject]').forEach((b) => {
      b.onclick = () => rejectSubmission(b.dataset.reject);
    });
  } catch (e) { box.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* الرفض بيرجّع الشغل زي ما هو؛ السبب إلزامي عشان الصنايعي يعرف يصلّح إيه. */
async function rejectSubmission(assignmentId) {
  try {
    const fields = reasonField();
    const picked = await formDialog('رفض التسليم',
      fields.length ? fields : [{ key: 'reason', label: 'السبب', required: true,
        hint: 'الصنايعي هيشوف السبب ده' }]);
    if (!picked || !picked.reason) return;
    await rpc('rpc_reject_submission', {
      p_assignment: assignmentId,
      p_reason: picked.reason,
    });
    notify('رجع الشغل للصنايعي');
    loadQueue(window.__foremanTab || 'available');
  } catch (e) { notifyErr(humanError(e)); }
}

function quickReceive() {
  QUICK_RECEIVE_MODE = !QUICK_RECEIVE_MODE;
  const b = $('#fQuick');
  if (b) { b.className = 'btn ' + (QUICK_RECEIVE_MODE ? 'btn-primary' : 'btn-ghost'); b.setAttribute('aria-pressed', String(QUICK_RECEIVE_MODE)); b.innerHTML = btnIcon('check', QUICK_RECEIVE_MODE ? 'إيقاف الاستلام السريع' : 'تشغيل الاستلام السريع'); }
  notify(QUICK_RECEIVE_MODE ? 'الاستلام السريع شغّال — تأكيد واحد يقبل كامل الكمية' : 'الاستلام السريع اتوقف — الاستلام التفصيلي متاح');
}

/* الوضع السريع ما بيعيشش برّه شاشة رئيس العمال: مغادرة الشاشة بتقفله
   تلقائيًا (بيتنادى من الراوتر في كل تغيير مسار) عشان الرئيس ما ينساش
   إنه سابه شغّال ويلاقي الشنطة الجاية بتتسجّل بقبول كامل وهي فيها مرفوض. */
function resetQuickReceiveOnLeave() {
  QUICK_RECEIVE_MODE = false;
}

/* The camera box, the input it fills and what to do with the value differ per
   screen, so they are parameters rather than assumptions about the foreman page. */
async function startScan(inputId = 'fCode', onFound = null, boxId = 'camBox') {
  const box = $('#' + boxId);
  if (!('BarcodeDetector' in window)) {
    box.innerHTML = `<div class="note">المتصفح ده مش بيدعم قراءة الباركود بالكاميرا.
      استخدم كروم على أندرويد، أو اكتب الكود في الخانة فوق.</div>`;
    return;
  }
  if (scanStream) { stopScan(boxId); return; }
  try {
    scanStream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: 'environment' } });
  } catch (e) {
    box.innerHTML = `<div class="note">مش قادر أفتح الكاميرا (${esc(e.name)}). لازم تسمح بالكاميرا أو تستخدم HTTPS.</div>`;
    return;
  }
  box.innerHTML = `
    <div style="position:relative;border-radius:12px;overflow:hidden;background:#000;max-width:420px">
      <video id="camVideo" autoplay playsinline muted style="width:100%;display:block"></video>
      <div style="position:absolute;inset:14% 8%;border:2px solid var(--scan-frame);border-radius:10px;pointer-events:none"></div>
    </div>
    <div style="margin-top:8px"><button class="btn btn-ghost btn-sm" id="camStop">إيقاف الكاميرا</button></div>`;
  const video = $('#camVideo');
  video.srcObject = scanStream;
  $('#camStop').onclick = () => stopScan(boxId);

  const detector = new BarcodeDetector({ formats: ['code_128', 'code_39', 'ean_13', 'qr_code'] });
  scanTimer = setInterval(async () => {
    if (!scanStream || video.readyState < 2) return;
    try {
      const found = await detector.detect(video);
      if (found.length) {
        const value = found[0].rawValue;
        stopScan(boxId);
        const input = $('#' + inputId);
        if (input) input.value = value;
        if (onFound) onFound(value); else lookupBundle(value);
      }
    } catch (e) { /* إطار مش مقروء — نكمل */ }
  }, 250);
}

/* Called with no argument when leaving a screen: whichever page was scanning, its
   preview box has to be emptied, so both known boxes are cleared. */
function stopScan(boxId = null) {
  if (scanTimer) { clearInterval(scanTimer); scanTimer = null; }
  if (scanStream) {
    scanStream.getTracks().forEach((t) => t.stop());
    scanStream = null;
  }
  (boxId ? ['#' + boxId] : ['#camBox', '#mwScan'])
    .forEach((sel) => { const box = $(sel); if (box) box.innerHTML = ''; });
}

async function lookupBundle(code) {
  const box = $('#fResult');
  if (!code) { box.innerHTML = '<div class="err">اكتب كود الشنطة</div>'; return; }
  box.innerHTML = '<div class="empty">بيدوّر…</div>';
  const up = code.toUpperCase();

  const bundles = await view('bundles');
  let b = bundles.find((r) => String(r.code).toUpperCase() === up
    || String(r.barcode || '').toUpperCase() === up
    || String(r.op_code || '').toUpperCase() === up);

  if (!b) { box.innerHTML = `<div class="err">مفيش شنطة أو قطعة بالكود ${esc(up)}</div>`; return; }

  const stages = (await view('order_stages', { order_id: b.order_id })).filter((s) => s.order_id === b.order_id);
  // Gating is per bundle: a stage opens only when its own predecessors were
  // received for this bundle, not just somewhere in the order.
  const queue = await view('bundle_queue', { order_id: b.order_id });
  const mine = queue.filter((q) => q.bundle_id === b.id);
  const openStage = mine.find((q) => q.open_assignment);
  const available = mine.filter((q) => q.deps_done && !q.stage_done && !q.open_assignment);
  const stageName = (c) => (stages.find((s) => s.code === c) || {}).name_ar || c;

  box.innerHTML = `
    <div class="card">
      <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:12px;flex-wrap:wrap">
        <div>
          <div style="font-size:1.3rem;font-weight:700" class="mono">${esc(b.code)}</div>
          <div class="hint">${esc(b.order_code)} · ${esc(b.model_name)} · ${esc(b.customer_name)}</div>
        </div>
        ${chip(b.status)}
      </div>
      <div class="grid g4" style="margin-top:14px">
        <button type="button" class="kpi kpi-link" data-kpi-scroll="fAction"><span class="lbl" style="display:block">المقاس</span><span class="val" style="display:block">${esc(b.size)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
        <button type="button" class="kpi kpi-link" data-kpi-scroll="fAction"><span class="lbl" style="display:block">اللون</span><span class="val" style="display:block;font-size:1rem">${esc(colourAr(b.colour_label))}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
        <button type="button" class="kpi kpi-link" data-kpi-scroll="fAction"><span class="lbl" style="display:block">عدد القطع</span><span class="val" style="display:block">${num(b.quantity)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
        <button type="button" class="kpi kpi-link" data-kpi-scroll="fAction"><span class="lbl" style="display:block">المرحلة الحالية</span>
          <span class="val" style="display:block;font-size:1rem">${esc(b.current_stage ? stageName(b.current_stage) : '—')}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      </div>
      <div style="margin-top:14px;text-align:center">
        ${barcodeSVG(b.barcode || b.code, { height: 52, unit: 1.9 })}
        <div class="hint mono" style="margin-top:4px">${esc(b.barcode || b.code)}</div>
      </div>
      <p class="hint" style="margin:10px 0 0">أكواد التشغيل: <b class="mono">${esc(b.first_code || '—')}</b> →
         <b class="mono">${esc(b.last_code || '—')}</b> (${num(b.code_count)} قطعة)</p>
    </div>

    ${openStage ? `<div class="card" style="border-color:var(--warn-line);background:var(--warn-bg)">
        <b>الشنطة مع ${esc(openStage.current_holder || '—')}</b>
        <p class="hint" style="margin:6px 0 0">المرحلة: ${esc(stageName(openStage.stage_code))} — العدد ${num(openStage.open_quantity)}</p>
      </div>` : ''}

    <div id="fAction"></div>`;

  if (openStage) renderReceive(openStage);
  else renderAssign(b, available);
}

/* بعد كل تسليم أو استلام الخانة بتفضى والنتيجة بتتشال، عشان رئيس العمال
   يمسح الشنطة اللي بعدها على طول بدل ما يمسح الكود القديم بإيده. */
function resetForNextBag(message) {
  if (message) notify(message);
  const code = $('#fCode');
  if (code) { code.value = ''; code.focus(); }
  const res = $('#fResult');
  if (res) res.innerHTML = '<div class="empty">جاهز للشنطة اللي بعدها — امسح الكود أو اكتبه</div>';
  loadQueue(window.__foremanTab || 'available');
}

function renderAssign(b, available) {
  const box = $('#fAction');
  const workers = window.__workers || [];
  if (!available.length) {
    box.innerHTML = '<div class="card"><div class="empty">كل المراحل المتاحة للشنطة دي خلصت</div></div>';
    return;
  }
  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">تسليم شنطة لصنايعي</h2>
      <div class="grid g2">
        <div><label class="label">المرحلة</label>
          <select id="aStage">${available.map((s) =>
            `<option value="${esc(s.stage_code)}">${esc(s.stage_name)} — ${money(s.rate)}/قطعة</option>`).join('')}</select></div>
        <div><label class="label">الصنايعي</label>
          <select id="aEmp">${workers.map((w) =>
            `<option value="${esc(w.id)}">${esc(w.name)}${w.job_title ? ' — ' + esc(w.job_title) : ''}</option>`).join('')}</select></div>
      </div>
      <div style="margin-top:12px">
        <label class="label" for="aRate">سعر القطعة (ج.م)</label>
        <input id="aRate" class="input" type="number" min="0" step="0.01"
          value="${esc(String(available[0].rate ?? ''))}">
        <div class="hint">سعر الخطة الافتراضي — عدّله للسعر المتفق عليه مع الصنايعي ده. التعديل يسري على التسليم ده بس.</div>
      </div>
      <div style="margin-top:12px;display:flex;gap:8px;flex-wrap:wrap">
        <button class="btn btn-primary" id="aGo">سلّم الشنطة</button>
        ${PROFILE?.employee_id ? '<button class="btn btn-ghost" id="aSelf">استلمها لنفسي</button>' : ''}
      </div>
    </div>`;

  const stageRow = () => available.find((s) => s.stage_code === $('#aStage').value) || available[0];
  const rateArg = () => {
    const raw = $('#aRate').value.trim();
    return raw === '' ? null : Number(raw);
  };
  $('#aStage').onchange = () => { $('#aRate').value = stageRow().rate ?? ''; };

  $('#aGo').onclick = async () => {
    try {
      await rpc('rpc_assign_bundle', {
        p_code: b.code, p_stage: $('#aStage').value, p_employee: $('#aEmp').value,
        p_rate: rateArg(),
      });
      resetForNextBag('اتسلّمت الشنطة');
    } catch (e) { notifyErr(humanError(e)); }
  };

  const selfBtn = $('#aSelf');
  if (selfBtn) selfBtn.onclick = async () => {
    try {
      /* Handing a bundle to yourself is still an assignment; v2 has no separate
         self-claim RPC, so it goes through the same one with your own employee id. */
      await rpc('rpc_assign_bundle', {
        p_code: b.code, p_stage: $('#aStage').value, p_employee: PROFILE.employee_id,
        p_rate: rateArg(),
      });
      resetForNextBag('الشنطة بقت في إيدك');
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* stageRow is the bundle_queue row for the stage the worker is holding, so the
   panel opens on the quantity the assignment actually carries — not the
   bundle's full quantity, which is wrong the moment a stage is partially done. */
function renderReceive(stageRow) {
  const box = $('#fAction');
  const qty = Number(stageRow.open_quantity || 0);
  if (QUICK_RECEIVE_MODE) {
    /* لو الصنايعي سلّم وفيه مرفوض، القبول الكامل هيبلع المرفوض من غير ما حد
       ياخد باله — فالسريع بيتقفل هنا وبيتحوّل للاستلام التفصيلي. */
    const hasRejected = Boolean(stageRow.submission_id) && Number(stageRow.submitted_rejected_qty || 0) > 0;
    box.innerHTML = `<div class="card quick-receive-card"><h2>استلام سريع</h2>
      <p class="hint">الشنطة <b class="mono">${esc(stageRow.bundle_code || '')}</b>${stageRow.current_holder ? ` مع <b>${esc(stageRow.current_holder)}</b>` : ''}${stageRow.stage_code ? ` — ${esc(stageAr(stageRow.stage_code))}` : ''}</p>
      <p class="hint">قبول كامل الكمية: <b>${num(qty)}</b> قطعة. لو فيه مرفوض أو إعادة أوقف الوضع السريع.</p>
      ${hasRejected ? '<p class="hint" style="color:var(--bad)">الصنايعي سلّم وفيه مرفوض — أوقف الاستلام السريع من الزر اللي فوق وهيظهر لك الاستلام التفصيلي.</p>' : ''}
      <button class="btn btn-primary" id="rQuickGo" ${hasRejected ? 'disabled' : ''}>تأكيد استلام كامل الكمية</button></div>`;
    const quickBtn = $('#rQuickGo');
    if (quickBtn) quickBtn.onclick = async () => {
      const btn = $('#rQuickGo');
      if (!btn || btn.disabled) return;
      const ok = await confirmDialog({
        title: 'تأكيد الاستلام السريع',
        body: `هيتسجّل استلام <b>${num(qty)} قطعة</b> من شنطة <b>${esc(stageRow.bundle_code || '')}</b>${stageRow.current_holder ? ` مع <b>${esc(stageRow.current_holder)}</b>` : ''} كمقبول بالكامل.`,
        confirmLabel: 'تأكيد الاستلام', danger: false,
      });
      if (!ok) return;
      btn.disabled = true;
      try {
        await rpc('rpc_receive_work', {
          p_assignment: stageRow.open_assignment_id, p_accepted: qty, p_rejected: 0, p_rework: 0,
        });
        resetForNextBag('اتسجل الاستلام السريع — كامل الكمية مقبول');
      } catch (e) { btn.disabled = false; notifyErr(humanError(e)); }
    };
    return;
  }
  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">استلام الشغل واعتماده</h2>
      <p class="hint">الكمية اللي على الصنايعي: <b>${num(qty)}</b> قطعة</p>
      ${stageRow.submission_id ? `<p class="hint" style="margin:6px 0 0">الصنايعي سلّم
        <b>${num(stageRow.submitted_qty)}</b>${Number(stageRow.submitted_rejected_qty) > 0
    ? ` ومرفوض <b>${num(stageRow.submitted_rejected_qty)}</b>` : ''}</p>` : ''}
      <div style="margin-top:12px"><button class="btn btn-primary" id="rGo">استلام واعتماد</button></div>
    </div>`;

  $('#rGo').onclick = async () => {
    try {
      await approveAssignment(stageRow.open_assignment_id, qty,
        stageRow.submission_id
          ? { fromSubmission: true, accepted: Number(stageRow.submitted_qty || 0),
              rejected: Number(stageRow.submitted_rejected_qty || 0) }
          : null);
      resetForNextBag(null);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* ============================================================================
