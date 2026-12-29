// panel.js -- the small area beside the row launch bar: what one clip, its row or the arrangement, and its track can be told.
// clips.js says which slot (Panel.show); the values come as "one" in the clip part of the live picture (docs/PROTOCOL.md).
// All positions are pulses, shown as bars.beats.ticks.
(function () {
  'use strict';
  const Live = window.Live, $ = (id) => document.getElementById(id), OP = { look: 37, high: 38, low: 39, set: 40 };
  const F = { mode: 0, q: 1, color: 2, legato: 3, loop: 4, aFrom: 5, aTo: 6, from: 7, to: 8, lFrom: 9, lTo: 10, asTrack: 11, aLoop: 12, punch: 13, pIn: 14, pOut: 15,
    act: 16, time: 17, all: 19, none: 20, snap: 21, noSnap: 22, tempo: 23, rColor: 24, apply: 25, flat: 26, flatE: 27, edit: 28, toArr: 29, grid: 30 };
  const QUANT = ['Global', 'Off', '8 bars', '4 bars', '2 bars', '1 bar', '1/2', '1/4', '1/8', '1/16', '1/32', '1/64'];
  const ACTS = [[0, 'None'], [5, 'To next'], [6, 'To next or first'], [3, 'To previous'], [4, 'To previous or last'], [7, 'To previously playing'], [8, 'To random (include this)'], [9, 'To random (exclude this)'], [2, 'Back to arrange'], [1, 'Stop']];
  const GOTO = 10;                                            // + the row
  const COLORS = ['ff3b30', 'ff7a00', 'ffb300', 'ffe600', 'a8e000', '40c040', '00b894', '00c8c8', '00a0ff', '2f6bff', '6a4dff', 'a040ff', 'd43cff', 'ff40b0', 'ff7a9c', 'c08a5a', 'ffffff', 'a8b0b8', '6b747c', '3a4046'];
  let C = null, h = null, at = { c: 0, r: 1 }, tab = 'clip', one = null, open = false, asked = 0, told = '', beats = [4, 960];
  const until = {}, parts = {}, all = [];                     // all = the controls: { key, box, get, put }

  // ---------------------------------------------------------------- to the MPC
  function look() { if (open && Live.status === 'on' && !document.hidden) Live.mix(OP.look, at.c === null ? 155 : at.c, at.r); }
  function set(f, x) {
    const lo = x & 0x3fff;
    until[f] = performance.now() + 1200;
    Live.mix(OP.high, f, x >> 14 | ((lo ^ lo >> 4 ^ lo >> 8 ^ lo >> 12) & 15) << 10); Live.mix(OP.low, f, lo); Live.mix(OP.set, f, (at.c || 0) << 7 | at.r);
  }
  // ---------------------------------------------------------------- positions
  const text = (x, len) => { const [n, p] = beats, b = n * p, o = len ? 0 : 1; return [Math.floor(x / b) + o, Math.floor(x % b / p) + o, x % p].join('.'); };
  function pulses(t, len) {                                   // "3", "3.2", "3.2.480"; a length counts from 0
    const v = t.trim().split(/[.:, ]+/).map(Number), [n, p] = beats, o = len ? 0 : 1;
    if (!t.trim() || v.length > 3 || v.some((x) => !Number.isInteger(x) || x < 0)) return null;
    const x = ((v[0] - o) * n + ((v[1] === undefined ? o : v[1]) - o)) * p + (v[2] || 0);
    return x >= 0 && x < 1 << 24 ? x : null;
  }

  // ---------------------------------------------------------------- the controls
  const but = (t, f, cls, title) => { const b = h('button', { type: 'button', className: cls || '', title: title || '' }, t); b.addEventListener('click', f); return b; };
  const line = (name, ...e) => h('div', { className: 'pn-line' }, h('span', {}, name), ...e);
  function control(key, box, els, get, put) { const c = { key, box, els, get, put, sig: null }; all.push(c); return c; }
  function check(name, key, get) {
    const e = h('input', { type: 'checkbox' }), box = h('label', { className: 'pn-line' }, h('span', {}, name), e);
    e.addEventListener('change', () => set(key, e.checked ? 1 : 0));
    control(key, box, [e], get, (x) => { e.checked = !!x; });
    return box;
  }
  function pick(name, key, items, get) {
    const e = h('select', { ariaLabel: name }, ...items.map(([v, t]) => h('option', { value: String(v) }, t))), box = line(name, e);
    e.addEventListener('change', () => { const x = +e.value; e.blur(); set(key, x); });
    control(key, box, [e], get, (x) => { e.value = String(x); });
    return { box, e };
  }
  function place(name, key, get, len) {                       // a position with one bar less and one bar more
    const e = h('input', { type: 'text', inputMode: 'decimal', autocomplete: 'off', spellcheck: false, ariaLabel: name + (len ? ' (bars.beats.ticks)' : ', position (bar.beat.tick)') });
    let now = null;
    const go = (x) => { if (x === null || x === now || (len && x < 120)) { e.value = now === null ? '' : text(now, len); return; } now = x; e.value = text(x, len); set(key, x); };
    const step = (d) => { if (now === null) return; const b = beats[0] * beats[1], x = d > 0 ? (Math.floor(now / b) + 1) * b : (Math.ceil(now / b) - 1) * b; if (x >= 0) go(x); };
    const less = but('\u2212', () => step(-1), 'pn-step'), more = but('+', () => step(1), 'pn-step');
    less.setAttribute('aria-label', name + ': one bar less'); more.setAttribute('aria-label', name + ': one bar more');
    e.addEventListener('focus', () => e.select());
    e.addEventListener('change', () => go(pulses(e.value, len)));
    e.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') e.blur(); if (ev.key === 'Escape') { e.value = now === null ? '' : text(now, len); e.blur(); } });
    const box = line(name, less, e, more);
    const c = control(key, box, [e, less, more], get, (x) => { now = x; if (document.activeElement !== e) e.value = x === null ? '' : text(x, len); });
    c.signed = true;
    return box;
  }
  function paint(name, title, send, get, key, extra) {        // a colour: the button shows it, a window has the others
    const choose = (x) => { send(x); c.sig = null; c.put(x); };
    const b = but('', () => {
      const d = $('cl-menu'), x = but('Cancel', () => d.close()), own = h('input', { type: 'color', value: b.dataset.hex || '#ff3b30', ariaLabel: 'Another color' });
      if (d.open) return;
      own.addEventListener('change', () => { choose(parseInt(own.value.slice(1), 16)); d.close(); });
      const list = COLORS.map((k) => { const e = but('', () => { choose(parseInt(k, 16)); d.close(); }, 'pn-chip'); e.style.background = '#' + k; e.setAttribute('aria-label', 'Color #' + k); return e; });
      d.replaceChildren(h('p', { id: 'cl-menu-text' }, title()), h('div', { className: 'pn-chips' }, ...list), h('label', { className: 'pn-own' }, h('span', {}, 'Another color'), own), h('div', {}, ...(extra ? [but(extra[0], () => { extra[1](); c.sig = null; c.put(-1); d.close(); })] : []), x));
      d.showModal(); x.focus();
    }, 'pn-color', name);
    b.setAttribute('aria-label', name);
    const box = line(name, b);
    const c = control(key, box, [b], get, (x) => { const hex = x !== null && x >= 0 ? '#' + x.toString(16).padStart(6, '0') : ''; b.style.background = hex || 'none'; b.dataset.hex = hex; b.textContent = x === null ? '' : hex ? '' : extra ? 'As track' : 'None'; });
    return box;
  }
  const clip = (i) => () => (one && one.clip ? one.clip[i] : null), row = (i) => () => (one && one.row ? one.row[i] : null), arr = (i) => () => (one && one.arr ? one.arr[i] : null);
  const can = (bit) => () => !!(one && one.clip && one.clip[9] >> bit & 1);

  function build() {
    const p = $('cl-panel');
    parts.title = h('b', {}); parts.sub = h('small', {}); parts.why = h('p', { className: 'pn-why' });
    const up = but('\u25b2', () => step(-1), 'pn-step', 'The slot above'), down = but('\u25bc', () => step(1), 'pn-step', 'The slot below'), x = but('\u00d7', () => toggle(false), 'pn-step', 'Close');
    [up, down, x].forEach((b) => b.setAttribute('aria-label', b.title));
    parts.up = up; parts.down = down;
    parts.tabs = {};
    const tabs = h('div', { className: 'pn-tabs', role: 'group', ariaLabel: 'What the panel shows' }, ...[['clip', 'Clip'], ['row', 'Row'], ['track', 'Track']].map(([k, t]) => { const b = but(t, () => { tab = k; draw(); }); b.dataset.tab = k; parts.tabs[k] = b; return b; }));
    const act = pick('Follow action', F.act, ACTS, row(1)); parts.act = act.e;
    const bpm = h('input', { type: 'text', inputMode: 'decimal', autocomplete: 'off', placeholder: 'Global', ariaLabel: 'Tempo of the row, empty = global' });
    let was = null;
    bpm.addEventListener('focus', () => bpm.select()); bpm.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') bpm.blur(); });
    bpm.addEventListener('change', () => { const t = bpm.value.trim(), v = t ? parseFloat(t.replace(',', '.')) : 0; if (!(v >= 0) || (t && !v)) { bpm.value = was ? was.toFixed(2) : ''; return; } const n = v ? Math.max(30, Math.min(300, Math.round(v * 50) / 50)) : 0; was = n; bpm.value = n ? n.toFixed(2) : ''; set(F.tempo, Math.round(n * 50)); });
    const tempo = line('Tempo', bpm); control(F.tempo, tempo, [bpm], row(3), (v) => { was = v; if (document.activeElement !== bpm) bpm.value = v ? v.toFixed(2) : ''; });
    const take = but('Take', () => { set(F.snap, 0); }, '', 'Keep all automation parameters as they are now, they come back when the row is launched'), drop = but('Clear', () => set(F.noSnap, 0));
    const snap = line('Snapshot', take, drop); control(F.noSnap, snap, [take], row(4), (v) => { take.textContent = v ? 'Take again' : 'Take'; drop.disabled = !v; });
    parts.apply = but('Color for all clips', () => set(F.apply, 0), '', 'Every clip of the row gets the color of the row');
    parts.sign = h('output', {});
    const menu = (what) => () => C.act(what, at.c, at.r);
    const sure = (t, more, f, key) => () => C.sure(t(), more, f, () => set(key, 0));
    parts.flat = h('div', { className: 'pn-keys' }, but('Flatten', sure(() => 'Flatten the clip?', 'All edits and regions become one new audio file. Undo is on the MPC.', 'Flatten', F.flat)), but('Flatten Elastique', sure(() => 'Flatten the clip with Elastique?', 'All edits and regions become one new audio file. Undo is on the MPC.', 'Flatten', F.flatE)));
    parts.clip = h('section', {},
      place('Start', F.from, clip(0)), place('End', F.to, clip(1)), check('Loop', F.loop, clip(4)), place('Loop start', F.lFrom, clip(2)), place('Loop end', F.lTo, clip(3)),
      pick('Launch', F.mode, [[1, 'Toggle'], [0, 'Trigger']], clip(6)).box, pick('Quantize', F.q, QUANT.map((t, i) => [i, t]), clip(7)).box, check('Legato', F.legato, clip(5)),
      paint('Color', () => 'Color of the clip', (c) => set(F.color, c), clip(8), F.color, ['As track', () => set(F.asTrack, 0)]),
      line('Time signature', parts.sign, but('Change...', menu('window'), '', 'Opens Clip Settings on the MPC')),
      h('div', { className: 'pn-keys' }, but('Rename...', menu('rename')), but('Copy', menu('copy')), but('Edit clip', () => set(F.edit, 0), '', 'Opens the Clip Editor on the MPC'), but('Grid View', () => set(F.grid, 0), '', 'Opens Grid View on the MPC'),
        but('To arrangement...', () => set(F.toArr, 0), 'wide', 'Opens Copy Clip To Arrangement on the MPC')), parts.flat, h('div', { className: 'pn-keys' }, but('Delete', menu('remove'), 'danger wide')));
    parts.paste = but('Paste', menu('paste'));
    parts.empty = h('section', {}, h('div', { className: 'pn-keys' }, but('Create clip', menu('create')), parts.paste));
    parts.row = h('section', {},
      paint('Color', () => 'Color of row ' + at.r, (c) => set(F.rColor, c), row(0), F.rColor), h('div', { className: 'pn-keys' }, parts.apply), tempo, act.box, place('Action time', F.time, () => (one && one.row && one.row[1] ? one.row[2] : null), true),
      h('div', { className: 'pn-keys' }, but('For all rows', () => C.sure('This follow action for all rows?', 'The ones the other rows have now are replaced.', 'All rows', () => set(F.all, 0))), but('Clear all', () => C.sure('Clear all follow actions?', 'No row has one then.', 'Clear', () => set(F.none, 0)))), snap,
      h('h3', {}, 'Edit'), h('div', { className: 'pn-keys' }, but('Insert row', menu('insert')), but('Insert 8 rows', menu('insert8')), but('Insert & capture', menu('capture'), 'wide', 'A new row with the clips that play now'),
        but('Copy row', menu('copyRow')), parts.pasteRow = but('Paste', menu('pasteRow')), but('Clear', menu('clearRow'), 'danger'), but('Delete', menu('removeRow'), 'danger')));
    parts.track = h('section', {}, h('div', { className: 'pn-keys' }, but('Stop the clips', menu('stop'), 'wide'), but('Launch its arrangement', menu('arrange'), 'wide'), but('Rename...', menu('renameTrack'), 'wide')),
      h('h3', {}, 'Open on the MPC'), h('div', { className: 'pn-keys' }, but('Track settings', menu('trackSettings')), but('Insert effects', menu('inserts'))), h('div', { className: 'pn-keys' }, but('Delete track...', menu('removeTrack'), 'danger wide')));
    parts.arr = h('section', {}, check('Loop', F.aLoop, arr(0)), place('Loop start', F.aFrom, arr(1)), place('Loop end', F.aTo, arr(2)), h('h3', {}, 'Record'),
      check('Punch', F.punch, () => { const x = arr(3)(); return x < 0 ? null : x; }), place('Punch in', F.pIn, () => (arr(3)() < 0 ? null : arr(4)())), place('Punch out', F.pOut, () => (arr(3)() < 0 ? null : arr(5)())),
      h('h3', {}, 'Edit'), h('div', { className: 'pn-keys' }, but('Copy', menu('copyRow')), but('Clear', menu('clearRow'), 'danger')));
    for (const [k, bit] of [[F.mode, 0], [F.q, 1], [F.color, 2], [F.legato, 3], [F.loop, 4]]) all.find((c) => c.key === k).can = can(bit);
    p.append(h('div', { className: 'pn-head' }, h('div', {}, parts.title, parts.sub), up, down, x), tabs, parts.why, h('div', { className: 'pn-body' }, parts.clip, parts.empty, parts.row, parts.arr, parts.track));
  }

  // ---------------------------------------------------------------- what the MPC says
  const write = (e, t) => { if (e.textContent !== t) e.textContent = t; }, hide = (e, x) => { if (e.hidden !== x) e.hidden = x; };
  const now3 = () => (at.c === null || (!at.r && tab === 'clip') ? 'row' : tab);      // the tab that can be shown for this slot
  function draw() {
    if (!open || !C) return;
    const s = C.slot(at.c, at.r), now = performance.now(), n = one && (one.clip ? one.clip.slice(10, 12) : one.arr && one.arr.slice(6, 8));
    if (n) beats = n; else if (one && one.row) beats = [4, 960];
    const k = now3(), side = k === 'track';
    write(parts.title, side ? s.track : k === 'clip' ? s.name || (s.there ? 'Clip' : 'Empty slot') : at.r ? 'Row ' + at.r : 'Arrangement');
    write(parts.sub, side ? 'Track ' + s.number : k === 'clip' ? `${s.track}, row ${at.r}` : at.r && one && one.row ? one.row[5] : '');
    hide(parts.clip, k !== 'clip' || !s.there); hide(parts.empty, k !== 'clip' || s.there); hide(parts.row, k !== 'row' || !at.r); hide(parts.arr, k !== 'row' || !!at.r); hide(parts.track, !side);
    for (const [n, b] of Object.entries(parts.tabs)) {
      const on = String(n === k), off = n === 'clip' ? at.c === null || !at.r : n === 'track' && at.c === null;
      if (b.getAttribute('aria-pressed') !== on) { b.setAttribute('aria-pressed', on); b.classList.toggle('on', n === k); }
      if (b.disabled !== off) b.disabled = off;
    }
    write(parts.tabs.row, at.r ? 'Row' : 'Arrange');
    C.here(at.c, at.r, k);
    hide(parts.flat, !(one && one.clip && one.clip[12]));
    if (parts.paste.disabled !== !s.copied) parts.paste.disabled = !s.copied;
    if (parts.paste.title !== s.copied) parts.paste.title = s.copied;
    const noRow = s.copiedRow === null || s.copiedRow === at.r; if (parts.pasteRow.disabled !== noRow) parts.pasteRow.disabled = noRow;
    write(parts.pasteRow, s.copiedRow === null ? 'Paste' : s.copiedRow ? 'Paste row ' + s.copiedRow : 'Paste arrange');
    for (const [b, d, t, w] of side ? [[parts.up, -1, '\u25c0', 'The track to the left'], [parts.down, 1, '\u25b6', 'The track to the right']] : [[parts.up, -1, '\u25b2', 'The slot above'], [parts.down, 1, '\u25bc', 'The slot below']]) {
      const off = side ? C.beside(at.c, d) === null : at.r + d < 0 || at.r + d >= s.rows;
      if (b.disabled !== off) b.disabled = off;
      if (b.title !== w) { b.title = w; b.setAttribute('aria-label', w); b.textContent = t; }
    }
    const noColor = !(one && one.row && one.row[0] >= 0); if (parts.apply.disabled !== noColor) parts.apply.disabled = noColor;
    if (parts.act.length !== ACTS.length + Math.max(0, s.rows - 1)) {       // "Go to row" for each there is
      while (parts.act.length > ACTS.length) parts.act.remove(ACTS.length);
      for (let i = 1; i < s.rows; i++) parts.act.append(h('option', { value: String(GOTO + i) }, 'Go to row ' + i));
      all.find((c) => c.key === F.act).sig = null;
    }
    write(parts.sign, one && one.clip ? beats[0] + '/' + 3840 / beats[1] : '\u2013');
    for (const c of all) {
      if (now < until[c.key] || (c.key === F.color && now < until[F.asTrack]) || document.activeElement === c.els[0] && c.els[0].tagName === 'SELECT') continue;
      const x = c.get(), v = x === undefined ? null : x, off = v === null || !!(c.can && !c.can()), sig = v + '|' + off + (c.signed ? beats.join() : '');
      if (sig === c.sig) continue;
      c.sig = sig; c.put(v);
      for (const e of c.els) e.disabled = off;
    }
    const some = one && (one.clip || one.row || one.arr);
    if (some) asked = now;
    write(parts.why, some || side || now - asked < 3000 ? '' : 'These values need the library (Live Library) on the MPC, in the version of this page: run OXI E16 Setup again. More in the log.');
  }
  function take(mix) {
    const o = mix && mix.one;
    one = o && o.r === at.r && (o.c > 127 ? at.c === null : o.c === at.c) ? o : null;
    if (one) told = at.c + ':' + at.r;
    if (one || told !== at.c + ':' + at.r || performance.now() - asked > 3000) draw();      // between two answers of another page the old values stay
  }
  function show(c, r, t) {                                    // c = null: the row alone; t = the tab, else it stays
    if (t && t !== tab) { tab = t; if (at.c === c && at.r === r) draw(); }
    if (at.c === c && at.r === r) return;
    if (document.activeElement && $('cl-panel').contains(document.activeElement)) document.activeElement.blur();   // what was typed belongs to the old slot
    at = { c, r }; one = null; asked = performance.now();
    for (const k of Object.keys(until)) delete until[k];
    look(); draw();
  }
  function step(d) {
    if (now3() === 'track') { const c = C.beside(at.c, d); if (c !== null) { show(c, at.r); C.reveal(c, at.r, true); } return; }
    const r = at.r + d; if (r >= 0 && r < C.slot(at.c, at.r).rows) { show(at.c, r); C.reveal(at.c, r); }
  }
  function toggle(x) {
    open = x === undefined ? !open : x; asked = performance.now();
    try { localStorage.setItem('webmixer-panel', open ? '1' : '0'); } catch (e) { /* private mode */ }
    mark(); look(); draw(); C.moved(); if (!open) C.here(-1, 0);
  }
  function mark() { $('mixer').classList.toggle('paneled', open); $('cl-info').classList.toggle('on', open); $('cl-info').setAttribute('aria-pressed', String(open)); }
  function start(clips) {
    C = clips; h = clips.h;
    let s = null; try { s = localStorage.getItem('webmixer-panel'); } catch (e) { /* private mode */ }
    open = s === null ? window.innerWidth >= 1000 : s === '1';
    build(); mark(); $('cl-info').addEventListener('click', () => toggle());
  }
  window.Panel = { start, show, track: (c) => show(c, at.r, 'track'), take, look, isOpen: () => open };
})();
