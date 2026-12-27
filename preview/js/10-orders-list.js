/* ============================================================================
   أوامر التشغيل
   ========================================================================== */
async function pageOrders() {
  const filter = window.__orderFilter === 'completed' || window.__orderFilter === 'all' ? window.__orderFilter : 'open';
  const dateFilter = window.__orderDateFilter || (window.__orderDateFilter = { from: '', to: '' });
  const cols = [
    { label: 'الكود', render: (r) => `<a class="link mono" href="#order/${r.id}">${esc(r.code)}</a>` },
    { label: 'العميل', key: 'customer_name' },
    { label: 'الموديل', key: 'model_name' },
    { label: 'الكمية', num: true, render: (r) => num(r.quantity) },
    { label: 'اتقص', num: true, render: (r) => num(r.cut_quantity) },
    { label: 'الشنط', num: true, render: (r) => num(r.bundle_count) },
    { label: 'الحالة', render: (r) => chip(r.status) },
    { label: 'ميعاد التسليم', render: (r) => dateAr(r.due_date) },
    { label: 'التسليم', render: (r) => {
      const ordered = Number(r.quantity || 0);
      const delivered = Number(r.delivered_quantity || r.delivered || 0);
      const pct = ordered > 0 ? Math.max(0, Math.min(100, Math.round(delivered / ordered * 100))) : 0;
      return `<div style="display:flex;align-items:center;gap:8px">
        <div class="bar" style="width:70px"><i style="width:${pct}%"></i></div>
        <span class="hint">${pct}%</span></div>`;
    } },
  ];
  let rows = [];
  let cursor = null;
  let hasMore = false;
  let busy = false;
  const rowHref = (r) => `order/${r.id}`;

  const updateMore = () => {
    const button = $('#ordersMore');
    if (!button) return;
    button.hidden = !hasMore;
    button.disabled = busy;
    button.textContent = busy ? 'بيحمّل…' : 'تحميل المزيد';
  };
  const loadNext = async (first = false) => {
    if (busy || (!first && !hasMore)) return;
    busy = true;
    updateMore();
    try {
      const page = await OB.viewPage('orders', filter === 'all' ? {} : { status: filter }, {
        limit: 100, cursor, dateRange: dateFilter,
      });
      const visibleRows = page.rows.filter((row) => row.status !== 'cancelled');
      rows.push(...visibleRows);
      cursor = page.nextCursor;
      hasMore = page.hasMore;
      if (first) {
        app.innerHTML = `
          ${pageHead('أوامر التشغيل', '',
            `${gate('production.order.view',
              `<a class="btn btn-ghost" href="#templates">${btnIcon('file', 'قوالب المراحل')}</a>`)}
             ${gate('production.order.create',
              `<a class="btn btn-primary" href="#order-new">${btnIcon('plus', 'أمر جديد')}</a>`)}`)}
          <div class="card">
            <h2>الأوامر</h2>
            <div style="margin-bottom:12px">
              ${segFilter('order', [['open', 'مفتوح'], ['completed', 'مكتمل'], ['all', 'الكل']], filter)}
            </div>
            <div class="period-btns" role="group" aria-label="فترة أوامر الإنتاج">
              ${datePeriodButtons(window.__orderPeriod || '', false, dateFilter.from, dateFilter.to)}
              <button class="btn btn-sm btn-ghost" id="ordersDateClear" type="button">مسح الفترة</button>
            </div>
            <div class="period-dates">
              <label><span class="label">من</span><input class="input date-in" id="ordersFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateFilter.from))}"></label>
              <label><span class="label">إلى</span><input class="input date-in" id="ordersTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateFilter.to))}"></label>
            </div>
            ${tbl(cols, rows, 'مفيش أوامر في التصنيف ده', null, null,
              { tbodyId: 'ordersRows', rowHref })}
            <div style="display:flex;justify-content:center;margin-top:12px">
              <button class="btn btn-ghost" id="ordersMore" ${hasMore ? '' : 'hidden'}>تحميل المزيد</button>
            </div>
          </div>`;
        bindSeg('order', (v) => { window.__orderFilter = v; pageOrders(); });
        const applyOrderDates = (from, to) => {
          window.__orderDateFilter = { from: from || '', to: to || '' };
          window.__orderPeriod = '';
          pageOrders();
        };
        onDateRangeFilter('#ordersFrom', '#ordersTo', applyOrderDates);
        app.querySelectorAll('[data-range-kind]').forEach((button) => {
          button.onclick = () => {
            const kind = button.dataset.rangeKind;
            window.__orderOffset = window.__orderPeriod === kind ? Number(window.__orderOffset || 0) + 1 : 0;
            window.__orderPeriod = kind;
            const [from, to] = datePeriodRange(kind, window.__orderOffset);
            window.__orderDateFilter = { from, to };
            pageOrders();
          };
        });
        $('#ordersDateClear').onclick = () => {
          window.__orderDateFilter = { from: '', to: '' };
          window.__orderPeriod = ''; window.__orderOffset = 0;
          pageOrders();
        };
        const button = $('#ordersMore');
        if (button) button.onclick = () => loadNext(false);
      } else {
        tblAppendRows($('#ordersRows'), cols, visibleRows, rowHref);
      }
    } catch (error) {
      /* القائمة كانت بتعرض «مفيش أوامر» لما القراءة نفسها تفشل، فاللي عنده
         صلاحية يشوف أوامر كان بيقراها كأن مفيش شغل — والسبب الحقيقي (صلاحية
         ناقصة على الـview) كان بيضيع. دلوقتي الشاشة بتقول اللي حصل. */
      if (first) {
        app.innerHTML = `
          ${pageHead('أوامر التشغيل', '')}
          <div class="card">
            <div class="err">${esc(humanError(error))}</div>
            <div style="margin-top:12px">
              <button class="btn btn-ghost" data-reload>إعادة تحميل</button>
            </div>
          </div>`;
        const reload = app.querySelector('[data-reload]');
        if (reload) reload.onclick = () => location.reload();
      } else {
        notifyErr(humanError(error));
      }
    } finally {
      busy = false;
      updateMore();
    }
  };

  loading();
  await loadNext(true);
}
async function pageOrderNew() {
  loading();
  const [customers, templates, m] = await Promise.all([
    view('customers'), table('workflow_templates').catch(() => []), meta(),
  ]);
  const active = customers.filter((c) => c.is_active);
  /* لو القوالب مش مقروءة تحت الصلاحيات الحالية، بنكمل بالمراحل الافتراضية
     اللي meta() بيرجّعها، عشان إنشاء الأمر مايتعطّلش. */
  const tplList = templates.length ? templates : [{ id: '', name_ar: 'القالب الافتراضي', is_default: true }];
  let stageRows = [];

  app.innerHTML = `
    ${pageHead('إنشاء الأمر', '')}

    <h2>بيانات الأمر</h2>
    <div class="card">
      <div class="grid g2">
        <div><label class="label" for="oCustomer">العميل</label>
          <select id="oCustomer" class="input"><option value="">— اختار —</option>
            ${active.map((c) => `<option value="${esc(c.id)}">${esc(c.name)}</option>`).join('')}
          </select></div>
      </div>
      <div class="grid g2" style="margin-top:12px">
        <div><label class="label" for="oModel">الموديل</label>
          <input id="oModel" class="input" placeholder="جاكيت تومي"></div>
        <div><label class="label" for="oPrice">سعر التصنيع للقطعة</label>
          <input id="oPrice" class="input" type="number" min="0" step="0.01" value="0"></div>
      </div>
      <div style="margin-top:12px">
        <label class="label">صورة الموديل</label>
        <div style="display:flex;align-items:center;gap:10px;flex-wrap:wrap">
          <label class="btn btn-ghost btn-sm" for="oModelPhoto">
            ${btnIcon('camera', 'اختار صورة')}</label>
          <input id="oModelPhoto" type="file" accept="image/*" style="display:none">
          <span class="hint" id="oModelPhotoHint">مش مطلوبة — بتساعد الصنايعي يشوف الشكل</span>
        </div>
        <div id="oModelPhotoPreview" style="margin-top:8px"></div>
      </div>
      <div class="grid g2" style="margin-top:12px">
        <div><label class="label" for="oQty">عدد القطع</label>
          <input id="oQty" class="input" type="number" min="1" value="0"></div>
        <div><label class="label" for="oDue">ميعاد التسليم</label>
          <input class="input date-in" id="oDue" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10"></div>
      </div>
      <p class="hint">الألوان والمقاسات بتتحدد عند القص</p>
      <div style="margin-top:12px"><label class="label" for="oNotes">ملاحظات</label>
        <input id="oNotes" class="input"></div>
    </div>

    <h2>مراحل التشغيل</h2>
    <div class="card tight" style="margin-bottom:10px">
      <label class="label" for="oTemplate">قالب المراحل</label>
      <select id="oTemplate" class="input">
        ${tplList.map((t) => `<option value="${esc(t.id)}"
          ${t.is_default ? 'selected' : ''}>${esc(t.name_ar || t.name)}</option>`).join('')}
      </select>
      ${gate('production.order.view',
        '<div class="hint"><a class="link" href="#templates">تعديل القوالب</a></div>')}
    </div>
    <div id="tplStages"><div class="empty">بيحمّل…</div></div>

    <div style="margin-top:16px;display:flex;gap:8px">
      <button class="btn btn-primary" id="oSave">إنشاء الأمر</button>
      <a class="btn btn-ghost" href="#orders">إلغاء</a>
    </div>`;

  /* المراحل بتتعرض كصفوف قابلة للتعديل: سعر وميعاد لكل مرحلة،
     زي المرجع بالظبط. القالب بيحدد المراحل والاعتماديات. */
  const loadStages = async () => {
    const tpl = $('#oTemplate').value;
    stageRows = tpl
      ? await view('template_stages', { template_id: tpl })
      : (m.stages || []);
    stageRows = [...stageRows].sort((a, b) => Number(a.seq) - Number(b.seq));

    $('#tplStages').innerHTML = stageRows.length ? `<div class="card">
      <div class="stage-list">
        ${stageRows.map((s, i) => `<div class="stage-row">
          <div class="stage-num">${num(s.seq)}</div>
          <div class="stage-name"><b>${esc(s.name_ar)}</b>
            <div class="hint">${Array.isArray(s.depends_on) && s.depends_on.length
              ? 'بعد: ' + esc(depListIn(s.depends_on, stageRows)) : 'من البداية'}</div></div>
          <div><label class="label">سعر القطعة</label>
            <input class="input input-sm" type="number" min="0" step="0.01"
              data-price="${i}" value="${Number(s.piece_price || 0)}"></div>
          <div><label class="label">الميعاد</label>
            <input class="input input-sm date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" data-due="${i}"
              value="${esc(formatDmy(s.due_date))}"></div>
        </div>`).join('')}
      </div>
    </div>` : '<div class="empty">مفيش مراحل في القالب ده</div>';
  };
  $('#oTemplate').onchange = loadStages;
  loadStages();

  /* الصورة بتتعرض من الملف المحلي قبل الرفع — الرفع نفسه بيحصل بعد إنشاء
     الأمر، لأن مسار التخزين فيه كود الأمر اللي مش معروف غير بعد الحفظ. */
  let modelPhoto = null;
  let modelPhotoPreviewUrl = null;
  const photoInput = $('#oModelPhoto');
  photoInput.onchange = () => {
    const f = photoInput.files && photoInput.files[0];
    const box = $('#oModelPhotoPreview');
    if (modelPhotoPreviewUrl) URL.revokeObjectURL(modelPhotoPreviewUrl);
    modelPhotoPreviewUrl = null;
    if (!f) { modelPhoto = null; box.innerHTML = ''; return; }
    if (!f.type.startsWith('image/')) {
      notifyErr('الملف لازم يكون صورة');
      photoInput.value = '';
      box.innerHTML = '';
      modelPhoto = null;
      return;
    }
    modelPhoto = f;
    modelPhotoPreviewUrl = URL.createObjectURL(f);
    box.innerHTML = `<button type="button" class="model-photo-trigger" data-photo-preview aria-label="تكبير صورة الموديل">
      <img class="model-photo-thumb" alt="صورة الموديل" src="${esc(modelPhotoPreviewUrl)}" loading="lazy" decoding="async"></button>`;
    $('#oModelPhotoHint').textContent = 'هتترفع مع الأمر';
  };

  $('#oSave').onclick = async () => {
    try {
      const cust = $('#oCustomer').value;
      if (!cust) { notifyErr('اختار العميل الأول'); return; }

      const r = await rpc('rpc_create_production_order', {
        p_customer: cust,
        p_model: $('#oModel').value.trim(),
        p_quantity: Number($('#oQty').value || 0),
        p_piece_price: Number($('#oPrice').value || 0),
        p_template: $('#oTemplate').value || null,
        p_due_date: dateVal($('#oDue'), 'ميعاد التسليم'),
        p_notes: $('#oNotes').value.trim() || null,
        /* The order keeps its own copy of the stage list; the RPC does not read
           the template, so the chosen stages travel with the request. */
        p_stages: stageRows.map((s) => ({
          stage_code: s.stage_code,
          name_ar: s.name_ar,
          rate: Number(s.rate || 0),
          depends_on: s.depends_on || [],
        })),
      });

      /* الأسعار والميعاد اللي المستخدم عدّلها بتروح للأمر بعد الإنشاء،
         لأن الإنشاء بينسخ القالب زي ما هو. */
      const edits = stageRows.map((s, i) => ({
        seq: s.seq, code: s.code,
        piece_price: Number($(`[data-price="${i}"]`).value || 0),
        due_date: dateVal($(`[data-due="${i}"]`), 'ميعاد المرحلة'),
      })).filter((e, i) => {
        const orig = stageRows[i];
        return e.piece_price !== Number(orig.piece_price || 0)
          || e.due_date !== (orig.due_date || null);
      });

      if (edits.length) {
        try {
          await rpc('rpc_update_order_stages', { p_order: r.id, p_stages: edits });
        } catch (err) { notifyErr(humanError(err)); }
      }

      /* الأمر اتعمل خلاص، والصورة خطوة تانية. لو فشلت الرفع بنقول للمستخدم
         ونوديه لتفاصيل الأمر — مايصحّش نضيّع أمر كامل عشان صورة. */
      if (modelPhoto) {
        try {
          const path = await OB.uploadOrderModelImage(modelPhoto, r.code);
          await rpc('rpc_set_order_model_image', { p_order: r.id, p_path: path });
        } catch (err) {
          notifyErr('الأمر اتعمل بس الصورة ما اترفعتش: ' + humanError(err));
          if (modelPhotoPreviewUrl) URL.revokeObjectURL(modelPhotoPreviewUrl);
          go('#order/' + r.id);
          return;
        }
      }
      if (modelPhotoPreviewUrl) URL.revokeObjectURL(modelPhotoPreviewUrl);
      go('#order/' + r.id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

async function pageTemplates() {
  loading();
  const templates = await table('workflow_templates');
  if (!templates.length) {
    app.innerHTML = `
      ${pageHead('قوالب المراحل',
        'المراحل وأسعار القطعة لكل موديل — الأمر بياخد نسخة وقت إنشاؤه',
        `<a class="btn btn-ghost" href="#orders">رجوع</a>
         <button class="btn btn-primary" id="newTpl">${btnIcon('plus', 'قالب جديد')}</button>`)}
      ${emptyState('file', 'مفيش قوالب لسه', 'اعمل قالب جديد وحدّد مراحله وأسعاره')}`;
    $('#newTpl').onclick = () => renderTemplateEditor(null, []);
    return;
  }

  const list = await Promise.all(templates.map(async (t) => ({
    t, stages: await view('template_stages', { template_id: t.id }),
  })));

  const wanted = String(location.hash.split('/')[1] || '');
  const active = list.find((x) => x.t.id === wanted) || list.find((x) => x.t.is_default) || list[0];

  app.innerHTML = `
    ${pageHead('قوالب المراحل',
      'المراحل وأسعار القطعة لكل موديل — الأمر بياخد نسخة وقت إنشاؤه',
      `<a class="btn btn-ghost" href="#orders">رجوع</a>
       <button class="btn btn-primary" id="newTpl">${btnIcon('plus', 'قالب جديد')}</button>`)}
    <div class="chips" id="tplTabs">
      ${list.map(({ t }) => `<button class="chip ${t.id === active.t.id ? 'chip-open' : 'chip-idle'}"
        data-tab="${esc(t.id)}">${esc(t.name_ar)}${t.is_default ? ' ★' : ''}</button>`).join('')}
    </div>
    <div id="tplBody"></div>`;

  $('#newTpl').onclick = () => renderTemplateEditor(null, []);
  app.querySelectorAll('[data-tab]').forEach((b) => {
    b.onclick = () => {
      location.hash = 'templates/' + b.dataset.tab;
      pageTemplates();
    };
  });

  renderTemplateEditor(active.t, active.stages, list);
}

/* كل مرحلة ليها كارت وأزرار ترتيب، والاعتماديات بتتحدد من المراحل الموجودة بدل كتابة الأكواد يدوي. */
function renderTemplateEditor(tpl, stages, allTemplates) {
  const box = $('#tplBody') || app;
  const rows = stages.length
    ? stages.map((s) => ({
        name_ar: s.name_ar || '', code: s.code || '',
        piece_price: s.piece_price ?? 0,
        depends_on: Array.isArray(s.depends_on) ? s.depends_on.slice() : [],
        is_operations: !!s.is_operations,
        is_final: !!s.is_final,
      }))
    : [blankStage()];

  const draw = () => {
    box.innerHTML = `
      <div class="card">
        <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap">
          <h2 style="margin:0">${tpl ? 'مراحل «' + esc(tpl.name_ar) + '»' : 'قالب جديد'}</h2>
          <div style="display:flex;gap:8px;flex-wrap:wrap">
            ${tpl ? `<button class="btn btn-ghost btn-sm" id="renameTpl">تغيير الاسم</button>` : ''}
            ${tpl && !tpl.is_default
              ? `<button class="btn btn-ghost btn-sm" id="defaultTpl">خليها الافتراضي</button>` : ''}
            ${tpl && tpl.is_active
              ? `<button class="btn btn-danger btn-sm" id="stopTpl">إيقاف القالب</button>` : ''}
          </div>
        </div>
        ${tpl ? `<p class="hint" style="margin:8px 0 0">${tpl.is_default
          ? 'القالب الافتراضي — هو اللي بيتحمّل تلقائي في أوامر التشغيل الجديدة.'
          : 'قالب شغّال. تقدر تخليه الافتراضي أو توقفه.'}</p>` : ''}
        <div id="stageList" style="margin-top:14px"></div>
        <div style="display:flex;gap:8px;margin-top:12px;flex-wrap:wrap">
          <button class="btn btn-ghost" id="addStage">${btnIcon('plus', 'مرحلة')}</button>
          <button class="btn btn-primary" id="saveTpl">حفظ المراحل</button>
        </div>
      </div>`;

    paintStages();

    $('#addStage').onclick = () => { rows.push(blankStage()); paintStages(); };
    const renameBtn = $('#renameTpl');
    if (renameBtn) renameBtn.onclick = () => renameTemplate(tpl);
    const defBtn = $('#defaultTpl');
    if (defBtn) defBtn.onclick = () => withBusy(defBtn, 'بيتعيّن…', async () => {
      try {
        await rpc('rpc_set_default_workflow_template', { p_template: tpl.id });
        notify('«' + tpl.name_ar + '» بقت القالب الافتراضي');
        pageTemplates();
      } catch (e) { notifyErr(humanError(e)); }
    });
    const stopBtn = $('#stopTpl');
    if (stopBtn) stopBtn.onclick = () => deactivateTemplate(tpl);
    $('#saveTpl').onclick = () => saveTemplate(tpl, rows, allTemplates);
  };

  /* كل مرحلة بتترسم لوحدها، والاعتماديات بتتبني من المراحل اللي فوقيها. */
  const paintStages = () => {
    const host = $('#stageList');
    host.innerHTML = rows.map((r, i) => stageCard(r, i, rows)).join('') ||
      '<div class="empty">ضيف مرحلة واحدة على الأقل</div>';

    host.querySelectorAll('[data-f]').forEach((inp) => {
      inp.oninput = () => {
        const i = Number(inp.dataset.i);
        const f = inp.dataset.f;
        rows[i][f] = inp.type === 'number' ? Number(inp.value || 0) : inp.value;
        /* الكود هو مفتاح الاعتماديات، فتغييره بيعيد رسم المربعات. */
        if (f === 'code') {
          const caret = inp.selectionStart;
          paintStages();
          const again = host.querySelector(`[data-f="code"][data-i="${i}"]`);
          if (again) { again.focus(); again.setSelectionRange(caret, caret); }
        }
      };
    });

    host.querySelectorAll('[data-dep]').forEach((cb) => {
      cb.onchange = () => {
        const i = Number(cb.dataset.i);
        const code = cb.dataset.dep;
        const set = new Set(rows[i].depends_on);
        if (cb.checked) set.add(code); else set.delete(code);
        rows[i].depends_on = Array.from(set);
        const hint = host.querySelector(`[data-dep-hint="${i}"]`);
        if (hint) hint.textContent = rows[i].depends_on.length
          ? 'مش هتتسلّم إلا بعد اكتمال المراحل المحددة'
          : 'مفيش مرحلة سابقة — جاهزة للتسليم بعد القص';
      };
    });

    host.querySelectorAll('[data-up]').forEach((b) => {
      b.onclick = () => {
        const i = Number(b.dataset.up);
        if (i === 0) return;
        [rows[i - 1], rows[i]] = [rows[i], rows[i - 1]];
        paintStages();
      };
    });
    host.querySelectorAll('[data-down]').forEach((b) => {
      b.onclick = () => {
        const i = Number(b.dataset.down);
        if (i >= rows.length - 1) return;
        [rows[i + 1], rows[i]] = [rows[i], rows[i + 1]];
        paintStages();
      };
    });
    host.querySelectorAll('[data-del]').forEach((b) => {
      b.onclick = () => {
        const i = Number(b.dataset.del);
        const gone = rows[i].code;
        rows.splice(i, 1);
        /* مرحلة اتشالت ما ينفعش تفضل مطلوبة عند غيرها. */
        rows.forEach((r) => { r.depends_on = r.depends_on.filter((c) => c !== gone); });
        paintStages();
      };
    });
  };

  draw();
}

const blankStage = () => ({
  name_ar: '', code: '', piece_price: 0, depends_on: [],
  is_operations: false, is_final: false,
});

function stageCard(r, i, rows) {
  const picked = Array.isArray(r.depends_on) ? r.depends_on : [];
  /* الخيارات: المراحل اللي قبلها. ولو المرحلة كانت معتمدة على مرحلة تانية
     واتحركت لفوق، بنفضل نعرضها — وإلا الاعتمادية تختفي من الشاشة وتفضل
     متسجّلة من غير ما حد يشوفها أو يقدر يشيلها. */
  const earlier = rows.slice(0, i).filter((x) => x.code && x.code.trim());
  const earlierCodes = new Set(earlier.map((x) => x.code));
  const orphans = picked
    .filter((c) => !earlierCodes.has(c))
    .map((c) => rows.find((x) => x.code === c) || { code: c, name_ar: c });
  const before = earlier.concat(orphans);
  const deps = before.length
    ? `<div class="grid g4" style="margin-top:10px;align-items:end">
         <div style="grid-column:1/-1;font-weight:700;font-size:.9rem;margin-bottom:2px">بتبدأ بعد</div>
         ${before.map((x) => `
           <label class="label" style="display:flex;gap:6px;align-items:center;font-weight:400">
             <input type="checkbox" data-dep="${esc(x.code)}" data-i="${i}"
               ${picked.includes(x.code) ? 'checked' : ''}>
             ${esc(x.name_ar || x.code)}
           </label>`).join('')}
       </div>
       <p class="hint" data-dep-hint="${i}" style="margin:6px 0 0">${picked.length
         ? 'مش هتتسلّم إلا بعد اكتمال المراحل المحددة'
         : 'مفيش مرحلة سابقة — جاهزة للتسليم بعد القص'}</p>`
    : `<p class="hint" data-dep-hint="${i}" style="margin:10px 0 0">مفيش مرحلة سابقة — جاهزة للتسليم بعد القص</p>`;

  return `<div class="card" style="margin-bottom:10px;background:var(--surface-2)">
    <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:8px">
      <b>${num(i + 1)}. ${esc(r.name_ar || 'المرحلة ' + num(i + 1))}</b>
      <div style="display:flex;gap:4px">
        <button class="btn btn-ghost btn-sm" data-up="${i}" title="فوق" ${i === 0 ? 'disabled' : ''}>↑</button>
        <button class="btn btn-ghost btn-sm" data-down="${i}" title="تحت"
          ${i === rows.length - 1 ? 'disabled' : ''}>↓</button>
        <button class="btn btn-ghost btn-sm" data-del="${i}" title="حذف">✕</button>
      </div>
    </div>
    <div class="grid g3" style="align-items:end">
      <div><label class="label" for="st-${i}-name">الاسم</label>
        <input class="input" id="st-${i}-name" data-f="name_ar" data-i="${i}" value="${esc(r.name_ar)}" placeholder="اللياقات"></div>
      <div><label class="label" for="st-${i}-code">الكود (إنجليزي)</label>
        <input class="input mono" id="st-${i}-code" data-f="code" data-i="${i}" value="${esc(r.code)}" placeholder="collar"></div>
      <div><label class="label" for="st-${i}-price">سعر القطعة</label>
        <input class="input" id="st-${i}-price" type="number" min="0" step="0.01" data-f="piece_price" data-i="${i}"
          value="${esc(r.piece_price ?? 0)}"></div>
    </div>
    ${deps}
  </div>`;
}

/* الحفظ بيستبدل كل مراحل القالب، فلازم تغيير الاسم يبعت المراحل الحالية عشان ما تتمسحش. */
async function renameTemplate(tpl) {
  const v = await formDialog('تغيير اسم القالب', [
    { key: 'name_ar', label: 'اسم القالب', value: tpl.name_ar, required: true },
  ]);
  if (!v || !v.name_ar.trim()) return;
  try {
    /* الاسم ليه دالة لوحده، فمش محتاج نعيد كتابة المراحل عشان نغيّر الاسم. */
    await rpc('rpc_rename_workflow_template', {
      p_template: tpl.id, p_name: v.name_ar.trim(),
    });
    pageTemplates();
  } catch (e) { notifyErr(humanError(e)); }
}

/* مفيش خانة سبب: الدالة مش بتستقبل سبب، وسجل التعديلات بيسجّل اللقطة قبل/بعد. */
async function deactivateTemplate(tpl) {
  const open = await view('orders', { template_id: tpl.id }).catch(() => []);
  const busy = open.filter((o) => o.status === 'open');
  if (busy.length) {
    notifyErr(`مش ينفع توقف القالب: فيه ${num(busy.length)} أمر تشغيل مفتوح بيستخدمه`);
    return;
  }
  const ok = await confirmDialog({
    title: 'إيقاف القالب',
    body: `«${esc(tpl.name_ar)}» هيتوقف ومش هينفع تختاره في أوامر جديدة. الأوامر الشغالة عليه مش هتتأثر.`,
    confirmLabel: 'إيقاف',
  });
  if (!ok) return;
  try {
    await rpc('rpc_deactivate_workflow_template', {
      p_template: tpl.id, p_key: newRequestKey('deactivate-tpl-' + tpl.id),
    });
    notify('اتوقف القالب');
    location.hash = 'templates';
    pageTemplates();
  } catch (e) { notifyErr(humanError(e)); }
}

async function saveTemplate(tpl, rows, allTemplates) {
  const name = tpl ? tpl.name_ar : null;
  const payload = [];
  for (let i = 0; i < rows.length; i += 1) {
    const r = rows[i];
    const nm = String(r.name_ar || '').trim();
    const code = String(r.code || '').trim();
    if (!nm && !code) continue;
    if (!nm || !code) { notifyErr('كل مرحلة محتاجة اسم وكود'); return; }
    payload.push({
      seq: payload.length + 1, name_ar: nm, code,
      piece_price: Number(r.piece_price || 0),
      depends_on: (r.depends_on || []).filter(Boolean),
      is_operations: !!r.is_operations,
      is_final: !!r.is_final,
    });
  }
  if (!payload.length) { notifyErr('ضيف مرحلة واحدة على الأقل'); return; }

  const codes = payload.map((s) => s.code);
  if (new Set(codes).size !== codes.length) { notifyErr('في كود مكرر — كل مرحلة ليها كود مختلف'); return; }
  const bad = payload.find((s) => s.depends_on.some((d) => !codes.includes(d)));
  if (bad) { notifyErr('مرحلة «' + bad.name_ar + '» معتمدة على مرحلة مش موجودة'); return; }

  let id = tpl && tpl.id;
  let tplName = name;
  if (!id) {
    const v = await formDialog('قالب جديد', [
      { key: 'name_ar', label: 'اسم القالب', value: '', required: true },
    ]);
    if (!v || !v.name_ar.trim()) return;
    tplName = v.name_ar.trim();
  }

  try {
    /* مفيش دالة واحدة بتحفظ القالب ومراحله مع بعض: الإنشاء بيفتح القالب،
       وبعدها set_stages بيستبدل المراحل. لو القالب موجود، الاسم ليه دالة تالتة
       عشان تغيير الاسم ما يحتاجش يعيد كتابة المراحل. */
    if (!id) {
      const created = await rpc('rpc_create_workflow_template', { p_name: tplName });
      id = created.id;
    } else if (tplName && tplName !== tpl.name_ar) {
      await rpc('rpc_rename_workflow_template', { p_template: id, p_name: tplName });
    }
    await rpc('rpc_set_template_stages', {
      p_template: id,
      p_stages: payload.map((s) => ({
        stage_code: s.code,
        name_ar: s.name_ar,
        rate: s.piece_price,
        depends_on: s.depends_on,
      })),
    });
    notify('اتحفظ القالب');
    location.hash = id ? 'templates/' + id : 'templates';
    pageTemplates();
  } catch (e) { notifyErr(humanError(e)); }
}

