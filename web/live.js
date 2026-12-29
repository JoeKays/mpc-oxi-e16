// live.js -- the connection to the MPC: what the E16 shows right now (tools/mpcweb sends it, S.web in
// OXIE16.lua makes it, docs/PROTOCOL.md "Live view" describes it). Knows nothing about the page.
(function () {
  'use strict';
  const C = window.Core, KEY = 'oxie16-mpc', PORT = 8616, APP = '/oxie16', SILENT = 4000;
  const NAMES = ['SEND B1', 'SEND B2', 'SEND B3', 'SEND B4', 'SEND 1', 'SEND 2', 'SEND 3', 'SEND 4', 'PAN', 'PAN B', 'PROJECT 1', 'PROJECT 2', 'VOLUME', 'VOLUME B', 'TRACK', 'Q-LINK'];
  const SCALES = ['pct', 'db', 'pan', 'none'], ALIGN = ['left', 'center', 'right'], MODES = { 4: 'Project 1', 5: 'Track', 12: 'Project 2', 15: 'Screen' };
  const DARK = Array(16).fill([0, 0, 0]);
  let es = null, onchange = () => {}, base = '';
  const L = { data: null, at: 0, status: 'off', onMpc: false, address: '' };   // status: off, connecting, on, lost
  try { L.address = localStorage.getItem(KEY) || ''; } catch (e) { /* private mode */ }

  function url(address) {                                    // "192.168.1.20", "mpc.local:8616", "http://..." -> the server
    let a = address.trim().replace(/^https?:\/\//i, '').replace(/\/.*$/, '');
    if (!a) return '';
    if (!/:\d+$/.test(a)) a += ':' + PORT;
    return /^[\w.\-:[\]]+$/.test(a) ? 'http://' + a : '';
  }
  function set(status) { if (status !== L.status) { L.status = status; onchange('status'); } }
  function close() { if (es) es.close(); es = null; L.data = null; L.at = 0; set('off'); }
  function connect(address) {                                // no address: the page itself came from the MPC
    const b = address === undefined ? '' : url(address);
    if (address !== undefined && !b) return false;
    close();
    base = b;
    if (address !== undefined) { L.address = address.trim(); try { localStorage.setItem(KEY, L.address); } catch (e) { /* private mode */ } }
    set('connecting');
    es = new EventSource(base + APP + '/api/events');
    es.onmessage = (ev) => {
      let d; try { d = JSON.parse(ev.data); } catch (e) { return; }
      if (!d || d.v !== 1 || !Array.isArray(d.cells)) return;
      const page = !L.data || L.data.page !== d.page;
      const first = !L.data; L.data = d;
      if (first) { L.at = 0; onchange('page'); return; }     // may be an old picture: only the next one proves that the MPC is there
      L.at = Date.now(); set('on'); onchange(page ? 'page' : 'data');
    };
    es.onerror = () => {
      if (es && es.readyState === 2) { const again = es; setTimeout(() => { if (es === again) connect(address); }, 2000); }
      set(L.at || L.status === 'lost' ? 'lost' : 'connecting');
    };
    return true;
  }
  setInterval(() => { if (L.status === 'on' && Date.now() - L.at > SILENT) set('lost'); }, 500);

  const rgb = (c) => [c >> 16 & 255, c >> 8 & 255, c & 255];
  function cell(e16) {                                       // { text, leds, info } like Core.cell
    const c = L.status === 'on' && L.data.on && L.data.cells[e16];
    if (!c || c.k === 'dark') return { text: '    ', leds: DARK, info: '' };
    if (c.k === 'q') {
      if (!c.l.trim()) return { text: '    ', leds: DARK, info: 'Q' + c.q };
      return { text: c.m && c.t.trim() ? c.t : c.l, leds: C.ledRing({ value: c.x, scale: 'pct', rgb: rgb(c.c) }), info: 'Q' + c.q };
    }
    const scale = SCALES[c.s & 3];
    return { text: c.m && scale !== 'none' ? C.valueText(scale, c.x) : c.l, info: '',
      leds: c.c ? C.ledRing({ value: c.x, scale: scale === 'pan' ? 'pan' : 'pct', rgb: rgb(c.c), valueLed: !!(c.s & 4), meter: !!(c.s & 8), vu: c.u || 0, turning: !!c.m }) : DARK };
  }
  function title() {
    const d = L.data;
    if (L.status === 'off') return 'NOT CONNECTED';
    if (L.status !== 'on') return L.status === 'lost' ? 'NO DATA' : 'CONNECTING';
    if (!d.on) return 'E16 NOT CONNECTED';
    const mark = d.map ? '' : ['', 'M ', 'T ', 'TM '][d.rec & 3];
    let t = d.t || NAMES[d.page - 1] || '';
    if (d.tk != null && t.includes('\u0001')) { const c = d.cells[d.tk]; t = t.replace('\u0001', () => C.valueText(SCALES[c.s & 3], c.x).trim()); }
    return (mark + t).slice(0, 24);
  }
  // hands on the MPC: what is turned here while a request is under way goes with the next one
  let turns = new Map(), acts = [], mixes = new Map(), busy = false;
  async function send() {
    if (busy || L.status !== 'on' || (!turns.size && !acts.length && !mixes.size)) return;
    busy = true;
    const body = [...[...turns].map(([k, n]) => `+${k & 1 ? 'f' : 't'}${k >> 1} ${n}`), ...acts.splice(0, 8), ...[...mixes.values()].slice(0, 60)].join('\n') + '\n';
    turns = new Map(); [...mixes.keys()].slice(0, 60).forEach((k) => mixes.delete(k));
    try { await fetch(base + APP + '/api/do', { method: 'POST', body, headers: { 'Content-Type': 'text/plain' } }); await new Promise((r) => setTimeout(r, 15)); } catch (e) { acts = []; turns = new Map(); mixes = new Map(); }
    busy = false;
    send();
  }
  function turn(e16, n, fine) { const k = e16 * 2 + (fine ? 1 : 0); turns.set(k, (turns.get(k) || 0) + n); send(); }
  function act(what, n) { acts.push(`!${what} ${n}`); send(); }

  function mix(op, id, x) { mixes.set(op === 1 ? 1 : op * 1000 + id, op === 1 ? `=m1 ${id} ${x}` : `=m${op}.${id} ${x}`); send(); }   // the mixer: only the newest of each counts

  async function list(what) { try { return await (await fetch(base + what)).json(); } catch (e) { return null; } }
  const KINDS = { xtd: 'Drum', xty: 'Keygroup', xtp: 'Plugin', xtm: 'MIDI', xtc: 'CV', xta: 'Audio' };   // KINDS in OXIE16.lua
  const ports = () => list(APP + '/api/ports');
  async function templates() {                               // the kinds of tracks there is a template of
    const have = await list(APP + '/api/dir/templates');
    return have && Object.keys(KINDS).filter((e) => have.includes('track-template.' + e)).map((e) => KINDS[e]);
  }

  window.Live = Object.assign(L, { ports, templates, connect, close, turn, act, mix, cell, title, url, listen: (f) => { onchange = f; },
    align: () => ALIGN[L.data && L.data.al] || 'left', mode: () => (L.data && MODES[L.data.mode]) || '',
    qlinks: () => (L.status === 'on' ? L.data.q : []),
    recognized: () => (L.status === 'on' && L.data.lay) || '', number: () => (L.data && L.data.mode) || 15,
    where: () => (L.onMpc ? '' : L.address ? url(L.address) || null : null),   // null = no MPC known
    async load(kind) {                                       // kind: mapping, qlinks -> { text, etag }, text null = the MPC has none yet
      const r = await fetch(L.where() + APP + '/api/file/' + kind, { cache: 'no-store' });
      if (r.status === 404) {
        const i = await fetch(L.where() + APP + '/api/info').then((x) => (x.ok ? x.json() : {}));
        if (!(i.api >= 1)) throw new Error('the version on the MPC is too old, run its installer again');
        return { text: null, etag: '' };
      }
      if (!r.ok) throw new Error(await r.text());
      return { text: await r.text(), etag: r.headers.get('ETag') };
    },
    async store(kind, text, etag) {                                // -> the new etag, null = the file on the MPC is not the one with this etag
      const r = await fetch(L.where() + APP + '/api/file/' + kind, { method: 'PUT', body: text, headers: Object.assign({ 'Content-Type': 'application/json' }, etag ? { 'If-Match': etag } : { 'If-None-Match': '*' }) });
      if (r.status === 412) return null;
      if (r.status === 405 || r.status === 404) throw new Error('the version on the MPC is too old, run its installer again');
      if (!r.ok) throw new Error(r.status === 413 ? 'the mapping is too big' : await r.text());
      return r.headers.get('ETag');
    },
    detect: () => (/^http/.test(location.protocol) ? fetch('api/info').then((r) => r.json()).then((i) => { L.onMpc = i.app === 'oxie16'; return L.onMpc; }).catch(() => false) : Promise.resolve(false)) });
})();
