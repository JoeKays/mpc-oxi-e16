// link.js -- the connection to the MPC: tools/live-web-server sends the picture that mixer/WebMixer.lua makes, docs/PROTOCOL.md "Mixer" describes it.
(function () {
  'use strict';
  const SILENT = 4000, KINDS = { xtd: 'Drum', xty: 'Keygroup', xtp: 'Plugin', xtm: 'MIDI', xtc: 'CV', xta: 'Audio' };   // KINDS in shared/newtrack.lua
  let es = null, onchange = () => {};
  const L = { data: null, at: 0, status: 'connecting' };     // status: connecting, on, lost
  // these were part of the page of OXIE16 once: what was set there stays
  try { for (const k of ['split', 'follow', 'panel']) { const x = localStorage.getItem('oxie16-' + k); if (x !== null && localStorage.getItem('webmixer-' + k) === null) localStorage.setItem('webmixer-' + k, x); } } catch (e) { /* private mode */ }

  function set(status) { if (status !== L.status) { L.status = status; if (status !== 'on') todo.clear(); onchange('status'); } }
  function connect() {
    if (es) es.close();
    es = new EventSource('api/events');
    es.onmessage = (ev) => {
      let d; try { d = JSON.parse(ev.data); } catch (e) { return; }
      if (!d || d.v !== 1) return;
      const first = !L.data; L.data = d;
      if (first) return;                                     // may be an old picture: only the next one proves that the MPC is there
      L.at = Date.now(); set('on'); onchange('data');
    };
    es.onerror = () => {
      if (es.readyState === 2) setTimeout(connect, 2000);
      set(L.at ? 'lost' : 'connecting');
    };
  }
  setInterval(() => { if (L.status === 'on' && Date.now() - L.at > SILENT) set('lost'); }, 500);

  // what is moved here while a request is under way goes with the next one, only the newest of each counts. Without a connection
  // nothing is kept: a button must not start something minutes later
  let todo = new Map(), busy = false;
  async function send() {
    if (busy || L.status !== 'on' || !todo.size) return;
    busy = true;
    const now = [...todo].slice(0, 60); now.forEach(([k]) => todo.delete(k));
    try { await fetch('api/do', { method: 'POST', body: now.map(([, x]) => x).join('\n') + '\n', headers: { 'Content-Type': 'text/plain' } }); await new Promise((r) => setTimeout(r, 15)); } catch (e) { todo = new Map(); }
    busy = false;
    send();
  }
  function mix(op, id, x) { if (L.status !== 'on') return; todo.set(op === 1 ? 1 : op * 1000 + id, op === 1 ? `=m1 ${id} ${x}` : `=m${op}.${id} ${x}`); send(); }

  async function list(what) { try { return await (await fetch(what)).json(); } catch (e) { return null; } }
  async function templates() {                               // the kinds of tracks there is a template of
    const have = await list('api/dir/templates');
    return have && Object.keys(KINDS).filter((e) => have.includes('track-template.' + e)).map((e) => KINDS[e]);
  }
  window.Live = Object.assign(L, { connect, mix, templates, ports: () => list('api/ports'), listen: (f) => { onchange = f; },
    there: async (app) => { const i = await list('../' + app + '/api/info'); return !!i && i.app === app; } });   // is this page on the MPC too?
})();
