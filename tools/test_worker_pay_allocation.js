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

console.log('Worker payment allocation tests passed (salary, one receipt, spread, over-selection).');
