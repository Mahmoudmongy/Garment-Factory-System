   أيام غياب الأجور الثابتة — شاشة الصنايعي
   ========================================================================== */

function workerAbsencesHtml(absences) {
  return `<div class="absence-section">
      <h3>أيام الغياب</h3>
      <p class="hint">الغياب بيتخصم من أجر الشهر/الأسبوع حسب أيامه. سجّل اليوم مرة واحدة، ولو اليوم نص يوم اختار نصف يوم.</p>
      <div class="absence-form">
        <div><label class="label" for="abDate">تاريخ الغياب</label>
          <input id="abDate" class="input date-in" type="text" inputmode="numeric"
            autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10"
            value="${esc(formatDmy(todayIso()))}"></div>
        <div><label class="label" for="abDays">المدة</label>
          <select id="abDays" class="input">
            <option value="1">يوم كامل</option>
            <option value="0.5">نصف يوم</option>
          </select></div>
        <div><label class="label" for="abNotes">ملاحظة</label>
          <input id="abNotes" class="input" maxlength="200" placeholder="اختياري"></div>
      </div>
      <div class="absence-actions">
        <button class="btn btn-primary" id="abGo">تسجيل غياب</button>
      </div>
      ${tbl([
        { label: 'التاريخ', render: (r) => dateAr(r.absence_date) },
        { label: 'المدة', render: (r) => Number(r.days) === 1 ? 'يوم كامل' : 'نصف يوم' },
        { label: 'ملاحظة', render: (r) => esc(r.notes || '—') },
        { label: 'إجراء', render: (r) => `<button class="btn btn-ghost btn-sm" data-del-absence="${esc(r.absence_date)}">حذف</button>` },
      ], absences, 'مفيش أيام غياب مسجلة')}
    </div>`;
}

function wireWorkerAbsences(employeeId) {
  const abGo = $('#abGo');
  if (abGo) {
    abGo.onclick = async () => {
      let absenceDate;
      try { absenceDate = dateVal($('#abDate'), 'تاريخ الغياب'); }
      catch (e) { notifyErr(humanError(e)); return; }
      const days = Number($('#abDays').value || 0);
      if (!(days > 0) || days > 1) { notifyErr('عدد أيام الغياب لازم يكون بين ٠٫٥ و١'); return; }
      abGo.disabled = true;
      try {
        await rpc('rpc_mark_absence', {
          p_employee: employeeId, p_date: absenceDate, p_days: days,
          p_notes: $('#abNotes').value.trim() || null,
        });
        notify('اتسجل يوم الغياب');
        pageWorker(employeeId);
      } catch (e) { abGo.disabled = false; notifyErr(humanError(e)); }
    };
  }

  app.querySelectorAll('[data-del-absence]').forEach((btn) => {
    btn.onclick = async () => {
      const absenceDate = btn.dataset.delAbsence;
      const ok = await confirmDialog({
        title: 'حذف يوم غياب',
        body: `هيتم حذف غياب يوم ${dateAr(absenceDate)}، وهيرجع اليوم ضمن أيام الأجر المستحقة.`,
        confirmLabel: 'حذف الغياب', danger: true,
      });
      if (!ok) return;
      btn.disabled = true;
      try {
        await rpc('rpc_delete_absence', { p_employee: employeeId, p_date: absenceDate });
        notify('اتحذف يوم الغياب');
        pageWorker(employeeId);
      } catch (e) { btn.disabled = false; notifyErr(humanError(e)); }
    };
  });
}

/* ============================================================================
