// ---------- research: bookmarks, what they say, and a picture (#191 slice 3) ----------
//
// The five `/api/research` routes have existed since slice 1 and nothing a
// PERSON could press reached them. This is that screen: bookmark a page (the
// server archives it against link rot), fetch it again (a new VERSION of the
// same key, so earlier copies stay readable), forget it (the archived page is
// an ordinary document and stays), and see what the knowledge graph learned
// from it.
//
// THE DRAWING IS THE NOTE GRAPH'S `graphLayout`, NOT A SECOND ONE. One seeded,
// fixed-tick layout serves both pictures, so the determinism argument
// (ORG-13, RG-9) is made once. And for the same reason as there: nothing here
// animates, polls or schedules — #38's idle clock counts from the last request,
// and a picture that kept ticking would hold a session open.
//
// What a reader can act on is NAMED rather than shown as an empty list: no
// archived copy yet (fetch again), a page that is not theirs to read, and a
// page Index Knowledge has not read — each has a different remedy.
S.rs = { sel: null, ent: null, hops: 1 };

async function researchView(){
  const [r, kr] = await Promise.all([api('/api/research'), api('/api/research/refetch')]);
  if(!r.ok) return `<h2>${t('research')}</h2><div class="card"><p class="muted">${esc(r.json.error||'unavailable')}</p></div>`;
  return `<h2>${t('research')}</h2>
    <div class="card">
      <div class="muted" style="font-size:12px;margin-bottom:8px">${t('rs_hint')}</div>
      <div class="row" style="align-items:end">
        <div style="flex:2"><label>${t('rs_url')}</label><input id="rsurl" placeholder="https://"
          data-h-keydown="${H((el, ev) => sendKey(ev, rsCreate))}"></div>
        <div style="flex:1"><label>${t('rs_title')}</label><input id="rstitle"></div>
        <div style="flex:1"><label>${t('rs_note')}</label><input id="rsnote"></div>
        <div style="flex:none"><button class="btn" id="rsadd" data-h-click="${H(() => rsCreate())}">${t('rs_add')}</button></div>
      </div>
    </div>
    ${rsAskCard()}
    ${rsListHTML(r.json.sources || [])}
    ${kr.ok ? rsKeepCard(kr.json) : ''}
    <div id="rsdetail">${S.rs.sel ? await rsDetailHtml(S.rs.sel) : ''}</div>`;
}

// ---------- asking the bookmarks (#191, domain/research/ask.rkt) ----------
//
// The answer lands in its own element and asking never re-renders the tab: the
// question box and the add form above it are plain inputs, and CARD-2's rule is
// that a partial update is not a render pass. One send at a time (#174): the
// flag is the guard and the pending state, nothing awaits between the check and
// the set, and the `finally` is what stops one network error leaving the button
// dead. The question and the answer stay in `S` so a later tab render (a
// bookmark added, a re-fetch) shows them again rather than losing them.
function rsAskCard(){
  return `<div class="card" id="rsaskcard">
      <h3 style="margin:0 0 4px">${t('rs_ask')}</h3>
      <div class="muted" style="font-size:12px;margin-bottom:8px">${t('rs_askhint')}</div>
      <div class="row" style="align-items:end">
        <div style="flex:1"><textarea id="rsq" class="grow" rows="2" placeholder="${t('rs_askq')}"
          data-h-keydown="${H((el, ev) => sendKey(ev, rsAsk))}">${esc(S.rs.q || '')}</textarea></div>
        <div style="flex:none"><button class="btn" id="rsaskbtn" data-h-click="${H(() => rsAsk())}">${t('rs_askbtn')}</button></div>
      </div>
      ${rsAnsBox()}
    </div>`;
}

// A refusal's reason, said in words; the vocabulary is the server's closed one
// (RESEARCH-ASK-REASONS), and an unknown one falls back to saying nothing new.
const RS_ASK_REASON = {
  'unconfigured': 'rs_ask_unconfigured', 'empty': 'rs_ask_empty',
  'nothing-relevant': 'rs_ask_norel', 'no-model': 'rs_ask_nomodel',
  'uncited': 'rs_ask_uncited', 'unfocused': 'rs_ask_unfocused'
};

function rsSafeHref(u){ return (typeof u === 'string' && /^https?:\/\//i.test(u)) ? u : null; }

// One source line: the number the answer cites it by, the page, and the
// archived copy it was quoted from — the copy is the point, because the live
// page may have changed since.
function rsSourceHTML(c){
  const href = rsSafeHref(c.url);
  const name = esc(c.title && c.title !== 'null' ? c.title : c.url);
  const when = (typeof c.archived_epoch === 'number')
    ? `<span class="muted" style="font-size:12px"> — ${esc(tRaw('rs_archivedon').replace('{date}', new Date(c.archived_epoch*1000).toLocaleString()))}</span>` : '';
  const nums = (c.indices && c.indices.length) ? c.indices : (c.index ? [c.index] : []);
  return `<li>${nums.length ? `<b>${esc(nums.map(n => '[' + n + ']').join(' '))}</b> ` : ''}${
      href ? `<a href="${esc(href)}" target="_blank" rel="noopener noreferrer">${name}</a>` : name}${when}
    <button class="btn sm ghost" data-h-click="${H(() => kgOpenDoc(c.object_id))}">${t('rs_openpage')}</button>
    <div class="muted" style="font-size:12px;margin:2px 0 6px">${esc(c.excerpt || '')}</div></li>`;
}

function rsAnswerHTML(a){
  const reason = a.reason && a.reason !== 'null' ? a.reason : null;
  const note = reason && RS_ASK_REASON[reason] ? `<p class="muted" style="font-size:12px">${t(RS_ASK_REASON[reason])}</p>` : '';
  const answer = (typeof a.answer === 'string') ? `<p style="white-space:pre-wrap">${esc(a.answer)}</p>` : '';
  const invented = (a.invented_citations || []).length
    ? `<p class="muted" style="font-size:12px">${esc(tRaw('rs_askinvented').replace('{list}', a.invented_citations.join(', ')))}</p>` : '';
  // the cited sources when there are any; otherwise (no-model, unfocused) the
  // passages the answer would have been built from
  const list = (a.citations || []).length ? a.citations : (a.passages || []);
  const sources = list.length
    ? `<h4 style="margin:10px 0 6px">${t('rs_sources')}</h4><ul style="margin:0;padding-left:18px">${list.map(rsSourceHTML).join('')}</ul>` : '';
  return `${answer}${note}${invented}${sources}`;
}

function rsAnsBox(){ return `<div id="rsans">${S.rs.ans ? rsAnswerHTML(S.rs.ans) : ''}</div>`; }

async function rsAsk(){
  if(S.rsAsking) return;
  const q = val('rsq');
  if(!q) return;
  S.rsAsking = true;
  S.rs.q = q;
  const b = document.getElementById('rsaskbtn'); if(b){ b.disabled = true; b.textContent = tRaw('rs_asking'); }
  try {
    const r = await api('/api/research/ask', { method: 'POST', body: { question: q } });
    if(!r.ok){ toast(r.json.error || 'error'); return; }
    S.rs.ans = r.json;
    // a card slot, so the answer's own buttons are freed by the next swap (SWEEP-4)
    await cardSwap('rsans', async () => rsAnsBox());
  } finally {
    S.rsAsking = false;
    const b2 = document.getElementById('rsaskbtn'); if(b2){ b2.disabled = false; b2.textContent = tRaw('rs_askbtn'); }
  }
}

// #321: the bookmark list is its own card, so a write swaps it and leaves the
// form, the keep-current card and the detail panel alone.
function rsListHTML(src){
  const rows = src.map(s => `<tr>
      <td><b>${esc(s.title && s.title !== 'null' ? s.title : s.url)}</b>
        <div class="muted mono" style="font-size:12px">${esc(s.url)}</div>
        ${s.note && s.note !== 'null' ? `<div class="muted" style="font-size:12px">${esc(s.note)}</div>` : ''}</td>
      <td>${s.archived ? `<span class="badge run">${t('rs_archived')}</span>`
                       : `<span class="badge bad">${t('rs_notarchived')}</span>`}
        ${s.last_error && s.last_error !== 'null' ? `<div class="muted" style="font-size:12px" title="${esc(s.last_error)}">${t('rs_lasterror')}</div>` : ''}</td>
      <td>${jobWhen({ created_epoch: s.last_ok_epoch })}</td>
      <td>${s.cited_by === undefined ? '' : (s.cited_by
            ? `<span class="badge">${esc(s.cited_by)}</span>`
            : `<span class="muted" style="font-size:12px">${t('rs_uncited')}</span>`)}</td>
      <td style="white-space:nowrap">
        <button class="btn sm ghost" data-h-click="${H(() => rsOpen(s.id))}">${t('details')}</button>
        <button class="btn sm ghost" data-h-click="${H(() => rsFetch(s.id))}">${t('rs_refetch')}</button>
        ${s.archived ? `<button class="btn sm ghost" data-h-click="${H(() => kgOpenDoc(s.object_id))}">${t('rs_openpage')}</button>` : ''}
        <button class="btn sm bad" data-h-click="${H(() => rsDelete(s.id))}">${t('del')}</button></td></tr>`).join('');
  return `<div class="card" id="rslist" style="margin-top:14px">${src.length
        ? `<table><thead><tr><th>${t('rs_page')}</th><th>${t('rs_state')}</th><th>${t('rs_lastok')}</th><th>${t('rs_notes')}</th><th></th></tr></thead><tbody>${rows}</tbody></table>`
        : `<p class="muted">${t('rs_none')}</p>`}</div>`;
}
// The list, then the detail panel for the selected bookmark (cleared when there
// is none). Falls back to a tab render when the list is not on screen.
async function rsRefresh(){
  const ok = await cardSwap('rslist', async () => {
    const r = await api('/api/research');
    return r.ok ? rsListHTML(r.json.sources || []) : null;
  });
  if(!ok) return renderTab();
  await cardSwap('rsdetail', async () =>
    `<div id="rsdetail">${S.rs.sel ? await rsDetailHtml(S.rs.sel) : ''}</div>`);
}

// ---------- keeping bookmarks current (RG-12) ----------
//
// The timer has been settable over HTTP since RG-12 and nothing a person could
// press reached it. Reading the setting needs `research:use`; changing it needs
// `jobs:schedule`, so a member sees the state and an admin gets the control.
// The intervals offered are the ones at or above the floor the SERVER reports,
// and a stored interval that is not one of them is shown as itself rather than
// rounded to the nearest choice.
const RS_KEEP = [[3600, 'rs_keephour'], [21600, 'rs_keepsix'], [86400, 'rs_keepday'], [604800, 'rs_keepweek']];

function rsKeepCard(c){
  const can = canPerm('jobs:schedule');
  const cur = c.enabled ? c.every_seconds : 0;
  const offered = RS_KEEP.filter(o => o[0] >= (c.min_seconds || 0));
  const opt = (v, label) => `<option value="${v}"${v === cur ? ' selected' : ''}>${label}</option>`;
  const options = opt(0, t('rs_keepoff'))
    + offered.map(o => opt(o[0], t(o[1]))).join('')
    + (cur && !offered.some(o => o[0] === cur)
        ? opt(cur, esc(tRaw('rs_keepother').replace('{n}', cur))) : '');
  const now = Math.floor(Date.now() / 1000);
  const next = c.enabled && typeof c.next_run_epoch === 'number'
    ? `<span class="muted" title="${esc(new Date(c.next_run_epoch * 1000).toLocaleString())}">${
        esc(tRaw('rs_keepin').replace('{age}', wkAge(c.next_run_epoch - now)))}</span>`
    : `<span class="muted">–</span>`;
  return `<div class="card" id="rskeep" style="margin-top:14px">
    <h3 style="margin:0 0 4px">${t('rs_keep')}</h3>
    <div class="muted" style="font-size:12px;margin-bottom:8px">${
      esc(tRaw('rs_keephint').replace('{batch}', c.batch))}</div>
    <div class="row" style="align-items:end">
      <div style="flex:1"><label>${t('rs_keepevery')}</label>
        <select id="rskeepsel"${can ? '' : ' disabled'} data-h-change="${H(el => rsKeepSet(el.value))}">${options}</select></div>
      <div style="flex:1"><label>${t('rs_keepnext')}</label><div id="rskeepnext">${next}</div></div>
      <div style="flex:1"><label>${t('rs_keeplast')}</label><div>${
        jobWhen({ created_epoch: c.enabled ? c.last_run_epoch : null })}</div></div>
    </div>
    ${can ? '' : `<div class="muted" style="font-size:12px;margin-top:6px">${t('rs_keepadmin')}</div>`}
  </div>`;
}

// A change SWAPS THE CARD, not the tab (NPG-10's rule): the create form above
// holds a URL somebody may be typing. A refusal repaints the card from the
// server too, so the select never shows a setting that did not take.
async function rsKeepSet(v){
  const n = parseInt(v, 10);
  const r = await api('/api/research/refetch', { method: 'PUT', body: { every_seconds: n > 0 ? n : null } });
  toast(r.ok ? tRaw('rs_keepsaved') : (r.json.error || 'error'), r.ok);
  await cardSwap('rskeep', async () => {
    const c = r.ok ? r : await api('/api/research/refetch');
    return c.ok ? rsKeepCard(c.json) : null;
  });
}

// ONE send, #174's shape: the flag is the guard and the pending state, and
// nothing awaits between the check and the set. A create FETCHES the page, so
// it is slow enough for a second press to land.
async function rsCreate(){
  if(S.rsSending) return;
  const url = val('rsurl');
  if(!url) return;
  S.rsSending = true;
  const b = document.getElementById('rsadd'); if(b) b.disabled = true;
  try {
    const r = await api('/api/research', { method: 'POST',
      body: { url, title: val('rstitle') || undefined, note: val('rsnote') || undefined } });
    if(!r.ok){ toast(r.json.error || 'error'); return; }
    const f = r.json.fetched || {};
    toast(f.ok === false ? tRaw('rs_fetchfailed') : tRaw('created'), f.ok !== false);
    S.rs.sel = r.json.source ? r.json.source.id : (r.json.id || null);
    S.rs.ent = null;
    for (const id of ['rsurl', 'rstitle', 'rsnote']) { const el = document.getElementById(id); if(el) el.value = ''; }
    await rsRefresh();
  } finally {
    S.rsSending = false;
    const b2 = document.getElementById('rsadd'); if(b2) b2.disabled = false;
  }
}

async function rsFetch(id){
  const r = await api('/api/research/' + encodeURIComponent(id) + '/fetch', { method: 'POST' });
  if(!r.ok){ toast(r.json.error || 'error'); return; }
  const f = r.json.fetched || {};
  toast(!f.ok ? tRaw('rs_fetchfailed') : (f.unchanged ? tRaw('rs_unchanged') : tRaw('rs_newversion')), !!f.ok);
  rsRefresh();
}

async function rsDelete(id){
  if(!confirm(tRaw('rs_delconfirm'))) return;
  const r = await api('/api/research/' + encodeURIComponent(id), { method: 'DELETE' });
  if(!r.ok){ toast(r.json.error || 'error'); return; }
  toast(tRaw('deleted'), true);
  if(S.rs.sel === id){ S.rs.sel = null; S.rs.ent = null; }
  rsRefresh();
}

async function rsOpen(id){
  S.rs.sel = id; S.rs.ent = null; S.rs.hops = 1;
  const el = document.getElementById('rsdetail');
  if(el){ el.innerHTML = await rsDetailHtml(id); revealEl('rsdetail'); }
}

// Which remedy, in words. An empty list is never left to speak for itself.
function rsEntitiesNote(r){
  if(r.reason === 'not-archived') return t('rs_notarchivedhint');
  if(r.reason === 'unreadable') return t('rs_unreadable');
  if(!(r.entities || []).length) return r.extracted ? t('rs_noentities') : t('rs_unread');
  if(!r.extracted) return t('rs_stale');
  return '';
}

async function rsDetailHtml(id){
  const [sr, er, nr] = await Promise.all([
    api('/api/research/' + encodeURIComponent(id)),
    api('/api/research/' + encodeURIComponent(id) + '/entities'),
    api('/api/research/' + encodeURIComponent(id) + '/notes')]);
  if(!sr.ok) return `<div class="card" style="margin-top:14px"><p class="muted">${esc(sr.json.error || 'not found')}</p></div>`;
  const s = sr.json, ents = er.ok ? er.json : { entities: [], reason: 'unreadable' };
  const note = rsEntitiesNote(ents);
  const list = (ents.entities || []).map(e => `<tr>
      <td><a href="#" data-h-click="${H(() => { rsGraph(e.id); return false; })}">${esc(e.name)}</a></td>
      <td><span class="badge">${esc(e.type)}</span></td>
      <td class="muted">${esc(e.mention_count)}</td></tr>`).join('');
  return `<div class="card" style="margin-top:14px">
    <div class="row" style="justify-content:space-between;align-items:center">
      <h3 style="margin:0">${esc(s.title && s.title !== 'null' ? s.title : s.url)}</h3>
      <div style="flex:none"><button class="btn sm ghost" data-h-click="${H(() => rsClose())}">${t('close')}</button></div></div>
    <div class="muted mono" style="font-size:12px">${esc(s.url_canon)}</div>
    <p class="muted" style="font-size:12px;margin:6px 0 0">${esc(tRaw('rs_fetches').replace('{n}', s.fetches))}
      ${s.content_type && s.content_type !== 'null' ? ` · <span class="mono">${esc(s.content_type)}</span>` : ''}</p>
    ${nr.ok ? citedByHTML(nr.json.notes, tRaw('rs_citedby'),
        tRaw('rs_nocites').replace('{link}', '[[bookmark:' + s.url + ']]')) : ''}
    <h4 style="margin:12px 0 6px">${t('rs_entities')}</h4>
    ${note ? `<p class="muted" id="rsentnote">${esc(note)}</p>` : ''}
    ${list ? `<table id="rsents"><thead><tr><th>${t('kg_entity')}</th><th>${t('kg_type')}</th><th>${t('kg_mentions')}</th></tr></thead><tbody>${list}</tbody></table>` : ''}
    <div id="rsgraph">${S.rs.ent ? await rsGraphHtml(S.rs.ent) : ''}</div>
  </div>`;
}

function rsClose(){ S.rs.sel = null; S.rs.ent = null; const el = document.getElementById('rsdetail'); if(el) el.innerHTML = ''; }

// A graph change SWAPS THE GRAPH, not the tab (NPG-10's rule): `renderTab()`
// paints a placeholder and would throw away a URL somebody was typing into the
// create field above.
async function rsGraphSwap(){
  const el = document.getElementById('rsgraph');
  if(!el) return;
  el.innerHTML = S.rs.ent ? await rsGraphHtml(S.rs.ent) : '';
}
function rsGraph(id){ S.rs.ent = id; S.rs.hops = 1; rsGraphSwap(); }
function rsSetHops(v){ const n = parseInt(v, 10); S.rs.hops = (n === 2) ? 2 : 1; rsGraphSwap(); }

async function rsGraphHtml(id){
  return entityGraphCard(id, { hops: S.rs.hops, cardId: 'rsgraphcard', svgId: 'rssvg',
    onHops: rsSetHops, onClose: () => { S.rs.ent = null; rsGraphSwap(); }, onNode: rsGraph });
}

// ONE card for an entity's neighbourhood, with two askers: a bookmark's
// entities here and the Knowledge tab's entity view (13-kg.js). Each asker
// says what a hops change, a close and a node press do, because each swaps its
// own region (NPG-10) and refocuses its own way.
async function entityGraphCard(id, o){
  const r = await api('/api/kg/entities/' + encodeURIComponent(id) + '/graph?hops=' + o.hops);
  if(!r.ok) return `<p class="muted">${esc(r.json.error || 'not found')}</p>`;
  const G = r.json, focus = (G.nodes || []).find(n => n.focus) || {};
  const sel = [1, 2].map(d => `<option value="${d}"${d === o.hops ? ' selected' : ''}>${d}</option>`).join('');
  return `<div class="card" id="${o.cardId}" style="margin-top:12px">
    <div class="row" style="gap:8px;align-items:flex-end">
      <div style="flex:1"><h4 style="margin:0">${esc(tRaw('rs_graph').replace('{n}', focus.name || ''))}</h4></div>
      <div style="flex:none"><label>${t('rs_hops')}</label>
        <select data-h-change="${H(el => o.onHops(el.value))}">${sel}</select></div>
      ${o.onClose ? `<div style="flex:none"><button class="btn sm ghost" data-h-click="${H(() => o.onClose())}">${t('close')}</button></div>` : ''}
    </div>
    <p class="muted" style="font-size:12px;margin:6px 0 0">${esc(tRaw('rs_graphcount')
      .replace('{n}', (G.nodes || []).length).replace('{e}', (G.edges || []).length))}</p>
    ${G.truncated ? `<p class="muted" style="font-size:12px">${esc(tRaw('rs_truncated').replace('{cap}', G.cap))}</p>` : ''}
    ${entityGraphSVG(G, o.onNode, o.svgId)}</div>`;
}

// The drawing. With d3 loaded it is a FORCE-DIRECTED TREE (21-forcetree.js):
// laid out once, synchronously, and draggable once it is on the page. Without
// d3 it falls back to the note graph's seeded, fixed-tick `graphLayout(nodes, edges)`.
// Either way the classes are the note graph's, so both pictures read alike. A
// node REFOCUSES the picture on that entity (`onNode`, which each asker
// supplies); the focus itself has nothing to do, so it offers nothing.
function entityGraphSVG(G, onNode = rsGraph, svgId = 'rssvg', label = null){
  const nodes = (G.nodes || []).map(n => ({ id: n.id, title: n.name, type: n.type, focus: n.focus }));
  const edges = G.edges || [];
  if(!nodes.length) return '';
  const deg = {};
  for(const e of edges){ deg[e.from] = (deg[e.from] || 0) + 1; deg[e.to] = (deg[e.to] || 0) + 1; }
  const aria = esc(label != null ? label : tRaw('rs_graph').replace('{n}', (nodes.find(n => n.focus) || {}).title || ''));
  const force = forceTreeAvailable();
  const ft = force ? forceTreeLayout(nodes, edges) : null;
  const laid = force ? ft.laid : graphLayout(nodes, edges);
  const at = {};
  laid.forEach((p, i) => { at[p.node.id] = Object.assign({ i }, p); });
  const lines = edges.map((e, k) => {
    const a = at[e.from], b = at[e.to];
    if(!a || !b) return '';
    const cls = force && !ft.tree.has(k) ? 'ng-edge ft-edge-x' : 'ng-edge';
    return `<line x1="${a.x}" y1="${a.y}" x2="${b.x}" y2="${b.y}" class="${cls}" data-a="${a.i}" data-b="${b.i}"><title>${esc(a.node.title + ' ' + e.predicate + ' ' + b.node.title)}</title></line>`;
  }).join('');
  const dots = laid.map((p, i) => {
    const nd = p.node;
    const r = force ? Math.min(11, 4.5 + Math.sqrt(deg[nd.id] || 0) * 1.8) : Math.min(13, 5 + Math.sqrt(deg[nd.id] || 0) * 2.4);
    const full = `${nd.title} (${nd.type})`;
    const shape = force && !nd.focus && p.kids > 0 ? 'ng-node ft-branch' : 'ng-node';
    // with d3 the group carries the position, so a drag moves one attribute
    const pos = force ? ` transform="translate(${p.x},${p.y})"` : '';
    const cx = force ? 0 : p.x, cy = force ? 0 : p.y;
    const dot = `<circle cx="${cx}" cy="${cy}" r="${r}" class="${shape}${nd.focus ? ' ng-focus' : ''}"><title>${esc(full)}</title></circle>`;
    const text = `<text x="${cx}" y="${cy + r + 11}" class="ng-label">${esc(graphLabel(nd.title))}</text>`;
    return nd.focus
      ? `<g class="ng-g" data-i="${i}"${pos}>${dot}${text}</g>`
      : `<g class="ng-g ng-click" data-i="${i}"${pos} data-h-click="${H(() => onNode(nd.id))}" role="button" tabindex="0" aria-label="${esc(full)}">${dot}${text}</g>`;
  }).join('');
  if(force) ftRemember(svgId, ft.sim, ft.simNodes);
  const box = force ? ft.view.join(' ') : `0 0 ${GRAPH_W} ${GRAPH_H}`;
  return `<svg class="ng-svg${force ? ' kg-force' : ''}" id="${svgId}" viewBox="${box}" role="img"
      aria-label="${aria}">${lines}${dots}</svg>`;
}
