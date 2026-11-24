   الراوتر
   ========================================================================== */
const ROUTES = {
  home: pageHome, 'my-work': pageMyWork, foreman: pageForeman,
  orders: pageOrders, 'order-new': pageOrderNew,
  templates: pageTemplates, warehouse: pageWarehouse, customers: pageCustomers,
  suppliers: pageSuppliers,
  workers: pageWorkers, accounts: pageAccounts, expenses: pageExpenses,
  supplies: pageSupplies, 'supplies-admin': pageSuppliesAdmin,
  machines: pageMachines, machine: pageMachines, analytics: pageAnalytics,
  reports: pageReports, users: pageUsers, import: pageImport, audit: pageAudit,
  errors: pageErrors,
  help: pageHelp,
};

const NAV_KEYS = new Set(NAV.flatMap((g) => g.items.map((i) => i.key)));

/* The sidebar hides what you cannot open, but the hash is still typeable. Without
   this map `#accounts` would render the cash screen for a foreman — the links
   being hidden is not a permission check. Screens reached from another screen
   inherit that screen's permission, so they are listed here too. */
const ROUTE_PERM = {
  foreman: 'production.assignment.create',
  orders: 'production.order.view',
  'order-new': 'production.order.create',
  order: 'production.order.view',
  templates: 'production.order.view',
  warehouse: 'inventory.view',
  supplies: 'inventory.view',
  'supplies-admin': 'inventory.view',
  'my-work': 'production.self_assign',
  customers: 'customer.view',
  customer: 'customer.view',
  suppliers: 'supplier.view',
  workers: 'employee.view',
  worker: 'employee.view',
  accounts: 'account.view',
  expenses: 'expense.view',
  machines: 'machine.view',
  machine: 'machine.view',
  analytics: 'reports.view',
  reports: 'reports.view',
  users: 'system.user.manage',
  import: 'system.user.manage',
  audit: 'audit.view',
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

function route() {
  stopScan();
  const hash = (location.hash || '#home').slice(1);
  const [key, param, sub] = hash.split('/');

  let navKey = key;
  if (key === 'order' || key === 'order-new' || key === 'templates') navKey = 'orders';
  if (key === 'my-work') navKey = 'my-work';
  if (key === 'customer') navKey = 'customers';
  if (key === 'worker') navKey = 'workers';
  if (key === 'machine') navKey = 'machines';
  renderShell(NAV_KEYS.has(navKey) ? navKey : key);

  $('#sidebar').classList.remove('open');
  $('#scrim').classList.remove('on');

  const need = ROUTE_PERM[key];
  if (need && !can(need)) { app.innerHTML = deniedPage(key); return; }

  let run = ROUTES[key];
  if (key === 'order' && param) run = () => pageOrder(param, sub);
  if (key === 'customer' && param) run = () => pageCustomer(param, sub);
  if (key === 'worker' && param) run = () => pageWorker(param);
  if (key === 'machine' && param) run = () => pageMachine(param);
  if (key === 'reports' && param) window.__report = param;

  if (!run) { app.innerHTML = '<div class="err">الصفحة مش موجودة</div>'; return; }
  Promise.resolve().then(run).then(foldHeadings).catch(fail);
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

$('#menuBtn').onclick = () => {
  $('#sidebar').classList.add('open');
  $('#scrim').classList.add('on');
};
$('#scrim').onclick = () => {
  $('#sidebar').classList.remove('open');
  $('#scrim').classList.remove('on');
};
document.addEventListener('click', (e) => {
  const btn = e.target.closest('[data-go]');
  if (btn) go('#' + btn.dataset.go);
});

/* تشغيل — مفيش شاشة تظهر قبل الدخول. */
const boot = async () => {
  if (!OB.currentUser()) { renderLogin(); return; }
  try {
    await OB.refreshIfNeeded();
    const [m, p] = await Promise.all([
      meta(),
      rpc('rpc_my_permissions').catch(() => []),
    ]);
    PROFILE = m.profile || null;
    META = {
      stages: m.stages || [], accounts: m.accounts || [],
      permissions: m.permissions || [], roles: m.roles || [],
      granted: p || [],
    };
    STAGE_NAMES = Object.fromEntries(META.stages.map((x) => [x.code, x.name_ar]));
    document.body.classList.remove('auth-locked');
    route();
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
