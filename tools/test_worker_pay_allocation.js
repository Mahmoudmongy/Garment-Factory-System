'use strict';

/* Contract test for the worker-payment allocation.

A salaried worker has no open receipts. The screen used to still run the
receipt allocation, leaving the whole amount unallocated and refusing the
payment with "المبلغ أكبر من المختار". The helper must return an empty
allocation for that case, and normal piece allocation must stay unchanged.
*/
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const src = fs.readFileSync(path.join(root, 'preview/js/36-worker-pay.js'), 'utf8');
const context = { console };
vm.runInNewContext(src, context);
const allocate = context.allocateWorkerPayment;
assert.equal(typeof allocate, 'function', 'allocation helper is defined');

const pick = (receipt, open) => ({ dataset: { receipt, open: String(open) } });

const plain = (value) => JSON.parse(JSON.stringify(value));
assert.deepEqual(plain(allocate([], [], 21.43)), { lines: [], left: 0 },
  'no receipts: the whole amount is a salary payment, not an error');

assert.deepEqual(plain(allocate([{}], [pick('r1', 21.43)], 21.43)), {
  lines: [{ receipt_id: 'r1', amount: 21.43 }], left: 0,
}, 'one receipt settles the whole payment');

assert.deepEqual(plain(allocate([{}, {}], [pick('r1', 10), pick('r2', 20)], 15)), {
  lines: [{ receipt_id: 'r1', amount: 10 }, { receipt_id: 'r2', amount: 5 }], left: 0,
}, 'the amount is spread over receipts in order');

const over = allocate([{}], [pick('r1', 10)], 21.43);
assert.deepEqual(plain(over.lines), [{ receipt_id: 'r1', amount: 10 }]);
assert.equal(over.left, 11.43, 'a payment larger than the selected receipts is reported');

/* The screen showed only the remaining amount, so a worker who took an advance
   looked like he was owed his whole wage. The breakdown must name the advance. */
const breakdown = context.workerPayBreakdown;
assert.equal(typeof breakdown, 'function', 'breakdown helper is defined');

/* Real rows from production for EMP0005: earned 10,400, of which 2,395 was
   allocated and 3,000 was an unallocated advance, leaving 5,005 owed. */
const real = breakdown([
  { amount: '5395.00', paid_amount: '2395.00', advance_applied: '3000.00', open_amount: '0.00' },
  { amount: '3965.00', paid_amount: '0', advance_applied: '0.00', open_amount: '3965.00' },
  { amount: '1040.00', paid_amount: '0', advance_applied: '0.00', open_amount: '1040.00' },
]);
assert.deepEqual(plain(real), { earned: 10400, settled: 2395, advance: 3000, remaining: 5005 },
  'the advance is subtracted from the earned wage, not ignored');
assert.equal(real.remaining,
  [0, 3965, 1040].reduce((total, open) => total + open, 0),
  'the breakdown agrees with the open amounts on the receipts');

assert.deepEqual(plain(breakdown([])), { earned: 0, settled: 0, advance: 0, remaining: 0 },
  'no receipts: nothing to break down');

const noAdvance = breakdown([{ amount: '100', paid_amount: '40', advance_applied: '0' }]);
assert.deepEqual(plain(noAdvance), { earned: 100, settled: 40, advance: 0, remaining: 60 },
  'without an advance the remainder is the plain difference');

const advanceBiggerThanEarnings = breakdown([{ amount: '100', paid_amount: '0', advance_applied: '100' }]);
assert.equal(advanceBiggerThanEarnings.remaining, 0, 'a fully covered wage owes nothing, never a negative');

console.log('Worker payment allocation tests passed (salary, one receipt, spread, over-selection, breakdown).');
