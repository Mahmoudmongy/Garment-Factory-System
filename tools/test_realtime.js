'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');

const source = fs.readFileSync(
  require('node:path').join(__dirname, '..', 'preview', 'js', '95-realtime.js'),
  'utf8',
);

function createHarness(currentUser = true) {
  let nextTimer = 0;
  const timeouts = new Map();
  const intervals = new Map();
  const events = [];
  const errors = [];

  class FakeWebSocket {
    static instances = [];
    constructor(url) {
      this.url = url;
      this.readyState = 0; // CONNECTING
      this.sent = [];
      FakeWebSocket.instances.push(this);
    }
    open() {
      this.readyState = 1; // OPEN
      if (this.onopen) this.onopen();
    }
    send(raw) {
      this.sent.push(JSON.parse(raw));
    }
    message(payload) {
      if (this.onmessage) this.onmessage({ data: JSON.stringify(payload) });
    }
    close() {
      if (this.readyState === 3) return;
      this.readyState = 3; // CLOSED
      if (this.onclose) this.onclose();
    }
  }

  const context = {
    window: {
      OB: {
        supabaseUrl: 'https://qa.example.supabase.co',
        supabaseKey: 'qa-anon-key',
        currentUser: () => currentUser,
        session: () => ({ access_token: 'qa-user-access-token' }),
        onRealtime: (tables) => events.push(tables),
        logError: (...args) => errors.push(args),
      },
    },
    WebSocket: FakeWebSocket,
    setTimeout(fn, delay) {
      const id = ++nextTimer;
      timeouts.set(id, { fn, delay });
      return id;
    },
    clearTimeout(id) { timeouts.delete(id); },
    setInterval(fn, delay) {
      const id = ++nextTimer;
      intervals.set(id, { fn, delay });
      return id;
    },
    clearInterval(id) { intervals.delete(id); },
    encodeURIComponent,
    JSON,
    String,
    Math,
  };

  vm.runInNewContext(source, context, { filename: '95-realtime.js' });

  function runTimeout(delay) {
    const found = [...timeouts.entries()].find(([, item]) => item.delay === delay);
    assert.ok(found, `expected a scheduled timeout of ${delay}ms`);
    const [id, item] = found;
    timeouts.delete(id);
    item.fn();
  }

  return {
    OB: context.window.OB,
    FakeWebSocket,
    events,
    errors,
    timeouts,
    intervals,
    runTimeout,
  };
}

(async () => {
// Starting twice must not create duplicate sockets. The join must carry the
// authenticated user's access token, and a successful join triggers one resync.
{
  const h = createHarness(true);
  h.OB.realtime.start();
  await Promise.resolve();
  assert.equal(h.FakeWebSocket.instances.length, 1, 'start is idempotent');
  const socket = h.FakeWebSocket.instances[0];
  socket.open();

  const join = socket.sent.find((message) => message.event === 'phx_join');
  assert.ok(join, 'socket sends a channel join');
  assert.equal(join.payload.access_token, 'qa-user-access-token');

  socket.message({ event: 'phx_reply', ref: join.ref, payload: { status: 'ok' } });
  assert.equal(h.OB.realtime.isConnected(), true);
  h.runTimeout(250);
  assert.deepEqual([...h.events[0]], ['resync']);

  socket.message({ event: 'postgres_changes', payload: { data: { table: 'floor_signals' } } });
  socket.message({ event: 'postgres_changes', payload: { data: { table: 'floor_signals' } } });
  h.runTimeout(250);
  assert.deepEqual([...h.events[1]], ['floor_signals'], 'burst events are coalesced');

  h.OB.realtime.stop();
  assert.equal(h.OB.realtime.isConnected(), false);
  assert.equal(h.timeouts.size, 0, 'stop clears pending timeouts');
  assert.equal(h.intervals.size, 0, 'stop clears heartbeat');
  socket.message({ event: 'postgres_changes', payload: { data: { table: 'floor_signals' } } });
  assert.equal(h.events.length, 2, 'events after stop are ignored');
}

// A failed join closes the dead socket and retries with bounded exponential
// backoff. Stopping during backoff cancels the retry.
{
  const h = createHarness(true);
  h.OB.realtime.start();
  await Promise.resolve();
  const first = h.FakeWebSocket.instances[0];
  first.open();
  const firstJoin = first.sent.find((message) => message.event === 'phx_join');
  first.message({
    event: 'phx_reply',
    ref: firstJoin.ref,
    payload: { status: 'error', response: { reason: 'publication unavailable' } },
  });
  assert.equal(first.readyState, 3, 'failed join closes the socket');
  assert.equal(h.OB.realtime.isConnected(), false);
  assert.equal(h.errors.length, 1, 'failed join is logged');
  h.runTimeout(1000);

  assert.equal(h.FakeWebSocket.instances.length, 2, 'first reconnect is attempted');
  const second = h.FakeWebSocket.instances[1];
  second.open();
  const secondJoin = second.sent.find((message) => message.event === 'phx_join');
  second.message({
    event: 'phx_reply',
    ref: secondJoin.ref,
    payload: { status: 'error', response: { reason: 'still unavailable' } },
  });
  assert.equal(h.timeouts.size, 1);
  assert.equal([...h.timeouts.values()][0].delay, 2000, 'backoff grows after repeated join failures');

  h.OB.realtime.stop();
  assert.equal(h.timeouts.size, 0, 'logout cancels reconnect backoff');
  assert.equal(h.intervals.size, 0, 'logout clears heartbeat');
}

console.log('Realtime client tests passed (idempotent start, auth join, coalescing, failure retry/backoff, stop cleanup).');
})().catch((error) => { console.error(error); process.exitCode = 1; });
