// tests/test_link.js -- what mixer/web/link.js sends when buttons are tapped quickly, or without a connection.   node tests/test_link.js
'use strict';
const fs = require('fs'), path = require('path'), vm = require('vm'), assert = require('assert');
const sent = [];
let es, release;
const win = {};
vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../mixer/web/link.js'), 'utf8'), {
  window: win, localStorage: { getItem: () => null, setItem() {} }, setInterval() {}, setTimeout: (f) => setImmediate(f),
  EventSource: function () { es = this; this.close = () => {}; this.readyState = 0; },
  fetch: (url, o) => { sent.push(o.body); return new Promise((r) => { release = r; }); },
});
const wait = async () => { for (let i = 0; i < 5; i++) await new Promise((r) => setImmediate(r)); };
(async () => {
  const L = win.Live;
  L.connect();
  L.mix(14, 5, 15); await wait(); assert.deepStrictEqual(sent, [], 'not connected yet');
  es.onmessage({ data: '{"v":1}' }); es.onmessage({ data: '{"v":1}' }); assert.strictEqual(L.status, 'on');
  L.mix(2, 0, 100); await wait(); assert.deepStrictEqual(sent, ['=m2.0 100\n'], 'nothing left over from before');
  L.mix(14, 5, 14); L.mix(14, 6, 16); L.mix(2, 0, 200); L.mix(2, 0, 300); release(); await wait();
  assert.strictEqual(sent[1], '=m14.5 14\n=m14.6 16\n=m2.0 300\n', 'both buttons, the newest of the fader');
  L.mix(14, 5, 15); es.onerror(); assert.strictEqual(L.status, 'lost'); L.mix(14, 6, 17); release(); await wait();
  es.onmessage({ data: '{"v":1}' }); L.mix(2, 1, 1); await wait();
  assert.strictEqual(sent[2], '=m2.1 1\n', 'tapped without a connection: not done later'); assert.strictEqual(sent.length, 3);
  console.log('link.js: passed');
})().catch((e) => { console.error('FAIL', e.message); process.exit(1); });
