/*
   المساعدة
   ========================================================================== */

/* سير العملية: الخطوات زي ما هي في الشاشات والأوامر الفعلية.
   كل خطوة بتقول مين بيعملها وإيه اللي بتلمسه (مخزون/فلوس/أجور). */
const WF_PHASES = [
  { t: 'قبل ما يبدأ الشغل', s: 'عميل + قماش + أمر تشغيل' },
  { t: 'القص والتجهيز', s: 'أمر قص ← شنط' },
  { t: 'على الماكينات', s: 'تسليم ← شغل ← استلام' },
  { t: 'التسليم والفاتورة', s: 'خروج الشغل + مستحقات' },
  { t: 'الفلوس', s: 'تحصيل ومصروفات' },
];

const WF_STEPS = [
  { id: 's1', p: 0, t: 'عميل جديد', who: ['المكتب'], route: 'customers', screen: 'العملاء',
    rpc: 'rpc_create_customer', imp: ['حساب عميل'],
    eff: 'بيفتح للعميل حساب جاري برصيد صفر، وكل فاتورة ومرتجع بعد كده بيتسجلوا عليه.',
    next: 'استلام قماش العميل، أو على طول أمر تشغيل.',
    notes: ['الكود بيتولد تلقائي (CUS0001…) — مش بتكتبه.', 'لو العميل قديم دوّر عليه بدل ما تعمل واحد جديد.'] },

  { id: 's2', p: 0, t: 'استلام قماش / مستلزمات العميل', who: ['المخزن'], route: 'warehouse', screen: 'المخزن',
    rpc: 'rpc_receive_customer_fabric', imp: ['مخزون', 'عهدة عميل'],
    eff: 'القماش بيتسجل «أمانة عميل» — موجود في المخزن بس مش ملك المصنع، وبيترحّل مع أمر التشغيل.',
    next: 'أمر تشغيل جديد.',
    notes: ['الرجوع للعميل بيتسجل من نفس الشاشة (رجوع قماش).'] },

  { id: 's3', p: 0, t: 'أمر تشغيل جديد', who: ['المكتب'], route: 'order-new', screen: 'الأوامر ← جديد',
    rpc: 'rpc_create_production_order', imp: ['سعر والتزام'],
    eff: 'أمر بحالة «مفتوح»: العميل + الموديل + الكمية + سعر القطعة + مراحل التشغيل.',
    next: 'أمر قص.',
    notes: ['السعر اللي بتكتبه هنا هو أساس فاتورة العميل.', 'تقدر تختار قالب مراحل جاهز بدل الكتابة كل مرة.'] },

  { id: 's4', p: 1, t: 'أمر قص', who: ['المكتب', 'المخزن'], route: 'cut-orders', screen: 'أوامر القص',
    rpc: 'rpc_execute_cutting', imp: ['مخزون'],
    eff: 'بيخصم القماش من العهدة، وبيولّد الشنط (البندلات) بالكميات — دي اللي بتتسلم للصنايعية.',
    next: 'تسليم الشنطة لصنايعي.',
    notes: ['غلط في القص بيتصلح بتصحيح القص مش بالحذف.'] },

  { id: 's5', p: 2, t: 'تسليم الشنطة لصنايعي', who: ['رئيس العمال'], route: 'foreman', screen: 'تسليم واستلام',
    rpc: 'rpc_assign_bundle', imp: ['عهدة صنايعي'],
    eff: 'مهمة مفتوحة على اسم الصنايعي بالكمية. الباركود بيقرأ الشنطة بالكاميرا.',
    next: 'الصنايعي يفتح الشغل من «شغلي».',
    notes: ['لو الصنايعي مش موجود، التسليم يتلغي من نفس الشاشة.'] },

  { id: 's6', p: 2, t: 'الصنايعي يشتغل ويسلّم', who: ['الصنايعي'], route: 'my-work', screen: 'شغلي',
    rpc: 'rpc_submit_work', imp: ['أجور'],
    eff: 'بيبدأ الشغل ويسلّم الكمية. الأجر بيتحسب على الكمية المقبولة بس.',
    next: 'رئيس العمال يستلم أو يرفض.',
    notes: ['الصنايعي بيشوف شغله وأجره هو بس.'] },

  { id: 's7', p: 2, t: 'استلام الشغل أو رفضه', who: ['رئيس العمال'], route: 'foreman', screen: 'تسليم واستلام',
    rpc: 'rpc_receive_work', imp: ['أجور', 'تقدّم إنتاج'],
    eff: 'المقبول بيتسجل على الصنايعي وبيقدّم مرحلة التشغيل. المرفوض بيرجع له تاني.',
    next: 'لما المراحل تخلص، الأمر يتقفل.',
    notes: ['المرفوض لازم يكون له سبب — بيظهر في تقرير العيوب.'] },

  { id: 's8', p: 2, t: 'قفل أمر التشغيل', who: ['المكتب'], route: 'orders', screen: 'أوامر التشغيل',
    rpc: 'rpc_close_production_order', imp: ['إنتاج جاهز'],
    eff: 'الأمر بيبقى «مكتمل»، والكمية الجاهزة هي اللي هتتسلم للعميل.',
    next: 'تسليم للعميل + فاتورة.',
    notes: ['لو الأمر اتلغى خالص ليه زرار إلغاء بسبب.'] },

  { id: 's9', p: 3, t: 'تسليم للعميل', who: ['المخزن', 'المكتب'], route: 'orders', screen: 'الأمر ← تسليم',
    rpc: 'rpc_create_delivery', imp: ['مخزون'],
    eff: 'كمية بتخرج من العهدة، والمتاح للتسليم بيقل، وبيتسجل مستند تسليم برقمه.',
    next: 'فاتورة العميل.',
    notes: ['التسليم على أكتر من مرة مسموح — كل مرة مستند لوحده.'] },

  { id: 's10', p: 3, t: 'فاتورة العميل', who: ['المحاسب', 'المكتب'], route: 'customers', screen: 'العملاء ← فاتورة',
    rpc: 'rpc_create_invoice', imp: ['فلوس'],
    eff: 'مديونية على العميل + قيد في الحسابات. الكمية × سعر أمر التشغيل.',
    next: 'طباعة أو واتساب، وبعدها تحصيل.',
    notes: ['الفاتورة مش بتتعدّل — بتتلغي وتتعمل من جديد عشان الأثر يفضل واضح.'] },

  { id: 's11', p: 3, t: 'مرتجع من العميل', who: ['المخزن'], route: 'orders', screen: 'الأمر ← مرتجع',
    rpc: 'rpc_create_customer_return', imp: ['مخزون', 'فلوس'], branch: true,
    eff: 'الكمية الراجعة بتتوزّع على ٣ مصائر: ترجع مخزن، أو إعادة تشغيل، أو هالك — ومديونية العميل بتتعدّل.',
    next: 'إعادة تشغيل (شنطة جديدة) أو إشعار دائن للعميل.',
    notes: ['المرتجع مش بيتمسح — بيتلغي بحركة عكسية.'] },

  { id: 's12', p: 4, t: 'تحصيل من العميل', who: ['المحاسب'], route: 'accounts', screen: 'الخزنة والبنوك',
    rpc: 'rpc_record_payment', imp: ['فلوس'],
    eff: 'الفلوس بتدخل خزنة أو بنك، ومديونية العميل بتقل. الدفعة تتوزّع على أكتر من فاتورة.',
    next: 'تقارير الحسابات.',
    notes: ['الدفعة الغلط بتتلغي بسبب — الأثر بيفضل ظاهر.'] },

  { id: 's13', p: 4, t: 'مصروف وتوريد', who: ['المحاسب'], route: 'expenses', screen: 'المصروفات',
    rpc: 'rpc_record_expense', imp: ['فلوس'],
    eff: 'مصروف بيتخصم من الخزنة أو البنك وبيظهر في تقرير الأرباح.',
    next: '—',
    notes: ['المصروف بيتلغي بحركة عكسية.', 'تحويل بين خزنة وبنك من نفس الشاشة.'] },
];

const WF_SIDE = [
  { t: 'المشتريات والموردين', route: 'supplies', screen: 'المستلزمات',
    d: 'شراء مستلزمات بيدخل المخزن وبيزوّد مديونية المورد، والدفع بيقللها، والمرتجع بيرجّع البضاعة.' },
  { t: 'المخزن: تحويل وجرد', route: 'warehouse', screen: 'المخزن',
    d: 'نقل بين المخازن وتسوية الجرد بالفرق الفعلي — كل حركة مسجلة باسم صاحبها.' },
  { t: 'الأجور والحضور', route: 'worker-pay', screen: 'صرف الأجور',
    d: 'الصنايعي بالقطعة على الكمية المقبولة، والشهري مرة في الشهر، والحضور والغياب بيفرقوا في المستحق.' },
  { t: 'الماكينات والتوقفات', route: 'machines', screen: 'الماكينات',
    d: 'تسجيل توقف الماكينة وصيانتها — عشان تعرف سبب تأخير الأوامر.' },
];

function wfImpChips(list) {
  if (!list || !list.length) return '';
  const cls = (t) => (t === 'فلوس' ? 'is-money' : t === 'مخزون' ? 'is-stock' : '');
  return `<span class="wf-imp">${list.map((t) => `<i class="${cls(t)}">${esc(t)}</i>`).join('')}</span>`;
}

function wfDetail(s) {
  const link = canScreen(s.route)
    ? `<a class="btn btn-ghost btn-sm" href="#${s.route}">افتح ${esc(s.screen)}</a>`
    : '';
  const notes = s.notes.length
    ? `<ul>${s.notes.map((n) => `<li>${esc(n)}</li>`).join('')}</ul>`
    : '';
  return `<div class="wf-detail" id="wf-d-${s.id}" hidden>
    <p>${esc(s.eff)}</p>
    <p><b>بعدها:</b> ${esc(s.next)}</p>
    ${notes ? `<p><b>خد بالك:</b></p>${notes}` : ''}
    <p class="rpc">الأمر في النظام: <span class="mono">${esc(s.rpc)}</span></p>
    ${link}
  </div>`;
}

function wfCard() {
  let body = '';
  WF_PHASES.forEach((ph, pi) => {
    body += `<div class="wf-phase"><span class="n">${pi + 1}</span>
      <span>${esc(ph.t)} <span class="sub">— ${esc(ph.s)}</span></span></div>`;
    WF_STEPS.filter((s) => s.p === pi).forEach((s) => {
      body += `<div class="wf-item${s.branch ? ' is-branch' : ''}">
        <span class="wf-dot" aria-hidden="true"></span>
        <button type="button" class="wf-node" data-wf="${s.id}"
                aria-expanded="false" aria-controls="wf-d-${s.id}">
          <span class="wf-title">${esc(s.t)}</span>
          <span class="wf-who">${esc(s.who.join(' · '))}</span>
          ${wfImpChips(s.imp)}
        </button>
        ${wfDetail(s)}
      </div>`;
    });
  });

  const side = WF_SIDE.map((x) => `<p style="margin:0 0 8px">
      <b>${esc(x.t)}</b> — ${esc(x.d)}
      ${canScreen(x.route) ? ` <a href="#${x.route}">افتح ${esc(x.screen)}</a>` : ''}
    </p>`).join('');

  return `<section class="card">
    <div class="card-head">
      <h2>سير العملية</h2>
      <span class="hint">٥ مراحل · ١٣ خطوة</span>
    </div>
    <p class="hint">اضغط أي خطوة تشوف: مين بيعملها، إيه اللي بيتغير في المخزن والفلوس، وبعدها إيه.</p>
    <div class="wf-legend">
      <span><i></i> خطوة أساسية</span>
      <span><i class="is-branch"></i> مسار بديل</span>
      <span><i class="is-money"></i> بتلمس فلوس</span>
    </div>
    <div id="wfFlow">${body}</div>
  </section>

  <section class="card">
    <h2 style="margin-top:0">مسارات مساندة</h2>
    <p class="hint">شغلها ماشي جنب المسار الأساسي:</p>
    ${side}
  </section>`;
}

function bindWorkflow() {
  const flow = $('#wfFlow');
  if (!flow) return;
  flow.addEventListener('click', (e) => {
    const btn = e.target.closest('[data-wf]');
    if (!btn || !flow.contains(btn)) return;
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
  });
}

function pageHelp() {
  const step = (n, t) => `<li style="display:flex;gap:8px;margin-bottom:6px">
    <b class="chip chip-open" style="flex:0 0 22px;justify-content:center">${n}</b>
    <span>${t}</span></li>`;

  app.innerHTML = `
    ${pageHead('المساعدة', 'إزاي تشتغل على السيستم — خطوة خطوة')}

    <div class="help-col">
    ${wfCard()}

    <section class="card">
      <h2>نزّل التطبيق على الموبايل</h2>
      <b>أندرويد (كروم)</b>
      <ol style="list-style:none;padding:0;margin:8px 0 14px">
        ${step(1, 'افتح الموقع على كروم وسجّل دخولك.')}
        ${step(2, 'اضغط زرار «نزّل التطبيق على الموبايل» من القايمة ☰ — أو من نقط كروم الـ ⋮ اختار «تثبيت التطبيق».')}
        ${step(3, 'هتلاقي أيقونة «المصنع» على الشاشة الرئيسية، افتحه منها على طول.')}
      </ol>
      <b>آيفون (سفاري)</b>
      <ol style="list-style:none;padding:0;margin:8px 0 0">
        ${step(1, 'افتح الموقع على سفاري (مش كروم) وسجّل دخولك.')}
        ${step(2, 'اضغط زرار المشاركة ⬆ اللي تحت.')}
        ${step(3, 'اختار «إضافة إلى الشاشة الرئيسية» وبعدين «إضافة».')}
      </ol>
      <p class="hint" style="margin-bottom:0">مسح الباركود بالكاميرا شغّال على كروم أندرويد. على الآيفون اكتب رقم الشنطة بإيدك أو استخدم قارئ باركود.</p>
    </section>

    <section class="card">
      <h2>رئيس العمال: تسليم واستلام الشغل</h2>
      <b>تسليم شنطة لصنايعي</b>
      <ol style="list-style:none;padding:0;margin:8px 0 14px">
        ${step(1, 'افتح «تسليم واستلام» واكتب كود الشنطة (زي <b class="mono">NM0001</b>) أو اضغط «امسح بالكاميرا».')}
        ${step(2, 'السيستم بيقولك العملية الجاية وعدد القطع. اختار المرحلة والصنايعي.')}
        ${step(3, 'اضغط «سلّم الشنطة». الشنطة بقت مع الصنايعي ده لحد ما تستلمها منه.')}
      </ol>
      <b>استلام الشغل</b>
      <ol style="list-style:none;padding:0;margin:8px 0 14px">
        ${step(1, 'امسح نفس الشنطة. هيظهر «تسليم الشغل» وفيه عدد القطع.')}
        ${step(2, 'اكتب المقبول والمرفوض والإعادة — لازم مجموعهم يساوي اللي اتسلّم.')}
        ${step(3, 'لو فيه مرفوض، اكتب سببه (خياطة، قص، بقعة…) — ده بيطلع في تقرير العيوب.')}
        ${step(4, 'اضغط «استلام الشغل». الأجر بيتحسب للصنايعي على المقبول بس.')}
      </ol>
      <p class="hint"><b>استلام سريع ⚡:</b> شغّله من زرار رئيس العمال علشان يظهر تأكيد مختصر يقبل كامل كمية الشنطة بضغطة واحدة. لو فيه مرفوض أو إعادة، أوقفه واستخدم الاستلام التفصيلي.</p>
      <p class="hint"><b>من غير نت:</b> كمّل عادي — العمليات بتتسجّل على الموبايل وبتتبعت لوحدها أول ما النت يرجع.</p>
      ${gate('production.assignment.create',
        '<a class="btn btn-ghost" href="#foreman">افتح تسليم واستلام</a>')}
    </section>

    <section class="card">
      <h2>أمر تشغيل جديد</h2>
      <ol style="list-style:none;padding:0;margin:0 0 12px">
        ${step(1, '«أوامر التشغيل» ← «أمر جديد»: اختار العميل والموديل وسعر القطعة وعدد القطع.')}
        ${step(2, 'اختار قالب المراحل (قميص، بنطلون…) — تقدر تعدّل الأسعار للأمر ده بس.')}
        ${step(3, 'بعد الإنشاء: «قص وعمل شنط» — اكتب المقاسات والألوان واضغط «تطبيق»، وبعدين الكميات وكمية الشنطة.')}
        ${step(4, 'بعدها تبويب «الشنط» واطبع الليبلات.')}
      </ol>
      <p class="hint"><b>من غير نت:</b> لو صفحة الأمر اتفتحت قبل كده على الجهاز تقدر تقص عادي، والقص بيتبعت لما النت يرجع — أكواد الشنط والليبلات بتطلع بعدها.</p>
      ${gate('production.order.create',
        '<a class="btn btn-ghost" href="#order-new">أمر جديد</a>')}
      ${gate('production.order.view',
        '<a class="btn btn-ghost" href="#templates">قوالب المراحل</a>')}
    </section>

    <section class="card">
      <h2>القبض الأسبوعي</h2>
      <ol style="list-style:none;padding:0;margin:0">
        ${step(1, 'افتح ملف الصنايعي ← «صرف الأجور» واختار الأسبوع (سبت لحد جمعة).')}
        ${step(2, 'راجع الحساب: الشغل والسلف والخصومات والصافي.')}
        ${step(3, 'اختار الخزنة واضغط «تم القبض». لو اتصرف غلط: «إلغاء القبض» من القايمة تحت بسبب.')}
      </ol>
    </section>

    <section class="card">
      <h2>لو حاجة مش شغّالة</h2>
      <p class="hint">لو ظهر شريط أحمر «في بيانات ماتحمّلتش» اضغط «إعادة تحميل».</p>
      <p class="hint">لو الدخول بيقول «السيستم مش بيرد» يبقى المشكلة في النت أو السيرفر مش في كلمة السر.</p>
      <p class="hint" style="margin-bottom:0">أي رسالة خطأ بتقول السبب — اقراها قبل ما تعيد. وأي عملية اتعملت غلط ليها زرار «إلغاء» بسبب.</p>
    </section>
    </div>`;

  bindWorkflow();
}
