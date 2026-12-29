// app.js -- the editor page. Rules and simulation live in core.js; this file only draws and edits.
(function () {
  'use strict';
  const C = window.Core, Live = window.Live, Mixer = window.Mixer, QL = window.QLay, $ = (id) => document.getElementById(id), KEY = 'oxie16-mapping', QKEY = 'oxie16-qlinks';
  const MIX = '\u0001';                                      // "the selected encoders differ"

  // ---------------------------------------------------------------- state
  let map = load(), qmap = loadQ();                          // the mapping and the Q-Link layouts: two files, one history
  const sim = C.createSim(); sim.signal = false;               // the meters only move when asked for
  const ui = { pos: map.pages[0] ? map.pages[0].e16page : 13, sel: new Set([0]), multi: false, play: false, live: false, order: false, qedit: null, qsel: 0, picker: false, tab: 'enc', dir: 'up',
    fill: { type: 'track', start: 1, param: 'volume' }, offset: 4 };
  const undo = [], redo = [];
  let editKey = null;

  function load() {
    try { const s = localStorage.getItem(KEY); if (s) return C.normalize(JSON.parse(s)); } catch (e) { console.warn('saved mapping not loaded:', e.message); }
    return C.defaultMap();
  }
  function loadQ() {
    try { const s = localStorage.getItem(QKEY); if (s) return QL.normalize(JSON.parse(s)); } catch (e) { console.warn('saved Q-Link layouts not loaded:', e.message); }
    return QL.empty();
  }
  const state = () => JSON.stringify([map, qmap]);
  function save() { try { localStorage.setItem(KEY, JSON.stringify(map)); localStorage.setItem(QKEY, JSON.stringify(qmap)); } catch (e) { /* private mode: export still works */ } }
  const pageAt = (n) => map.pages.find((p) => p.e16page === n) || null;
  const cur = () => pageAt(ui.pos);
  const shown = () => cur() || C.defaultPage(ui.pos);        // a page the mapping leaves out is the default one

  // every change goes through edit(): one undo step, typing in one field counts as one
  function edit(fn, key) {
    if (!key || key !== editKey) { undo.push(state()); if (undo.length > 200) undo.shift(); }
    editKey = key || null;
    redo.length = 0;
    fn();
    save();
    if (key) { renderPages(); renderKnobs(); renderProblems(); renderTop(); } else render();
  }
  function travel(from, to) {
    if (!from.length) return;
    to.push(state()); [map, qmap] = JSON.parse(from.pop()); editKey = null; save(); render();
  }

  // ---------------------------------------------------------------- DOM helpers (text never goes through innerHTML)
  function h(tag, props, ...kids) {
    const e = document.createElement(tag);
    for (const [k, v] of Object.entries(props || {})) {
      if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
      else if (k in e && k !== 'list') e[k] = v; else e.setAttribute(k, v);
    }
    e.append(...kids.flat(Infinity).filter((x) => x != null && x !== false));
    return e;
  }
  const btn = (text, onclick, props) => h('button', Object.assign({ type: 'button', onclick }, props), text);
  const field = (name, ...inputs) => h('div', { className: 'f', role: 'group', ariaLabel: name }, h('span', {}, name), h('div', { className: 'in' }, inputs));
  const group = (name, ...kids) => h('fieldset', {}, h('legend', {}, name), h('div', {}, kids));
  function select(name, options, value, onpick) {
    const e = h('select', { ariaLabel: name, onchange: () => onpick(e.value) });
    if (value === MIX) e.append(h('option', { value: MIX, disabled: true, selected: true }, 'mixed'));
    for (const [v, t] of options) e.append(h('option', { value: v }, t));
    e.value = value;
    return e;
  }
  function text(name, value, oninput, props) {
    return h('input', Object.assign({ type: 'text', ariaLabel: name, value: value === MIX ? '' : value, placeholder: value === MIX ? 'mixed' : '',
      oninput: (ev) => oninput(ev.target.value), onchange: () => { editKey = null; } }, props));
  }
  function number(name, value, min, max, onset) {
    return h('input', { type: 'number', ariaLabel: name, min, max, value: value === MIX ? '' : value, placeholder: value === MIX ? 'mixed' : '',
      onchange: (ev) => { const n = parseInt(ev.target.value, 10); if (Number.isInteger(n)) onset(Math.max(min, Math.min(max, n))); else render(); } });
  }
  function channel(name, type, value, onset) {               // outputs are picked as pairs
    if (type === 'output') return select(name, Array.from({ length: C.TYPES.output.max }, (_, i) => [String(i + 1), C.channelText({ type, index: i + 1 })]), value === MIX ? MIX : String(value), (v) => onset(+v));
    return number(name, value, 1, type === MIX ? 4 : C.TYPES[type].max, onset);
  }
  let toastTimer;
  function toast(msg) {
    clearTimeout(toastTimer);
    if ($('toast')) $('toast').remove();
    document.body.append(h('div', { id: 'toast', role: 'status' }, msg));
    toastTimer = setTimeout(() => $('toast') && $('toast').remove(), 4500);
  }

  // ---------------------------------------------------------------- header
  const file = h('input', { type: 'file', accept: '.json,application/json', hidden: true, onchange: async () => {
    const f = file.files[0]; file.value = '';
    if (!f) return;
    try {
      const j = JSON.parse(await f.text());
      if (j && j.format === 'oxie16-qlayout') { const q = QL.normalize(j); edit(() => { qmap = q; ui.qedit = null; }); toast('Q-Link layouts loaded. Undo brings the previous ones back.'); return; }
      const m = C.normalize(j);
      edit(() => { map = m; ui.pos = m.pages[0] ? m.pages[0].e16page : 13; ui.sel = new Set([0]); });
      toast('Mapping loaded. Undo brings the previous one back.');
    } catch (e) { toast(e instanceof SyntaxError ? 'The file is not valid JSON.' : 'Not loaded: ' + e.message); }
  } });
  function download(name) {
    const q = ui.order; if (q) name = 'qlinks.json';
    const a = h('a', { href: URL.createObjectURL(new Blob([JSON.stringify(q ? qmap : map, null, 2) + '\n'], { type: 'application/json' })), download: name || (map.meta.name.replace(/[^\wäöüÄÖÜß-]+/g, '-') || 'mapping') + '.json' });
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1000);
  }
  // the two files on the MPC: synced = what editor and MPC had in common last
  const FILES = {
    mapping: { key: 'oxie16-synced', get: () => map, set: (m) => { map = m; }, read: (j) => C.normalize(j), text: () => JSON.stringify(map, null, 1) + '\n', saved: () => localStorage.getItem(KEY) },
    qlinks: { key: 'oxie16-synced-q', get: () => qmap, set: (q) => { qmap = q; ui.qedit = null; }, read: (j) => QL.normalize(j), text: () => JSON.stringify(qmap) + '\n', saved: () => qmap.pages.length },
  };
  const kinds = Object.keys(FILES), plain = (k) => JSON.stringify(FILES[k].get()), NONE = JSON.stringify(QL.empty());
  const synced = {};
  for (const k of kinds) { synced[k] = { etag: '', json: k === 'qlinks' ? NONE : '' }; try { synced[k] = JSON.parse(localStorage.getItem(FILES[k].key)) || synced[k]; } catch (e) { /* never synced */ } }
  const isSynced = (k) => (k ? synced[k].json === plain(k) : kinds.every(isSynced));
  function setSynced(k, etag, json) { synced[k] = { etag, json }; try { localStorage.setItem(FILES[k].key, JSON.stringify(synced[k])); } catch (e) { /* private mode */ } }
  const noMpc = (e) => toast(e instanceof TypeError ? 'The MPC does not answer. Is it on and in the same network?' : 'MPC: ' + e.message);
  async function fromMpc(asked) {
    try {
      const got = {}; let kept = false, none = 0;
      for (const k of kinds) {
        const r = await Live.load(k), F = FILES[k];
        if (r.text === null) { none++; if (k === 'qlinks' && asked && qmap.pages.length && isSynced(k)) got[k] = { etag: '', v: QL.empty() }; continue; }
        const v = F.read(JSON.parse(r.text));
        if (JSON.stringify(v) === plain(k)) setSynced(k, r.etag, plain(k));
        else if (!asked && !isSynced(k) && F.saved()) kept = true;
        else got[k] = { etag: r.etag, v };
      }
      if (Object.keys(got).length) {
        const pos = ui.pos, live = ui.live || ui.order;
        edit(() => { for (const k in got) FILES[k].set(got[k].v); if (got.mapping) { ui.pos = live || pageAt(pos) ? pos : map.pages[0] ? map.pages[0].e16page : 13; ui.sel = new Set([0]); } });
        for (const k in got) setSynced(k, got[k].etag, plain(k));
      }
      renderTop();
      if (kept) toast('This browser has changes that are not on the MPC. "Load from MPC" shows what is in use there.');
      else if (asked) toast(Object.keys(got).length ? 'Loaded from the MPC. Undo brings the previous state back.' : none === kinds.length ? 'There is no mapping on the MPC yet.' : 'This is what the MPC uses already.');
    } catch (e) { if (asked) noMpc(e); }
  }
  async function toMpc() {
    try {
      for (const k of kinds) {
        if (isSynced(k)) continue;
        const F = FILES[k], json = plain(k), text = F.text();
        let etag = await Live.store(k, text, synced[k].etag);
        if (etag === null) {                                 // somebody else saved there, or this browser never did
          const r = await Live.load(k);
          const same = r.text !== null && JSON.stringify(F.read(JSON.parse(r.text))) === json;
          if (!same && r.text !== null && !confirm(`There ${k === 'mapping' ? 'is a different mapping' : 'are different Q-Link layouts'} on the MPC, not saved from here. Replace?\n\nThe old file is kept as ${k}.json.bak.`)) { renderTop(); return; }
          etag = await Live.store(k, text, r.etag);
          if (etag === null) throw new Error('the file there is being changed right now, try again');
        }
        setSynced(k, etag, json);
      }
      renderTop();
      toast('Saved. The MPC uses it within two seconds.');
    } catch (e) { renderTop(); noMpc(e); }
  }
  function renderTop() {
    const errors = C.validate(map).some((e) => e.level === 'error');
    const act = document.activeElement;
    if (act && $('top').contains(act) && act.type === 'text') {     // keep the field that is being typed in
      $('undo').disabled = !undo.length; $('redo').disabled = !redo.length; $('export').disabled = errors;
      if (Live.where() !== null) { const s = isSynced(); $('export').textContent = s ? 'Saved on the MPC' : 'Save to MPC'; $('export').className = s ? '' : 'on'; }
      return;
    }
    $('top').replaceChildren(h('h1', {}, 'OXIE16 Editor'),
      text('Mapping name', map.meta.name, (v) => edit(() => { map.meta.name = v; }, 'name'), { maxLength: 80 }),
      location.protocol === 'file:' ? '' : btn('Clips', () => { location.hash = 'clips'; }, { title: 'The clip matrix of the MPC, alone or with the mixer below' }),
      location.protocol === 'file:' ? '' : btn('Mixer', () => { location.hash = 'mixer'; }, { title: 'All channels of the MPC: faders, meters, pan and sends' }),
      location.protocol === 'file:' ? '' : btn('Log', () => { window.open((Live.where() ? Live.where() + '/oxie16/' : '') + 'log.html', 'oxie16-log'); }, { title: 'Versions and messages of OXIE16 on the MPC' }),
      btn('Undo', () => travel(undo, redo), { id: 'undo', disabled: !undo.length }), btn('Redo', () => travel(redo, undo), { id: 'redo', disabled: !redo.length }),
      h('span', { className: 'sp' }), file, btn('Open', () => file.click()),
      btn('Save', () => download(), { title: 'Save the mapping as a JSON file on this computer' }),
      ...(Live.where() === null ? [] : [btn('Load from MPC', () => fromMpc(true), { title: 'Replaces what is in the editor, Undo brings it back' }),
        btn(isSynced() ? 'Saved on the MPC' : 'Save to MPC', toMpc, { id: 'export', className: isSynced() ? '' : 'on', disabled: errors, title: errors ? 'Fix the errors below the preview first' : 'Takes effect on the MPC within two seconds' })]),
      ...(Live.where() !== null ? [] : [btn('Save for MPC', () => download('mapping.json'), { id: 'export', disabled: errors, title: errors ? 'Fix the errors below the preview first' : 'Saves mapping.json, in the Q-Links view qlinks.json. Copy it to MPC Documents/Devices/OXIE16 on the MPC, it takes effect within two seconds' })]));
  }

  // ---------------------------------------------------------------- page picker: same places as on the E16
  function openPage(n) {
    if (ui.live || ui.order) { ui.picker = false; if (Live.status === 'on') Live.act('g', n); renderKnobs(); return; }   // the E16 opens it and the picture follows
    ui.pos = n; ui.picker = false; editKey = null; C.enterPage(sim, shown()); if (!pageAt(n) && ui.tab === 'enc') ui.tab = 'page'; render(); }
  function renderPages() {
    $('pages').replaceChildren(h('h2', {}, 'Pages'), h('div', { className: 'picker' }, C.BUILTIN.map((name, i) => {
      const p = pageAt(i + 1), on = ui.pos === i + 1;
      return btn('', () => openPage(i + 1), { className: (p ? '' : 'free') + (on ? ' on' : ''), ariaPressed: String(on), title: p ? p.title : `${name}: default page`,
        ariaLabel: `Page ${i + 1}, ${p ? p.title : name + ', default page'}` });
    })), h('p', { className: 'mut' }, 'Same places as in the page picker on the E16. Dashed pages are not in your mapping, they stay the default ones.'));
    [...$('pages').querySelectorAll('.picker button')].forEach((b, i) => { const p = pageAt(i + 1); b.append(p ? p.short || p.title : C.BUILTIN[i], h('small', {}, String(i + 1))); });
  }

  // ---------------------------------------------------------------- the device
  const knobs = [];
  const SVG = 'http://www.w3.org/2000/svg';
  const svg = (tag, a) => { const e = document.createElementNS(SVG, tag); for (const k in a) e.setAttribute(k, a[k]); return e; };
  function buildKnobs() {
    const grid = $('knobs');
    grid.append(btn('all', () => pick([...Array(16).keys()]), { className: 'pick', title: 'Select all encoders', ariaLabel: 'Select all encoders' }));
    for (let c = 0; c < 4; c++) grid.append(btn('▾', () => pick([0, 1, 2, 3].map((r) => r * 4 + c)), { className: 'pick', title: 'Select column', ariaLabel: `Select column ${c + 1}` }));
    for (let r = 3; r >= 0; r--) {
      grid.append(btn('▸', () => pick([0, 1, 2, 3].map((c) => r * 4 + c)), { className: 'pick', title: 'Select row', ariaLabel: `Select row ${4 - r} from the top` }));
      for (let c = 0; c < 4; c++) grid.append(buildKnob(r * 4 + c));
    }
  }
  function buildKnob(e16) {
    const s = svg('svg', { viewBox: '0 0 100 100', 'aria-hidden': 'true' }), leds = [];
    s.append(svg('circle', { class: 'cap', cx: 50, cy: 50, r: 33, fill: '#2b2f33' }));
    for (let i = 0; i < 16; i++) {                            // LED 1 left of the bottom seam, clockwise
      const a = (180 + (i + 0.5) * 22.5) * Math.PI / 180, l = svg('circle', { cx: 50 + 42 * Math.sin(a), cy: 50 - 42 * Math.cos(a), r: 4.2 });
      leds.push(l); s.append(l);
    }
    const info = h('span', {}), el = h('button', { type: 'button', className: 'knob' }, s, info), k = { el, leds, info, last: '' };
    knobs[e16] = k;
    let d = null;                                             // the running press: { y, moved, held, timer }
    const stop = () => { if (d) clearTimeout(d.timer); d = null; el.classList.remove('down'); };
    let g = null, dragged = false;                            // Q-Links view: { x, y, view, to, box } while a parameter is moved
    const drop = () => { if (g && g.box) g.box.remove(); knobs.forEach((x) => x.el.classList.remove('drop', 'away')); g = null; };
    el.addEventListener('pointerdown', (ev) => {
      dragged = false;
      if (ui.order && !ui.picker && !ev.button) { el.setPointerCapture(ev.pointerId); g = { x: ev.clientX, y: ev.clientY, view: view(), to: null, box: null }; return; }
      if (!(ui.play || ui.live) || ui.picker || ev.button) return;
      el.setPointerCapture(ev.pointerId); el.classList.add('down');
      d = { y: ev.clientY, moved: false, held: false, timer: setTimeout(() => { if (d && !d.moved) { d.held = true; action(e16, 'hold'); } }, 500) };
    });
    el.addEventListener('pointermove', (ev) => {
      if (g) {
        if (!g.box) {
          if (Math.hypot(ev.clientX - g.x, ev.clientY - g.y) < 8) return;
          g.box = h('div', { id: 'ghost' }, placeName(g.view, e16)); document.body.append(g.box); el.classList.add('away');
        }
        g.box.style.left = ev.clientX + 'px'; g.box.style.top = ev.clientY - 14 + 'px';
        const over = document.elementFromPoint(ev.clientX, ev.clientY), to = knobs.findIndex((x) => over && x.el.contains(over));
        if (to !== g.to) { g.to = to; knobs.forEach((x, i) => x.el.classList.toggle('drop', i === to && to !== e16)); }
        return;
      }
      if (!d) return;
      const n = Math.trunc((d.y - ev.clientY) / 6);
      if (n) { d.moved = true; d.y -= n * 6; turn(e16, n, ev.shiftKey); }
    });
    el.addEventListener('pointerup', () => { if (g) { const x = g; drop(); if (x.box) { dragged = true; if (x.to >= 0 && x.to !== e16) swapPlaces(x.view, e16, x.to); } return; } const x = d; stop(); if (x && !x.moved && !x.held) action(e16, 'press'); });
    el.addEventListener('pointercancel', () => { drop(); stop(); });
    el.addEventListener('click', (ev) => {
      if (ui.picker) { openPage((3 - (e16 >> 2)) * 4 + (e16 & 3) + 1); return; }
      if (ui.order) { if (!dragged) { ui.qsel = e16; editKey = null; render(); } dragged = false; return; }
      if (!ui.play && !ui.live) pick([e16], ev.ctrlKey || ev.metaKey || ev.shiftKey || ui.multi);
      else if (ev.detail === 0) action(e16, ev.shiftKey ? 'hold' : 'press');            // keyboard: Enter / Shift+Enter
    });
    el.addEventListener('wheel', (ev) => {
      if (!(ui.play || ui.live || ui.order) || ui.picker) return;
      ev.preventDefault();
      const dy = ev.deltaY || ev.deltaX; if (dy) turn(e16, -Math.sign(dy) * Math.max(1, Math.round(Math.abs(dy) / 100)), ev.shiftKey);
    }, { passive: false });
    el.addEventListener('keydown', (ev) => {
      const v = { ArrowUp: 1, ArrowRight: 1, ArrowDown: -1, ArrowLeft: -1 }[ev.key];
      if (ui.order && v && ev.altKey) {                       // the keyboard's way to move a parameter
        ev.preventDefault();
        const to = e16 + { ArrowUp: 4, ArrowDown: -4, ArrowLeft: -1, ArrowRight: 1 }[ev.key];
        if (to >= 0 && to < 16 && (Math.abs(to - e16) === 4 || to >> 2 === e16 >> 2)) { swapPlaces(view(), e16, to); knobs[to].el.focus(); }
        return;
      }
      if ((ui.play || ui.live || ui.order) && v) { ev.preventDefault(); turn(e16, v, ev.shiftKey); }
    });
    return el;
  }
  function turn(e16, n, fine) {
    if (ui.order) {                                          // the E16 turns it where it shows it right now
      const v = view(), at = v.live && Live.data.cells ? Live.data.cells.findIndex((c) => c.k === 'q' && c.q === v.pl[e16].src + 1) : -1;
      if (at >= 0) Live.turn(at, n, fine); else if (v.live) toast('To turn it from here, open a page on the E16 that shows this Q-Link.');
      return;
    }
    if (ui.live) { Live.turn(e16, n, fine); return; } const p = shown(); if (p) C.turn(map, p, sim, e16, n, fine); }
  function action(e16, which) {
    if (ui.live) { Live.act(which === 'press' ? 'p' : 'h', e16); return; }
    const p = shown();
    const r = C.act(map, p, sim, e16, which);
    if (r.goto) { const t = map.pages.find((x) => x.id === r.goto); if (t) openPage(t.e16page); }
  }
  function pick(list, add) {
    if (ui.live || ui.order) return;
    if (ui.play) { ui.play = false; }
    if (add) list.forEach((e) => (ui.sel.has(e) && ui.sel.size > 1 ? ui.sel.delete(e) : ui.sel.add(e)));
    else ui.sel = new Set(list);
    if (cur()) ui.tab = 'enc';
    editKey = null;
    render();
  }
  const PSHORT = { volume: 'VOL', pan: 'PAN', send1: 'SND 1', send2: 'SND 2', send3: 'SND 3', send4: 'SND 4', activeSend: 'SND ⟳', none: '–' };
  function renderKnobs() {
    const p = cur(), v = ui.order && view();
    $('device').classList.toggle('play', ui.play || ui.live);
    $('device').classList.toggle('order', ui.order);
    knobs.forEach((k, e16) => {
      k.el.classList.toggle('hid', !!v && v.pl[e16].hidden);
      k.el.classList.toggle('key', !!v && !!v.L && QL.isAnchor(v.L, v.pl[e16].src));
      if (v) {
        k.el.classList.toggle('sel', ui.qsel === e16); k.el.setAttribute('aria-pressed', String(ui.qsel === e16));
        k.el.setAttribute('aria-label', `Encoder ${e16 + 1}: ${placeName(v, e16)}${v.pl[e16].hidden ? ', hidden' : ''}`);
        k.info.replaceChildren(h('b', {}, placeCell(v, e16).text.trim() || '–'), 'Q' + (v.pl[e16].src + 1));
        return;
      }
      const slot = p && C.slotAt(p, e16), r = slot && C.resolve(map, p, slot), on = !ui.play && !ui.live && ui.sel.has(e16) && !!p;
      k.el.classList.toggle('sel', on);
      k.el.setAttribute('aria-pressed', String(on));
      k.el.setAttribute('aria-label', `Encoder ${e16 + 1}: ${r ? `${C.TYPES[r.source.type].name} ${C.channelText(r.source)}${r.source.type === 'qlink' ? '' : ', ' + C.PARAMS[r.param]}` : 'not assigned'}`);
      if (ui.live) k.info.replaceChildren(h('b', {}, k.live = Live.cell(e16).info)); else k.info.replaceChildren(...(!r ? [] : r.source.type === 'qlink' ? [h('b', {}, 'Q' + r.source.index), 'Q-LINK'] : [h('b', {}, C.abbrOf(map)[r.source.type] + C.channelNo(r.source)), PSHORT[r.param]]));
    });
    $('bar').replaceChildren(
      h('div', { className: 'seg', role: 'group', ariaLabel: 'Mode' }, btn('Edit', () => mode('edit'), { className: ui.play || ui.live || ui.order ? '' : 'on', ariaPressed: String(!ui.play && !ui.live && !ui.order) }),
        btn('Try out', () => mode('play'), { className: ui.play ? 'on' : '', ariaPressed: String(ui.play) }),
        btn('Live', () => mode('live'), { className: ui.live ? 'on' : '', ariaPressed: String(ui.live), title: 'What the E16 on the MPC shows right now' }),
        btn('Q-Links', () => mode('order'), { className: ui.order ? 'on' : '', ariaPressed: String(ui.order), title: 'Arrange the Q-Links of each MPC screen' })),
      ...(ui.play || ui.live || ui.order ? [] : [btn('Select several', () => { ui.multi = !ui.multi; renderKnobs(); }, { className: ui.multi ? 'on' : '', ariaPressed: String(ui.multi) })]));
    $('shift').classList.toggle('on', ui.picker);
    $('shift').setAttribute('aria-pressed', String(ui.picker));
    $('hint').textContent = ui.order && !ui.picker ? orderHint() : ui.live && !ui.picker ? liveHint() : ui.picker ? 'Shift is on: click an encoder to open the page at its place, or Shift again to cancel.'
      : !p ? 'This is the default page, it is not in your mapping. You can make it yours or replace it in the settings.'
        : ui.play ? 'Scroll or drag up/down to turn, click to press, keep pressed for half a second to hold. The Shift key turns finely.'
          : 'Click selects an encoder, Ctrl+click several, the arrows whole rows and columns.';
  }

  // ---------------------------------------------------------------- live picture: OLED and rings
  const oled = $('oled').getContext('2d');
  const PX = 4;                                               // canvas pixels per OLED pixel; CSS sets the size on the page
  let oledLast = '';
  const glyph = (c) => E16_FONT[c.charCodeAt(0) - 32] || [];
  const width = (s) => { let w = 0; for (const c of s) { const n = glyph(c).length; if (n) w += (w ? 1 : 0) + n; } return w; };
  function print(x, y, s, invert) {
    oled.fillStyle = invert ? '#000' : '#f4f8ff';
    let any = false;
    for (const c of s) {
      const g = glyph(c); if (!g.length) continue;
      if (any) x++;
      any = true;
      g.forEach((bits, i) => { for (let b = 0; b < 8; b++) if (bits >> b & 1) oled.fillRect((x + i) * PX, (y + b) * PX, PX, PX); });
      x += g.length;
    }
  }
  const center = (x0, w, s) => x0 + Math.trunc((w - width(s)) / 2);
  function drawOled(title, cells, current, align) {           // screen.c: inverted title bar, 4x4 labels from the top left
    const key = JSON.stringify([title, cells, current, align]);
    if (key === oledLast) return;
    oledLast = key;
    oled.fillStyle = '#000'; oled.fillRect(0, 0, 128 * PX, 64 * PX);
    oled.fillStyle = '#f4f8ff'; oled.fillRect(0, 0, 128 * PX, 10 * PX);
    print(align === 'center' ? center(0, 128, title) : align === 'right' ? 128 - width(title) : 0, 1, title, true);
    cells.forEach((s, i) => {
      const x = (i % 4) * 32, y = 16 + (i >> 2) * 12;
      if (i === current) { oled.fillStyle = '#f4f8ff'; oled.fillRect((x + 1) * PX, (y - 1) * PX, 30 * PX, 10 * PX); }
      while (s.length && width(s) > 31) s = s.slice(0, -1);
      print(center(x, 32, s), y, s, i === current);
    });
    $('oled').setAttribute('aria-label', 'E16 display: ' + title + '. ' + cells.map((s) => s.trim()).filter(Boolean).join(', '));
  }
  function paintOrder() {
    const v = view(), texts = Array(16).fill('');
    knobs.forEach((k, e16) => {
      const c = placeCell(v, e16), key = c.leds.join(';');
      texts[(3 - (e16 >> 2)) * 4 + (e16 & 3)] = c.text;
      if (key === k.last && k.painted) return;
      k.last = key; k.painted = true;
      k.leds.forEach((l, i) => { const x = c.leds[i]; l.setAttribute('fill', x[0] || x[1] || x[2] ? `rgb(${x.join()})` : '#25292c'); });
    });
    const s = v.pl[ui.qsel].src;
    drawOled(ui.picker ? 'PAGE' : v.any ? (QL.unscope(v.names[s]) + ' ' + (v.live ? v.vals[s] : '')).trim().slice(0, 24) || 'Q-LINK ' + (s + 1) : v.on ? 'NO Q-LINKS' : Live.title(),
      ui.picker ? C.BUILTIN.map((n, i) => { const q = pageAt(i + 1); return q ? q.short || q.title : n; }) : texts, ui.picker ? ui.pos - 1 : -1, 'left');
  }
  function paint() {
    if (ui.order) { paintOrder(); return; }
    const p = shown(), texts = Array(16).fill('');
    knobs.forEach((k, e16) => {
      const c = ui.live ? Live.cell(e16) : p ? C.cell(map, p, sim, e16) : { text: '', leds: null };
      if (ui.live && c.info !== k.live) k.info.replaceChildren(h('b', {}, k.live = c.info));
      texts[(3 - (e16 >> 2)) * 4 + (e16 & 3)] = c.text;
      const key = c.leds ? c.leds.join(';') : '';
      if (key !== k.last || !k.painted) {
        k.last = key; k.painted = true;
        k.leds.forEach((l, i) => { const v = c.leds && c.leds[i], lit = v && (v[0] || v[1] || v[2]); l.setAttribute('fill', lit ? `rgb(${v.join()})` : '#25292c'); });
      }
    });
    if (ui.live && !ui.picker) { drawOled(Live.title(), texts, -1, Live.align()); return; }
    const align = C.titleBar(map, p).align;
    for (const k of ['master', 'stems']) { const b = $('rec-' + k); if (b && b.checked !== sim.rec[k]) b.checked = sim.rec[k]; }
    const title = p ? C.title(map, p, sim) : C.BUILTIN[ui.pos - 1];
    if (ui.picker) drawOled(title, C.BUILTIN.map((n, i) => { const q = pageAt(i + 1); return q ? q.short || q.title : n; }), ui.pos - 1, align);
    else drawOled(title, texts, -1, align);
  }
  let clock = performance.now();
  function frame(now) {                                       // the E16 ticks every 20 ms
    if (Mixer.isOpen()) { clock = now; requestAnimationFrame(frame); return; }
    let n = Math.min(10, Math.floor((now - clock) / 20));
    if (now - clock > 1000) clock = now; else clock += n * 20;
    while (n-- > 0) C.step(sim);
    paint();
    requestAnimationFrame(frame);
  }

  function renderProject() {
    $('project').hidden = ui.live || ui.order;
    const out = h('output', {}, String(sim.counts.track));
    $('project').replaceChildren(h('label', {}, 'Tracks in the test project', h('input', { type: 'range', min: 0, max: 32, value: sim.counts.track, oninput: (ev) => { sim.counts.track = +ev.target.value; out.textContent = ev.target.value; } }), out),
      h('label', {}, h('input', { type: 'checkbox', checked: sim.signal, onchange: (ev) => { sim.signal = ev.target.checked; } }), 'Meter signal'),
      ...[['master', 'Record master'], ['stems', 'Record stems']].map(([k, t]) => h('label', {}, h('input', { type: 'checkbox', id: 'rec-' + k, checked: sim.rec[k], onchange: (ev) => { sim.rec[k] = ev.target.checked; } }), t)));
  }
  function renderProblems() {
    $('problems').replaceChildren(...C.validate(map).slice(0, 12).map((e) => btn(e.msg, () => {
      const p = map.pages.find((x) => x.id === e.page); if (!p) { ui.tab = 'map'; renderInspector(); return; }
      if (ui.live || ui.order) mode('edit');
      ui.play = false; openPage(p.e16page);
      if (e.e16 != null) pick([e.e16]); else { ui.tab = 'page'; render(); }
    }, { className: e.level })));
  }

  // ---------------------------------------------------------------- inspector
  const entries = (o) => Object.entries(o);
  const same = (list, f) => { const v = list.map((x) => JSON.stringify(f(x))); return v.every((x) => x === v[0]) ? f(list[0]) : MIX; };
  function selected() { const p = cur(); return p ? [...ui.sel].sort((a, b) => a - b).map((e) => C.slotAt(p, e)).filter(Boolean) : []; }
  const each = (f, key) => edit(() => selected().forEach(f), key);

  function dirSwitch() {
    return h('div', { className: 'seg', role: 'group', ariaLabel: 'Order' }, [['up', 'from bottom left'], ['down', 'from top left']].map(([d, t]) => btn(t, () => { ui.dir = d; renderInspector(); }, { className: ui.dir === d ? 'on' : '', ariaPressed: String(ui.dir === d) })));
  }
  function setParam(s, p, param) {                            // press and hold follow while they are still the defaults
    const old = C.resolve(map, p, s), d = C.defaultActions(old.param), n = C.defaultActions(param);
    s.turn = { param };
    for (const k of ['press', 'hold']) if (JSON.stringify(old[k]) === JSON.stringify(d[k])) s[k] = n[k];
    if (!C.isSend(param) && old.label.includes('{send}')) s.label = '{name}{param}';
  }
  const needMode = (p) => { if (!C.qlinkMode(p)) p.qlinkMode = 'project1'; };
  function setType(s, p, type) {                              // a Q-Link brings its own label, color and value: those fields go
    const was = s.source.type, index = Math.min(s.source.index, C.TYPES[type].max);
    if (type === was) return;
    if (type === 'qlink') { for (const k of Object.keys(s)) if (k !== 'e16') delete s[k]; needMode(p); }
    s.source = { type, index };
    if (was === 'qlink') { delete s.press; delete s.hold; setParam(s, p, 'volume'); } else if (type !== 'qlink' && !C.paramAllowed(type, C.resolve(map, p, s).param)) setParam(s, p, 'volume');
  }
  function modeField(p) {
    return field('Q-Links from', select('Q-Links from', [...(p.slots.some((s) => s.source.type === 'qlink') ? [] : [['', 'not used']]), ...entries(C.MODES)], C.qlinkMode(p), (v) => edit(() => {
      if (v) p.qlinkMode = v; else { delete p.qlinkMode; delete p.fallback; }
      if (p.fallback) p.fallback.mode = v;
    })));
  }
  function fillBox(p) {
    const f = ui.fill, t = C.TYPES[f.type], n = ui.sel.size;
    return group('Fill selection in sequence',
      field('Channel', select('Channel type', entries(C.TYPES).map(([k, v]) => [k, v.name]), f.type, (v) => { f.type = v; f.start = Math.min(f.start, C.TYPES[v].max); if (!C.paramAllowed(v, f.param)) f.param = 'volume'; renderInspector(); }),
        channel('First channel', f.type, f.start, (v) => { f.start = v; })),
      f.type === 'qlink' ? null : field('Turn', select('Parameter', entries(C.PARAMS).filter(([k]) => C.paramAllowed(f.type, k)), f.param, (v) => { f.param = v; })),
      field('Order', dirSwitch()),
      btn(`Assign ${n} encoder${n > 1 ? 's' : ''}`, () => {
        const slots = C.fill([...ui.sel], { type: f.type, start: f.start, param: f.param, dir: ui.dir });
        edit(() => { if (f.type === 'qlink') needMode(p); p.slots = p.slots.filter((s) => !ui.sel.has(s.e16)).concat(slots).sort((a, b) => a.e16 - b.e16); });
        if (slots.length < n) toast(`There are only ${t.max} ${t.name.toLowerCase()}s, ${n - slots.length} encoders stay free.`);
      }));
  }
  function actionField(p, list, k, name) {
    const v = same(list, (s) => C.resolve(map, p, s)[k]), a = v === MIX ? same(list, (s) => C.resolve(map, p, s)[k].action) : v.action;
    const extra = a === 'setValue' ? h('input', { type: 'number', min: 0, max: 100, ariaLabel: name + ': value in percent', title: 'Value in percent, 50 = center', value: v === MIX ? '' : Math.round(v.value * 100),
      onchange: (ev) => { const n = parseFloat(ev.target.value); if (n >= 0 && n <= 100) each((s) => { s[k] = { action: 'setValue', value: n / 100 }; }); else render(); } })
      : a === 'gotoPage' ? select(name + ': page', map.pages.map((x) => [x.id, x.title]), v === MIX ? MIX : v.page, (id) => each((s) => { s[k] = { action: 'gotoPage', page: id }; }))
      : a === 'newTrack' ? select(name + ': kind of track', C.TRACK_KINDS.map((x) => [x, x]), v === MIX ? MIX : v.kind, (x) => each((s) => { s[k] = { action: 'newTrack', kind: x }; })) : null;
    const some = list.some((s) => s.source.type === 'qlink'), choices = some ? C.QLINK_ACTIONS.map((x) => [x, x === 'none' ? (k === 'press' ? 'as on the MPC (on/off)' : 'nothing') : C.ACTIONS[x]]) : entries(C.ACTIONS);
    return field(name, select(name, choices, a, (x) => each((s) => { s[k] = x === 'setValue' ? { action: x, value: 0.5 } : x === 'gotoPage' ? { action: x, page: map.pages[0].id } : x === 'newTrack' ? { action: x, kind: 'Plugin' } : { action: x }; })), extra);
  }
  const LABELS = [['{name}', 'Name'], ['{name}{param}', 'Name + V/P/S'], ['{name}{send}', 'Name + send no.'], ['{name}S{send}', 'Name + S + no.'], ['T{index}', 'T + track number']];
  function encoderTab(p) {
    const list = selected(), n = ui.sel.size, first = [...ui.sel][0];
    const head = h('h2', {}, n === 1 ? `Encoder ${first + 1}` : `${n} encoders`);
    if (!list.length) return [head, h('p', { className: 'mut' }, 'Not assigned yet, stays dark on the E16.'), fillBox(p)];
    const R = (k) => same(list, (s) => C.resolve(map, p, s)[k]), type = same(list, (s) => s.source.type), param = R('param'), color = R('color'), label = R('label');
    const types = list.map((s) => s.source.type), tri = (k, name) => { const v = same(list, (s) => (s[k] === undefined ? 'auto' : s[k] ? 'on' : 'off')); return select(name, [['auto', 'automatic'], ['on', 'on'], ['off', 'off']], v, (x) => each((s) => { if (x === 'auto') delete s[k]; else s[k] = x === 'on'; })); };
    const setLabel = (v, key) => each((s) => { s.label = v; }, key);
    const usesGroup = list.some((s) => { const r = C.resolve(map, p, s); return r.param === 'activeSend' || r.press.action === 'cycleSend' || r.hold.action === 'cycleSend'; });
    const mode = color === MIX ? MIX : ['track', 'param'].includes(color) ? color : 'own';
    return [head, list.length < n ? h('p', { className: 'mut' }, `${n - list.length} of them are still free; changes apply to the assigned ones.`) : null,
      n > 1 ? fillBox(p) : null,
      group('Function',
        field('Channel', select('Channel type', entries(C.TYPES).map(([k, v]) => [k, v.name]), type, (v) => each((s) => setType(s, p, v))),
          channel('Channel number', type, same(list, (s) => s.source.index), (v) => each((s) => { s.source.index = v; }))),
        types.includes('qlink') ? modeField(p) : field('Turn', select('Turn', entries(C.PARAMS).filter(([k]) => types.every((t) => C.paramAllowed(t, k))), param, (v) => each((s) => setParam(s, p, v)))),
        actionField(p, list, 'press', 'Press'), actionField(p, list, 'hold', 'Hold'),
        usesGroup ? field('Send switches', select('Send switches', [['page', 'for the whole page'], ['encoder', 'only this encoder'], ...['A', 'B', 'C', 'D'].map((g) => [g, 'group ' + g])], R('sendGroup'), (v) => each((s) => { s.sendGroup = v; }))) : null),
      types.includes('qlink') ? h('p', { className: 'mut' }, 'Name, value and color come from the Q-Link. The MPC has only one Q-Link mode at a time, so all Q-Links of a page are from the same one.') : group('Display',
        field('Label', select('Label format', label === MIX || LABELS.some(([v]) => v === label) ? LABELS : [...LABELS, [label, 'custom format']], label, (v) => setLabel(v)),
          text('Label format as text', label, (v) => setLabel(v, 'label' + [...ui.sel]), { maxLength: 40, title: 'Fixed text or {name} {send} {param} {index}, 4 characters in total' })),
        field('Value', select('Value display', entries(C.DISPLAYS), same(list, (s) => s.display || 'auto'), (v) => each((s) => { if (v === 'auto') delete s.display; else s.display = v; }))),
        field('Color', select('Color', [['track', 'from the track'], ['param', 'per parameter'], ['own', 'custom']], mode, (v) => each((s) => { s.color = v === 'own' ? '#00F7FF' : v; })),
          mode === 'own' ? h('input', { type: 'color', ariaLabel: 'Custom color', value: /^#/.test(color) ? color : (map.colors[color] || '#00F7FF'), oninput: (ev) => each((s) => { s.color = ev.target.value; }, 'color' + [...ui.sel]), onchange: () => { editKey = null; } }) : null),
        field('White LED', tri('valueLed', 'White LED')), field('Meter', tri('meter', 'Meter'))),
      p.fallback && !types.includes('qlink') ? group('Hybrid', h('label', {}, h('input', { type: 'checkbox', checked: R('fallback') === true, onchange: (ev) => each((s) => { if (ev.target.checked) delete s.fallback; else s.fallback = false; }) }), ` Show the ${C.qlinkMode(p) === 'last' ? '' : C.MODES[C.qlinkMode(p)] + ' '}Q-Link when the channel is missing`)) : null,
      h('div', { className: 'row' }, btn(n > 1 ? 'Clear selection' : 'Clear encoder', () => edit(() => { p.slots = p.slots.filter((s) => !ui.sel.has(s.e16)); })))];
  }
  const FORMATS = [['{name} {param} {value}', 'Track 1 Volume -3 dB'], ['{name} {short_param} {value}', 'Track 1 Vol -3 dB'], ['{short_name} {param} {value}', 'TR1 Volume -3 dB'],
    ['{short_name} {short_param} {value}', 'TR1 Vol -3 dB'], ['{name} {value}', 'Track 1 -3 dB'], ['{short_name} {value}', 'TR1 -3 dB']];
  const PNAMES = { volume: 'Volume', pan: 'Pan', send: 'Send', mute: 'Mute', solo: 'Solo' };
  function titleBarFields(tb, set, id) {                      // tb = resolved settings, set(key, value, typing) writes one
    const pickOne = (k, name) => select(name, entries(C.TITLE_CHOICES[k]), tb[k], (v) => set(k, v));
    const type = (k, name, max, tip) => text(name, tb[k], (v) => set(k, v, k + id), { maxLength: max, title: tip || '' });
    return [field('Alignment', pickOne('align', 'Title alignment')),
      field('Record master', type('recMaster', 'Text while the master records', C.REC_TEXT_MAX, 'Empty = no mark')),
      field('Record stems', type('recStems', 'Text while stems record', C.REC_TEXT_MAX, 'Empty = no mark')),
      field('Both', type('recBoth', 'Text while both record', C.REC_TEXT_MAX, 'Empty = no mark')),
      field('Mark sits', pickOne('recPlace', 'Place of the record mark')),
      field('Mixer value', pickOne('mixer', 'Show the last mixer value')), field('Q-Link value', pickOne('qlink', 'Show the last Q-Link value')),
      tb.mixer === 'turning' || tb.qlink === 'turning' ? field('Moment', number('Seconds the value stays', tb.seconds, 1, 10, (v) => set('seconds', v)), h('span', {}, 'seconds')) : null,
      tb.mixer !== 'off' || tb.qlink !== 'off' ? field('Value text', select('Value text preset', FORMATS.some(([v]) => v === tb.format) ? FORMATS : [...FORMATS, [tb.format, 'custom format']], tb.format, (v) => set('format', v)),
        type('format', 'Value text format', 60, 'Fixed text and placeholders')) : null,
      h('p', { className: 'mut' }, 'Placeholders: {name}, {short_name}, {param}, {short_param}, {value} and {title} (the page title). The short ones are set in the Mapping tab. See it live with “Try out” and the record boxes below the preview.')];
  }
  const freePos = () => { for (let i = 1; i <= 16; i++) if (!pageAt(i)) return i; return 0; };
  function pageTab(p) {
    if (!p) {
      return [h('h2', {}, `Reassign page ${ui.pos}`), h('p', { className: 'mut' }, `This is the default page "${C.defaultPage(ui.pos).title}", it works without being in your mapping. Make it yours to change it, or start from a template.`),
        h('div', { className: 'row' }, btn('Make it mine', () => edit(() => { const p = C.addPage(map, ui.pos, 'empty'); Object.assign(p, C.clone(C.defaultPage(ui.pos)), { id: p.id }); ui.sel = new Set([0]); }), { className: 'on' })),
        field('Order', dirSwitch()), ...C.TEMPLATES.map((t) => h('button', { type: 'button', className: 'tpl', onclick: () => edit(() => { C.addPage(map, ui.pos, t.id, ui.dir); ui.sel = new Set([0]); }) }, t.name, h('small', {}, t.note)))];
    }
    const list = p.sends || [1, 2, 3, 4], free = freePos(), key = p.id;
    return [h('h2', {}, `Page ${p.e16page}`),
      group('General',
        field('Title', text('Title', p.title, (v) => edit(() => { p.title = v; }, 'title' + key), { maxLength: 60, title: '{send} shows the active send' })),
        field('Short name', text('Short name', p.short || '', (v) => edit(() => { p.short = v; }, 'short' + key), { maxLength: 8, title: 'Name in the page picker on the E16' })),
        field('Place on E16', select('Place on E16', C.BUILTIN.map((_, i) => { const o = pageAt(i + 1); return [String(i + 1), `${i + 1}${o && o !== p ? ' (swaps with ' + (o.short || o.title) + ')' : ''}`]; }), String(p.e16page), (v) => edit(() => { const o = pageAt(+v); if (o) o.e16page = p.e16page; p.e16page = ui.pos = +v; })))),
      group('Title bar', h('label', {}, h('input', { type: 'checkbox', checked: !!p.titleBar, onchange: (ev) => edit(() => { if (ev.target.checked) p.titleBar = C.titleBar(map, p); else delete p.titleBar; }) }), ' Own settings for this page'),
        p.titleBar ? titleBarFields(C.titleBar(map, p), (k, v, typing) => edit(() => { p.titleBar[k] = v; }, typing), key) : h('div', { className: 'row' }, h('span', { className: 'mut' }, 'Uses the settings for all pages.'), btn('Edit for all pages', () => { ui.tab = 'map'; renderInspector(); }))),
      group('Q-Links', modeField(p), h('label', {}, h('input', { type: 'checkbox', checked: !!p.fallback, onchange: (ev) => edit(() => { if (ev.target.checked) { needMode(p); p.fallback = { type: 'qlink', mode: C.qlinkMode(p) }; } else { p.qlinkMode = C.qlinkMode(p); delete p.fallback; } }) }), ' Hybrid: missing channels show the Q-Link at the same place'),
        C.qlinkMode(p) === 'last' ? h('p', { className: 'mut' }, 'Shows the Q-Links that were open last, on the E16 or on the MPC. Opening this page does not switch the MPC.') : null,
        h('p', { className: 'mut' }, 'To put a certain Q-Link on an encoder, choose "Q-Link" as its channel.')),
      group('Switchable sends', h('div', { className: 'row' }, [1, 2, 3, 4].map((n) => btn('Send ' + n, () => {
        const next = list.includes(n) ? list.filter((x) => x !== n) : [...list, n].sort();
        if (next.length) edit(() => { p.sends = next; sim.sends = {}; });
      }, { className: list.includes(n) ? 'on' : '', ariaPressed: String(list.includes(n)) })))),
      group('Copy and arrange',
        field('Offset', number('Channel number offset', ui.offset, 0, 127, (v) => { ui.offset = v; }), btn('Duplicate page', () => {
          let d; edit(() => { d = C.duplicate(map, p, free, ui.offset); ui.pos = free; });
          toast(`The copy is on place ${free}.` + (d.dropped ? ` ${d.dropped} channels do not exist, their encoders are free.` : ''));
        }, { disabled: !free })),
        h('p', { className: 'mut' }, 'An offset of 4 turns channels 1-4 into the page for 5-8.'),
        h('div', { className: 'row' }, btn('Flip rows top/bottom', () => edit(() => C.flipRows(p))), btn('Delete page', () => { edit(() => { map.pages = map.pages.filter((x) => x !== p); }); toast('Page deleted. Undo brings it back.'); })))];
  }
  function mapTab() {
    return [h('h2', {}, 'Mapping'), group('Title bar (all pages)', titleBarFields(C.titleBar(map, null), (k, v, typing) => edit(() => { (map.titleBar = map.titleBar || {})[k] = v; }, typing), 'map')),
    group('Short channel names', h('p', { className: 'mut' }, 'For channels that still have their default name, like “Submix 1”. Renamed channels show their own name.'),
      entries(C.TYPES).filter(([k]) => k !== 'qlink').map(([k, t]) => field(t.name, text('Short name for ' + t.name, C.abbrOf(map)[k], (v) => edit(() => { (map.names = map.names || {})[k] = v; }, 'abbr' + k), { maxLength: C.ABBR_MAX }))),
      field('Recording', text('Short name for a recording output', C.abbrOf(map).record, (v) => edit(() => { (map.names = map.names || {}).record = v; }, 'abbrrec'), { maxLength: C.ABBR_MAX, title: 'Shown on output encoders while the master records, e.g. RO11' }))),
    group('Short parameter names', h('p', { className: 'mut' }, 'Used by {short_param} in the title bar. Sends add their number: Snd1.'),
      entries(PNAMES).map(([k, t]) => field(t, text('Short name for parameter ' + t, map.params && map.params[k] !== undefined ? map.params[k] : C.PARAM_SHORT[k], (v) => edit(() => { (map.params = map.params || {})[k] = v; }, 'pshort' + k), { maxLength: C.PARAM_SHORT_MAX })))),
    group('Colors per parameter', h('p', { className: 'mut' }, 'Used by every encoder whose color is set to “per parameter”.'),
      entries(C.PARAM_COLORS).map(([k, d]) => field(C.PARAMS[k], h('input', { type: 'color', ariaLabel: C.PARAMS[k], value: map.colors[k] || d, oninput: (ev) => edit(() => { map.colors[k] = ev.target.value; }, 'pc' + k), onchange: () => { editKey = null; } })))),
    group('Start over', h('div', { className: 'row' }, btn('Load default', () => { edit(() => { map = C.defaultMap(); ui.pos = 13; }); toast('Default loaded, the same as without a mapping. Undo brings your mapping back.'); }),
      btn('Load example', () => { edit(() => { map = C.starter(); ui.pos = 13; }); toast('Example loaded. Undo brings your mapping back.'); }),
      btn('Delete all pages', () => { edit(() => { map.pages = []; }); toast('All pages deleted, the E16 shows the default ones. Undo brings yours back.'); })))];
  }
  function renderInspector() {
    const p = cur();
    if (ui.live) { $('inspector').replaceChildren(...liveTab()); liveList(); return; }
    if (ui.order) { $('inspector').replaceChildren(...orderTab().filter(Boolean)); orderKey = viewKey(); orderList(); return; }
    if (!p && ui.tab === 'enc') ui.tab = 'page';
    $('inspector').replaceChildren(h('div', { className: 'tabs seg', role: 'group', ariaLabel: 'Section' }, [['enc', 'Encoder'], ['page', 'Page'], ['map', 'Mapping']].map(([k, t]) => btn(t, () => { ui.tab = k; renderInspector(); }, { className: ui.tab === k ? 'on' : '', ariaPressed: String(ui.tab === k), disabled: k === 'enc' && !p }))),
      ...(ui.tab === 'enc' ? encoderTab(p) : ui.tab === 'page' ? pageTab(p) : mapTab()).filter(Boolean));
  }

  function render() {                                         // rebuilds the panels and puts the focus back where it was
    const a = document.activeElement, box = a && a.closest && a.closest('header,nav,aside,#bar'), name = a && a.getAttribute && (a.getAttribute('aria-label') || a.textContent);
    renderTop(); renderPages(); renderKnobs(); renderProject(); renderProblems(); renderInspector();
    if (box && !document.contains(a)) { const t = [...box.querySelectorAll('button,select,input')].find((e) => (e.getAttribute('aria-label') || e.textContent) === name); if (t) t.focus({ preventScroll: true }); }
  }
  document.addEventListener('keydown', (ev) => {
    if (Mixer.isOpen() || !(ev.ctrlKey || ev.metaKey) || (ev.target.matches && ev.target.matches('input[type=text],input[type=number]'))) return;
    const k = ev.key.toLowerCase();
    if (k === 'z' || k === 'y') { ev.preventDefault(); if (k === 'y' || ev.shiftKey) travel(redo, undo); else travel(undo, redo); }
  });

  // Shift as on the E16: a tap opens the page picker, the next encoder opens its page. It stays on until then
  // (the E16 closes the picker after 4 s). Holding it with one finger and tapping an encoder works too.
  function buildShift() {
    const b = $('shift'), set = (on) => { ui.picker = on; renderKnobs(); };
    let d = null;
    b.addEventListener('pointerdown', (ev) => { if (ev.button) return; d = { was: ui.picker, t: performance.now() }; if (!ui.picker) set(true); });
    b.addEventListener('pointerup', () => { if (d && ui.picker && (d.was || performance.now() - d.t > 1000)) set(false); d = null; });
    b.addEventListener('pointercancel', () => { d = null; });
    b.addEventListener('click', (ev) => { if (ev.detail === 0) set(!ui.picker); });      // keyboard
  }

  $('oled').addEventListener('click', () => {                 // the display leads to its title settings
    if (ui.live || ui.order) return;
    ui.tab = 'page'; renderInspector();
    const t = [...$('inspector').querySelectorAll('input')].find((e) => e.getAttribute('aria-label') === 'Title');
    if (t) { t.focus(); t.select(); }
  });

  // ---------------------------------------------------------------- live: the picture comes from the MPC
  function mode(m) {
    ui.play = m === 'play'; ui.live = m === 'live'; ui.order = m === 'order'; ui.picker = false; editKey = null;
    if (ui.live || ui.order) { if (Live.status === 'off') { if (Live.onMpc) Live.connect(); else if (Live.address) Live.connect(Live.address); } if (Live.data) ui.pos = Live.data.page; }
    else Live.close();
    if (!ui.live && !ui.order && !cur() && ui.tab === 'enc') ui.tab = 'page';
    render();
  }
  function liveHint() {
    if (Live.status === 'off') return 'Enter the address of the MPC on the right to see here what the E16 shows.';
    if (Live.status === 'connecting') return 'Looking for the MPC...';
    if (Live.status === 'lost') return 'No data from the MPC. It is tried again all the time; a restarting MPC takes a moment.';
    return Live.data.on ? (Live.data.mb ? 'The MPC does not use the mapping file: ' + Live.data.mb : 'This is the real mixer: scroll or drag up/down to turn, click to press, keep pressed to hold. Shift and the pages on the side change the page on the E16. "Edit" changes the mapping.') : 'The MPC answers, but it does not hear the E16.';
  }
  let rows = [];
  function connection() {
    const STATUS = { off: 'Not connected', connecting: 'Connecting...', on: 'Connected', lost: 'Connection lost' };
    const addr = h('input', { type: 'text', ariaLabel: 'Address of the MPC', value: Live.address, placeholder: '192.168.1.20', onkeydown: (ev) => { if (ev.key === 'Enter') go(); } });
    const go = () => { if (Live.connect(addr.value)) { render(); fromMpc(false); } else toast('This is not an address. It looks like 192.168.1.20 and is in the network settings of the MPC.'); };
    return group('Connection', h('p', { id: 'live-status', role: 'status' }, STATUS[Live.status]),
        Live.onMpc ? null : [field('MPC address', addr, btn('Connect', go)), h('p', { className: 'mut' }, 'Computer and MPC must be in the same network.')]);
  }
  function liveTab() {
    rows = Array.from({ length: 16 }, () => [h('td', {}), h('td', {})]);
    return [h('h2', {}, 'Live from the MPC'), connection(),
      group('Q-Links on the MPC now', h('p', { className: 'mut', id: 'live-mode' }), h('table', { className: 'ql' }, h('tbody', {}, rows.map((r, i) => h('tr', {}, h('th', { scope: 'row' }, String(i + 1)), r)))))];
  }
  function liveList() {
    const q = Live.qlinks(), m = Live.mode(), put = (e, s) => { if (e && e.textContent !== s) e.textContent = s; };
    put($('live-mode'), m ? 'Last mode opened from the E16: ' + m : 'Full names, as the MPC gives them.');
    rows.forEach(([a, b], i) => { put(a, q[i] ? q[i][0] || '-' : ''); put(b, q[i] ? q[i][1] : ''); });
  }

  // ---------------------------------------------------------------- Q-Links: arrange the parameters of each MPC screen
  let still = { key: '', at: 0 };                             // since when the 16 names are the same
  function view() {                                           // what the Q-Links view is about: the screen on the MPC, or a layout from the list
    const q = Live.qlinks(), on = Live.status === 'on', now = Array.from({ length: 16 }, (_, i) => (q[i] && q[i][0]) || ''), mode = QL.NUMBER[Live.number()] || 'screen';
    const hit = on ? QL.best(qmap, now, mode) : null, L = ui.qedit ? qmap.pages.find((p) => p.id === ui.qedit) || null : hit;
    const live = on && (!ui.qedit || L === hit), names = live ? now : (L && L.names) || Array(16).fill('');
    return { on, live, L, hit, names, mode: L && !live ? QL.modeOf(L) : mode, any: names.some((n) => QL.norm(n)), pl: QL.places(L, names),
      vals: Array.from({ length: 16 }, (_, i) => (live && q[i] && q[i][1]) || ''), auto: live ? q.map((x) => x[2]) : [], pos: live ? q.map((x) => x[3] || 0) : [] };
  }
  const viewKey = () => { const v = view(); return JSON.stringify([Live.status, v.live, v.L && v.L.id, v.hit && v.hit.id, v.names, v.mode, Live.data && Live.data.qb, Live.recognized()]); };
  const placeName = (v, e16) => QL.unscope(v.names[v.pl[e16].src]) || 'Q-Link ' + (v.pl[e16].src + 1);
  function placeCell(v, e16) {
    const p = v.pl[e16], s = p.src, dark = { text: '', leds: Array(16).fill([0, 0, 0]) };
    if (p.hidden || !QL.norm(v.names[s])) return dark;
    const own = QL.looks(v.L, s, v.names), shown = v.live && Live.data.cells.find((c) => c.k === 'q' && c.q === s + 1), hex = own && QL.colorOf(qmap, p.color);
    const c = hex ? parseInt(hex.slice(1), 16) : shown ? shown.c : 0x00A0FF;
    return { text: (own && p.label) || v.auto[s] || QL.unscope(v.names[s]).replace(/\s/g, '').slice(0, 4), leds: C.ledRing({ value: v.live ? v.pos[s] || 0 : 8192, scale: 'pct', rgb: [c >> 16 & 255, c >> 8 & 255, c & 255] }) };
  }
  function target(v) {                                        // the layout an edit goes to; the first edit of a screen makes one
    return (v.L && qmap.pages.includes(v.L) && v.L) || (v.L && qmap.pages.find((p) => p.id === v.L.id)) || QL.best(qmap, v.names, v.mode) || QL.create(qmap, v.names, v.mode);
  }
  function arrange(v, fn, key) {
    if (!v.any) { toast(v.on ? 'This screen has no Q-Links. Open another one on the MPC.' : 'Connect to the MPC first.'); return; }
    if (v.live && !ui.qedit) {                                // the MPC may have moved on, or be in the middle of it
      const n = view();
      if (JSON.stringify(n.names) !== JSON.stringify(v.names) || performance.now() - still.at < 400) { toast('The screen on the MPC just changed. Nothing was moved, please try again.'); render(); return; }
    }
    edit(() => { fn(target(v)); }, key);
  }
  function swapPlaces(v, a, b) { ui.qsel = b; arrange(v, (L) => QL.swap(L, a, b, v.names)); }
  function orderHint() {
    if (!Live.data || Live.status !== 'on') return ui.qedit ? 'A saved layout, without the MPC. Drag a parameter onto another encoder, the two swap places.' : liveHint();
    const v = view();
    if (!v.any) return 'The Q-Links have no parameters on this screen of the MPC.';
    return 'Drag a parameter onto another encoder, the two swap places. Click selects one for its name and color. The dots mark the Q-Links that identify the screen. Changes apply on the E16 after "Save to MPC".';
  }
  let orderRows = [], orderKey = '';
  function orderTab() {
    const v = view(), L = v.L, e = ui.qsel, p = v.pl[e], n = QL.unscope(v.names[p.src]), key = (L ? L.id : 'new') + e;
    orderRows = Array.from({ length: 16 }, () => h('td', {}));
    const other = L && QL.clash(qmap, L), diff = L && v.live ? QL.differ(L, v.names) : 0, hint = other ? QL.suggest(L, other) : -1;
    const table = !v.any ? null : group('Recognize this screen by', h('p', { className: 'mut' }, L && !QL.anchors(L).length ? `Nothing ticked: used for everything in ${QL.MODES[v.mode]}.` : 'The layout is used when the ticked Q-Links have these names. Two are usually enough.'),
      h('table', { className: 'ql' }, h('tbody', {}, v.names.map((name, i) => h('tr', {}, h('td', {}, h('input', { type: 'checkbox', ariaLabel: `Recognize by Q-Link ${i + 1}`, checked: L ? QL.isAnchor(L, i) : i < 2, disabled: !QL.norm(name) || !L,
        onchange: (ev) => tick(v, i, ev.target.checked) })),
      h('th', { scope: 'row' }, String(i + 1)), h('td', {}, name || '-'), orderRows[i])))));
    return [h('h2', {}, 'Q-Link layouts'), Live.status === 'on' && (Live.onMpc || !ui.qedit) ? null : connection(),
      ui.qedit ? h('div', { className: 'row' }, btn('Back to the screen on the MPC', () => { ui.qedit = null; render(); })) : null,
      Live.data && Live.data.qb ? h('p', { className: 'note' }, 'The MPC has a problem with qlinks.json: ' + Live.data.qb) : null,
      !v.any && !L ? null : L ? group(v.live ? 'Recognized screen' : 'Saved layout',
        field('Name', text('Layout name', L.title || '', (s) => arrange(v, (x) => { x.title = s; }, 'qt' + L.id), { maxLength: 40 })),
        field('Q-Links from', select('Q-Links from', Object.entries(QL.MODES), QL.modeOf(L), (m) => arrange(v, (x) => { if (m !== 'screen' || QL.anchors(x).length) { x.mode = m; if (m !== v.mode) ui.qedit = x.id; } }))),
        diff > 2 ? h('div', { className: 'note' }, h('p', {}, `${diff} Q-Links are different from when this layout was made. Is this another screen?`), btn('New layout for this screen', () => newLayout(v))) : null,
        other ? h('div', { className: 'note' }, h('p', {}, `"${other.title || other.id}" fits this screen as well and wins.`), hint >= 0 ? btn(`Also recognize by Q${hint + 1} ${QL.unscope(L.names[hint])}`, () => arrange(v, (x) => { if (!QL.setAnchor(x, hint, true, x.names[hint])) toast('Four are the most.'); })) : h('p', {}, 'Both have the same names. Delete one of them.')) : null,
        h('div', { className: 'row' }, btn('Original order', () => arrange(v, (x) => { x.slots = []; })), btn('Delete layout', () => { edit(() => { qmap.pages = qmap.pages.filter((x) => x.id !== L.id); ui.qedit = null; }); toast('Layout deleted. Undo brings it back.'); })))
        : group('New screen', h('p', {}, `No layout for this ${QL.MODES[v.mode]} page yet. Drag a parameter to make one. It is recognized by Q-Link 1 and 2.`)),
      v.any ? group(`Encoder ${e + 1}`,
        field('Shows', select('Shows', v.names.map((x, i) => [String(i), `Q${i + 1} ${QL.unscope(x) || '-'}`]), String(p.src), (s) => arrange(v, (x) => QL.swap(x, e, QL.places(x, v.names).findIndex((y) => y.src === +s), v.names)))),
        field('Label', text('Label', p.label, (s) => arrange(v, (x) => QL.change(x, e, { label: s.replace(/[^\x20-\x7e]/g, '').trim() }, v.names), 'ql' + key), { maxLength: 4, placeholder: v.auto[p.src] ? v.auto[p.src].trim() : 'automatic', disabled: !n })),
        field('Color', select('Color', [['auto', 'automatic'], ['own', 'custom']], p.color ? 'own' : 'auto', (s) => arrange(v, (x) => QL.change(x, e, { color: s === 'own' ? '#00F7FF' : '' }, v.names))),
          p.color ? h('input', { type: 'color', ariaLabel: 'Custom color', value: QL.colorOf(qmap, p.color) || '#00F7FF', oninput: (ev) => arrange(v, (x) => QL.change(x, e, { color: ev.target.value }, v.names), 'qc' + key), onchange: () => { editKey = null; } }) : null),
        h('label', {}, h('input', { type: 'checkbox', checked: p.hidden, onchange: (ev) => { const on = ev.target.checked; arrange(v, (x) => QL.change(x, e, { hidden: on }, v.names)); } }), ' Leave this encoder dark'),
        (p.label || p.color) && !QL.looks(L, p.src, v.names) ? h('p', { className: 'mut' }, 'Another parameter is here now, so its automatic label and color are shown.') : null) : null,
      table,
      qmap.pages.length ? group('All layouts', h('div', { className: 'list' }, qmap.pages.map((x) => btn(x.title || x.id, () => { ui.qedit = v.hit === x ? null : x.id; editKey = null; render(); }, { className: L === x ? 'on' : '', ariaPressed: String(L === x) }))),
        h('p', { className: 'mut' }, 'Pages with their own Q-Link encoders follow the layout too: "Q-Link 3" there is encoder 3 of the layout.')) : null];
  }
  function tick(v, i, on) {
    const t = JSON.parse(JSON.stringify(qmap)), x = t.pages.find((p) => p.id === v.L.id), had = QL.clash(t, x), ok = QL.setAnchor(x, i, on, v.names[i]), w = ok && !had && QL.clash(t, x);
    if (ok && !w) { arrange(v, (L) => { QL.setAnchor(L, i, on, v.names[i]); }); return; }
    toast(w ? `Needed to tell this screen from "${w.title || w.id}". Tick another different Q-Link first.` : on ? 'Four are the most.' : 'At least one is needed.');
    render();
  }
  function newLayout(v) { edit(() => { QL.create(qmap, v.names, v.mode); ui.qedit = null; }); }
  function orderList() { const v = view(); orderRows.forEach((r, i) => { if (r.textContent !== v.vals[i]) r.textContent = v.vals[i]; }); }
  function orderData() {
    const names = JSON.stringify(Live.qlinks().map((x) => x[0]));
    if (names !== still.key) still = { key: names, at: performance.now() };
    if (!ui.order) return;
    if (Live.data && ui.pos !== Live.data.page) { ui.pos = Live.data.page; renderPages(); }
    if (viewKey() === orderKey) { orderList(); return; }
    const a = document.activeElement;
    if (Live.status !== 'on' && a && a.getAttribute('aria-label') === 'Address of the MPC') { renderKnobs(); return; }
    if (!knobs.some((k) => k.el.classList.contains('away'))) render();   // not under somebody's finger
  }

  // ---------------------------------------------------------------- mixer and clips are pages of their own: .../#mixer, #clips, #both
  function route() {
    const v = ['mixer', 'clips', 'both'].find((x) => location.hash === '#' + x), on = !!v;
    document.body.classList.toggle('mixing', on);
    if (on === Mixer.isOpen()) { if (on) Mixer.view(v); return; }
    if (!on) { Mixer.stop(); Live.close(); render(); return; }
    mode('edit');
    Mixer.start(v);
    if (Live.onMpc) Live.connect(); else if (Live.address) Live.connect(Live.address);
  }
  $('mx-exit').addEventListener('click', () => { location.hash = ''; });
  window.addEventListener('hashchange', route);

  Live.listen((what) => {
    if (Mixer.isOpen()) { Mixer.update(what); return; }
    orderData();
    if (!ui.live) return;
    if (what === 'data') { liveList(); return; }
    if (Live.data) ui.pos = Live.data.page;
    if (document.activeElement && document.activeElement.getAttribute('aria-label') === 'Address of the MPC' && what === 'status') { renderKnobs(); return; }
    renderPages(); renderKnobs(); renderInspector();
  });
  Live.detect().then((yes) => { if (yes) renderTop(); if (Live.where() !== null) fromMpc(false); route(); });

  buildKnobs();
  buildShift();
  render();
  requestAnimationFrame(frame);
})();
