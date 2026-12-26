'use strict';

/* Contract test for the cut-order screens (12-cut-orders.js).

Two things static checks cannot see, and both shipped broken once:

  * provenance. `editCutOrder(c, lines)` receives bundle rows as a parameter, so
    check_view_columns.py cannot trace `l.bundle_id` back to v_ui_bundles. The
    view names the key `id`; the RPC wants `bundle_id`. Reading the wrong one
    made every existing bundle look new, so a "correction" appended duplicate
    bundles instead of editing them.
  * the edit gate. The button must stay hidden once someone has received work on
    the bundles, because their wage was already paid on those quantities.

The DOM here is a stub, not a browser: these assert what the screen builds.
*/
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const src = fs.readFileSync(path.join(root, 'preview/js/12-cut-orders.js'), 'utf8');

/* Minimal element stub: enough for innerHTML assignment, querySelector on the
   ids/attributes the screen uses, and event wiring. */
function makeEl(tag) {
  const el = {
    tagName: tag, innerHTML: '', textContent: '', value: '', style: {},
    dataset: {}, children: [], disabled: false, className: '',
    appendChild(c) { this.children.push(c); return c; },
    remove() {},
    querySelector() {
      if (!this._q) this._q = makeEl('div');
      return this._q;
    },
    querySelectorAll() { return []; },
    addEventListener() {},
    setAttribute() {},
    closest() { return null; },
    focus() {},
    onclick: null, oninput: null, onsubmit: null, onkeydown: null,
  };
  return el;
}

function load(overrides) {
  const appended = [];
  const appEl = makeEl('main');
  /* getElementById hands back a stub for the ids the screen wires up, so the
     real onclick handlers run instead of being skipped. */
  const buttons = {};
  const document = {
    getElementById: (id) => {
      if (!buttons[id]) buttons[id] = makeEl('button');
      return buttons[id];
    },
    createElement: makeEl,
    body: { appendChild: (e) => { appended.push(e); return e; } },
    querySelector: () => null,
  };
  /* النافذة بقت تتركّب بـopenMask (الدور + حبس التركيز) وهي في 00-core.js،
     والاختبار بيحمّل شاشة واحدة بس؛ فالساندبوكس بيحط النسخة اللي بتعمل نفس
     اللي بيعمله الـbody.appendChild. */
  const openMask = (mask) => document.body.appendChild(mask);
  const ctx = {
    app: appEl,
    document,
    openMask,
    window: {},
    console,
    setTimeout: () => 0,
    clearTimeout: () => {},
    esc: (s) => String(s == null ? '' : s),
    num: (n) => String(Number(n || 0)),
    dateAr: (d) => String(d || ''),
    pageHead: () => '',
    datePeriodButtons: () => '',
    datePeriodRange: () => ['', ''],
    formatDmy: () => '',
    onDateFilter: () => {},
    onDateRangeFilter: () => {},
    $: () => makeEl('button'),
    loading: () => {},
    toast: () => {},
    humanError: (e) => String(e && e.message ? e.message : e),
    can: () => true,
    tbl: (cols, rows) => (rows || []).map((r) => cols.map((c) => c.render(r)).join('')).join(''),
    view: async () => [],
    OB: { viewPage: async () => ({ rows: [] }) },
    ...overrides,
  };
  vm.runInNewContext(
    src + '\nglobalThis.__m = { pageCutOrders, pageCutOrder, editCutOrder, CUT_STATUS };',
    ctx,
  );
  return { m: ctx.__m, ctx, appended, appEl, buttons };
}

/* One row shaped exactly like v_ui_cut_orders, one bundle like v_ui_bundles. */
const cutOrder = {
  id: 'cut-1', code: 'CUT0001', order_id: 'ord-1', order_code: 'PO0001',
  model_name: 'قميص', customer_name: 'عميل', cut_date: '2026-11-20',
  declared_qty: 65, bundle_count: 2, cut_qty: 60, variance_qty: 5,
  has_work: false, status: 'active', correction_count: 0,
  is_backfilled: false, notes: null,
};
const bundle = {
  id: 'bun-1', order_id: 'ord-1', op_code: 'CUTM9101', quantity: 40,
  color: 'أحمر', colour_label: 'أحمر', size: 'M', status: 'open', cut_id: 'cut-1',
};

(async () => {
  /* 1. The list renders a row per cut order and links to the detail route. */
  {
    const { m, appEl } = load({
      OB: { viewPage: async () => ({ rows: [cutOrder] }) },
    });
    await m.pageCutOrders();
    assert.ok(appEl.innerHTML.includes('#cut-order/cut-1'),
      'each cut order links to its detail route');
    assert.ok(appEl.innerHTML.includes('CUT0001'), 'the document code is shown');
    assert.ok(appEl.innerHTML.includes('مفتوح'), 'the status chip is translated');
  }

  /* 2. The correction modal must treat an existing bundle as existing.
     This is the duplicate-bundle regression: the view names the key `id`, the
     RPC wants `bundle_id`, and reading the wrong one appended duplicates. */
  {
    const { m, appended, buttons } = load({
      view: async (name) => (name === 'cut_orders' ? [cutOrder] : [bundle]),
    });
    await m.pageCutOrder('cut-1');
    assert.ok(buttons.cutEdit && buttons.cutEdit.onclick, 'the edit button is wired');
    buttons.cutEdit.onclick();
    assert.equal(appended.length, 1, 'the correction modal opened');
    const modal = appended[0].innerHTML;
    assert.ok(modal.includes('data-bid'), 'an existing bundle renders as an existing row');
    assert.ok(modal.includes('value="bun-1"'),
      'the row carries the bundle id the RPC expects, taken from the view id');
    assert.ok(!modal.includes('data-new-size'),
      'an existing bundle is not offered as a new row');
  }

  /* 3. Editing is offered only while no work has been received. */
  {
    const { m, ctx } = load({
      view: async (name) => (name === 'cut_orders' ? [{ ...cutOrder, has_work: true }] : [bundle]),
    });
    await m.pageCutOrder('cut-1');
    assert.ok(!ctx.app.innerHTML.includes('id="cutEdit"'),
      'a cut order with received work must not offer the edit button');
    assert.ok(ctx.app.innerHTML.includes('مقفول للتعديل'),
      'and it must say why it is locked');
  }

  /* 4. Without work, the button is offered. */
  {
    const { m, ctx } = load({
      view: async (name) => (name === 'cut_orders' ? [cutOrder] : [bundle]),
    });
    await m.pageCutOrder('cut-1');
    assert.ok(ctx.app.innerHTML.includes('id="cutEdit"'),
      'an untouched cut order offers the edit button');
  }

  /* 5. Cancelled orders are not editable even without work. */
  {
    const { m, ctx } = load({
      view: async (name) => (name === 'cut_orders' ? [{ ...cutOrder, status: 'cancelled' }] : [bundle]),
    });
    await m.pageCutOrder('cut-1');
    assert.ok(!ctx.app.innerHTML.includes('id="cutEdit"'),
      'a cancelled cut order is not editable');
  }

  /* 6. A missing cut order says so instead of rendering an empty shell. */
  {
    const { m, ctx } = load({ view: async () => [] });
    await m.pageCutOrder('nope');
    assert.ok(ctx.app.innerHTML.includes('مش موجود'), 'a missing document is reported');
  }

  console.log('Cut order UI tests passed (list render, id mapping, edit gate, cancel, missing).');
})().catch((e) => { console.error(e); process.exit(1); });
