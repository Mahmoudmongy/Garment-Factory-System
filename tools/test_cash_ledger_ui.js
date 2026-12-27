'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const read = (name) => fs.readFileSync(path.join(root, name), 'utf8');

const cash = read('preview/js/25-accounts.js');
for (const type of ['customer_receipt', 'supplier_payment', 'worker_advance', 'worker_wage']) {
  assert.ok(cash.includes(`value="${type}"`), `cash screen must expose ${type}`);
}
assert.ok(cash.includes("rpc('rpc_record_payment'") && cash.includes('p_invoice:'));
assert.ok(cash.includes("rpc('rpc_pay_supplier'") && cash.includes('purchase_id: purchaseId'));
assert.ok(cash.includes("rpc('rpc_pay_worker'") && cash.includes("'سلفة'") && cash.includes("'دفعة أجر'"));

const db = read('preview/db.js');
assert.ok(db.includes("'supplier_id'"));
assert.ok(db.includes("expenses: [...BASE_FILTER_COLS, 'production_order_id']"));
assert.ok(db.includes("worker_receipts: [...BASE_FILTER_COLS, 'employee_id']"));
assert.ok(db.includes("orders: [...BASE_FILTER_COLS, 'id', 'status', 'template_id']"));

const supplierMigration = read('supabase/migrations/0101_supplier_payment_invoice_links.sql');
assert.ok(supplierMigration.includes('add column if not exists purchase_id'));
assert.ok(supplierMigration.includes('v_purchase.supplier_id = v_sup.id') || supplierMigration.includes('supplier_id = v_sup.id'));
assert.ok(supplierMigration.includes('v_amount > v_invoice_due'));
assert.ok(supplierMigration.includes("'supplier_payment', v_row.id"));
assert.ok(read('supabase/tests/036_supplier_payment_invoice_links.test.sql').includes('select plan(12)'));

const core = read('preview/js/00-core.js');
assert.ok(core.includes('const dateTimeAr ='));
assert.ok(core.includes('const datePeriodRange ='));
for (const kind of ['day', 'week', 'month', 'year']) assert.ok(core.includes(`kind === '${kind}'`));
assert.ok(core.includes('const datePeriodButtons ='));

for (const [file, marker] of [
  ['preview/js/26-expenses.js', 'xfClear'],
  ['preview/js/29-analytics.js', 'anClear'],
  ['preview/js/30-reports.js', 'repClear'],
  ['preview/js/33-audit.js', 'aClear'],
]) {
  const source = read(file);
  assert.ok(source.includes(marker), `${file} must expose a clear-filters control`);
  assert.ok(source.includes('data-range-kind'), `${file} must bind shared period buttons`);
}
assert.ok(read('preview/js/30-reports.js').includes('datePeriodButtons(period, true, from, to)'));
assert.ok(read('preview/js/33-audit.js').includes('datePeriodButtons(window.__auditPeriod || \'\', false, st.from, st.to)'));
const auditSource = read('preview/js/33-audit.js');
assert.ok(auditSource.includes("OB.tablePage('audit_events'") && auditSource.includes('Array.isArray(page) ? page : (page.rows || [])'),
  'audit paging must accept both tablePage return shapes (array rows and {rows,total})');
assert.ok(read('preview/js/29-analytics.js').includes('datePeriodButtons(period, false, from, to)'));
assert.ok(read('preview/js/26-expenses.js').includes('datePeriodButtons(window.__expPeriod || \'\', false, f.from, f.to)'));

for (const file of ['preview/js/10-orders-list.js', 'preview/js/02-home.js']) {
  assert.ok(read(file).includes('delivered_quantity'), `${file} must base progress on delivered quantity`);
}
const orderDetail = read('preview/js/11-order-detail.js');
assert.ok(orderDetail.includes("['cutting', 'أوامر القص']"));
assert.ok(orderDetail.includes("view('cut_orders', { order_id: id })"));
assert.ok(orderDetail.includes('oPhotoRemove') && orderDetail.includes('<svg width="14"'));
assert.ok(orderDetail.includes('إعادة تشغيل (بإنتظار إعادة المعالجة)'));
assert.ok(orderDetail.includes('إرجاع للمخزن (متاح لإعادة التسليم)'));
assert.ok(orderDetail.includes('إعدام (لا يصلح)'));
assert.ok(orderDetail.includes('returnResult.automatic_credit_note'));
assert.ok(orderDetail.includes('rpc_complete_customer_return_rework'));
assert.ok(orderDetail.includes('rpc_void_credit_note'));
assert.ok(orderDetail.includes('Number(r.quantity || 0) - Number(r.credited_quantity || 0)'), 'credited return pieces must not be redeliverable');


const build = read('tools/build-static.js');
assert.ok(build.includes('versionedAssets') && build.includes('"$1?v=" + version'));
assert.ok(read('preview/sw.js').includes("new Request(url, { cache: 'reload' })"));
const coreCss = read('preview/index.html');
assert.ok(coreCss.includes('.mono{font-family:"Times New Roman",Times,serif'));
assert.ok(coreCss.includes('code,pre,kbd,samp{font-family:"Times New Roman",Times,serif}'));
assert.ok(coreCss.includes('overflow-y:auto'));
assert.ok(coreCss.includes('font-family:"Times New Roman",Times,serif;'));
const interactionCss = read('preview/interaction-tables.css');
assert.ok(interactionCss.includes('.kpi-row{display:grid;grid-template-columns:repeat(3,minmax(0,1fr))'));
assert.ok(coreCss.includes('border-radius:var(--radius);background:#fff;box-shadow:var(--shadow-card)'));
assert.ok(coreCss.includes('.kpi{padding:14px 16px;border:1px solid var(--paper-line);border-radius:var(--radius);background:#fff;box-shadow:var(--shadow-card)'));
assert.ok(orderDetail.includes('width:24px;height:24px;min-width:24px'));
assert.ok(coreCss.includes('.mono{font-family:"Times New Roman",Times,serif'));
assert.ok(!coreCss.includes('Noto+Naskh+Arabic'));
assert.ok(coreCss.includes('<script defer src="/app.js'));
const standalone = (build.match(/const STANDALONE = new Set\(\[(.*?)\]\)/s) || [])[1] || '';
for (const name of ['12-cut-orders.js', '24-workers.js', '25-accounts.js', '26-expenses.js',
  '30-reports.js', '34-help.js', '35-my-work.js', '36-worker-pay.js', '40-paging.js']) {
  assert.ok(standalone.includes(`'${name}'`), `${name} stays a standalone module`);
}
assert.ok(coreCss.includes("accounts: '/js/25-accounts.js?v=1'"));
assert.ok(coreCss.includes("expenses: '/js/26-expenses.js?v=1'"));
assert.ok(coreCss.includes("workers: '/js/24-workers.js?v=1'"));
assert.ok(coreCss.includes("'my-work': '/js/35-my-work.js?v=1'"));
assert.ok(coreCss.includes("'worker-pay': '/js/36-worker-pay.js?v=1'"));
assert.ok(!coreCss.includes('<script defer src="/js/25-accounts.js'));
assert.ok(!coreCss.includes('<script defer src="/js/26-expenses.js'));
const router = read('preview/js/90-router.js');
assert.ok(router.includes("ensureScreenModule('accounts')") && router.includes("ensureScreenModule('expenses')"));
const syntax = read('tools/check_js_syntax.py');
assert.ok(syntax.includes('"24-workers.js"') && syntax.includes('"25-accounts.js"')
  && syntax.includes('"26-expenses.js"') && syntax.includes('"35-my-work.js"')
  && syntax.includes('"36-worker-pay.js"'));
const perf = read('tools/perf_check.py');
assert.ok(perf.includes("'js/24-workers.js': (65, 15)")
  && perf.includes("'js/25-accounts.js': (22, 6)")
  && perf.includes("'js/26-expenses.js': (16, 5)")
  && perf.includes("'js/35-my-work.js': (21, 6)")
  && perf.includes("'js/36-worker-pay.js': (36, 9)"));
assert.ok(perf.includes("LAZY_ASSETS = {'js/24-workers.js', 'js/25-accounts.js', 'js/26-expenses.js', 'js/35-my-work.js', 'js/36-worker-pay.js', 'js/33-audit.js'}"));
const sw = read('preview/sw.js');
/* الوحدات الكسولة ما بتتخزنش مسبقًا عند التثبيت — بتتنزّل عند أول فتح
   فعلي لشاشتها وتتخزن من كاش الـruntime. الشل الأساسي بس اللي مسبق. */
for (const name of ['/js/24-workers.js', '/js/25-accounts.js', '/js/26-expenses.js', '/js/35-my-work.js', '/js/36-worker-pay.js', '/js/33-audit.js', '/icons/app-512.png']) {
  assert.ok(!sw.includes(`'${name}'`), `${name} must not be precached`);
}
assert.ok(sw.includes("'/app.js'") && sw.includes("'/db.js'") && sw.includes("'/icons/app-192.png'"), 'app shell is precached');
assert.ok(core.includes('navScrollTop'));

/* مربعات المؤشرات قابلة للضغط: الرئيسية روابط لشاشات التفاصيل، وباقي
   الشاشات تمرّر لقسم التفاصيل أو تبدّل التاب أو تطبّق فلترها — بنفس
   نمط مربعات صرف الأجور (36) الموجود أصلًا. */
assert.ok(core.includes('function scrollKpiTo') || core.includes('const scrollKpiTo'), 'shared KPI scroll helper must exist in core');
assert.ok(core.includes('[data-kpi-scroll]'), 'core must delegate clicks on data-kpi-scroll boxes');
assert.ok(coreCss.includes('.kpi-link') && coreCss.includes('.kpi-link-hint'), 'index must define kpi-link styles');
assert.ok(read('preview/js/02-home.js').includes('kpi kpi-link') && read('preview/js/02-home.js').includes("href=\"${href}\""),
  'home KPI cards must render as links to their detail screens');
assert.ok(read('preview/js/02-home.js').includes("'مستحقات للموردين'") && read('preview/js/02-home.js').includes("'#suppliers', 'supplier.view'"),
  'home must show a supplier-dues KPI linking to the suppliers screen');
assert.ok(read('preview/js/02-home.js').includes('class="home-quick"')
  && read('preview/interaction-tables.css').includes('.home-quick')
  && read('preview/interaction-tables.css').includes('flex-wrap:nowrap'),
  'home quick buttons must stay on one line');
assert.ok(core.includes('gfsModal') && core.includes("addEventListener('popstate'")
  && core.includes('closeTopModalForBack') && core.includes('MutationObserver'),
  'hardware back must close the top modal instead of leaving the screen');
assert.ok(read('preview/js/90-router.js').includes('edgeZone') && read('preview/js/90-router.js').includes('drawerTouchStart'),
  'drawer must open from a wide edge swipe on touch screens');
for (const [file, attr] of [
  ['preview/js/29-analytics.js', 'data-kpi-scroll'],
  ['preview/js/24-workers.js', 'data-kpi-scroll'],
  ['preview/js/28-machines.js', 'data-kpi-scroll'],
  ['preview/js/03-foreman.js', 'data-kpi-scroll'],
  ['preview/js/26-expenses.js', 'data-kpi-scroll'],
  ['preview/js/35-my-work.js', 'data-kpi-tab'],
  ['preview/js/33-audit.js', 'data-kpi-filter'],
]) {
  const src = read(file);
  assert.ok(src.includes('kpi-link') && src.includes(attr), `${file} KPI boxes must be clickable (${attr})`);
}
assert.ok(read('preview/js/11-order-detail.js').includes('kpi kpi-link'), 'order detail KPI boxes must be links to their tabs');
assert.ok(read('preview/js/23-customer-page.js').includes('kpi kpi-link'), 'customer page KPI box must link to the statement');
assert.ok(read('preview/js/36-worker-pay.js').includes('kpi kpi-link') && read('preview/js/36-worker-pay.js').includes('openKpiDetails'),
  'worker-pay KPI boxes keep their detail popup and share kpi-link styling');

console.log('Cash ledger, date periods, order progress, cutting tab, scroll and performance regressions passed.');
