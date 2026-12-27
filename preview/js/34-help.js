/*
   المساعدة
   ========================================================================== */

/* سير العملية: الخطوات زي ما هي في الشاشات والأوامر الفعلية.
   كل خطوة مربوطة بصلاحية العملية نفسها (نفس اللي الباك إند بيتحقق منها)،
   فالخريطة بتتعرض على مقاس اللي فاتحها: الصنايعي يشوف خطوته، والمدير يشوف الكل. */
const WF_PHASES = [
  { t: 'قبل ما يبدأ الشغل', s: 'عميل + قماش + أمر تشغيل' },
  { t: 'القص والتجهيز', s: 'أمر قص ← شنط' },
  { t: 'على الماكينات', s: 'تسليم ← شغل ← استلام' },
  { t: 'التسليم والفاتورة', s: 'خروج الشغل + مستحقات' },
  { t: 'الفلوس', s: 'تحصيل ومصروفات' },
];

const WF_STEPS = [
  { id: 's1', p: 0, t: 'عميل جديد', who: ['المكتب'], perm: 'customer.create',
    route: 'customers', screen: 'العملاء', rpc: 'rpc_create_customer', imp: ['حساب عميل'],
    eff: 'بيفتح للعميل حساب جاري برصيد صفر، وكل فاتورة ومرتجع بعد كده بيتسجلوا عليه.',
    next: 'استلام قماش العميل، أو على طول أمر تشغيل.',
    notes: ['الكود بيتولد تلقائي (CUS0001…) — مش بتكتبه.', 'لو العميل قديم دوّر عليه بدل ما تعمل واحد جديد.'] },

  { id: 's2', p: 0, t: 'استلام قماش / مستلزمات العميل', who: ['المخزن'], perm: 'production.fabric.receive',
    route: 'warehouse', screen: 'المخزن', rpc: 'rpc_receive_customer_fabric', imp: ['مخزون', 'عهدة عميل'],
    eff: 'القماش بيتسجل «أمانة عميل» — موجود في المخزن بس مش ملك المصنع، وبيترحّل مع أمر التشغيل.',
    next: 'أمر تشغيل جديد.',
    notes: ['الرجوع للعميل بيتسجل من نفس الشاشة (رجوع قماش).'] },

  { id: 's3', p: 0, t: 'أمر تشغيل جديد', who: ['المكتب'], perm: 'production.order.create',
    route: 'order-new', screen: 'الأوامر ← جديد', rpc: 'rpc_create_production_order', imp: ['سعر والتزام'],
    eff: 'أمر بحالة «مفتوح»: العميل + الموديل + الكمية + سعر القطعة + مراحل التشغيل.',
    next: 'أمر قص.',
    notes: ['السعر اللي بتكتبه هنا هو أساس فاتورة العميل.', 'تقدر تختار قالب مراحل جاهز بدل الكتابة كل مرة.'] },

  { id: 's4', p: 1, t: 'أمر قص', who: ['المكتب', 'المخزن'], perm: 'production.cutting.execute',
    route: 'cut-orders', screen: 'أوامر القص', rpc: 'rpc_execute_cutting', imp: ['مخزون'],
    eff: 'بيخصم القماش من العهدة، وبيولّد الشنط (البندلات) بالكميات — دي اللي بتتسلم للصنايعية.',
    next: 'تسليم الشنطة لصنايعي.',
    notes: ['غلط في القص بيتصلح بتصحيح القص مش بالحذف.'] },

  { id: 's5', p: 2, t: 'تسليم الشنطة لصنايعي', who: ['رئيس العمال'], perm: 'production.assignment.create',
    route: 'foreman', screen: 'تسليم واستلام', rpc: 'rpc_assign_bundle', imp: ['عهدة صنايعي'],
    eff: 'مهمة مفتوحة على اسم الصنايعي بالكمية. الباركود بيقرأ الشنطة بالكاميرا.',
    next: 'الصنايعي يفتح الشغل من «شغلي».',
    notes: ['لو الصنايعي مش موجود، التسليم يتلغي من نفس الشاشة.'] },

  { id: 's6', p: 2, t: 'الصنايعي يشتغل ويسلّم', who: ['الصنايعي'], perm: 'production.self_submit',
    route: 'my-work', screen: 'شغلي', rpc: 'rpc_submit_work', imp: ['أجور'],
    eff: 'بيبدأ الشغل ويسلّم الكمية. الأجر بيتحسب على الكمية المقبولة بس.',
    next: 'رئيس العمال يستلم أو يرفض.',
    notes: ['الصنايعي بيشوف شغله وأجره هو بس.'] },

  { id: 's7', p: 2, t: 'استلام الشغل أو رفضه', who: ['رئيس العمال'], perm: 'production.receive',
    route: 'foreman', screen: 'تسليم واستلام', rpc: 'rpc_receive_work', imp: ['أجور', 'تقدّم إنتاج'],
    eff: 'المقبول بيتسجل على الصنايعي وبيقدّم مرحلة التشغيل. المرفوض بيرجع له تاني.',
    next: 'لما المراحل تخلص، الأمر يتقفل.',
    notes: ['المرفوض لازم يكون له سبب — بيظهر في تقرير العيوب.'] },

  { id: 's8', p: 2, t: 'قفل أمر التشغيل', who: ['المكتب'], perm: 'production.order.close',
    route: 'orders', screen: 'أوامر التشغيل', rpc: 'rpc_close_production_order', imp: ['إنتاج جاهز'],
    eff: 'الأمر بيبقى «مكتمل»، والكمية الجاهزة هي اللي هتتسلم للعميل.',
    next: 'تسليم للعميل + فاتورة.',
    notes: ['لو الأمر اتلغى خالص ليه زرار إلغاء بسبب.'] },

  { id: 's9', p: 3, t: 'تسليم للعميل', who: ['المخزن', 'المكتب'], perm: 'production.delivery.create',
    route: 'orders', screen: 'الأمر ← تسليم', rpc: 'rpc_create_delivery', imp: ['مخزون'],
    eff: 'كمية بتخرج من العهدة، والمتاح للتسليم بيقل، وبيتسجل مستند تسليم برقمه.',
    next: 'فاتورة العميل.',
    notes: ['التسليم على أكتر من مرة مسموح — كل مرة مستند لوحده.'] },

  { id: 's10', p: 3, t: 'فاتورة العميل', who: ['المحاسب', 'المكتب'], perm: 'customer.invoice.create',
    route: 'customers', screen: 'العملاء ← فاتورة', rpc: 'rpc_create_invoice', imp: ['فلوس'],
    eff: 'مديونية على العميل + قيد في الحسابات. الكمية × سعر أمر التشغيل.',
    next: 'طباعة أو واتساب، وبعدها تحصيل.',
    notes: ['الفاتورة مش بتتعدّل — بتتلغي وتتعمل من جديد عشان الأثر يفضل واضح.'] },

  { id: 's11', p: 3, t: 'مرتجع من العميل', who: ['المخزن'], perm: 'production.delivery.return',
    route: 'orders', screen: 'الأمر ← مرتجع', rpc: 'rpc_create_customer_return', imp: ['مخزون', 'فلوس'], branch: true,
    eff: 'الكمية الراجعة بتتوزّع على ٣ مصائر: ترجع مخزن، أو إعادة تشغيل، أو هالك — ومديونية العميل بتتعدّل.',
    next: 'إعادة تشغيل (شنطة جديدة) أو إشعار دائن للعميل.',
    notes: ['المرتجع مش بيتمسح — بيتلغي بحركة عكسية.'] },

  { id: 's12', p: 4, t: 'تحصيل من العميل', who: ['المحاسب'], perm: 'customer.payment.create',
    route: 'accounts', screen: 'الخزنة والبنوك', rpc: 'rpc_record_payment', imp: ['فلوس'],
    eff: 'الفلوس بتدخل خزنة أو بنك، ومديونية العميل بتقل. الدفعة تتوزّع على أكتر من فاتورة.',
    next: 'تقارير الحسابات.',
    notes: ['الدفعة الغلط بتتلغي بسبب — الأثر بيفضل ظاهر.'] },

  { id: 's13', p: 4, t: 'مصروف وتوريد', who: ['المحاسب'], perm: 'expense.create',
    route: 'expenses', screen: 'المصروفات', rpc: 'rpc_record_expense', imp: ['فلوس'],
    eff: 'مصروف بيتخصم من الخزنة أو البنك وبيظهر في تقرير الأرباح.',
    next: '—',
    notes: ['المصروف بيتلغي بحركة عكسية.', 'تحويل بين خزنة وبنك من نفس الشاشة.'] },
];

const WF_SIDE = [
  { t: 'المشتريات والموردين', route: 'supplies', screen: 'المستلزمات', perm: 'inventory.receive',
    d: 'شراء مستلزمات بيدخل المخزن وبيزوّد مديونية المورد، والدفع بيقللها، والمرتجع بيرجّع البضاعة.' },
  { t: 'المخزن: تحويل وجرد', route: 'warehouse', screen: 'المخزن', perm: 'inventory.transfer',
    d: 'نقل بين المخازن وتسوية الجرد بالفرق الفعلي — كل حركة مسجلة باسم صاحبها.' },
  { t: 'الأجور والحضور', route: 'worker-pay', screen: 'صرف الأجور', perm: 'worker.payment.create',
    d: 'الصنايعي بالقطعة على الكمية المقبولة، والشهري مرة في الشهر، والحضور والغياب بيفرقوا في المستحق.' },
  { t: 'الماكينات والتوقفات', route: 'machines', screen: 'الماكينات', perm: 'machine.maintenance',
    d: 'تسجيل توقف الماكينة وصيانتها — عشان تعرف سبب تأخير الأوامر.' },
];

const WF_INSTALL = [
  { id: 'i1', t: 'أندرويد (كروم)', sub: '٣ خطوات', notes: [
    'افتح الموقع على كروم وسجّل دخولك.',
    'اضغط زرار «نزّل التطبيق على الموبايل» من القايمة ☰ — أو من نقط كروم ⋮ اختار «تثبيت التطبيق».',
    'هتلاقي أيقونة «المصنع» على الشاشة الرئيسية، افتحه منها على طول.'] },
  { id: 'i2', t: 'آيفون (سفاري)', sub: '٣ خطوات', notes: [
    'افتح الموقع على سفاري (مش كروم) وسجّل دخولك.',
    'اضغط زرار المشاركة ⬆ اللي تحت.',
    'اختار «إضافة إلى الشاشة الرئيسية» وبعدين «إضافة».'] },
  { id: 'i3', t: 'مسح الباركود بالكاميرا', sub: 'ملاحظة', notes: [
    'شغّال على كروم أندرويد.',
    'على الآيفون اكتب رقم الشنطة بإيدك أو استخدم قارئ باركود.'] },
];

/* شاشة شرح مش بوابة صلاحيات: لو قائمة الصلاحيات لسه ماتحمّلتش نعرض الكل. */
const wfLoaded = () => (META.granted || []).length > 0;

function wfCan(perm) {
  if (!perm || !wfLoaded()) return true;
  return can(perm);
}

/* تنفيذ = عنده صلاحية العملية · للعلم = شاشته بتفتح بس مش بينفّذ · مخفية = ملهوش علاقة. */
function wfState(step) {
  if (wfCan(step.perm)) return 'do';
  return canScreen(step.route) ? 'view' : 'none';
}

const wfShowAll = () => window.__wfShowAll === true;

function wfImpChips(list) {
  if (!list || !list.length) return '';
  const cls = (t) => (t === 'فلوس' ? 'is-money' : t === 'مخزون' ? 'is-stock' : '');
  return `<span class="wf-imp">${list.map((t) => `<i class="${cls(t)}">${esc(t)}</i>`).join('')}</span>`;
}

function wfDetail(s, view) {
  const link = canScreen(s.route)
    ? `<a class="btn btn-ghost btn-sm" href="#${s.route}">افتح ${esc(s.screen)}</a>`
    : '';
  const notes = s.notes.length
    ? `<ul>${s.notes.map((n) => `<li>${esc(n)}</li>`).join('')}</ul>`
    : '';
  return `<div class="wf-detail" id="wf-d-${s.id}" hidden>
    ${view ? '<p><b>للعلم:</b> مش من صلاحياتك تنفّذ الخطوة دي — بتظهر عشان تعرف مكانها في الدورة.</p>' : ''}
    <p>${esc(s.eff)}</p>
    <p><b>بعدها:</b> ${esc(s.next)}</p>
    ${notes ? `<p><b>خد بالك:</b></p>${notes}` : ''}
    <p class="rpc">الأمر في النظام: <span class="mono">${esc(s.rpc)}</span></p>
    ${link}
  </div>`;
}

function wfStepHtml(s, state) {
  const view = state === 'view';
  return `<div class="wf-item${s.branch ? ' is-branch' : ''}${view ? ' is-view' : ''}">
    <span class="wf-dot" aria-hidden="true"></span>
    <button type="button" class="wf-node" data-wf="${s.id}"
            aria-expanded="false" aria-controls="wf-d-${s.id}">
      <span class="wf-title">${esc(s.t)}</span>
      <span class="wf-who">${esc(s.who.join(' · '))}</span>
      ${wfImpChips(s.imp)}
      ${view ? '<span class="wf-imp"><i class="is-view">للعلم</i></span>' : ''}
    </button>
    ${wfDetail(s, view)}
  </div>`;
}

/* صيغة عربية سليمة للعدد: خطوة واحدة / خطوتين / ٣ خطوات / ١١ خطوة. */
const wfCount = (n) => (n === 1 ? 'خطوة واحدة' : n === 2 ? 'خطوتين' : n <= 10 ? `${n} خطوات` : `${n} خطوة`);

/* الخطوات اللي مش من شغله بتفضل ظاهرة كسطر باهت — يعرف مكانه في الدورة. */
function wfGhostHtml(steps) {
  return `<div class="wf-ghost">
    <span class="wf-dot" aria-hidden="true"></span>
    ${wfCount(steps.length)} مش من شغلك: ${steps.map((s) => esc(s.t)).join(' · ')}
  </div>`;
}

function wfCardInner() {
  const stateOf = Object.fromEntries(WF_STEPS.map((s) => [s.id, wfState(s)]));
  const mine = WF_STEPS.filter((s) => stateOf[s.id] === 'do');
  const viewed = WF_STEPS.filter((s) => stateOf[s.id] === 'view');
  const hidden = WF_STEPS.length - mine.length - viewed.length;
  const all = wfShowAll() || !hidden;
  const skipped = [];
  let body = '';

  WF_PHASES.forEach((ph, pi) => {
    const steps = WF_STEPS.filter((s) => s.p === pi);
    const visible = steps.filter((s) => all || stateOf[s.id] !== 'none');
    if (!visible.length) { skipped.push(ph.t); return; }
    body += `<div class="wf-phase"><span class="n">${pi + 1}</span>
      <span>${esc(ph.t)} <span class="sub">— ${esc(ph.s)}</span></span></div>`;
    let run = [];
    steps.forEach((s) => {
      if (all || stateOf[s.id] !== 'none') {
        if (run.length) { body += wfGhostHtml(run); run = []; }
        body += wfStepHtml(s, all ? 'do' : stateOf[s.id]);
      } else {
        run.push(s);
      }
    });
    if (run.length) body += wfGhostHtml(run);
  });

  const shown = all ? WF_STEPS : [...mine, ...viewed];
  if (!shown.length) {
    body = `<p class="wf-note">مفيش خطوات مسجّلة لصلاحياتك — اضغط «اعرض كل الخطوات» تشوف الدورة كاملة.</p>`;
  }
  const notes = [];
  if (skipped.length && shown.length) notes.push(`مراحل مش من شغلك: ${skipped.join(' · ')}.`);
  if (viewed.length && !all) notes.push(`${wfCount(viewed.length)} بتشوفها للعلم بس — شاشتها بتفتح لك بس مش من صلاحياتك تنفّذها.`);
  if (hidden && shown.length) notes.push('السطور الباهتة خطوات مش من صلاحياتك — بتظهر عشان تعرف مكانها في الدورة بس.');

  return `<div class="card-head">
      <h2>سير العملية</h2>
      <div class="wf-head-acts">
        <span class="hint">${all ? `${WF_STEPS.length} خطوة` : `خطواتك: ${mine.length} من ${WF_STEPS.length}`}</span>
        ${hidden ? `<button class="btn btn-ghost btn-sm" id="wfToggle" aria-pressed="${all}">
          ${all ? 'اعرض شغلي بس' : 'اعرض كل الخطوات'}</button>` : ''}
      </div>
    </div>
    <p class="hint">اضغط أي خطوة تشوف: مين بيعملها، إيه اللي بيتغير في المخزن والفلوس، وبعدها إيه.</p>
    <div class="wf-legend">
      <span><i></i> خطوة أساسية</span>
      ${shown.some((s) => s.branch) ? '<span><i class="is-branch"></i> مسار بديل</span>' : ''}
      ${shown.some((s) => (s.imp || []).includes('فلوس')) ? '<span><i class="is-money"></i> بتلمس فلوس</span>' : ''}
      ${!all && viewed.length ? '<span><i class="is-view"></i> للعلم (مش من صلاحياتك)</span>' : ''}
    </div>
    <div id="wfFlow" data-wf-flow>${body}</div>
    ${notes.map((n) => `<p class="wf-note">${esc(n)}</p>`).join('')}`;
}

function wfSideCard() {
  const items = WF_SIDE.filter((x) => wfCan(x.perm) || canScreen(x.route));
  if (!items.length) return '';
  const side = items.map((x) => `<p style="margin:0 0 8px">
      <b>${esc(x.t)}</b> — ${esc(x.d)}
      ${canScreen(x.route) ? ` <a href="#${x.route}">افتح ${esc(x.screen)}</a>` : ''}
    </p>`).join('');
  return `<section class="card">
    <h2 style="margin-top:0">مسارات مساندة</h2>
    <p class="hint">شغلها ماشي جنب المسار الأساسي:</p>
    ${side}
  </section>`;
}

function wfInstallCard() {
  const body = WF_INSTALL.map((x) => `<div class="wf-item">
      <span class="wf-dot" aria-hidden="true"></span>
      <button type="button" class="wf-node" data-wf="${x.id}"
              aria-expanded="false" aria-controls="wf-d-${x.id}">
        <span class="wf-title">${esc(x.t)}</span>
        <span class="wf-who">${esc(x.sub)}</span>
      </button>
      <div class="wf-detail" id="wf-d-${x.id}" hidden>
        <ol>${x.notes.map((n) => `<li>${esc(n)}</li>`).join('')}</ol>
      </div>
    </div>`).join('');
  return `<section class="card">
    <div class="card-head">
      <h2>نزّل التطبيق على الموبايل</h2>
      <span class="hint">اضغط نوع موبايلك</span>
    </div>
    <div data-wf-flow>${body}</div>
  </section>`;
}

function wfCards() {
  return `<section class="card" id="wfCard">${wfCardInner()}</section>
    ${wfSideCard()}
    ${wfInstallCard()}`;
}

function wfOpen(btn, flow) {
  const open = btn.getAttribute('aria-expanded') === 'true';
  flow.querySelectorAll('[data-wf][aria-expanded="true"]').forEach((b) => {
    b.setAttribute('aria-expanded', 'false');
    const d = b.parentElement.querySelector('.wf-detail');
    if (d) d.hidden = true;
  });
  if (open) return;
  btn.setAttribute('aria-expanded', 'true');
  const detail = btn.parentElement.querySelector('.wf-detail');
  if (detail) detail.hidden = false;
}

function bindWorkflow() {
  document.querySelectorAll('[data-wf-flow]').forEach((flow) => {
    if (flow.dataset.wfBound) return;
    flow.dataset.wfBound = '1';
    flow.addEventListener('click', (e) => {
      const btn = e.target.closest('[data-wf]');
      if (btn && flow.contains(btn)) wfOpen(btn, flow);
    });
  });
  const toggle = $('#wfToggle');
  if (toggle) {
    toggle.onclick = () => {
      window.__wfShowAll = !wfShowAll();
      $('#wfCard').innerHTML = wfCardInner();
      bindWorkflow();
    };
  }
}

function pageHelp() {
  app.innerHTML = `
    ${pageHead('المساعدة', 'إزاي تشتغل على السيستم — خطوة خطوة')}

    <div class="help-col">
    ${wfCards()}

    <section class="card">
      <h2>لو حاجة مش شغّالة</h2>
      <p class="hint">لو ظهر شريط أحمر «في بيانات ماتحمّلتش» اضغط «إعادة تحميل».</p>
      <p class="hint">لو الدخول بيقول «السيستم مش بيرد» يبقى المشكلة في النت أو السيرفر مش في كلمة السر.</p>
      <p class="hint" style="margin-bottom:0">أي رسالة خطأ بتقول السبب — اقراها قبل ما تعيد. وأي عملية اتعملت غلط ليها زرار «إلغاء» بسبب.</p>
    </section>
    </div>`;

  bindWorkflow();
}
