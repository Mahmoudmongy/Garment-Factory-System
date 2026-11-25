'use strict';

/* Contract test for the Supabase report adapter and the UI integration. */
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const db = fs.readFileSync(path.join(root, 'preview/db.js'), 'utf8');
const ui = fs.readFileSync(path.join(root, 'preview/js/30-reports.js'), 'utf8');
const start = db.indexOf('  /* Read adapter for report RPCs');
const end = db.indexOf('\n  window.OB = {', start);
assert.notEqual(start, -1, 'report adapter must exist in db.js');
assert.notEqual(end, -1, 'report adapter must be exported after its definition');
assert.ok(db.slice(end).includes('reportRows'), 'reportRows must be exposed through OB');
assert.ok(db.includes("if (target !== 'rpc_report' && target !== 'rpc_analytics') invalidate();"),
  'read-only report and analytics RPCs must not invalidate the data cache');
assert.ok(ui.includes('OB.reportRows(key, from, to)'),
  'renderReport must use the shared data-layer adapter');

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
const adapter = db.slice(start, end)
  + '\nglobalThis.__reportAdapter = { reportRows };';
vm.runInNewContext(adapter, context);
const { reportRows } = context.__reportAdapter;

(async () => {
  const dates = ['2026-11-01', '2026-11-26'];
  const orders = await reportRows('orders', ...dates);
  assert.deepEqual(JSON.parse(JSON.stringify(orders[0])), {
    ...fixtures.orders[0],
    customer_name: 'عميل تجريبي',
    model_name: 'قميص',
    quantity: 120,
    cut_quantity: 90,
  });

  const costs = await reportRows('cost', ...dates);
  assert.equal(costs[0].profit, 1800);
  assert.equal(costs[0].actual_profit, 1800);

  const receipts = await reportRows('customer_collect', ...dates);
  assert.deepEqual(JSON.parse(JSON.stringify(receipts[0])), {
    ...fixtures.customer_payments[0],
    txn_date: '2026-11-21',
    customer_name: 'عميل تجريبي',
    description: 'تحصيل من عميل: PAY0001',
  });

  assert.equal(await reportRows('worker', ...dates), null,
    'unmatched report kinds must retain their existing implementation');
  assert.equal(calls.length, 3);
  for (const call of calls) {
    assert.equal(call.name, 'rpc_report');
    assert.equal(call.args.p_from, dates[0]);
    assert.equal(call.args.p_to, dates[1]);
  }
  assert.deepEqual(calls.map((call) => call.args.p_kind),
    ['orders', 'profitability', 'customer_payments']);

  console.log('REPORT RPC TEST: data-layer mappings and UI integration passed');
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
