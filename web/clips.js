// clips.js -- the clip matrix page, alone or above the mixer: one column per track, exactly as wide as its strip.
// mixer.js brings the data ("clip" in the mixer's part of the live picture, docs/PROTOCOL.md) and owns the page around it.
(function () {
  'use strict';
  const Live = window.Live, Panel = window.Panel, $ = (id) => document.getElementById(id);
  const OP = { window: 28, clip: 29, row: 30, set: 31, tempo: 32, sum: 33, from: 34, text: 22, textEnd: 24 };
  const CLIP = { launch: 0, select: 1, create: 2, remove: 3, paste: 4, rename: 5, stop: 6, window: 7 };
  const ROW = { launch: 0, insert: 1, capture: 3, clear: 4, remove: 5, paste: 6, stopAll: 7 };
  const WORD = { 6: 'PREPARE', 7: 'RECORD', 8: 'EXIT', 9: 'PREPARE', 10: 'OVERDUB', 11: 'EXIT' };   // the words of the MPC
  const TELL = ['no slot', 'empty', 'stopped', 'prepared to play', 'playing', 'prepared to stop', 'prepared to record', 'recording', 'exiting recording', 'prepared to overdub', 'overdubbing', 'exiting recording'];
  const cols = new Map();                                     // track id -> { el, head, no, name, cells }
  let chosen = null, first = true, M = null, clip = null, strips = null, playing = false, rows = 0, lines = [], copied = null, copiedRow = null, picked = '', pickedAt = 0;

  const h = (...a) => M.h(...a);
  const pitch = () => (lines[0] ? lines[0].offsetHeight + 2 : 44);
  const send = (what, col, row) => Live.mix(OP.clip, col, CLIP[what] << 8 | row);
  const line = (what, row, more) => Live.mix(OP.row, row, ROW[what] | (more || 0) << 4);
  const label = (r) => (r ? 'Row ' + r : 'Arrangement');

  // ---------------------------------------------------------------- the grid
  function column(id) {
    const s = strips.get(id), c = { id, cells: [], sig: '' };
    c.no = h('small', {}); c.name = h('b', {});
    c.head = h(id < 128 ? 'button' : 'div', { className: 'mx-head cl-head' }, c.no, c.name);
    if (id < 128) { c.head.type = 'button'; c.head.title = s.head.title; M.hold(s, c.head); c.head.addEventListener('click', () => M.choose(s)); }
    c.el = h('div', { className: 'cl-col' }, c.head);
    return c;
  }
  function fill() {                                           // as many cells as there are rows
    lines.slice(rows).forEach((e) => e.remove()); lines.length = Math.min(lines.length, rows);
    while (lines.length < rows) {
      const r = lines.length, b = h('button', { type: 'button', className: 'cl-row', title: (r ? 'Launch row ' + r : 'Launch the arrangement') + '. Right click or long press: more' }, h('small', {}, r ? String(r) : 'Arrange'), h('i', {}), h('em', { ariaHidden: 'true' }));
      b.dataset.r = r; b.setAttribute('aria-label', r ? 'Launch row ' + r : 'Launch the arrangement'); lines.push(b); $('cl-more').before(b);
    }
    for (const c of cols.values()) {
      if (c.id > 127) continue;
      c.cells.splice(rows).forEach((x) => x.el.remove());
      while (c.cells.length < rows) {
        const r = c.cells.length, x = { sig: '', st: 0, name: '' };
        x.el = h('button', { type: 'button', className: 'cl' }, x.icon = h('i', {}), x.text = h('span', {}));
        x.el.dataset.c = c.id; x.el.dataset.r = r; c.cells.push(x); c.el.append(x.el);
      }
    }
  }
  // the launch buttons: colour of the row, a sign for a follow action and for a snapshot
  function deco(list) {
    const has = new Map((list || []).map((x) => [x[0], x]));
    for (let r = 0; r < lines.length; r++) {
      if (r < clip.y || r >= clip.y + clip.h) continue;
      const e = lines[r], x = has.get(r), sig = x ? x.slice(1).join() : '';
      if (sig === (e.dataset.l || '')) continue;
      e.dataset.l = sig;
      if (x && x[1] >= 0) e.style.setProperty('--k', '#' + x[1].toString(16).padStart(6, '0')); else e.style.removeProperty('--k');
      e.children[2].textContent = x ? (x[2] ? '\u21b4' : '') + (x[3] ? '\u25c9' : '') : '';
      e.setAttribute('aria-label', (r ? 'Launch row ' + r : 'Launch the arrangement') + (x && x[2] ? ', has a follow action' : '') + (x && x[3] ? ', has a snapshot' : ''));
    }
  }
  function draw(c, r, st, info) {
    const x = c.cells[r], s = strips.get(c.id), color = info ? info[2] : 0, name = info ? info[3] : '', sel = clip.sel[0] === c.id && clip.sel[1] === r;
    const sig = [st, color, name, sel, playing, s.title].join('|');
    if (sig === x.sig) return;
    x.sig = sig; x.st = st; x.name = name;
    x.el.className = `cl s${st}${st > 1 && st < 6 ? ' clip' : st > 5 ? ' rec' : ''}${playing && st === 2 ? ' idle' : ''}${sel ? ' picked' : ''}${M.bright(color) ? ' light' : ''}${r ? '' : ' arr'}`;
    x.el.style.setProperty('--k', '#' + color.toString(16).padStart(6, '0'));
    x.text.textContent = WORD[st] || (st > 1 && r ? name : '');
    x.el.title = st > 1 && r ? name : '';
    x.el.setAttribute('aria-label', `${s.title}, ${label(r)}${name ? ', ' + name : ''}: ${TELL[st] || ''}`);
  }
  const RUNS = new Set([4, 5, 8, 10, 11]);
  function run(c, p) {                                        // how far the clip that plays is: p = 0-250 of its length, 255 = nothing
    for (const x of c.cells) {
      const now = p < 255 && RUNS.has(x.st) && x !== c.cells[0] ? p : null;
      if (now === x.p) continue;
      x.el.style.transition = now === null || x.p == null || now < x.p ? 'none' : '';   // back at the start: a jump, no sweep
      x.p = now;
      if (now === null) x.el.style.removeProperty('--p'); else x.el.style.setProperty('--p', now / 2.5 + '%');
    }
  }
  function take(mix, all) {
    strips = all;
    if (M.view() === 'mixer') return;
    const ids = [...strips.keys()].filter((i) => i < 128 || M.view() === 'both').sort((a, b) => a - b), keep = new Set(ids);
    const side = $('cl-rows'), place = (e) => { if (last ? last.nextSibling !== e : $('cl-grid').firstChild !== e) { if (last) last.after(e); else $('cl-grid').prepend(e); } last = e; };
    let grown = false, last = null, bus = null;
    for (const [id, c] of cols) if (!keep.has(id)) { c.el.remove(); cols.delete(id); }
    for (const id of ids) {
      if (!cols.has(id)) { cols.set(id, column(id)); grown = true; }
      const c = cols.get(id), s = strips.get(id);
      if (id > 127 && bus === null) { bus = id; place(side); }   // the rows stand right after the last track; the mixer leaves the same gap there
      place(c.el);
      if (s.el.hasAttribute('data-bus') !== (id === bus)) s.el.toggleAttribute('data-bus', id === bus);
      const sig = [s.title, s.hex, s.el.className, s.on.arm].join('|');
      if (sig === c.sig) continue;
      c.sig = sig;
      c.no.textContent = M.number(id); c.name.textContent = s.title;
      c.el.className = 'cl-col' + (s.el.classList.contains('first') ? ' first' : '') + (s.el.classList.contains('sel') ? ' sel' : '') + (s.on.arm ? ' arm' : '');
      c.el.style.setProperty('--c', s.hex); c.el.style.setProperty('--on', M.bright(parseInt((s.hex || '#0').slice(1), 16)) ? '#000' : '#fff');
    }
    if (bus === null) place(side);
    if (!mix.clip) return;
    clip = mix.clip; playing = !!mix.play;
    const want = Math.max(clip.rows, 1);
    if (want !== rows || grown) { rows = want; fill(); }
    const info = new Map(clip.i.map((i) => [i[0] * 256 + i[1], i]));
    for (let y = 0; y < clip.h && clip.y + y < rows; y++) {
      const r = clip.y + y, st = parseInt(clip.r[y], 16);
      lines[r].classList.toggle('on', st === 4 || st === 7 || st === 10); lines[r].classList.toggle('wait', st === 3 || st === 6);
      for (let i = 0; i < clip.w; i++) {
        const c = cols.get(clip.x + i);
        if (c && c.id < 128) draw(c, r, parseInt(clip.s[y * clip.w + i], 16), info.get(c.id * 256 + r));
      }
    }
    for (const c of cols.values()) { const i = c.id - clip.x; run(c, clip.p && i >= 0 && i < clip.w ? parseInt(clip.p.substr(i * 2, 2), 16) : 255); }
    deco(clip.l);
    if (clip.sel.join() !== chosen) { if ((chosen !== null || first) && clip.sel[0] >= 0 && clip.sel[1] >= 0) { first = false; Panel.show(clip.sel[0], clip.sel[1]); } chosen = clip.sel.join(); }
    Panel.take(clip);
    bar();
  }
  function ask() {                                            // "these rows are on the screen"
    const box = $('mx-scroll'), p = pitch(), first = Math.max(0, Math.floor(box.scrollTop / p)), n = Math.ceil(room() / p) + 1;
    Live.mix(OP.window, Math.min(first, 127), Math.max(1, Math.min(48, n)));
    Panel.look();
  }
  const room = () => $('mx-scroll').clientHeight - (M.view() === 'both' ? $('mx-strips').offsetHeight : 0) - 40;

  // ---------------------------------------------------------------- hands: tap = launch, long press or right click = menu
  function tap(el) {
    const r = +el.dataset.r;
    focus(el);
    if (el.classList.contains('cl-row')) { line('launch', r); return; }
    const id = +el.dataset.c, x = cols.get(id).cells[r], now = performance.now(), key = id + ':' + r;
    if (x.st > 1 || r === 0) { send('launch', id, r); return; }
    if (picked === key && now - pickedAt < 400) { picked = ''; send('create', id, r); return; }
    picked = key; pickedAt = now;
    send('launch', id, r);                                    // the MPC stops the track, or records if it is armed and "Record launch" says so
  }
  function hands() {
    const grid = $('cl-grid'), hit = (ev) => ev.target.closest('.cl,.cl-row');
    let t = null, at = null, eat = 0;
    const off = () => { clearTimeout(t); t = null; };
    grid.addEventListener('click', (ev) => { const el = hit(ev), late = performance.now() - eat < 1500; eat = 0; if (el && !late) tap(el); });
    grid.addEventListener('contextmenu', (ev) => { const el = hit(ev); if (!el) return; ev.preventDefault(); off(); if (ev.pointerType === 'touch') eat = performance.now(); menu(el); });
    grid.addEventListener('pointerdown', (ev) => { off(); eat = 0; const el = hit(ev); if (!el || ev.pointerType === 'mouse') return; at = ev; t = setTimeout(() => { eat = performance.now(); menu(el); }, 550); });
    grid.addEventListener('pointermove', (ev) => { if (t && Math.hypot(ev.clientX - at.clientX, ev.clientY - at.clientY) > 8) off(); });
    for (const w of ['pointerup', 'pointercancel', 'pointerleave']) grid.addEventListener(w, off);
    $('mx-scroll').addEventListener('scroll', off, { passive: true });
  }

  // ---------------------------------------------------------------- menus
  function ask2(d, text, more, name, f) {                     // sure?
    const no = h('button', { type: 'button' }, 'Cancel'), yes = h('button', { type: 'button', className: 'danger' }, name);
    no.addEventListener('click', () => d.close()); yes.addEventListener('click', () => { d.close(); f(); });
    d.replaceChildren(h('p', { id: 'cl-menu-text' }, text), h('p', {}, more), h('div', {}, no, yes));
    no.focus();
  }
  function open(title, items) {                               // [text, function, class, off]
    const d = $('cl-menu');
    if (d.open) return;
    const list = h('div', { className: 'list' }, ...items.filter(Boolean).map(([text, f, cls, no]) => {
      const b = h('button', { type: 'button', className: cls || '', disabled: !!no }, text);
      b.addEventListener('click', () => { if (f(d) !== true) d.close(); });
      return b;
    }));
    const x = h('button', { type: 'button' }, 'Cancel'); x.addEventListener('click', () => d.close());
    d.replaceChildren(h('p', { id: 'cl-menu-text' }, title), list, h('div', {}, x));
    d.showModal(); x.focus();
  }
  function paste(id, r) { if (copied) { Live.mix(OP.from, copied[0], copied[1]); send('paste', id, r); } }
  function remove(d, id, r, name) { ask2(d, `Delete the clip ${name || label(r)}?`, 'It is removed from the project on the MPC.', 'Delete', () => { Live.mix(OP.sum, id, M.sum(name)); send('remove', id, r); }); }
  function rename(d, id, r, name) {
    const box = h('input', { type: 'text', value: name, maxLength: M.NAME_MAX, ariaLabel: 'Name of the clip', autocomplete: 'off', spellcheck: false });
    const no = h('button', { type: 'button' }, 'Cancel'), form = h('form', {}, h('p', { id: 'cl-menu-text' }, `${strips.get(id).title}, ${label(r)}`), box, h('div', {}, no, h('button', { type: 'submit', className: 'go' }, 'Rename')));
    no.addEventListener('click', () => d.close());
    form.addEventListener('submit', (ev) => {
      ev.preventDefault();
      const t = M.clean(box.value);
      if (!t) { box.focus(); return; }
      d.close();
      if (t === name) return;
      const b = M.bytes(t);
      b.forEach((x, i) => Live.mix(OP.text, i, x));
      Live.mix(OP.textEnd, b.length, M.sum(t)); Live.mix(OP.sum, id, M.sum(name)); send('rename', id, r);
    });
    d.replaceChildren(form); box.focus(); box.select();
    return true;
  }
  function focus(el) { Panel.show(el.classList.contains('cl-row') ? null : +el.dataset.c, +el.dataset.r); }
  function menu(el) {
    const r = +el.dataset.r;
    focus(el);
    if (el.classList.contains('cl-row')) {
      const sure = (what, text, more, name) => [name, (d) => { const seen = rows; ask2(d, text, more, name, () => line(what, r, seen)); return true; }, 'danger'];
      const copy = ['Copy', () => { copiedRow = r; }];
      if (!r) open('Arrangement', [copy, sure('clear', 'Clear the arrangement?', 'Everything in it is removed, on all tracks.', 'Clear')]);
      else open(label(r), [['Insert row', () => line('insert', r, 1)], ['Insert 8 rows', () => line('insert', r, 8)], ['Insert & capture what plays', () => line('capture', r)], copy,
        [copiedRow === null ? 'Paste' : 'Paste ' + label(copiedRow).toLowerCase(), () => line('paste', r, copiedRow), '', copiedRow === null || copiedRow === r],
        sure('clear', `Clear row ${r}?`, 'All clips in it are removed.', 'Clear'), sure('remove', `Delete row ${r}?`, 'It goes with all its clips, the rows below move up.', 'Delete')]);
      return;
    }
    const id = +el.dataset.c, x = cols.get(id).cells[r], name = x.name, title = `${strips.get(id).title}, ${label(r)}`;
    if (!r) { open(title, [['Launch the arrangement of this track', () => send('launch', id, 0)], ['Stop the clips of this track', () => send('stop', id, 0)]]); return; }
    const from = copied && copied[2];
    if (x.st < 2) open(title, [['Create clip', () => send('create', id, r)], [from ? `Paste "${from}"` : 'Paste', () => paste(id, r), '', !copied], ['Select', () => send('select', id, r)], ['Stop the clips of this track', () => send('stop', id, r)]]);
    else open(name ? `${title}: ${name}` : title, [['Select', () => send('select', id, r)], ['Rename...', (d) => rename(d, id, r, name)], ['Clip settings on the MPC', () => send('window', id, r)], ['Copy', () => { copied = [id, r, name || label(r)]; }], ['Stop the clips of this track', () => send('stop', id, r)],
      ['Delete', (d) => { remove(d, id, r, name); return true; }, 'danger']]);
  }

  // ---------------------------------------------------------------- top bar and the settings for launching and recording
  const until = {};                                           // our own choice counts until the MPC had time to answer
  const FIELDS = [                                            // key on the MPC, place in clip.set
    { key: 0, text: 'Fixed length recording' },
    { key: 1, text: 'Length of new clips (bars)', from: 1, to: 128 },
    { key: 2, text: 'Record launch', list: ['Clip', 'Record or clip', 'Record then clip', 'Record to selection'] },
    { key: 3, text: 'Clip record to', list: ['Overdub', 'Play'] },
    { key: 4, text: 'Record arm', list: ['Single', 'Multi'] },
    { key: 5, text: 'Tapping a clip selects it' },
    { key: 6, text: 'Show arrangement in clip matrix' },
    { key: 7, text: 'Metronome' }, { key: 8, text: 'Count-in' },
  ];
  const QUANT = [[1, 'Off'], [2, '8 bars'], [3, '4 bars'], [4, '2 bars'], [5, '1 bar'], [7, '1/4'], [8, '1/8'], [9, '1/16']];   // the numbers of the MPC
  function put(f, x) { f.x = x; until[f.key] = performance.now() + 1200; Live.mix(OP.set, f.key, x); show(f); }
  function show(f) {
    if (f.list) { if (document.activeElement !== f.e) f.e.value = String(f.x); } else if (f.from) f.e.textContent = f.x == null ? '\u2013' : String(f.x); else f.e.checked = !!f.x;
    for (const e of f.all) e.disabled = f.x == null;
  }
  function settings() {
    const d = $('cl-set');
    if (!d.children.length) {
      const list = FIELDS.map((f) => {
        if (f.list) { f.e = h('select', {}, ...f.list.map((t, i) => h('option', { value: String(i) }, t))); f.e.addEventListener('change', () => { const x = +f.e.value; f.e.blur(); put(f, x); }); f.all = [f.e]; return h('label', {}, h('span', {}, f.text), f.e); }
        if (f.from) {
          const b = [-1, 1].map((n) => { const e = h('button', { type: 'button', ariaLabel: n < 0 ? 'Shorter' : 'Longer' }, n < 0 ? '\u2212' : '+'); e.addEventListener('click', () => put(f, Math.max(f.from, Math.min(f.to, f.x + n)))); return e; });
          f.e = h('output', {}); f.all = b;
          return h('div', { className: 'line' }, h('span', {}, f.text), b[0], f.e, b[1]);
        }
        f.e = h('input', { type: 'checkbox' }); f.e.addEventListener('change', () => put(f, f.e.checked ? 1 : 0)); f.all = [f.e];
        return h('label', {}, h('span', {}, f.text), f.e);
      });
      const x = h('button', { type: 'button' }, 'Close'), log = h('button', { type: 'button', title: 'Versions and messages of OXIE16 on the MPC' }, 'Log');
      x.addEventListener('click', () => d.close()); log.addEventListener('click', () => window.open((Live.where() || '') + '/log.html', 'oxie16-log'));
      d.append(h('p', { id: 'cl-set-text' }, h('b', {}, 'Launch and record settings')), ...list, h('p', { id: 'cl-set-why' }), h('div', {}, log, x));
      d.addEventListener('click', (ev) => { if (ev.target === d) d.close(); });
    }
    bar();
    d.showModal();
  }
  function bar() {
    if (!clip) return;
    const now = performance.now(), t = $('cl-bpm');
    const bpm = clip.bpm == null ? '' : clip.bpm.toFixed(2);   // only what changed is written, this runs with every picture
    if (document.activeElement !== t && !(now < until.bpm) && t.value !== bpm) t.value = bpm;
    if (!(now < until[7]) && $('cl-met').getAttribute('aria-pressed') !== String(!!clip.met)) { $('cl-met').classList.toggle('on', !!clip.met); $('cl-met').setAttribute('aria-pressed', String(!!clip.met)); }
    const q = $('cl-quant'), has = clip.q == null ? '' : String(clip.q);
    if (q.disabled !== !has) { q.disabled = !has; q.title = has ? 'Launch quantization' : 'Launch quantization: needs the OXIE16 Meter plugin in the version of this page'; }
    if (document.activeElement !== q && !(now < until[9]) && q.value !== has) q.value = has;
    if (!$('cl-set').children.length) return;
    for (const f of FIELDS) if (!(now < until[f.key])) { const x = f.key === 7 ? +!!clip.met : f.key === 8 ? +!!clip.cnt : clip.set ? clip.set[f.key] : null; if (x !== f.x) { f.x = x; show(f); } }
    const why = clip.set ? '' : clip.no === 3 ? 'Still looking for the settings of the MPC...' : clip.no === 2 ? 'The greyed out ones cannot be read: the OXIE16 Meter plugin does not know this version of the MPC software. More in the log.'
      : 'The greyed out ones need the OXIE16 Meter plugin on the drive of the MPC, in the version of this page. More in the log.', e = $('cl-set-why');
    if (e.textContent !== why) e.textContent = why;
  }
  function tempo(x) {
    if (!(x > 0) || !clip) { bar(); return; }
    x = Math.max(30, Math.min(300, Math.round(x * 50) / 50));
    clip.bpm = x; until.bpm = performance.now() + 1200; $('cl-bpm').value = x.toFixed(2); Live.mix(OP.tempo, 0, Math.round(x * 50));
  }
  function start(mixer) {
    if (M) return;
    M = mixer;
    const side = h('div', { id: 'cl-rows' }, h('button', { type: 'button', id: 'cl-stop', title: 'Stop all clips' }, 'Stop all'), h('button', { type: 'button', id: 'cl-more', title: 'Add a row at the end' }, '+ Row'));
    $('cl-grid').append(side);
    $('cl-stop').addEventListener('click', () => line('stopAll', 0));
    $('cl-more').addEventListener('click', () => { if (clip) line('insert', clip.rows, 1); });
    $('cl-config').addEventListener('click', settings);
    $('cl-met').addEventListener('click', () => { const on = !$('cl-met').classList.contains('on'); $('cl-met').classList.toggle('on', on); until[7] = performance.now() + 1200; Live.mix(OP.set, 7, on ? 1 : 0); });
    const q = $('cl-quant');
    q.append(...QUANT.map(([x, t]) => h('option', { value: String(x) }, 'Q: ' + t))); q.value = '';
    q.addEventListener('change', () => { const x = +q.value; q.blur(); if (clip) clip.q = x; until[9] = performance.now() + 1200; Live.mix(OP.set, 9, x); });
    const t = $('cl-bpm');
    t.addEventListener('focus', () => t.select());
    t.addEventListener('change', () => tempo(parseFloat(t.value.replace(',', '.'))));
    t.addEventListener('keydown', (ev) => { if (ev.key === 'Enter') t.blur(); if (ev.key === 'Escape') { bar(); t.blur(); } if (ev.key === 'ArrowUp' || ev.key === 'ArrowDown') { ev.preventDefault(); tempo((clip ? clip.bpm : 120) + (ev.key === 'ArrowUp' ? 1 : -1)); } });
    hands();
    Panel.start({ h, slot, reveal, here: mark, moved: () => window.dispatchEvent(new Event('resize')), act: (what, id, r) => {
      const x = cols.get(id) && cols.get(id).cells[r], d = $('cl-menu');
      if (!x || d.open) return;
      if (what === 'create') send('create', id, r); else if (what === 'window') send('window', id, r); else if (what === 'copy') copied = [id, r, x.name || label(r)];
      else if (what === 'paste') paste(id, r); else if (what === 'rename') { d.replaceChildren(); d.showModal(); rename(d, id, r, x.name); } else if (what === 'remove') { d.showModal(); remove(d, id, r, x.name); }
    }, sure: (text, more, name, f) => { const d = $('cl-menu'); if (!d.open) { ask2(d, text, more, name, f); d.showModal(); } } });
  }
  function slot(id, r) {                                      // for the panel
    const c = cols.get(id), x = c && c.cells[r];
    return { there: !!x && x.st > 1, name: x ? x.name : '', track: strips && strips.get(id) ? strips.get(id).title : '', rows, copied: !!copied };
  }
  let here = null;
  function mark(id, r) {                                      // the slot the panel shows
    const e = id === null || (id === 0 && !r) ? lines[r] : cols.get(id) && cols.get(id).cells[r] ? cols.get(id).cells[r].el : null;
    if (e === here) return;
    if (here) here.removeAttribute('data-here');
    if (e) e.setAttribute('data-here', '');
    here = e;
  }
  function reveal(id, r) { const e = id === null ? lines[r] : cols.get(id) && cols.get(id).cells[r] && cols.get(id).cells[r].el, box = $('mx-scroll'); if (!e) return; const y = r * pitch(), high = room() - pitch(); if (y < box.scrollTop) box.scrollTop = y; else if (y > box.scrollTop + high) box.scrollTop = y - high; }
  let org = '';
  function follow(always) {                                   // go where the MPC looks, when it moves
    if (!clip) return;
    const sig = clip.org.join();
    if (sig === org && !always) return;
    org = sig;
    const c = cols.get(clip.org[0]);
    $('mx-scroll').scrollTo({ left: c ? c.el.offsetLeft : 0, top: clip.org[1] * pitch() });
  }
  function reset() { clip = null; chosen = null; }                           // the page was closed or changed: no old picture
  function stop() { for (const id of ['cl-menu', 'cl-set']) $(id).close(); reset(); }

  window.Clips = { start, stop, take, ask, follow, reset, list: () => [...cols.values()].map((c) => c.el), there: () => !!clip };
})();
