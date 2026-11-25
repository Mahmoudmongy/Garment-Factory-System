'use strict';

/* Regression test for the factory-local date contract (Egypt timezone). */
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

process.env.TZ = 'Africa/Cairo';

const root = path.resolve(__dirname, '..');
const core = fs.readFileSync(path.join(root, 'preview/js/00-core.js'), 'utf8');
const start = core.indexOf('const localDateIso =');
const end = core.indexOf('\n\n/* وقت واسم جدول', start);
assert.notEqual(start, -1, 'localDateIso helper must exist in 00-core.js');
assert.notEqual(end, -1, 'date helper block must have a stable end marker');

const source = core.slice(start, end)
  + '\nglobalThis.__dateHelpers = { localDateIso, todayIso, inRange };';
const context = {};
vm.runInNewContext(source, context);
const { localDateIso, todayIso, inRange } = context.__dateHelpers;

/* 00:30 in Cairo is still the same business day, although UTC is the prior day. */
const cairoMidnight = new Date('2026-11-26T00:30:00+02:00');
assert.equal(cairoMidnight.toISOString().slice(0, 10), '2026-11-25');
assert.equal(localDateIso(cairoMidnight), '2026-11-26');
assert.equal(todayIso(), localDateIso(new Date()));

/* Date-only values and timestamp values are compared by their calendar date. */
assert.equal(inRange('2026-11-26T00:15:00+02:00', '2026-11-26', '2026-11-26'), true);
assert.equal(inRange('2026-11-25T23:59:00+02:00', '2026-11-26', '2026-11-27'), false);
assert.equal(inRange('2026-11-27', '2026-11-26', '2026-11-27'), true);
assert.equal(inRange(null, '2026-11-26', '2026-11-27'), false);

/* Dashboard and reports must not convert local calendar dates through UTC. */
for (const file of ['preview/js/02-home.js', 'preview/js/29-analytics.js', 'preview/js/30-reports.js']) {
  const text = fs.readFileSync(path.join(root, file), 'utf8');
  assert.equal(text.includes('toISOString().slice(0, 10)'), false,
    file + ' must use the shared local-date formatter');
}

console.log('LOCAL DATE TEST: Egypt midnight boundary and inclusive range checks passed');
