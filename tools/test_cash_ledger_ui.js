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
assert.ok(read('preview/js/30-reports.js').includes('datePeriodButtons(period, true)'));

for (const file of ['preview/js/10-orders-list.js', 'preview/js/02-home.js']) {
  assert.ok(read(file).includes('delivered_quantity'), `${file} must base progress on delivered quantity`);
}
const orderDetail = read('preview/js/11-order-detail.js');
assert.ok(orderDetail.includes("['cutting', 'أوامر القص']"));
assert.ok(orderDetail.includes("view('cut_orders', { order_id: id })"));
assert.ok(orderDetail.includes('oPhotoRemove') && orderDetail.includes('<svg width="15"'));

const build = read('tools/build-static.js');
assert.ok(build.includes('versionedAssets') && build.includes('"$1?v=" + version'));
const builtIndexPath = path.join(root, 'dist', 'index.html');
if (fs.existsSync(builtIndexPath)) {
  const builtIndex = read('dist/index.html');
  assert.match(builtIndex, /accounts:\s*'\\/js\\/25-accounts\\.js\\?v=[a-f0-9]{12}'/);
  assert.match(builtIndex, /expenses:\s*'\\/js\\/26-expenses\\.js\\?v=[a-f0-9]{12}'/);
}
assert.ok(read('preview/sw.js').includes("new Request(url, { cache: 'reload' })"));
const coreCss = read('preview/index.html');
assert.ok(coreCss.includes('font-family:inherit;letter-spacing:normal'));
assert.ok(coreCss.includes('overflow-y:auto'));
assert.ok(coreCss.includes('media="print" onload="this.media=\'all\'"'), 'webfont must not block first paint');
assert.ok(coreCss.includes("accounts: '/js/25-accounts.js?v=1'"));
assert.ok(coreCss.includes("expenses: '/js/26-expenses.js?v=1'"));
assert.ok(!coreCss.includes('<script defer src="/js/25-accounts.js'));
assert.ok(!coreCss.includes('<script defer src="/js/26-expenses.js'));
assert.ok(coreCss.includes('<script defer src="/app.js'));
assert.ok(build.includes("'25-accounts.js'") && build.includes("'26-expenses.js'"));
const sw = read('preview/sw.js');
assert.ok(sw.includes("'/js/25-accounts.js'") && sw.includes("'/js/26-expenses.js'"));
const perf = read('tools/perf_check.py');
assert.ok(perf.includes("'js/25-accounts.js': (20, 6)") && perf.includes("'js/26-expenses.js': (14, 5)"));
assert.ok(perf.includes("LAZY_ASSETS = {'js/25-accounts.js', 'js/26-expenses.js'}"));
const router = read('preview/js/90-router.js');
assert.ok(router.includes('sameRoute') && router.includes('window.scrollTo(0, previousScrollY)'));
assert.ok(router.includes("ensureScreenModule('accounts')") && router.includes("ensureScreenModule('expenses')"));
assert.ok(core.includes('navScrollTop'));

console.log('Cash ledger, date periods, order progress, cutting tab, scroll and performance regressions passed.');
