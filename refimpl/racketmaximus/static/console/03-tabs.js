// ---------- tabs ----------
async function chatView(){
  if(!S.model){ const m=await api('/api/ai/model'); S.model=m.json; }
  // issue #64: the badge said "· simulated" in hardcoded English — the one
  // console string that never reached the catalogs, so a Japanese operator read
  // the word that matters least in the language they had not chosen.
  const badge = S.model?.configured ? `<span class="badge ok">${esc(S.model.model)}</span>`
    : `<span class="badge" style="color:var(--warn)" title="${t('simulatedwhy')}">${esc(S.model?.model||'local')} · ${t('simulated')}</span>`;
  return `<h2>${t('chat')} <span class="muted" style="font-size:14px">${t('model')}: ${badge}</span></h2>
    <div class="card">
      <label>${t('prompt')}</label>
      <textarea id="cp" class="grow" rows="3" data-h-keydown="${H((el,ev)=>sendKey(ev,doChat))}"
        data-h-input="${H((el)=>{growTA(el);cpCount();})}">Hello team</textarea>
      <div id="cpcount" class="muted" style="font-size:12px"></div>
      <div class="row" style="align-items:center;gap:8px">
        <button class="btn" id="cpsend" data-h-click="${H((el,ev)=>doChat())}">${t('send')}</button>
        <button class="btn ghost" id="cpstop" style="display:none" data-h-click="${H((el,ev)=>stopStream('chatAbort'))}">${t('stop')}</button>
        <span class="muted" style="font-size:12px">${t('sendhint')}</span>
      </div>
    </div><div id="chatlog"></div>`;
}
// The two prompt fields' bindings of the shared counter (`01-base.js`). The
// limit is the server's own `max_chars`, reported on `/api/ai/model` — never a
// literal here, for the reason #231 gave on the Translate field.
function cpCount(){ charCount('cp', 'cpcount', (S.model && S.model.max_chars) || 0); }
function apCount(){ charCount('ap', 'apcount', (S.model && S.model.max_chars) || 0); }

async function doChat(){
  // #174: one in-flight send. Returning early is the whole guard; everything
  // below releases it in the `finally`, or one network error would leave the
  // button dead with no way back but a reload.
  if(S.chatAbort) return;
  const prompt=val('cp'); if(!prompt) return;
  const log=document.getElementById('chatlog'); const id='b'+Date.now();
  log.insertAdjacentHTML('afterbegin',
    `<div class="bubble" id="${id}"><div class="q">${esc(prompt)}</div><div class="rep"></div><div class="meta muted" style="font-size:12px;margin-top:6px">…</div></div>`);
  const rep=document.querySelector('#'+id+' .rep'), meta=document.querySelector('#'+id+' .meta');
  const headers={'X-Telemachus-Locale':S.lang,'Content-Type':'application/json'}; if(S.token) headers['Authorization']='Bearer '+S.token;
  const ac=new AbortController(); S.chatAbort=ac; sendBusy('cpsend','cpstop',true);
  try{
  let res; try{ res=await fetch('/api/ai/chat/stream',{method:'POST',headers,body:JSON.stringify({prompt}),signal:ac.signal}); }
  catch(e){ if(e.name!=='AbortError') toast('network error'); document.getElementById(id).remove(); return; }
  if(!res.ok){ let j={}; try{j=await res.json()}catch(e){} toast((j.error||'error')+(j.dimension?` (${j.dimension})`:'')); document.getElementById(id).remove(); return; }
  // The prompt is cleared only once the request has been ACCEPTED: a refusal
  // (a quota, a bad request) leaves the text where the person can resend it.
  const box=document.getElementById('cp'); if(box) box.value='';
  const reader=res.body.getReader(), dec=new TextDecoder(); let buf='';
  for(;;){ const {value,done}=await reader.read(); if(done) break; buf+=dec.decode(value,{stream:true});
    let i; while((i=buf.indexOf('\n\n'))>=0){ const line=buf.slice(0,i).trim(); buf=buf.slice(i+2);
      if(!line.startsWith('data:')) continue; let ev={}; try{ ev=JSON.parse(line.slice(5).trim()); }catch(e){ continue; }
      if(ev.token){ if(meta.textContent==='…') meta.textContent=''; rep.textContent += ev.token; }
      if(ev.error) toast(ev.error);
      // issue #64: with no model configured the stream is a deterministic echo of
      // the prompt. Say so where the reply is, rather than letting a reader take
      // it for a model's answer — the server flags it, the console never guesses.
      if(ev.done){ meta.textContent = `${ev.tokens_used} tokens · ${esc(ev.model)} · remaining ${ev.remaining_tokens}`;
        if(ev.simulated) meta.insertAdjacentHTML('beforeend',
          ` · <span style="color:var(--warn)" title="${t('simulatedwhy')}">\u26a0 ${t('simulated')}</span>`); }
    } }
  } catch(e){ if(e.name!=='AbortError') throw e;
    // Stopped on purpose: keep what arrived and say so, rather than discarding
    // an answer the reader may already have read half of.
    if(meta) meta.textContent=(meta.textContent==='…'?'':meta.textContent+' · ')+tRaw('stopped');
  } finally { S.chatAbort=null; sendBusy('cpsend','cpstop',false); }
}

// The counter needs the server's limit, and the agent tab never read it — so it
// makes the same one-line fetch Chat does rather than keeping a literal of its
// own. `S.model` is shared, so a tab change does not pay for it twice.
async function agentView(){
  if(!S.model){ const m=await api('/api/ai/model'); S.model=m.json; }
  return `<h2>${t('agent')} <span class="muted" style="font-size:14px">— the AI uses tools to act on your platform</span></h2>
    <div class="card"><label>${t('prompt')}</label>
      <textarea id="ap" class="grow" rows="3" data-h-keydown="${H((el,ev)=>sendKey(ev,doAgent))}"
        data-h-input="${H((el)=>{growTA(el);apCount();})}">Create a private note titled "Q3 goals" with body "ship v1, hire two, launch". Then list my notes.</textarea>
      <div id="apcount" class="muted" style="font-size:12px"></div>
      <div class="row" style="align-items:center;gap:8px">
        <button class="btn" id="apsend" data-h-click="${H((el,ev)=>doAgent())}">${t('send')}</button>
        <button class="btn ghost" id="apstop" style="display:none" data-h-click="${H((el,ev)=>stopStream('agentAbort'))}">${t('stop')}</button>
        <span class="muted" style="font-size:12px">${t('sendhint')}</span>
      </div></div><div id="agentlog"></div>`;
}
async function doAgent(){
  // #174 again: an agent run is the more expensive of the two to double —
  // a tool-using turn costs thousands of tokens where a chat costs tens.
  if(S.agentAbort) return;
  const prompt=val('ap'); if(!prompt) return;
  const log=document.getElementById('agentlog'); const id='g'+Date.now();
  log.insertAdjacentHTML('afterbegin', `<div class="bubble" id="${id}"><div class="q">${esc(prompt)}</div><div class="steps"></div><div class="rep" style="margin-top:6px"></div></div>`);
  const steps=document.querySelector('#'+id+' .steps'), rep=document.querySelector('#'+id+' .rep');
  const headers={'X-Telemachus-Locale':S.lang,'Content-Type':'application/json'}; if(S.token) headers['Authorization']='Bearer '+S.token;
  const ac=new AbortController(); S.agentAbort=ac; sendBusy('apsend','apstop',true);
  try{
  let res; try{ res=await fetch('/api/agent',{method:'POST',headers,body:JSON.stringify({prompt}),signal:ac.signal}); }
  catch(e){ if(e.name!=='AbortError') toast('network error'); document.getElementById(id).remove(); return; }
  if(!res.ok){ let j={}; try{j=await res.json()}catch(e){} toast((j.error||'error')+(j.dimension?` (${j.dimension})`:'')); document.getElementById(id).remove(); return; }
  const box=document.getElementById('ap'); if(box) box.value='';
  const reader=res.body.getReader(), dec=new TextDecoder(); let buf='';
  for(;;){ const {value,done}=await reader.read(); if(done) break; buf+=dec.decode(value,{stream:true});
    let i; while((i=buf.indexOf('\n\n'))>=0){ const line=buf.slice(0,i).trim(); buf=buf.slice(i+2);
      if(!line.startsWith('data:')) continue; let ev={}; try{ ev=JSON.parse(line.slice(5).trim()); }catch(e){ continue; }
      // WHAT THE MODEL WAS NOT OFFERED IS SAID HERE, or the fitting that makes
      // the agent work on a 4,096-token window would be a silent subtraction.
      // It leads the run rather than trailing it: a run that could not use a
      // tool is explained before the reader watches it not use one.
      if(ev.type==='tools_withheld') steps.insertAdjacentHTML('beforeend', `<div class="bx-warn">${esc(ev.message)}</div>`);
      if(ev.type==='assistant' && ev.text) steps.insertAdjacentHTML('beforeend', `<div class="muted" style="margin:3px 0">💭 ${esc(ev.text)}</div>`);
      if(ev.type==='tool') steps.insertAdjacentHTML('beforeend', `<div style="margin:3px 0">🔧 <b>${esc(ev.name)}</b> <span class="mono muted">${esc(JSON.stringify(ev.args))}</span></div>`);
      if(ev.type==='tool_result') steps.insertAdjacentHTML('beforeend', ev.artifact ? artifactCard(ev.artifact) : `<div class="mono" style="margin:0 0 6px 20px;color:var(--ok);white-space:pre-wrap">${esc(ev.result)}</div>`);
      if(ev.type==='tool_result' && ev.cut_for_model) steps.insertAdjacentHTML('beforeend', `<div class="muted" style="margin:0 0 6px 20px">${t('toolcut')}</div>`);
      if(ev.type==='done') rep.innerHTML = `<div>${esc(ev.reply)}</div><div class="muted" style="font-size:12px;margin-top:4px">${ev.rounds} rounds</div>`;
      if(ev.error) toast(ev.error);
    } }
  } catch(e){ if(e.name!=='AbortError') throw e;
    // A stopped agent run has already spent what it spent: the steps it took
    // stay on screen, because they are what the person needs to see.
    steps.insertAdjacentHTML('beforeend', `<div class="muted" style="margin:3px 0">${t('stopped')}</div>`);
  } finally { S.agentAbort=null; sendBusy('apsend','apstop',false); }
}
// an artifact-shaped tool result (slice 64): the thing a tool produced, as a card
// that opens it, rather than its payload as text
function artifactCard(a){
  const open = a.object_id ? `<button class="btn sm ghost" data-h-click="${H((el,ev)=>kgOpenDoc((a.object_id)))}">${t('details')}</button>`
             : (a.url ? `<a class="btn sm ghost" href="${esc(a.url)}" target="_blank" rel="noopener">${t('open')}</a>` : '');
  return `<div class="card" style="margin:4px 0 8px 20px;padding:8px 10px;display:flex;gap:10px;align-items:center">
    <span class="badge">${esc(a.kind)}</span>
    <div style="flex:1;min-width:0"><b class="mono" style="font-size:13px">${esc(a.title)}</b>
      ${a.summary?`<div class="muted" style="font-size:12px">${esc(a.summary)}</div>`:''}</div>
    <div style="flex:none">${open}</div></div>`;
}
// #245: the tag list and the notes go out TOGETHER. They are independent reads
// and the sign-in slice measured a sequential await as 300ms a call, so the two
// that do not depend on each other share a round.
// ONE HOME FOR THE PAGE SIZE, `QPAGE`'s rule: `notesQuery` asks the server for
// it and `pagerHTML` is handed the same number to compute the page count from.
// Two literals would disagree the day one moved, and the symptom is a pager
// offering a page the listing can never fill.
const NPAGE = 25;
function notesQuery(){
  const qs = (S.noteTags||[]).map(x=>'tag='+encodeURIComponent(x));
  qs.push('limit='+NPAGE); qs.push('offset='+(S.noteOffset||0));
  return '?'+qs.join('&');
}
// A PAGE CHANGE SWAPS THE LIST, NOT THE TAB (CARD-1/2). `renderTab()` paints a
// `…` placeholder over the whole screen before it awaits and re-fires all four
// of this tab's requests — and the create form's title and visibility are plain
// inputs, so going to page 2 would throw away a half-written note. That is
// `edSetFormat`'s lesson from #246 slice 1, which stopped calling `renderTab()`
// for exactly this reason.
function nGo(page){
  const pages = Math.max(1, Math.ceil((S.noteTotal||0)/NPAGE));
  S.noteOffset = (Math.min(Math.max(1, page|0), pages) - 1) * NPAGE;
  cardSwap('nlist', async () => {
    const r = await api('/api/notes'+notesQuery());
    return r.ok ? notesListHTML(r.json, S.noteMembers||'') : null;
  });
}
// #321: AFTER A WRITE, REFRESH THE LIST, NOT THE TAB. Same reasoning as `nGo`.
// A delete can empty the page being looked at, so an empty page with notes still
// behind it steps back to the last page that has any. Answers false when the
// list is not on screen, so the caller can fall back to a tab render.
function notesListRefresh(){
  return cardSwap('nlist', async () => {
    let r = await api('/api/notes'+notesQuery());
    if (r.ok && !(r.json.notes||[]).length && (S.noteOffset||0) > 0 && (r.json.total||0) > 0) {
      S.noteOffset = Math.floor((r.json.total - 1) / NPAGE) * NPAGE;
      r = await api('/api/notes'+notesQuery());
    }
    return r.ok ? notesListHTML(r.json, S.noteMembers||'') : null;
  });
}
async function notesView(){
  // #246 slice 2 — the viewed note's edges ride in the SAME round. They are an
  // independent read, and the sign-in slice measured a sequential await as 300ms
  // a call; it is also why this is its own route rather than a field on every
  // note (ORG-9 asks `can?` per edge, which an N-note listing must not pay).
  //
  // AND THE NOTE IN FOCUS IS FETCHED BY ID, WHICH PAGINATION IS WHAT FORCES.
  // The view and edit cards used to find their note in the loaded listing — fine
  // while the listing was every note the caller could read, and wrong the moment
  // it is a page: opening a note from page 3 and then paging away would close
  // the card under the reader. Viewing and editing are the same state slot, so
  // one fetch covers both.
  const focus = S.noteShow || S.noteEdit;
  // #247 — the graph rides the same round when it is open, for the reason the
  // edges do: a fourth sequential await is 300ms a call, and the picture is
  // computed from the response rather than fetched a second time. Closed, it
  // costs no request at all.
  const [r, tg, mem, lk, fo, gr, td, tp] = await Promise.all([
    api('/api/notes'+notesQuery()),
    api('/api/note-tags'),
    api('/api/members'),
    S.noteShow ? api('/api/notes/'+encodeURIComponent(S.noteShow)+'/links') : Promise.resolve(null),
    focus ? api('/api/notes/'+encodeURIComponent(focus)) : Promise.resolve(null),
    S.graphOpen ? api('/api/notes/graph'+graphQuery()) : Promise.resolve(null),
    // the tidying lists ride the same round, and cost nothing while closed
    S.tidyOpen ? api('/api/notes/tidy') : Promise.resolve(null),
    // the templates the new-note form offers; asked only while that form is
    // the card on screen
    focus ? Promise.resolve(null) : api('/api/notes?template=1&limit=200')
  ]);
  S.noteTemplates = (tp && tp.ok) ? (tp.json.notes || []) : [];
  const edges = (lk && lk.ok) ? lk.json : null;
  const focused = (fo && fo.ok) ? fo.json : null;
  const notes=r.ok?r.json.notes:[];
  const allTags=tg.ok?tg.json.tags:[];
  const members=mem.ok?mem.json.members:[];
  const opts=members.map(m=>`<option value="${m.user_id}">${esc(m.username)}</option>`).join('');
  const filter = tagFilterStrip(allTags);
  // The draft the form paints from. It was READ in `renderTab` before the old
  // form was replaced; this only supplies a default when there is none.
  const d = S.noteDraft || { title: '', vis: 'team', tags: '', template: false };
  // #180: there was no way to EDIT a note. `PUT /api/notes/:id` has existed
  // since the routes were written and the console called it nowhere — #113's
  // shape on this side of the wire. An editor for a field you can only fill in
  // once is worth very little, so the edit path lands with the editor.
  const editing = (S.noteEdit && focused && focused.id===S.noteEdit) ? focused : null;
  // Reported from outside: "the notes view should have a view button, not just
  // edit." The list has rendered each body since #180, so what was missing is a
  // place to READ one — a note alone, with the facts about it, and no editor
  // and no delete button under the cursor. Viewing and editing are the same
  // state slot, so opening one closes the other: two cards claiming the top of
  // the tab would be a layout somebody has to reason about.
  const viewing = (S.noteShow && !editing && focused && focused.id===S.noteShow) ? focused : null;
  const card = viewing
    ? noteViewCard(viewing, edges)
    : editing
    ? `<div class="card"><h3>${t('editnote')} <span class="muted" style="font-size:13px">${esc(editing.title||'')}</span></h3>
      <label for="nt">${t('title')}</label><input id="nt" value="${esc(d.title)}">
      <label for="nb">${t('body')}</label>${editorHTML('note', {id:'nb', formats:NOTE_FORMATS})}
      <div class="muted" style="font-size:12px;margin:-2px 0 10px">${t('notelinkhint')}</div>
      ${tagsField(noteDraftTags(d, editing))}
      <label for="nv">${t('visibility')}</label>${visSelect(d.vis)}
      ${templateCheck(d)}
      <button class="btn" data-h-click="${H((el,ev)=>doSaveNote())}">${t('save')}</button>
      <button class="btn ghost" style="margin-left:8px" data-h-click="${H((el,ev)=>noteEditCancel())}">${t('cancel')}</button>
      ${noteTools('note','nt')}</div>`
    : `<div class="card"><h3>${t('newnote')}</h3>
      ${templatePicker()}
      <label for="nt">${t('title')}</label><input id="nt" value="${esc(d.title)}">
      <label for="nb">${t('body')}</label>${editorHTML('note', {id:'nb', value:d.body == null ? '' : d.body, formats:NOTE_FORMATS})}
      <div class="muted" style="font-size:12px;margin:-2px 0 10px">${t('notelinkhint')}</div>
      ${tagsField(noteDraftTags(d, null))}
      <label for="nv">${t('visibility')}</label>${visSelect(d.vis)}
      ${templateCheck(d)}
      <button class="btn" data-h-click="${H((el,ev)=>doCreateNote())}">${t('create')}</button>
      ${noteTools('note','nt')}</div>`;
  // the swap needs the member options without re-reading /api/members, so the
  // full render is what keeps them current — `S.qKinds`' rule exactly
  S.noteMembers = opts;
  const list = notesListHTML(r.ok?r.json:{notes:[],total:0,offset:0}, opts);
  // the graph sits under the card it is about and above the listing: it is a
  // picture OF a note when one is focused, and a map of the team when not
  const G = (gr && gr.ok) ? gr.json : null;
  // closed, the graph and the tidying lists are one row of two buttons; open,
  // each is a card under the note card and its button is gone from the row
  const T = (td && td.ok) ? td.json : null;
  const graphBtn = G ? '' : `<div style="flex:0 0 auto">
        <button class="btn sm ghost" data-h-click="${H(()=>graphOpen(S.noteShow||null))}"
          title="${t('ngraphhint')}">${t('ngraphshow')}</button></div>`;
  const tidyBtn = T ? '' : `<div style="flex:0 0 auto">
        <button class="btn sm ghost" data-h-click="${H(()=>tidyOpen())}"
          title="${t('ntidyhint')}">${t('ntidyshow')}</button></div>`;
  const tools = (graphBtn || tidyBtn)
    ? `<div class="row" style="margin-top:10px;gap:8px">${graphBtn}${tidyBtn}<div style="flex:1"></div></div>`
    : '';
  const graph = (G ? noteGraphCard(G, (G.nodes||[]).filter(n=>n.focus).map(n=>n.title)[0] || '') : '')
    + (T ? noteTidyCard(T) : '') + tools;
  return `<h2>${t('notes')}</h2>${card}${graph}${orgImportStrip()}${filter}${list}`;
}

// THE LIST AND ITS PAGER, as a function of the response — so `nGo` can rebuild
// exactly this region and nothing else. `total` is the pager's authority and the
// page's own length is not: every listing here applies `can?` per row after the
// SQL window (CLS-27), so a page can come back short with notes still behind it.
function notesListHTML(J, opts){
  const notes = J.notes||[];
  S.noteTotal = J.total||0;
  const list=notes.map(n=>`<div class="note">
      <h4>${esc(n.title)||t('untitled')} <span class="badge" title="${esc(visLabel(n.visibility))}">${esc(visShort(n.visibility))}</span> ${n.owner_user_id===S.me.user_id?`<span class="badge ok">${t('mine')}</span>`:''}</h4>
      <div class="md">${bodyRender(n.body, n.format)}</div>
      ${noteFormatBadge(n)}${noteTemplateBadge(n)}${noteTagChips(n)}
      <div class="row" style="margin-top:8px">
        ${canShareNote(n) ? `<div style="flex:2"><select id="sh_${n.id}">${opts}</select></div>
        <div><button class="btn sm ghost" data-h-click="${H((el,ev)=>doShare((n.id)))}">${t('share')}</button></div>` : ''}
        <div><button class="btn sm ghost" data-h-click="${H((el,ev)=>noteShow((n.id)))}">${t('view')}</button></div>
        <div><button class="btn sm ghost" data-h-click="${H((el,ev)=>noteEdit((n.id),(n.body),(n.title),(n.visibility),(n.tags),(n.format),(n.template)))}">${t('edit')}</button></div>
        <div><button class="btn sm ghost"${(S.autoTagging===n.id||n.format==='org')?' disabled':''}
          data-h-click="${H((el,ev)=>doAutoTag((n.id)))}"
          title="${esc(n.format==='org'?tRaw('autotagorg'):tRaw('autotaghint'))}">${S.autoTagging===n.id?t('autotagging'):t('autotag')}</button></div>
        <div><button class="btn sm bad" data-h-click="${H((el,ev)=>doDelNote((n.id)))}">${t('del')}</button></div>
      </div></div>`).join('')
    || `<div class="card"><p class="muted" style="margin:0 0 10px">${t('nonotes')}</p>
        <button class="btn sm" data-h-click="${H(()=>{ const el=document.getElementById('nt'); if(el){ el.focus(); el.scrollIntoView({block:'center'}); } })}">${t('newnote')}</button></div>`;
  return `<div id="nlist">${list}${pagerHTML({ total: J.total||0, offset: J.offset||0,
                                               size: NPAGE, shown: notes.length, go: nGo })}</div>`;
}

// ---- the note form is a DRAFT, not a painting of one ----------------------
// `edToggle`, `edZen` and the tag chips all call `renderTab()`, which rebuilds
// the form from its template — and the template used to own the title, the tags
// and the visibility. So ONE press on a toolbar button silently discarded a
// typed title while the body survived (it lives in S), and the note was then
// created under the template's own placeholder. Recorded at `15-editor.js`'s
// `edSetFormat` as the Notes form's question; this is the answer: the fields
// live in state and a render paints them, exactly as the body already did.
function noteDraftSeed(title, vis, tags, template){
  S.noteDraft = { title: title == null ? '' : String(title),
                  vis: vis || 'team', tags: (tags || []).join(', '),
                  template: template === true };
}
// The draft keeps the tags as the FIELD holds them — a comma string a person
// typed. `tagsField` wants the list, and takes the note's own when there is no
// draft yet, which is the state the very first render is in.
function noteDraftTags(d, n){
  if (d && d.tags) return String(d.tags).split(',').map(x=>x.trim()).filter(x=>x.length);
  return (n && n.tags) || [];
}
// CLEARING THE FORM MEANS CLEARING THE DOM TOO, and forgetting it was a bug the
// e2e gate caught: `renderTab()` reads the form into `S.noteDraft` first — the
// seam that keeps a typed title across a toolbar press — so seeding an EMPTY
// draft and then rendering read the JUST-SAVED title straight back out of the
// DOM and put it in the next note. The tags came back with it, and a note
// created as org then failed its write with a 400, because a Markdown note's
// tags are refused on one.
function noteFormReset(){
  const ti = document.getElementById('nt'), ta = document.getElementById('ntags'),
        vi = document.getElementById('nv');
  if (ti) ti.value = '';
  if (ta) ta.value = '';
  if (vi) vi.value = 'team';
  const tc = document.getElementById('ntpl');
  if (tc) tc.checked = false;
  noteDraftSeed('', 'team', []);
}
function noteDraftRead(){
  // …UNLESS SOMEBODY REPLACED THE DRAFT ON PURPOSE (`noteEdit`), which is the
  // one caller for whom this read is the wrong job — see the flag's comment
  // there. One shot: the read consumes it, so the next render preserves what a
  // person typed as it always did.
  if (S.noteDraftFresh) { S.noteDraftFresh = false; return S.noteDraft; }
  const ti = document.getElementById('nt'), ta = document.getElementById('ntags'),
        vi = document.getElementById('nv'), ea = document.getElementById('nb');
  if (!ti || !vi) return S.noteDraft || { title: '', vis: 'team', tags: '', template: false };
  const tc = document.getElementById('ntpl');
  const d = { title: ti.value, vis: vi.value, tags: ta ? ta.value : '',
              template: tc ? tc.checked : false };
  if (ea) d.body = ea.value;                      // the body is already in S; this keeps them in step
  S.noteDraft = d;
  return d;
}
// The visibility enum is what the server stores; the catalog is what a person
// reads. `vis_*` carries both ("Team — everyone on this team"), and both shipped
// locales separate the short name from its explanation with that dash, so a
// BADGE takes the part before it and a SELECT shows the whole thing. A locale
// that does not use the dash gets the whole string in the badge, which is only
// ugly.
function visLabel(v){ return tRaw('vis_' + v); }
function visShort(v){ return String(visLabel(v)).split(' \u2014 ')[0]; }
function visSelect(cur){
  return `<select id="nv">${['team','private','shared'].map(x =>
    `<option value="${x}"${x === cur ? ' selected' : ''}>${esc(visLabel(x))}</option>`).join('')}</select>`;
}

// The tag list the server DERIVED, as a filter. Each chip toggles; several chips
// are an AND, which is what the server does with a repeated `?tag=`. It is drawn
// from `GET /api/note-tags` and never from the notes on the page, for the reason
// #239's folder strip is: the page is already narrowed by the filter, so a strip
// built from it would lose every tag the current filter excludes — and a filter
// you cannot widen again is worse than no filter.
function tagFilterStrip(tags){
  const on = S.noteTags||[];
  if(!tags.length && !on.length) return '';
  const chip = x => `<button class="btn sm ${on.indexOf(x.tag)>=0?'':'ghost'}"
      data-h-click="${H(()=>noteTagToggle(x.tag))}">${esc(x.tag)} <span class="muted">${x.notes}</span></button>`;
  const clear = on.length
    ? `<button class="btn sm ghost" data-h-click="${H(()=>noteTagClear())}">${t('tagclear')}</button>` : '';
  return `<div class="card" style="padding:10px 14px"><div style="display:flex;flex-wrap:wrap;gap:6px;align-items:center">
    <span class="muted" style="font-size:12px;margin-right:4px">${t('tags')}</span>
    ${tags.map(chip).join('')}${clear}</div></div>`;
}
// ORG-1's vocabulary, and it is the SERVER's: `NOTE-FORMATS` in notes.rkt is
// what a write is held to, and a console offering a third option would produce
// a refusal naming a format nobody can see where it came from. The order is the
// server's too — Markdown first, because it is the column's default.
const NOTE_FORMATS = ['markdown', 'org'];
// Shown only for an org note. A badge reading "markdown" on every note that has
// ever existed is noise about the default, and this console's own rule
// (PULL-11e, RED-20) is that a field is worth drawing when it tells a reader
// something they could not assume.
// ---- templates ---------------------------------------------------------------
// A template is an ordinary note with a flag. The new-note form offers the
// ones the reader can see, and picking one copies its body, format and tags
// into the form. Nothing links the new note back to the template: it is a
// starting point, and editing the template later changes no note made from it.
function noteTemplateBadge(n){
  return n.template ? `<div style="margin-top:8px"><span class="badge">${t('notetpl')}</span></div>` : '';
}
function templateCheck(d){
  return `<label style="display:flex;align-items:center;gap:8px;margin:0 0 10px">
      <input type="checkbox" id="ntpl" style="width:auto;margin:0" ${d.template ? 'checked' : ''}>
      <span>${t('notetplcheck')}</span></label>`;
}
function templatePicker(){
  const ts = S.noteTemplates || [];
  if (!ts.length) return '';
  const opts = ts.map(n => `<option value="${esc(n.id)}">${esc(n.title) || t('untitled')}</option>`).join('');
  return `<label for="ntfrom">${t('notetplfrom')}</label>
      <select id="ntfrom" data-h-change="${H(el => noteFromTemplate(el.value))}">
        <option value="">${t('notetplblank')}</option>${opts}</select>`;
}
// The title and visibility are whatever the person has already typed; the
// body, format and tags come from the template. An org template keeps its tags
// in its own body, so the tags field is left empty for one. The new note is not
// itself a template unless the person ticks the box.
function noteFromTemplate(id){
  const n = (S.noteTemplates || []).find(x => x.id === id);
  if (!n) return;
  const d = noteDraftRead();
  S.noteDraft = { title: d.title, vis: d.vis, body: n.body, template: false,
                  tags: n.format === 'org' ? '' : (n.tags || []).join(', ') };
  S.noteDraftFresh = true;
  edReset('note', n.body, 'nb', n.format);
  renderTab();
}
function noteFormatBadge(n){
  return n.format === 'org' ? `<div style="margin-top:8px"><span class="badge">${t('fmtorg')}</span></div>` : '';
}
// THE SHARE CONTROL IS DRAWN ONLY WHERE IT CAN WORK. `POST /api/notes/:id/share`
// admits the owner, `notes:manage` and an operator, and the row used to offer a
// member picker on every note — so most presses were a 403 the reader could not
// have predicted. The server still decides; this only stops offering what it will
// refuse.
function canShareNote(n){
  const me = S.me || {};
  return n.owner_user_id === me.user_id || me.is_operator === true
      || (Array.isArray(me.permissions) && me.permissions.indexOf('notes:manage') >= 0);
}
function noteTagChips(n){
  const ts = n.tags||[];
  if(!ts.length) return '';
  return `<div style="display:flex;flex-wrap:wrap;gap:6px;margin-top:8px">${
    ts.map(x=>`<span class="badge">${esc(x)}</span>`).join('')}</div>`;
}
function noteTagToggle(tag){
  const on = (S.noteTags||[]).slice();
  const i = on.indexOf(tag);
  if(i>=0) on.splice(i,1); else on.push(tag);
  // A FILTER CHANGE RESETS THE OFFSET, or narrowing to two notes leaves the
  // reader standing on page 7 of 1 — which the pager then clamps, so the symptom
  // is a filter that appears to have matched nothing. `qSet`'s rule.
  S.noteTags = on; S.noteOffset = 0; renderTab();
}
function noteTagClear(){ S.noteTags=[]; S.noteOffset=0; renderTab(); }
// A tags field is typed, so it is split on commas HERE and normalized by the
// server — the console never decides what a tag may be, or there would be two
// vocabularies and the one a person sees would be the wrong one.
function readTags(){
  // TOLERANT OF THE FIELD BEING ABSENT, because ORG-12 removes it: an org note's
  // tags come from its own `#+FILETAGS:` line, so there is no input to read and
  // `val()` would throw on the missing element.
  const el = document.getElementById('ntags');
  return el ? el.value.split(',').map(x=>x.trim()).filter(x=>x.length) : [];
}
// ORG-12 on the console's side. The server refuses a `tags` field against an org
// note BY NAME, which is right for an API caller and would be a poor way for a
// person to find out — so the field is not offered, and the line that IS
// authoritative is named where the field used to be. The author can see it; that
// is the whole argument for the body winning.
function tagsFieldInner(tags){
  if(edFormat('note') === 'org'){
    return `<label>${t('tags')}</label>
      <div class="muted" style="font-size:12px;margin:-2px 0 10px">${t('orgtagshint')}</div>
      ${(tags&&tags.length)?`<div style="display:flex;flex-wrap:wrap;gap:6px;margin:-4px 0 10px">${
        tags.map(x=>`<span class="badge">${esc(x)}</span>`).join('')}</div>`:''}`;
  }
  return `<label>${t('tags')}</label><input id="ntags" value="${esc((tags||[]).join(', '))}" placeholder="${t('tagsph')}">
      <div class="muted" style="font-size:12px;margin:-6px 0 8px">${t('tagshint')}</div>`;
}
// WRAPPED IN AN ID, so the format switch can swap it in place. `edSetFormat` is a
// partial update by design (slice 1: a render pass discards a typed title), which
// means anything the format decides has to be repainted rather than re-rendered.
// The markup registers no delegated handler, so there is nothing to bracket.
function tagsField(tags){
  S.noteFormTags = tags || [];
  return `<div id="ntagswrap">${tagsFieldInner(tags)}</div>`;
}
// The editor's announcement, hooked by name (`01-base.js`'s `paletteKey` seam).
function edFormatChanged(key){
  if(key !== 'note') return;
  const w = document.getElementById('ntagswrap');
  if(w) w.innerHTML = tagsFieldInner(S.noteFormTags || []);
}
// ORG-12 AT THE WRITE, which hiding the box could not do. The tags field hides
// the wrapper but leaves `#ntags` in the DOM (it has to: `edSetFormat` swaps the
// two fragments in place rather than re-rendering), and `noteEdit` SEEDS that
// input from the note's own tags — so "an org note has no tags field" was true
// of what a reader saw and false of what `readTags` found. An org note could not
// be saved at all, because the server refuses a non-empty `tags` and the box
// that would empty it is the one that is hidden. `tags: []` was worse than a
// refusal: an empty list is a deliberate CLEAR on the server, and it wins over
// the tags a body's own `#+FILETAGS:` line carries.
// SO THE KEY IS OMITTED, never sent empty. Absent is the only spelling that
// leaves a body's own tags alone (`notes.rkt` `#:tags #f`), which is the same
// absent-versus-empty pair the tags field itself lives by.
function noteWriteBody(){
  const b = {title: val('nt'), body: edRead('note'), visibility: val('nv'),
             format: edFormat('note')};
  if (b.format !== 'org') b.tags = readTags();
  const tc = document.getElementById('ntpl');
  if (tc) b.template = tc.checked;
  return b;
}
// Export and "save to the repository" are the issue's fourth ask and they are
// the same two buttons on both surfaces, so they are composed once here rather
// than spelled out in each card.
function noteTools(key, titleId){
  // The LABEL follows the format, because `edExport` writes `.org` for an org
  // note — a button reading "Export .md" that produces a `.org` file would be
  // the kind of quietly wrong detail this console's own notes keep catching.
  const org = edFormat(key) === 'org';
  return `<div class="row" style="margin-top:10px;gap:8px">
    <div style="flex:0 0 auto"><button class="btn sm ghost" id="edexp_${key}"
      data-h-click="${H(()=>edExport(key, (document.getElementById(titleId)||{}).value||'note'))}"
      title="${esc(tRaw(org?'edexportorghint':'edexporthint'))}">${t(org?'edexportorg':'edexport')}</button></div>
    <div style="flex:0 0 auto"><button class="btn sm ghost"
      data-h-click="${H(()=>edToRepo(key, titleId))}"
      title="${t('edtorepohint')}">${t('edtorepo')}</button></div></div>`;
}
// READ-ONLY, AND THE TIMESTAMPS ARE NOT PARSED. `notes.created_at` and
// `updated_at` are TEXT `CURRENT_TIMESTAMP`, whose format differs by dialect —
// and worse, `new Date("2026-11-01 05:15:17")` is read as LOCAL time by most
// engines while the value is UTC, so a parsed timestamp is silently out by the
// viewer's own offset with nothing to catch it (CARD-3's trap). There are no
// epoch columns on this table, so the string is shown as stored and LABELLED
// UTC rather than converted wrongly.
// ORG-8 — THE MAP'S KEYS ARE THE ESCAPED TARGETS, and this is the one place
// that builds it. By the time `orgRender`'s rules run, a source `&` is `&amp;`,
// so a map keyed on what the server stored would miss every target containing
// one; escaping each key once here is what keeps that reasoning in a single
// place rather than inside the renderer.
function linkResolution(edges){
  if(!edges || !edges.links) return null;
  const m = {};
  for(const l of edges.links) m[esc(l.target)] = !l.broken;
  return m;
}
// ORG-15 — "what links here" ships with the table rather than waiting for the
// drawing, because in org-roam and Obsidian it is used far more than the graph
// picture is. Both directions are drawn, and a BROKEN link says WHY — `missing`
// or `ambiguous` — because the two have different remedies: create the note, or
// rename one of the two that share the title.
//
// THERE IS NOTHING HERE FOR AN EDGE THE READER MAY NOT SEE, and that is ORG-9
// rather than an omission: the server never reported one, so there is no count
// to draw and no row to leave blank.
// BOTH FORMATS HAVE OUTGOING LINKS since #191 (Markdown's `[[target]]` beside
// org's), so the panel is drawn whenever there is an edge in either direction.
// With neither there is no panel at all, rather than an empty heading.
//
// A LINK TO A SOURCE — a document or a bookmark the note cites — opens that
// source's own screen, and says which kind it is. The server resolved it for
// THIS reader, so one that is not theirs to open arrives here as an ordinary
// broken link.
// The other direction (#191): a bookmark or a document lists the notes that
// cite it, and this opens one of them. `go()` keeps `S.noteShow` when the tab
// it is going to is Notes, so the note is set first.
function noteOpenFrom(id){
  S.noteShow = id; S.noteEdit = null; edReset('note', '', 'nb', 'markdown');
  go('notes');
}
// ONE list for both screens. `hint` is the line shown when nothing cites the
// source yet, and it carries the link to type, because that is the remedy.
function citedByHTML(notes, heading, hint){
  const rows = (notes || []).map(n =>
    `<li><button class="btn sm ghost" data-h-click="${H(()=>noteOpenFrom(n.note_id))}">${esc(n.title)||t('untitled')}</button>
       ${n.label?`<span class="muted" style="font-size:12px">${esc(n.label)}</span>`:''}</li>`).join('');
  return `<div class="citedby" style="margin-top:14px"><h4 style="margin:0 0 6px">${esc(heading)}</h4>
    ${rows?`<ul class="org-edges">${rows}</ul>`:`<p class="muted" style="font-size:12px">${esc(hint)}</p>`}</div>`;
}
function noteSourceOpen(l){
  if(l.kind === 'document'){ S.repoDetail = l.object_id; go('repository'); }
  else go('research');
}
function noteEdgeList(edges, format){
  if(!edges) return '';
  const links = edges.links || [];
  const back = edges.backlinks || [];
  if(!links.length && !back.length) return '';
  const typed = l => /^(doc|bookmark):/i.test(l.target);
  const reason = l => t(l.reason==='ambiguous'?'orgambiguous':(typed(l)?'srcmissing':'orgmissing'));
  const open = l => l.kind==='document' || l.kind==='bookmark'
    ? `<button class="btn sm ghost" data-h-click="${H(()=>noteSourceOpen(l))}">${esc(l.title||l.target)}</button>
        <span class="badge">${t(l.kind==='document'?'srcdoc':'srcbookmark')}</span>`
    : `<button class="btn sm ghost" data-h-click="${H(()=>noteShow(l.note_id))}">${esc(l.title||l.target)}</button>`;
  const out = links.map(l => l.broken
    ? `<li><span class="org-link broken">${esc(l.label||l.target)}</span>
        <span class="muted" style="font-size:12px">${t('orgbroken')} — ${reason(l)}: <span class="mono">${esc(l.target)}</span></span></li>`
    : `<li>${open(l)}
        ${l.label&&l.label!==l.title?`<span class="muted" style="font-size:12px">${esc(l.label)}</span>`:''}</li>`).join('');
  const inbound = back.map(b =>
    `<li><button class="btn sm ghost" data-h-click="${H(()=>noteShow(b.note_id))}">${esc(b.title)||t('untitled')}</button></li>`).join('');
  const col = (label, body) => `<div style="flex:1"><label>${esc(label)}</label>
      ${body?`<ul class="org-edges">${body}</ul>`:`<p class="muted">—</p>`}</div>`;
  return `<div class="row" style="margin-top:12px;gap:16px;align-items:flex-start">
    ${col(tRaw('orglinks'), out)}${col(tRaw('orgbacklinks'), inbound)}</div>`;
}
function noteViewCard(n, edges){
  const mine = n.owner_user_id === S.me.user_id;
  return `<div class="card" id="notecard">
    <h3 style="margin-top:0">${esc(n.title)||t('untitled')}
      <span class="badge" title="${esc(visLabel(n.visibility))}">${esc(visShort(n.visibility))}</span>${mine?` <span class="badge ok">${t('mine')}</span>`:''}${n.template?` <span class="badge">${t('notetpl')}</span>`:''}</h3>
    <div class="md">${bodyRender(n.body, n.format, linkResolution(edges))}</div>
    ${noteEdgeList(edges, n.format)}
    <div class="muted" style="font-size:12px;margin-top:10px">
      ${t('created')}: ${esc(n.created_at)} UTC · ${t('updated')}: ${esc(n.updated_at)} UTC
      · <span class="mono">${esc(n.id)}</span></div>
    <div class="row" style="margin-top:10px;gap:8px">
      <div style="flex:0 0 auto"><button class="btn sm"
        data-h-click="${H(()=>noteEdit(n.id, n.body, n.title, n.visibility, n.tags, n.format, n.template))}">${t('edit')}</button></div>
      <div style="flex:0 0 auto"><button class="btn sm ghost"
        data-h-click="${H(()=>graphOpen(n.id))}"
        title="${t('ngraphhint')}">${t('ngraph')}</button></div>
      <div style="flex:0 0 auto"><button class="btn sm ghost"
        data-h-click="${H(()=>noteDownloadOrg(n.id))}"
        title="${t('orgdownloadhint')}">${t('orgdownload')}</button></div>
      <div style="flex:0 0 auto"><button class="btn sm ghost"
        data-h-click="${H(()=>noteViewClose())}">${t('close')}</button></div>
    </div></div>`;
}
// ORG-11 — DOWNLOADING THE SAVED NOTE, which is a different thing from the
// editor's own export and is named differently for that reason. `edExport`
// writes what is in the BOX, draft and all, and composes no keywords; this asks
// the SERVER for the note as a file, so what lands on disk is what
// `POST /api/notes/import` round-trips byte for byte.
//
// IT IS A FETCH AND A BLOB RATHER THAN A NAVIGATION, because a browser
// navigation carries no bearer and this JSON API deliberately has no session
// cookie (#27, #43's ticket exists for exactly that gap). The filename comes
// from the server's own `Content-Disposition`, so the two cannot disagree about
// what the file is called.
async function noteDownloadOrg(id){
  const r = await fetch('/api/notes/' + encodeURIComponent(id) + '?as=org',
                        { headers: { Authorization: 'Bearer ' + S.token } });
  if(!r.ok){ toast(tRaw('error')||'error'); return; }
  const text = await r.text();
  const cd = r.headers.get('content-disposition') || '';
  const m = /filename="([^"]+)"/.exec(cd);
  try {
    const url = URL.createObjectURL(new Blob([text], { type: 'text/plain;charset=utf-8' }));
    const a = document.createElement('a');
    a.href = url; a.download = m ? m[1] : 'note.org';
    document.body.appendChild(a); a.click(); a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 0);
  } catch (e) { toast(tRaw('edexportfail')); }
}
// …and the other direction. The route's body IS the file, so this posts the text
// with no JSON wrapper — which is also why it reads the file with `.text()`
// rather than handing the browser's File straight to fetch: a stated encoding
// beats whatever a filesystem offered.
async function doImportOrg(el){
  const f = el.files && el.files[0];
  if(!f) return;
  el.value = '';                                    // so picking the same file twice works
  const text = await f.text();
  const r = await api('/api/notes/import?visibility=team',
                      { method: 'POST', raw: text, contentType: 'text/plain; charset=utf-8' });
  if(r.ok){ toast(tRaw('orgimported') + ' ' + (r.json.title || ''), true); renderTab(); }
  else toast((r.json && r.json.error) || 'error');
}
function orgImportStrip(){
  return `<div class="row" style="margin-top:10px;gap:8px;align-items:center">
    <div style="flex:0 0 auto"><label class="btn sm ghost" style="margin:0;cursor:pointer">
      ${t('orgimport')}<input type="file" accept=".org,text/plain" style="display:none"
        data-h-change="${H((el)=>doImportOrg(el))}"></label></div>
    <div class="muted" style="font-size:12px">${t('orgimporthint')}</div></div>`;
}
function noteShow(id){ S.noteShow=id; S.noteEdit=null; edReset('note','', 'nb', 'markdown'); renderTab(); }
function noteViewClose(){ S.noteShow=null; renderTab(); }
// The FORMAT is set here and not re-asserted on every render, for `editorHTML`'s
// own reason: opening a note is what declares which renderer its body wants, and
// a format re-read on each pass would undo the toolbar's own switch.
function noteEdit(id, body, title, vis, tags, format, template){
  S.noteEdit=id; S.noteShow=null;
  noteDraftSeed(title, vis, tags, template);
  // THE SEED IS THE SOURCE FOR THE RENDER IT TRIGGERS. `renderTab` reads the
  // form into the draft before replacing it — the seam that keeps a typed title
  // across a toolbar press — and for THIS caller that read is the wrong job: the
  // form on screen belongs to the note you are leaving, so it put an empty title
  // straight back over the one just seeded. Opening a note to edit it then showed
  // a blank title, and Save STORED the blank — which is why the org-note case in
  // `demo-validate.mjs` could not save a note without clearing its title.
  S.noteDraftFresh = true;
  edReset('note', body, 'nb', format);
  renderTab();
}
function noteEditCancel(){ S.noteEdit=null; noteFormReset(); edReset('note', '', 'nb', 'markdown'); renderTab(); }
async function doSaveNote(){
  const r=await api('/api/notes/'+S.noteEdit,{method:'PUT', body:noteWriteBody()});
  if(r.ok){ S.noteEdit=null; noteFormReset(); edReset('note','', 'nb'); toast(tRaw('saved'),true); renderTab(); }
  else toast((r.json&&r.json.error)||tRaw('error'));
}
async function doCreateNote(){ const r=await api('/api/notes',{method:'POST',body:noteWriteBody()});
  if(r.ok){ noteFormReset(); edReset('note','', 'nb'); toast(tRaw('created'),true); renderTab(); }
  else toast((r.json&&r.json.error)||tRaw('error')); }
// ONE send, #174's shape: the flag IS the guard and the pending state, there is
// no `await` between the check and the set, and it is cleared in a `finally` or
// one network error leaves the button dead for the rest of the session. A model
// call against the team's budget is exactly what must not be fired twice by a
// double click.
async function doAutoTag(id){
  if(S.autoTagging) return;
  S.autoTagging = id;
  renderTab();
  try {
    const r = await api('/api/notes/'+id+'/autotag', {method:'POST', body:{}});
    if(!r.ok){ toast((r.json&&r.json.error)||'error'); return; }
    const added = r.json.added||[], dropped = r.json.dropped||[];
    // "it proposed nothing" and "it proposed things I could not use" are
    // different answers and the toast says which
    if(added.length) toast(tRaw('autotagged')+' '+added.join(', '), true);
    else if(dropped.length) toast(tRaw('autotagnone')+' ('+dropped.length+')');
    else toast(tRaw('autotagnone'));
    renderTab();
  } finally { S.autoTagging = null; }
}
async function doShare(id){ const uid=document.getElementById('sh_'+id).value;
  const r=await api('/api/notes/'+id+'/share',{method:'POST',body:{user_id:uid,permission:'notes:read'}});
  toast(r.ok?tRaw('shared'):((r.json&&r.json.error)||tRaw('error')), r.ok); }
async function doDelNote(id){
  // It asked for nothing before this: one press deleted a note with no undo.
  // Every other destructive control here confirms (`doRemoveMember`, the workers
  // card), and a note is somebody's writing.
  if(!confirm(tRaw('notedelconfirm'))) return;
  const r=await api('/api/notes/'+id,{method:'DELETE'});
  if(r.ok){
    toast(tRaw('deleted'),true);
    // #321: only the list changed, unless the deleted note was open in the card
    // above it, which has to close; that one still re-renders the tab.
    const open = S.noteEdit===id || S.noteShow===id;
    if(S.noteEdit===id){ S.noteEdit=null; noteFormReset(); edReset('note','', 'nb'); }
    if(S.noteShow===id) S.noteShow=null;
    if(open || !(await notesListRefresh())) renderTab();
  } else toast((r.json&&r.json.error)||tRaw('error'));
}

// #321: each card on this tab has its own id and builder, so a member or token
// change swaps that card (and the audit card, which every one of those writes
// adds to) instead of re-reading the whole tab.
function teamMembersCard(members){
  const manage=canManage();
  const me = S.me ? S.me.user_id : null;
  const ROLES=['owner','admin','member','viewer'];
  const rows=members.map(m=>{
    const own = m.user_id===me;
    const roleCell = (manage && !own)
      ? `<select data-h-change="${H((el,ev)=>doSetMemberRole(m.user_id, el.value))}">${
           ROLES.map(x=>`<option value="${x}"${x===m.role?' selected':''}>${esc(x)}</option>`).join('')}</select>`
      : `<span class="badge">${esc(m.role)}</span>`;
    const act = (manage && !own)
      ? `<button class="btn sm ghost" data-h-click="${H((el,ev)=>doRemoveMember(m.user_id, m.username))}">${t('remove')}</button>`
      : '';
    return `<tr><td>${esc(m.username)}</td><td>${roleCell}</td><td class="mono muted">${esc(m.user_id.slice(0,8))}…</td><td>${act}</td></tr>`;
  }).join('');
  return `<div class="card" id="tmembers"><table><thead><tr><th>${t('user')}</th><th>${t('role')}</th><th>id</th></tr></thead><tbody>${rows}</tbody></table></div>`;
}
function teamTokensCard(tokens){
  if(!canManage()) return '';
  const tokRows = tokens.map(x=>`<tr><td>${esc(x.name||'—')}</td><td class="mono muted">${esc(x.prefix)}…</td><td class="mono muted">${(x.scopes||[]).map(esc).join(' ')}</td><td>${x.status==='active'?'<span class="badge ok">active</span>':'<span class="badge">'+esc(x.status)+'</span>'}</td><td>${x.status==='active'?`<button class="btn sm ghost" data-h-click="${H((el,ev)=>doRevokeToken((x.id)))}">${t('revoke')}</button>`:''}</td></tr>`).join('');
  const newTokBox = S.newToken ? `<div class="card" style="border-color:var(--ok);margin:0 0 10px"><b>New token — copy now, shown once:</b><br><span class="mono" style="word-break:break-all">${esc(S.newToken)}</span></div>` : '';
  return `<div class="card" id="ttokens" style="margin-top:14px"><h3>${t('apitokens')}</h3>${newTokBox}
      <div class="row" style="align-items:end;margin-bottom:8px"><div><label>${t('name')||'name'}</label><input id="tkn"></div>
      <div><label>scopes</label><input id="tks" value="*:read"></div>
      <div><button class="btn sm" data-h-click="${H((el,ev)=>doCreateToken())}">${t('createtoken')}</button></div></div>
      <table><thead><tr><th>name</th><th>prefix</th><th>scopes</th><th>status</th><th></th></tr></thead><tbody>${tokRows}</tbody></table></div>`;
}
function teamAuditCard(audits){
  if(!canManage()) return '';
  const audRows = audits.slice(0,20).map(a=>`<tr><td class="mono muted">${esc((a.at||'').replace('T',' ').slice(0,19))}</td><td>${esc(a.action)}</td><td class="mono muted">${esc((a.actor_id||'').slice(0,8))}</td><td class="mono muted">${a.resource_type?esc(a.resource_type)+' '+esc((a.resource_id||'').slice(0,8)):''}</td></tr>`).join('');
  return `<div class="card" id="taudit" style="margin-top:14px"><h3>${t('audit')} <span class="muted" style="font-size:13px">— recent activity</span></h3>
      <table><thead><tr><th>time</th><th>action</th><th>actor</th><th>resource</th></tr></thead><tbody>${audRows}</tbody></table></div>`;
}
// The three reads go out together; they depend on none of each other, and they
// used to be three sequential round trips.
async function teamView(){
  const manage=canManage();
  const none = Promise.resolve({ok:false});
  const [r, tks, aud] = await Promise.all([api('/api/members'),
    manage ? api('/api/tokens') : none, manage ? api('/api/audit') : none]);
  const members = r.ok ? r.json.members : [];
  const tokens = tks.ok ? tks.json.tokens : [];
  const audits = aud.ok ? aud.json.audit : [];
  // #177: THREE statuses, not two. A feature is on; or this team turned it off;
  // or a layer ABOVE this team did, which a team cannot undo — the attempt is a
  // 409 naming the layer (FEAT-1's tighten-only rule). So where `disabled_by` is
  // not "team" there is no Enable control at all, rather than a button whose
  // only outcome is a refusal. Disable stays available even then: a team
  // recording its own intention survives the instance's switch being flipped
  // back, which is the one thing that makes the team row worth keeping.
  const featRows = (S.featRows||[]).map(x=>{
    const f=x.feature, on=x.enabled, by=x.disabled_by||'';
    const above = !on && by && by!=='team';
    const status = on ? `<span class="badge ok">${t('featon')}</span>`
                      : `<span class="badge">${t('featoff')}</span>`;
    const act = above ? `<span class="muted" style="font-size:12px">${t('featlocked')}</span>`
      : `<button class="btn sm ghost" data-h-click="${H((el,ev)=>doToggleFeature((f),(!on)))}">${on?t('disable'):t('enable')}</button>`;
    return `<tr><td class="mono">${esc(f)}</td><td>${status}</td><td class="mono muted">${esc(by)}</td><td>${act}</td></tr>`;
  }).join('');
  const featCard = manage ? `<div class="card" style="margin-top:14px"><h3>${t('features')} <span class="muted" style="font-size:13px">— activate / deactivate</span></h3>
      <table><thead><tr><th>feature</th><th>status</th><th>${t('featdecided')}</th><th></th></tr></thead><tbody>${featRows}</tbody></table></div>` : '';
  return `<h2>${t('team')}</h2>
    ${teamMembersCard(members)}
    <div class="card" style="margin-top:14px"><h3>${t('addmember')}</h3>
      <div class="row"><div><label>${t('user')}</label><input id="mu"></div><div><label>${t('pass')}</label><input id="mp" type="password"></div>
      <div><label>${t('role')}</label><select id="mr"><option>member</option><option>admin</option><option>viewer</option></select></div></div>
      <button class="btn" data-h-click="${H((el,ev)=>doAddMember())}">${t('addmember')}</button>
    </div>
    <div class="card" style="margin-top:14px"><h3>${t('chpw')}</h3>
      <label>${t('curpw')}</label><input id="pc" type="password">
      <label>${t('newpw')}</label><input id="pn" type="password">
      <button class="btn" data-h-click="${H((el,ev)=>doChangePw())}">${t('updpw')}</button>
    </div>${featCard}${teamTokensCard(tokens)}${teamAuditCard(audits)}`;
}
// Swap one Team card from its own read; fall back to a tab render if it is not
// on screen. The audit card is refreshed beside it, because the write it follows
// is an audited action.
const TEAM_CARDS = {
  tmembers: ['/api/members', j => teamMembersCard(j.members||[])],
  ttokens:  ['/api/tokens',  j => teamTokensCard(j.tokens||[])],
  taudit:   ['/api/audit',   j => teamAuditCard(j.audit||[])],
};
async function teamRefresh(id){
  const one = async (k) => cardSwap(k, async () => {
    const r = await api(TEAM_CARDS[k][0]);
    return r.ok ? TEAM_CARDS[k][1](r.json) : null;
  });
  const [swapped] = await Promise.all([one(id), one('taudit')]);
  if (!swapped) renderTab();
}
async function doToggleFeature(name,on){
  const r=await api('/api/features/'+name,{method:'POST',body:{enabled:on}});
  if(r.ok){ toast(name+(on?' enabled':' disabled'),true); render(); } else toast(r.json.error||'error');
}
async function doCreateToken(){
  const scopes=val('tks').split(/\s+/).filter(Boolean);
  const r=await api('/api/tokens',{method:'POST',body:{name:val('tkn'),scopes}});
  if(r.ok){ S.newToken=r.json.token; toast('token created',true); teamRefresh('ttokens'); } else toast(r.json.error||'error');
}
async function doRevokeToken(id){
  const r=await api('/api/tokens/'+id,{method:'DELETE'});
  if(r.ok){ toast('revoked',true); teamRefresh('ttokens'); } else toast(r.json.error||'error');
}
async function doChangePw(){
  const r=await api('/api/password',{method:'POST',body:{current_password:val('pc'),new_password:val('pn')}});
  // issue #54: the server revokes every session the old password could have minted,
  // including this one, so the token in hand is already dead — sign out rather than
  // let the next request fail with a bare 401.
  if(r.ok){ toast(tRaw('pwsignedout'),true); logout(); }
  else toast(r.json.error||'error');
}
async function doSetMemberRole(uid, role){
  const r=await api('/api/members/'+uid,{method:'PATCH',body:{role}});
  if(r.ok){ toast(tRaw('rolechanged'),true); teamRefresh('tmembers'); } else toast(r.json.error||'error');
}
async function doRemoveMember(uid, name){
  if(!confirm(tRaw('removeconfirm').replace('{name}', name))) return;
  const r=await api('/api/members/'+uid,{method:'DELETE'});
  if(r.ok){ toast(tRaw('memberremoved'),true); teamRefresh('tmembers'); } else toast(r.json.error||'error');
}
async function doAddMember(){ const r=await api('/api/members',{method:'POST',body:{username:val('mu'),password:val('mp'),role:val('mr')}});
  // the add form is outside the members card, so the swap does not clear it
  if(r.ok){ for(const id of ['mu','mp']){ const el=document.getElementById(id); if(el) el.value=''; }
    toast('added',true); teamRefresh('tmembers'); } else toast(r.json.error||'error'); }

function canManage(){ if(!S.me) return false; if(S.me.is_operator) return true;
  return (S.me.permissions||[]).some(p=>p==='*:*'||p==='settings:manage'||p==='*:manage'); }
// issue #55: a budget that has stopped the team's queued work says so HERE,
// where the limits are, naming the dimension and who can raise it. Without it an
// over-budget team sees jobs sitting in `queued` and reads it as a hang — which
// is exactly how it was read.
function quotaHeldCard(held){
  if(!held) return '';
  const fill = (k)=>t(k).replace('{dimension}', esc(held.dimension||''))
                        .replace('{used}', esc(String(held.used)))
                        .replace('{limit}', esc(String(held.limit)));
  const body = held.scope==='org' ? fill('quotaheldorg') : fill('quotaheldteam');
  // resets_at is epoch SECONDS and absent for a sliding window, so the sentence
  // is only added when the server actually named a boundary
  const when = held.resets_at ? ' '+t('quotaresets').replace('{when}',
                 esc(new Date(held.resets_at*1000).toLocaleString())) : '';
  // an org-tier limit is not the team operator's to raise, so do not promise it
  const who = (S.me && S.me.is_operator && held.scope!=='org') ? t('quotaraiseop') : t('quotaraiseask');
  return `<div class="card" style="border-color:var(--warn,#c9a227);margin-bottom:14px">
      <h3>⏸ ${t('quotaheldtitle')}</h3><p style="margin:0">${body}${when} ${who}</p></div>`;
}
async function usageView(){
  const r=await api('/api/usage'); const q=r.ok?r.json.quota:[];
  const held=r.ok?r.json.held:null;
  const tr=await api('/api/tools'); const tools=tr.ok?tr.json.tools:[];
  const pr=await api('/api/plugins'); const plugins=pr.ok?pr.json.plugins:[];
  const op=await api('/api/oop'); const oops=op.ok?op.json.plugins:[];
  // A person's own notification address and opt-outs. No permission — their own
  // rows, the rule `GET /api/sessions` already follows — and it lives on Usage
  // because that tab is in the base list, so it is the one screen every member
  // can reach. There is no account tab, and inventing one for two controls would
  // be a tab most people never open.
  const mpr=await api('/api/email-prefs'); if(mpr.ok) S.mailP=mpr.json;
  const opForm = S.me.is_operator ? `<div class="card" style="margin-top:14px"><h3>${t('setquota')}</h3>
      <div class="row"><div><label>${t('dimension')}</label><select id="qd"><option>ai.tokens.total</option><option>ai.requests</option><option>ai.concurrency</option></select></div>
      <div><label>${t('limit')}</label><input id="ql" value="50"></div></div>
      <button class="btn" data-h-click="${H((el,ev)=>doSetQuota())}">${t('setquota')}</button></div>` : '';
  return `<h2>${t('usage')}</h2>
    ${usageQuotaHTML(q, held)}${opForm}
    ${usageToolsHTML(tools, plugins, oops)}
    ${myNotifyCard()}`;
}
// #321: setting a quota swaps the figures, toggling a tool swaps the tools card.
// Neither re-reads the other, and the notification card below keeps whatever a
// person was typing into it.
function usageQuotaHTML(q, held){
  const rows=q.map(d=>`<tr><td class="mono">${esc(d.dimension)}</td><td>${d.used}</td><td>${d.limit}</td><td>${d.remaining}</td>
      <td class="muted">${d.resets_at?esc(new Date(d.resets_at*1000).toLocaleString()):'—'}</td></tr>`).join('');
  return `<div id="uquota">${quotaHeldCard(held)}
    <div class="card"><table><thead><tr><th>${t('dimension')}</th><th>used</th><th>limit</th><th>remaining</th><th>${t('resets')}</th></tr></thead><tbody>${rows}</tbody></table></div></div>`;
}
function usageToolsHTML(tools, plugins, oops){
  const manage=canManage();
  const toolRows=tools.map(x=>`<tr><td class="mono">${esc(x.name)}</td><td class="mono muted">${esc(x.permission)}</td>
      <td>${x.source==='built-in'?'<span class="badge">built-in</span>':`<span class="badge ok">🔌 ${esc(x.source)}</span>`}</td>
      <td>${x.enabled?'<span class="badge ok">on</span>':'<span class="badge">off</span>'}</td>
      <td>${manage?`<button class="btn sm ghost" data-h-click="${H((el,ev)=>doToggleTool((x.name),(!x.enabled)))}">${x.enabled?t('disable'):t('enable')}</button>`:''}</td></tr>`).join('');
  // issue #43: a plugin with a page gets a link. Opening it needs a ticket — the
  // page is authenticated and a browser navigation carries no bearer — so the
  // link mints one and opens the URL the server hands back.
  const plugLine = plugins.length ? `<p class="muted" style="margin:0 0 8px">🔌 ${plugins.map(p=>
    p.bundle ? `<a href="#" data-h-click="${H((el,ev)=>{pluginOpen(p.id);return false})}">${esc(p.name)}</a> v${esc(p.version)}`
             : esc(p.name)+' v'+esc(p.version)).join(', ')}</p>` : '';
  const oopLine = oops.length ? `<p class="muted" style="margin:0 0 8px">🛡️ sandboxed: ${oops.map(p=>esc(p.name)+' <span class="mono">['+(p.scopes||[]).map(esc).join(', ')+']</span>').join(' · ')}</p>` : '';
  return `<div class="card" id="utools" style="margin-top:14px"><h3>${t('tools')} <span class="muted" style="font-size:13px">— agent capabilities</span></h3>
      ${plugLine}${oopLine}
      <table><thead><tr><th>${t('tool')}</th><th>permission</th><th>source</th><th>status</th><th></th></tr></thead><tbody>${toolRows}</tbody></table></div>`;
}
async function usageQuotaRefresh(){
  if(!await cardSwap('uquota', async()=>{ const r=await api('/api/usage');
      return r.ok ? usageQuotaHTML(r.json.quota||[], r.json.held) : null; })) renderTab();
}
async function usageToolsRefresh(){
  if(!await cardSwap('utools', async()=>{
      const [tr,pr,op]=await Promise.all([api('/api/tools'),api('/api/plugins'),api('/api/oop')]);
      return tr.ok ? usageToolsHTML(tr.json.tools||[], pr.ok?pr.json.plugins:[], op.ok?op.json.plugins:[]) : null; })) renderTab();
}
async function doSetQuota(){ const r=await api('/api/quota',{method:'POST',body:{dimension:val('qd'),limit:parseInt(val('ql'),10),window:'day'}});
  if(r.ok){ toast('updated',true); await usageQuotaRefresh(); } else toast(r.json.error||'error'); }
async function doToggleTool(name,enabled){ const r=await api('/api/tools/'+name,{method:'POST',body:{enabled}});
  if(r.ok){ toast(name+(enabled?' enabled':' disabled'),true); await usageToolsRefresh(); } else toast(r.json.error||'error'); }

