// test_web_core.js -- core.js of the layout editor (mpc-live-web-e16, in the version of scripts/get-parts.py). Run from the repo root:
//   node tests/test_web_core.js [--write] [--lua <lua binary>]
// --write renews tests/mapping_vectors.json (then run tests/test_mapping.lua); --lua compares rings and
// value texts with the real scene script/e16mixer.lua.
'use strict';
const fs = require('fs'), path = require('path'), { execFileSync } = require('child_process');
process.chdir(path.join(__dirname, '..'));
const C = require('../build/parts/e16layout/package/core.js');
let pass = 0, bad = 0;
const sorted = (k, v) => (v && typeof v === 'object' && !Array.isArray(v) ? Object.fromEntries(Object.entries(v).sort(([a], [b]) => (a < b ? -1 : 1))) : v);
const eq = (a, b, what) => { const x = JSON.stringify(a, sorted), y = JSON.stringify(b, sorted); if (x === y) pass++; else { bad++; console.log(`FAIL ${what}: got ${x.slice(0, 300)}, want ${y.slice(0, 300)}`); } };
const errors = (m) => C.validate(m).filter((e) => e.level === 'error').map((e) => e.msg);
const throws = (f, what) => { try { f(); } catch (e) { pass++; return e.message; } bad++; console.log('FAIL ' + what + ': no error'); };
const one = (tpl, dir) => { const m = C.starter(); m.pages = []; const p = C.addPage(m, 1, tpl, dir); return [m, p, C.createSim()]; };

// labels
const L = (f, name, param, send, index) => C.formatLabel(f, { name, param, send, index: index || 1 });
eq(L('{name}', 'Kick', 'volume'), 'Kick', 'label name');
eq(L('{name}{send}', 'Kick', 'send2', 2), 'Kic2', 'label name+send');
eq(L('{name}S{send}', 'Kick', 'send2', 2), 'KiS2', 'label nameS+send');
eq(L('{name}{param}', 'Kick', 'volume'), 'KicV', 'label name+param');
eq(L('T{index}S{send}', 'x', 'send2', 2, 1), 'T1S2', 'label index');
eq(L('{name}{send}', 'Plugin 001', 'send3', 3), 'P13', 'label numbered name');
eq([L('{name}{param}', 'TR12', 'volume'), L('{name}S{send}', 'TR1', 'send1', 1), L('{name}S{send}', 'TR12', 'send1', 1), L('{name}', 'TR32', 'volume')], ['T12V', 'T1S1', '12S1', 'TR32'], 'the track number survives the cut');
eq(['Out 1/2', 'Out 11/12', 'Output 31/32', 'Submix 8', 'Return 2', 'Outro', 'Track 01', 'Track 32', 'Track 128', 'Kick'].map((n) => C.shortName(n)), ['O1', 'O11', 'O31', 'Sub8', 'Ret2', 'Outr', 'TR1', 'TR32', 'T128', 'Kick'], 'short channel names');
eq([L('{name}S{send}', 'Submix 1', 'send2', 2), L('{name}{param}', 'Out 11/12', 'volume'), L('{name}{param}', 'Submix 1', 'volume'), L('{name}{param}', 'Return 2', 'pan')], ['M1S2', 'O11V', 'Su1V', 'Re2P'], 'submix and output labels');
eq([1, 6, 16].map((index) => C.recLabel({ type: 'output', index })), ['RO1', 'RO11', 'RO31'], 'recording cell');
eq(C.shortName('Größe'), 'Gr??', 'umlauts are two bytes on the wire');

// every template is valid in both directions, export -> import changes nothing
for (const t of C.TEMPLATES) for (const d of ['up', 'down']) {
  const [m] = one(t.id, d);
  eq(C.validate(m), [], `template ${t.id} ${d}`);
  eq(C.normalize(C.clone(m)), m, `roundtrip ${t.id} ${d}`);
}
eq(C.validate(C.starter()), [], 'starter');
eq(one('vola', 'up')[1].slots.find((s) => s.source.index === 1).e16, 0, 'up: track 1 bottom left');
eq(one('vola', 'down')[1].slots.find((s) => s.source.index === 1).e16, 12, 'down: track 1 top left');
eq(one('volsend', 'down')[1].slots.filter((s) => s.source.index === 1).map((s) => s.e16), [12, 4], 'volume stays above the sends');

// send groups
{
  const [m, p, sim] = one('volsend');
  const vol = p.slots.find((s) => s.turn.param === 'volume'), snd = p.slots.filter((s) => s.turn.param === 'activeSend');
  C.act(m, p, sim, snd[0].e16, 'press');
  eq(C.title(m, p, sim), 'VOL 1-8 + SEND 2', 'page group: title follows');
  eq(C.cell(m, p, sim, snd[5].e16).text, 'T6S2', 'page group: every send cell follows');
  eq(C.cell(m, p, sim, vol.e16).text, 'TR1 ', 'volume cells stay');
  snd[1].sendGroup = 'encoder';
  C.act(m, p, sim, snd[1].e16, 'press');
  eq([C.cell(m, p, sim, snd[1].e16).text, C.cell(m, p, sim, snd[0].e16).text], ['T2S2', 'T1S2'], 'encoder group switches alone');
  C.act(m, p, sim, snd[1].e16, 'press');
  eq([C.cell(m, p, sim, snd[1].e16).text, C.cell(m, p, sim, snd[0].e16).text], ['T2S3', 'T1S2'], 'and again');
  p.sends = [1, 3]; sim.sends = {};
  C.act(m, p, sim, snd[0].e16, 'press'); eq(C.sendOf(p, C.resolve(m, p, snd[0]), sim.sends), 3, 'custom send list');
  C.act(m, p, sim, snd[0].e16, 'press'); eq(C.sendOf(p, C.resolve(m, p, snd[0]), sim.sends), 1, 'and it wraps');
}
// actions, hybrid, recording
{
  const [m, p, sim] = one('vola');
  C.act(m, p, sim, 0, 'press'); eq(C.cell(m, p, sim, 0).text, 'MUTE', 'mute');
  C.turn(m, p, sim, 1, 1); eq(C.cell(m, p, sim, 1).text, C.valueText('db', sim.ch.track2.volume), 'a turn shows the value');
  for (let i = 0; i < 50; i++) C.step(sim);
  eq(C.cell(m, p, sim, 1).text, 'TR2 ', 'then the name returns');
  eq([C.cell(m, p, sim, 11).kind, C.cell(m, p, sim, 12).kind], ['channel', 'qlink'], 'hybrid from track 13 on');
  p.slots.find((s) => s.e16 === 12).fallback = false; eq(C.cell(m, p, sim, 12).kind, 'dark', 'hybrid off for one encoder');
  delete p.fallback; eq(C.cell(m, p, sim, 13).kind, 'dark', 'no hybrid: dark');
  const [m2, p2, s2] = one('volm');
  C.act(m2, p2, s2, 11, 'hold'); C.act(m2, p2, s2, 13, 'hold');
  eq([C.title(m2, p2, s2), C.cell(m2, p2, s2, 13).text], ['TM VOLUME MASTER', 'RO3 '], 'recording');
  const [m3, p3, s3] = one('pan');
  C.turn(m3, p3, s3, 0, 5); C.act(m3, p3, s3, 0, 'press'); eq(C.cell(m3, p3, s3, 0).text, 'C   '.trim(), 'pan press centers');
}
// title bar
{
  const [m, p, s] = one('vola'), T = () => C.title(m, p, s), wait = (n) => { while (n--) C.step(s); };
  m.titleBar = {}; C.turn(m, p, s, 0, 1); eq(T(), 'VOLUME 1-16', 'default: mixer values stay out of the title');
  C.turn(m, p, s, 12, 0); eq(/^Macro 1 \d+%$/.test(T()), true, 'default: Q-Links show');
  m.titleBar = { mixer: 'turning', seconds: 1 }; s.ch.track1.volume = C.FULL; C.turn(m, p, s, 0, 1);
  eq(T(), 'Track 1 Volume +6.0 dB', 'value of the control moved last'); wait(49); eq(T(), 'Track 1 Volume +6.0 dB', 'still there'); wait(1); eq(T(), 'VOLUME 1-16', 'gone after a second');
  C.act(m, p, s, 0, 'press'); eq(T(), 'Track 1 Mute on', 'mute');
  p.titleBar = { mixer: 'stay', format: '{value} {name}', recMaster: 'REC', recPlace: 'after' }; s.rec.master = true; C.turn(m, p, s, 0, 0); wait(500);
  eq(T(), '+6.0 dB Track 1 REC', 'page overrides, mark behind'); s.rec.stems = true; eq(T(), '+6.0 dB Track 1 TM', 'both, from the defaults');
  s.ch.track1.name = 'A very long track name indeed'; eq(T().length, 24, 'fits'); eq(T().startsWith('+6.0 dB A very') && T().endsWith(' TM'), true, 'the name gives way');
  eq(C.titleValue(C.titleBar({}), 20, { name: 'Submix 1', param: 'Volume', value: '-0.7 dB' }), 'Subm1 Volume -0.7 dB', 'the channel number stays');
  p.titleBar = { mixer: 'stay', format: '{short_name} {short_param} {value}' }; s.rec.master = s.rec.stems = false; C.turn(m, p, s, 1, 100); eq(T(), 'TR2 Vol +6.0 dB', 'short name and parameter');
  p.titleBar.format = '{name} {short_param} {value}'; m.params = { volume: 'Lvl' }; eq(T(), 'Track 2 Lvl +6.0 dB', 'mixed, with an own abbreviation'); eq(errors(m), [], 'and valid');
  eq(C.normalize(C.clone(m)).params, { volume: 'Lvl' }, 'params survive the file'); eq(C.paramShort(m, 'send3'), 'Snd3', 'send keeps its number');
  { const tb = C.titleBar({}), line = C.titleValue(tb, 24, { name: 'A very long track name', param: 'Volume', value: '\u0001 dB', max: 4 });
    eq(['-inf', '-9.9', '-12', '+6.0'].map((v) => C.titleFill(line, v)), ['A very lon Volume -inf dB'.slice(0, 24), 'A very lo Volume -9.9 dB', 'A very lo Volume -12 dB', 'A very lo Volume +6.0 dB'].map((x, i) => (i ? x : 'A very lo Volume -inf dB')), 'the name keeps its length while the value changes'); }
  { const m = C.starter(), pg = C.addPage(m, 1, 'volq'), sim = C.createSim(), errs = () => C.validate(m).filter((e) => e.level === 'error');
    eq(errs(), [], 'volume + Q-Links is valid');
    eq([C.cell(m, pg, sim, 0).kind, C.cell(m, pg, sim, 8).text, C.cell(m, pg, sim, 15).text], ['channel', 'Cuto', 'Rele'], 'chosen Q-Links in the simulation');
    pg.fallback = { type: 'qlink', mode: 'project1' }; sim.counts.track = 6;
    eq([C.cell(m, pg, sim, 7).text, C.cell(m, pg, sim, 8).text], ['Rele', 'Cuto'], 'the hybrid filling still takes the Q-Link of the same place');
    pg.fallback.mode = pg.qlinkMode = 'last'; eq(errs(), [], 'last opened is valid'); eq(C.normalize(JSON.parse(JSON.stringify(m))), m, 'and survives saving');
    C.enterPage(sim, { qlinkMode: 'track', slots: [] }); C.enterPage(sim, pg); eq([C.cell(m, pg, sim, 7).text, C.cell(m, pg, sim, 8).text], ['S2  ', 'Pitc'], 'last opened: the Q-Links of the page before');
    C.enterPage(sim, { slots: [] }); C.enterPage(sim, pg); eq(C.cell(m, pg, sim, 8).text, 'Pitc', 'a page without Q-Links in between changes nothing');
    pg.fallback.mode = pg.qlinkMode = 'project1';
    pg.fallback.mode = 'track'; eq(errs().length, 1, 'two Q-Link modes on one page'); pg.fallback.mode = 'project1';
    eq(C.normalize(JSON.parse(JSON.stringify(m))), m, 'Q-Link pages survive saving');
    pg.slots[8].press = { action: 'toggleMute' }; eq(errs().length, 1, 'mute on a Q-Link'); delete pg.slots[8].press;
    delete pg.fallback; delete pg.qlinkMode; eq(errs().length, 8, 'Q-Link encoders need a mode');
    for (const k in C.MODES) eq(C.addPage(C.normalize({ format: 'oxie16-mapping', version: 1, pages: [] }), 1, 'q' + k).slots.length, 16, 'template ' + k); }
  p.titleBar.format = '{foo}'; eq(errors(m).length, 1, 'unknown title placeholder');
}
{
  const [m, p, s] = one('volm'); m.names = { submix: 'Bus', output: '' };
  eq([0, 8, 12].map((e) => C.cell(m, p, s, e).text), ['Bus1', 'Ret1', '1   '], 'own abbreviations'); eq(C.normalize(C.clone(m)).names, m.names, 'and they survive the file');
}
// tools
{
  const [m, p] = one('strip'); const d = C.duplicate(m, p, 2, 4);
  eq([d.page.title, d.page.short, d.page.slots.map((s) => s.source.index).slice(0, 4), d.dropped], ['STRIP 5-8', 'ST5-8', [5, 6, 7, 8], 0], 'duplicate with offset');
  const [m2, p2] = one('volm'); eq(C.duplicate(m2, p2, 2, 4).dropped, 8, 'channels past the end drop out');
  const before = C.clone(p.slots); C.flipRows(p); C.flipRows(p); eq(p.slots.map((s) => s.e16).sort(), before.map((s) => s.e16).sort(), 'flip twice');
}
// validator and import
{
  const bend = (f, tpl) => { const [m, p] = one(tpl || 'vola'); f(p.slots[0], p, m); return errors(m).length; };
  eq(bend((s) => { s.source = { type: 'output', index: 1 }; s.turn.param = 'send1'; }), 1, 'outputs have no sends');
  eq(bend((s) => { s.press = { action: 'cycleSend' }; }), 1, 'cycleSend needs a send encoder');
  eq(bend((s) => { s.sendGroup = 'encoder'; s.press = { action: 'cycleSend' }; }, 'send'), 0, 'own group on a send encoder');
  eq(bend((s) => { s.hold = { action: 'gotoPage', page: 'nope' }; }), 1, 'gotoPage target');
  eq(bend((s) => { s.hold = { action: 'newTrack', kind: 'Plugin' }; }), 0, 'new track');
  eq(bend((s) => { s.label = '{name}{send}'; }), 1, '{send} on a volume encoder');
  eq(bend((s) => { s.label = 'ABCD{name}'; }), 1, 'label too long');
  eq(bend((s) => { s.label = '{foo}'; }), 1, 'unknown placeholder');
  eq(bend((s) => { s.e16 = 5; }), 1, 'double encoder');
  eq(bend((s) => { s.source = { type: 'submix', index: 9 }; }), 1, 'index range');
  const edit = (f) => { const m = C.starter(); f(m); return () => C.normalize(m); };
  throws(() => C.normalize({}), 'foreign file'); throws(() => C.normalize(null), 'null');
  throws(edit((m) => { m.version = 2; }), 'newer version'); throws(edit((m) => { m.pages[0].slots[0].turn.param = 'constructor'; }), 'param from the prototype');
  throws(edit((m) => { m.colors.volume = 'red;}'; }), 'colour'); throws(edit((m) => { m.pages[0].slots[0].source = null; }), 'missing source');
}

// the default mapping: what the MPC uses without a file, shipped as templates/default.json
{
  const m = C.defaultMap(), text = JSON.stringify(m) + '\n', file = 'templates/default.json';
  eq(m.pages.map((p) => p.e16page).sort((a, b) => a - b), Array.from({ length: 16 }, (_, i) => i + 1), 'all 16 pages'); eq(C.validate(m), [], 'nothing to complain about');
  eq(C.normalize(JSON.parse(text)), m, 'survives saving'); eq(C.BUILTIN.length, 16, 'names'); eq(text.length < 50000, true, 'fits: ' + text.length);
  if (process.argv.includes('--write')) { fs.mkdirSync('templates', { recursive: true }); fs.writeFileSync(file, text); }
  eq(fs.existsSync(file) && fs.readFileSync(file, 'utf8').replace(/\r/g, '') === text, true, 'templates/default.json is current (else run with --write)');
}

// vectors for the Lua side
{
  const map = C.starter(), used = new Set(map.pages.map((p) => p.e16page));
  const free = () => { for (let i = 1; i <= 16; i++) if (!used.has(i)) { used.add(i); return i; } };
  C.addPage(map, free(), 'mix', 'down');
  const odd = C.addPage(map, free(), 'send'); odd.sends = [2, 4]; odd.defaults = { label: 'S{send}{name}', valueLed: true, color: 'param' };
  odd.slots[0].sendGroup = 'encoder'; odd.slots[1].sendGroup = 'A'; odd.slots[2].sendGroup = 'A'; odd.slots[3].label = 'T{index}'; odd.slots[4].fallback = false; odd.slots[5].valueLed = false;
  map.defaults = { meter: false };
  const names = ['Kick', 'Sub Bass', 'Plugin 001', 'Track 17', 'Größe', '', 'TR12', 'Out 11/12', 'Submix 3', 'Return 2'];
  const cases = [];
  map.pages.forEach((p, i) => [[], [0], [0, 0, 1], [0, 1, 1, 2, 7]].forEach((cycles) => {
    const st = {}, slots = p.slots.map((s) => C.resolve(map, p, s)), at = (e) => slots.find((r) => r.e16 === e);
    cycles.forEach((e) => C.cycleSend(p, C.groupKey(at(e)), st));
    cases.push({ page: i + 1, cycles, title: C.titleText(p, st), slots: slots.map((r) => {
      const send = C.sendOf(p, r, st), name = names[r.e16 % names.length];
      return { e16: r.e16, display: r.display, valueLed: r.valueLed, meter: r.meter, color: r.color, sendGroup: r.sendGroup, fallback: r.fallback, press: r.press.action, hold: r.hold.action,
        param: r.param === 'activeSend' ? 'send' + send : r.param, name, label: C.formatLabel(r.label, { name, param: r.param, send, index: C.channelNo(r.source) }) };
    }) });
  }));
  const shorts = [];
  for (const names of [{}, { track: 'T', submix: 'Bus', return: '', output: 'Out' }, { submix: 'SMX', track: 'Ä' }]) for (let room = 0; room <= 4; room++)
    for (const name of ['Track 01', 'track 128', 'Submix 1', 'Return 4', 'Out 1/2', 'Out 11/12', 'Output 31/32', 'Plugin 013', 'TR12', 'Kick', 'Sub Bass', 'Größe', '', 'A 1 B', 'Outro 5'])
      shorts.push({ names, room, name, short: C.fitName(name, room, C.abbrOf({ names })) });
  const pshorts = [];
  for (const params of [{}, { volume: 'Lvl', send: '', mute: 'M' }]) for (const key of ['volume', 'pan', 'send1', 'send4', 'mute', 'solo', 'none']) pshorts.push({ params, key, short: C.paramShort({ params }, key) });
  const colors = [], cmap = { colors: { volume: '#102030', mine: '#0000FF' } };
  for (const color of ['track', 'param', 'mine', '#ABCDEF']) for (const param of ['volume', 'send2', 'none'])
    colors.push({ map: cmap, color, param, rgb: parseInt(C.colorOf(cmap, { color }, param, '#000001').slice(1), 16) });
  const recs = [];
  for (const names of [{}, { record: 'REC' }, { record: '' }]) for (const source of [{ type: 'output', index: 1 }, { type: 'output', index: 6 }, { type: 'track', index: 3 }])
    recs.push({ names, source, label: C.recLabel(source, C.abbrOf({ names })) });
  const titles = [];
  for (const bar of [{}, { recPlace: 'after', recMaster: 'REC', recStems: 'STEM', recBoth: 'ALL', align: 'center' }, { format: '{value}|{param}|{name}', recMaster: '', mixer: 'stay', seconds: 5 }, { format: '{title}: {value}', qlink: 'off' }, { format: '{short_name} {short_param} {value}' }, { format: '{name} ({short_param}) {value}' }])
    for (const v of [{ name: 'TR1', param: 'Volume', value: '-3.2 dB' }, { name: 'A very long track name', param: 'Send 2', value: '100%' }, { name: 'Größe Out', param: '', value: 'C' }, { name: 'Submix 1', param: 'Volume', value: '-10 dB in total' }, { name: 'Out 11/12', param: 'Volume', value: '-10 dB in total' }, { name: 'Out 11/12', param: 'Mute', value: 'on' }, { name: 'A very long track name', param: 'Volume', value: '\u0001 dB', max: 4 }, { name: 'TR1', param: 'Pan', value: '\u0001', max: 3 }])
      for (const [stems, master] of [[false, false], [true, false], [false, true], [true, true]]) {
        const tb = C.titleBar(map, { titleBar: bar }), tag = C.recTag(tb, stems, master); v.title = 'A LONG TITLE OF 24 CHARS'; v.short_name = C.shortName(v.name); v.short_param = v.param.slice(0, 3);
        titles.push({ bar, v: Object.assign({}, v), stems, master, value: C.titleLine(tb, C.titleValue(tb, 24 - (tag ? tag.length + 1 : 0), v), tag), plain: C.titleLine(tb, v.title, tag), rest: tb.align + tb.mixer + tb.qlink + tb.seconds });
      }
  const text = JSON.stringify({ map, cases, titles, shorts, recs, pshorts, colors }) + '\n', file = 'tests/mapping_vectors.json';
  if (process.argv.includes('--write')) fs.writeFileSync(file, text);
  eq(fs.existsSync(file) && fs.readFileSync(file, 'utf8').replace(/\r/g, '') === text, true, 'mapping_vectors.json is current (else run with --write)');
}

// rings and value texts against the real scene
const at = process.argv.indexOf('--lua');
if (at > 0) {
  const lines = execFileSync(process.argv[at + 1], ['tests/dump_scene.lua'], { encoding: 'utf8', maxBuffer: 1 << 26 }).trim().split(/\r?\n/);
  let diff = 0;
  for (const line of lines) {
    const [head, leds, text] = line.split('|'), [page, value, vu, ...rgb] = head.split(' ').map(Number);
    const vol = page === 13, st = page - 100, map = st >= 0, scale = map ? ['pct', 'db', 'pan'][st & 3] : vol ? 'db' : page === 9 ? 'pan' : 'pct';
    const mine = C.ledRing({ value, scale, rgb, valueLed: map ? !!(st & 4) : vol, meter: map ? !!(st & 8) : vol, vu }).flat().map((c) => Math.floor(c / 10)).join(' ');
    const back = value - 455 < 0 && value + 455 > C.FULL ? null : C.valueText(scale, value);
    if (mine !== leds || (text !== '?' && text !== back)) { if (diff++ < 5) console.log(`FAIL scene ${head}: ${leds} "${text}" / core ${mine} "${back}"`); }
  }
  eq([lines.length > 1000, diff], [true, 0], `rings and texts equal script/e16mixer.lua in ${lines.length} cases`);
  console.log(`compared ${lines.length} cases with the real scene`);
}
console.log(`${pass} passed, ${bad} failed`);
process.exit(bad ? 1 : 0);
