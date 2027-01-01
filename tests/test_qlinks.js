// test_qlinks.js -- the Q-Link layouts in the editor (mpc-live-web-e16, in the version of scripts/get-parts.py), and that the MPC (qmatch.lua) sees them the same way.
// From the repo root: node tests/test_qlinks.js [--lua path/to/lua5.4]
'use strict';
const assert = require('assert'), fs = require('fs'), os = require('os'), path = require('path'), { execFileSync } = require('child_process');
const Q = require('../build/parts/e16layout/package/qlinks.js');
let n = 0;
const test = (name, f) => { try { f(); n++; } catch (e) { console.log('FAIL ' + name + '\n     ' + e.message); process.exitCode = 1; } };
const names = (...a) => Array.from({ length: 16 }, (_, i) => a[i] || '');
const A = names('Cutoff', 'Resonance', 'Env Amount', 'Drive', 'Attack'), B = names('Cutoff', 'Resonance', 'Width', 'Pan'), D = names('Zoom', 'Scroll', 'Swing');

test('names', () => {
  for (const [a, b] of [['Audio 004 (Model)', 'MODEL'], ['Pad (Lead) (Tune)', 'TUNE'], ['Mix (%)', 'MIX'], ['12 (Dry)', '12DRY'], ['Time_Division ', 'TIMEDIVISION'], ['', ''], ['A (b (c))', 'BC']]) assert.equal(Q.norm(a), b);
});
test('the first edit makes a layout that knows its screen', () => {
  const q = Q.empty(), L = Q.create(q, A, 'screen');
  assert.deepEqual(Q.anchors(L), [{ name: 'Cutoff', at: 0 }, { name: 'Resonance', at: 1 }]);
  assert.equal(L.title, 'Cutoff / Resonance');
  assert.equal(Q.best(q, A, 'screen'), L); assert.equal(Q.best(q, D, 'screen'), null); assert.equal(Q.best(q, A, 'project1'), null);
  assert.equal(Q.create(q, names(), 'screen'), null);
  assert.deepEqual(Q.anchors(Q.create(Q.empty(), names('', 'X', '', 'Y'), 'screen')).map((a) => a.at), [1, 3]);
});
test('a second screen with the same first two names gets one more', () => {
  const q = Q.empty(), a = Q.create(q, A, 'screen'), b = Q.create(q, B, 'screen');
  assert.deepEqual(Q.anchors(b).map((x) => x.at), [0, 1, 2]);
  assert.equal(Q.best(q, A, 'screen'), a); assert.equal(Q.best(q, B, 'screen'), b);
  assert.equal(Q.clash(q, a), null); assert.equal(Q.clash(q, b), null);
  assert(Q.setAnchor(b, 2, false)); assert.equal(Q.clash(q, b), a); assert.equal(Q.suggest(b, a), 2);
  assert.equal(Q.differ(a, B), 3);
});
test('anchors: one to four on a screen', () => {
  const q = Q.empty(), L = Q.create(q, A, 'screen');
  assert(Q.setAnchor(L, 2, true, A[2])); assert(Q.setAnchor(L, 3, true, A[3])); assert(!Q.setAnchor(L, 4, true, A[4]));
  for (const i of [0, 1, 2]) assert(Q.setAnchor(L, i, false)); assert(!Q.setAnchor(L, 3, false));
  L.mode = 'track'; assert(Q.setAnchor(L, 3, false)); assert.equal(Q.best(q, D, 'track'), L);
});
test('moving keeps all 16, label and color travel along', () => {
  const q = Q.empty(), L = Q.create(q, A, 'screen');
  Q.change(L, 0, { label: 'CUT' }, A); Q.swap(L, 0, 5, A); Q.swap(L, 5, 9, A);
  const p = Q.places(L, A);
  assert.deepEqual(p.map((x) => x.src).sort((a, b) => a - b), [...Array(16).keys()]);
  assert.equal(p[9].src, 0); assert.equal(p[9].label, 'CUT'); assert.equal(p[0].src, 5);
  Q.swap(L, 5, 9, A); Q.swap(L, 0, 5, A); Q.change(L, 0, { label: '' }, A); assert.deepEqual(L.slots, []);
  assert(Q.looks(L, 0, A)); assert(!Q.looks(L, 0, D));
});
test('files made by hand', () => {
  const q = Q.normalize(JSON.parse(fs.readFileSync('modular_track_name_matching/screen.example.json', 'utf8')));
  assert(q.pages.length); for (const L of q.pages) assert.equal(new Set(Q.places(L).map((x) => x.src)).size, 16);
  assert.throws(() => Q.normalize({ format: 'oxie16-mapping' })); assert.throws(() => Q.normalize({ format: 'oxie16-qlayout', version: 2, pages: [] }));
});

const k = process.argv.indexOf('--lua');
if (k > 0) {
  let seed = 5; const rnd = (m) => { seed = (seed * 1103515245 + 12345) % 2147483648; return Math.floor(seed / 2147483648 * m); };
  const words = ['Cutoff', 'Resonance', 'Audio 1 (Drive)', 'Time Division', 'Swing', 'Zoom', '', 'Env Amount', 'Attack', 'Decay'];
  const cases = [];
  for (let c = 0; c < 300; c++) {
    const q = Q.empty(), pick = () => names(...Array.from({ length: 16 }, () => words[rnd(words.length)])), modes = Object.keys(Q.MODES), seen = [];
    for (let i = 0; i < 1 + rnd(5); i++) {
      const nm = seen.length && rnd(2) ? seen[0].map((x) => (rnd(4) ? x : words[rnd(words.length)])) : pick(); seen.push(nm);
      const L = Q.create(q, nm, modes[rnd(2)]); if (!L) continue;
      for (let m = 0; m < rnd(6); m++) Q.swap(L, rnd(16), rnd(16), nm);
      if (rnd(2)) Q.change(L, rnd(16), { label: 'L' + i }, nm); if (rnd(2)) Q.change(L, rnd(16), { color: '#102030' }, nm); if (rnd(3) === 0) Q.change(L, rnd(16), { hidden: true }, nm);
      if (rnd(4) === 0) Q.setAnchor(L, rnd(16), true, nm[rnd(16)]);
      if (rnd(5) === 0) Q.anchors(L).forEach((a) => { delete a.at; });
    }
    for (const nm of [...seen, pick()]) for (const mode of modes.slice(0, 2)) {
      const L = Q.best(q, nm, mode);
      cases.push({ q: JSON.stringify(q), names: nm, mode, want: !L ? 'none' : L.id + ' ' + Q.places(L, nm).map((p) => { const o = Q.looks(L, p.src, nm); return p.hidden ? '-' : p.src + (o ? p.label : '') + (o && p.color ? 'c' : ''); }).join(' ') });
    }
  }
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'oxq'));
  fs.writeFileSync(path.join(dir, 'c.json'), JSON.stringify(cases));
  fs.writeFileSync(path.join(dir, 'c.lua'), `
local J, QM = dofile("modular_track_name_matching/qjson.lua"), dofile("modular_track_name_matching/qmatch.lua")
local bad, n = 0, 0
for _, c in ipairs(J.decode(io.open(arg[1], "rb"):read("a"))) do
  local C, errs = QM.compile(J.decode(c.q)); assert(#errs == 0, errs[1] and errs[1].path .. errs[1].msg)
  local nm = {} for i = 0, 15 do nm[i] = c.names[i + 1] end
  local rd = QM.read(nm); local p, got = QM.best(C, rd, c.mode), "none"
  if p then local s, t = QM.resolve(C, p, rd).slots, { p.id } for i = 0, 15 do t[#t + 1] = s[i].src and s[i].src .. (s[i].label or "") .. (s[i].color and "c" or "") or "-" end got = table.concat(t, " ") end
  n = n + 1
  if got ~= c.want then bad = bad + 1 if bad < 4 then print("editor " .. c.want .. "\\nMPC    " .. got) end end
end
print(n .. " cases, " .. bad .. " different")`);
  const out = execFileSync(process.argv[k + 1], [path.join(dir, 'c.lua'), path.join(dir, 'c.json')], { encoding: 'utf8' });
  console.log(out.trim());
  if (!/ 0 different/.test(out)) process.exitCode = 1;
  fs.rmSync(dir, { recursive: true });
}
console.log(n + ' passed');
