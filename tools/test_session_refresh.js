'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '..', 'preview', 'db.js'), 'utf8');

function harness({ expiresAt = Date.now() + 3600000, refreshFailure = false } = {}) {
  const storage = new Map();
  storage.set('ob.session', JSON.stringify({
    access_token: 'old-access', refresh_token: 'old-refresh',
    user: { id: 'user-1' }, expires_at: expiresAt,
  }));
  const calls = [];
  let rest401Once = false;
  let refreshCount = 0;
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
  const fetch = async (url, init = {}) => {
    calls.push({ url: String(url), init });
    if (String(url).includes('/auth/v1/token?grant_type=refresh_token')) {
      refreshCount += 1;
      if (refreshFailure) return response(400, { msg: 'invalid refresh token' });
      return response(200, {
        access_token: 'new-access-' + refreshCount,
        refresh_token: 'new-refresh-' + refreshCount,
        user: { id: 'user-1' }, expires_in: 3600,
      });
    }
    if (String(url).includes('/rest/v1/') && rest401Once) {
      rest401Once = false;
      return response(401, { message: 'JWT expired' });
    }
    return response(200, []);
  };
  function response(status, body) {
    return { ok: status >= 200 && status < 300, status,
      text: async () => JSON.stringify(body), json: async () => body };
  }
  const context = {
    window, localStorage, fetch, CustomEvent, Date, Map, Set, Promise, JSON, Object, Array,
    String, Number, Math, encodeURIComponent, setTimeout, clearTimeout, AbortController,
    File: global.File,
    document: { addEventListener: () => {}, body: { innerHTML: '' } },
    console: { error: () => {}, log: () => {} },
  };
  vm.runInNewContext(source, context, { filename: 'db.js' });
  return { OB: window.OB, calls, storage,
    expireOnce: () => { rest401Once = true; },
    refreshCount: () => refreshCount };
}

(async () => {
  {
    const h = harness({ expiresAt: Date.now() - 1000 });
    await h.OB.view('orders');
    assert.equal(h.refreshCount(), 1);
    const read = h.calls.find((c) => c.url.includes('/rest/v1/v_ui_orders'));
    assert.equal(read.init.headers.Authorization, 'Bearer new-access-1');
  }
  {
    const h = harness({ expiresAt: Date.now() - 1000 });
    const [a, b] = await Promise.all([h.OB.view('orders'), h.OB.view('orders')]);
    assert.deepEqual([...a], [...b]);
    assert.equal(h.refreshCount(), 1);
    assert.equal(h.calls.filter((c) => c.url.includes('/rest/v1/v_ui_orders')).length, 1);
  }
  {
    const h = harness();
    h.expireOnce();
    await h.OB.view('orders');
    assert.equal(h.refreshCount(), 1);
    const reads = h.calls.filter((c) => c.url.includes('/rest/v1/v_ui_orders'));
    assert.equal(reads.length, 2);
    assert.equal(reads[1].init.headers.Authorization, 'Bearer new-access-1');
  }
  {
    const h = harness({ expiresAt: Date.now() - 1000, refreshFailure: true });
    await assert.rejects(h.OB.view('orders'),
      (error) => error.message === 'E_NO_SESSION' && error.status === 401);
    assert.equal(h.OB.currentUser(), null);
    assert.equal(h.refreshCount(), 1);
  }
  console.log('Session refresh tests passed (expiry, single-flight, 401 retry, invalid refresh cleanup).');
})().catch((error) => { console.error(error); process.exitCode = 1; });
