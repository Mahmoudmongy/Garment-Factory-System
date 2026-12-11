   الماكينات
   ========================================================================== */
async function pageMachines() {
  loading();
  const [machines, maint, accounts] = await Promise.all([
    table('machines'), view('maintenance'), view('accounts'),
  ]);
  const q = (window.__machQ || '').trim().toLowerCase();
  const list = q
    ? machines.filter((m) => `${m.name} ${m.code} ${m.model || ''}`.toLowerCase().includes(q))
    : machines;
  const maintOf = (id) => maint.filter((r) => r.machine_id === id);

  app.innerHTML = `
    ${pageHead('الماكينات', '',
      `<button class="btn btn-primary" id="mNew">${btnIcon('plus', 'ماكينة جديدة')}</button>`)}

    <section class="card">
      <div class="card-head">
        <h2>كل الماكينات</h2>
        <input class="input card-search" id="machSearch" type="search"
               placeholder="دوّر بالاسم أو الكود…"
               value="${esc(window.__machQ || '')}" autocomplete="off">
      </div>
      ${list.length ? `<div class="mach-grid">${list.map((m) => {
      const rows = maintOf(m.id);
      const cost = rows.reduce((s, r) => s + Number(r.cost || 0), 0);
      const last = rows.map((r) => r.done_on).filter(Boolean).sort().pop();
      return `<a class="mach-card" href="#machine/${esc(m.id)}">
        <div class="mach-top">
          <div>
            <span class="mach-name">${esc(m.name)}</span>
            <div class="mach-code">${esc(m.code)}${m.model ? ' · ' + esc(m.model) : ''}</div>
            ${m.commissioned_on ? `<div class="mach-code">دخلت الخدمة: ${dateAr(m.commissioned_on)}</div>` : ''}
          </div>
          <span class="chip ${m.is_active ? 'chip-done' : 'chip-idle'}">${m.is_active ? 'شغال' : 'موقوف'}</span>
        </div>
        <div class="mach-stats">
          <div><div class="mach-lbl">عدد الصيانات</div><b>${num(rows.length)}</b></div>
          <div><div class="mach-lbl">تكلفة الصيانة</div><b>${money(cost)}</b></div>
          <div><div class="mach-lbl">آخر صيانة</div><b>${last ? dateAr(last) : '—'}</b></div>
        </div>
      </a>`;
    }).join('')}</div>` : '<div class="empty">مفيش ماكينات</div>'}
    </section>`;

  const search = $('#machSearch');
  search.oninput = () => { window.__machQ = search.value; pageMachines(); };

  $('#mNew').onclick = async () => {
    const v = await formDialog('ماكينة جديدة', [
      { key: 'name', label: 'الاسم', required: true },
      { key: 'model', label: 'النوع', hint: 'مثلاً: سنجر، أوفر، مكوة' },
      { key: 'date', label: 'تاريخ دخول الماكينة للخدمة', type: 'dmy',
        value: todayISO(), hint: 'تقدر تدخل تاريخ قديم حتى لو قبل تشغيل البرنامج.' },
      { key: 'place', label: 'المكان' },
      { key: 'notes', label: 'ملاحظات' },
    ]);
    if (!v || !v.name) return;
    /* formDialog بيرجع حقول dmy بصيغة ISO بعد التحقق منها. */
    const commissionedOn = v.date || null;
    try {
      await rpc('rpc_create_machine', {
        p_name: v.name, p_model: v.model || null,
        p_commissioned_on: commissionedOn, p_location: v.place || null, p_notes: v.notes || null });
      pageMachines();
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* تفاصيل ماكينة: مؤشرات + تسجيل صيانة + السجل. */
async function pageMachine(id) {
  loading();
  const [machines, maint, accounts] = await Promise.all([
    table('machines'), view('maintenance'), view('accounts'),
  ]);
  const m = machines.find((x) => x.id === id);
  if (!m) { notifyErr('الماكينة مش موجودة'); return pageMachines(); }
  const allRows = maint.filter((r) => r.machine_id === id)
    .sort((a, b) => String(b.done_on || '').localeCompare(String(a.done_on || '')));
  const filters = window.__machineMaintDateFilters || (window.__machineMaintDateFilters = {});
  const dateFilter = filters[id] || (filters[id] = { from: '', to: '', period: '', offset: 0 });
  const rows = allRows.filter((row) => inRange(row.done_on, dateFilter.from, dateFilter.to));
  const cost = rows.reduce((s, r) => s + Number(r.cost || 0), 0);

  app.innerHTML = `
    <a class="link" href="#machines">${icon('chevron', 14)} كل الماكينات</a>
    ${pageHead(esc(m.name), `<span class="mono">${esc(m.code)}</span>${m.kind ? ' · ' + esc(m.kind) : ''}${m.location ? ' · ' + esc(m.location) : ''}${m.commissioned_on ? ' · دخلت الخدمة ' + dateAr(m.commissioned_on) : ''}`, `
      <button class="btn ${m.is_active ? 'btn-danger' : 'btn-primary'}" id="mToggle">${m.is_active ? 'إيقاف الماكينة' : 'تشغيل الماكينة'}</button>
      <button class="btn btn-ghost" id="mEdit">${btnIcon('edit', 'تعديل')}</button>`)}

    <div class="grid g3">
      <button type="button" class="kpi kpi-link" data-kpi-scroll="machineMaintLog"><span class="lbl" style="display:block">عدد الصيانات</span><span class="val" style="display:block">${num(rows.length)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi kpi-link" data-kpi-scroll="machineMaintLog"><span class="lbl" style="display:block">تكلفة الصيانة</span><span class="val" style="display:block;font-size:1.2rem">${money(cost)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi kpi-link" data-kpi-scroll="machineMaintLog"><span class="lbl" style="display:block">آخر صيانة</span>
        <span class="val" style="display:block;font-size:1.1rem">${rows[0]?.done_on ? dateAr(rows[0].done_on) : '—'}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
    </div>

    <h2>تسجيل صيانة</h2>
    <div class="card">
      <div class="grid g4">
        <div><label class="label">التاريخ</label><input id="mtDate" class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10"></div>
        <div><label class="label">البيان</label><input id="mtDesc" class="input" placeholder="تغيير إبرة"></div>
        <div><label class="label">قطعة الغيار</label><input id="mtPart" class="input"></div>
        <div><label class="label">التكلفة</label>
          <input id="mtCost" class="input" type="number" min="0" step="0.01" value="0"></div>
        <div><label class="label">الحساب الدافع</label>
          <select id="mtAccount" class="input">
            <option value="">—</option>
            ${accounts.map((a) =>
              `<option value="${esc(a.id)}">${esc(a.name)}</option>`).join('')}
          </select></div>
      </div>
      <div style="margin-top:12px"><button class="btn btn-primary" id="mtGo">تسجيل الصيانة</button></div>
    </div>

    <h2 id="machineMaintLog">سجل الصيانة</h2>
    <div class="period-btns" role="group" aria-label="فترة الصيانة">
      ${datePeriodButtons(dateFilter.period || '', false, dateFilter.from, dateFilter.to)}
      <button class="btn btn-sm btn-ghost" id="mtDateClear" type="button">مسح الفترة</button>
    </div>
    <div class="period-dates">
      <label><span class="label">من</span><input class="input date-in" id="mtFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateFilter.from))}"></label>
      <label><span class="label">إلى</span><input class="input date-in" id="mtTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateFilter.to))}"></label>
    </div>
    ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.done_on) },
      { label: 'البيان', key: 'description', wrap: true },
      { label: 'قطعة الغيار', render: (r) => esc(r.part || '—') },
      { label: 'التكلفة', num: true, render: (r) => money(r.cost) },
    ], rows, 'مفيش صيانات متسجّلة')}`;

  const applyMaintenanceDates = (from, to) => {
    dateFilter.from = from || ''; dateFilter.to = to || ''; dateFilter.period = '';
    pageMachine(id);
  };
  onDateRangeFilter('#mtFrom', '#mtTo', applyMaintenanceDates);
  app.querySelectorAll('[data-range-kind]').forEach((button) => {
    button.onclick = () => {
      const kind = button.dataset.rangeKind;
      dateFilter.offset = dateFilter.period === kind ? Number(dateFilter.offset || 0) + 1 : 0;
      dateFilter.period = kind;
      [dateFilter.from, dateFilter.to] = datePeriodRange(kind, dateFilter.offset);
      pageMachine(id);
    };
  });
  $('#mtDateClear').onclick = () => {
    dateFilter.from = ''; dateFilter.to = ''; dateFilter.period = ''; dateFilter.offset = 0;
    pageMachine(id);
  };

  $('#mtGo').onclick = async () => {
    const desc = $('#mtDesc').value.trim();
    if (!desc) { notifyErr('اكتب بيان الصيانة'); return; }
    const cost = Number($('#mtCost').value || 0);
    const account = $('#mtAccount').value;
    if (cost > 0 && !account) { notifyErr('اختار الحساب اللي هيدفع التكلفة'); return; }
    try {
      await rpc('rpc_log_maintenance', {
        p_machine: id, p_description: desc,
        p_cost: cost, p_date: dateVal($('#mtDate'), 'التاريخ'),
        p_part: $('#mtPart').value.trim() || null,
        p_account: account || null,
      });
      pageMachine(id);
    } catch (e) { notifyErr(humanError(e)); }
  };

  $('#mToggle').onclick = () => stopOrStartMachine(m, () => pageMachine(id));

  $('#mEdit').onclick = async () => {
    const v = await formDialog('تعديل الماكينة', [
      { key: 'name', label: 'اسم الماكينة', value: m.name, required: true },
      { key: 'kind', label: 'النوع', value: m.kind || '', hint: 'سنجر، أوفر، مكوة…' },
      { key: 'location', label: 'المكان', value: m.location || '' },
      { key: 'notes', label: 'ملاحظات', type: 'textarea', value: m.notes || '' },
    ]);
    if (!v) return;
    if (!v.name.trim()) { notifyErr('اسم الماكينة مطلوب'); return; }
    try {
      await rpc('rpc_update_machine', {
        p_id: id,
        p_patch: {
          name: v.name.trim(),
          kind: v.kind.trim(),
          location: v.location.trim(),
          notes: v.notes.trim(),
        },
      });
      notify('اتحفظت بيانات الماكينة');
      pageMachine(id);
    } catch (e) { notifyErr(humanError(e)); }
  };
}

/* الإيقاف بياخد سبب إجباري؛ التشغيل بيمشي على طول. */
async function stopOrStartMachine(m, done) {
  if (m.is_active) {
    const v = await formDialog('إيقاف «' + m.name + '»', [
      {
        key: 'reason', label: 'سبب الإيقاف', type: 'textarea', required: true,
        hint: 'إجباري — بيتسجّل في سجل التعديلات عشان تعرف بعدين الماكينة وقفت ليه.',
      },
    ]);
    if (!v) return;
    if (!v.reason.trim()) { notifyErr('سبب الإيقاف إجباري'); return; }
    try {
      await rpc('rpc_stop_machine', {
        p_id: m.id, p_active: false, p_reason: v.reason.trim(),
      });
      notify('اتوقفت الماكينة');
      done();
    } catch (e) { notifyErr(humanError(e)); }
    return;
  }
  try {
    await rpc('rpc_stop_machine', { p_id: m.id, p_active: true });
    notify('الماكينة رجعت شغالة');
    done();
  } catch (e) { notifyErr(humanError(e)); }
}

/* ============================================================================
