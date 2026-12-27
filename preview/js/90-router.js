/*
   الراوتر
   ========================================================================== */
const ROUTES = {
  home: pageHome,
  'my-work': async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('my-work');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageMyWork();
  },
  foreman: pageForeman,
  orders: pageOrders, 'order-new': pageOrderNew,
  'cut-orders': pageCutOrders,
  templates: pageTemplates, warehouse: pageWarehouse, customers: pageCustomers,
  suppliers: pageSuppliers,
  workers: async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('workers');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageWorkers();
  },
  accounts: async () => {
    const expected = (location.hash || '#home').slice(1);
    loading();
    await ensureScreenModule('accounts');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageAccounts();
  },
  expenses: async () => {
    const expected = (location.hash || '#home').slice(1);
    loading();
    await ensureScreenModule('expenses');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageExpenses();
  },
  'worker-pay': async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('worker-pay');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageWorkerPay();
  },
  supplies: async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('supplies');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageSupplies();
  },
  'supplies-admin': async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('supplies');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageSuppliesAdmin();
  },
  machines: pageMachines, machine: pageMachines, analytics: pageAnalytics,
  reports: pageReports, users: pageUsers, import: pageImport,
  audit: async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('audit');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageAudit();
  },
  errors: async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('audit');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageErrors();
  },
  deleted: async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('audit');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageDeleted();
  },
  settings: async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('settings');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageSettings();
  },
  help: pageHelp,
};

const NAV_KEYS = new Set(NAV.flatMap((g) => g.items.map((i) => i.key)));

/* The sidebar hides what you cannot open, but the hash is still typeable. Without
   this map `#accounts` would render the cash screen for a foreman — the links
   being hidden is not a permission check. Screens reached from another screen
   inherit that screen's permission, so they are listed here too. */
const ROUTE_PERM = {
  home: 'dashboard.view',
  foreman: 'production.assignment.create',
  orders: 'production.order.view',
  'order-new': 'production.order.create',
  order: 'production.order.view',
  'cut-orders': 'production.order.view',
  'cut-order': 'production.order.view',
  templates: 'production.order.view',
  warehouse: 'inventory.view',
  supplies: 'inventory.view',
  'supplies-admin': 'inventory.item.manage',
  'my-work': 'production.self_assign',
  customers: 'customer.view',
  customer: 'customer.view',
  suppliers: 'supplier.view',
  workers: 'employee.view',
  worker: 'employee.view',
  'worker-pay': 'worker.payment.create',
  accounts: 'account.view',
  expenses: 'expense.view',
  machines: 'machine.view',
  machine: 'machine.view',
  analytics: 'reports.view',
  reports: 'reports.view',
  users: 'system.user.manage',
  import: 'system.user.manage',
  settings: 'system.settings.manage',
  audit: 'audit.view', deleted: 'audit.view',
  errors: 'audit.view',
};

/* A blocked screen says so and offers a way back, rather than a blank page or a
   silent redirect that looks like a broken link. */
function deniedPage(key) {
  return `<h1>${esc((NAV.flatMap((g) => g.items).find((i) => i.key === key) || {}).label || 'الصفحة')}</h1>
    <div class="card"><div class="err">مالكش صلاحية تدخل الصفحة دي.
      لو محتاجها كلّم مدير النظام.</div>
      <a class="btn btn-ghost" href="#home" style="margin-top:10px">رجوع للرئيسية</a></div>`;
}

const __screenModulePromises = new Map();

function ensureScreenModule(key) {
  const moduleKey = key === 'supplies-admin' ? 'supplies' : key;
  const src = window.__lazyScreenModules && window.__lazyScreenModules[moduleKey];
  const ready = moduleKey === 'accounts'
    ? typeof window.pageAccounts === 'function'
    : moduleKey === 'expenses'
      ? typeof window.pageExpenses === 'function'
      : moduleKey === 'workers'
        ? typeof window.pageWorkers === 'function' && typeof window.pageWorker === 'function'
        : moduleKey === 'my-work'
          ? typeof window.pageMyWork === 'function'
          : moduleKey === 'worker-pay'
            ? typeof window.pageWorkerPay === 'function'
            : moduleKey === 'supplies'
              ? typeof window.pageSupplies === 'function' && typeof window.pageSuppliesAdmin === 'function'
              : moduleKey === 'audit'
                ? ['pageAudit', 'pageErrors', 'pageDeleted'].every((fn) => typeof window[fn] === 'function')
                : false;
  if (ready) return Promise.resolve();
  if (!src) return Promise.reject(new Error('E_SCREEN_MODULE|ملف الشاشة غير مهيأ'));
  if (__screenModulePromises.has(moduleKey)) return __screenModulePromises.get(moduleKey);
  const promise = new Promise((resolve, reject) => {
    const script = document.createElement('script');
    script.src = src;
    script.async = false;
    script.onload = () => resolve();
    script.onerror = () => {
      __screenModulePromises.delete(moduleKey);
      reject(new Error('E_SCREEN_MODULE|تعذر تحميل الشاشة. تحقق من الاتصال ثم أعد المحاولة'));
    };
    document.head.appendChild(script);
  });
  __screenModulePromises.set(moduleKey, promise);
  return promise;
}

function route() {
  const hash = (location.hash || '#home').slice(1);
  const sameRoute = window.__lastRouteHash === hash;
  const previousScrollY = window.scrollY || 0;
  window.__lastRouteHash = hash;
  stopScan();
  /* الاستلام السريع بيشتغل في شاشة رئيس العمال بس — مغادرة الشاشة بتقفله
     تلقائيًا عشان ما يفضلش شغّال بالغلط في الخلفية (03-foreman.js). */
  if (typeof resetQuickReceiveOnLeave === 'function') resetQuickReceiveOnLeave();
  const [key, param, sub] = hash.split('/');

  // العامل الذي لا يملك لوحة المدير يبدأ مباشرةً من شاشة شغله الشخصية.
  if (key === 'home' && !can('dashboard.view') && can('production.self_assign')) {
    location.replace('#my-work');
    return;
  }

  let navKey = key;
  if (key === 'order' || key === 'order-new' || key === 'templates') navKey = 'orders';
  if (key === 'cut-orders' || key === 'cut-order') navKey = 'orders';
  if (key === 'my-work') navKey = 'my-work';
  if (key === 'customer') navKey = 'customers';
  if (key === 'worker') navKey = 'workers';
  if (key === 'machine') navKey = 'machines';
  renderShell(NAV_KEYS.has(navKey) ? navKey : key);

  $('#sidebar').classList.remove('open');
  $('#scrim').classList.remove('on');

  /* شاشة «شغلي» خدمة ذاتية للصنايعي فقط. صلاحية superuser لا تنشئ
     بطاقة موظف ولا تجعل المدير صاحب شغل؛ دوال قاعدة البيانات تشترط الربط أيضًا. */
  if (key === 'my-work' && !PROFILE?.employee_id) {
    app.innerHTML = `<h1>شغلي</h1>
      <div class="card"><div class="note">الشاشة دي مخصصة لحساب الصنايعي المرتبط ببطاقة موظف. حسابك الإداري مش محتاج ربط بصنايعي.</div>
      <a class="btn btn-ghost" href="#home" style="margin-top:10px">رجوع للرئيسية</a></div>`;
    return;
  }

  if (!canScreen(key)) { app.innerHTML = deniedPage(key); return; }

  const need = ROUTE_PERM[key];
  if (need && !can(need)) { app.innerHTML = deniedPage(key); return; }

  let run = ROUTES[key];
  if (key === 'order' && param) run = () => pageOrder(param, sub);
  if (key === 'cut-order' && param) run = () => pageCutOrder(param);
  if (key === 'customer' && param) run = () => pageCustomer(param, sub);
  if (key === 'worker' && param) run = async () => {
    const expected = (location.hash || '#home').slice(1);
    loading(); await ensureScreenModule('workers');
    if ((location.hash || '#home').slice(1) !== expected) return;
    return window.pageWorker(param);
  };
  if (key === 'machine' && param) run = () => pageMachine(param);
  if (key === 'reports' && param) window.__report = param;

  if (!run) { app.innerHTML = '<div class="err">الصفحة مش موجودة</div>'; return; }
  Promise.resolve().then(run).then(foldHeadings).then(() => {
    // Realtime refreshes rerender the active screen; keep the user's reading
    // position instead of unexpectedly jumping to the top.
    if (sameRoute) window.scrollTo(0, previousScrollY);
  }).catch(fail);
}

/* المرجع بيحط عنوان كل قسم جوه الكارت بتاعه، وإحنا كنا بنطلعه برّا.
   التمريرة دي بتنقل أي <h2> عائم لجوه الكارت اللي بعده عشان الشكل يطابق
   من غير ما نلمس ٣٥ موضع رسم. */
function foldHeadings() {
  [...app.children].forEach((el) => {
    if (el.tagName !== 'H2' || el.dataset.folded) return;
    /* العنوان ممكن يفصله عن الكارت سطر توضيحي — بنشيله معاه. */
    const between = [];
    let next = el.nextElementSibling;
    while (next && next.tagName === 'P' && next.classList.contains('hint')) {
      between.push(next);
      next = next.nextElementSibling;
    }
    if (!next || !(next.classList.contains('card') || next.classList.contains('tbl-wrap'))) return;
    if (next.querySelector('.card-head')) { el.remove(); return; }
    const head = document.createElement('div');
    head.className = 'card-head';
    el.removeAttribute('style');
    head.appendChild(el);
    next.insertBefore(head, next.firstChild);
    between.forEach((hint) => {
      hint.removeAttribute('style');
      hint.classList.add('card-hint');
      next.insertBefore(hint, head.nextSibling);
    });
    if (next.classList.contains('tbl-wrap')) next.classList.add('has-head');
  });
}

window.addEventListener('hashchange', route);

/* ---------------------------------------------------------------------------
   إعادة الرسم عند وصول حدث فوري

   الوصول لحدث مش معناه إن الشاشة الحالية محتاجاه. الخريطة دي بتقول أي شاشة
   بتعتمد على أي إشارة، فحدث وهو واقف على «المصروفات» مش بيعمل حاجة — وده اللي
   يخلي المزامنة رخيصة بدل ما تكون إعادة تحميل مستمرة. أي شاشة مش مذكورة هنا
   مش هتتحدث تلقائيًا، وده مقصود: أسوأ من إنها تفضل زي ما هي إنها تعيد الرسم
   وهي في نص إدخال.

   الاشتراك في floor_signals بس (هجرة 0044). الجداول اللي فيها أجور محجوبة عن
   الصنايعي بـRLS، وRealtime مابيبعتش صف مش مسموح للمشترك يقراه — فالاشتراك
   فيها كان بيدي الصنايعي اتصال ناجح وصفر أحداث. الإشارة مابتنقلش بيانات،
   فالشاشة بتعيد القراءة من الـRPC بتاعها، وهو اللي بيقرر كل واحد يشوف إيه.
   --------------------------------------------------------------------------- */
const SCREEN_TABLES = {
  'my-work':  ['floor_signals'],
  foreman:    ['floor_signals'],
  home:       ['floor_signals'],
  orders:     ['floor_signals'],
  order:      ['floor_signals'],
  analytics:  ['floor_signals'],
  reports:    ['floor_signals'],
};

/* حدث ممكن يوصل وإحنا لسه بنرسم — الرسم المتزامن بيمسح الشاشة اللي تحتها. */
let redrawing = false;

/* هل فيه حاجة المستخدم بيكتبها دلوقتي؟ نافذة مفتوحة أو خانة فيها قيمة.
   إعادة الرسم في الحالة دي بتمسح الكتابة، واللي بيضيع أكتر من اللي بيكسب. */
function editingNow() {
  if (document.querySelector('.mask')) return true;
  const el = document.activeElement;
  if (el && /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName)) return true;
  return false;
}

window.OB.onRealtime = (tables) => {
  const invalidate = () => {
    if (window.OB && OB.invalidate) OB.invalidate();
  };

  /* A notification can arrive while another screen is open. Invalidate the
     shared read cache even when the current screen is unrelated, otherwise a
     later navigation can reuse data that changed on the other device. */
  if (redrawing) { invalidate(); return; }

  const key = (location.hash || '#home').slice(1).split('/')[0];
  const watched = SCREEN_TABLES[key];

  /* 'resync' means the socket rejoined after a gap. It is not proof that the
     visible screen is stale, so invalidate without destroying an active edit. */
  if (tables.includes('resync')) {
    invalidate();
    return;
  }

  const relevant = !!watched && tables.some((t) => watched.includes(t));
  if (!relevant) {
    invalidate();
    return;
  }

  /* The current tab invalidates after its own writes. Other devices use this
     event to refresh the visible screen. Never redraw while a user is editing. */
  if (editingNow()) {
    invalidate();
    return;
  }

  redrawing = true;
  invalidate();
  Promise.resolve()
    .then(route)
    .catch((e) => { try { fail(e); } catch (_) { /* screen was closed */ } })
    .finally(() => { redrawing = false; });
};

/* الأخطاء اللي بتحصل جوه مستمعي الأحداث (زي onclick) مش بتمر على الراوتر،
   فبتفضل صامتة والمستخدم بيشوف زرار مش بيعمل حاجة. هنا بنحوّلها لتنبيه. */
window.addEventListener('unhandledrejection', (ev) => {
  ev.preventDefault();
  notifyErr(humanError(ev.reason));
});
window.addEventListener('error', (ev) => {
  if (ev.target && ev.target !== window) return;   // أخطاء تحميل الصور مش بتاعتنا
  const e = ev.error;
  const known = e && e.message && ERRORS[String(e.message).split('|')[0]];
  notifyErr(known ? humanError(e) : 'حصل خطأ غير متوقع. حدّث الصفحة وحاول تاني');
});

/* انتهاء refresh token يعني إن الجلسة لم تعد قابلة للاستعادة. أوقف الاتصال
   الفوري وأعد المستخدم لشاشة الدخول بدل ترك الشاشات في حالة نصف متصلة. */
window.addEventListener('ob:session-expired', () => {
  if (OB.realtime) OB.realtime.stop();
  PROFILE = null;
  META = { stages: [], accounts: [], permissions: [], roles: [], granted: [], is_superuser: false };
  document.body.classList.add('auth-locked');
  renderLogin();
});

$('#menuBtn').onclick = () => {
  $('#sidebar').classList.add('open');
  $('#scrim').classList.add('on');
};
$('#scrim').onclick = () => {
  $('#sidebar').classList.remove('open');
  $('#scrim').classList.remove('on');
};

/* On touch screens, an inward horizontal swipe from either screen edge
   opens the RTL drawer. Swiping right while it is open closes it. The
   edge band is wide (56–96px) so the gesture is easy to catch without
   starting inside the OS edge-gesture strip; vertical scrolling and
   horizontal table scrolling are ignored, and a modal on screen wins. */
let drawerTouchStart = null;
document.addEventListener('touchstart', (e) => {
  const touch = e.touches?.length === 1 ? e.touches[0] : null;
  drawerTouchStart = touch ? { x: touch.clientX, y: touch.clientY, target: e.target } : null;
}, { passive: true });
document.addEventListener('touchend', (e) => {
  const start = drawerTouchStart;
  const touch = e.changedTouches?.[0];
  drawerTouchStart = null;
  if (!start || !touch || innerWidth > 1023) return;

  const dx = touch.clientX - start.x;
  const dy = touch.clientY - start.y;
  if (Math.abs(dx) < 48 || Math.abs(dx) < Math.abs(dy) * 1.35) return;

  const sidebar = $('#sidebar');
  const scrim = $('#scrim');
  if (!sidebar || !scrim) return;
  const isOpen = sidebar.classList.contains('open');
  const edgeZone = Math.min(96, Math.max(56, Math.round(innerWidth * 0.16)));
  const fromRightEdge = start.x >= innerWidth - edgeZone;
  const fromLeftEdge = start.x <= edgeZone;
  const modalOpenNow = !!document.querySelector('.mask,.photo-preview-mask');
  const inTable = !!(start.target && start.target.closest && start.target.closest('.tbl-wrap'));

  if (!isOpen && !modalOpenNow && !inTable && ((fromRightEdge && dx < 0) || (fromLeftEdge && dx > 0))) {
    sidebar.classList.add('open');
    scrim.classList.add('on');
  } else if (isOpen && dx > 0) {
    sidebar.classList.remove('open');
    scrim.classList.remove('on');
  }
}, { passive: true });
document.addEventListener('click', (e) => {
  if (e.target.closest('[data-menu-open]')) {
    $('#sidebar').classList.add('open');
    $('#scrim').classList.add('on');
    return;
  }
  const btn = e.target.closest('[data-go]');
  if (btn) go('#' + btn.dataset.go);
});

/* تشغيل — مفيش شاشة تظهر قبل الدخول. */
const boot = async () => {
  if (!OB.currentUser()) { await paintBrandFromCache(); renderLogin(); return; }
  try {
    await OB.refreshIfNeeded();
    const [m, p] = await Promise.all([
      meta(),
      rpc('rpc_my_permissions').catch(() => []),
      loadBrand(),
    ]);
    PROFILE = m.profile || null;
    META = {
      stages: m.stages || [], accounts: m.accounts || [], permissions: m.permissions || [], roles: m.roles || [],
      reasons: m.reasons || [],
      granted: p || [], is_superuser: !!m.is_superuser,
    };
    STAGE_NAMES = Object.fromEntries(META.stages.map((x) => [x.code, x.name_ar]));
    REASON_NAMES = Object.fromEntries(META.reasons.map((x) => [x.code, x.name_ar]));
    document.body.classList.remove('auth-locked');
    route();
    /* بعد الرسم الأول، عشان لو الاتصال نجح فورًا الشاشة تكون موجودة أصلًا. */
    if (OB.realtime) OB.realtime.start();
  } catch (e) {
    if (String(e.message || '').startsWith('E_NO_SESSION') || e.status === 401) {
      OB.signOut();
      renderLogin();
    } else {
      app.innerHTML = '<div class="err">تعذر تحميل البيانات: ' + esc(e.message) + '</div>';
    }
  }
};

boot();
