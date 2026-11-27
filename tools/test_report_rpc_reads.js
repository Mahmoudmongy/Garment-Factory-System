'use strict';

/* Contract test for cursor-paginated Supabase report reads and UI integration. */
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const db = fs.readFileSync(path.join(root, 'preview/db.js'), 'utf8');
const ui = fs.readFileSync(path.join(root, 'preview/js/30-reports.js'), 'utf8');
const start = db.indexOf('  /* Read adapter for cursor-paginated report RPCs');
const end = db.indexOf('\n  window.OB = {', start);
assert.notEqual(start, -1, 'cursor report adapter must exist in db.js');
assert.notEqual(end, -1, 'report adapter must be exported after its definition');
assert.ok(db.slice(end).includes('reportRows'), 'reportRows must be exposed through OB');
assert.ok(db.includes("if (!['rpc_report', 'rpc_report_page', 'rpc_analytics'].includes(target)) invalidate();"),
  'read-only report, paginated report and analytics RPCs must not invalidate the data cache');
assert.ok(ui.includes('OB.reportRows('), 'renderReport and export must use the shared adapter');
const indexHtml = fs.readFileSync(path.join(root, 'preview/index.html'), 'utf8');
assert.ok(indexHtml.indexOf('/js/30-reports.js') < indexHtml.indexOf('/app.js'),
  'the report module must load before app.js so report routes are defined');
const buildScript = fs.readFileSync(path.join(root, 'tools/build-static.js'), 'utf8');
const serverScript = fs.readFileSync(path.join(root, 'server.js'), 'utf8');
const serviceWorker = fs.readFileSync(path.join(root, 'preview/sw.js'), 'utf8');
const perfCheck = fs.readFileSync(path.join(root, 'tools/perf_check.py'), 'utf8');
assert.ok(buildScript.includes("'30-reports.js'") && serverScript.includes("'30-reports.js'"),
  'the report module must stay outside the main app.js bundle in production and local server');
assert.ok(!buildScript.includes("'30-reports.js')\n") && buildScript.includes('STANDALONE')
  && serverScript.includes('STANDALONE'),
  'both bundlers must exclude the standalone modules through the same named set');
assert.ok(serviceWorker.includes("'/js/30-reports.js'"),
  'the separate report module must be precached for offline use');
assert.ok(perfCheck.includes("'js/30-reports.js': (24, 8)"),
  'the separate report module must have its own size budget and count toward first-open bytes');
assert.ok(ui.includes('serverPage.first_cursor') && ui.includes('serverPage.last_cursor'),
  'the UI must navigate with stable first/last cursors');
assert.ok(ui.includes('while (hasMore && rows.length < 100000)'),
  'CSV export must walk all server pages instead of exporting only the visible page');

const calls = [];
const fixtures = {
  orders: {
    rows: [{
      code: 'PO0001', customer: 'عميل تجريبي', model: 'قميص', status: 'open',
      order_date: '2026-11-20', ordered: 120, cut: 90, finished: 60, delivered: 20,
      order_id: '11111111-1111-1111-1111-111111111111',
    }],
    total_count: 75, limit: 50, direction: 'next',
    has_previous: false, has_next: true,
    first_cursor: { code: 'PO0001', order_id: '11111111-1111-1111-1111-111111111111' },
    last_cursor: { code: 'PO0001', order_id: '11111111-1111-1111-1111-111111111111' },
    total_amount: null,
  },
  profitability: {
    rows: [{
      code: 'PO0001', expected_revenue: 12000, actual_revenue: 6000,
      total_cost: 4200, actual_profit: 1800,
    }],
    total_count: 1, limit: 50, direction: 'next',
    has_previous: false, has_next: false, first_cursor: null, last_cursor: null,
    total_amount: null,
  },
  customer_payments: {
    rows: [{
      date: '2026-11-21', code: 'PAY0001', customer: 'عميل تجريبي',
      method: 'cash', reference: '—', amount: 1500,
    }],
    total_count: 1, limit: 50, direction: 'next',
    has_previous: false, has_next: false,
    first_cursor: { date: '2026-11-21', code: 'PAY0001', id: '22222222-2222-2222-2222-222222222222' },
    last_cursor: { date: '2026-11-21', code: 'PAY0001', id: '22222222-2222-2222-2222-222222222222' },
    total_amount: 1500,
  },
};

const context = {
  rpc: async (name, args) => {
    calls.push({ name, args });
    return fixtures[args.p_kind];
  },
};
const adapter = db.slice(start, end) + '\nglobalThis.__reportAdapter = { reportRows };';
vm.runInNewContext(adapter, context);
const { reportRows } = context.__reportAdapter;

(async () => {
  const dates = ['2026-11-01', '2026-11-26'];
  const orders = await reportRows('orders', ...dates, 50, null, 'next');
  assert.deepEqual(JSON.parse(JSON.stringify(orders.rows[0])), {
    ...fixtures.orders.rows[0],
    customer_name: 'عميل تجريبي',
    model_name: 'قميص',
    quantity: 120,
    cut_quantity: 90,
  });
  assert.equal(orders.total_count, 75);
  assert.equal(orders.has_next, true);

  const costs = await reportRows('cost', ...dates, 50, null, 'next');
  assert.equal(costs.rows[0].profit, 1800);
  assert.equal(costs.rows[0].actual_profit, 1800);

  const receipts = await reportRows('customer_collect', ...dates, 50, null, 'next');
  assert.deepEqual(JSON.parse(JSON.stringify(receipts.rows[0])), {
    ...fixtures.customer_payments.rows[0],
    txn_date: '2026-11-21',
    customer_name: 'عميل تجريبي',
    description: 'تحصيل من عميل: PAY0001',
  });
  assert.equal(receipts.total_amount, 1500);

  const previousCursor = { code: 'PO0001', order_id: '11111111-1111-1111-1111-111111111111' };
  await reportRows('orders', ...dates, 50, previousCursor, 'prev');
  assert.deepEqual(calls[3].args.p_cursor, previousCursor);
  assert.equal(calls[3].args.p_direction, 'prev');

  assert.equal(await reportRows('worker', ...dates), null,
    'unmatched report kinds must retain their existing implementation');
  assert.equal(calls.length, 4);
  for (const call of calls) {
    assert.equal(call.name, 'rpc_report_page');
    assert.equal(call.args.p_from, dates[0]);
    assert.equal(call.args.p_to, dates[1]);
    assert.equal(call.args.p_limit, 50);
  }
  assert.deepEqual(calls.map((call) => call.args.p_kind),
    ['orders', 'profitability', 'customer_payments', 'orders']);

  console.log('REPORT PAGINATION TEST: cursor contract, field mappings and UI integration passed');
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
