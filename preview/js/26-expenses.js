/* ============================================================================
   المصروفات
   ========================================================================== */
async function pageExpenses() {
  loading();
  const [expenses, orders, catRows, machines] = await Promise.all([
    view('expenses'), view('orders'),
    table('expense_categories').catch(() => []), view('machines').catch(() => []),
  ]);
  const f = window.__expFilter || { from: '', to: '', cat: '', order: '' };
  window.__expenseCategoryRows = catRows || [];

  /* البنود بتيجي من الجدول، وأي بند قديم متسجل على مصروف ومالوش صف
     بيتضاف للقائمة عشان الفلتر يفضل شامل. */
  const used = expenses.map((e) => e.category).filter(Boolean).map(catLabel);
  const cats = [...new Set([
    ...(catRows || []).filter((c) => c.is_active !== false).map((c) => c.name_ar),
    ...EXPENSE_NAMES, ...used,
  ])];
  /* البنود القديمة تفضل ظاهرة في الفلاتر والسجل، لكن لا تظهر كاختيارات
     لمصروف جديد بعد إيقافها من أنواع المصروفات. */
  const retiredExpenseCats = new Set(['كهربا', 'عربيات']);
  const entryCats = cats.filter((name) => !retiredExpenseCats.has(normCat(name)));

  const inRange = (d) => {
    const day = String(d || '').slice(0, 10);
    if (f.from && day < f.from) return false;
    if (f.to && day > f.to) return false;
    return true;
  };
  const rows = expenses.filter((e) => e.status === 'active' && inRange(e.expense_date)
    && (!f.cat || normCat(catLabel(e.category)) === normCat(f.cat))
    && (!f.order || e.order_id === f.order))
    .sort((a, b) => String(b.expense_date || b.created_at || '').localeCompare(String(a.expense_date || a.created_at || '')));
  const total = rows.reduce((s, e) => s + Number(e.amount || 0), 0);

  app.innerHTML = `
    ${pageHead('المصروفات', '',
      `<button class="btn btn-primary" id="xNew">${btnIcon('plus', 'مصروف جديد')}</button>`)}

    <div class="period-btns" role="group" aria-label="فترة المصروفات">
      ${datePeriodButtons(window.__expPeriod || '', false, f.from, f.to)}
      <button type="button" class="btn btn-sm btn-ghost" id="xfClear">مسح الفلاتر</button>
    </div>
    <div class="period-dates">
      <label><span class="label">من</span>
        <input id="xfFrom" class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(f.from))}"></label>
      <label><span class="label">إلى</span>
        <input id="xfTo" class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(f.to))}"></label>
    </div>
    <div class="filters-grid">
        <div><label class="label" for="xfCat">البند</label>
          <select id="xfCat" class="input">
            <option value="">كل البنود</option>
            ${cats.map((c) => `<option value="${esc(c)}" ${normCat(f.cat) === normCat(c) ? 'selected' : ''}>${esc(catLabel(c))}</option>`).join('')}
          </select></div>
        <div><label class="label" for="xfOrder">أمر الإنتاج</label>
          <select id="xfOrder" class="input">
            <option value="">كل الأوامر</option>
            ${orders.map((o) => `<option value="${esc(o.id)}" ${f.order === o.id ? 'selected' : ''}>${esc(o.code)} — ${esc(o.customer_name)}${o.model_name ? ' — ' + esc(o.model_name) : ''}</option>`).join('')}
          </select></div>
      <button type="button" class="card filter-total-card kpi-link" data-kpi-scroll="expensesTable">
        <span class="ftc-lbl" style="display:block">إجمالي المصروفات</span>
        <span class="ftc-val" style="display:block"><span class="nowrap">${amount(total)}</span></span><span class="kpi-link-hint">اضغط للتفاصيل</span>
      </button>
    </div>

    <section class="card" id="expensesTable">
      <div class="card-head"><h2>المصروفات</h2></div>
      ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.expense_date) },
      { label: 'البند', render: (r) => esc(catLabel(r.category)) },
      { label: 'الوصف', render: (r) => esc(r.description || '—') },
      { label: 'الأمر', render: (r) => {
        const o = orders.find((x) => x.id === r.order_id);
        if (!o) return '<span class="hint">—</span>';
        return gate('production.order.view',
          `<a class="link mono" href="#order/${esc(o.id)}">${esc(o.code)}</a>`,
          `<span class="mono">${esc(o.code)}</span>`);
      } },
      { label: 'الماكينة', render: (r) => {
        const m = (machines || []).find((x) => x.id === r.machine_id);
        return m ? esc(m.name) : '<span class="hint">—</span>';
      } },
      { label: 'المبلغ', num: true, render: (r) => money(r.amount) },
    ], rows, 'مفيش مصروفات في الفترة دي')}
    </section>

    <section class="card">
      <div class="card-head"><h2>بنود المصروفات</h2></div>
      <div class="cat-chips">
        ${entryCats.map((c) => `<span class="chip chip-idle">${esc(catLabel(c))}</span>`).join('')}
      </div>
    </section>`;

  const applyFilter = () => {
    window.__expFilter = { from: f.from || '', to: f.to || '', cat: $('#xfCat').value, order: $('#xfOrder').value };
    pageExpenses();
  };
  onDateRangeFilter('#xfFrom', '#xfTo', (from, to) => {
    window.__expPeriod = ''; window.__expOffset = 0;
    window.__expFilter = { ...f, from, to };
    pageExpenses();
  });
  ['#xfCat', '#xfOrder'].forEach((sel) => { $(sel).onchange = applyFilter; });
  app.querySelectorAll('[data-range-kind]').forEach((button) => {
    button.onclick = () => {
      const kind = button.dataset.rangeKind;
      const offset = window.__expPeriod === kind ? Number(window.__expOffset || 0) + 1 : 0;
      window.__expPeriod = kind;
      window.__expOffset = offset;
      const [from, to] = datePeriodRange(kind, offset);
      window.__expFilter = { ...f, from, to };
      pageExpenses();
    };
  });
  $('#xfClear').onclick = () => {
    window.__expPeriod = '';
    window.__expOffset = 0;
    window.__expFilter = { from: '', to: '', cat: '', order: '' };
    pageExpenses();
  };

  $('#xNew').onclick = () => openExpenseForm({
    cats: entryCats, orders, accounts: META.accounts || [], machines: machines || [],
    presetCat: f.cat, onDone: () => pageExpenses(),
  });
}

/* نافذة نص صغيرة — بتستخدم بدل prompt() عشان تفضل بنفس شكل التطبيق. */
function askText(title, label, hint) {
  return new Promise((resolve) => {
    const mask = document.createElement('div');
    mask.className = 'mask';
    mask.innerHTML = `<form class="modal modal-sm">
      <div class="modal-head">
        <h3>${esc(title)}</h3>
        <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
      </div>
      <div class="field">
        <label class="label" for="atVal">${esc(label)}</label>
        <input class="input" id="atVal" autocomplete="off">
        ${hint ? `<div class="hint">${esc(hint)}</div>` : ''}
      </div>
      <div class="acts">
        <button type="submit" class="btn btn-primary">حفظ</button>
        <button type="button" class="btn btn-ghost" data-cancel>رجوع</button>
      </div>
    </form>`;
    document.body.appendChild(mask);
    const form = mask.querySelector('form');
    const close = (v) => { mask.remove(); resolve(v); };
    mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = () => close(null); });
    mask.onclick = (e) => { if (e.target === mask) close(null); };
    mask.onkeydown = (e) => { if (e.key === 'Escape') close(null); };
    form.onsubmit = (e) => {
      e.preventDefault();
      const v = form.querySelector('#atVal').value.trim();
      if (!v) return;
      close(v);
    };
    form.querySelector('#atVal').focus();
  });
}

/* نافذة المصروف: البند جنبه زرار «+ بند جديد»، والماكينة اختيارية —
   الاتنين زي المرجع بالظبط. */
function openExpenseForm({ cats, orders, accounts, machines, presetCat, onDone }) {
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal">
    <div class="modal-head">
      <h3>مصروف جديد</h3>
      <button type="button" class="modal-x" data-cancel aria-label="إغلاق">✕</button>
    </div>

    <div class="field">
      <label class="label" for="xeCat">البند</label>
      <div class="row-gap">
        <select class="input" id="xeCat" required>
          <option value="">اختار…</option>
          ${cats.map((name) => {
            const row = (window.__expenseCategoryRows || []).find((item) =>
              item.is_active !== false && normCat(item.name_ar) === normCat(name));
            return `<option value="${esc(row ? row.id : name)}"${name === presetCat ? ' selected' : ''}>${esc(name)}</option>`;
          }).join('')}
        </select>
        <button type="button" class="btn btn-ghost nowrap" id="xeNewCat">+ بند جديد</button>
      </div>
    </div>

    <div class="modal-grid two">
      <div class="field">
        <label class="label" for="xeAcct">الحساب اللي هيدفع</label>
        <select class="input" id="xeAcct" required>
          <option value="">اختار…</option>
          ${accounts.map((a) => `<option value="${esc(a.id)}">${esc(a.name)}</option>`).join('')}
        </select>
      </div>
      <div class="field">
        <label class="label" for="xeAmt">المبلغ</label>
        <input class="input" id="xeAmt" type="number" min="0" step="0.01" required>
      </div>
    </div>

    <div class="field">
      <label class="label" for="xeDate">التاريخ</label>
      <input class="input date-in" id="xeDate" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(todayISO()))}">
    </div>

    <div class="field">
      <label class="label" for="xeDesc">بيان المصروف</label>
      <input class="input" id="xeDesc">
    </div>

    <div class="modal-grid two">
      <div class="field">
        <label class="label" for="xeOrder">للأمر (اختياري)</label>
        <select class="input" id="xeOrder">
          <option value="">—</option>
          ${orders.map((o) => `<option value="${esc(o.id)}">${esc(o.code)} — ${esc(o.customer_name)}${o.model_name ? ' — ' + esc(o.model_name) : ''}</option>`).join('')}
        </select>
      </div>
      <div class="field">
        <label class="label" for="xeMachine">للماكينة (اختياري)</label>
        <select class="input" id="xeMachine">
          <option value="">—</option>
          ${machines.map((m) => `<option value="${esc(m.id)}">${esc(m.code || '')}${m.code ? ' — ' : ''}${esc(m.name)}</option>`).join('')}
        </select>
      </div>
    </div>

    <div class="acts">
      <button type="submit" class="btn btn-primary">حفظ المصروف</button>
      <button type="button" class="btn btn-ghost" data-cancel>رجوع</button>
    </div>
  </form>`;
  document.body.appendChild(mask);
  mask.tabIndex = -1;
  mask.focus();

  const form = mask.querySelector('form');
  const close = () => mask.remove();
  /* مفتاح منع التكرار: ثابت عند إعادة المحاولة بنفس المدخلات، وبيتجدّد
     عند أي تغيير فيها — نفس نمط شاشة الخزنة. */
  let expenseRequestKey = null;
  const resetExpenseKey = () => { expenseRequestKey = null; };
  form.addEventListener('input', resetExpenseKey);
  form.addEventListener('change', resetExpenseKey);
  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };

  /* بند جديد بيتسجل في الجدول على طول وبيتحدد في الـselect،
     فالفلتر والشاشة بيشوفوه بعد كده. */
  mask.querySelector('#xeNewCat').onclick = async () => {
    const name = await askText('بند جديد', 'اسم البند', 'زي: كهربا، إيجار، صيانة');
    if (!name) return;
    try {
      const created = await rpc('rpc_add_expense_category', { p_name: name });
      if (created && created.id) window.__expenseCategoryRows = [...(window.__expenseCategoryRows || []), { id: created.id, name_ar: created.name_ar || name, is_active: true }];
      const sel = mask.querySelector('#xeCat');
      const opt = document.createElement('option');
      if (!created || !created.id) throw new Error('البند اتسجل لكن ما رجعش معرّفه من قاعدة البيانات — حدّث الشاشة قبل تسجيل المصروف');
      opt.value = created.id;
      opt.textContent = created.name_ar || name;
      sel.appendChild(opt);
      sel.value = created.id;
      notify('اتضاف البند');
    } catch (e) { notifyErr(humanError(e)); }
  };

  form.onsubmit = async (e) => {
    e.preventDefault();
    const cat = form.querySelector('#xeCat').value;
    const acct = form.querySelector('#xeAcct').value;
    const amt = Number(form.querySelector('#xeAmt').value || 0);
    if (!cat) { notifyErr('اختار البند'); return; }
    if (!acct) { notifyErr('اختار الحساب اللي هيدفع'); return; }
    if (!(amt > 0)) { notifyErr('المبلغ لازم يكون أكبر من صفر'); return; }

    const btn = form.querySelector('button[type=submit]');
    btn.disabled = true;
    try {
      const category = (window.__expenseCategoryRows || []).find((row) =>
        row.is_active !== false && (String(row.id) === String(cat) || normCat(row.name_ar) === normCat(cat)));
      if (!category) throw new Error('بند المصروف غير مربوط بتصنيف معتمد في قاعدة البيانات');
      const description = form.querySelector('#xeDesc').value.trim() || category.name_ar;
      if (description.length < 3) throw new Error('بيان المصروف لازم يكون ٣ حروف على الأقل');
      expenseRequestKey = expenseRequestKey || newRequestKey('expense');
      await rpc('rpc_record_expense', {
        p: {
          account: acct,
          category: category.id,
          description,
          amount: amt,
          date: dateVal(form.querySelector('#xeDate'), 'التاريخ'),
          order: form.querySelector('#xeOrder').value || null,
          machine: form.querySelector('#xeMachine').value || null,
          payment: { method: 'cash' },
        },
        p_key: expenseRequestKey,
      });
      expenseRequestKey = null;
      notify('اتسجل المصروف');
      close();
      onDone();
    } catch (err) { notifyErr(humanError(err)); btn.disabled = false; }
  };
}

/* ============================================================================ */
