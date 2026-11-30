/*
   أوامر القص
   ==========================================================================
   المستند اللي القصّار بيرجّع بيه الورقة: «قصّيت كام، وطلعت كام شنطة».

   ليه شاشة مستقلة: القص قبل كده كان زرار في تبويب الشنط، والتعديل كان
   بيتم شنطة شنطة. المستخدم طلب إن التعديل يبقى على أمر القص نفسه — العدد
   اللي اتقص والشنط اللي طلعت — عشان الفاقد يبان في مكانه بدل ما يتوزّع
   على الشنط. الشاشة دي هي المكان ده.

   القاعدة اللي بتحكم التعديل: طالما مفيش صنايعي استلم شغل على الشنط (بعد
   القص)، الأمر مفتوح للتعديل. أول استلام بيقفل العدد، لأن الأجر اتحسب عليه.
   ========================================================================== */

/* ألوان حالة المستند. معدّل مش خطأ — ده مستند اتصحّح، فبياخد لون محايد. */
const CUT_STATUS = {
  active: ['مفتوح', 'chip-open'],
  corrected: ['اتعدّل', 'chip-warn'],
  cancelled: ['ملغي', 'chip-bad'],
};

async function pageCutOrders() {
  loading();
  const q = (window.__cutQ || '').trim();
  const dateFilter = window.__cutDateFilter || (window.__cutDateFilter = { from: '', to: '' });
  const page = await OB.viewPage('cut_orders', {}, {
    limit: 100, dateRange: dateFilter,
    search: { value: q, columns: ['code', 'order_code', 'customer_name'] },
  });
  const rows = page.rows.filter((row) => row.status !== 'cancelled');

  const card = (c) => {
    const [label, cls] = CUT_STATUS[c.status] || [c.status, 'chip-open'];
    const variance = Number(c.variance_qty || 0);
    return `<div class="cust-row">
      <a class="btn btn-ghost btn-sm cut-open" href="#cut-order/${esc(c.id)}">فتح</a>
      <div class="cust-money">
        <div><span class="cust-lbl">اتقص</span><b>${num(c.declared_qty)}</b></div>
        <div><span class="cust-lbl">شنط</span><b>${num(c.bundle_count)} · ${num(c.cut_qty)} قطعة</b></div>
        <div><span class="cust-lbl">الفاقد</span>
          <b class="${variance > 0 ? 'cust-due' : ''}">${num(variance)}</b></div>
      </div>
      <div class="cust-who">
        <div class="cust-name">${esc(c.order_code)} — ${esc(c.model_name || '')}</div>
        <div class="cust-meta">
          <span class="mono">${esc(c.code)}</span>
          <span class="chip ${cls}">${esc(label)}</span>
          ${c.is_backfilled ? '<span class="chip chip-idle">مرحّل</span>' : ''}
          ${c.has_work ? '<span class="chip chip-done">عليه شغل</span>' : ''}
          <span>${esc(c.customer_name || '—')}</span>
          <span>${dateAr(c.cut_date)}</span>
        </div>
      </div>
    </div>`;
  };

  app.innerHTML = `
    ${pageHead('أوامر القص', `عرض ${num(rows.length)} أمر قص`)}
    <section class="card">
      <div class="card-head">
        <h2>كل أوامر القص</h2>
        <input class="input" id="cutSearch" style="max-width:260px" placeholder="كود المستند أو الأمر أو العميل"
          value="${esc(q)}" autocomplete="off">
      </div>
      <div class="period-btns" role="group" aria-label="فترة أوامر القص">
        ${datePeriodButtons(window.__cutPeriod || '', false)}
        <button class="btn btn-sm btn-ghost" id="cutDateClear" type="button">مسح الفترة</button>
      </div>
      <div class="period-dates">
        <label><span class="label">من</span><input class="input date-in" id="cutFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateFilter.from))}"></label>
        <label><span class="label">إلى</span><input class="input date-in" id="cutTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateFilter.to))}"></label>
      </div>
      ${rows.length ? `<div class="cust-list">${rows.map(card).join('')}</div>`
    : '<p class="hint">مفيش أوامر قص لسه. أمر القص بيتعمل لما تنفّذ القص من شاشة الأمر.</p>'}
    </section>`;

  const applyCutDates = (from, to) => {
    window.__cutDateFilter = { from: from || '', to: to || '' };
    window.__cutPeriod = ''; pageCutOrders();
  };
  onDateFilter('#cutFrom', (value) => applyCutDates(value, dateFilter.to));
  onDateFilter('#cutTo', (value) => applyCutDates(dateFilter.from, value));
  app.querySelectorAll('[data-range-kind]').forEach((button) => {
    button.onclick = () => {
      const kind = button.dataset.rangeKind;
      window.__cutOffset = window.__cutPeriod === kind ? Number(window.__cutOffset || 0) + 1 : 0;
      window.__cutPeriod = kind;
      const [from, to] = datePeriodRange(kind, window.__cutOffset);
      window.__cutDateFilter = { from, to }; pageCutOrders();
    };
  });
  $('#cutDateClear').onclick = () => {
    window.__cutDateFilter = { from: '', to: '' }; window.__cutPeriod = ''; window.__cutOffset = 0;
    pageCutOrders();
  };

  const box = document.getElementById('cutSearch');
  if (box) {
    box.oninput = () => {
      window.__cutQ = box.value;
      clearTimeout(window.__cutT);
      window.__cutT = setTimeout(() => pageCutOrders(), 350);
    };
  }
}

/* تفاصيل أمر قص واحد: الهيدر بالأرقام، وجدول الشنط اللي طلعت منه.
   التعديل بيفتح على نفس الجدول — نفس الشكل اللي المستخدم شايفه، مش شاشة
   تانية بأرقام تانية. */
async function pageCutOrder(id) {
  loading();
  const all = await view('cut_orders');
  const c = (all || []).find((r) => r.id === id);
  if (!c) {
    app.innerHTML = `<div class="err">أمر القص مش موجود</div>`;
    return;
  }
  const bundles = await view('bundles', { order_id: c.order_id }).catch(() => []);
  /* v_ui_bundles بيسمّي المفتاح id، والـRPC بيستقبل bundle_id — نطابقه هنا
     مرة واحدة بدل ما كل سطر في النافذة يفتكر إنه شنطة جديدة. */
  const lines = (bundles || [])
    .filter((b) => b.cut_id === id && b.status !== 'cancelled')
    .map((b) => ({ ...b, bundle_id: b.id }));
  const [label, cls] = CUT_STATUS[c.status] || [c.status, 'chip-open'];
  const editable = c.status !== 'cancelled' && !c.has_work;

  app.innerHTML = `
    ${pageHead(`أمر قص ${c.code}`, `${c.order_code} — ${c.model_name || ''}`,
    `<a class="btn btn-ghost" href="#cut-orders">كل الأوامر</a>`)}
    <section class="card">
      <div class="card-head">
        <h2>الورقة</h2>
        ${lines.length ? '<button class="btn btn-ghost btn-sm" id="cutPrintLabels">طباعة باركود الشنط</button>' : ''}
        ${can('system.settings.manage') ? '<button class="btn btn-ghost btn-sm" id="cutLabelSetup">إعدادات الليبل</button>' : ''}
        <span class="chip ${cls}">${esc(label)}</span>
      </div>
      <div class="cust-money" style="display:flex;gap:24px;flex-wrap:wrap">
        <div><span class="cust-lbl">العدد المعلن</span><b>${num(c.declared_qty)}</b></div>
        <div><span class="cust-lbl">الشنط</span><b>${num(c.bundle_count)}</b></div>
        <div><span class="cust-lbl">مجموع القطع</span><b>${num(c.cut_qty)}</b></div>
        <div><span class="cust-lbl">الفاقد</span><b>${num(c.variance_qty)}</b></div>
        <div><span class="cust-lbl">التاريخ</span><b>${dateAr(c.cut_date)}</b></div>
      </div>
      ${c.has_work
    ? '<p class="hint">فيه شغل مستلم على الشنط، فالأمر مقفول للتعديل. الأجر اتحسب على الأعداد دي، وتغييرها بعده بيكسر الحساب.</p>'
    : (c.status === 'cancelled' ? '<p class="hint">المستند ملغي.</p>'
      : '<p class="hint">لسه مفيش صنايعي استلم شغل — تقدر تعدّل العدد والشنط.</p>')}
      ${editable && can('production.cutting.execute')
    ? `<div style="display:flex;gap:8px;flex-wrap:wrap;margin-top:12px">
          <button class="btn btn-primary" id="cutEdit">تعديل أمر القص</button>
        </div>` : ''}
    </section>

    <section class="card">
      <div class="card-head"><h2>الشنط اللي طلعت</h2></div>
      ${tbl([
    { label: 'الكود', render: (b) => `<span class="mono">${esc(b.op_code)}</span>` },
    { label: 'اللون', render: (b) => esc(b.colour_label || b.color || '—') },
    { label: 'المقاس', render: (b) => esc(b.size || '—') },
    { label: 'القطع', num: true, render: (b) => num(b.quantity) },
  ], lines, 'مفيش شنط في المستند ده')}
    </section>`;

  const labelSetup = document.getElementById('cutLabelSetup');
  if (labelSetup) labelSetup.onclick = () => openLabelSettingsDialog();

  const printBtn = document.getElementById('cutPrintLabels');
  if (printBtn) printBtn.onclick = () => printAllLabels({
    code: c.order_code, model_name: c.model_name, customer_name: c.customer_name,
  }, lines);

  const btn = document.getElementById('cutEdit');
  if (btn) btn.onclick = () => editCutOrder(c, lines);
}

/* نافذة التعديل. الحقول بتيجي مليانة بالأرقام الحالية، والمستخدم بيغيّر
   اللي محتاج يتغيّر. السطر الفاضي معناه شنطة جديدة، والسطر اللي بيتشال
   بيتلغي (لو مالهوش شغل).
   بنبعت الحالة النهائية كلها مرة واحدة، مش فرق — عشان لو حد تاني عدّل في
   نفس الوقت، القيمة الأخيرة تبقى هي الصح ومفيش التباس. */
function editCutOrder(c, lines) {
  const mask = document.createElement('div');
  mask.className = 'mask';
  const rowHtml = (l, i) => `<tr data-row="${i}">
      <td>${l.bundle_id
    ? `<span class="mono">${esc(l.op_code)}</span>
           <input type="hidden" data-bid value="${esc(l.bundle_id)}">`
    : '<input class="input" data-new-size placeholder="مقاس" style="max-width:90px" dir="ltr">'}
      </td>
      <td>${l.bundle_id ? esc(l.colour_label || l.color || '—')
    : '<input class="input" data-new-color placeholder="لون" style="max-width:120px">'}</td>
      <td><input class="input" data-qty type="number" min="1" step="1"
        value="${esc(String(l.quantity))}" style="max-width:100px" dir="ltr"></td>
      <td>${l.bundle_id ? `<button type="button" class="btn btn-danger btn-sm" data-del>شيل</button>` : ''}</td>
    </tr>`;

  mask.innerHTML = `<form class="modal" style="max-width:640px">
    <div class="modal-head">
      <h3>تعديل أمر القص ${esc(c.code)}</h3>
      <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
    </div>
    <div class="field">
      <label class="label" for="cutDeclared">العدد اللي اتقص</label>
      <input class="input" id="cutDeclared" type="number" min="0" step="1"
        value="${esc(String(c.declared_qty))}" dir="ltr" required>
      <div class="hint">الرقم اللي القصّار قاله. الفرق بينه وبين مجموع الشنط هو الفاقد.</div>
    </div>
    <table class="tbl"><thead><tr>
      <th>الكود</th><th>اللون</th><th>القطع</th><th></th>
    </tr></thead><tbody id="cutRows">
      ${lines.map((l, i) => rowHtml(l, i)).join('')}
    </tbody></table>
    <div style="display:flex;gap:8px;margin-top:8px">
      <button type="button" class="btn btn-ghost btn-sm" id="cutAddRow">إضافة شنطة</button>
      <span class="hint" id="cutSum" style="margin:0"></span>
    </div>
    <div class="field" style="margin-top:12px">
      <label class="label" for="cutReason">سبب التعديل</label>
      <textarea class="input" id="cutReason" rows="2" required></textarea>
    </div>
    <div class="acts">
      <button type="submit" class="btn btn-primary" id="cutSave">حفظ التعديل</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  document.body.appendChild(mask);

  const tbody = mask.querySelector('#cutRows');
  const sumEl = mask.querySelector('#cutSum');
  const recalc = () => {
    const total = [...tbody.querySelectorAll('[data-qty]')]
      .reduce((s, el) => s + (Number(el.value) || 0), 0);
    const declared = Number(mask.querySelector('#cutDeclared').value) || 0;
    sumEl.textContent = `مجموع الشنط ${num(total)} · الفاقد ${num(declared - total)}`;
  };
  recalc();
  tbody.addEventListener('input', recalc);
  mask.querySelector('#cutDeclared').addEventListener('input', recalc);

  let rowSeq = lines.length;
  mask.querySelector('#cutAddRow').onclick = () => {
    const tr = document.createElement('tr');
    tr.dataset.row = String(rowSeq);
    rowSeq += 1;
    tr.innerHTML = `<td><input class="input" data-new-size placeholder="مقاس" style="max-width:90px" dir="ltr"></td>
      <td><input class="input" data-new-color placeholder="لون" style="max-width:120px"></td>
      <td><input class="input" data-qty type="number" min="1" step="1" value="1" style="max-width:100px" dir="ltr"></td>
      <td><button type="button" class="btn btn-ghost btn-sm" data-del>شيل</button></td>`;
    tbody.appendChild(tr);
    recalc();
  };

  tbody.addEventListener('click', (e) => {
    const del = e.target.closest('[data-del]');
    if (!del) return;
    del.closest('tr').remove();
    recalc();
  });

  const close = () => mask.remove();
  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };

  mask.querySelector('form').onsubmit = async (e) => {
    e.preventDefault();
    const reason = mask.querySelector('#cutReason').value.trim();
    if (!reason) { mask.querySelector('#cutReason').focus(); return; }

    const out = [];
    tbody.querySelectorAll('tr').forEach((tr) => {
      const qty = Number(tr.querySelector('[data-qty]').value);
      if (!qty || qty <= 0) return;
      const bid = tr.querySelector('[data-bid]');
      if (bid) {
        out.push({ bundle_id: bid.value, quantity: qty });
      } else {
        out.push({
          quantity: qty,
          size: (tr.querySelector('[data-new-size]').value || '').trim(),
          color: (tr.querySelector('[data-new-color]').value || '').trim(),
        });
      }
    });

    if (!out.length) { sumEl.textContent = 'لازم شنطة واحدة على الأقل'; return; }

    const save = mask.querySelector('#cutSave');
    save.disabled = true;
    try {
      const res = await rpc('rpc_correct_cut_order', {
        p_cut_order: c.id,
        p_lines: out,
        p_declared: Number(mask.querySelector('#cutDeclared').value) || 0,
        p_reason: reason,
        p_key: `cut-fix-${c.id}-${Date.now()}`,
      });
      close();
      toast(`اتعدّل — الشنط ${num(res.pieces)} والفاقد ${num(res.variance)}`);
      pageCutOrder(c.id);
    } catch (err) {
      save.disabled = false;
      sumEl.textContent = humanError(err);
    }
  };
}
