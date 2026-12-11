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
/* الـmarker سطر فاضي وبعده تعليق القسم — من غير حساسية لنهايات الأسطر
   (CRLF على ويندوز وLF على لينكس كانوا بيكسروا البحث الحرفي). */
const endRel = core.slice(start).search(/\r?\n[ \t\r]*\n\/\* وقت واسم جدول/);
const end = endRel === -1 ? -1 : start + endRel;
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


/* The shared date picker uses a Saturday-first 6-week grid and preserves ISO dates. */
const gridStart = core.indexOf('const datePickerMonthGrid =');
const gridEndRel = core.slice(gridStart).search(/\r?\n[ \t\r]*\nlet activeDatePickerInput/);
const gridEnd = gridEndRel === -1 ? -1 : gridStart + gridEndRel;
assert.notEqual(gridStart, -1, 'shared calendar grid helper must exist');
assert.notEqual(gridEnd, -1, 'calendar grid helper must have a stable end marker');
const calendarContext = {};
vm.runInNewContext(core.slice(0, 0) +
  core.slice(start, end)
  + '\n' + core.slice(gridStart, gridEnd)
  + '\nglobalThis.__grid = datePickerMonthGrid;', calendarContext);
const marchGrid = calendarContext.__grid(2026, 2);
assert.equal(marchGrid.length, 42, 'calendar must render six complete weeks');
assert.equal(marchGrid[0], '2026-02-28', 'March 2026 grid must begin on Saturday');
assert.equal(marchGrid[7], '2026-03-07', 'each calendar row must start on Saturday');
assert.equal(marchGrid.includes('2026-03-31'), true, 'calendar must include month end');
assert.equal(core.includes("event.target.closest('input.date-in')"), true,
  'all shared date-in fields must open the calendar on click');
assert.equal(core.includes("input.value = formatDmy(iso)"), true,
  'calendar selection must write the existing manual-entry format');
const pickerCss = fs.readFileSync(path.join(root, 'preview/interaction-tables.css'), 'utf8');
const indexHtml = fs.readFileSync(path.join(root, 'preview/index.html'), 'utf8');
assert.equal(indexHtml.includes('.date-picker-popover{'), false,
  'calendar styling must stay out of the first HTML document');
assert.equal(pickerCss.includes('.date-picker-popover{'), true,
  'the shared calendar popover must have responsive styling');
assert.equal(pickerCss.includes('date-in{padding-inline-end:'), true,
  'date fields must show a calendar affordance while remaining text inputs');

console.log('LOCAL DATE TEST: Egypt midnight boundary and inclusive range checks passed');
