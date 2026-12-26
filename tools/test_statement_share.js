'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const source = fs.readFileSync('preview/js/04-statement-share.js', 'utf8');
const printSource = fs.readFileSync('preview/js/01-barcode-pdf.js', 'utf8');

const data = {
  customers: [
    { id: 'c1', code: 'C1', name: 'عميل أول', phone: '01012345678' },
    { id: 'c2', code: 'C2', name: 'عميل تاني', phone: '' },
  ],
  customer_deliveries: [
    { customer_id: 'c1', delivery_date: '2026-12-20', code: 'D1', amount: 5400, delivered_quantity: 120, order_code: 'PO1' },
    { customer_id: 'c2', delivery_date: '2026-12-20', code: 'D2', amount: 9999 },
  ],
  invoices: [
    { customer_id: 'c1', invoice_date: '2026-12-21', code: 'INV1', amount: 100, status: 'active', has_delivery_lines: false },
    { customer_id: 'c1', invoice_date: '2026-12-21', code: 'INV2', amount: 500, status: 'active', has_delivery_lines: true },
    { customer_id: 'c1', invoice_date: '2026-12-21', code: 'INV3', amount: 200, status: 'void', has_delivery_lines: false },
    { customer_id: 'c2', invoice_date: '2026-12-21', code: 'INV4', amount: 888, status: 'active', has_delivery_lines: false },
  ],
  payments: [
    { customer_id: 'c1', payment_date: '2026-12-22', code: 'P1', amount: 2000, receipt_no: '1', status: 'active' },
    { customer_id: 'c1', payment_date: '2026-12-22', code: 'P2', amount: 999, status: 'void' },
    { customer_id: 'c2', payment_date: '2026-12-22', code: 'P3', amount: 777, status: 'active' },
  ],
  credit_notes: [
    { customer_id: 'c1', note_date: '2026-12-24', code: 'CN1', amount: 400, reason: 'مرتجع', status: 'active' },
    { customer_id: 'c1', note_date: '2026-12-24', code: 'CN2', amount: 300, status: 'void' },
    { customer_id: 'c2', note_date: '2026-12-24', code: 'CN3', amount: 111, status: 'active' },
  ],
  suppliers: [
    { id: 's1', code: 'S1', name: 'مورد أول', phone: '01100000000' },
    { id: 's2', code: 'S2', name: 'مورد تاني', phone: '' },
  ],
  purchases: [
    { supplier_id: 's1', purchase_date: '2026-12-18', code: 'PU1', items_total: 3000, shipping: 50, paid_now: 1000, status: 'active' },
    { supplier_id: 's2', purchase_date: '2026-12-18', code: 'PU2', items_total: 500, shipping: 0, paid_now: 0, status: 'active' },
  ],
  supplier_payments: [
    { supplier_id: 's1', payment_date: '2026-12-21', code: 'SP1', amount: 500, status: 'active' },
    { supplier_id: 's2', payment_date: '2026-12-21', code: 'SP2', amount: 50, status: 'active' },
  ],
  purchase_returns: [
    { supplier_id: 's1', return_date: '2026-12-23', code: 'PR1', total: 300, refunded_amount: 100, status: 'active' },
    { supplier_id: 's2', return_date: '2026-12-23', code: 'PR2', total: 40, refunded_amount: 0, status: 'active' },
  ],
  workers: [
    { id: 'w1', code: 'W1', name: 'صنايعي أول', phone: '01200000000', earned_total: 850, paid_total: 700, remaining_due: 150 },
    { id: 'w2', code: 'W2', name: 'صنايعي تاني', phone: '', earned_total: 900, paid_total: 100, remaining_due: 800 },
  ],
  assignments: [
    { employee_id: 'w1', received_at: '2026-12-20', stage_code: 'sewing', accepted_qty: 100, wage_amount: 700 },
    { employee_id: 'w2', received_at: '2026-12-20', stage_code: 'sewing', accepted_qty: 100, wage_amount: 900 },
  ],
  worker_payments: [
    { employee_id: 'w1', payment_date: '2026-12-23', code: 'WP1', amount: 700, status: 'active' },
    { employee_id: 'w2', payment_date: '2026-12-23', code: 'WP2', amount: 100, status: 'active' },
  ],
};

const matches = (row, params) => Object.entries(params || {}).every(([key, value]) => row[key] === value);
const read = (name, params) => (data[name] || []).filter((row) => matches(row, params));

const context = {
  console,
  TextEncoder,
  Blob,
  view: async (name, params) => read(name, params),
  table: async (name, params) => read(name, params),
  getComputedStyle: () => ({ getPropertyValue: () => '' }),
  num: (value) => String(value),
  stageAr: (value) => String(value),
  dateAr: (value) => String(value),
  todayISO: () => '2026-12-25',
  esc: (value) => String(value),
};
vm.createContext(context);
vm.runInContext(source + '\nthis.__stmt = { loadCustomerStatement, loadSupplierStatement, loadWorkerStatement, stmtWithBalance, stmtPhone, statementFilename, statementPreviewHtml, statementPdfFromJpegs, stmtFont };', context);

const totals = (statement) => Object.fromEntries(statement.totals.map((row) => [row.label, row.value]));

(async () => {
  const customer = await context.__stmt.loadCustomerStatement('c1');
  assert.deepEqual(Array.from(customer.rows, (row) => row.desc.split(' ')[0]), ['إشعار', 'دفعة', 'فاتورة', 'تسليم']);
  assert.deepEqual(totals(customer), {
    'إجمالي المستحق': 5500,
    'إجمالي المدفوع': 2400,
    'المتبقي على العميل': 3100,
  });
  assert.equal(customer.rows[0].balance, 3100);

  const supplier = await context.__stmt.loadSupplierStatement('s1');
  assert.deepEqual(Array.from(supplier.rows, (row) => row.desc.split(' ')[0]), ['مبلغ', 'مرتجع', 'سداد', 'مدفوع', 'فاتورة']);
  assert.deepEqual(totals(supplier), {
    'إجمالي المشتريات': 3050,
    'صافي المرتجعات': 200,
    'إجمالي المسدد': 1500,
    'المتبقي للمورد': 1350,
  });
  assert.equal(supplier.rows[0].balance, 1350);

  const worker = await context.__stmt.loadWorkerStatement('w1');
  assert.equal(worker.rows.length, 2);
  const workerReceipt = worker.rows.find((row) => row.desc.startsWith('استلام'));
  assert.equal(workerReceipt.rate, 7);
  assert.equal(workerReceipt.qty, 100);
  assert.equal(worker.columns.some((column) => column.key === 'rate'), true);
  assert.equal(worker.columns.some((column) => column.key === 'qty'), true);
  assert.equal(worker.columns.some((column) => column.key === 'debit'), false);
  assert.equal(worker.columns.some((column) => column.key === 'credit'), false);
  assert.equal(worker.columns.some((column) => column.key === 'balance'), true);
  assert.deepEqual(totals(worker), {
    'إجمالي الأجر': 850,
    'إجمالي المصروف': 700,
    'المتبقي له': 150,
  });

  assert.equal(context.__stmt.stmtPhone('01012345678'), '201012345678');
  assert.equal(context.__stmt.stmtPhone('+20 101 234 5678'), '201012345678');
  assert.equal(context.__stmt.stmtPhone(''), '');
  assert.equal(context.__stmt.statementFilename({ code: 'C/1' }, 'pdf'), 'account-statement-C-1-2026-12-25.pdf');
  assert.match(context.__stmt.stmtFont(14), /Times New Roman/);
  assert.match(context.__stmt.stmtFont(14, 'bold'), /^bold 14px /);

  const balance = context.__stmt.stmtWithBalance([
    { date: '2026-12-20', seq: 1, debit: 100, credit: 0 },
    { date: '2026-12-21', seq: 1, debit: 0, credit: 30 },
  ]);
  assert.equal(balance[0].balance, 70);
  assert.equal(balance[1].balance, 100);

  const html = context.__stmt.statementPreviewHtml(customer);
  assert.match(html, /إجمالي المستحق/);
  assert.match(html, /3,100\.00/);

  const workerHtml = context.__stmt.statementPreviewHtml(worker);
  assert.match(workerHtml, /عدد القطع/);
  assert.match(workerHtml, /100/);
  assert.match(workerHtml, /سعر القطعة/);
  assert.match(workerHtml, /7\.00/);
  assert.match(workerHtml, /الرصيد/);
  assert.doesNotMatch(workerHtml, />مدين</);
  assert.doesNotMatch(workerHtml, />دائن</);

  assert.match(printSource, /td\.num,th\.th-num\{text-align:left/);
  assert.doesNotMatch(printSource, /td\.num,th\.num/);

  const pdf = context.__stmt.statementPdfFromJpegs([
    { bytes: new Uint8Array([0xff, 0xd8, 0xff, 0xd9]), width: 100, height: 100 },
  ]);
  const bytes = new Uint8Array(await pdf.arrayBuffer());
  assert.equal(Buffer.from(bytes.subarray(0, 4)).toString(), '%PDF');

  console.log('Statement share tests passed (customer, supplier, worker, phone, filename, PDF).');
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
