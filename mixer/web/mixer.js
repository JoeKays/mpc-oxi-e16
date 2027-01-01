// mixer.js -- the mixer page: every channel of the MPC with fader, meters, pan, sends, mute, solo, record arm and automation, all at once.
// The data comes with the live picture (live.js, "mix"), docs/PROTOCOL.md "Mixer" describes it.
(function () {
  'use strict';
  const Live = window.Live, Clips = window.Clips, $ = (id) => document.getElementById(id), FULL = 16383;
  const OP = { window: 1, volume: 2, pan: 3, send1: 4, send2: 5, send3: 6, send4: 7, mute: 8, solo: 9, arm: 10, select: 11, auto: 12, monitor: 13, go: 14, inCh: 15, outCh: 16, low: 17, mid: 18, high: 19, stem: 20, remove: 21, text: 22, rename: 23, textEnd: 24, output: 25, input: 26, sendTo: 27, insert: 35, mpc: 36 };
  const AT = { volume: 4, pan: 5, send1: 6, send2: 7, send3: 8, send4: 9 }, SENDS = ['send1', 'send2', 'send3', 'send4'];
  const AUTO = ['Off', 'Read', 'Write'], MON = ['Off', 'In', 'Auto', 'Merge'];
  const GROUPS = [['Tracks', 0], ['Submixes', 128], ['Returns', 136], ['Outputs', 140]];
  const TICKS = [6, 0, -6, -12, -24, -40];                    // dB, as on the fader: 40 log10(position) + 6
  const place = (db) => Math.pow(10, (db - 6) / 40);
  const strips = new Map();                                   // id -> strip
  let open = false, order = '', timer = null, since = 0, builtAt = 0;

  const clamp = (x, a, b) => Math.max(a, Math.min(b, x));
  function h(tag, props, ...kids) {
    const e = document.createElement(tag);
    for (const [k, v] of Object.entries(props || {})) if (k in e) e[k] = v; else e.setAttribute(k, v);
    e.append(...kids.filter(Boolean));
    return e;
  }
  const number = (id) => (id < 128 ? String(id + 1) : id < 136 ? 'Sub ' + (id - 127) : id < 140 ? 'Ret ' + (id - 135) : 'Out');
  const midi = (s) => /midi/i.test(s.type);
  function db(x) {
    if (x <= 0) return '-inf';
    const t = Math.floor((40 * Math.log10(x / FULL) + 6) * 10 + 0.5), a = Math.abs(t);
    return (t < 0 ? '-' : t > 0 ? '+' : '') + Math.floor(a / 10) + (a >= 100 ? '' : '.' + a % 10);
  }
  function panText(x) { const d = Math.floor((x - 8191.5) / 8191.5 * 50 + 0.5); return d === 0 ? 'C' : d < 0 ? 'L' + -d : 'R' + d; }
  function valueText(s, what, x) {
    if (what === 'volume') { if (midi(s)) return String(Math.round(x / FULL * 127)); return db(x); }
    return what === 'pan' ? panText(x) : String(Math.round(x / FULL * 100));
  }

  // Everything a pointer does until it is lifted. setPointerCapture alone is not enough: WPE WebKit (the built-in screen of the MPC) keeps to it
  // with a mouse, but the moves of a finger go to whatever is under it. So listen on the whole page
  const ENDS = ['pointerup', 'pointercancel', 'lostpointercapture'];
  function held(id, move, end) {
    const m = (ev) => { if (ev.pointerId === id) move(ev); };
    const e = (ev) => { if (ev.pointerId !== id) return; window.removeEventListener('pointermove', m, true); for (const w of ENDS) window.removeEventListener(w, e, true); end(ev); };
    window.addEventListener('pointermove', m, true); for (const w of ENDS) window.addEventListener(w, e, true);
  }
  // ---------------------------------------------------------------- one control: relative, so a touch never makes it jump
  function control(s, what, el, opt) {
    const c = { x: -1, until: 0, el, ptr: null };
    s.c[what] = c;
    el.tabIndex = 0;
    el.setAttribute('role', 'slider');
    el.setAttribute('aria-valuemin', 0); el.setAttribute('aria-valuemax', 100);
    if (opt.vertical) el.setAttribute('aria-orientation', 'vertical');
    const put = (x) => {
      x = clamp(Math.round(x), 0, FULL);
      c.until = performance.now() + 600;                      // what the MPC still says from before does not pull it back
      if (x === c.x) return;
      show(s, what, x);
      Live.mix(OP[what], s.id, x);
    };
    let from = null, tap = 0, left = -1e9;
    el.addEventListener('pointerdown', (ev) => {
      if (ev.button || c.ptr !== null || c.x < 0) return;
      c.ptr = ev.pointerId; el.setPointerCapture(ev.pointerId); el.classList.add('held');
      from = { p: opt.vertical ? -ev.clientY : ev.clientX, x: c.x, size: opt.size(), moved: false, side: false, at: [ev.clientX, ev.clientY] };
      held(ev.pointerId, drag, end);
    });
    const drag = (ev) => {
      const p = opt.vertical ? -ev.clientY : ev.clientX, d = p - from.p;
      if (from.side) return;
      if (!from.moved && ev.pointerType === 'touch') {         // the first bit of the way decides: clearly across = scrolling, else the control keeps the finger
        const x = Math.abs(ev.clientX - from.at[0]), y = Math.abs(ev.clientY - from.at[1]);
        if (Math.max(x, y) < 5) return;
        if (opt.vertical ? x > 2 * y : y > 2 * x) { from.side = true; return; }
      }
      if (!from.moved && Math.abs(d) < 3) return;
      from.moved = true; from.p = p;
      from.x = clamp(from.x + d / from.size * FULL * (ev.shiftKey ? 0.2 : 1), 0, FULL);
      put(from.x);
    };
    el.addEventListener('touchmove', (ev) => { if (c.ptr !== null && from.moved && ev.cancelable) ev.preventDefault(); }, { passive: false });   // the channels stay where they are meanwhile
    const end = (ev) => {
      if (ev.pointerId !== c.ptr) return;
      c.ptr = null; left = performance.now(); el.classList.remove('held');
      if (ev.type !== 'pointerup' || from.moved || from.side) { tap = 0; return; }
      if (opt.home != null && ev.timeStamp - tap < 350) { put(opt.home); tap = 0; } else tap = ev.timeStamp;
    };
    el.addEventListener('wheel', (ev) => {
      // WPE WebKit (the built-in screen of the MPC) makes wheel events out of a finger too: it must not move the control twice
      if (c.ptr !== null || performance.now() - left < 300) { if (from && from.moved && ev.cancelable) ev.preventDefault(); return; }
      if (c.x < 0 || ev.ctrlKey || Math.abs(ev.deltaX) > Math.abs(ev.deltaY) || !ev.deltaY) return;   // sideways: scroll the mixer
      ev.preventDefault(); put(c.x - Math.sign(ev.deltaY) * FULL / 100);
    }, { passive: false });
    el.addEventListener('keydown', (ev) => {
      const step = { ArrowUp: 1, ArrowRight: 1, ArrowDown: -1, ArrowLeft: -1, PageUp: 10, PageDown: -10 }[ev.key];
      if (c.x < 0 || (!step && ev.key !== 'Home' && ev.key !== 'End')) return;
      ev.preventDefault(); put(ev.key === 'Home' ? 0 : ev.key === 'End' ? FULL : c.x + step * FULL / 100);
    });
  }
  function show(s, what, x) {
    const c = s.c[what], v = x / FULL;
    c.x = x;
    c.el.classList.toggle('none', x < 0);
    if (x < 0) return;
    const t = valueText(s, what, x);
    if (what === 'volume') { s.cap.style.bottom = v * 100 + '%'; s.vol.textContent = t; }
    else if (what === 'pan') {
      s.pos.style.left = Math.min(v, 0.5) * 100 + '%'; s.pos.style.width = Math.max(Math.abs(v - 0.5) * 100, 1.5) + '%';
      s.panText.textContent = t;
    } else { c.el.style.setProperty('--v', v * 270 + 'deg'); c.el.lastChild.textContent = t; }
    c.el.setAttribute('aria-valuenow', Math.round(v * 100)); c.el.setAttribute('aria-valuetext', t);
  }

  function build(id) {
    const s = { id, c: {}, b: {}, type: '', until: {}, on: {}, auto: -1, midi: null };
    const but = (what, text, name) => { const b = h('button', { type: 'button', className: 'mx-' + what, title: name }, text); b.addEventListener('click', () => flip(s, what)); s.b[what] = b; s.b[what].label = name; return b; };
    s.no = h('small', {}); s.name = h('b', {});
    s.head = h(id < 128 ? 'button' : 'div', { className: 'mx-head' }, s.no, s.name);
    if (id < 128) { s.head.type = 'button'; s.head.title = 'Select this track on the MPC. Right click or long press: rename, settings, delete'; hold(s); s.head.addEventListener('click', () => choose(s)); }
    s.keys = h('div', { className: 'mx-keys' }, but('mute', 'M', 'Mute'), but('solo', 'S', 'Solo'),
      s.a = h('button', { type: 'button', className: 'mx-auto', title: 'Automation: off, read, write' }), but('arm', '\u25CF', 'Record arm'));
    s.st = h('button', { type: 'button', className: 'mx-stem', title: 'Live Track Recorder: record this channel to a file (FLAC)' }, '\u25CF Live'); s.keys.append(s.st); s.stem = '-';
    s.st.addEventListener('click', () => { s.stem = s.stem === '1' ? '0' : '1'; s.until.stem = performance.now() + 900; marks(s); Live.mix(OP.stem, id, +s.stem); });
    s.a.addEventListener('click', () => { s.auto = (s.auto + 1) % 3; s.until.auto = performance.now() + 900; marks(s); Live.mix(OP.auto, id, s.auto); });
    s.mon = h('button', { type: 'button', className: 'mx-mon' }); s.st.before(s.mon); s.f = {};
    s.mon.addEventListener('click', () => { s.midi = [(s.midi[0] + 1) % 4, ...s.midi.slice(1)]; s.until.monitor = performance.now() + 900; marks(s); Live.mix(OP.monitor, id, s.midi[0]); });
    s.midiGo = h('button', { type: 'button', className: 'mx-route' }); s.midiGo.addEventListener('click', () => routing(s));   // one line; the lists are in a window
    s.midiBox = h('div', { className: 'mx-midi' }, s.midiGo);
    field(s, 'ip', 1, 'MIDI input'); field(s, 'ic', 2, 'MIDI input channel');
    sendBox(s);
    s.outBox = h('div', { className: 'mx-midi mx-out' }, h('small', {}, 'MIDI Out'), field(s, 'op', 3, 'MIDI output'), field(s, 'oc', 4, 'MIDI output channel'));
    s.pos = h('i', {}); s.panText = h('span', {});
    const pan = h('div', { className: 'mx-pan' }, h('div', { className: 'bar' }, s.pos), s.panText);
    s.cap = h('i', { className: 'cap' }); s.meter = h('div', { className: 'meter' });
    s.side = [0, 1].map(() => { s.meter.append(h('div', {})); return { u: null, level: 0, peak: 0, peakAt: 0 }; });
    s.over = { el: h('i', { className: 'over', title: 'Overload: 0 dB or more' }), at: -1e9, on: false }; s.meter.append(s.over.el);
    s.notes = { v: 0, level: 0 };                              // the notes of the track: a dashed line as high as their velocity
    s.sheet = h('canvas', { className: 'levels', width: 0, height: 0 }); s.pen = s.sheet.getContext('2d', { willReadFrequently: true }); s.drawn = '';     // small and many: drawn without the graphics chip
    s.lane = h('div', { className: 'lane' }, s.meter, s.sheet, s.cap);
    s.scale = TICKS.map((db) => { const e = h('span', { className: 'tick' }, String(db)); e.style.bottom = place(db) * 100 + '%'; s.lane.prepend(e); return e; });
    const fader = h('div', { className: 'mx-fader' }, s.lane);
    s.vol = h('div', { className: 'mx-vol' });
    s.ins = h('div', { className: 'mx-slots' }); s.insBox = h('div', { className: 'mx-ins', hidden: true }, s.ins); s.fx = null; s.fxSig = '';
    if (id < 128) { const b = h('button', { type: 'button', className: 'all', title: 'Open all inserts of this track on the MPC' }, 'FX'); b.addEventListener('click', () => { choose(s); Live.mix(OP.mpc, id, 0); }); s.insBox.append(b); }
    const sends = h('div', { className: 'mx-sends' });
    control(s, 'volume', fader, { vertical: true, size: () => s.lane.clientHeight || 200 });
    control(s, 'pan', pan, { size: () => pan.clientWidth || 80, home: 8192 });
    SENDS.forEach((w, i) => { const k = h('div', { className: 'mx-send' }, h('small', {}, String(i + 1)), h('i', {}), h('span', {}));
      k.title = 'Send ' + (i + 1); control(s, w, k, { vertical: true, size: () => 160 }); sends.append(k); });
    sends.append(s.outBox);
    s.to = h('div', { className: 'mx-to' }); s.toText = h('span', {}); s.toList = h('select', { title: 'Audio output', hidden: true });
    inputBox(s);
    const go = (x) => { s.out = x; s.until.out = performance.now() + 2000; output(s); Live.mix(OP.output, id, x); };
    s.toList.addEventListener('change', () => { const x = +s.toList.value; s.toList.blur(); go(x); });
    s.toStep = [-1, 1].map((n) => { const b = h('button', { type: 'button', title: n < 0 ? 'Previous output' : 'Next output' }, n < 0 ? '\u2212' : '+'); b.addEventListener('click', () => { const x = s.toAll[s.toAll.indexOf(s.out) + n]; if (x) go(x); }); return b; });
    s.toBox = h('div', { className: 'steps', hidden: true }, s.toStep[0], s.toList, s.toStep[1]); s.to.append(s.toText, s.toBox);
    s.el = h('section', { className: 'strip' }, s.head, s.keys, s.midiBox, sends, pan, h('div', { className: 'mx-mid' }, fader, s.insBox), s.vol, s.to);
    return s;
  }
  function choose(s) {
    for (const x of strips.values()) x.el.classList.toggle('sel', x === s);
    chosen = performance.now() + 800; selected = s.id; Live.mix(OP.select, s.id, 0);
    if (Live.data && Live.data.mix) Clips.take(Live.data.mix, strips);
  }
  // Rename and delete: right click or a long press on the head of a track. The sum of the name on the screen goes along,
  // so that WebMixer.lua never touches another track.
  const bytes = (t) => new TextEncoder().encode(t), NAME_MAX = 40;
  function sum(name) { let n = 0; for (const b of bytes(name)) n = (n * 31 + b) % 16381; return n; }
  const PLAIN = { ä: 'ae', ö: 'oe', ü: 'ue', Ä: 'Ae', Ö: 'Oe', Ü: 'Ue', ß: 'ss' };   // SetName of the MPC garbles everything that is not ASCII
  function clean(t) { t = [...t.normalize('NFC').replace(/[äöüÄÖÜß]/g, (c) => PLAIN[c]).normalize('NFD').replace(/[\u0300-\u036f]/g, '').replace(/[^ -~]/g, ' ').trim()]; while (bytes(t.join('')).length > NAME_MAX) t.pop(); return t.join('').trim(); }
  function drop(s) {                                          // delete a track, asked again
    const d = $('mx-edit'), name = s.title;
    if (!name) return;
    const no = h('button', { type: 'button' }, 'Cancel'), yes = h('button', { type: 'button', className: 'danger' }, 'Delete track');
    no.addEventListener('click', () => d.close()); yes.addEventListener('click', () => { d.close(); Live.mix(OP.remove, s.id, sum(name)); });
    d.replaceChildren(h('p', { id: 'mx-edit-text' }, `Delete track ${s.id + 1} `, h('b', {}, name), '?'), h('p', {}, 'It is removed from the project on the MPC, with everything recorded on it.'), h('div', {}, no, yes));
    if (!d.open) d.showModal();
    no.focus();
  }
  function edit(s, typing, bare) {                                  // typing = false on a touch screen: no keyboard before it is wanted
    const d = $('mx-edit'), name = s.title;
    if (d.open || !name) return;
    const button = (text, cls, f) => { const b = h('button', { type: 'button', className: cls }, text); b.addEventListener('click', f); return b; };
    const cancel = () => button('Cancel', '', () => d.close());
    const box = h('input', { type: 'text', value: name, maxLength: NAME_MAX, ariaLabel: 'Name of the track', autocomplete: 'off', spellcheck: false });
    const save = h('button', { type: 'submit', className: 'go' }, 'Rename');
    const jump = (text, x) => button(text, '', () => { d.close(); Live.mix(OP.mpc, s.id, x); });
    const form = h('form', {}, h('p', { id: 'mx-edit-text' }, `Track ${s.id + 1}`), box, ...(bare ? [] : [h('div', { className: 'mx-jump' }, h('small', {}, 'Open on the MPC'), jump('Track settings', 1), jump('Insert effects', 0))]),
      h('div', {}, ...(bare ? [] : [button('Delete...', 'danger', () => drop(s)), h('span', {})]), cancel(), save));
    form.addEventListener('submit', (ev) => {
      ev.preventDefault();
      const t = clean(box.value);
      if (!t) { box.focus(); return; }
      d.close();
      if (t === name) return;
      const b = bytes(t);
      b.forEach((x, i) => Live.mix(OP.text, i, x));
      Live.mix(OP.textEnd, b.length, sum(t));
      Live.mix(OP.rename, s.id, sum(name));
    });
    d.replaceChildren(form);
    d.showModal();
    if (typing) { box.focus(); box.select(); } else save.focus();
  }
  // The insert effects next to the meter: as on the MPC a tap opens the effect there, a long press or right click switches it on or off. FX below them opens the list.
  function inserts(s) {
    const sig = JSON.stringify(s.fx);
    if (sig === s.fxSig) return;
    s.fxSig = sig; s.insBox.hidden = !s.fx;
    if (!s.fx) return;
    while (s.ins.children.length > s.fx.length) s.ins.lastChild.remove();
    while (s.ins.children.length < s.fx.length) {
      const n = s.ins.children.length, b = h('button', { type: 'button' }, h('span', {}));
      hold(s, b, () => {
        const x = s.fx && s.fx[n];
        if (!x) return;
        s.fx = s.fx.map((o, i) => (i === n ? [o[0], !o[1]] : o)); s.until.fx = performance.now() + 1200;
        inserts(s); Live.mix(OP.insert, s.id, n * 2 + (x[1] ? 0 : 1));
      });
      b.addEventListener('click', () => { if (s.id < 128) { choose(s); Live.mix(OP.mpc, s.id, s.fx && s.fx[n] ? n + 2 : 0); } });
      s.ins.append(b);
    }
    s.fx.forEach((x, n) => {
      const b = s.ins.children[n], name = x ? x[0] || 'Effect' : '';
      b.firstChild.textContent = name; b.className = x ? (x[1] ? 'on' : 'off') : '';
      b.title = `Insert ${n + 1}: ` + (x ? `${name}, ${x[1] ? 'on' : 'off'}.` : 'empty.') + (s.id < 128 ? ` Tap: open ${x ? 'it' : 'the inserts'} on the MPC.` : '') + (x ? ' Long press or right click: on or off.' : '');
      b.setAttribute('aria-label', `${s.title}, insert ${n + 1}: ${name || 'empty'}`);
      if (x) b.setAttribute('aria-pressed', String(x[1])); else b.removeAttribute('aria-pressed');
    });
  }
  function hold(s, el = s.head, go = (typing) => edit(s, typing)) {
    let t = null, at = null, eat = 0;
    const off = () => { clearTimeout(t); t = null; };
    el.addEventListener('contextmenu', (ev) => { ev.preventDefault(); off(); if (performance.now() - eat < 1500) return; eat = performance.now(); go(ev.pointerType !== 'touch'); });
    el.addEventListener('pointerdown', (ev) => { off(); if (ev.pointerType === 'mouse') return; at = ev; t = setTimeout(() => { eat = performance.now(); go(false); }, 650); });   // iPads have no contextmenu
    el.addEventListener('pointermove', (ev) => { if (t && Math.hypot(ev.clientX - at.clientX, ev.clientY - at.clientY) > 8) off(); });
    for (const w of ['pointerup', 'pointercancel', 'pointerleave']) el.addEventListener(w, off);
    el.addEventListener('click', (ev) => { if (eat && performance.now() - eat < 1500) ev.stopImmediatePropagation(); eat = 0; });
  }
  // The audio input: first the pairs, then the single channels; the hardware inputs come first, then USB.
  // Send To: the other tracks. Those that would send back to this one are not in the list, as on the MPC.
  let sendSig = '';
  function sendBox(s) {
    s.send = h('select', { title: 'Send To: the track that gets the MIDI of this one' }); s.sendRow = h('label', {}, h('span', {}, 'Send To'), s.send);
    s.send.addEventListener('change', () => { const x = +s.send.value; s.send.blur(); s.midi = s.midi.slice(); s.midi[5] = x; s.until.monitor = performance.now() + 1500; Live.mix(OP.sendTo, s.id, x); sends(); });
    s.send.addEventListener('blur', () => { sendSig = ''; });
  }
  function routing(s) {                                       // the MIDI input of a track and where it sends to
    const d = $('mx-route');
    if (d.open || !s.midi) return;
    const x = h('button', { type: 'button' }, 'Close'); x.addEventListener('click', () => d.close());
    d.replaceChildren(h('p', { id: 'mx-route-text' }, `Track ${s.id + 1} `, h('b', {}, s.title)), h('label', {}, h('span', {}, 'MIDI In'), s.f.ip.e), h('label', {}, h('span', {}, 'Channel'), s.f.ic.e), s.sendRow, h('div', {}, x));
    d.showModal(); x.focus();
  }
  function route(s) {                                         // the line on the strip: "MIDI All" as long as nothing is set
    const [, ip, ic, , , to] = s.midi, all = ip === 0x7ffffffd, found = LIST.ip().find(([v]) => v === ip), port = all ? '' : found ? found[1] : portName('ip', ip);
    const parts = [port === '<none>' ? 'MIDI none' : port, ic ? 'Ch ' + ic : '', to > 0 ? '\u2192 ' + to : ''].filter(Boolean), t = parts.join(' ') || 'MIDI All';
    const more = `MIDI input: ${port || 'All Ports'}, ${ic ? 'channel ' + ic : 'all channels'}. Send To: ${to > 0 ? 'track ' + to : 'none'}`;
    if (s.midiGo.textContent !== t) s.midiGo.textContent = t;
    s.midiGo.classList.toggle('on', parts.length > 0); s.midiGo.title = more; s.midiGo.setAttribute('aria-label', `${s.title}, ${more}`);
  }
  function sends() {
    const all = [...strips.values()].filter((s) => s.id < 128 && s.midi && s.midi[5] != null), sig = JSON.stringify(all.map((s) => [s.id, s.title, s.midi[5]]));
    if (sig === sendSig) return;
    sendSig = sig;
    const to = new Map(all.map((s) => [s.id + 1, s.midi[5]]));
    const back = (from, me) => { for (let n = 0; from > 0 && n < 130; n++) { if (from === me) return true; from = to.get(from); } return false; };
    for (const s of strips.values()) s.sendRow.hidden = !to.has(s.id + 1);
    for (const s of all) {
      if (document.activeElement === s.send) continue;        // the list is open
      const x = s.midi[5], list = [[0, '<none>'], ...all.filter((t) => !back(t.id + 1, s.id + 1)).map((t) => [t.id + 1, `${t.id + 1} ${t.title}`])];
      if (!list.some(([v]) => v === x)) list.push([x, x > 0 ? 'Track ' + x : '?']);
      s.send.replaceChildren(...list.map(([v, t]) => h('option', { value: String(v) }, t)));
      s.send.value = String(x); s.send.classList.toggle('on', x !== 0); s.send.setAttribute('aria-label', 'Send To ' + s.title);
    }
  }
  let inputs = [0, 0];
  function inputBox(s) {
    const go = (x) => { s.in = x; s.until.in = performance.now() + 2000; input(s); Live.mix(OP.input, s.id, x); };
    s.inList = h('select', { title: 'Audio input' });
    s.inList.addEventListener('change', () => { const x = +s.inList.value; s.inList.blur(); go(x); });
    s.inStep = [-1, 1].map((n) => { const b = h('button', { type: 'button', title: n < 0 ? 'Previous input' : 'Next input' }, n < 0 ? '\u2212' : '+'); b.addEventListener('click', () => { const x = s.inAll[s.inAll.indexOf(s.in === 14 || s.in === 15 ? 0 : s.in) + n]; if (x != null) go(x); }); return b; });
    s.inBox = h('div', { className: 'mx-to mx-in', hidden: true }, h('div', { className: 'steps' }, s.inStep[0], s.inList, s.inStep[1]));
    s.midiBox.append(s.inBox);
  }
  // The MPC counts 28 channels: 0-13 pairs, 14 and 15 nothing (it takes them as 0), 16-43 single ones. Those the device has not are "<none>" on the MPC too.
  const inChannel = (x) => (x > 15 ? x - 16 : 2 * x), inReal = (x) => (x > 15 ? x - 15 : 2 * x + 2) <= inputs[0] + inputs[1];
  function inText(x) {
    const a = inChannel(x), usb = a >= inputs[0], n = usb ? a - inputs[0] : a;
    if (!inReal(x)) return (x > 15 ? a + 1 : `${a + 1}/${a + 2}`) + ' none';
    return (usb ? 'USB ' : 'In ') + (x > 15 ? n + 1 : `${n + 1}/${n + 2}`);
  }
  function input(s) {
    const x = s.in === 14 || s.in === 15 ? 0 : s.in, on = canSet && x != null && inputs[0] * inputs[1] > 0;
    s.inBox.hidden = !on;
    if (!on) return;
    const all = range(44, (i) => i).filter((i) => i !== 14 && i !== 15);
    const sig = String(inputs), at = all.indexOf(x);
    s.inAll = all;
    s.inStep.forEach((b, i) => { b.disabled = all[at + (i ? 1 : -1)] == null; b.setAttribute('aria-label', b.title + ' ' + s.title); });
    if (document.activeElement === s.inList) return;
    if (sig !== s.inSig) { s.inSig = sig; s.inList.replaceChildren(...all.map((n) => h('option', { value: String(n) }, inText(n)))); }
    s.inList.value = String(x); s.inList.setAttribute('aria-label', 'Audio input ' + s.title);
  }
  let names = {}, namesSig = '', canSet = false, mono = 0;              // of the submixes and outputs: from the seventh on the outputs are USB
  function outText(x) {
    if (x == null) return '';
    if (x === 0) return 'Off';
    if (x < 9) return names[127 + x] || 'Sub ' + x;
    const pair = x < 25 ? x - 9 : (x - 101) >> 1, name = names[140 + pair] || `Out ${2 * pair + 1}/${2 * pair + 2}`;
    return x < 25 ? name : name.replace(/(\d+)\D+(\d+)(?=\D*$)/, x % 2 ? '$1' : '$2');   // "31,32 <none>" too
  }
  function output(s) {
    const x = /^(midi|cv)/i.test(s.type) ? null : s.out, list = canSet && x != null;
    s.toText.hidden = list; s.toList.hidden = s.toBox.hidden = !list;
    s.toText.textContent = outText(x); s.toText.title = x == null ? '' : 'Audio output';
    if (!list) return;
    const all = [...range(24, (i) => i + 1), ...range(2 * mono, (i) => i + 101)]        // submixes, pairs, then the single outputs, as on the MPC
      .filter((n) => (n < 9 ? s.id < 128 && names[127 + n] : names[n < 25 ? 131 + n : 140 + ((n - 101) >> 1)]));
    if (!all.includes(x)) { all.push(x); all.sort((a, b) => a - b); }   // off
    s.toAll = all;
    s.toStep.forEach((b, i) => { const to = all[all.indexOf(x) + (i ? 1 : -1)]; b.disabled = !to; b.setAttribute('aria-label', b.title + ' ' + s.title); });
    if (document.activeElement === s.toList) return;
    const sig = all.join() + namesSig;
    if (sig !== s.toSig) { s.toSig = sig; s.toList.replaceChildren(...all.map((n) => h('option', { value: String(n) }, outText(n)))); }
    s.toList.value = String(x); s.toList.setAttribute('aria-label', 'Audio output ' + s.title);
  }
  function flip(s, what) {
    const on = !s.on[what];
    s.on[what] = on; s.until[what] = performance.now() + 600;
    marks(s); Live.mix(OP[what], s.id, on ? 1 : 0);
  }
  // the MPC's fixed numbers for its own ports; every other number is made from the name of a connected device
  const NONE = 0x7ffffff4, PITCH = 0x7ffffff5, PORTS = { 0x7ffffffe: 'Global', 0x7ffffffd: 'All Ports', 0x7ffffffc: '<none>', 0x7ffffffb: 'DAW', 0x7ffffffa: 'Pads', 0x7ffffff9: 'Keyboard', 0x7ffffff6: 'DIN', 0x7ffffff5: '<none>', [NONE]: '<none>' };
  let known = { in: {}, out: {} }, asked = -1e9;                 // the ports of the connected devices, from the server
  const short = (t) => t.replace(/ MIDI 1$/, '').replace(/^USB MIDI Port/, 'USB Port');
  const range = (n, f) => Array.from({ length: n }, (_, i) => f(i));
  const devices = (o) => Object.entries(o).map(([k, t]) => [+k, short(t)]).sort((a, b) => a[1].localeCompare(b[1]));
  const LIST = {
    ip: () => [[0x7ffffffd, 'All Ports'], [0x7ffffffc, '<none>'], [0x7ffffff9, 'Keyboard'], [0x7ffffffa, 'Pads'], [PITCH, 'Pitch to MIDI'], ...devices(known.in)],
    ic: () => range(17, (i) => [i, i ? 'Ch ' + i : 'All']),
    op: () => [[NONE, '<none>'], ...devices(known.out)],
    oc: () => range(16, (i) => [i, 'Ch ' + (i + 1)]),
  };
  let tpls = '';
  const KINDS = ['Drum', 'Keygroup', 'Plugin', 'MIDI', 'CV', 'Audio'];   // as in shared/newtrack.lua
  function menu(have) {                                       // new tracks: from the templates there are
    const o = (value, text) => h('option', { value: String(value) }, text);
    $('mx-add').replaceChildren(o('', '+ Track'), ...KINDS.map((k, i) => have.includes(k) && o(8 + i, `New ${k} track from the template`)).filter(Boolean), o(7, 'Save the selected track as template'));
  }
  async function askPorts() {
    if (performance.now() - asked < 5000) return;
    asked = performance.now();
    const p = await Live.ports(), t = await Live.templates(), sig = JSON.stringify(t);
    if (Array.isArray(t) && sig !== tpls) { tpls = sig; menu(t); }
    if (p && p.in && p.out && JSON.stringify(p) !== JSON.stringify(known)) { known = p; for (const s of strips.values()) if (s.title) marks(s); }
  }
  function field(s, key, at, name) {                          // one choice of the routing, a list of the browser
    const e = h('select', { title: name, ariaLabel: name });
    e.addEventListener('change', () => {
      const x = +e.value, u = x >>> 0;
      s.midi = s.midi.slice(); s.midi[at] = x; s.until.monitor = performance.now() + 1500;
      if (key === 'ic' || key === 'oc') Live.mix(key === 'ic' ? OP.inCh : OP.outCh, s.id, x);
      else { Live.mix(OP.low, s.id, u & 16383); Live.mix(OP.mid, s.id, u >>> 14 & 16383); Live.mix(OP.high, s.id, u >>> 28 | (key === 'op' ? 16 : 0)); }
      e.blur();
    });
    s.f[key] = { e, at, was: '' };
    return e;
  }
  const portName = (key, x) => (key === 'ip' && x === PITCH ? 'Pitch to MIDI' : key === 'ip' && x === NONE ? '' : PORTS[x]) || (x > 0x7fffff00 ? 'port ' : '? ') + (x >>> 0).toString(16);   // these two mean none only for an output
  function choices(s) {
    for (const [key, f] of Object.entries(s.f)) {
      const x = s.midi[f.at], list = LIST[key]();
      if (x != null && !list.some(([v]) => v === x)) list.push([x, key === 'oc' ? 'off' : key === 'ic' ? '?' : portName(key, x)]);
      const sig = JSON.stringify(list);
      if (document.activeElement === f.e) continue;           // the list is open
      if (sig !== f.was) { f.was = sig; f.e.replaceChildren(...list.map(([v, t]) => h('option', { value: String(v) }, t))); }
      f.e.value = String(x);
    }
  }
  function marks(s) {
    s.midiBox.classList.toggle('none', !s.midi); s.midiGo.hidden = !s.midi || s.midi[1] == null; s.mon.hidden = !s.midi; s.keys.classList.toggle('bus', !s.midi); s.outBox.hidden = !s.midi || !midi(s);
    if (s.midi) {
      const m = s.midi[0];
      s.mon.textContent = MON[m] || '?'; s.mon.className = 'mx-mon' + (m === 0 ? '' : ' on');
      s.mon.title = 'Monitor: off, in, auto, merge'; s.mon.setAttribute('aria-label', 'Monitor ' + (MON[m] || '') + ' ' + s.title);
      choices(s);
      if (s.midi[1] != null) route(s);
    }
    for (const w of ['mute', 'solo', 'arm']) { s.b[w].classList.toggle('on', !!s.on[w]); s.b[w].setAttribute('aria-pressed', String(!!s.on[w])); }
    s.el.classList.toggle('muted', !!s.on.mute);
    s.st.hidden = s.stem === '-'; s.st.disabled = rolling; s.st.className = 'mx-stem' + (s.stem !== '1' ? '' : rolling ? ' on rec' : ' on');
    s.st.setAttribute('aria-pressed', String(s.stem === '1')); s.st.setAttribute('aria-label', 'Record to a file: ' + s.title);
    s.a.hidden = s.auto < 0; s.a.className = 'mx-auto a' + s.auto; s.a.textContent = AUTO[s.auto] || '';
    s.a.setAttribute('aria-label', 'Automation ' + (AUTO[s.auto] || '') + ' ' + s.title);
  }

  // ---------------------------------------------------------------- a picture arrived
  let chosen = 0;                                             // until then our own choice counts, the MPC needs a moment
  const FULL_DRIVE = 'writing failed. Is the drive full?';
  const RECS = [                                              // the two recorders; fails = count of errors, a new one is said for a while
    { key: 'stems', go: 5, bit: 2, name: 'Tracks', what: 'Track recorder', fails: null, err: { 1: 'no channel with the insert Track Rec was found.', 2: 'the folder for recordings cannot be written.', 3: 'not enough memory.', 5: FULL_DRIVE, 6: 'the last recording is still being finished.', 8: 'no channel is switched on. Tap File on the channels to record.' } },
    { key: 'master', go: 6, bit: 1, name: 'Outputs', what: 'Output recorder', fails: null, err: { 0: 'the Live Output Recorder is missing or too old.', 1: 'it hears no sound. After switching on, the MPC needs the patch Addin Restore for it.', 4: 'not enough memory.', 5: 'the folder for recordings cannot be written.', 7: FULL_DRIVE, 9: 'the audio output was closed.' } },
  ];
  // Only the newest value of a number goes to the MPC: stop and play share one, every other button has its own, else two quick taps on
  // different buttons are one. The recorders are told what to do, not to change over: a tap too many or too late does no harm.
  function go(x) {
    const r = RECS.find((y) => y.go === x);
    Live.mix(OP.go, x < 3 ? 0 : x, r ? 4 + 2 * x + (Live.data.rec & r.bit ? 0 : 1) : x);
  }
  let failed = '', failedAt = 0, said = null;
  let rolling = false;                                        // the track recorder runs: no switching now
  const sets = (e, name, v) => { if (e.getAttribute(name) !== v) e.setAttribute(name, v); };     // this runs with every picture: write only what changed
  function title() {                                          // a recording can be seen in the tab too
    const t = (Live.data && Live.data.rec ? '\u25CF Recording: ' : '') + 'Live Web Mixer' + (view === 'mixer' ? '' : ': ' + VIEWS[view]);
    if (document.title !== t) document.title = t;
  }
  function take(mix) {
    rolling = !!(Live.data.rec & 2);
    title();
    for (const r of RECS) {
      const t = mix[r.key], b = $('mx-go').querySelector(`[data-go="${r.go}"]`), on = !!(Live.data.rec & r.bit);
      b.hidden = !t; b.classList.toggle('on', on); sets(b, 'aria-pressed', String(on)); sets(b, 'aria-label', 'Record ' + r.name);
      if (!t) continue;
      const text = on ? `\u25CF ${Math.floor(t[0] / 60)}:${String(t[0] % 60).padStart(2, '0')}` : '\u25CF ' + r.name;
      if (b.textContent !== text) b.textContent = text;
      if (r.fails !== null && t[3] !== r.fails) { failed = r.what + ': ' + (r.err[t[2]] || 'the recorder does not answer (error ' + t[2] + ').') + RECS.map((y) => y !== r && Live.data.rec & y.bit ? ' The ' + y.what.toLowerCase() + ' is running.' : '').join(''); failedAt = performance.now(); }
      r.fails = t[3];
    }
    for (const [x, on] of [[1, mix.play], [3, mix.rec], [4, mix.dub]]) {
      const b = $('mx-go').querySelector(`[data-go="${x}"]`);
      b.classList.toggle('on', !!on); b.classList.toggle('armed', x > 1 && !!on && !mix.play); sets(b, 'aria-pressed', String(!!on));
    }
    if (mix.say) {
      if (said !== null && mix.say[0] !== said) { asked = -1e9; if (!/^Close the window on the MPC/.test(mix.say[1])) { failed = mix.say[1]; failedAt = performance.now(); } }   // that one the page says itself, as long as it is true
      said = mix.say[0];
    }
    $('mx-add').hidden = !mix.say;
    const now = performance.now(), ids = mix.ch.map((c) => c[0]).join();
    if (ids !== order) {
      order = ids; builtAt = now;
      const keep = new Set(mix.ch.map((c) => c[0]));
      for (const [id, s] of strips) if (!keep.has(id)) { seen.unobserve(s.el); sized.unobserve(s.sheet); s.el.remove(); strips.delete(id); }
      let last = null;
      for (const [id] of mix.ch) {
        if (!strips.has(id)) { const s = build(id); strips.set(id, s); s.el.strip = s.sheet.strip = s; seen.observe(s.el); sized.observe(s.sheet); }
        const s = strips.get(id), first = GROUPS.some(([, g]) => g === id) && id > 0;
        s.el.classList.toggle('first', first);
        if (last ? last.nextSibling !== s.el : $('mx-strips').firstChild !== s.el) { if (last) last.after(s.el); else $('mx-strips').prepend(s.el); }
        last = s.el;
      }
      groups();
    }
    canSet = mix.out === 1; mono = mix.mono || 0; inputs = mix.in || [0, 0];
    names = Object.fromEntries(mix.ch.filter((c) => c[0] > 127 && (c[0] < 136 || c[0] > 139)).map((c) => [c[0], c[1].replace(/^Submix (?=\d+$)/, 'Sub ').replace(/^USB\s+Out(put)?s?\s+(?=\d)/i, 'USB ')]));
    namesSig = JSON.stringify(names) + canSet + inputs + ',' + mono;
    mix.ch.forEach((d, i) => {
      const s = strips.get(d[0]), stem = (mix.st || '')[i] || '-', sig = d.join('|') + (mix.sel === d[0]) + stem + rolling + namesSig;
      s.side.forEach((m, n) => { const u = mix.u.substr(i * 4 + n * 2, 2); m.u = u === '--' ? null : parseInt(u, 16); });
      s.meter.classList.toggle('mono', s.side[1].u === null);
      if ((mix.cl || '')[i] === '1') s.over.at = now;
      s.notes.v = parseInt((mix.nt || '').substr(i * 2, 2), 16) / 127 || 0;
      if (!(now < s.until.fx)) { const x = mix.ins && mix.ins[i]; s.fx = x ? x.map((k) => k && [mix.fx[Math.abs(k) - 1] || '', k > 0]) : null; inserts(s); }
      const wait = Object.values(s.c).some((c) => c.ptr !== null || now < c.until) || Object.values(s.until).some((t) => now < t) || now < chosen;
      if (sig === s.sig && !s.again) return;
      s.sig = sig; s.again = wait;                             // look once more when the hand is off
      const [id, name, color, type] = d, f = d[10];
      if (name !== s.title || type !== s.type) {
        s.title = name; s.type = type;
        s.no.textContent = number(id); s.name.textContent = name; s.el.setAttribute('aria-label', name);
        s.scale.forEach((e, n) => { e.textContent = midi(s) ? '' : String(TICKS[n]); });
        for (const w in s.c) s.c[w].el.setAttribute('aria-label', name + ' ' + (w === 'volume' || w === 'pan' ? w : 'send ' + w.slice(4)));
        for (const w in s.b) s.b[w].setAttribute('aria-label', s.b[w].label + ' ' + name);
      }
      const hex = '#' + (color || 0x8b9196).toString(16).padStart(6, '0');
      if (hex !== s.hex) { s.hex = hex; s.el.style.setProperty('--c', hex); s.el.style.setProperty('--on', bright(color || 0x8b9196) ? '#000' : '#fff'); }
      if (now >= chosen) s.el.classList.toggle('sel', mix.sel === id && id < 128);
      for (const w in AT) if (s.c[w].ptr === null && now >= s.c[w].until && s.c[w].x !== d[AT[w]]) show(s, w, d[AT[w]]);
      if (!(now < s.until.monitor)) s.midi = d[12] || null;
      if (!(now < s.until.out)) s.out = id < 140 ? d[13] : null;
      if (!(now < s.until.in)) s.in = id < 128 ? d[14] : null;
      output(s); input(s);
      if (!(now < s.until.stem)) s.stem = stem;
      if (!(now < s.until.auto)) s.auto = d[11] == null ? -1 : d[11];
      [['mute', 1], ['solo', 2], ['arm', 4]].forEach(([w, bit]) => { if (!(now < s.until[w])) s.on[w] = !!(f & bit); s.b[w].hidden = !(f & bit * 8); });
      for (const w of SENDS) if (d[AT[w]] < 0) s.c[w].el.classList.add('none');
      marks(s);
    });
    sends();
    Clips.take(mix, strips);
    if (follow) {
      if (mix.clip) Clips.follow(false);
      if (selected !== null && mix.sel !== selected && now >= chosen) near(mix.sel);
    }
    if (now >= chosen) selected = mix.sel;
  }
  const bright = (c) => (c >> 16 & 255) * 0.299 + (c >> 8 & 255) * 0.587 + (c & 255) * 0.114 > 140;

  // The meters of a strip are one canvas: moving elements instead made the browser paint and lay out the page again for every picture,
  // on the built-in screen of the MPC that was most of the work. Strips outside of the window rest.
  const seen = new IntersectionObserver((list) => {
    for (const { target: { strip: s }, isIntersecting: on } of list) { if (on && !s.seen) for (const m of [...s.side, s.notes]) m.level = m.peak = 0; s.seen = on; }
  }, { rootMargin: '0px 60px' });
  const sized = new ResizeObserver((list) => {
    for (const { target: e, contentRect: r } of list) { const d = window.devicePixelRatio || 1; e.width = Math.round(r.width * d); e.height = Math.round(r.height * d); e.strip.drawn = ''; }
  });
  function draw(s) {
    const W = s.sheet.width, H = s.sheet.height, d = window.devicePixelRatio || 1, px = (x) => Math.round(x * d);
    if (!W || !H) return;
    const mono = s.side[1].u === null, step = px(7), notes = Math.round(s.notes.level * H);
    const bars = (mono ? [s.side[0]] : s.side).map((m) => [Math.round(m.level * H), m.peak > 0.03 ? Math.round(m.peak * H) : 0]);
    const sig = `${bars} ${notes} ${s.hex} ${s.on.mute}`;     // nothing moved by a pixel: nothing to draw
    if (sig === s.drawn) return;
    s.drawn = sig;
    const g = s.pen, all = W - px(9), one = mono ? all : Math.round((all - px(2)) / 2), dim = s.on.mute ? 0.3 : 1;     // 9: the notes, 2: the gap, as in style.css
    g.clearRect(0, 0, W, H);
    g.fillStyle = s.hex || '#8b9196';
    bars.forEach(([level, peak], i) => {
      const x = i ? all - one : 0;
      g.globalAlpha = 0.9 * dim; g.fillRect(x, H - level, one, level);
      if (peak) { g.globalAlpha = dim; g.fillRect(x, H - peak, one, px(2)); }
    });
    g.globalAlpha = 1;
    for (let y = 0; y < notes; y += step) { const high = Math.min(px(4), notes - y); g.fillRect(W - px(6), H - y - high, px(6), high); }
  }
  let clock = 0;
  function frame(now) {                                       // the meters: up at once, down gently, the peak stays a moment
    if (!open) return;
    const dt = Math.min(0.1, (now - clock) / 1000); clock = now;
    const live = Live.status === 'on';
    if (view !== 'clips') for (const s of strips.values()) {
      if (!s.seen) continue;
      for (const m of s.side) {
        const goal = live && m.u ? place(m.u / 127 * 60 - 60) : 0;
        m.level = goal > m.level ? goal : Math.max(goal, m.level - dt * 0.9);
        if (m.level >= m.peak) { m.peak = m.level; m.peakAt = now; } else if (now - m.peakAt > 1200) m.peak = Math.max(m.level, m.peak - dt * 0.5);
      }
      const n = s.notes, v = live ? n.v : 0;
      n.level = v > n.level ? v : Math.max(v, n.level - dt * 1.6);
      draw(s);
      const over = live && now - s.over.at < 1500;             // long enough to be seen
      if (over !== s.over.on) { s.over.on = over; s.over.el.classList.toggle('on', over); }
    }
    requestAnimationFrame(frame);
  }

  // ---------------------------------------------------------------- around it
  function ask() {                                            // and which devices are there
    if (Live.status === 'on' && !document.hidden) askPorts();
    keep();
  }
  function keep() {                                           // "still here, and this is what I show"
    const box = $('mx-scroll'), all = view === 'clips' ? Clips.list() : [...$('mx-strips').children], l = box.scrollLeft, r = l + box.clientWidth;
    let first = all.findIndex((e) => e.offsetLeft + e.offsetWidth > l), n = 0;
    if (first < 0) first = 0;
    while (all[first + n] && all[first + n].offsetLeft < r) n++;
    if (Live.status === 'on' && !document.hidden) Live.mix(OP.window, clamp(first, 0, 155), clamp(n || 16, 1, 40));
    if (view !== 'mixer' && Live.status === 'on' && !document.hidden) Clips.ask();
    groups();
  }
  function groups() {
    const box = $('mx-scroll'), l = box.scrollLeft + 20, ids = [...strips.keys()];
    let now = 0;
    if (went && Math.abs(box.scrollLeft - went.at) > 4) went = null;
    GROUPS.forEach(([, g], i) => { const id = Math.min(...ids.filter((x) => x >= g)), s = strips.get(id); if (s && s.el.offsetLeft <= l) now = i; });
    if (went) now = went.i;                                   // the last ones may not reach the left edge
    if (document.activeElement !== $('mx-jump')) $('mx-jump').value = String(now);
    [...$('mx-groups').children].forEach((b, i) => { b.classList.toggle('on', i === now); sets(b, 'aria-pressed', String(i === now)); });
  }
  let went = null;                                            // the group asked for, until somebody scrolls
  function jump(g) {
    const id = Math.min(...[...strips.keys()].filter((x) => x >= g)), s = strips.get(id);
    if (!s) return;
    const box = $('mx-scroll'), i = GROUPS.findIndex(([, x]) => x === g), end = i + 1 < GROUPS.length ? GROUPS[i + 1][1] : 256;
    box.scrollLeft = s.el.offsetLeft;
    went = { i, at: box.scrollLeft };
    for (const [n, x] of strips) { x.el.classList.remove('here'); if (n >= g && n < end) { void x.el.offsetWidth; x.el.classList.add('here'); } }
    ask();
  }
  // ---------------------------------------------------------------- the three views, the divider between clips and mixer, follow
  const VIEWS = { mixer: 'Mixer', clips: 'Clips', both: 'Clips and mixer' };
  let view = 'mixer', high = 0, follow = false, selected = null;
  try { high = +localStorage.getItem('webmixer-split') || 0; follow = localStorage.getItem('webmixer-follow') === '1'; } catch (e) { /* private mode */ }
  const save = (k, x) => { try { localStorage.setItem(k, x); } catch (e) { /* private mode */ } };
  function near(id) {                                         // bring a track onto the screen, if it is not there
    const list = view === 'clips' ? Clips.list() : [...strips.values()].map((s) => s.el), e = list[[...strips.keys()].sort((a, b) => a - b).indexOf(id)], box = $('mx-scroll');
    if (!e) return;
    const room = box.clientWidth - (view === 'mixer' ? 0 : $('cl-rows').offsetWidth + (parseFloat(getComputedStyle($('mixer')).getPropertyValue('--side')) || 0));
    if (e.offsetLeft < box.scrollLeft || e.offsetLeft + e.offsetWidth > box.scrollLeft + room) box.scrollLeft = Math.max(0, e.offsetLeft - room / 3);
  }
  function split(px) {                                        // height of the mixer below the clips
    const box = $('mx-scroll'), all = box.clientHeight;
    if (view !== 'both' || !all) return;
    const x = Math.round(clamp(px || all * 0.5, 56, Math.max(56, all - 128)));
    $('mixer').style.setProperty('--mxh', x + 'px'); $('mixer').style.setProperty('--bar', box.offsetHeight - all + 'px');
    $('mx-split').setAttribute('aria-valuenow', Math.round(x / all * 100));
    return x;
  }
  function divider() {
    const e = $('mx-split');
    let from = null;
    e.addEventListener('pointerdown', (ev) => { if (ev.button) return; e.setPointerCapture(ev.pointerId); from = { y: ev.clientY, h: $('mx-strips').offsetHeight };
      held(ev.pointerId, (x) => { if (from) high = split(from.h + from.y - x.clientY); }, () => { if (from) { from = null; save('webmixer-split', high); keep(); } }); });
    e.addEventListener('dblclick', () => { high = 0; split(0); save('webmixer-split', 0); keep(); });
    e.addEventListener('keydown', (ev) => { const d = { ArrowUp: 24, ArrowDown: -24 }[ev.key]; if (!d) return; ev.preventDefault(); high = split($('mx-strips').offsetHeight + d); save('webmixer-split', high); keep(); });
    new ResizeObserver(() => split(high)).observe($('mx-scroll'));
  }
  function bar() {                                            // the line at the top: do all of its buttons fit?
    const e = $('mx-top');
    e.classList.remove('two');
    const end = e.getBoundingClientRect().right - parseFloat(getComputedStyle(e).paddingRight);
    e.classList.toggle('two', [...e.children].some((x) => x.getBoundingClientRect().right > end + 1));
  }
  function setView(v) {
    view = v; since = performance.now(); selected = null; Clips.reset();
    for (const x of Object.keys(VIEWS)) $('mixer').classList.toggle('v-' + x, x === v);
    for (const b of $('mx-view').children) { b.classList.toggle('on', b.dataset.view === v); b.setAttribute('aria-pressed', String(b.dataset.view === v)); }
    title();
    bar();
    split(high);
    if (Live.data && Live.data.mix) Clips.take(Live.data.mix, strips);
    if (open) ask();
  }
  // While a window is open on the MPC nothing can be changed there: the controls are locked. Views, transport and recorders go on.
  let locked = false, told = { text: '', at: 0 };
  function lock(x) {
    if (x === locked) return;
    locked = x;
    if (x) for (const d of document.querySelectorAll('#mixer dialog')) if (d.open) d.close();
    for (const e of [$('cl-grid'), $('mx-strips'), document.querySelector('#cl-panel .pn-body'), $('cl-bpm'), $('cl-quant'), $('cl-met'), $('cl-config'), $('mx-add')]) if (e) e.inert = x;
    $('mixer').classList.toggle('locked', x);
  }
  function note() {
    if (document.hidden) return;
    const st = Live.status, mix = Live.data && Live.data.mix, old = st === 'on' && (!mix || view !== 'mixer' && !Clips.there()) && performance.now() - since > 4000;
    const text = st === 'connecting' ? 'Looking for the MPC...' : st === 'lost' ? 'No connection to the MPC. It is tried again all the time.'
      : old ? 'The MPC does not send ' + (mix ? 'clip' : 'mixer') + ' data. The script WebMixer.lua there is from another version, run the installer again.' : mix && mix.pop ? 'A window is open on the MPC. This page waits until it is closed.' : mix || strips.size && performance.now() - since < 2000 ? '' : 'Reading the channels...';
    if (failed && performance.now() - failedAt > 10000) failed = '';
    let say = text || failed;
    if (say) { if (say !== told.text) told = { text: say, at: performance.now() }; }
    else if (told.text && !/^(Looking|Reading)/.test(told.text) && performance.now() - told.at < 4000) say = told.text;   // long enough to be read; the controls are free already
    else told = { text: '', at: 0 };
    if ($('mx-note').textContent !== say) $('mx-note').textContent = $('mx-note').title = say;
    $('mx-note').classList.toggle('none', !say);              // its place at the bottom stays, nothing moves
    $('mixer').classList.toggle('wait', !!text);
    lock(st !== 'on' || !!(mix && mix.pop));
  }
  function update(what) {
    if (what === 'status') { since = performance.now(); if (Live.status === 'on') ask(); }
    if (Live.status === 'on' && Live.data.mix) take(Live.data.mix);
    note();
  }
  function start(v) {
    if (!$('mx-groups').children.length) {
      Clips.start({ h, hold, choose, edit, drop, show: (s, x) => Live.mix(OP.mpc, s.id, x), bright, number, sum, bytes, clean, NAME_MAX, view: () => view });
      $('mx-view').append(...[['clips', 'Clips'], ['both', 'Both'], ['mixer', 'Mixer']].map(([x, t]) => { const b = h('button', { type: 'button', title: VIEWS[x] }, t); b.dataset.view = x; b.addEventListener('click', () => { location.hash = x; }); return b; }));
      const f = $('mx-follow'), mark = () => { f.classList.toggle('on', follow); f.setAttribute('aria-pressed', String(follow)); };
      f.addEventListener('click', () => { follow = !follow; save('webmixer-follow', follow ? '1' : '0'); mark(); if (follow) { if (view !== 'mixer') Clips.follow(true); if (Live.data && Live.data.mix) near(Live.data.mix.sel); } });
      mark(); divider();
      $('mx-groups').append(...GROUPS.map(([t, g]) => { const b = h('button', { type: 'button' }, t); b.addEventListener('click', () => jump(g)); return b; }));
      $('mx-jump').append(...GROUPS.map(([t], i) => h('option', { value: String(i) }, t)));
      $('mx-jump').addEventListener('change', (ev) => { const i = +ev.target.value; ev.target.blur(); jump(GROUPS[i][1]); });
      for (const b of $('mx-go').children) b.addEventListener('click', () => go(+b.dataset.go));
      $('mx-add').addEventListener('change', (ev) => { if (ev.target.value) go(+ev.target.value); ev.target.value = ''; ev.target.blur(); });
      menu([]);
      $('mx-route').addEventListener('click', (ev) => { if (ev.target === $('mx-route')) $('mx-route').close(); });
      let due = null;
      $('mx-scroll').addEventListener('scroll', () => { if (!due) due = setTimeout(() => { due = null; if (open) ask(); }, 150); }, { passive: true });
    }
    const fits = new ResizeObserver(bar); for (const e of [$('mx-top'), ...$('mx-top').children]) fits.observe(e);
    setView(v);
    open = true; since = clock = performance.now();
    note();
    timer = setInterval(() => { ask(); note(); }, 1000);
    requestAnimationFrame(frame);
  }
  function pick(d, e) {                                        // the list of a select as a window
    const x = h('button', { type: 'button' }, 'Close'); x.addEventListener('click', () => d.close());
    const all = h('div', { className: 'all' }, ...[...e.options].filter((o) => o.value !== '').map((o) => {
      const on = o.value === e.value, b = h('button', { type: 'button', className: on ? 'on' : '' }, o.textContent);
      b.setAttribute('aria-pressed', String(on));
      b.addEventListener('click', () => {
        d.close();
        if (on || !e.isConnected || ![...e.options].some((y) => y.value === o.value)) return;
        e.value = o.value; e.dispatchEvent(new Event('change', { bubbles: true }));
      });
      return b;
    }));
    d.replaceChildren(h('header', {}, h('b', { id: 'mx-list-text' }, e.getAttribute('aria-label') || e.title), x), all);
    d.showModal(); x.focus();
    const now = all.querySelector('.on');
    if (now) all.scrollTop = now.offsetTop - all.offsetTop - all.clientHeight / 2;
  }
  // ---------------------------------------------------------------- the address says which view: #mixer, #clips, #both
  const wanted = () => (VIEWS[location.hash.slice(1)] ? location.hash.slice(1) : 'mixer');
  window.addEventListener('hashchange', () => setView(wanted()));
  $('mx-exit').addEventListener('click', () => { location.href = '../e16layout/'; });
  Live.there('e16layout').then((yes) => { $('mx-exit').hidden = !yes; });
  Live.listen(update);
  // A hidden page does not ask, so the MPC stops sending the channels. Back again: ask at once, and that break is no missing data
  document.addEventListener('visibilitychange', () => { if (!document.hidden && open) { since = performance.now(); if (Live.status === 'on') ask(); note(); } });
  if (location.hostname === '127.0.0.1') {                     // a browser on the MPC itself
    $('mixer').classList.add('own');
    const d = h('dialog', { id: 'mx-list' });
    d.setAttribute('aria-labelledby', 'mx-list-text'); $('mixer').append(d);
    d.addEventListener('click', (ev) => { if (ev.target === d) d.close(); });
    document.addEventListener('mousedown', (ev) => { if (ev.target.closest('select')) ev.preventDefault(); }, true);
    document.addEventListener('click', (ev) => { const e = ev.target.closest('select'); if (e && !e.disabled && !d.open) { ev.preventDefault(); pick(d, e); } }, true);
  }
  start(wanted());
  Live.connect();
})();
