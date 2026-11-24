   رئيس العمال — مسح الباركود بالكاميرا + تسليم/استلام
   ========================================================================== */
let scanStream = null;
let scanTimer = null;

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
        <button class="btn btn-ghost" id="fQuick" style="height:56px;padding:0 16px;font-size:18px">${btnIcon('check', 'استلام سريع')}</button>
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
        ${segFilter('foreman', [['available', 'المتاح للتسليم'], ['received', 'تم استلامه'],
    ['byworker', 'بالفرد']], tab)}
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

/* الطابور: «المتاح» = شنطة عند صنايعي ومستنية الاستلام،
   «تم استلامه» = خلصت مرحلة وبقت جاهزة تروح للمرحلة اللي بعدها. */
async function loadQueue(tab) {
  const box = $('#fQueue');
  if (!box) return;
  if (tab === 'byworker') { loadByWorker(box); return; }
  try {
    const rows = await view('bundle_queue');
    const picked = tab === 'received'
      ? rows.filter((r) => r.stage_done && !r.open_assignment)
      : rows.filter((r) => r.open_assignment && r.current_holder);
    box.innerHTML = tbl([
      { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
      { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
      { label: 'المقاس', key: 'size' },
      { label: 'اللون', render: (r) => esc(colourAr(r.colour_label)) },
      { label: 'العدد', num: true, render: (r) => num(r.quantity) },
      { label: 'المرحلة', render: (r) => esc(stageAr(r.stage_code)) },
      { label: 'عند', render: (r) => esc(r.current_holder || '—') },
      { label: '', render: (r) => (tab === 'available'
        ? `<button class="btn btn-ghost btn-sm" data-rec="${esc(r.open_assignment)}">استلام</button>`
        : gate('production.order.view',
          `<a class="btn btn-ghost btn-sm" href="#order/${esc(r.order_id)}">فتح الأمر</a>`,
          '<span class="hint">—</span>')) },
    ], picked, tab === 'available' ? 'مفيش شغل مع الصنايعية دلوقتي' : 'مفيش شغل اتستلم لسه');

    box.querySelectorAll('[data-rec]').forEach((b) => {
      b.onclick = () => receiveAssignment(b.dataset.rec);
    });
  } catch (e) { box.innerHTML = `<div class="err">${esc(humanError(e))}</div>`; }
}

/* بالفرد: نفس شغل «المتاح» بس مجمّع على صاحب الشغل. رئيس العمال بيسأل
   «إيه اللي مع محمد؟» ويستلمه كله مرة واحدة بدل ما يفتح شنطة شنطة. */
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

    const cards = [...byPerson.entries()].map(([person, list]) => {
      const total = list.reduce((n, r) => n + Number(r.quantity || 0), 0);
      return `<div class="card" style="margin-bottom:12px">
        <div class="card-head">
          <h3 style="margin:0">${esc(person)}</h3>
          <span style="flex:1"></span>
          <span class="hint">${num(list.length)} شنطة · ${num(total)} قطعة</span>
          <button class="btn btn-primary btn-sm" data-recall="${esc(person)}">استلام الكل</button>
        </div>
        ${tbl([
    { label: 'الشنطة', render: (r) => `<span class="mono">${esc(r.bundle_code)}</span>` },
    { label: 'الأمر', render: (r) => `<span class="mono hint">${esc(r.order_code)}</span>` },
    { label: 'المرحلة', render: (r) => esc(stageAr(r.stage_code)) },
    { label: 'العدد', num: true, render: (r) => num(r.quantity) },
    { label: '', render: (r) => `<button class="btn btn-ghost btn-sm"
        data-rec="${esc(r.open_assignment)}" data-qty="${esc(r.quantity)}">استلام</button>` },
        ], list, '')}
      </div>`;
    }).join('');

    box.innerHTML = cards;
    box.querySelectorAll('[data-rec]').forEach((b) => {
      b.onclick = () => receiveAssignment(b.dataset.rec, Number(b.dataset.qty || 0));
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
  if (!list.length) return;
  const ok = window.confirm(`استلام ${list.length} شنطة من ${person} بالعدد الكامل مقبول؟`);
  if (!ok) return;
  let done = 0;
  const failed = [];
  for (const r of list) {
    try {
      await rpc('rpc_receive_work', {
        p_assignment: r.open_assignment,
        p_accepted: Number(r.quantity || 0),
        p_rejected: 0,
        p_rework: 0,
        p_reason: null,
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

async function receiveAssignment(assignmentId, suggestedQty) {
  try {
    const picked = await formDialog('استلام الشغل', [
      { key: 'accepted', label: 'العدد المقبول', type: 'number', min: 0, required: true,
        value: suggestedQty ? String(suggestedQty) : '' },
      { key: 'rejected', label: 'المرفوض', type: 'number', min: 0, value: '0' },
      { key: 'reason', label: 'سبب الرفض', hint: 'لو فيه مرفوض' },
    ]);
    if (!picked) return;
    await rpc('rpc_receive_work', {
      p_assignment: assignmentId,
      p_accepted: Number(picked.accepted || 0),
      p_rejected: Number(picked.rejected || 0),
      p_rework: 0,
      p_reason: picked.reason || null,
    });
    notify('اتسجل الاستلام');
    loadQueue(window.__foremanTab || 'available');
  } catch (e) { notifyErr(humanError(e)); }
}

/* استلام سريع: بنستلم كل الشغل المتاح بالعدد المطلوب من غير ما نفتح شنطة شنطة. */
async function quickReceive() {
  const box = $('#fQueue');
  if (!box) return;
  const rows = await view('bundle_queue');
  const ready = rows.filter((r) => r.open_assignment && r.current_holder);
  if (!ready.length) { notify('مفيش شغل متاح للاستلام'); return; }

  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal modal-wide">
    <h3>استلام سريع</h3>
    <p class="hint">كل شنطة هتتسجل بالعدد الكامل مقبول. عدّل اللي تحبه.</p>
    <div class="tbl-wrap"><table class="tbl">
      <thead><tr><th>الشنطة</th><th>المرحلة</th><th>عند</th><th>العدد</th><th>مقبول</th><th>مرفوض</th></tr></thead>
      <tbody>${ready.map((r) => `<tr>
        <td><span class="mono">${esc(r.bundle_code)}</span></td>
        <td>${esc(stageAr(r.stage_code))}</td>
        <td>${esc(r.current_holder || '—')}</td>
        <td class="num">${num(r.quantity)}</td>
        <td><input class="input input-sm" type="number" min="0" value="${Number(r.quantity)}"
          data-acc="${esc(r.open_assignment)}"></td>
        <td><input class="input input-sm" type="number" min="0" value="0"
          data-rej="${esc(r.open_assignment)}"></td>
      </tr>`).join('')}</tbody>
    </table></div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">استلام الكل</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  const form = mask.querySelector('form');
  const close = () => mask.remove();

  form.onsubmit = async (e) => {
    e.preventDefault();
    close();
    let ok = 0, failed = 0;
    for (const r of ready) {
      const accEl = form.querySelector(`[data-acc="${r.open_assignment}"]`);
      const rejEl = form.querySelector(`[data-rej="${r.open_assignment}"]`);
      const acc = accEl ? Number(accEl.value || 0) : Number(r.quantity);
      const rej = rejEl ? Number(rejEl.value || 0) : 0;
      if (!acc && !rej) continue;
      try {
        await rpc('rpc_receive_work', {
          p_assignment: r.open_assignment, p_accepted: acc, p_rejected: rej, p_rework: 0,
        });
        ok += 1;
      } catch (err) { failed += 1; }
    }
    notify(failed ? `اتسجل ${ok} — فشل ${failed}` : `اتسجل استلام ${ok} شنطة`);
    loadQueue(window.__foremanTab || 'available');
  };
  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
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
        <div class="kpi"><div class="lbl">المقاس</div><div class="val">${esc(b.size)}</div></div>
        <div class="kpi"><div class="lbl">اللون</div><div class="val" style="font-size:1rem">${esc(colourAr(b.colour_label))}</div></div>
        <div class="kpi"><div class="lbl">عدد القطع</div><div class="val">${num(b.quantity)}</div></div>
        <div class="kpi"><div class="lbl">المرحلة الحالية</div>
          <div class="val" style="font-size:1rem">${esc(b.current_stage ? stageName(b.current_stage) : '—')}</div></div>
      </div>
      <div style="margin-top:14px;text-align:center">
        ${barcodeSVG(b.barcode || b.code, { height: 52, unit: 1.9 })}
        <div class="hint mono" style="margin-top:4px">${esc(b.barcode || b.code)}</div>
      </div>
      <p class="hint" style="margin:10px 0 0">أكواد التشغيل: <b class="mono">${esc(b.first_code || '—')}</b> →
         <b class="mono">${esc(b.last_code || '—')}</b> (${num(b.code_count)} قطعة)</p>
    </div>

    ${b.current_stage ? `<div class="card" style="border-color:var(--warn-line);background:var(--warn-bg)">
        <b>الشنطة مع ${esc(b.current_holder || '—')}</b>
        <p class="hint" style="margin:6px 0 0">المرحلة: ${esc(stageName(b.current_stage))} — العدد ${num(b.quantity)}</p>
      </div>` : ''}

    <div id="fAction"></div>`;

  if (openStage) renderReceive(b);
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
            `<option value="${esc(s.stage_code)}">${esc(s.stage_name)} — ${money(s.piece_price)}/قطعة</option>`).join('')}</select></div>
        <div><label class="label">الصنايعي</label>
          <select id="aEmp">${workers.map((w) =>
            `<option value="${esc(w.id)}">${esc(w.name)}${w.job_title ? ' — ' + esc(w.job_title) : ''}</option>`).join('')}</select></div>
      </div>
      <div style="margin-top:12px;display:flex;gap:8px;flex-wrap:wrap">
        <button class="btn btn-primary" id="aGo">سلّم الشنطة</button>
        ${PROFILE?.employee_id ? '<button class="btn btn-ghost" id="aSelf">استلمها لنفسي</button>' : ''}
      </div>
    </div>`;

  $('#aGo').onclick = async () => {
    try {
      await rpc('rpc_assign_bundle', {
        p_code: b.code, p_stage: $('#aStage').value, p_employee: $('#aEmp').value,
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
      });
      resetForNextBag('الشنطة بقت في إيدك');
    } catch (e) { notifyErr(humanError(e)); }
  };
}

function renderReceive(b) {
  const box = $('#fAction');
  const qty = Number(b.quantity);
  box.innerHTML = `
    <div class="card">
      <h2 style="margin-top:0">استلام الشغل</h2>
      <p class="hint">الكمية المسلّمة: <b>${num(qty)}</b> قطعة</p>
      <div class="grid g3" style="margin-top:10px">
        <div><label class="label">المقبول</label><input id="rAcc" class="input" type="number" min="0" value="${qty}"></div>
        <div><label class="label">المرفوض</label><input id="rRej" class="input" type="number" min="0" value="0"></div>
        <div><label class="label">الإعادة</label><input id="rRew" class="input" type="number" min="0" value="0"></div>
      </div>
      <div style="margin-top:10px"><label class="label">سبب الرفض</label>
        <input id="rWhy" class="input" placeholder="خياطة، قص، بقعة…"></div>
      <p class="hint" id="rSum" style="margin:10px 0 0"></p>
      <div style="margin-top:12px"><button class="btn btn-primary" id="rGo">استلام الشغل</button></div>
    </div>`;

  const sum = () => {
    const a = Number($('#rAcc').value || 0), r = Number($('#rRej').value || 0), w = Number($('#rRew').value || 0);
    const t = a + r + w;
    const el = $('#rSum');
    el.textContent = `المجموع ${num(t)} من ${num(qty)}` + (t === qty ? ' ✓' : ' — لازم يساوي الكمية');
    el.style.color = t === qty ? 'var(--good)' : 'var(--bad)';
  };
  ['#rAcc', '#rRej', '#rRew'].forEach((s) => { $(s).oninput = sum; });
  sum();

  $('#rGo').onclick = async () => {
    try {
      const rows = await view('assignments', { bundle_id: b.id });
      const open = rows.find((r) => !r.received_at);
      if (!open) throw new Error('E_ASSIGNMENT_OPEN_NOT_FOUND');
      await rpc('rpc_receive_work', {
        p_assignment: open.id,
        p_accepted: Number($('#rAcc').value || 0),
        p_rejected: Number($('#rRej').value || 0),
        p_rework: Number($('#rRew').value || 0),
        p_reason: $('#rWhy').value.trim() || null,
      });
      resetForNextBag('اتسجل الاستلام');
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* ============================================================================
