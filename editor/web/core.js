// core.js -- mapping rules and the E16/MPC simulation, no DOM. Runs in the browser (window.Core) and in
// node (tests/test_web_core.js). The device side is src/mapping.lua; tests/mapping_vectors.json keeps
// both in step. ledRing() and valueText() mirror paintRing() and text() of script/e16mixer.lua.
(function (root, factory) {
  if (typeof module === 'object' && module.exports) module.exports = factory();
  else root.Core = factory();
})(typeof self !== 'undefined' ? self : this, function () {
  'use strict';
  const FULL = 16383, N = 16, TITLE_MAX = 24;
  const GAIN = 455, FINE = 8, OWN = 15, SHOW = 50;          // e16mixer.lua: turn step, fine divisor, tick windows
  const has = (o, k) => o != null && Object.prototype.hasOwnProperty.call(o, k);
  const clone = (o) => JSON.parse(JSON.stringify(o));
  const clamp = (x, a, b) => Math.max(a, Math.min(b, x));

  const TYPES = {
    track: { name: 'Track', max: 128, sends: true },
    submix: { name: 'Submix', max: 8, sends: true },
    return: { name: 'Return', max: 4, sends: false },
    output: { name: 'Output', max: 16, sends: false },
    qlink: { name: 'Q-Link', max: 16, sends: false },        // Q-Link n of the page's mode: brings its own name, value and press
  };
  const QLINK_ACTIONS = ['none', 'gotoPage', 'recStems', 'newTrack'];     // what press and hold can do on such an encoder; none = the Q-Link's own press
  const qlinkMode = (page) => page.qlinkMode || (page.fallback && page.fallback.mode) || '';   // the MPC has ONE Q-Link mode at a time
  const ABBR = { track: 'TR', submix: 'Sub', return: 'Ret', output: 'O', record: 'RO' }, ABBR_MAX = 3;   // map.names overrides them
  const PARAM_SHORT = { volume: 'Vol', pan: 'Pan', send: 'Snd', mute: 'Mute', solo: 'Solo' }, PARAM_SHORT_MAX = 6;   // map.params overrides them
  const PARAMS = {
    volume: 'Volume', pan: 'Pan', send1: 'Send 1', send2: 'Send 2', send3: 'Send 3', send4: 'Send 4',
    activeSend: 'Send (switchable)', none: 'nothing',
  };
  const TRACK_KINDS = ['Drum', 'Keygroup', 'Plugin', 'MIDI', 'CV', 'Audio'];   // one template each, as in OXIE16.lua
  const ACTIONS = {
    none: 'nothing', toggleMute: 'Mute on/off', toggleSolo: 'Solo on/off', toggleMinMax: '0% / 100%',
    setValue: 'Set value', cycleSend: 'Next send', gotoPage: 'Open page',
    recStems: 'Record tracks', recMaster: 'Record outputs',
    newTrack: 'New track from template',
  };
  const DISPLAYS = { auto: 'automatic', db: 'dB', pan: 'Pan (L/C/R)', pct: 'Percent', none: 'no value' };
  const MODES = { project1: 'Project 1', project2: 'Project 2', track: 'Track', screen: 'Screen', last: 'last opened' };   // last = the page leaves the MPC's mode alone
  const GROUPS = ['page', 'encoder', 'A', 'B', 'C', 'D'];
  const PARAM_COLORS = {
    volume: '#00FF33', pan: '#FFD500', send1: '#00F7FF', send2: '#4D7CFF', send3: '#C05CFF', send4: '#FF4DA6',
  };
  // the title bar; a mapping and each page can override single fields. These defaults are today's behaviour.
  const TITLE_BAR = {
    align: 'left', recMaster: 'M', recStems: 'T', recBoth: 'TM', recPlace: 'before',
    mixer: 'off', qlink: 'stay', seconds: 2, format: '{name} {param} {value}',
  };
  const TITLE_CHOICES = {
    align: { left: 'left', center: 'center', right: 'right' },
    recPlace: { before: 'before the title', after: 'after the title' },
    mixer: { off: 'never', turning: 'for a moment', stay: 'until the page changes' },
    qlink: { off: 'never', turning: 'for a moment', stay: 'until the page changes' },
  };
  const REC_TEXT_MAX = 6;
  // what the E16 shows on the pages a mapping does not name (they keep their current function)

  const isSend = (p) => /^send[1-4]$/.test(p) || p === 'activeSend';
  const paramAllowed = (type, param) => !isSend(param) || TYPES[type].sends;

  // ---------------------------------------------------------------- resolve: slot -> page.defaults -> defaults -> built-in
  function resolve(map, page, slot) {
    const pick = (k, dflt) => {
      for (const o of [slot, page.defaults, map.defaults]) if (has(o, k) && o[k] !== null) return o[k];
      return dflt;
    };
    const param = pick('turn', { param: 'none' }).param;
    let display = pick('display', 'auto');
    if (display === 'auto') display = param === 'volume' ? 'db' : param === 'pan' ? 'pan' : isSend(param) ? 'pct' : 'none';
    return {
      e16: slot.e16, source: slot.source, param, display,
      press: pick('press', { action: 'none' }), hold: pick('hold', { action: 'none' }),
      valueLed: pick('valueLed', param === 'volume'), meter: pick('meter', param === 'volume'),
      label: pick('label', '{name}'), color: pick('color', 'track'),
      sendGroup: pick('sendGroup', 'page'), fallback: pick('fallback', true) !== false,
    };
  }

  // ---------------------------------------------------------------- labels
  function ascii(s) {                                       // the wire is 7 bit: every other BYTE prints as "?"
    let out = '';
    for (const ch of String(s == null ? '' : s)) {
      const c = ch.codePointAt(0);
      out += c >= 32 && c <= 126 ? ch : '?'.repeat(c < 0x80 ? 1 : c < 0x800 ? 2 : c < 0x10000 ? 3 : 4);
    }
    return out;
  }
  // outputs are counted in pairs: output 6 is "Out 11/12" and shows as O11
  const channelNo = (s) => (s.type === 'output' ? 2 * s.index - 1 : s.index);
  const channelText = (s) => (s.type === 'output' ? `${2 * s.index - 1}/${2 * s.index}` : String(s.index));
  const abbrOf = (map) => Object.assign({}, ABBR, map.names);
  // A name in `room` characters. Default names get the abbreviation of their channel type ("Track 12" -> TR12,
  // "Out 11/12" -> O11), "Plugin 001" is P1, anything else its first 4 characters. The number survives every cut.
  function fitName(name, room, abbr) {
    name = String(name || ''); abbr = abbr || ABBR;
    const d = /^(track|submix|return)\s+(\d+)$/i.exec(name), o = /^out(?:put)?\s+(\d+)\/?\d*$/i.exec(name), g = /^([A-Za-z])[A-Za-z]*\s+(\d+)$/.exec(name);
    const type = d ? d[1].toLowerCase() : o ? 'output' : null;
    let w, n;
    if (type) { w = ascii(abbr[type]); n = d ? d[2] : o[1]; } else if (g) { w = g[1]; n = g[2]; } else {
      const s = ascii(name.replace(/\s/g, '')).slice(0, 4), m = /^([A-Za-z]+)(\d+)$/.exec(s);
      if (!m) return s.slice(0, room);
      w = m[1]; n = m[2];
    }
    if (type || g) n = String(parseInt(n, 10));
    const k = room - n.length;
    if (w.length <= k || k < 0) return (w + n).slice(0, room);
    return (type === 'submix' && k === 1 && w[0] === 'S' ? 'M' : w.slice(0, k)) + n;      // S1 would read as send 1
  }
  const shortName = (name, abbr) => fitName(name, 4, abbr);
  const paramLetter = (p) => (p === 'volume' ? 'V' : p === 'pan' ? 'P' : isSend(p) ? 'S' : '');
  function formatLabel(fmt, v) {
    const rest = fmt.replace(/\{(\w+)\}/g, (all, k) => (k === 'name' ? '\u0000' : k === 'send' ? String(v.send || '')
      : k === 'param' ? paramLetter(v.param) : k === 'index' ? String(v.index) : ''));
    const names = rest.split('\u0000').length - 1;
    const room = Math.max(0, N / 4 - (rest.length - names));
    let first = true;
    return ascii(rest.replace(/\u0000/g, () => { if (!first) return ''; first = false; return fitName(v.name, room, v.abbr); })).slice(0, 4);
  }

  function recLabel(source, abbr) {                         // the cell while the master records: RO1, RO11
    const w = ascii((abbr || ABBR).record), n = source.type === 'output' ? String(channelNo(source)) : '';
    return w.slice(0, 4 - n.length) + n;
  }

  // ---------------------------------------------------------------- title bar
  function titleBar(map, page) {
    const t = {};
    for (const k in TITLE_BAR) t[k] = page && has(page.titleBar, k) ? page.titleBar[k] : has(map.titleBar, k) ? map.titleBar[k] : TITLE_BAR[k];
    return t;
  }
  function cutName(name, len) {                             // "Submix 1" in 5 characters is "Subm1"
    const m = /^(.*?)\s*(\d+\/?\d*)$/.exec(name);
    if (name.length > len && m && m[2].length < len) return m[1].slice(0, len - m[2].length).trim() + m[2];
    return name.slice(0, Math.max(0, len)).trim();
  }
  function paramShort(map, key) {                           // "volume" -> "Vol", "send2" -> "Snd2"
    const m = /^(send)(\d)$/.exec(key), k = m ? m[1] : key;
    return (has(map.params, k) ? map.params[k] : PARAM_SHORT[k] || '') + (m ? m[2] : '');
  }
  // The line for the control moved last, v = { name, param, value, title, short_name, short_param }. v.value may
  // hold MARK: the device gets the line once and puts the live number there. MARK counts as v.max characters, so
  // the name keeps its length while the value grows and shrinks. A long name gives way to the value.
  const MARK = '\u0001', VALUE_MAX = { db: 4, pan: 3, pct: 4 };
  function titleValue(tb, room, v) {
    const size = (s) => s.length + (s.split(MARK).length - 1) * ((v.max || 1) - 1);
    const make = (n) => tb.format.replace(/\{(\w+)\}/g, (all, k) => (k === 'name' ? n : has(v, k) ? String(v[k]) : '')).split(MARK).map(ascii).join(MARK).replace(/ +/g, ' ').trim();
    const name = ascii(v.name);
    let s = make(name);
    if (size(s) > room) s = make(cutName(name, name.length - (size(s) - room)));
    while (size(s) > room) s = s.slice(0, -1);
    return s;
  }
  const titleFill = (line, value) => line.split(MARK).join(value).slice(0, TITLE_MAX);
  const recTag = (tb, stems, master) => ascii(stems && master ? tb.recBoth : stems ? tb.recStems : master ? tb.recMaster : '');
  function titleLine(tb, text, tag) {
    if (!tag) return text.slice(0, TITLE_MAX);
    return tb.recPlace === 'after' ? text.slice(0, TITLE_MAX - tag.length - 1) + ' ' + tag : (tag + ' ' + text).slice(0, TITLE_MAX);
  }

  // ---------------------------------------------------------------- send groups
  const groupKey = (r) => (r.sendGroup === 'encoder' ? 'e' + r.e16 : r.sendGroup);
  const sendList = (page) => (Array.isArray(page.sends) && page.sends.length ? page.sends : [1, 2, 3, 4]);
  const activeSend = (page, key, state) => (state && state[page.id + '/' + key]) || sendList(page)[0];
  function cycleSend(page, key, state) {
    const l = sendList(page), i = l.indexOf(activeSend(page, key, state));
    return (state[page.id + '/' + key] = l[(i + 1) % l.length]);
  }
  const sendOf = (page, r, state) => (r.param === 'activeSend' ? activeSend(page, groupKey(r), state)
    : isSend(r.param) ? +r.param[4] : null);
  const realParam = (page, r, state) => (r.param === 'activeSend' ? 'send' + sendOf(page, r, state) : r.param);
  const titleText = (page, state) => ascii(page.title.replace(/\{send\}/g, activeSend(page, 'page', state)));

  // ---------------------------------------------------------------- value text and ring, as on the device
  function valueText(scale, x) {
    if (scale === 'db') {
      if (x <= 0) return '-inf';
      const t = Math.floor((40 * Math.log10(x / FULL) + 6) * 10 + 0.5), a = Math.abs(t), s = t < 0 ? '-' : '+';
      return a >= 100 ? s + Math.floor(a / 10) : s + Math.floor(a / 10) + '.' + (a % 10);
    }
    if (scale === 'pan') {
      const d = Math.floor((x - 8191.5) / 8191.5 * 50 + 0.5);
      return d === 0 ? 'C' : d < 0 ? 'L' + -d : 'R' + d;
    }
    return Math.floor(x * 100 / FULL) + '%';
  }
  const OFF = [0, 0, 0], WHITE = [255, 255, 255];
  // LED 1 sits left of the bottom seam, counting clockwise: 8|9 is the top, 16 right of the bottom.
  // Two pictures: with a meter AND the white LED (the VOL pages) only the seam LEDs carry the colour, the
  // white LED is the fader; otherwise the arc is the value and the white LED marks its tip.
  function ledRing(o) {
    const leds = Array.from({ length: 16 }, () => OFF), x = o.value, c = o.rgb;
    if (!(c[0] || c[1] || c[2])) return leds;
    const set = (i, rgb) => { if (i >= 1 && i <= 16) leds[i - 1] = rgb; };
    const bar = o.meter && !o.turning && o.vu > 0 ? clamp(Math.floor((o.vu * 16 + 126) / 127), 1, 16) : 0;
    let tip = [];
    if (o.meter && o.valueLed) {
      set(1, c); set(16, c);
      tip = [clamp(Math.floor(x * 16 / FULL + 0.5), 1, 16)];
    } else if (!bar || o.valueLed) {
      let a = 1, z = Math.floor((x * 16 + 8191) / FULL);
      if (o.scale === 'pan') {
        const d = Math.floor((x - 8191.5) / 8191.5 * 50 + 0.5), n = Math.max(1, Math.ceil(Math.abs(x - 8191.5) / 8191.5 * 8));
        if (d === 0) { a = 8; z = 9; tip = [8, 9]; } else if (x < 8191.5) { a = 9 - n; z = 8; tip = [a]; } else { a = 9; z = 8 + n; tip = [z]; }
      } else if (x <= 0) { set(16, c); z = 1; tip = [1]; } else { z = Math.max(1, z); tip = [z]; }
      for (let i = a; i <= z; i++) set(i, c);
    }
    if (bar) {
      const yellowish = c[0] > 150 && c[1] > 150 && c[2] < 80;
      for (let i = 1; i <= 16; i++) {
        if (i <= bar) set(i, i >= 14 ? [255, 0, 0] : i >= 11 ? (yellowish ? [255, 128, 0] : [255, 255, 0]) : c);
        else if (!o.valueLed) set(i, OFF);
      }
    }
    if (o.valueLed) tip.forEach((i) => set(i, WHITE));
    return leds;
  }
  const hexRgb = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16));
  function colorOf(map, r, param, trackColor) {
    const t = map.colors || {}, c = r.color;
    if (c === 'track') return trackColor;
    if (c === 'param') return (has(t, param) && t[param]) || PARAM_COLORS[param] || trackColor;
    if (/^#[0-9a-f]{6}$/i.test(c)) return c;
    return has(t, c) ? t[c] : trackColor;
  }

  // ---------------------------------------------------------------- the simulated MPC project
  const HUES = ['#FF3B30', '#FF8000', '#FFD500', '#34C759', '#00FFC8', '#00A2FF', '#5E5CFF', '#C05CFF', '#FF4DA6', '#A0FF00'];
  const QNAMES = {
    project1: ['Cutoff', 'Resonance', 'Env Amount', 'Drive', 'Attack', 'Decay', 'Sustain', 'Release'],
    project2: ['Reverb Mix', 'Reverb Size', 'Delay Time', 'Delay Fb', 'Chorus', 'Width', 'Low Cut', 'High Cut',
      'Drive', 'Tone', 'Comp', 'Limiter', 'Macro 1', 'Macro 2', 'Macro 3', 'Macro 4'],
    track: ['Pitch', 'Filter', 'Attack', 'Decay', 'Level', 'Pan', 'Send 1', 'Send 2'],
    screen: ['Time Division', 'Swing', 'Strength', 'Window'],
  };
  function createSim() {
    const ch = {}, add = (type, i, name, color, volume) => {
      ch[type + i] = { name, color, volume, pan: 8192, send1: (i * 2300) % 14000, send2: 0, send3: (i * 1700) % 9000, send4: 0, mute: false, solo: false, vu: 0 };
    };
    for (let i = 1; i <= 128; i++) add('track', i, 'Track ' + i, HUES[(i - 1) % HUES.length], 11600 - (i * 977) % 5200);
    for (let i = 1; i <= 8; i++) add('submix', i, 'Submix ' + i, HUES[(i + 3) % HUES.length], 11600);
    for (let i = 1; i <= 4; i++) add('return', i, 'Return ' + i, HUES[(i + 6) % HUES.length], 11600);
    for (let i = 1; i <= 16; i++) add('output', i, `Out ${2 * i - 1}/${2 * i}`, '#00FF33', 11600);
    const q = {};
    for (const m in QNAMES) q[m] = Array.from({ length: 16 }, (_, i) => ({ name: QNAMES[m][i] || '', value: (i * 3001 + 2500) % FULL }));
    return { counts: { track: 12, submix: 8, return: 4, output: 16 }, ch, q, sends: {}, rec: { master: false, stems: false },
      show: Array(16).fill(0), own: Array(16).fill(0), last: null, tick: 0, signal: true };
  }
  const channel = (sim, s) => (s && s.index >= 1 && s.index <= sim.counts[s.type] ? sim.ch[s.type + s.index] : null);
  function step(sim) {                                      // 20 ms: turn windows run down, the meters move
    sim.tick++;
    for (let i = 0; i < N; i++) { if (sim.show[i]) sim.show[i]--; if (sim.own[i]) sim.own[i]--; }
    if (sim.tick % 3) return;
    const all = Object.entries(sim.ch), anySolo = all.some(([k, c]) => c.solo && k.startsWith('track'));
    all.forEach(([k, c], i) => {
      const silent = !sim.signal || c.mute || (anySolo && k.startsWith('track') && !c.solo);
      const beat = Math.max(0, 1 - ((sim.tick + i * 11) % (25 + (i % 5) * 12)) / 30);
      c.vu = silent ? 0 : Math.round(clamp(Math.max(c.vu * 0.9, 35 + beat * (55 + (i * 17) % 37)), 0, 127));
    });
  }
  function enterPage(sim, page) {
    sim.show.fill(0); sim.own.fill(0); sim.last = null;
    const m = page && qlinkMode(page);
    if (m && m !== 'last') sim.mode = m;
  }
  const simLinks = (page, sim) => { const m = qlinkMode(page); return sim.q[m === 'last' ? sim.mode || 'project1' : m]; };

  const slotAt = (page, e16) => page.slots.find((s) => s.e16 === e16) || null;
  function locate(map, page, sim, e16) {                    // what encoder e16 drives right now
    const slot = slotAt(page, e16);
    if (!slot) return { kind: 'dark' };
    const r = resolve(map, page, slot);
    if (r.source.type === 'qlink') {
      const own = qlinkMode(page) && simLinks(page, sim)[r.source.index - 1];
      return own && own.name ? { kind: 'qlink', r, q: own } : { kind: 'dark', r };
    }
    const ch = channel(sim, r.source);
    if (ch) return { kind: 'channel', r, ch, param: realParam(page, r, sim.sends), send: sendOf(page, r, sim.sends) };
    const q = page.fallback && r.fallback ? simLinks(page, sim)[e16] : null;
    return q && q.name ? { kind: 'qlink', r, q } : { kind: 'dark', r };
  }
  const uses = (r, a) => r.press.action === a || r.hold.action === a;
  const pad4 = (s) => s.slice(0, 4).padEnd(4, ' ');
  function cell(map, page, sim, e16) {                      // { kind, text (4 chars on the OLED), leds[16] }
    const w = locate(map, page, sim, e16), show = sim.show[e16] > 0;
    if (w.kind === 'dark') return { kind: 'dark', text: '    ', leds: Array(16).fill(OFF) };
    if (w.kind === 'qlink') {
      return { kind: 'qlink', text: show ? valueText('pct', w.q.value) : pad4(shortName(w.q.name)),
        leds: ledRing({ value: w.q.value, scale: 'pct', rgb: hexRgb(PARAM_COLORS['send' + ((e16 >> 2) + 1)]) }) };
    }
    const { r, ch, param } = w, value = param === 'none' ? 0 : ch[param];
    let text = formatLabel(r.label, { name: ch.name, index: channelNo(r.source), param: r.param, send: w.send, abbr: abbrOf(map) });
    if (show && r.display !== 'none') text = valueText(r.display, value);
    else if (sim.rec.master && uses(r, 'recMaster')) text = pad4(recLabel(r.source, abbrOf(map)));
    else if (ch.mute && (r.param === 'volume' || uses(r, 'toggleMute'))) text = 'MUTE';
    else if (ch.solo && uses(r, 'toggleSolo')) text = 'SOLO';
    else text = pad4(text);
    return { kind: 'channel', text, leds: ledRing({ value, scale: r.display === 'pan' ? 'pan' : 'pct',
      rgb: hexRgb(colorOf(map, r, param, ch.color)), valueLed: r.valueLed, meter: r.meter, vu: ch.vu, turning: sim.own[e16] > 0 }) };
  }
  // the control moved last, for the title bar: { o, key, scale, param, kind }
  function touched(sim, w, key) {
    const names = { mute: 'Mute', solo: 'Solo', volume: 'Volume', pan: 'Pan' };
    sim.last = { o: w.kind === 'qlink' ? w.q : w.ch, key, kind: w.kind === 'qlink' ? 'qlink' : 'mixer', tick: sim.tick,
      scale: w.kind === 'qlink' ? 'pct' : w.r.display, short: w.kind === 'qlink' ? '' : key, param: w.kind === 'qlink' ? '' : names[key] || PARAMS[key] };
  }
  function title(map, page, sim) {
    const tb = titleBar(map, page), tag = recTag(tb, sim.rec.stems, sim.rec.master), l = sim.last, text = titleText(page, sim.sends);
    const on = l && (tb[l.kind] === 'stay' || (tb[l.kind] === 'turning' && sim.tick - l.tick < tb.seconds * 50));
    if (!on) return titleLine(tb, text, tag);
    const x = l.o[l.key], live = typeof x !== 'boolean' && l.scale !== 'none', value = live ? MARK + (l.scale === 'db' ? ' dB' : '') : typeof x === 'boolean' ? (x ? 'on' : 'off') : '';
    return titleFill(titleLine(tb, titleValue(tb, TITLE_MAX - (tag ? tag.length + 1 : 0), { name: l.o.name, param: l.param, value, max: VALUE_MAX[l.scale], title: text,
      short_name: shortName(l.o.name, abbrOf(map)), short_param: l.short ? paramShort(map, l.short) : '' }), tag), live ? valueText(l.scale, x) : '');
  }
  function turn(map, page, sim, e16, detents, fine) {
    const w = locate(map, page, sim, e16);
    if (w.kind === 'dark' || (w.kind === 'channel' && w.param === 'none')) return;
    const o = w.kind === 'qlink' ? w.q : w.ch, k = w.kind === 'qlink' ? 'value' : w.param;
    o[k] = clamp(o[k] + detents * (fine ? Math.floor(GAIN / FINE) : GAIN), 0, FULL);
    sim.show[e16] = SHOW; sim.own[e16] = OWN;
    touched(sim, w, k);
  }
  function act(map, page, sim, e16, which) {                // which = 'press' | 'hold'; returns { goto } for gotoPage
    const w = locate(map, page, sim, e16);
    if (w.r && w.r[which].action === 'newTrack') return {};   // nothing to see in the picture
    if (w.r && w.r.source.type === 'qlink') {
      const a = w.r[which];
      if (a.action === 'gotoPage') return { goto: a.page };
      if (a.action === 'recStems') { sim.rec.stems = !sim.rec.stems; return {}; }
    }
    if (w.kind === 'dark') return {};
    if (w.kind === 'qlink') { if (which === 'press') { w.q.value = w.q.value > 0 ? 0 : FULL; sim.show[e16] = SHOW; touched(sim, w, 'value'); } return {}; }
    const { r, ch, param } = w, a = r[which];
    switch (a.action) {
      case 'toggleMute': ch.mute = !ch.mute; touched(sim, w, 'mute'); break;
      case 'toggleSolo': ch.solo = !ch.solo; touched(sim, w, 'solo'); break;
      case 'toggleMinMax': if (param !== 'none') { ch[param] = ch[param] > 0 ? 0 : FULL; touched(sim, w, param); } break;
      case 'setValue': if (param !== 'none') { ch[param] = Math.floor(clamp(a.value, 0, 1) * FULL + 0.5); touched(sim, w, param); } break;
      case 'cycleSend': {
        const key = groupKey(r);
        cycleSend(page, key, sim.sends);
        sim.last = null;                                    // the title shows the new send
        page.slots.forEach((s) => { if (groupKey(resolve(map, page, s)) === key) { sim.show[s.e16] = 0; sim.own[s.e16] = 0; } });
        break;
      }
      case 'gotoPage': return { goto: a.page };
      case 'recStems': sim.rec.stems = !sim.rec.stems; break;
      case 'recMaster': sim.rec.master = !sim.rec.master; break;
    }
    return {};
  }

  // ---------------------------------------------------------------- templates and editor tools
  // positions row by row; dir 'up' = from the bottom-left (like the knobs count), 'down' = from the top-left
  function order(positions, dir) {
    return positions.slice().sort((a, b) => ((a >> 2) - (b >> 2)) * (dir === 'down' ? -1 : 1) || (a & 3) - (b & 3));
  }
  function defaultActions(param) {
    if (param === 'volume') return { press: { action: 'toggleMute' }, hold: { action: 'none' } };
    if (param === 'pan') return { press: { action: 'setValue', value: 0.5 }, hold: { action: 'none' } };
    if (param === 'activeSend') return { press: { action: 'cycleSend' }, hold: { action: 'toggleMinMax' } };
    if (isSend(param)) return { press: { action: 'toggleMinMax' }, hold: { action: 'none' } };
    return { press: { action: 'none' }, hold: { action: 'none' } };
  }
  function fill(positions, o) {                             // -> slots; stops at the last channel of the type
    const out = [];
    order(positions, o.dir).forEach((e16, i) => {
      const index = o.start + i;
      if (index > TYPES[o.type].max) return;
      if (o.type === 'qlink') { out.push({ e16, source: { type: 'qlink', index } }); return; }
      out.push(Object.assign({ e16, source: { type: o.type, index }, turn: { param: o.param } }, defaultActions(o.param), clone(o.extra || {})));
    });
    return out;
  }
  const rows = (...r) => r.flatMap((y) => [0, 1, 2, 3].map((x) => y * 4 + x)), ALL = rows(0, 1, 2, 3);
  const page = (title, short, slots, more) => Object.assign({ title, short, slots }, more);
  const sends = [1, 2, 3, 4];
  const TEMPLATES = [
    { id: 'vola', name: 'Volume 1-16', note: 'free encoders show Project 2', make: (d) => page('VOLUME 1-16', 'VOL A', fill(ALL, { type: 'track', start: 1, param: 'volume', dir: d }), { fallback: { type: 'qlink', mode: 'project2' } }) },
    { id: 'volb', name: 'Volume 17-32', note: 'press mutes', make: (d) => page('VOLUME 17-32', 'VOL B', fill(ALL, { type: 'track', start: 17, param: 'volume', dir: d })) },
    { id: 'volm', name: 'Volume Master', note: 'submixes, returns, outputs 1/2-7/8, hold records', make: (d) => {
      const r = d === 'down' ? [3, 2, 1, 0] : [0, 1, 2, 3];
      const s = [...fill(rows(r[0], r[1]), { type: 'submix', start: 1, param: 'volume', dir: d }), ...fill(rows(r[2]), { type: 'return', start: 1, param: 'volume' }),
        ...fill(rows(r[3]), { type: 'output', start: 1, param: 'volume', extra: { hold: { action: 'recMaster' } } })];
      s.find((x) => x.source.type === 'return' && x.source.index === 4).hold = { action: 'recStems' };
      return page('VOLUME MASTER', 'VOL M', s);
    } },
    { id: 'pan', name: 'Pan 1-16', note: 'press centers', make: (d) => page('PAN 1-16', 'PAN', fill(ALL, { type: 'track', start: 1, param: 'pan', dir: d })) },
    { id: 'panm', name: 'Pan Master', note: 'submixes, returns, outputs 1/2-7/8', make: (d) => {
      const r = d === 'down' ? [3, 2, 1, 0] : [0, 1, 2, 3];
      return page('PAN MASTER', 'PAN M', [...fill(rows(r[0], r[1]), { type: 'submix', start: 1, param: 'pan', dir: d }), ...fill(rows(r[2]), { type: 'return', start: 1, param: 'pan' }), ...fill(rows(r[3]), { type: 'output', start: 1, param: 'pan' })]);
    } },
    { id: 'send', name: 'Sends 1-4 on one page', note: 'press switches the send of the whole page, hold 0/100%', make: (d) => page('SEND {send}', 'SEND', fill(ALL, { type: 'track', start: 1, param: 'activeSend', dir: d }), { sends: sends.slice() }) },
    ...sends.map((n) => ({ id: 'send' + n, name: 'Send ' + n, note: 'press 0/100%', make: (d) => page('SEND ' + n, 'SND' + n, fill(ALL, { type: 'track', start: 1, param: 'send' + n, dir: d })) })),
    ...sends.map((n) => ({ id: 'subsend' + n, name: 'Submix Send ' + n, note: 'press 0/100%', make: (d) => page('SUBMIX SEND ' + n, 'SNDB' + n, fill(d === 'down' ? rows(3, 2) : rows(0, 1), { type: 'submix', start: 1, param: 'send' + n, dir: d })) })),
    { id: 'strip', name: 'Channel strips 1-4', note: 'rows: volume, pan, send 1, send 2', make: () => page('STRIP 1-4', 'ST1-4', [
      ...fill(rows(3), { type: 'track', start: 1, param: 'volume', extra: { color: 'param', label: '{name}{param}' } }),
      ...fill(rows(2), { type: 'track', start: 1, param: 'pan', extra: { color: 'param', label: '{name}{param}' } }),
      ...fill(rows(1), { type: 'track', start: 1, param: 'send1', extra: { color: 'param', label: '{name}S{send}' } }),
      ...fill(rows(0), { type: 'track', start: 1, param: 'send2', extra: { color: 'param', label: '{name}S{send}' } })]) },
    { id: 'volsend', name: 'Volume + Sends 1-8', note: 'volume on top, switchable sends below', make: (d) => page('VOL 1-8 + SEND {send}', 'V+S', [
      ...fill(rows(2, 3), { type: 'track', start: 1, param: 'volume', dir: d }),
      ...fill(rows(0, 1), { type: 'track', start: 1, param: 'activeSend', dir: d, extra: { label: '{name}S{send}', color: 'param' } })], { sends: sends.slice() }) },
    { id: 'mix', name: 'Tracks 1-8 + Submixes', note: 'press mutes, hold solos', make: (d) => page('MIX 1-8 + SUB', 'MIX', [
      ...fill(rows(0, 1), { type: 'track', start: 1, param: 'volume', dir: d, extra: { hold: { action: 'toggleSolo' } } }),
      ...fill(rows(2, 3), { type: 'submix', start: 1, param: 'volume', dir: d, extra: { hold: { action: 'toggleSolo' } } })]) },
    { id: 'volq', name: 'Volume 1-8 + Q-Links 1-8', note: 'volume and the Q-Links of Project 1 on one page', make: (d) => page('VOL 1-8 + Q-LINKS', 'V+Q', [
      ...fill(d === 'down' ? rows(2, 3) : rows(0, 1), { type: 'track', start: 1, param: 'volume', dir: d }),
      ...fill(d === 'down' ? rows(0, 1) : rows(2, 3), { type: 'qlink', start: 1, param: 'none', dir: d })], { qlinkMode: 'project1' }) },
    ...Object.entries(MODES).map(([k, n]) => ({ id: 'q' + k, name: 'Q-Links: ' + n, note: 'all 16, free to rearrange', make: (d) => page(n.toUpperCase(), n.toUpperCase().replace('ECT ', ''),
      fill(ALL, { type: 'qlink', start: 1, param: 'none', dir: d }), { qlinkMode: k }) })),
    { id: 'empty', name: 'Empty page', note: 'assign everything yourself', make: () => page('NEW PAGE', 'NEW', []) },
  ];
  function newId(map) { let i = 1; while (map.pages.some((p) => p.id === 'p' + i)) i++; return 'p' + i; }
  function addPage(map, e16page, tplId, dir) {
    const p = Object.assign({ id: newId(map), e16page }, TEMPLATES.find((t) => t.id === tplId).make(dir || 'up'));
    map.pages.push(p);
    return p;
  }
  function duplicate(map, src, e16page, offset) {           // "STRIP 1-4" + 4 -> "STRIP 5-8"; channels past the last one drop out
    const p = clone(src), shift = (s) => s.replace(/(\d+)-(\d+)/, (_, a, b) => `${+a + offset}-${+b + offset}`);
    p.id = newId(map); p.e16page = e16page; p.title = shift(p.title);
    if (p.short) p.short = shift(p.short);
    p.slots.forEach((s) => { s.source.index += offset; });
    const before = p.slots.length;
    p.slots = p.slots.filter((s) => s.source.index >= 1 && s.source.index <= TYPES[s.source.type].max);
    map.pages.push(p);
    return { page: p, dropped: before - p.slots.length };
  }
  function flipRows(p) { p.slots.forEach((s) => { s.e16 = (3 - (s.e16 >> 2)) * 4 + (s.e16 & 3); }); p.slots.sort((a, b) => a.e16 - b.e16); }
  // what the MPC uses without a mapping.json, page by page also for pages a mapping leaves out: templates/default.json,
  // the same as M.default() in src/mapping.lua
  function defaultMap() {
    const m = { format: 'oxie16-mapping', version: 1, meta: { name: 'Default' }, titleBar: { mixer: 'turning' }, defaults: {}, colors: {}, pages: [] };
    [[13, 'vola'], [14, 'volm'], [9, 'pan'], [10, 'panm'], ...sends.map((n) => [4 + n, 'send' + n]), ...sends.map((n) => [n, 'subsend' + n]),
      [11, 'qproject1'], [12, 'qproject2'], [15, 'qtrack'], [16, 'qscreen']].forEach(([n, t]) => { addPage(m, n, t).id = 'd' + n; });
    return m;
  }
  const DEFAULT = defaultMap(), BUILTIN = DEFAULT.pages.reduce((a, p) => { a[p.e16page - 1] = p.short; return a; }, []);
  const defaultPage = (n) => DEFAULT.pages.find((p) => p.e16page === n);
  function starter() {
    const m = { format: 'oxie16-mapping', version: 1, meta: { name: 'My setup' }, titleBar: { mixer: 'turning' }, defaults: {}, colors: {}, pages: [] };
    [[13, 'vola'], [14, 'volb'], [10, 'volm'], [9, 'pan'], [5, 'send'], [6, 'strip'], [8, 'volsend']].forEach(([n, t]) => addPage(m, n, t));
    duplicate(m, m.pages.find((p) => p.e16page === 6), 7, 4);
    return m;
  }

  // ---------------------------------------------------------------- import and validation
  function normalize(raw) {                                 // foreign JSON -> a clean mapping, or an Error that says where
    const bad = (m) => { throw new Error(m); };
    const obj = (o, w) => (o && typeof o === 'object' && !Array.isArray(o) ? o : bad(`${w}: object expected`));
    const str = (s, w, max) => (typeof s === 'string' && s.length <= max ? s : bad(`${w}: text of at most ${max} characters expected`));
    const int = (n, w) => (Number.isInteger(n) ? n : bad(`${w}: whole number expected`));
    const one = (v, set, w) => (typeof v === 'string' && (Array.isArray(set) ? set.includes(v) : has(set, v)) ? v : bad(`${w}: unknown value "${String(v).slice(0, 30)}"`));
    const bool = (b, w) => (typeof b === 'boolean' ? b : bad(`${w}: true or false expected`));
    const action = (a, w) => {
      const out = { action: one(obj(a, w).action, ACTIONS, w) };
      if (out.action === 'setValue') out.value = typeof a.value === 'number' && a.value >= 0 && a.value <= 1 ? a.value : bad(`${w}: value must be 0..1`);
      if (out.action === 'gotoPage') out.page = str(a.page, w, 40);
      if (out.action === 'newTrack') out.kind = one(a.kind, TRACK_KINDS, w);
      return out;
    };
    const look = (s, w) => {
      const o = {};
      if (has(s, 'turn')) o.turn = { param: one(obj(s.turn, w).param, PARAMS, w + ' turn') };
      if (has(s, 'press')) o.press = action(s.press, w + ' press');
      if (has(s, 'hold')) o.hold = action(s.hold, w + ' hold');
      if (has(s, 'display')) o.display = one(s.display, DISPLAYS, w + ' display');
      for (const k of ['valueLed', 'meter']) if (has(s, k)) o[k] = bool(s[k], `${w} ${k}`);
      if (has(s, 'label')) o.label = str(s.label, w + ' label', 40);
      if (has(s, 'color')) o.color = str(s.color, w + ' color', 40);
      if (has(s, 'sendGroup')) o.sendGroup = one(s.sendGroup, GROUPS, w + ' send group');
      if (has(s, 'fallback') && s.fallback === false) o.fallback = false;
      return o;
    };
    const bar = (t, w) => {
      const o = {};
      obj(t, w);
      for (const k in TITLE_CHOICES) if (has(t, k)) o[k] = one(t[k], TITLE_CHOICES[k], `${w} ${k}`);
      for (const k of ['recMaster', 'recStems', 'recBoth']) if (has(t, k)) o[k] = str(t[k], `${w} ${k}`, REC_TEXT_MAX);
      if (has(t, 'format')) o.format = str(t.format, w + ' format', 60);
      if (has(t, 'seconds')) o.seconds = int(t.seconds, w + ' seconds') >= 1 && t.seconds <= 10 ? t.seconds : bad(`${w} seconds: 1..10 expected`);
      return o;
    };
    obj(raw, 'File');
    if (raw.format !== 'oxie16-mapping') bad('This is not an OXIE16 mapping file (format is missing or different).');
    if (raw.version !== 1) bad(`This editor does not know version ${String(raw.version).slice(0, 10)}.`);
    if (!Array.isArray(raw.pages) || raw.pages.length > 16) bad('pages: list of at most 16 pages expected');
    const m = { format: 'oxie16-mapping', version: 1, meta: { name: str((raw.meta || {}).name || 'Mapping', 'Name', 80) }, defaults: look(raw.defaults || {}, 'defaults'), colors: {}, pages: [] };
    for (const [k, v] of Object.entries(obj(raw.colors || {}, 'colors'))) {
      if (!/^\w{1,30}$/.test(k) || k === '__proto__' || !/^#[0-9a-f]{6}$/i.test(v)) bad(`color "${k.slice(0, 30)}": #RRGGBB expected`);
      m.colors[k] = v;
    }
    if (has(raw, 'names')) { m.names = {}; for (const k in ABBR) if (has(obj(raw.names, 'names'), k)) m.names[k] = str(raw.names[k], 'names ' + k, ABBR_MAX); }
    if (has(raw, 'params')) { m.params = {}; for (const k in PARAM_SHORT) if (has(obj(raw.params, 'params'), k)) m.params[k] = str(raw.params[k], 'params ' + k, PARAM_SHORT_MAX); }
    if (has(raw, 'titleBar')) m.titleBar = bar(raw.titleBar, 'titleBar');
    raw.pages.forEach((p, i) => {
      const w = `Page ${i + 1}`;
      obj(p, w);
      const o = { id: str(p.id, w + ' id', 40), e16page: int(p.e16page, w + ' e16page'), title: str(p.title, w + ' title', 60) };
      if (has(p, 'short')) o.short = str(p.short, w + ' short name', 20);
      if (has(p, 'sends')) o.sends = Array.isArray(p.sends) && p.sends.length && new Set(p.sends).size === p.sends.length && p.sends.every((n) => sends.includes(n)) ? p.sends.slice() : bad(`${w} sends: different numbers 1..4 expected`);
      if (p.fallback) o.fallback = { type: 'qlink', mode: one(obj(p.fallback, w).mode, MODES, w + ' hybrid') };
      if (p.qlinkMode) o.qlinkMode = one(p.qlinkMode, MODES, w + ' Q-Links');
      if (has(p, 'titleBar')) o.titleBar = bar(p.titleBar, w + ' titleBar');
      if (has(p, 'defaults')) o.defaults = look(obj(p.defaults, w), w + ' defaults');
      if (!Array.isArray(p.slots) || p.slots.length > 16) bad(`${w}: slots must be a list of at most 16 entries`);
      o.slots = p.slots.map((s) => {
        const sw = `${w}, Encoder ${Number.isInteger(obj(s, w).e16) ? s.e16 + 1 : '?'}`;
        return Object.assign({ e16: int(s.e16, sw), source: { type: one(obj(s.source, sw).type, TYPES, sw + ' channel'), index: int(s.source.index, sw + ' number') } }, look(s, sw));
      });
      m.pages.push(o);
    });
    return m;
  }
  function validate(map) {                                  // -> [{ level: 'error'|'warn', page, e16, msg }]
    const out = [], ids = new Map(), nums = new Map();
    const checkBar = (t, page, where) => {
      if (!has(t, 'format')) return;
      const unknown = (t.format.match(/\{\w*\}/g) || []).find((x) => !/^\{(name|short_name|param|short_param|value|title)\}$/.test(x));
      if (unknown) out.push({ level: 'error', page, msg: `${where}: the value text does not know ${unknown}` });
      else if (!t.format.includes('{value}')) out.push({ level: 'warn', page, msg: `${where}: the value text has no {value}` });
    };
    checkBar(map.titleBar, undefined, 'Title bar');
    map.pages.forEach((p) => {
      const add = (level, msg, e16) => out.push({ level, page: p.id, e16, msg: `${p.title || 'untitled'}${e16 == null ? '' : ', Encoder ' + (e16 + 1)}: ${msg}` });
      if (!p.id || ids.has(p.id)) add('error', 'the internal page ID is missing or used twice'); ids.set(p.id, p);
      if (!(p.e16page >= 1 && p.e16page <= 16)) add('error', 'the page position must be 1 to 16');
      else if (nums.has(p.e16page)) add('error', `position ${p.e16page} is used twice`);
      nums.set(p.e16page, p);
      if (!p.title.trim()) add('error', 'the title is missing');
      if (p.qlinkMode && p.fallback && p.fallback.mode !== p.qlinkMode) add('error', 'the MPC has only one Q-Link mode at a time, missing channels and Q-Link encoders must use the same');
      checkBar(p.titleBar, p.id, p.title || 'untitled');
      const tb = titleBar(map, p), tag = Math.max(tb.recMaster.length, tb.recStems.length, tb.recBoth.length), len = titleText(p, {}).length;
      if (len > TITLE_MAX) add('warn', `the title is longer than ${TITLE_MAX} characters and gets cut off`);
      else if (tag && len > TITLE_MAX - tag - 1) add('warn', `the title is longer than ${TITLE_MAX - tag - 1} characters and gets cut off while recording`);
      const seen = new Set(), rs = p.slots.map((s) => resolve(map, p, s)), groups = new Set(rs.filter((r) => r.param === 'activeSend').map(groupKey));
      if (/\{send\}/.test(p.title) && !groups.has('page')) add('warn', '{send} in the title only changes when encoders switch the send of the whole page');
      rs.forEach((r) => {
        const e = r.e16, t = TYPES[r.source.type];
        if (!(e >= 0 && e < N) || seen.has(e)) { add('error', 'the encoder is assigned twice or does not exist', e); return; }
        seen.add(e);
        if (!(r.source.index >= 1 && r.source.index <= t.max)) add('error', `${t.name} numbers go from 1 to ${t.max}`, e);
        if (r.source.type === 'qlink') {
          if (!qlinkMode(p)) add('error', 'choose in the Page tab which Q-Links this page shows', e);
          for (const k of ['press', 'hold']) {
            if (!QLINK_ACTIONS.includes(r[k].action)) add('error', `${k} "${ACTIONS[r[k].action]}" does not work on a Q-Link`, e);
            if (r[k].action === 'gotoPage' && !map.pages.some((x) => x.id === r[k].page)) add('error', `${k} opens a page that does not exist`, e);
          }
          return;
        }
        if (!paramAllowed(r.source.type, r.param)) add('error', `${t.name}s have no sends`, e);
        for (const k of ['press', 'hold']) {
          const a = r[k], w = k === 'press' ? 'press' : 'hold';
          if (a.action === 'cycleSend' && !groups.has(groupKey(r))) add('error', `${w} switches a send, but no encoder of the group uses "${PARAMS.activeSend}"`, e);
          if (a.action === 'gotoPage' && !map.pages.some((x) => x.id === a.page)) add('error', `${w} opens a page that does not exist`, e);
          if ((a.action === 'toggleMinMax' || a.action === 'setValue') && r.param === 'none') add('error', `${w} changes a value, but turn controls nothing`, e);
        }
        const l = r.label, unknown = (l.match(/\{\w*\}/g) || []).find((x) => !/^\{(name|send|param|index)\}$/.test(x));
        if (unknown) add('error', `the label does not know ${unknown}`, e);
        else {
          const fixed = l.replace(/\{name\}/, '').replace(/\{index\}/g, String(channelNo(r.source))).replace(/\{(send|param)\}/g, 'x').length;
          if (fixed + (l.includes('{name}') ? 1 : 0) > 4) add('error', 'the label is longer than 4 characters', e);
          if (l.includes('{send}') && !isSend(r.param)) add('error', '{send} in the label only works on send encoders', e);
        }
        if (!['track', 'param'].includes(r.color) && !/^#[0-9a-f]{6}$/i.test(r.color) && !has(map.colors, r.color)) add('error', 'the color is unknown', e);
      });
    });
    return out;
  }

  return { FULL, TITLE_MAX, REC_TEXT_MAX, ABBR, ABBR_MAX, PARAM_SHORT, PARAM_SHORT_MAX, paramShort, abbrOf, fitName, TITLE_BAR, TITLE_CHOICES, titleBar, titleValue, titleFill, titleLine, colorOf, recTag, recLabel, channelNo, channelText, TYPES, QLINK_ACTIONS, TRACK_KINDS, qlinkMode, PARAMS, ACTIONS, DISPLAYS, MODES, GROUPS, PARAM_COLORS, BUILTIN, TEMPLATES, isSend, paramAllowed, clone, resolve,
    shortName, formatLabel, groupKey, sendOf, activeSend, cycleSend, titleText, valueText, ledRing, createSim, step, enterPage, slotAt, cell, title, turn, act,
    order, defaultActions, fill, addPage, duplicate, flipRows, starter, defaultMap, defaultPage, normalize, validate };
});
