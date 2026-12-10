'use strict';

/* بوابة تسجيل الأخطاء في db.js: السجل للأخطاء البرمجية والمهمة بس.
   أكواد التشغيل المتوقعة وأكواد البيانات والشبكة العابرة ما بتتسجلش،
   وعيوب الكود/السكيما وأكواد الاتصال المهمة بتتسجل. */
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '..', 'preview', 'db.js'), 'utf8');

function harness() {
  const storage = new Map();
  storage.set('ob.session', JSON.stringify({
    access_token: 'qa-access', refresh_token: 'qa-refresh',
    user: { id: 'user-1' }, expires_at: Date.now() + 3600000,
  }));
  const calls = [];
  const localStorage = {
    getItem: (key) => storage.get(key) || null,
    setItem: (key, value) => storage.set(key, value),
    removeItem: (key) => storage.delete(key),
  };
  const window = {
    OB_SUPABASE_URL: 'https://qa.example.supabase.co',
    OB_SUPABASE_KEY: 'qa-anon',
    dispatchEvent: () => true,
    addEventListener: () => {},
    removeEventListener: () => {},
  };
  class CustomEvent { constructor(type, init) { this.type = type; this.detail = init && init.detail; } }
  const response = (status, body) => ({
    ok: status >= 200 && status < 300, status,
    text: async () => JSON.stringify(body), json: async () => body,
  });
  const fetch = async (url, init = {}) => {
    calls.push({ url: String(url), init });
    return response(200, []);
  };
  /* ERRORS: خريطة الترجمة في الواجهة. بنحاكي منها أكواد تشغيل مترجمة
     وأكواد عيوب مترجمة (E_SCHEMA_OUT_OF_DATE) اللي لازم تفضل تتسجل. */
  const ERRORS = {
    E_STAGE_DONE: 'المرحلة خلصت خلاص',
    E_SOME_BUSINESS_OUTCOME: 'نتيجة تشغيل معروفة',
    E_SCHEMA_OUT_OF_DATE: 'قاعدة البيانات ناقصة تحديث',
  };
  const context = {
    window, localStorage, fetch, CustomEvent, Date, Map, Set, Promise, JSON, Object, Array,
    String, Number, Math, encodeURIComponent, setTimeout, clearTimeout, AbortController,
    File: global.File, ERRORS,
    document: { addEventListener: () => {}, body: { innerHTML: '' } },
    console: { error: () => {}, log: () => {} },
  };
  vm.runInNewContext(source, context, { filename: 'db.js' });
  return { OB: window.OB, calls };
}

const wait = (ms) => new Promise((r) => setTimeout(r, ms));

(async () => {
  const h = harness();
  assert.equal(typeof h.OB.logError, 'function', 'OB.logError must exist');

  /* ما يتسجلش: نتائج تشغيل متوقعة ومعروفة للمستخدم */
  h.OB.logError('E_DUPLICATE', 'customers', 'rpc_x', 'مكرر');
  h.OB.logError('E_INSUFFICIENT_FUNDS', 'cash', 'rpc_y', 'رصيد مش كفاية');
  h.OB.logError('E_STAGE_DONE', 'orders', 'rpc_z', 'خلصت');
  h.OB.logError('E_SOME_BUSINESS_OUTCOME', 'orders', 'rpc_z2', 'تشغيل');
  h.OB.logError('23505', 'orders', 'rpc_z3', 'unique violation');
  /* ما يتسجلش: شبكة عابرة على E_UNKNOWN */
  h.OB.logError('E_UNKNOWN', 'worker-pay', 'render', 'السرفر مش راد. النت شغال');

  /* يتسجل: عيوب برمجية ومهمة */
  h.OB.logError('E_UNKNOWN', 'worker-pay', 'render2', 'حصل خطأ ومقدرناش نكمل');
  h.OB.logError('E_SCHEMA_OUT_OF_DATE', 'home', 'render', 'relation missing');
  h.OB.logError('42P01', 'orders', 'view', 'relation does not exist');
  h.OB.logError('E_REALTIME_SOCKET', 'realtime', 'realtime:ob', 'websocket error');
  h.OB.logError('E_REALTIME_JOIN', 'realtime', 'realtime:ob2', 'join refused');
  h.OB.logError('E_BRAND_NEWDefect'.toUpperCase(), 'reports', 'render', 'unknown code');

  await wait(1400);
  const logged = h.calls
    .filter((c) => c.url.includes('/rest/v1/rpc/rpc_log_app_error'))
    .map((c) => JSON.parse(c.init.body).p_code)
    .sort();
  assert.deepEqual(logged, [
    '42P01', 'E_BRAND_NEWDEFECT', 'E_REALTIME_JOIN', 'E_REALTIME_SOCKET',
    'E_SCHEMA_OUT_OF_DATE', 'E_UNKNOWN',
  ]);
  console.log('Error logging gate tests passed (operational/transient dropped; software/important logged).');
})().catch((error) => { console.error(error); process.exitCode = 1; });
