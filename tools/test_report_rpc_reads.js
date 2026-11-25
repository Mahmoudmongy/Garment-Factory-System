'use strict';

/* Contract test for report rows moved from client-side view scans to RPC. */
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const file = fs.readFileSync(path.join(root, 'preview/js/30-reports.js'), 'utf8');
const start = file.indexOf('const REPORT_RPC_KINDS =');
const end = file.indexOf('\nasync function pageReports()', start);
assert.notEqual(start, -1, 'report RPC map must exist');
assert.notEqual(end, -1, 'report RPC helpers must end before pageReports');
assert.ok(file.includes('const serverRows = await loadReportRpcRows(key, from, to);'),
  'renderReport must use the server-side loader');
assert.ok(file.includes("if (key === 'customer_collect')"),
  'customer collection report must have an RPC-backed renderer');

const calls = [];
const fixtures = {
  orders: [{
    code: 'PO0001', customer: 'عميل تجريبي', model: 'قميص', status: 'open',
    order_date: '2026-11-20', ordered: 120, cut: 90, finished: 60, delivered: 20,
  }],
  profitability: [{
    code: 'PO0001', expected_revenue: 12000, actual_revenue: 6000,
    total_cost: 4200, actual_profit: 1800,
  }],
  customer_payments: [{
    date: '2026-11-21', code: 'PAY0001', customer: 'عميل تجريبي',
    method: 'cash', reference: null, amount: 1500,
  }],
};

const context = {
  rpc: async (name, args) => {
    calls.push({ name, args });
    return fixtures[args.p_kind];
  },
};
const helpers = file.slice(start, end)
  + '\nglobalThis.__reportHelpers = { REPORT_RPC_KINDS, mapReportRpcRows, loadReportRpcRows };';
vm.runInNewContext(helpers, context);
const { REPORT_RPC_KINDS, loadReportRpcRows } = context.__reportHelpers;

(async () => {
  assert.equal(REPORT_RPC_KINDS.orders, 'orders');
  assert.equal(REPORT_RPC_KINDS.cost, 'profitability');
  assert.equal(REPORT_RPC_KINDS.customer_collect, 'customer_payments');

  const dates = ['2026-11-01', '2026-11-26'];
  const orders = await loadReportRpcRows('orders', ...dates);
  assert.deepEqual(JSON.parse(JSON.stringify(orders[0])), {
    ...fixtures.orders[0],
    customer_name: 'عميل تجريبي',
    model_name: 'قميص',
    quantity: 120,
    cut_quantity: 90,
  });

  const costs = await loadReportRpcRows('cost', ...dates);
  assert.equal(costs[0].profit, 1800);
  assert.equal(costs[0].actual_profit, 1800);

  const receipts = await loadReportRpcRows('customer_collect', ...dates);
  assert.deepEqual(JSON.parse(JSON.stringify(receipts[0])), {
    ...fixtures.customer_payments[0],
    txn_date: '2026-11-21',
    customer_name: 'عميل تجريبي',
    description: 'تحصيل من عميل: PAY0001',
  });

  assert.equal(await loadReportRpcRows('worker', ...dates), null,
    'unmatched report kinds must retain their existing implementation');
  assert.equal(calls.length, 3);
  for (const call of calls) {
    assert.equal(call.name, 'rpc_report');
    assert.equal(call.args.p_from, dates[0]);
    assert.equal(call.args.p_to, dates[1]);
  }
  assert.deepEqual(calls.map((call) => call.args.p_kind),
    ['orders', 'profitability', 'customer_payments']);

  console.log('REPORT RPC TEST: server-side report mappings and fallback contract passed');
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
