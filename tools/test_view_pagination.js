'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const source = fs.readFileSync(path.join(__dirname, '..', 'preview', 'db.js'), 'utf8');
const paging = fs.readFileSync(path.join(__dirname, '..', 'preview', 'js', '40-paging.js'), 'utf8');
const id = (n) => '00000000-0000-4000-8000-' + String(n).padStart(12, '0');
const orders = Array.from({ length: 205 }, (_, i) => ({ id: id(i + 1), code: 'PO' + (i + 1), status: i % 2 ? 'completed' : 'open' }));
const customers = Array.from({ length: 205 }, (_, i) => ({ id: id(i + 1001), code: 'C' + (i + 1), name: i === 0 ? 'Mahmoud Test' : 'Customer ' + (i + 1), phone: '01000000000' }));
const cash = Array.from({ length: 105 }, (_, i) => ({
  id: id(i + 3001), txn_date: '2026-11-' + String(26 - Math.floor(i / 10)).padStart(2, '0'),
  account_id: id(888), amount: 100 + i,
}));
const calls = [];
const storage = new Map([['ob.session', JSON.stringify({ access_token: 'test-access-token', refresh_token: 'test-refresh-token', expires_at: Date.now() + 3600000, user: { id: id(999) } })]]);
const localStorage = { getItem: (key) => storage.get(key) || null, setItem: (key, value) => storage.set(key, value), removeItem: (key) => storage.delete(key) };
const window = { OB_SUPABASE_URL: 'https://qa.example.supabase.co', OB_SUPABASE_KEY: 'qa-anon-key', dispatchEvent: () => true, addEventListener: () => {}, removeEventListener: () => {} };
class CustomEvent { constructor(type, init) { this.type = type; this.detail = init && init.detail; } }
const fetch = async (url, init = {}) => {
  const parsed = new URL(String(url)); calls.push({ url: parsed, init });
  let rows = parsed.pathname.endsWith('/v_ui_orders') ? orders
    : parsed.pathname.endsWith('/v_ui_customers') ? customers
      : parsed.pathname.endsWith('/v_ui_cash') ? cash : [];
  const status = parsed.searchParams.get('status');
  if (status && status.startsWith('eq.')) rows = rows.filter((row) => row.status === status.slice(3));
  const account = parsed.searchParams.get('account_id');
  if (account && account.startsWith('eq.')) rows = rows.filter((row) => row.account_id === account.slice(3));
  if (parsed.pathname.endsWith('/v_ui_cash')) {
    rows = rows.slice().sort((a, b) => b.txn_date.localeCompare(a.txn_date) || b.id.localeCompare(a.id));
  }
  const cashCursor = parsed.searchParams.get('or');
  if (cashCursor && cashCursor.includes('txn_date.lt.')) rows = rows.slice(50);
  for (const col of ['id', 'customer_id']) {
    const value = parsed.searchParams.get(col);
    if (value && value.startsWith('gt.')) rows = rows.filter((row) => row[col] > value.slice(3));
  }
  const limit = Number(parsed.searchParams.get('limit') || 100);
  return { ok: true, status: 200, text: async () => JSON.stringify(rows.slice(0, limit)), headers: { get: () => null } };
};
const context = { window, localStorage, fetch, CustomEvent, Date, Map, Set, Promise, JSON, Object, Array, String, Number, Math, URL, encodeURIComponent, setTimeout, clearTimeout, AbortController, File: global.File, document: { addEventListener: () => {}, body: { innerHTML: '' } }, console: { error: () => {}, log: () => {} } };
vm.runInNewContext(source, context, { filename: 'db.js' });
vm.runInNewContext(paging, context, { filename: '40-paging.js' });
const OB = window.OB;
(async () => {
  const first = await OB.viewPage('orders', { status: 'open' }, { limit: 100 });
  assert.equal(first.rows.length, 100); assert.equal(first.hasMore, true); assert.equal(first.nextCursor, first.rows[99].id);
  assert.ok(first.rows.every((row) => row.status === 'open'));
  assert.equal(calls.at(-1).url.searchParams.get('order'), 'id.asc');
  assert.equal(calls.at(-1).url.searchParams.get('limit'), '101');
  assert.equal(calls.at(-1).url.searchParams.get('status'), 'eq.open');
  assert.equal(calls.at(-1).init.headers.Authorization, 'Bearer test-access-token');
  const second = await OB.viewPage('orders', { status: 'open' }, { limit: 100, cursor: first.nextCursor });
  assert.equal(second.rows[0].id > first.nextCursor, true);
  assert.equal(new Set([...first.rows, ...second.rows].map((row) => row.id)).size, first.rows.length + second.rows.length);
  assert.equal(calls.at(-1).url.searchParams.get('id'), 'gt.' + first.nextCursor);
  await OB.viewPage('customers', {}, { limit: 50, search: { value: 'Mahmoud', columns: ['name', 'code', 'phone'] } });
  assert.match(calls.at(-1).url.searchParams.get('or'), /name\.ilike\.\*Mahmoud\*/);
  assert.match(calls.at(-1).url.searchParams.get('or'), /code\.ilike\.\*Mahmoud\*/);
  const cashFirst = await OB.viewPage('cash', { account_id: id(888) }, { limit: 50 });
  assert.equal(cashFirst.rows.length, 50);
  assert.equal(cashFirst.hasMore, true);
  assert.deepEqual(JSON.parse(JSON.stringify(cashFirst.nextCursor)), {
    date: cashFirst.rows[49].txn_date, id: cashFirst.rows[49].id,
  });
  assert.equal(calls.at(-1).url.searchParams.get('account_id'), 'eq.' + id(888));
  assert.equal(calls.at(-1).url.searchParams.get('order'), 'txn_date.desc,id.desc');
  const cashSecond = await OB.viewPage('cash', { account_id: id(888) }, {
    limit: 50, cursor: cashFirst.nextCursor,
  });
  assert.equal(cashSecond.rows.length, 50);
  assert.match(calls.at(-1).url.searchParams.get('or'), /txn_date\.lt\./);
  assert.match(calls.at(-1).url.searchParams.get('or'), /id\.lt\./);
  OB.invalidate();
  const allOrders = await OB.viewAllPages('orders', { status: 'open' }, { limit: 100 });
  assert.equal(allOrders.length, 103); assert.equal(new Set(allOrders.map((row) => row.id)).size, 103);
  assert.equal(allOrders.every((row) => row.status === 'open'), true);
  const end = await OB.viewPage('orders', { status: 'open' }, { limit: 100, cursor: id(999999) });
  assert.equal(end.rows.length, 0); assert.equal(end.hasMore, false); assert.equal(end.nextCursor, null);
  await assert.rejects(OB.viewPage('orders', {}, { cursor: 'not-a-uuid' }), /E_PAGING_CURSOR/);
  await assert.rejects(OB.viewPage('fabric', {}), /E_PAGING_UNSUPPORTED/);
  console.log('View pagination tests passed (keyset ordering, filters, search, RLS JWT, empty page, invalidation and all-pages traversal).');
})().catch((error) => { console.error(error); process.exitCode = 1; });
