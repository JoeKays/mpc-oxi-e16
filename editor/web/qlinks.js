// qlinks.js -- Q-Link layouts (qlinks.json): which screen of the MPC is it, and what goes where on the E16.
// The same rules as modular_track_name_matching/qmatch.lua, which runs on the MPC; tests/test_qlinks.js compares
// the two. Knows nothing about the page.
(function (root) {
  'use strict';
  const MODES = { screen: 'Screen', project1: 'Project 1', project2: 'Project 2', track: 'Track' };
  const NUMBER = { 4: 'project1', 5: 'track', 12: 'project2', 15: 'screen' };
  const ALL = [...Array(16).keys()], HEX = /^#[0-9a-f]{6}$/i;
  const trim = (s) => String(s == null ? '' : s).replace(/^[ \t\n\v\f\r]+|[ \t\n\v\f\r]+$/g, '');

  function unscope(s) {                                      // "Audio 004 (Model)" -> "Model"
    s = trim(s);
    if (!s.endsWith(')')) return s;
    let depth = 0;
    for (let i = s.length - 1; i >= 0; i--) {
      if (s[i] === ')') depth++; else if (s[i] === '(' && --depth === 0) {
        const a = s.slice(0, i), b = s.slice(i + 1, -1);
        return /[A-Za-z]/.test(a) && /[A-Za-z]/.test(b) ? trim(b) : s;
      }
    }
    return s;
  }
  const norm = (s) => unscope(s).replace(/[^A-Za-z0-9]/g, '').toUpperCase();
  const keysOf = (names) => ALL.map((i) => norm(names && names[i]));
  const modeOf = (L) => L.mode || 'screen';
  const anchors = (L) => (L.match && L.match.anchors) || [];

  function empty() { return { format: 'oxie16-qlayout', version: 1, pages: [] }; }
  function normalize(j) {
    if (!j || j.format !== 'oxie16-qlayout') throw new Error('this is not a Q-Link layout file');
    if (j.version !== 1) throw new Error('it was made by a newer version');
    if (!Array.isArray(j.pages)) throw new Error('it has no layouts');
    const q = Object.assign({}, j, { pages: [] }), ids = new Set();
    for (const p of j.pages) {
      if (!p || typeof p !== 'object' || !MODES[modeOf(p)] || !Array.isArray(p.slots || [])) continue;
      const L = Object.assign({}, p, { slots: (p.slots || []).filter((s) => s && typeof s === 'object') });
      if (typeof L.id !== 'string' || !L.id || ids.has(L.id)) L.id = freeId(ids);
      ids.add(L.id);
      if (anchors(L).some((a) => !a || !norm(a.name)) || (!anchors(L).length && modeOf(L) === 'screen')) continue;
      q.pages.push(L);
    }
    return q;
  }
  function freeId(ids) { let n = 1; while (ids.has('q' + n)) n++; return 'q' + n; }

  // ---------------------------------------------------------------- which layout
  function score(q, L, keys) {
    const m = L.match || {}, list = anchors(L), has = (k) => keys.includes(k);
    if (keys.filter(Boolean).length < (m.min_assigned || 0) || (m.exclude || []).some((x) => has(norm(x)))) return null;
    let found = list.filter((a) => (a.at != null ? keys[a.at] === norm(a.name) : has(norm(a.name)))).length;
    if ((m.require || 'all') === 'all' && found < list.length) return null;
    if (!list.length && modeOf(L) !== 'screen') found = 1; else if (!found) return null;
    const by = (L.slots || []).filter((s) => s.from && s.from.index == null && s.from.name).map((s) => norm(s.from.name));
    return [found / Math.max(1, list.length), list.length, L.priority || 0, by.length ? by.filter(has).length / by.length : 0, -q.pages.indexOf(L)];
  }
  function best(q, names, mode) {
    const keys = keysOf(names);
    if (!keys.some(Boolean)) return null;
    let win = null, top = null;
    for (const L of q.pages) {
      const s = modeOf(L) === mode && score(q, L, keys);
      if (!s) continue;
      const d = top ? s.map((x, i) => x - top[i]).find((x) => x) : 1;
      if (d > 0) { win = L; top = s; }
    }
    return win;
  }
  function clash(q, L) {                                     // the other layout that wins on the screen L was made for
    if (!L.names) return null;
    const w = best(q, L.names, modeOf(L));
    return w && w !== L ? w : null;
  }
  function suggest(L, other) {                               // a Q-Link that tells the two apart, -1 = none
    const a = keysOf(L.names), b = keysOf(other.names);
    return ALL.findIndex((i) => a[i] && a[i] !== b[i] && !isAnchor(L, i));
  }
  const anchorAt = (L, i) => anchors(L).findIndex((a) => (a.at != null ? a.at === i : norm(a.name) === norm(L.names && L.names[i])));
  const isAnchor = (L, i) => anchorAt(L, i) >= 0;
  function setAnchor(L, i, on, name) {                       // false = not possible
    const k = anchorAt(L, i), list = anchors(L);
    if (on === (k >= 0)) return true;
    if (on ? list.length >= 4 || !norm(name) : list.length <= (modeOf(L) === 'screen' ? 1 : 0)) return false;
    L.match = Object.assign({}, L.match, { anchors: on ? [...list, { name: trim(name), at: i }].sort((a, b) => (a.at || 0) - (b.at || 0)) : list.filter((_, x) => x !== k) });
    return true;
  }
  function differ(L, names) {                                // how many Q-Links are not the ones L was made for
    const a = keysOf(L.names), b = keysOf(names);
    return L.names ? ALL.filter((i) => a[i] !== b[i]).length : 0;
  }

  function create(q, names, mode) {
    const have = ALL.filter((i) => norm(names[i])), first = [0, 1].every((i) => have.includes(i)) ? [0, 1] : have.slice(0, 2);
    if (!first.length) return null;
    const L = { id: freeId(new Set(q.pages.map((p) => p.id))), title: first.map((i) => unscope(names[i])).join(' / ').slice(0, 40), mode,
      match: { anchors: first.map((i) => ({ name: trim(names[i]), at: i })) }, names: ALL.map((i) => trim(names[i])), slots: [] };
    q.pages.push(L);
    for (let w; (w = clash(q, L));) { const i = suggest(L, w); if (i < 0 || !setAnchor(L, i, true, L.names[i])) break; }
    return L;
  }

  // ---------------------------------------------------------------- what goes where: always all 16, each Q-Link once
  function places(L, names) {                                // -> [{ src, label, color, hidden }], src = Q-Link 0..15
    const out = ALL.map(() => null), used = new Set(), keys = keysOf(names || (L && L.names));
    if (L) {
      L.slots.forEach((s, n) => {
        const e = s.e16 != null ? s.e16 : n, f = s.from;
        if (!(e >= 0 && e < 16) || out[e]) return;
        let src = !f ? e : f.index != null ? f.index : -1;
        if (f && f.index == null && f.name) { const all = ALL.filter((i) => keys[i] === norm(f.name)); src = all.length >= (f.nth || 1) ? all[(f.nth || 1) - 1] : -1; }
        if (!(src >= 0 && src < 16) || used.has(src)) src = -1;
        used.add(src);
        out[e] = { src, label: s.label || '', color: s.color || '', hidden: !!s.hidden || src < 0 };
      });
    }
    ALL.forEach((i) => { if (!out[i]) { const free = !used.has(i); out[i] = { src: free ? i : -1, label: '', color: '', hidden: !free }; if (free) used.add(i); } });
    const rest = ALL.filter((i) => !used.has(i));
    out.forEach((p) => { if (p.src < 0) p.src = rest.shift(); });
    return out;
  }
  function setPlaces(L, pl) {
    L.slots = pl.map((p, e16) => (p.src === e16 && !p.label && !p.color && !p.hidden ? null
      : Object.assign({ e16, from: { index: p.src } }, p.label && { label: p.label }, p.color && { color: p.color }, p.hidden && { hidden: true }))).filter(Boolean);
  }
  function swap(L, a, b, names) { const pl = places(L, names); [pl[a], pl[b]] = [pl[b], pl[a]]; setPlaces(L, pl); }
  function change(L, e16, what, names) {                     // label and color belong to the parameter that is there now
    const pl = places(L, names); Object.assign(pl[e16], what); setPlaces(L, pl);
    const n = names && trim(names[pl[e16].src]);
    if (n && L.names && ('label' in what || 'color' in what)) L.names[pl[e16].src] = n;
  }
  const colorOf = (q, c) => (HEX.test(c) ? c : (q.colors && HEX.test(q.colors[c]) && q.colors[c]) || '');
  const looks = (L, src, names) => { const w = norm(L && L.names && L.names[src]); return !w || w === norm(names[src]); };   // is it still the parameter with that label

  const api = { MODES, NUMBER, norm, unscope, empty, normalize, best, clash, suggest, isAnchor, setAnchor, anchors, modeOf, differ, create, places, setPlaces, swap, change, colorOf, looks };
  if (typeof module !== 'undefined' && module.exports) module.exports = api; else root.QLay = api;
})(typeof window !== 'undefined' ? window : this);
