/* الصنايعية + كشف حساب PDF
   ========================================================================== */
/* تسجيل مرتبات الشهر: كل الصنايعية اللي ليهم مستحقات في جدول واحد،
   والمبلغ الافتراضي هو المستحق. اللي يتصفّر ما بيتصرفش له. */
/* مفتاح كل دفعة في التشغيل بيتحفظ لحد ما العملية تنجح فعلًا: لو النت قطع
   بعد ما السيرفر نفّذ، إعادة فتح التشغيل بنفس المبلغ والخزنة والتاريخ
   بتبعت نفس المفتاح فالسيرفر يرجّع نفس الدفعة بدل دفعها مرتين. */
const payrollRetryKeys = new Map();
function openPayroll(workers) {
  const due = workers.filter((w) => Number(w.remaining_due) > 0);
  if (!due.length) { notify('مفيش مستحقات على حد الشهر ده'); return; }

  const total = due.reduce((s, w) => s + Number(w.remaining_due), 0);
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal modal-wide">
    <h3>تسجيل مرتبات الشهر</h3>
    <p class="hint">المبلغ الافتراضي هو المستحق بالكامل. عدّل اللي تحبه، وسيبه صفر لو مش هتصرفه دلوقتي.</p>
    <div class="field"><label class="label" for="payAcct">هيتدفع مرتب الشهر من</label>
      <select class="input" id="payAcct" required>${(META.accounts || []).map((a, i) => `<option value="${esc(a.id)}"${i === 0 ? ' selected' : ''}>${esc(a.name)}</option>`).join('')}</select></div>
    <p class="hint" id="payCapWarn" style="display:none;color:var(--bad)"></p>
    <div class="tbl-wrap">
      <table class="tbl">
        <thead><tr><th>الكود</th><th>الاسم</th><th>الوظيفة</th><th>المستحق</th><th>المبلغ</th></tr></thead>
        <tbody>
          ${due.map((w) => `<tr>
            <td><span class="mono">${esc(w.code)}</span></td>
            <td>${esc(w.name)}</td>
            <td>${esc(w.job_title || '—')}</td>
            <td class="num">${amount(w.remaining_due)}</td>
            <td><input class="input input-sm" type="number" min="0" step="0.01"
              name="pay-${esc(w.id)}" value="${Number(w.remaining_due)}" data-due="${Number(w.remaining_due)}"></td>
          </tr>`).join('')}
        </tbody>
        <tfoot><tr>
          <td colspan="3"><b>الإجمالي</b></td>
          <td class="num"><b>${amount(total)}</b></td>
          <td class="num"><b id="paySum">${amount(total)}</b></td>
        </tr></tfoot>
      </table>
    </div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">صرف المبالغ</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  openMask(mask);

  const form = mask.querySelector('form');
  const close = () => mask.remove();

  form.querySelectorAll('input[type=number]').forEach((inp) => {
    inp.oninput = () => {
      let sum = 0;
      let excess = 0;
      form.querySelectorAll('input[type=number]').forEach((i) => {
        const raw = Math.max(0, Number(i.value) || 0);
        const due = Number(i.dataset.due);
        if (raw > due) excess += raw - due;
        sum += Math.min(raw, due);
      });
      mask.querySelector('#paySum').innerHTML = amount(sum);
      const warn = mask.querySelector('#payCapWarn');
      if (warn) {
        warn.style.display = excess > 0 ? '' : 'none';
        /* amount() بترجع HTML — لازم innerHTML مش textContent */
        warn.innerHTML = excess > 0 ? `فيه مبلغ أكبر من المستحق — الزيادة ${amount(excess)} مش هتتصرف` : '';
      }
    };
  });

  form.onsubmit = async (e) => {
    e.preventDefault();
    const cashId = (form.querySelector('#payAcct') || {}).value || '';
    if (!cashId) { notifyErr('اختار الخزنة اللي هتدفع منها مرتبات الشهر'); return; }

    const rows = [];
    form.querySelectorAll('input[type=number]').forEach((inp) => {
      const w = due.find((x) => inp.name === `pay-${x.id}`);
      const amt = Math.min(Number(inp.value) || 0, Number(inp.dataset.due));
      if (w && amt > 0) rows.push({ w, amt });
    });
    if (!rows.length) { notifyErr('مفيش مبالغ محددة'); return; }

    close();
    let ok = 0, failed = 0;
    const failedNames = [];
    for (const { w, amt } of rows) {
      try {
        /* rpc_pay_worker مش rpc_post_cash: الدفعة لازم تتسجل في worker_payments
           عشان المستحق يقل. rpc_post_cash بيطلّع الفلوس من الخزنة بس،
           والمستحق بيفضل زي ما هو — يعني الصرف يتكرر على نفس الشغل. */
        const retryId = [w.id, amt, cashId, todayISO()].join('|');
        if (!payrollRetryKeys.has(retryId)) payrollRetryKeys.set(retryId, payKey(w.id));
        await rpc('rpc_pay_worker', {
          p_employee: w.id, p_amount: amt, p_account: cashId,
          p_date: todayISO(), p_receipts: [], p_notes: 'مرتب شهر — ' + w.name,
          p_key: payrollRetryKeys.get(retryId),
        });
        payrollRetryKeys.delete(retryId);
        ok += 1;
      } catch (err) { failed += 1; failedNames.push(w.name); }
    }
    if (failed) {
      notifyErr(`اتصرف لـ ${ok} صنايعي وفشل ${failed} «${failedNames.join('، ')}» — راجع شاشة صرف الأجور`);
    } else {
      notify(`اتصرف مرتب ${ok} صنايعي`);
    }
    pageWorkers();
  };

  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
}

/* ============================================================================
   إضافة موظف — نفس حقول المرجع: الاسم، الوظيفة، الصنعة، تليفونين، تاريخ التعيين
   ========================================================================== */
/* الصنعة بتحدد المراحل اللي الصنايعي بيشوف شغلها. فاضية = كل المراحل،
   وده سلوك المرجع بالظبط، عشان كده مفيش مفتاح تاني بيقول «الكل». */
/* Pay terms are read in several places — the card, the payroll run, the worker's
   own screen — so the wording and the amount selector live here once. */
const PAY_BASIS_AR = {
  piece: 'بالقطعة', monthly: 'شهري', weekly: 'أسبوعي', daily: 'باليوم',
};

const PIECE_HINT = {
  piece: 'بالقطعة: الحساب بييجي من سعر مرحلة قالب أمر الإنتاج وقت التسليم — مفيش مبلغ يتكتب هنا.',
  monthly: 'الأجر ثابت كل شهر، والشغل المستلم بيتسجل صفر عشان مايتدفعش مرتين.',
  weekly: 'الأجر ثابت كل أسبوع، والشغل المستلم بيتسجل صفر.',
  daily: 'الأجر بيتحسب على أيام الحضور، والشغل المستلم بيتسجل صفر.',
};

function basisAr(basis) { return PAY_BASIS_AR[basis] || basis || '—'; }

/* اسم خانة المبلغ حسب الطريقة — نفس التسمية في إضافة الموظف وصفحة الموظف،
   عشان اللي بيحدد الأجر الثابت يشوف «المرتب الشهري» مش لفظ عام. */
const PAY_AMOUNT_LABEL = {
  piece: 'سعر القطعة', monthly: 'المرتب الشهري',
  weekly: 'الأجر الأسبوعي', daily: 'أجر اليوم',
};

function payAmountLabel(basis) { return PAY_AMOUNT_LABEL[basis] || 'المبلغ'; }

/* وظائف تشغيل منطقية للمصنع بدل كتابة حرة: كل وظيفة ليها طريقة أجر مقترحة
   بتتظبط في نافذة الإضافة، والمستخدم يقدر يغيّرها قبل الحفظ وبعده. */
const JOB_SUGGESTIONS = [
  { job: 'رئيس عمال', basis: 'monthly' },
  { job: 'مشرف إنتاج', basis: 'monthly' },
  { job: 'مشرف قص', basis: 'monthly' },
  { job: 'قصاص', basis: 'piece' },
  { job: 'خياط', basis: 'piece' },
  { job: 'أوفرلوك', basis: 'piece' },
  { job: 'سينجر', basis: 'piece' },
  { job: 'فارمورة', basis: 'piece' },
  { job: 'زراير وعروة', basis: 'piece' },
  { job: 'مكوجي', basis: 'piece' },
  { job: 'تشطيب وتغليف', basis: 'piece' },
  { job: 'مفتش جودة', basis: 'weekly' },
  { job: 'عامل تعبئة وتغليف', basis: 'daily' },
  { job: 'عامل', basis: 'daily' },
  { job: 'أمن وخدمات', basis: 'monthly' },
];

/* خيارات قايمة الوظيفة: الحالية لو مش في القايمة (وظيفة قديمة مكتوبة يدويًا)
   بتفضل أول اختيار عشان التعديل ما يمسحهاش. */
function jobSelectOptions(current) {
  const opts = [{ value: '', label: 'بدون وظيفة' }];
  const cur = String(current || '').trim();
  if (cur && !JOB_SUGGESTIONS.some((j) => j.job === cur)) opts.push({ value: cur, label: cur });
  /* إضافة وظيفة جديدة اختيار ظاهر فوق القايمة، مش مدفون في آخرها. */
  opts.push({ value: '__new__', label: '+ إضافة وظيفة جديدة…' });
  JOB_SUGGESTIONS.forEach((j) => opts.push({ value: j.job, label: j.job }));
  return opts;
}

/* One term carries a figure per basis, and only the one matching the basis is
   meaningful — the rest are zero. */
function termAmount(t) {
  const v = { piece: t.piece_rate, monthly: t.monthly_salary,
              weekly: t.weekly_salary, daily: t.daily_wage }[t.pay_basis];
  return Number(v || 0);
}

/* خيارات الصنعة بتتبني من كل مراحل كل القوالب، والمراحل المختارة بتيجي
   معلّمة. نفس القائمة بتستخدمها نافذة الإضافة والتعديل عشان مايفضلش تعديل
   من غير صنعة زي ما كان. */
function craftChips(selected, stages = META.stages) {
  const opts = stages || [];
  if (!opts.length) return '';
  const on = new Set(Array.isArray(selected) ? selected : []);
  return `<div class="field">
      <label class="label">الصنعة (المراحل اللي بيشتغلها)</label>
      <div class="chip-pick" id="emStages">
        ${opts.map((s) => `<label class="chip chip-pick-item${on.has(s.code) ? ' is-on' : ''}">
          <input type="checkbox" class="sr-only" value="${esc(s.code)}" ${on.has(s.code) ? 'checked' : ''}>
          <span>${esc(s.name_ar)}</span></label>`).join('')}
      </div>
      <div class="hint">مراحل جاية من قوالب أوامر الإنتاج — لو مااخترتش حاجة هيشوف شغل كل المراحل</div>
    </div>`;
}

function readCraft(root) {
  return [...root.querySelectorAll('#emStages input:checked')].map((i) => i.value);
}

async function currentCraftStages() {
  const rows = await view('template_stages').catch(() => []);
  const map = new Map(rows.map((s) => [s.code || s.stage_code, s]).filter(([k]) => k));
  return map.size ? [...map].map(([code, s]) => ({ code, name_ar: s.name_ar || code })) : (META.stages || []);
}

async function employeeDialog(onDone) {
  const craftStages = await currentCraftStages();
  const today = todayIso();
  const mask = document.createElement('div');
  mask.className = 'mask';
  mask.innerHTML = `<form class="modal">
    <h3>إضافة موظف جديد</h3>
    <div class="field">
      <label class="label" for="emName">الاسم</label>
      <input class="input" id="emName" name="name" autofocus>
    </div>
    <div class="field">
      <label class="label" for="emJobSel">الوظيفة</label>
      <select class="input" id="emJobSel">
        <option value="">اختار الوظيفة…</option>
        <option value="__other__">+ إضافة وظيفة جديدة…</option>
        ${JOB_SUGGESTIONS.map((j) => `<option value="${esc(j.job)}">${esc(j.job)}</option>`).join('')}
      </select>
      <div id="emJobOtherBox" style="display:none;margin-top:8px">
        <label class="label" for="emJobOther">اسم الوظيفة الجديدة</label>
        <input class="input" id="emJobOther" placeholder="اكتب اسم الوظيفة الجديدة">
      </div>
      <div class="hint">اختار من القايمة أو «+ إضافة وظيفة جديدة» واكتب اسمها — اقتراح الوظيفة بيظبط طريقة الأجر تحت وتقدر تغيّرها.</div>
    </div>
    ${can('worker.payroll.manage') ? `
    <div class="field">
      <label class="label" for="emBasis">طريقة حساب الأجر</label>
      <select class="input" id="emBasis">
        <option value="piece">بالقطعة (من قالب الإنتاج)</option>
        <option value="weekly">راتب أسبوعي ثابت</option>
        <option value="monthly">راتب شهري ثابت</option>
        <option value="daily">أجر يومي ثابت</option>
      </select>
      <div class="hint" id="emBasisHint"></div>
    </div>
    <div class="field" id="emAmtBox">
      <label class="label" for="emAmt" id="emAmtLabel">الأجر الأسبوعي</label>
      <input class="input" id="emAmt" type="number" min="0" step="0.01">
    </div>` : '<div class="field"><div class="hint">طريقة الأجر بتتسجل من صفحة الموظف بعد الحفظ.</div></div>'}
    ${craftChips([], craftStages)}
    <div class="grid g2">
      <div class="field">
        <label class="label" for="emPhone">تليفون أساسي</label>
        <input class="input" id="emPhone" name="phone" dir="ltr" inputmode="tel">
        <div class="hint" id="emPhoneErr" style="display:none;color:var(--bad)">رقم غير صحيح</div>
      </div>
      <div class="field">
        <label class="label" for="emPhone2">تليفون تاني</label>
        <input class="input" id="emPhone2" name="phone2" dir="ltr" inputmode="tel">
        <div class="hint" id="emPhone2Err" style="display:none;color:var(--bad)">رقم غير صحيح</div>
      </div>
    </div>
    <div class="field">
      <label class="label" for="emStart">تاريخ التعيين</label>
      <input class="input date-in" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" id="emStart" name="start" value="${esc(formatDmy(today))}">
    </div>
    <div class="field">
      <span class="label">صورة البطاقة</span>
      <div style="display:flex;gap:10px;align-items:center;flex-wrap:wrap">
        <button type="button" class="btn btn-ghost" id="emPickPhoto">${btnIcon('upload', 'اختار صورة')}</button>
        <span class="hint" id="emPhotoName">مفيش صورة مختارة</span>
      </div>
      <input id="emIdPhoto" type="file" accept="image/*" hidden>
      <div class="hint">صوّر البطاقة بالكاميرا أو اختار صورة من الجهاز — بتتحفظ في ملف الموظف ومحدش يشوفها غير اللي معاه صلاحية الموظفين.</div>
      <div id="emIdPreview" style="margin-top:8px"></div>
    </div>
    ${can('system.user.manage') ? `<div class="field">
      <span class="label">حساب دخول</span>
      <div id="emLoginBox">
        <button type="button" class="btn btn-ghost" id="emMakeLogin">إنشاء حساب دخول للموظف</button>
        <div class="hint">يفتح شاشة المستخدم الجديد؛ الحساب بيتعمل لما تحفظ الموظف.</div>
      </div>
    </div>` : ''}
    <div class="form-err" id="emErr" role="alert"></div>
    <div class="acts">
      <button type="submit" class="btn btn-primary">إضافة الموظف</button>
      <button type="button" class="btn btn-ghost" data-cancel>إلغاء</button>
    </div>
  </form>`;
  openMask(mask);

  const form = mask.querySelector('form');
  const errBox = mask.querySelector('#emErr');
  const fail = (msg) => {
    errBox.textContent = msg;
    errBox.scrollIntoView({ block: 'nearest' });
  };
  const close = () => mask.remove();
  const PHONE = /^\+?[0-9]{8,15}$/;
  const bare = (v) => String(v || '').replace(/\s/g, '');

  const checkPhone = (input, err) => {
    const v = bare(input.value);
    const bad = v !== '' && !PHONE.test(v);
    err.style.display = bad ? '' : 'none';
    return !bad;
  };
  /* معاينة محلية قبل الرفع — الصورة بتترفع بعد ما الموظف يتسجل، عشان
     المسار يبقى فيه كود الموظف بدل اسم مؤقت. */
  const photo = mask.querySelector('#emIdPhoto');
  const preview = mask.querySelector('#emIdPreview');
  const photoName = mask.querySelector('#emPhotoName');
  mask.querySelector('#emPickPhoto').onclick = () => photo.click();
  let pickedFile = null;
  photo.onchange = () => {
    const f = photo.files && photo.files[0];
    pickedFile = f || null;
    photoName.textContent = f ? f.name : 'مفيش صورة مختارة';
    if (!f) { preview.innerHTML = ''; return; }
    if (!f.type.startsWith('image/')) {
      preview.innerHTML = '<div class="hint" style="color:var(--bad)">الملف لازم يكون صورة</div>';
      pickedFile = null;
      return;
    }
    const url = URL.createObjectURL(f);
    preview.innerHTML = `<img alt="معاينة البطاقة" src="${esc(url)}"
      style="max-width:180px;border-radius:8px;border:1px solid var(--paper-line)">`;
  };

  const p1 = mask.querySelector('#emPhone');
  const p2 = mask.querySelector('#emPhone2');
  const e1 = mask.querySelector('#emPhoneErr');
  const e2 = mask.querySelector('#emPhone2Err');
  p1.oninput = () => checkPhone(p1, e1);
  p2.oninput = () => checkPhone(p2, e2);

  /* الوظيفة وطريقة الأجر مرتبطين: اختيار الوظيفة بيقترح طريقة الأجر،
     والمستخدم يقدر يغيّرها قبل الحفظ، وتتعدّل بعدين من صفحة الموظف. */
  const jobSel = mask.querySelector('#emJobSel');
  const jobOtherBox = mask.querySelector('#emJobOtherBox');
  const jobOther = mask.querySelector('#emJobOther');
  const readJob = () => {
    if (!jobSel) return '';
    if (jobSel.value === '__other__') return String(jobOther ? jobOther.value : '').trim();
    return jobSel.value || '';
  };
  if (jobSel) {
    jobSel.onchange = () => {
      const isOther = jobSel.value === '__other__';
      if (jobOtherBox) jobOtherBox.style.display = isOther ? '' : 'none';
      if (isOther && jobOther) jobOther.focus();
      const sug = JOB_SUGGESTIONS.find((j) => j.job === jobSel.value);
      const basisSel = mask.querySelector('#emBasis');
      if (sug && basisSel) { basisSel.value = sug.basis; syncEmBasis(); }
    };
  }
  const syncEmBasis = () => {
    const basisSel = mask.querySelector('#emBasis');
    if (!basisSel) return;
    const basis = basisSel.value;
    const isPiece = basis === 'piece';
    /* القطعة ملهاش مبلغ هنا: سعرها من مرحلة قالب أمر الإنتاج، فالخانة
       بتختفي وإلا المستخدم هيفتكر إنه لازم يكتبه. */
    const amtBox = mask.querySelector('#emAmtBox');
    if (amtBox) amtBox.style.display = isPiece ? 'none' : '';
    const amtLabel = mask.querySelector('#emAmtLabel');
    if (amtLabel) amtLabel.textContent = payAmountLabel(basis);
    const hint = mask.querySelector('#emBasisHint');
    if (hint) {
      hint.textContent = isPiece ? PIECE_HINT.piece
        : (PIECE_HINT[basis] || '') + ' سيب المبلغ فاضي لو لسه مش جاهز — هيتسجل بعدين من صفحة الموظف.';
    }
    /* الصنعة للصنايعية بالقطعة (الإنتاج) بس، ومراحلها من قالب أمر الإنتاج:
       بتتفعّل مع «بالقطعة» وتتقفل — وتفضى — مع أي راتب ثابت. */
    const craftBox = mask.querySelector('#emStages');
    const craftField = craftBox ? craftBox.closest('.field') : null;
    mask.querySelectorAll('#emStages input').forEach((cb) => {
      cb.disabled = !isPiece;
      if (!isPiece && cb.checked) {
        cb.checked = false;
        const wrap = cb.closest('.chip-pick-item');
        if (wrap) wrap.classList.remove('is-on');
      }
    });
    if (craftField) craftField.style.opacity = isPiece ? '' : '0.55';
    const craftHint = craftField ? craftField.querySelector('.hint') : null;
    if (craftHint) {
      craftHint.textContent = isPiece
        ? 'مراحل جاية من قوالب أوامر الإنتاج — لو مااخترتش حاجة هيشوف شغل كل المراحل'
        : 'الصنعة للصنايعية بالقطعة (الإنتاج) بس — اختار «بالقطعة» فوق عشان تفعّلها.';
    }
  };
  const emBasisSel = mask.querySelector('#emBasis');
  if (emBasisSel) emBasisSel.onchange = syncEmBasis;
  syncEmBasis();

  /* الحساب بيتعمل في آخر الحفظ، لأن البروفايل محتاج كود الموظف اللي لسه
     مااتولدش. الشاشة بتتفتح دلوقتي وتفضل محفوظة في الذاكرة لحد الحفظ. */
  let pendingLogin = null;
  const makeLoginAgain = () => {
    const again = mask.querySelector('#emMakeLogin');
    if (again) again.onclick = makeLogin.onclick;
  };
  const makeLogin = mask.querySelector('#emMakeLogin');
  if (makeLogin) {
    makeLogin.onclick = () => {
      const typed = form.elements.name.value.trim();
      newUser(META.roles || [], {
        employee: { id: null, full_name: typed || 'الموظف الجديد' },
        onPick: (payload) => {
          pendingLogin = payload;
          mask.querySelector('#emLoginBox').innerHTML =
            `<div class="ok">هيتعمل حساب <b dir="ltr">${esc(payload.username)}</b> لما تحفظ الموظف.</div>
             <button type="button" class="btn btn-ghost btn-sm" id="emDropLogin">إلغاء الحساب</button>`;
          mask.querySelector('#emDropLogin').onclick = () => {
            pendingLogin = null;
            mask.querySelector('#emLoginBox').innerHTML =
              '<button type="button" class="btn btn-ghost" id="emMakeLogin">إنشاء حساب دخول للموظف</button>';
            makeLoginAgain();
          };
        },
      });
    };
  }

  form.onsubmit = async (e) => {
    e.preventDefault();
    errBox.textContent = '';
    const name = form.elements.name.value.trim();
    if (!name) { fail('اكتب اسم الموظف'); return; }
    if (!checkPhone(p1, e1) || !checkPhone(p2, e2)) { fail('راجع أرقام التليفون'); return; }

    const craft = readCraft(mask);
    const jobTitle = readJob();
    if (jobSel && jobSel.value === '__other__' && !jobTitle) {
      fail('اكتب اسم الوظيفة أو اختار من القايمة'); return;
    }
    let startDate = null;
    try { startDate = dateVal(form.elements.start, 'تاريخ التعيين'); }
    catch (dateErr) { fail(humanError(dateErr)); return; }

    /* طريقة الأجر بتتسجل وقت الإضافة للثابت بس ولو المبلغ مكتوب؛ القطعة
       ملهاش شرط مبلغ أصلًا (حسابها من قالب الإنتاج)، والمبلغ الفاضي للثابت
       معناه «هتسجل بعدين من صفحة الموظف» وهننبّه بعد الحفظ. */
    const basisSelNow = mask.querySelector('#emBasis');
    const payAmount = basisSelNow ? Number(mask.querySelector('#emAmt').value || 0) : 0;
    const chosenBasis = basisSelNow ? basisSelNow.value : null;
    const payBasis = chosenBasis && chosenBasis !== 'piece' && payAmount > 0 ? chosenBasis : null;
    const paySkipped = !!chosenBasis && chosenBasis !== 'piece' && !payBasis;

    const btn = form.querySelector('[type=submit]');
    btn.disabled = true;
    try {
      const created = await rpc('rpc_create_employee', {
        p_full_name: name,
        p_job_title: jobTitle || null,
        p_craft_stages: craft,
        p_phone: bare(p1.value) || null,
        p_phone2: bare(p2.value) || null,
        p_start_date: startDate,
      });

      /* الأجر بيتسجل بعد إنشاء الموظف بنفس RPC صفحة الموظف، فيبقى تغييره
         بعدين من نفس المكان. لو فشل، الموظف متسجل وهنقول كده بوضوح. */
      let payErr = null;
      if (payBasis && created && created.id) {
        try {
          await rpc('rpc_set_pay_terms', {
            p_employee: created.id, p_key: newRequestKey('pay-terms'),
            p_pay_basis: payBasis,
            p_piece_rate: payBasis === 'piece' ? payAmount : 0,
            p_monthly_salary: payBasis === 'monthly' ? payAmount : 0,
            p_weekly_salary: payBasis === 'weekly' ? payAmount : 0,
            p_daily_wage: payBasis === 'daily' ? payAmount : 0,
            p_stage_key: null,
            p_effective_from: startDate,
            p_notes: 'عند إضافة الموظف',
          });
        } catch (payFail) { payErr = humanError(payFail); }
      }

      /* الحساب بعد الموظف: البروفايل بيشاور على employee_id اللي لسه اتولد
         دلوقتي. لو الحساب فشل، الموظف يبقى متسجل — نقول كده بوضوح بدل ما
         نرجّع المستخدم يعيد كل حاجة. */
      let accountErr = null;
      if (pendingLogin && created && created.id) {
        try {
          await createUserAccount({ ...pendingLogin, employee_id: created.id });
        } catch (accErr) { accountErr = humanError(accErr); }
      }

      /* الصورة بترفع بعد الإنشاء، فلو الرفع فشل الموظف يبقى متسجل ونقول
         للمستخدم يضيفها من ملفه بدل ما نضيّع بياناته كلها. */
      if (pickedFile && created && created.id) {
        try {
          const path = await OB.uploadEmployeeDocument(pickedFile, created.code);
          await rpc('rpc_update_employee', { p_id: created.id, p_patch: { id_document_path: path } });
        } catch (upErr) {
          close();
          notifyErr('اتضاف الموظف بس الصورة مش اترفعت: ' + humanError(upErr));
          if (onDone) onDone();
          return;
        }
      }

      close();
      if (payErr) {
        notifyErr('اتضاف ' + name + '، بس طريقة الأجر مش اتحفظت: ' + payErr
          + ' — سجّلها من صفحة الموظف'
          + (accountErr ? '، والحساب كمان مش اتعمل: ' + accountErr : ''));
      } else if (accountErr) {
        notifyErr('اتضاف ' + name + '، بس الحساب مش اتعمل: ' + accountErr);
      } else if (paySkipped) {
        notifyErr('اتضاف ' + name + ' — طريقة الأجر ما اتسجلتش لسه، سجّلها من قسم «الأجر» في صفحة الموظف');
      } else if (pendingLogin) {
        notify('اتضاف ' + name + ' واتعمل حساب ' + pendingLogin.username);
      } else {
        notify('اتضاف ' + name);
      }
      if (onDone) onDone();
    } catch (err) {
      btn.disabled = false;
      fail(humanError(err));
    }
  };

  mask.querySelectorAll('#emStages input').forEach((cb) => {
    const wrap = cb.closest('.chip-pick-item');
    if (wrap) wrap.classList.toggle('is-on', cb.checked);
    cb.onchange = () => { if (wrap) wrap.classList.toggle('is-on', cb.checked); };
  });

  mask.querySelectorAll('[data-cancel]').forEach((b) => { b.onclick = close; });
  mask.onclick = (e) => { if (e.target === mask) close(); };
  mask.onkeydown = (e) => { if (e.key === 'Escape') close(); };
}

async function pageWorkers(loadMore = false) {
  if (!loadMore) {
    loading();
    window.__workerRows = [];
    window.__workerCursor = null;
    window.__workerHasMore = false;
  }
  const workers = window.__workerRows || (window.__workerRows = []);
  const q = String(window.__workerQ || '').trim().toLowerCase();
  const page = await OB.viewPage('workers', {}, {
    limit: 100, cursor: window.__workerCursor,
    search: { value: q, columns: ['code', 'name', 'phone'] },
  });
  workers.push(...page.rows);
  window.__workerCursor = page.nextCursor;
  window.__workerHasMore = page.hasMore;
  const seePay = can('worker.financial.view');
  const workerCols = [
    { label: 'الكود', render: (r) => `<span class="mono">${esc(r.code)}</span>` },
    { label: 'الاسم', render: (r) => `<a class="link" href="#worker/${r.id}">${esc(r.name)}</a>` },
    { label: 'الوظيفة', render: (r) => esc(r.job_title || '—') },
    { label: 'التليفون', render: (r) => `<span class="mono" dir="ltr">${esc(r.phone || '—')}</span>` },
    { label: 'الحالة', render: (r) => (r.is_active ? '<span class="chip chip-done">شغال</span>'
      : '<span class="chip">موقوف</span>') },
    ...(seePay ? [{ label: 'المتبقي له', num: true,
      render: (r) => `<b>${dueAmount(r.remaining_due)}</b>` }] : []),
    { label: '', render: (r) => `
      ${seePay && Number(r.remaining_due) > 0 ? `<button class="btn btn-sm btn-ghost" data-pay="${esc(r.id)}"
        data-name="${esc(r.name)}" data-due="${esc(r.remaining_due)}">صرف</button>` : ''}
      ${can('employee.edit') ? `<button class="btn btn-sm btn-ghost" data-emp="${esc(r.id)}"
        data-job="${esc(r.job_title || '')}">تعديل</button>` : ''}
      ${can('employee.deactivate') && r.is_active ? `<button class="btn btn-sm btn-danger" data-delete-emp="${esc(r.id)}">حذف</button>` : ''}` },
  ];

  if (!loadMore) {
    app.innerHTML = `
      ${pageHead('الصنايعية والحسابات', '',
        `${seePay ? `<button class="btn btn-ghost" id="payrollBtn">${btnIcon('wallet', 'تسجيل مرتبات الشهر')}</button>` : ''}
         ${can('employee.create') ? `<button class="btn btn-primary" id="newEmp">${btnIcon('plus', 'إضافة موظف جديد')}</button>` : ''}`)}
      <div class="card tight" style="margin-bottom:12px">
        <input id="wSearch" class="input" placeholder="دوّر بالكود أو الاسم أو التليفون"
          value="${esc(window.__workerQ || '')}">
      </div>
      <section class="card" style="padding:8px 16px">
        ${tbl(workerCols, workers, q ? 'مفيش نتايج للبحث ده' : 'مفيش صنايعية لسه',
          null, null, { tbodyId: 'workersRows' })}
        <div style="display:flex;justify-content:center;margin-top:12px">
          <button class="btn btn-ghost" id="workersMore" ${page.hasMore ? '' : 'hidden'}>تحميل المزيد</button>
        </div>
      </section>`;
  } else {
    tblAppendRows($('#workersRows'), workerCols, page.rows);
    const more = $('#workersMore');
    if (more) more.hidden = !page.hasMore;
  }

  const moreButton = $('#workersMore');
  if (moreButton) {
    moreButton.onclick = async () => {
      if (moreButton.disabled) return;
      moreButton.disabled = true;
      moreButton.textContent = 'بيحمّل…';
      try {
        await pageWorkers(true);
      } catch (error) {
        notifyErr(humanError(error));
      } finally {
        const current = $('#workersMore');
        if (current) {
          current.disabled = false;
          current.textContent = 'تحميل المزيد';
        }
      }
    };
    moreButton.disabled = false;
    moreButton.textContent = 'تحميل المزيد';
  }

  const search = $('#wSearch');
  if (search) {
    search.oninput = () => {
      window.__workerQ = search.value;
      clearTimeout(window.__workerSearchTimer);
      window.__workerSearchTimer = setTimeout(() => pageWorkers(), 250);
    };
  }

  app.querySelectorAll('[data-emp]').forEach((b) => {
    b.onclick = async () => {
      const w = workers.find((x) => x.id === b.dataset.emp);
      if (!w) return;
      const craftStages = await currentCraftStages();
      /* الموظف الموجود لازم يقدر يعدّل طريقة أجره من هنا زي الجديد،
         مش يدور على قسم الأجر في صفحته. بنقرأ شرطه الساري الحالي. */
      const canPay = can('worker.payroll.manage');
      let currentBasis = 'piece';
      let currentAmount = 0;
      if (canPay) {
        const terms = await table('employee_pay_terms', { employee_id: w.id, order: 'effective_from.desc' }).catch(() => []);
        const cur = (terms || []).find((t) => String(t.effective_from || '').slice(0, 10) <= todayIso()) || (terms || [])[0];
        if (cur) { currentBasis = cur.pay_basis || 'piece'; currentAmount = termAmount(cur); }
      }
      /* «+ إضافة وظيفة جديدة» بيفتح خانة الاسم تحت القايمة على طول. */
      const syncEditJob = (el, form) => {
        const otherEl = form.elements.jobOther;
        const wrap = otherEl ? otherEl.closest('.field') : null;
        const isNew = el.value === '__new__';
        if (wrap) wrap.style.display = isNew ? '' : 'none';
        if (otherEl) {
          otherEl.required = isNew;
          if (isNew) otherEl.focus();
        }
      };
      const syncEditPay = (el, form) => {
        const basis = el.value;
        const wrap = el.closest('.field');
        const amtEl = form.elements.payAmount;
        const amtWrap = amtEl ? amtEl.closest('.field') : null;
        if (amtWrap) amtWrap.style.display = basis === 'piece' ? 'none' : '';
        const amtLabel = amtWrap ? amtWrap.querySelector('label') : null;
        if (amtLabel) amtLabel.textContent = payAmountLabel(basis);
        const hint = wrap ? wrap.querySelector('.hint') : null;
        if (hint) {
          hint.textContent = basis === 'piece' ? PIECE_HINT.piece
            : (PIECE_HINT[basis] || '') + (basis === currentBasis ? ' سيب المبلغ زي ما هو لو مش هتغيّره.' : '');
        }
        /* الصنعة بعد طريقة الأجر وبالقطعة بس — زي نافذة الإضافة بالضبط. */
        const craftBox2 = form.querySelector('[data-chips="craft"]');
        const craftField2 = craftBox2 ? craftBox2.closest('.field') : null;
        if (craftBox2) {
          craftBox2.querySelectorAll('input').forEach((cb) => {
            cb.disabled = basis !== 'piece';
            if (basis !== 'piece' && cb.checked) {
              cb.checked = false;
              const item = cb.closest('.chip-pick-item');
              if (item) item.classList.remove('is-on');
            }
          });
        }
        if (craftField2) craftField2.style.opacity = basis === 'piece' ? '' : '0.55';
        const craftHint2 = craftField2 ? craftField2.querySelector('.hint') : null;
        if (craftHint2) {
          craftHint2.textContent = basis === 'piece'
            ? 'مراحل جاية من قوالب أوامر الإنتاج — لو مااخترتش حاجة هيشوف شغل كل المراحل'
            : 'الصنعة للصنايعية بالقطعة (الإنتاج) بس — اختار «بالقطعة» فوق عشان تفعّلها.';
        }
      };
      const fields = [
        { key: 'name', label: 'اسم الصنايعي', value: w.name },
        { key: 'job', label: 'الوظيفة', value: w.job_title || '', type: 'select',
          options: jobSelectOptions(w.job_title), onchange: syncEditJob,
          hint: 'اختار من القايمة أو «+ إضافة وظيفة جديدة» واكتب اسمها.' + (canPay ? ' طريقة الأجر بتتعدّل تحت في نفس النافذة.' : ' طريقة الأجر بتتعدّل من قسم «الأجر» في صفحة الموظف.') },
        { key: 'jobOther', label: 'اسم الوظيفة الجديدة', value: '',
          hint: 'الوظيفة الجديدة دي هتتحفظ للصنايعي ده، وتقدر تغيّر طريقة أجره تحت.' },
        { key: 'phone', label: 'تليفون أساسي', value: w.phone || '', dir: 'ltr' },
        { key: 'phone2', label: 'تليفون تاني', value: w.phone2 || '', dir: 'ltr' },
      ];
      /* الصنعة تيجي بعد طريقة الأجر، وتتفعّل بس لما يختار بالقطعة (الإنتاج). */
      const craftField = { key: 'craft', label: 'الصنعة (المراحل اللي بيشتغلها)', type: 'chips',
        value: w.craft_stages || [],
        options: craftStages.map((s) => ({ value: s.code, label: s.name_ar })),
        hint: canPay && currentBasis !== 'piece'
          ? 'الصنعة للصنايعية بالقطعة (الإنتاج) بس — اختار «بالقطعة» فوق عشان تفعّلها.'
          : 'مراحل جاية من قوالب أوامر الإنتاج — لو مااخترتش حاجة هيشوف شغل كل المراحل' };
      if (canPay) {
        fields.push(
          { key: 'payBasis', label: 'طريقة الأجر', type: 'select', value: currentBasis,
            options: [{ value: 'piece', label: 'بالقطعة (من قالب الإنتاج)' },
              { value: 'weekly', label: 'راتب أسبوعي ثابت' },
              { value: 'monthly', label: 'راتب شهري ثابت' },
              { value: 'daily', label: 'أجر يومي ثابت' }],
            hint: PIECE_HINT[currentBasis] || '', onchange: syncEditPay },
          { key: 'payAmount', label: payAmountLabel(currentBasis), type: 'number',
            value: currentBasis === 'piece' ? '' : String(currentAmount || ''), min: 0, step: 0.01,
            hint: 'الأجر الثابت الجديد بيتسجل في سجل تعديلات الأجر من تاريخ النهارده، والقديم بيفضل ساري لحد قبله.' },
          craftField,
        );
      } else {
        fields.push(craftField);
      }
      const v = await formDialog('تعديل الصنايعي', fields);
      if (!v) return;
      const jobTitle = v.job === '__new__' ? String(v.jobOther || '').trim() : (v.job || null);
      if (v.job === '__new__' && !jobTitle) {
        notifyErr('اكتب اسم الوظيفة الجديدة أو اختار وظيفة من القايمة');
        return;
      }
      try {
        await rpc('rpc_update_employee', {
          p_id: w.id, p_name: v.name, p_job_title: jobTitle,
          p_craft_stages: v.craft, p_phone: v.phone || null,
          p_patch: { phone2: v.phone2 || null },
        });
        let paySaved = false;
        let payWarn = null;
        if (canPay) {
          const b = v.payBasis;
          const amt = Number(v.payAmount || 0);
          if (b === 'piece') {
            if (currentBasis !== 'piece') {
              payWarn = 'الأجر الثابت الحالي لسه ساري عليه — اختيار «بالقطعة» من النافذة دي ما يلغيش شرطًا ثابتًا متسجلًا';
            }
          } else if (amt > 0 && (b !== currentBasis || Math.abs(amt - currentAmount) > 0.005)) {
            try {
              await rpc('rpc_set_pay_terms', {
                p_employee: w.id, p_key: newRequestKey('pay-terms'), p_pay_basis: b,
                p_piece_rate: 0, p_monthly_salary: b === 'monthly' ? amt : 0,
                p_weekly_salary: b === 'weekly' ? amt : 0, p_daily_wage: b === 'daily' ? amt : 0,
                p_stage_key: null, p_effective_from: todayIso(),
                p_notes: 'تعديل من بيانات الموظف',
              });
              paySaved = true;
            } catch (payErr2) { payWarn = 'الأجر ما اتحفظش: ' + humanError(payErr2); }
          } else if (b !== currentBasis) {
            payWarn = 'مبلغ الأجر ما اتغيّرش لعدم كتابة مبلغ جديد';
          }
        }
        pageWorkers();
        if (payWarn) notifyErr('اتعدّلت بيانات ' + (v.name || w.name) + ' — ' + payWarn);
        else notify('اتحفظت تعديلات ' + (v.name || w.name) + (paySaved ? '، واتسجل تعديل الأجر في سجل تعديلات الأجر' : ''));
      } catch (e) { notifyErr(humanError(e)); }
    };
  });

  app.querySelectorAll('[data-delete-emp]').forEach((btn) => {
    btn.onclick = async () => {
      const worker = workers.find((item) => item.id === btn.dataset.deleteEmp);
      if (!worker) return;
      const reason = await confirmDialog({
        title: 'حذف الصنايعي',
        body: `هيتم إيقاف ${esc(worker.name)} وإخفاؤه من قوائم التشغيل، مع الاحتفاظ بكل الشغل والحركات المالية القديمة. حساب دخوله هيتوقف لو كان مربوط بيه.`,
        confirmLabel: 'حذف الصنايعي', danger: true, reason: 'سبب الحذف',
      });
      if (!reason) return;
      btn.disabled = true;
      try {
        await rpc('rpc_deactivate_employee', { p_id: worker.id, p_reason: reason });
        await OB.invalidate();
        notify('تم حذف الصنايعي وإيقاف حساب دخوله إن وجد. السجلات القديمة محفوظة');
        pageWorkers();
      } catch (error) {
        btn.disabled = false;
        notifyErr(humanError(error));
      }
    };
  });

  const newEmp = $('#newEmp');
  if (newEmp) newEmp.onclick = () => employeeDialog(() => pageWorkers());

  const payrollBtn = $('#payrollBtn');
  if (payrollBtn) payrollBtn.onclick = async () => {
    payrollBtn.disabled = true;
    try {
      const allWorkers = await OB.viewAllPages('workers');
      openPayroll(allWorkers);
    } catch (error) { notifyErr(humanError(error)); }
    finally { payrollBtn.disabled = false; }
  };

  app.querySelectorAll('[data-pay]').forEach((btn) => {
    btn.onclick = () => {
      /* نمرر الصنايعي نفسه: شاشة الصرف هتفتح نافذته على طول. */
      window.__workerPayEmp = btn.dataset.pay;
      window.location.hash = '#worker-pay';
    };
  });
}
async function pageWorker(id) {
  loading();
  const [workers, assignments, cash, rates, payments, absences, users] = await Promise.all([
    view('workers'), view('assignments'), view('cash', { employee_id: id }),
    table('employee_pay_terms', { employee_id: id, order: 'effective_from.desc' }),
    table('worker_payments', { employee_id: id, order: 'payment_date.desc' }),
    table('employee_absences', { employee_id: id, order: 'absence_date.desc' }).catch(() => []),
    view('users').catch(() => []),
  ]);
  const w = workers.find((x) => x.id === id);
  if (!w) { app.innerHTML = '<div class="err">الصنايعي مش موجود</div>'; return; }
  const linkedAccount = users.find((u) => u.employee_id === id);
  const hasLogin = Boolean(w.has_login || linkedAccount);
  const loginUsername = w.login_username || linkedAccount?.username || '';
  const dateState = window.__workerStatementDateFilter
    || (window.__workerStatementDateFilter = { from: '', to: '', period: '', offset: 0 });
  const inStatementPeriod = (value) => inRange(value, dateState.from, dateState.to);
  const mine = assignments.filter((a) => a.employee_id === id
    && inStatementPeriod(a.received_at || a.assigned_at))
    .slice().sort((a, b) => String(b.received_at || b.assigned_at || '').localeCompare(String(a.received_at || a.assigned_at || '')));
  const myCash = cash.filter((t) => t.employee_id === id && inStatementPeriod(t.txn_date))
    .slice().sort((a, b) => String(b.txn_date || '').localeCompare(String(a.txn_date || '')));
  const myPayments = payments.filter((p) => p.status === 'active' && inStatementPeriod(p.payment_date))
    .slice().sort((a, b) => String(b.payment_date || '').localeCompare(String(a.payment_date || '')));
  const myRates = rates.filter((r) => inStatementPeriod(r.effective_from))
    .slice().sort((a, b) => String(b.effective_from || '').localeCompare(String(a.effective_from || '')));
  const currentTerm = rates.filter((r) => !r.stage_key).slice()
    .sort((a, b) => String(b.effective_from || '').localeCompare(String(a.effective_from || ''))
      || String(b.created_at || '').localeCompare(String(a.created_at || '')))
    .find((r) => String(r.effective_from || '').slice(0, 10) <= todayIso());
  const currentBasis = currentTerm ? currentTerm.pay_basis : 'piece';
  const myAbsences = (absences || []).slice()
    .sort((a, b) => String(b.absence_date || '').localeCompare(String(a.absence_date || '')));
  /* سجل الأجر: كل تعديل صف جديد ساري من تاريخه، فاللي قبله بيتحسب على كل
     المراحل لوحده (سعر القطعة لكل مرحلة، والثابت للشخص) من كل الشروط مش
     من المعروض بس عشان فلتر الفترة ما يخفيش «كان بكام». */
  const userNameById = new Map(users.map((u) => [u.id, u.display_name || u.username || '']));
  const ratePrev = new Map();
  {
    const asc = rates.slice().sort((a, b) => String(a.effective_from || '').localeCompare(String(b.effective_from || ''))
      || String(a.created_at || '').localeCompare(String(b.created_at || '')));
    const lastByStage = new Map();
    asc.forEach((r) => {
      const k = r.stage_key || '';
      ratePrev.set(r.id, lastByStage.get(k) || null);
      lastByStage.set(k, r);
    });
  }
  const rateChangeText = (r) => {
    const prev = ratePrev.get(r.id);
    if (!prev) return 'أول تسجيل';
    if (prev.pay_basis !== r.pay_basis) return `اتغيّرت الطريقة من ${basisAr(prev.pay_basis)}`;
    const delta = Number(termAmount(r)) - Number(termAmount(prev));
    if (Math.abs(delta) < 0.005) return 'من غير تغيير';
    return delta > 0
      ? `<span style="color:var(--good)">زيادة ${money(delta)}</span>`
      : `<span style="color:var(--bad)">نقص ${money(-delta)}</span>`;
  };

  app.innerHTML = `
    <a class="link" href="#workers">${icon('chevron', 14)} الصنايعية</a>
    <div style="display:flex;justify-content:space-between;align-items:flex-start;gap:12px;flex-wrap:wrap;margin-top:8px">
      <div>
        <h1 style="margin:0">${esc(w.name)}</h1>
        <p class="sub" style="margin:4px 0 0">
          <span class="mono">${esc(w.code)}</span>${w.job_title ? ' · ' + esc(w.job_title) : ''}
          ${w.phone ? ' · <span dir="ltr">' + esc(w.phone) + '</span>' : ''}
        </p>
      </div>
      <div style="display:flex;gap:8px;flex-wrap:wrap">
        <button class="btn btn-primary" id="pdfBtn">${btnIcon('printer', 'كشف حساب PDF')}</button>
        <button class="btn btn-ghost" id="wsShare">${btnIcon('share', 'كشف الحساب واتساب')}</button>
      </div>
    </div>

    ${can('system.user.manage') ? `<div class="card tight" style="margin-top:12px">
      <div style="display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap">
        <div>
          <b>حساب الدخول</b>
          <p class="hint" style="margin:2px 0 0">
            ${hasLogin
              ? `عنده حساب باسم <code class="mono">${esc(loginUsername)}</code> — يشوف شغله وقبضه هو بس.`
              : 'مفيش حساب دخول للصنايعي ده. اعمل له حساب عشان يشوف شغله وقبضه من الموبايل.'}
          </p>
        </div>
        ${hasLogin
          ? gate('system.user.manage',
            '<a class="btn btn-ghost btn-sm" href="#users">إدارة الحسابات</a>')
          : `<button class="btn btn-primary btn-sm" id="mkLogin">+ إنشاء حساب دخول</button>`}
      </div>
    </div>` : ''}

    <div class="card tight" style="margin-top:12px">
      <div style="display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap">
        <div>
          <b>صورة البطاقة</b>
          <p class="hint" style="margin:2px 0 0">
            ${w.id_document_path ? 'الصورة محفوظة في ملف الموظف — الرابط مؤقت ومحدش يشوفه غير المسجلين.' : 'مفيش صورة بطاقة للموظف ده.'}
          </p>
        </div>
        ${can('employee.edit') ? `<label class="btn btn-ghost btn-sm" for="widPhoto">
          ${btnIcon('camera', w.id_document_path ? 'استبدل الصورة' : 'ارفع صورة')}</label>
        <input id="widPhoto" type="file" accept="image/*" style="display:none">
        <p class="hint" style="margin:4px 0 0">صوّرها بالكاميرا أو اختار صورة محفوظة على الجهاز.</p>` : ''}
      </div>
      <div id="widPreview" style="margin-top:10px"></div>
    </div>

    <div class="grid g4" style="margin:16px 0">
      <button type="button" class="kpi kpi-link" data-kpi-scroll="workerReceived"><span class="lbl" style="display:block">قطع مقبولة</span><span class="val" style="display:block">${num(w.accepted_total)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi kpi-link" data-kpi-scroll="workerReceived"><span class="lbl" style="display:block">قطع مرفوضة</span><span class="val" style="display:block">${num(w.rejected_total)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi kpi-link" data-kpi-scroll="workerReceived"><span class="lbl" style="display:block">إجمالي الأجر</span><span class="val" style="display:block;font-size:1.1rem">${money(w.earned_total)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi kpi-link" data-kpi-scroll="workerPayments"><span class="lbl" style="display:block">اتصرف</span><span class="val" style="display:block;font-size:1.1rem">${money(w.paid_total)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
      <button type="button" class="kpi kpi-link" data-kpi-scroll="workerPayments"><span class="lbl" style="display:block">${Number(w.remaining_due) < -0.005 ? 'مدفوع زيادة' : 'المتبقي له'}</span><span class="val" style="display:block;font-size:1.1rem">${money(Number(w.remaining_due) < -0.005 ? -Number(w.remaining_due) : w.remaining_due)}</span><span class="kpi-link-hint">اضغط للتفاصيل</span></button>
    </div>

    <section class="card tight worker-statement-filter">
      <div class="period-btns" role="group" aria-label="فترة كشف حساب الصنايعي">
        ${datePeriodButtons(dateState.period || '', false, dateState.from, dateState.to)}
        <button type="button" class="btn btn-sm btn-ghost" id="workerStatementClear">مسح الفترة</button>
      </div>
      <div class="period-dates">
        <label><span class="label">من</span><input class="input date-in" id="workerStatementFrom" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateState.from))}"></label>
        <label><span class="label">إلى</span><input class="input date-in" id="workerStatementTo" type="text" inputmode="numeric" autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10" value="${esc(formatDmy(dateState.to))}"></label>
      </div>
      <p class="hint" style="margin:6px 0 0">الفترة بتفلتر الشغل والدفعات والحركات المالية والأجر المسجل، بينما مؤشرات إجمالي الحساب تظل شاملة.</p>
    </section>
    <h2 id="workerReceived">الشغل المستلم</h2>
    ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.received_at || r.assigned_at) },
      { label: 'المرحلة', render: (r) => esc(stageAr(r.stage_code)) },
      { label: 'مسلّم', num: true, render: (r) => num(r.quantity) },
      { label: 'مقبول', num: true, render: (r) => num(r.accepted_qty) },
      { label: 'مرفوض', num: true, render: (r) => num(r.rejected_qty) },
      { label: 'إعادة', num: true, render: (r) => num(r.rework_qty) },
      { label: 'الأجر', num: true, render: (r) => money(r.wage_amount) },
      { label: 'السبب', render: (r) => esc(r.reject_reason || '—') },
    ], mine, 'مفيش شغل مسجل')}

    <h2>الأجر</h2>
    <div class="card tight">
      ${can('worker.payroll.manage') ? `
      <div class="grid g3">
        <div><label class="label" for="pbBasis">طريقة الأجر</label>
          <select id="pbBasis" class="input">
            <option value="piece">بالقطعة (من قالب الإنتاج)</option>
            <option value="monthly">راتب شهري ثابت</option>
            <option value="weekly">راتب أسبوعي ثابت</option>
            <option value="daily">أجر يومي ثابت</option>
          </select></div>
        <div id="pbAmountBox"><label class="label" for="pbAmount" id="pbAmountLabel">الأجر الأسبوعي</label>
          <input id="pbAmount" class="input" type="number" min="0" step="0.01" value="0"></div>
      </div>
      <div class="grid g2" style="margin-top:10px">
        <div><label class="label" for="pbFrom">ساري من</label>
          <input id="pbFrom" class="input date-in" type="text" inputmode="numeric"
            autocomplete="off" dir="ltr" placeholder="dd/mm/yyyy" maxlength="10"
            value="${esc(formatDmy(todayIso()))}"></div>
        <div><label class="label" for="pbNotes">ملاحظة</label>
          <input id="pbNotes" class="input" placeholder="مثال: زيادة بعد العيد"></div>
      </div>
      <p class="hint" id="pbHint" style="margin:8px 0 0"></p>
      <button class="btn btn-primary" id="pbGo">حفظ الأجر</button>` : ''}
      <h3 style="margin:18px 0 4px">سجل تعديلات الأجر</h3>
      <p class="hint" style="margin:0 0 10px">كل تعديل أجر بيتسجل هنا بتاريخه ومين سجّله وقيمته كانت قد إيه، والأجر القديم بيفضل ساري لحد تاريخ التعديل اللي بعده.</p>
      ${tbl([
        { label: 'ساري من', render: (r) => dateAr(r.effective_from) },
        { label: 'الطريقة', render: (r) => esc(basisAr(r.pay_basis)) },
        { label: 'المرحلة', render: (r) => esc(r.stage_key ? stageAr(r.stage_key) : 'كل المراحل') },
        { label: 'المبلغ', num: true, render: (r) => money(termAmount(r)) },
        { label: 'التغيير عن اللي قبله', render: (r) => rateChangeText(r) },
        { label: 'سجّلها', render: (r) => esc(userNameById.get(r.created_by) || '—') },
        { label: 'ملاحظة', render: (r) => esc(r.notes || '—') },
      ], myRates, 'مفيش أجور مسجلة')}

      ${can('worker.payroll.manage') && currentBasis !== 'piece' ? workerAbsencesHtml(myAbsences) : ''}

    <h2 id="workerPayments">دفعات العامل</h2>
    ${tbl([
      { label: 'الكود', render: (p) => `<span class="mono">${esc(p.code)}</span>` },
      { label: 'التاريخ', render: (p) => dateAr(p.payment_date) },
      { label: 'المبلغ', num: true, render: (p) => money(p.amount) },
      { label: 'الحالة', render: (p) => p.status === 'void' ? 'ملغاة' : 'سارية' },
      { label: 'سبب الإلغاء', render: (p) => esc(p.void_reason || '—') },
      { label: 'إجراء', render: (p) => p.status === 'active' && can('worker.payment.void')
        ? `<button class="btn btn-ghost btn-sm" data-void-worker-payment="${esc(p.id)}">إلغاء الدفعة</button>` : '—' },
    ], myPayments, 'مفيش دفعات مسجلة')}

    <h2>الحركات المالية</h2>
    ${tbl([
      { label: 'التاريخ', render: (r) => dateAr(r.txn_date) },
      { label: 'البيان', key: 'description' },
      { label: 'المبلغ', num: true, render: (r) =>
        `<span style="color:${Number(r.amount) < 0 ? 'var(--bad)' : 'var(--good)'}">${money(r.amount)}</span>` },
    ], myCash, 'مفيش حركات')}`;

  const applyWorkerStatementDates = (from, to) => {
    dateState.from = from || ''; dateState.to = to || ''; dateState.period = '';
    pageWorker(id);
  };
  onDateRangeFilter('#workerStatementFrom', '#workerStatementTo', applyWorkerStatementDates);
  app.querySelectorAll('[data-range-kind]').forEach((button) => {
    button.onclick = () => {
      const kind = button.dataset.rangeKind;
      dateState.offset = dateState.period === kind ? Number(dateState.offset || 0) + 1 : 0;
      dateState.period = kind;
      [dateState.from, dateState.to] = datePeriodRange(kind, dateState.offset);
      pageWorker(id);
    };
  });
  $('#workerStatementClear').onclick = () => {
    dateState.from = ''; dateState.to = ''; dateState.period = ''; dateState.offset = 0;
    pageWorker(id);
  };

  $('#pdfBtn').onclick = () => printWorkerStatement(w, mine, myCash);
  const wsShare = $('#wsShare');
  if (wsShare) wsShare.onclick = () => openStatementShare('worker', id);

  app.querySelectorAll('[data-void-worker-payment]').forEach((btn) => {
    btn.onclick = async () => {
      const payment = myPayments.find((p) => p.id === btn.dataset.voidWorkerPayment);
      if (!payment || payment.status !== 'active') return;
      const reason = await confirmDialog({
        title: 'إلغاء دفعة العامل',
        body: `هيتم إلغاء دفعة ${esc(payment.code)} بقيمة ${money(payment.amount)}، وعكس خروجها من الخزنة، وإرجاع المبلغ لمستحقات العامل. السجل الأصلي هيفضل محفوظ.`,
        confirmLabel: 'إلغاء الدفعة', danger: true, reason: 'سبب الإلغاء',
      });
      if (!reason) return;
      btn.disabled = true;
      btn.dataset.requestKey = btn.dataset.requestKey ||
        ('worker-payment-void-' + payment.id + '-' + Date.now());
      try {
        await rpc('rpc_void_worker_payment', {
          p_id: payment.id, p_reason: reason, p_key: btn.dataset.requestKey,
        });
        await OB.invalidate();
        notify('تم إلغاء الدفعة وعكس حركتها المالية وإعادة المستحق');
        pageWorker(id);
      } catch (error) {
        btn.disabled = false;
        notifyErr(humanError(error));
      }
    };
  });

  /* الصورة بتتعرض برابط موقّع بيخلص بعد ٥ دقايق، فمفيش رابط دائم يتسرّب. */
  const showDoc = async () => {
    const box = $('#widPreview');
    if (!box) return;
    if (!w.id_document_path) { box.innerHTML = ''; return; }
    try {
      const url = await OB.signedDocumentUrl(w.id_document_path);
      box.innerHTML = url
        ? `<a href="${esc(url)}" target="_blank" rel="noopener">
             <img alt="بطاقة ${esc(w.name)}" src="${esc(url)}" loading="lazy" decoding="async"
               style="max-width:220px;border-radius:8px;border:1px solid var(--paper-line)"></a>`
        : '';
    } catch (e) {
      box.innerHTML = '<div class="hint">مش قادر أعرض الصورة</div>';
    }
  };
  showDoc();

  const docInput = $('#widPhoto');
  if (docInput) {
    docInput.onchange = async () => {
      const f = docInput.files && docInput.files[0];
      if (!f) return;
      if (!f.type.startsWith('image/')) { notifyErr('الملف لازم يكون صورة'); return; }
      try {
        const path = await OB.uploadEmployeeDocument(f, w.code);
        await rpc('rpc_update_employee', { p_id: w.id, p_patch: { id_document_path: path } });
        notify('اتحفظت صورة البطاقة');
        pageWorker(id);
      } catch (e) { notifyErr(humanError(e)); }
    };
  }

  const mk = $('#mkLogin');
  if (mk) {
    mk.onclick = async () => {
      const suggested = 'w' + String(w.code || '').toLowerCase().replace(/[^a-z0-9]/g, '');
      const v = await formDialog('إنشاء حساب دخول لـ ' + w.name, [
        { key: 'username', label: 'اسم المستخدم (إنجليزي)', value: suggested },
        { key: 'password', label: 'كلمة السر (٨ حروف على الأقل)', value: '', type: 'password' },
      ]);
      if (!v || !v.username) return;
      if (!v.password || v.password.length < 8) {
        notifyErr('كلمة السر لازم ٨ حروف على الأقل'); return;
      }
      try {
        await OB.adminCreateUser({
          username: v.username, password: v.password,
          display_name: w.name, employee_id: w.id, roles: ['worker'],
        });
        pageWorker(id);
      } catch (e) { notifyErr(humanError(e)); }
    };
  }

  /* نموذج الأجر بيترسم بس للي معاه صلاحية إدارة الأجر، فكل تأسيسه (ومنه
     مزامنة الطريقة) جوه الشرط ده — أي وصول بره الشرط بيقع بnull عند باقي
     الأدوار ويمسح الصفحة كلها بعد ما اترسمت. */
  const goBtn = $('#pbGo');
  if (goBtn) {
    const basisSel = $('#pbBasis');
    const amountLabel = $('#pbAmountLabel');

    /* Each basis is paid from a different figure, so the amount label says which
       one the operator is typing. Piece work has no figure here at all: its
       rate comes from the production order template stage, so the amount
       box hides for it and saving asks for a fixed basis instead. */
    const syncBasis = () => {
      const basis = basisSel.value;
      const isPiece = basis === 'piece';
      amountLabel.textContent = payAmountLabel(basis);
      const amtBox = $('#pbAmountBox');
      if (amtBox) amtBox.style.display = isPiece ? 'none' : '';
      $('#pbHint').textContent = PIECE_HINT[basis] || '';
    };
    basisSel.onchange = syncBasis;

    /* النموذج بيفتح على الأجر الساري حاليًا جاهز للتعديل، والحفظ بيضيف
       تعديل جديد في السجل من تاريخ «ساري من» من غير ما يمس القديم. */
    if (currentTerm) {
      basisSel.value = currentTerm.pay_basis;
      $('#pbAmount').value = termAmount(currentTerm) || 0;
    }
    syncBasis();

    goBtn.onclick = async () => {
      const basis = basisSel.value;
      if (basis === 'piece') {
        notifyErr('اللي بالقطعة حسابه بييجي من سعر مرحلة قالب أمر الإنتاج — اختار راتب ثابت (أسبوعي/شهري/يومي) عشان تسجّل مبلغ');
        return;
      }
      const amount = Number($('#pbAmount').value || 0);
      if (amount <= 0) { notifyErr(`اكتب ${payAmountLabel(basis)}`); return; }
      try {
        /* The RPC takes one named figure per basis rather than a generic amount,
           so the column that is written is explicit at the call site. */
        await rpc('rpc_set_pay_terms', {
          p_employee: id, p_key: newRequestKey('pay-terms'),
          p_pay_basis: basis,
          p_piece_rate: 0,
          p_monthly_salary: basis === 'monthly' ? amount : 0,
          p_weekly_salary: basis === 'weekly' ? amount : 0,
          p_daily_wage: basis === 'daily' ? amount : 0,
          p_stage_key: null,
          p_effective_from: dateVal($('#pbFrom'), 'ساري من'),
          p_notes: $('#pbNotes').value || null,
        });
        notify('اتحفظ الأجر واتسجل في سجل تعديلات الأجر');
        pageWorker(id);
      } catch (e) { notifyErr(humanError(e)); }
    };
  }

  wireWorkerAbsences(id);
}

function printWorkerStatement(w, assignments, cash) {
  const received = assignments.filter((a) => a.received_at);
  const rows = received.map((a) => {
    const accepted = Number(a.accepted_qty || 0);
    const wage = Number(a.wage_amount || 0);
    return {
      date: a.received_at, stage: a.stage_code, qty: Number(a.quantity),
      accepted, rejected: Number(a.rejected_qty || 0), wage,
      rate: accepted > 0 ? wage / accepted : Number(a.rate || 0),
    };
  });
  const totalWage = rows.reduce((s, r) => s + r.wage, 0);
  /* Reversal rows are positive cash movements; subtract them from gross payouts
     so the printed statement reflects net paid after voided payments. */
  const totalPaid = -cash.reduce((s, t) => s + Number(t.amount || 0), 0) || 0;

  printDoc(`كشف حساب ${w.name}`, `
    ${docHeader('كشف حساب صنايعي', w.code)}
    <div class="party">
      <div><b>الاسم</b>${esc(w.name)}</div>
      <div><b>التعريش</b>${esc(w.job_title || '—')}</div>
      <div><b>التليفون</b><span dir="ltr">${esc(w.phone || '—')}</span></div>
    </div>

    <h1 class="doc-title" style="font-size:13px">الشغل المستلم</h1>
    <table>
      <thead><tr><th>التاريخ</th><th>المرحلة</th><th class="th-num">مسلّم</th>
        <th class="th-num">مقبول</th><th class="th-num">مرفوض</th>
        <th class="th-num">سعر القطعة</th><th class="th-num">الأجر</th></tr></thead>
      <tbody>${rows.map((r) => `<tr>
        <td>${dateAr(r.date)}</td><td>${esc(stageAr(r.stage))}</td>
        <td class="num">${num(r.qty)}</td><td class="num">${num(r.accepted)}</td>
        <td class="num">${num(r.rejected)}</td><td class="num">${r.rate ? money(r.rate) : '—'}</td>
        <td class="num">${money(r.wage)}</td></tr>`).join('')}</tbody>
    </table>

    <table class="totals">
      <tr><td>إجمالي الأجر المستحق</td><td>${money(totalWage)}</td></tr>
      <tr><td>إجمالي المصروف</td><td>${money(totalPaid)}</td></tr>
      <tr class="grand"><td>المتبقي له</td><td>${money(totalWage - totalPaid)}</td></tr>
    </table>

    <div class="sign"><div>توقيع الصنايعي</div><div>توقيع الإدارة</div></div>
    <div class="foot">${esc(brandApp())} — ${dateAr(new Date().toISOString())}</div>`);
}

/* ============================================================================ */
