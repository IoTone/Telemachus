// ---------- knowledge graph (slice 61) ----------
// Lists with citations, no graph library (KG-6): an entity browser, and for one
// entity its relations and every mention with a link to the document. Everything
// shown passed the mention rule server-side.
//
// The entity view also DRAWS the entity's neighbourhood, with the Research tab's
// card (`entityGraphCard`, 22-research.js) and so the note graph's layout. It is
// on by default and can be hidden; the choice is a per-viewer convenience, so it
// lives in localStorage, wrapped, and a failure there means "shown".
S.kg={q:'',type:'',sel:null,hops:1,graph:kgGraphPref()};
function kgGraphPref(){ try { return localStorage.getItem('tmx_kggraph') !== 'off'; } catch (e) { return true; } }
async function knowledgeView(){
  const r=await api('/api/kg/entities?q='+encodeURIComponent(S.kg.q)+'&type='+encodeURIComponent(S.kg.type));
  if(!r.ok) return `<h2>${t('knowledge')}</h2><div class="card"><p class="muted">${esc(r.json.error||'unavailable')}</p></div>`;
  const ents=r.json.entities||[], st=r.json.stats||{}, types=r.json.types||[];
  const rows=ents.map(e=>`<tr>
      <td><b>${esc(e.name)}</b>${e.description?`<div class="muted" style="font-size:12px">${esc(e.description)}</div>`:''}</td>
      <td><span class="badge">${esc(e.type)}</span></td>
      <td class="muted">${esc(e.relation_count)} · ${esc(e.mention_count)}</td>
      <td><button class="btn sm ghost" data-h-click="${H((el,ev)=>kgOpen((e.id)))}">${t('details')}</button></td></tr>`).join('');
  return `<h2>${t('knowledge')}
      <span class="muted" style="font-size:14px">${esc(st.entities||0)} ${t('kg_entities')} · ${esc(st.relations||0)} ${t('kg_relations')} · ${esc(st.documents||0)} ${t('kg_documents')}${st.unextracted?` · ${esc(st.unextracted)} ${t('kg_unextracted')}`:''}</span></h2>
    <div class="card">
      <div class="muted" style="font-size:12px;margin-bottom:8px">${t('kg_hint')}</div>
      <div class="row" style="align-items:end">
        <div style="flex:2"><label>${t('kg_search')}</label><input id="kgq" value="${esc(S.kg.q)}" data-h-keydown="${H((el,ev)=>{if(ev.key==='Enter')kgSearch()})}"></div>
        <div style="flex:1"><label>${t('kg_type')}</label>
          <select id="kgtype"><option value="">${t('kg_alltypes')}</option>${types.map(x=>`<option value="${esc(x)}"${S.kg.type===x?' selected':''}>${esc(x)}</option>`).join('')}</select></div>
        <div style="flex:none"><button class="btn" data-h-click="${H((el,ev)=>kgSearch())}">${t('search')}</button>
          ${canPerm('workflows:run')?`<button class="btn ghost" data-h-click="${H((el,ev)=>kgExtract())}">${t('kg_extract')}</button>`:''}
          <button class="btn ghost" id="kggraphbtn" data-h-click="${H((el,ev)=>kgToggleGraph())}">${t(S.kg.graph?'kg_hidegraph':'kg_showgraph')}</button></div>
      </div>
      ${ents.length?`<table style="margin-top:10px"><thead><tr><th>${t('kg_entity')}</th><th>${t('kg_type')}</th><th>${t('kg_relations')} · ${t('kg_mentions')}</th><th></th></tr></thead><tbody>${rows}</tbody></table>`
                   :`<p class="muted" style="margin-top:10px">${t('kg_none')}</p>`}
    </div>
    <div id="kgoverview">${S.kg.graph?await kgOverviewHtml():''}</div>
    <div id="kgdetail">${S.kg.sel?await kgDetailHtml(S.kg.sel):''}</div>
    ${await kgGuidanceHtml()}`;
}
// THE TEAM'S OWN WORDS TO THE EXTRACTOR (RG-39), at the bottom and folded away,
// because it is set once and read rarely. Editable with settings:manage, beside
// the model roles; read-only for anybody else, and absent when there is none to
// read. Saving changes the text in place and renders nothing: the field is the
// whole of what changed.
async function kgGuidanceHtml(){
  const r=await api('/api/kg/guidance');
  if(!r.ok) return '';
  const g=r.json, edit=canPerm('settings:manage');
  if(!edit && !g.text) return '';
  return `<details class="card" id="kgguidecard" style="margin-top:12px">
    <summary><b>${t('kg_guidance')}</b>${g.text?'':` <span class="muted">${t('kg_guidancenone')}</span>`}</summary>
    <p class="muted" style="font-size:12px">${t('kg_guidancehint')}</p>
    ${edit?`<textarea id="kgguidetext" rows="5" maxlength="${esc(g.max)}">${esc(g.text)}</textarea>
      <div><button class="btn" data-h-click="${H((el,ev)=>kgGuidanceSave())}">${t('save')}</button></div>`
          :`<p style="white-space:pre-wrap">${esc(g.text)}</p>`}
  </details>`;
}
async function kgGuidanceSave(){
  const r=await api('/api/kg/guidance',{method:'PUT',body:{text:val('kgguidetext')}});
  if(!r.ok){ toast(r.json.error||'error'); return; }
  const el=document.getElementById('kgguidetext'); if(el) el.value=r.json.text;
  toast(tRaw('kg_guidancesaved'),true);
}
function kgSearch(){ S.kg.q=val('kgq'); S.kg.type=val('kgtype'); S.kg.sel=null; renderTab(); }
// Opening and closing an entity go through `renderTab()`, the one seam that writes
// the address bar (#230), so `#/knowledge/entity/<id>` is a link somebody can send
// and Diana's answers use. A same-tab render keeps the old content until the new
// lands (#321), so this does not flash.
async function kgOpen(id){ S.kg.sel=id; await renderTab(); revealEl('kgdetail'); }
async function kgClose(){ S.kg.sel=null; await renderTab(); }
// A hops change or a toggle swaps the picture, not the tab (NPG-10): the search
// box above is a plain input.
async function kgGraphSwap(){
  const el=document.getElementById('kggraph');
  if(el) el.innerHTML = (S.kg.sel && S.kg.graph) ? await kgGraphHtml(S.kg.sel) : '';
  const ov=document.getElementById('kgoverview');
  if(ov) ov.innerHTML = S.kg.graph ? await kgOverviewHtml() : '';
  const b=document.getElementById('kggraphbtn');
  if(b) b.textContent = tRaw(S.kg.graph ? 'kg_hidegraph' : 'kg_showgraph');
}
function kgSetHops(v){ const n=parseInt(v,10); S.kg.hops=(n===2)?2:1; kgGraphSwap(); }
function kgToggleGraph(){
  S.kg.graph=!S.kg.graph;
  try { localStorage.setItem('tmx_kggraph', S.kg.graph ? 'on' : 'off'); } catch (e) {}
  kgGraphSwap();
}
// THE TEAM'S GRAPH AT A GLANCE, before anybody has chosen an entity: the
// best-connected part of it (`GET /api/kg/overview`). A node opens that entity.
// Nothing is drawn when the team has no relations yet; the list says why.
async function kgOverviewHtml(){
  const r=await api('/api/kg/overview');
  if(!r.ok) return '';
  const G=r.json;
  if(!(G.nodes||[]).length) return '';
  return `<div class="card" id="kgovcard" style="margin-top:12px">
    <h4 style="margin:0">${t('kg_overview')}</h4>
    <p class="muted" style="font-size:12px;margin:6px 0 0">${esc(tRaw('rs_graphcount')
      .replace('{n}',G.nodes.length).replace('{e}',(G.edges||[]).length))}</p>
    ${G.truncated?`<p class="muted" style="font-size:12px">${esc(tRaw('kg_overviewtrunc').replace('{cap}',G.cap))}</p>`:''}
    ${entityGraphSVG(G, kgOpen, 'kgovsvg', tRaw('kg_overview'))}</div>`;
}
// A node refocuses the whole entity view, relations and mentions included.
function kgGraphHtml(id){
  return entityGraphCard(id, { hops: S.kg.hops, cardId: 'kggraphcard', svgId: 'kgsvg',
    onHops: kgSetHops, onNode: kgOpen });
}
async function kgExtract(){
  const r=await api('/api/kg/extract',{method:'POST'});
  if(r.ok){ toast(tRaw('kg_queued'),true); go('workflows'); S.wfRun=r.json.id; S.wfPoll++; renderTab(); } else toast(r.json.error||'error');
}
function kgOpenDoc(id){ go('repository'); setTimeout(()=>repoOpenDetail(id),400); }
async function kgDetailHtml(id){
  const r=await api('/api/kg/entities/'+encodeURIComponent(id));
  if(!r.ok) return `<div class="card" style="margin-top:14px"><p class="muted">${esc(r.json.error||'not found')}</p></div>`;
  const e=r.json;
  const rels=(e.relations||[]).map(x=>`<tr>
      <td>${x.direction==='out'?`<b>${esc(e.name)}</b>`:`<a href="#" data-h-click="${H((el,ev)=>{kgOpen((x.subject_id));return false})}">${esc(x.subject)}</a>`}</td>
      <td class="mono muted">${esc(x.predicate)}</td>
      <td>${x.direction==='in'?`<b>${esc(e.name)}</b>`:`<a href="#" data-h-click="${H((el,ev)=>{kgOpen((x.object_id));return false})}">${esc(x.object)}</a>`}</td>
      <td class="muted" style="font-size:12px">${(x.mentions||[]).map(m=>`<a href="#" data-h-click="${H((el,ev)=>{kgOpenDoc((m.object_id));return false})}" class="mono">${esc(m.key)}</a>`).join(', ')}</td></tr>`).join('');
  const ments=(e.mentions||[]).map(m=>`<tr><td><a href="#" data-h-click="${H((el,ev)=>{kgOpenDoc((m.object_id));return false})}" class="mono">${esc(m.key)}</a></td>
      <td class="muted">“${esc(m.snippet)}”</td></tr>`).join('');
  return `<div class="card" style="margin-top:14px">
    <div class="row" style="justify-content:space-between;align-items:center">
      <h3 style="margin:0">${esc(e.name)} <span class="badge">${esc(e.type)}</span></h3>
      <div style="flex:none"><button class="btn sm ghost" data-h-click="${H((el,ev)=>kgClose())}">${t('close')}</button></div></div>
    ${e.description?`<p class="muted" style="margin:6px 0 0">${esc(e.description)}</p>`:''}
    <div id="kggraph">${S.kg.graph?await kgGraphHtml(id):''}</div>
    <h4 style="margin:12px 0 6px">${t('kg_relations')}</h4>
    ${rels?`<table><tbody>${rels}</tbody></table>`:`<p class="muted">${t('kg_norelations')}</p>`}
    <h4 style="margin:12px 0 6px">${t('kg_mentions')}</h4>
    <table><tbody>${ments}</tbody></table></div>`;
}

// The field and the button are one `.searchbar` control (#176), full card width.
// The `label` is gone and the button's own word with it: the heading already says
// Search, so the old shape said it three times on one screen. A button with only
// a glyph needs an accessible name, hence title + aria-label — never a bare 🔍.
// `sendKey` is #174's shared Enter rule; the field has always sent on Enter and
// it must go on doing so.
async function searchView(){
  return `<h2>${t('search')}</h2>
    <div class="card">
      <div class="searchbar">
        <input id="sq" data-h-keydown="${H((el,ev)=>sendKey(ev,doSearch))}" placeholder="${t('searchph')}">
        <button class="btn" title="${t('search')}" aria-label="${t('search')}"
          data-h-click="${H((el,ev)=>doSearch())}">\u{1F50D}</button>
      </div>
      <div id="sres"></div></div>`;
}
// Two of this function's three messages shipped as English literals in a console
// that is otherwise entirely in the catalogs — so a Japanese operator searched
// and was told "no results" in English.
async function doSearch(){
  const q=val('sq'); const el=document.getElementById('sres');
  if(q.length<2){ el.innerHTML=`<p class="muted">${t('searchmin')}</p>`; return; }
  const r=await api('/api/search?q='+encodeURIComponent(q));
  const res=r.ok?r.json.results:[];
  el.innerHTML = res.length
    ? `<table><thead><tr><th>type</th><th>title</th><th>${t('results')}</th><th></th></tr></thead><tbody>`+
      res.map(x=>`<tr><td><span class="badge${x.type==='file'?' run':''}">${esc(x.type)}</span></td>
        <td class="${x.type==='file'?'mono':''}">${esc(x.title||'')}${(x.key&&x.key!==x.title)?`<div class="muted mono" style="font-size:12px">${esc(x.key)}</div>`:''}</td>
        <td class="muted">${esc(x.snippet||'')}</td>
        <td>${x.type==='file'?`<button class="btn sm ghost" data-h-click="${H((el,ev)=>repoDownload((x.id),(x.title||'')))}">${t('download')}</button>`:''}</td></tr>`).join('')+`</tbody></table>`
    : `<p class="muted">${t('noresults')}</p>`;
}
// `render` awaits at several points (two rounds of fetches, then the tab's own).
// Anything that changes S while one is in flight — logout nulling S.me is the
// easy one — used to let the stale run resume and paint with the new state
// half-applied, which
// threw "Cannot read properties of null (reading 'is_operator')" out of
// appShell(). A generation counter makes the older run stand down at each await
// boundary, so the newest render always wins and no half-render reaches the DOM.
let shellSeq = 0;
async function render(){
  // #185: bracket the pass so its handlers can be swept. The body is wrapped in
  // place rather than hoisted into a `_render` helper — console-tests asserts
  // that `render` itself contains `await renderTab()`, and splitting it moved
  // that out of the function the test names, hiding the #210 race it pins. The
  // `finally` is what matters here: this function has a dozen early returns (the
  // activate view, the sign-in screen, every `stale()` check), and a range left
  // open swallows every registration made after the pass.
  hPassStart();
  try {
  const seq = ++shellSeq;
  const stale = () => seq !== shellSeq;
  const app=document.getElementById('app');
  if(!S.idleWired){
    S.idleWired=true;
    const stay=document.getElementById('idlestay');
    if(stay) stay.addEventListener('click', idleStay);
    // 5s is fine: the warning counts down in whole seconds and the server is the
    // authority either way, so this only has to be prompt enough to be useful
    setInterval(idleTick, 5000);
  }
  const atok=new URLSearchParams(location.search).get('token');
  if(atok && location.pathname.replace(/\/$/,'').endsWith('/activate')){ app.innerHTML=activateView(atok); return; }
  // An address confirmation arrives as `?verify_email=` and is taken out of the
  // address bar AT ONCE — `/activate`'s pattern, for its reason: a URL is pasted
  // into chat, logged by proxies and kept in history. It is stashed in `S`, so it
  // survives the sign-in that may be needed first, and spent below.
  claimVerifyToken();
  // A reset link arrives as `?reset_token=` and is stripped the same way, for
  // the same reason. It differs in one respect that decides where this call
  // goes: the person following it CANNOT SIGN IN, so unlike the verification it
  // must be claimed before `S.me` exists and is spent from the sign-in screen
  // rather than from a tab.
  claimResetToken();
  // Two rounds, not five. These three are independent: branding and the instance
  // config are public, and whoami reads neither. Running them one after another
  // made every sign-in five sequential round trips — ~2.3s at 300ms each, which
  // is invisible on localhost and the whole of what made signing in feel slow.
  //
  // What is NOT parallelizable, and why the shape is two rounds rather than one:
  // loadCatalog needs the locale loadI18n resolves (?locale=, not the header),
  // and /api/features needs the principal refreshMe resolves. The theme still
  // lands before the first paint, because the whole round is awaited before
  // anything reaches #app.
  //
  // Ordering note: api() sends X-Telemachus-Locale: S.lang, so branding and
  // whoami now go out with the locale from the PREVIOUS pass. Neither reads it —
  // branding is operator-authored and whoami is ids, permissions and policy
  // numbers, with its `locale` field read from the database rather than the
  // header. Do not move a locale-SENSITIVE call into this round.
  await Promise.all([loadBranding(), loadI18n(), refreshMe()]);
  if(stale()) return;
  // AFTER `refreshMe()` and before the tab renders: it needs a principal, and
  // the card that shows the result is painted by the pass below. It is spent
  // ONCE whatever happens — a token that failed is not worth retrying on every
  // render pass.
  if(S.verifyEmail && S.me){ await spendVerifyToken(); if(stale()) return; await refreshMe(); if(stale()) return; }
  if(!S.me){
    await loadCatalog(); if(stale()) return;   // the sign-in screen's own copy
    const cfg = S.cfg ? {ok:true, json:S.cfg} : await api('/api/config');   // loadI18n() already fetched it
    if(stale()) return; S.home = cfg.ok ? cfg.json.home : 'login';
    const atLoginPath = location.pathname.replace(/\/$/,'').endsWith('/login');
    const forceLogin = S.forceLogin || atLoginPath || new URLSearchParams(location.search).get('login')==='1';
    if(S.home==='beta' && !forceLogin){
      const l = cfg.ok && cfg.json.landing;
      if(l && l.type==='bundle' && l.url){ location.replace(l.url); return; }   // Tier-B: hand-coded plugin bundle
      if(l && l.type==='template' && l.url){                                    // Tier-C: sandboxed custom HTML template
        app.innerHTML='<iframe class="bx-frame" sandbox="allow-scripts allow-forms allow-top-navigation-by-user-activation" src="'+l.url+'"></iframe>'; return; }
      const bx=await betaLandingView(); if(stale()) return;
      app.innerHTML=bx; return;                                                 // Tier-A: built-in themeable shell
    }
    paintAuth(app); return;
  }
  // round two, signed in: the catalog and the feature list do not depend on each
  // other, so they go together
  const [, fr] = await Promise.all([loadCatalog(), api('/api/features')]);
  if(stale()) return;
  // #177: the ROWS are what the server sent, and the map is derived from them in
  // the same breath. `GET /api/features` carries `disabled_by` — which layer said
  // no — and this used to drop it on the floor, so the team's Features card could
  // only ever show two states and offered an Enable button that a layer above
  // would 409. Two independently built maps is LIVE-IN's shape; one derivation
  // cannot disagree with itself.
  S.featRows = fr.ok ? fr.json.features : [];
  S.features = Object.fromEntries(S.featRows.map(x=>[x.feature,x.enabled]));
  // #230: a pasted URL decides the first view — applied HERE and not earlier
  // because `visibleTabs()` is decided by permissions AND feature switches, so
  // the tab list is not knowable until both have arrived. An unreachable hash
  // falls through to the default rather than painting a tab that is not in the
  // bar.
  if(!routeInit) applyRoute(location.hash);
  if(S.features[S.tab]===false) S.tab='team';
  if(!S.me) return;                      // signed out while we were awaiting
  const wasAuth=!!document.getElementById('lu');
  // hShell, not a bare appShell(): the shell stays on screen across every later
  // `renderTab()` pass, so its handlers must not be swept with the pass that
  // painted them. See hShell in 01-base.js — this is the call site that bug was.
  app.innerHTML=hShell(appShell);
  if(wasAuth) fadeIn(app);                // sign-in → shell is a transition, not a cut
  // AWAITED, and it was not. `renderTab()` paints a `…` placeholder and then
  // awaits its view, so a fire-and-forget call here made `render()` resolve at
  // exactly the moment the DOM held the placeholder and nothing else. Anything
  // that awaited `render()` and then read the page was therefore reading the
  // placeholder — which is the same hazard `goTab` was written for in the e2e
  // gate, one layer down and on the product's side of it.
  await renderTab();
  } finally { hPassEnd(); } }
window.localizeView=localizeView; window.l10nSetLocale=l10nSetLocale; window.l10nFilter=l10nFilter;
window.l10nPage=l10nPage; window.l10nSave=l10nSave; window.l10nReview=l10nReview;
window.l10nImport=l10nImport; window.l10nDraft=l10nDraft; window.l10nExport=l10nExport;
window.doLogin=doLogin; window.doBootstrap=doBootstrap; window.setLang=setLang; window.logout=logout; window.go=go;
window.doChat=doChat; window.doAgent=doAgent; window.doCreateNote=doCreateNote; window.doShare=doShare; window.doDelNote=doDelNote;
window.doAddMember=doAddMember; window.doSetQuota=doSetQuota; window.doChangePw=doChangePw; window.doToggleTool=doToggleTool;
window.doActivate=doActivate; window.doCreateToken=doCreateToken; window.doRevokeToken=doRevokeToken; window.doSearch=doSearch; window.doToggleFeature=doToggleFeature;
window.doCreateDoc=doCreateDoc; window.doDelDoc=doDelDoc; window.doMoreDocs=doMoreDocs;
window.doSubmitJob=doSubmitJob; window.doCancelJob=doCancelJob; window.doSeedSamples=doSeedSamples;
window.bxSetLang=bxSetLang; window.doBetaSignup=doBetaSignup; window.teamSignIn=teamSignIn; window.betaLandingView=betaLandingView; window.doDecide=doDecide;
window.betaSub=betaSub; window.bxSet=bxSet; window.bxSaveDraft=bxSaveDraft; window.bxPublish=bxPublish;
window.bxAddField=bxAddField; window.bxDelField=bxDelField; window.bxSetField=bxSetField;
window.bxAddDetail=bxAddDetail; window.bxDelDetail=bxDelDetail; window.bxUpload=bxUpload; window.bxClear=bxClear; window.bxSetLanding=bxSetLanding; window.S=S;
