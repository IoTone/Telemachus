// plugins/diana/landing/voice.js — Diana's voice page, shared by both doors.
//
// The signed-in page (plugins/diana/bundle/index.html) and the public one
// (plugins/public-diana/landing/index.html) both load this one file, so the two
// cannot drift. It lives in diana's PUBLIC landing directory because the public
// page has no session and could not load it from the authenticated bundle; it
// is a static script with nothing secret in it.
//
// The page says which door it is on through <body> data attributes, because the
// bundle policy refuses inline script:
//   data-endpoint   where a question is POSTed
//   data-auth       "bearer" (the console's session token) or "none"
//   data-corpus     a fixed corpus; absent means the page offers a field for one
//   data-corpora    where the folders the caller may ask about are listed; the
//                   field is then a <select> filled from it
//   data-graph      the signed-in page only: where an entity's neighbourhood is
//                   read (GET <data-graph><id>/graph), for Back and the hop toggle
//   data-speak      the signed-in page only: where a piece of an answer is spoken
//                   (POST {text, voice}). With it the page asks for the first
//                   piece to be spoken with the answer and fetches the rest while
//                   that piece plays (VAG-37); without it the whole answer comes
//                   back as one recording, as before
//   data-speak-rest the public page only: where a later piece of an answer is
//                   spoken by token (POST {token, n}). The server keeps the rest
//                   of the answer and the page never sends text to be spoken, so
//                   the public door is not a free speech route (VAG-38)
//
// Everything the server sends is written with textContent, never innerHTML: an
// answer and a document's excerpt are somebody's words.
(() => {
  'use strict';
  const body = document.body;
  const ENDPOINT = body.dataset.endpoint;
  const SPEAK = body.dataset.speak || null;
  const SPEAK_REST = body.dataset.speakRest || null;
  const AUTH = body.dataset.auth || 'bearer';
  const TARGET_RATE = 16000;
  const MAX_SECONDS = 30;
  const $ = (id) => document.getElementById(id);

  const params = new URLSearchParams(location.search);
  const fixedCorpus = body.dataset.corpus || (AUTH === 'none' ? params.get('c') : null);
  const corpusField = $('corpus');
  const wanted = () => params.get('corpus') || localStorage.getItem('diana_corpus') || '';
  const bare = (c) => String(c || '').replace(/\/+$/, '');
  if (corpusField) {
    if (fixedCorpus) corpusField.closest('label').hidden = true;
    else if (corpusField.tagName === 'SELECT') fillFolders();
    else corpusField.value = wanted() || 'pickleball';
  }

  // The folders this caller may ask about, as a drop-down. Each option says how
  // many searchable documents the folder holds. If the list cannot be read the
  // saved folder is still offered, so the page keeps working.
  function option(value, text) {
    const o = document.createElement('option');
    o.value = value; o.textContent = text;
    return o;
  }
  async function fillFolders() {
    const want = bare(wanted());
    let list = [];
    try {
      const r = await fetch(body.dataset.corpora, { headers: headers() });
      if (r.ok) list = (await r.json()).corpora || [];
    } catch (_) {}
    corpusField.replaceChildren();
    if (!list.length && want) corpusField.appendChild(option(want, want));
    if (!list.length && !want) corpusField.appendChild(option('', 'No folders with searchable documents'));
    for (const c of list) corpusField.appendChild(option(c.name, c.name + ' (' + c.documents + ')'));
    if (want && list.some((c) => c.name === want)) corpusField.value = want;
  }
  const corpus = () => fixedCorpus || (corpusField && corpusField.value.trim()) || '';

  const history = [];
  let ctx = null, playing = null, rec = null, busy = false;

  // ---- the graph the conversation is walking (signed-in page only) ---------
  // The server sends nodes and edges with each answer and says which entity is
  // the focus; the page keeps that focus and sends it back, so a follow-up that
  // names nothing stays where it was. Back and the hop toggle redraw from the
  // graph read alone, with no model call.
  const GRAPH = body.dataset.graph || null;
  const graph = { focus: null, stack: [], hops: 1, nodes: [], seq: 0 };

  function status(text, bad) {
    const s = $('status');
    s.textContent = text || '';
    s.classList.toggle('bad', !!bad);
  }

  // ---- the turn clock ------------------------------------------------------
  // How long a question has been waiting: from the moment it is sent to the
  // first sound of its answer, or to the written answer when nothing is spoken.
  // The bar fills against CLOCK_FULL seconds and its colour is the band the
  // wait is in: under 5 s green, under 10 yellow, under 15 orange, red after.
  // It ticks only while a question is in flight, so an idle page draws nothing.
  const CLOCK_FULL = 20;
  const CLOCK_BANDS = [[5, 'green'], [10, 'yellow'], [15, 'orange']];
  const clock = { t0: 0, frame: 0, running: false, wrap: null, fill: null, label: null };
  (() => {
    const wrap = el('div', 'clock');
    wrap.id = 'clock';
    wrap.hidden = true;
    const track = el('div', 'clock-track');
    const fill = el('div', 'clock-fill');
    track.appendChild(fill);
    const label = el('span', 'clock-label', '');
    wrap.append(track, label);
    $('status').before(wrap);
    Object.assign(clock, { wrap, fill, label });
  })();

  function clockBand(secs) {
    for (const [limit, band] of CLOCK_BANDS) if (secs < limit) return band;
    return 'red';
  }

  function paintClock(secs, suffix) {
    clock.fill.style.width = Math.min(100, (secs / CLOCK_FULL) * 100) + '%';
    clock.wrap.dataset.band = clockBand(secs);
    clock.label.textContent = secs.toFixed(1) + ' s' + (suffix || '');
  }

  function startClock() {
    cancelAnimationFrame(clock.frame);
    clock.t0 = performance.now();
    clock.running = true;
    clock.wrap.hidden = false;
    clock.wrap.classList.remove('done', 'failed');
    clock.wrap.removeAttribute('aria-label');
    const tick = () => {
      if (!clock.running) return;
      paintClock((performance.now() - clock.t0) / 1000);
      clock.frame = requestAnimationFrame(tick);
    };
    tick();
  }

  // how: 'heard' (the first sound played), 'shown' (a written answer and no
  // speech) or 'failed' (no answer at all). Only the first call counts.
  function stopClock(how) {
    if (!clock.running) return;
    clock.running = false;
    cancelAnimationFrame(clock.frame);
    const secs = (performance.now() - clock.t0) / 1000;
    const suffix = how === 'heard' ? ' to the first word'
                 : how === 'shown' ? ' to the answer' : ' — no answer';
    paintClock(secs, suffix);
    clock.wrap.classList.add('done');
    clock.wrap.classList.toggle('failed', how === 'failed');
    clock.wrap.setAttribute('aria-label', 'Waited ' + secs.toFixed(1) + ' seconds' + suffix);
  }

  function headers() {
    const h = { 'Content-Type': 'application/json' };
    if (AUTH === 'bearer') {
      const t = localStorage.getItem('tmx_token');
      if (t) h.Authorization = 'Bearer ' + t;
    }
    return h;
  }

  // The context is made on a tap and resumed on every tap: iOS will neither
  // record nor play through one that was not started by a gesture.
  function audio() {
    if (!ctx) ctx = new (window.AudioContext || window.webkitAudioContext)();
    if (ctx.state === 'suspended') ctx.resume();
    return ctx;
  }

  // Each answer's speech is one TURN. Stopping, or asking again, moves to a new
  // turn, and a piece that arrives for an old turn is dropped rather than played
  // over the new answer.
  let speechTurn = 0;
  function stopSpeaking() {
    speechTurn++;
    if (playing) { try { playing.stop(); } catch (_) {} playing = null; }
  }

  // ---- recording: raw samples in, a 16 kHz mono WAV out --------------------
  // MediaRecorder would be shorter, but Safari records MP4/AAC and Chrome
  // WebM/Opus, and the transcriber wants a WAV. Taking the samples ourselves
  // gives one format on every browser.
  async function startRecording() {
    if (!window.isSecureContext || !navigator.mediaDevices) {
      status('The microphone needs HTTPS on a phone. You can still type a question.', true);
      return;
    }
    const ac = audio();
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({ audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true } });
    } catch (e) {
      status('No microphone: ' + e.message, true);
      return;
    }
    const src = ac.createMediaStreamSource(stream);
    const proc = ac.createScriptProcessor(4096, 1, 1);
    const mute = ac.createGain();
    mute.gain.value = 0;
    const chunks = [];
    proc.onaudioprocess = (ev) => chunks.push(new Float32Array(ev.inputBuffer.getChannelData(0)));
    src.connect(proc); proc.connect(mute); mute.connect(ac.destination);
    const timer = setTimeout(() => { if (rec) finishRecording(); }, MAX_SECONDS * 1000);
    rec = { stream, src, proc, mute, chunks, rate: ac.sampleRate, timer };
    $('talk').classList.add('live');
    $('talk').textContent = 'Listening… tap to ask';
    status('');
  }

  function finishRecording() {
    const r = rec; rec = null;
    clearTimeout(r.timer);
    r.src.disconnect(); r.proc.disconnect(); r.mute.disconnect();
    r.stream.getTracks().forEach((t) => t.stop());
    $('talk').classList.remove('live');
    $('talk').textContent = 'Tap to talk';
    const n = r.chunks.reduce((a, c) => a + c.length, 0);
    if (n < r.rate * 0.3) { status('That was too short to hear.'); return; }
    const all = new Float32Array(n);
    let at = 0;
    for (const c of r.chunks) { all.set(c, at); at += c.length; }
    // Whisper answers silence with a confident "Thank you." (measured), which
    // would then be asked of the corpus as if somebody had said it. A recording
    // whose loudest stretch is below speech level is not sent.
    if (loudest(all, r.rate) < SPEECH_RMS) { status("I couldn't hear you — try again, a little closer."); return; }
    ask({ audio: toBase64(wav16k(all, r.rate)) });
  }

  // The RMS of the loudest 100 ms window. Speech into a phone sits well above
  // 0.02; a quiet room is around 0.001.
  const SPEECH_RMS = 0.01;
  function loudest(samples, rate) {
    const w = Math.max(1, Math.floor(rate / 10));
    let best = 0;
    for (let i = 0; i + w <= samples.length; i += w) {
      let sum = 0;
      for (let j = i; j < i + w; j++) sum += samples[j] * samples[j];
      best = Math.max(best, Math.sqrt(sum / w));
    }
    return best;
  }

  // Averaging each output sample over the input samples it covers is a crude
  // low-pass, which is enough for speech going to a transcriber.
  function wav16k(samples, rate) {
    const ratio = rate / TARGET_RATE;
    const n = Math.floor(samples.length / ratio);
    const pcm = new Int16Array(n);
    for (let i = 0; i < n; i++) {
      const from = Math.floor(i * ratio), to = Math.min(samples.length, Math.floor((i + 1) * ratio));
      let sum = 0;
      for (let j = from; j < to; j++) sum += samples[j];
      const v = Math.max(-1, Math.min(1, sum / Math.max(1, to - from)));
      pcm[i] = v < 0 ? v * 0x8000 : v * 0x7fff;
    }
    const buf = new ArrayBuffer(44 + pcm.byteLength);
    const d = new DataView(buf);
    const tag = (o, s) => { for (let i = 0; i < 4; i++) d.setUint8(o + i, s.charCodeAt(i)); };
    tag(0, 'RIFF'); d.setUint32(4, 36 + pcm.byteLength, true); tag(8, 'WAVE');
    tag(12, 'fmt '); d.setUint32(16, 16, true); d.setUint16(20, 1, true); d.setUint16(22, 1, true);
    d.setUint32(24, TARGET_RATE, true); d.setUint32(28, TARGET_RATE * 2, true);
    d.setUint16(32, 2, true); d.setUint16(34, 16, true);
    tag(36, 'data'); d.setUint32(40, pcm.byteLength, true);
    new Int16Array(buf, 44).set(pcm);
    return new Uint8Array(buf);
  }

  function toBase64(bytes) {
    let s = '';
    for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  }

  function bytesOf(b64) {
    const bin = atob(b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    return bytes;
  }

  // Play a buffer and resolve when it has finished, or at once if this turn's
  // speech has been stopped in the meantime.
  function playBuffer(buf, turn) {
    return new Promise((resolve) => {
      if (turn !== speechTurn) return resolve();
      const ac = audio();
      const node = ac.createBufferSource();
      node.buffer = buf;
      node.connect(ac.destination);
      node.onended = () => { if (playing === node) playing = null; resolve(); };
      if (playing) { try { playing.stop(); } catch (_) {} }
      node.start();
      playing = node;
      stopClock('heard');
    });
  }

  // A WAV, as /ask sends it.
  async function play(b64, turn) {
    const buf = await audio().decodeAudioData(bytesOf(b64).buffer);
    return playBuffer(buf, turn);
  }

  // A piece from /speak: 16-bit little-endian mono PCM and its rate. The
  // signed-in page sends the piece's text; the public page sends the token and
  // the piece's number, and the server speaks the text it kept.
  async function fetchPiece(url, payload) {
    try {
      const r = await fetch(url, { method: 'POST', headers: headers(), body: JSON.stringify(payload) });
      if (!r.ok) return null;
      const j = await r.json();
      const bytes = bytesOf(j.audio);
      const pcm = new Int16Array(bytes.buffer, 0, bytes.length >> 1);
      const buf = audio().createBuffer(1, pcm.length, j.rate);
      const out = buf.getChannelData(0);
      for (let i = 0; i < pcm.length; i++) out[i] = pcm[i] / 32768;
      return buf;
    } catch (_) { return null; }
  }

  // The first piece came with the answer; each later one is fetched while the
  // one before it plays, so the engine works one piece ahead of the listener.
  // A piece that cannot be spoken is skipped: the words are on the screen.
  async function speakAnswer(j) {
    const turn = speechTurn;
    let pieces = [];
    if (SPEAK && Array.isArray(j.spoken_rest)) {
      pieces = j.spoken_rest.map((text) => () => fetchPiece(SPEAK, j.voice ? { text, voice: j.voice } : { text }));
    } else if (SPEAK_REST && j.rest_token && j.rest_count > 0) {
      pieces = Array.from({ length: j.rest_count }, (_, n) => () => fetchPiece(SPEAK_REST, { token: j.rest_token, n }));
    }
    let next = pieces.length ? pieces[0]() : null;
    await play(j.audio, turn);
    for (let i = 0; i < pieces.length; i++) {
      const buf = await next;
      if (turn !== speechTurn) return;
      next = i + 1 < pieces.length ? pieces[i + 1]() : null;
      if (buf) await playBuffer(buf, turn);
    }
  }

  // ---- one question ---------------------------------------------------------
  async function ask(input) {
    const c = corpus();
    if (!c) { status('Name a corpus first, like pickleball.', true); return; }
    if (corpusField && !fixedCorpus) localStorage.setItem('diana_corpus', c);
    busy = true;
    $('talk').disabled = true; $('send').disabled = true;
    status('Thinking…');
    startClock();
    stopSpeaking();
    try {
      const r = await fetch(ENDPOINT, {
        method: 'POST', headers: headers(),
        body: JSON.stringify(Object.assign(
          { corpus: c, messages: history.slice(-6) },
          SPEAK || SPEAK_REST ? { speak_first: true } : {},
          GRAPH && graph.focus ? { focus: graph.focus.id, hops: graph.hops } : {},
          // where "go back" returns to, so a spoken Back works like the button
          GRAPH && graph.stack.length ? { previous: graph.stack[graph.stack.length - 1].id } : {},
          input)),
      });
      const j = await r.json().catch(() => ({}));
      if (!r.ok) {
        stopClock('failed');
        status(r.status === 401 ? 'Sign in to the console first, then open this page from it.'
               : r.status === 429 ? 'Too many questions — wait a minute and ask again.'
               : (j.error || ('The server answered ' + r.status)), true);
        return;
      }
      if (j.heard_nothing) { stopClock('failed'); status("I didn't hear anything."); return; }
      show(j);
      if (!j.audio) stopClock('shown');
      if (j.graph) moveTo(j.graph, j.command === 'back');
      // a graph command ("go back", "two hops") was not a question to the
      // documents, so it stays out of the history the model is shown
      if (!j.command) history.push({ role: 'user', content: j.question }, { role: 'assistant', content: j.spoken || j.answer });
      status(j.timings ? timing(j.timings) : '');
      // not awaited: the next question may be asked while this answer is spoken
      if (j.audio) speakAnswer(j).catch(() => {});
    } catch (e) {
      stopClock('failed');
      status('Could not reach the server: ' + e.message, true);
    } finally {
      busy = false;
      $('talk').disabled = false; $('send').disabled = false;
    }
  }

  function timing(t) {
    const s = (ms) => (ms / 1000).toFixed(1) + 's';
    return 'heard ' + s(t.transcribe) + ' · found ' + s(t.retrieve) + ' · answered ' + s(t.answer) + ' · spoke ' + s(t.speak);
  }

  function el(tag, cls, text) {
    const e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text != null) e.textContent = text;
    return e;
  }

  function show(j) {
    const log = $('log');
    log.appendChild(el('div', 'q', j.question));
    const a = el('div', 'a');
    a.appendChild(el('p', null, j.spoken || j.answer));
    if (j.reason === 'nothing-relevant') a.appendChild(el('p', 'note', 'Nothing in “' + j.corpus + '” was close to that question.'));
    else if (j.reason === 'uncited') a.appendChild(el('p', 'note', 'This answer did not cite a document, so treat it with care.'));
    // The signed-in page only: the entities this answer names, each a link to its
    // picture on the console's Knowledge tab. The public page is never sent any.
    if ((j.entities || []).length) {
      const g = el('p', 'entities', 'In the knowledge graph: ');
      j.entities.forEach((x, i) => {
        if (i) g.appendChild(document.createTextNode(' · '));
        const link = el('a', null, x.name);
        link.href = '/#/knowledge/entity/' + encodeURIComponent(x.id);
        link.target = '_blank';
        link.rel = 'noopener';
        link.title = x.type;
        g.appendChild(link);
      });
      a.appendChild(g);
    }
    for (const c of j.citations || []) {
      const d = el('details', 'cite');
      d.appendChild(el('summary', null, c.key.replace(/^.*\//, '')));
      d.appendChild(el('p', null, c.excerpt));
      a.appendChild(d);
    }
    log.appendChild(a);
    a.scrollIntoView({ behavior: 'smooth', block: 'end' });
  }

  // ---- drawing the graph -------------------------------------------------------
  // A new focus pushes the old one for Back; the same focus just redraws; a
  // spoken "go back" pops instead.
  function moveTo(g, wentBack) {
    const node = (g.nodes || []).find((n) => n.id === g.focus);
    if (!node) return;
    if (wentBack) graph.stack.pop();
    else if (graph.focus && graph.focus.id !== g.focus) graph.stack.push(graph.focus);
    graph.focus = { id: node.id, name: node.name };
    graph.hops = g.hops || 1;
    drawGraph(g);
  }

  async function fetchGraph(id, hops) {
    const r = await fetch(GRAPH + encodeURIComponent(id) + '/graph?hops=' + hops, { headers: headers() });
    if (!r.ok) throw new Error('the graph answered ' + r.status);
    return r.json();
  }

  async function back() {
    const prev = graph.stack.pop();
    if (!prev) return;
    try {
      const g = await fetchGraph(prev.id, graph.hops);
      graph.focus = prev;
      drawGraph(g);
    } catch (e) { status(e.message, true); }
  }

  async function toggleHops() {
    if (!graph.focus) return;
    const want = graph.hops === 2 ? 1 : 2;
    try {
      const g = await fetchGraph(graph.focus.id, want);
      graph.hops = g.hops || want;
      drawGraph(g);
    } catch (e) { status(e.message, true); }
  }

  const NS = 'http://www.w3.org/2000/svg';
  function svgEl(tag, attrs) {
    const e = document.createElementNS(NS, tag);
    for (const k in attrs) e.setAttribute(k, attrs[k]);
    return e;
  }
  const isCJK = (s) => /[\u3040-\u30ff\u3400-\u9fff]/.test(s);
  const words = (p) => String(p || '').replace(/_/g, ' ').trim() || 'related to';

  // Labels are textContent, like everything else on this page: an entity name is
  // somebody's words.
  function drawGraph(g) {
    const box = $('graph');
    if (!box) return;
    box.hidden = false;
    const nodes = g.nodes || [], edges = g.edges || [];
    graph.nodes = nodes;
    const focusName = (nodes.find((n) => n.id === g.focus) || {}).name || '';
    $('gtitle').textContent = focusName + (g.truncated ? ' (part of the graph)' : '');
    $('gback').disabled = graph.stack.length === 0;
    $('ghops').textContent = graph.hops === 2 ? '1 hop' : '2 hops';

    // the focus entity's own relations, in words, under the picture
    const byId = new Map(nodes.map((n) => [n.id, n]));
    const facts = $('gfacts');
    facts.replaceChildren();
    edges.filter((e) => e.from === g.focus || e.to === g.focus).slice(0, 8).forEach((e) => {
      const li = el('li');
      li.appendChild(el('b', null, (byId.get(e.from) || {}).name || '?'));
      li.appendChild(document.createTextNode(' ' + words(e.predicate) + ' '));
      li.appendChild(el('b', null, (byId.get(e.to) || {}).name || '?'));
      facts.appendChild(li);
    });

    const holder = $('gsvg');
    if (typeof forceTreeAvailable !== 'function' || !forceTreeAvailable()) {
      holder.replaceChildren(el('p', 'note', nodes.map((n) => n.name).join(' · ')));
      return;
    }
    const ft = forceTreeLayout(nodes.map((n) => ({ id: n.id, focus: !!n.focus })),
                               edges.map((e) => ({ from: e.from, to: e.to })));
    const ix = new Map(nodes.map((n, i) => [n.id, i]));
    const id = 'dgraph' + (++graph.seq);
    // The console's frame keeps a minimum size for its wide card; on a phone-width
    // panel that leaves a small graph in a large margin, so this page fits the
    // frame to what was drawn, with room for the labels.
    let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
    for (const p of ft.laid) { x0 = Math.min(x0, p.x); y0 = Math.min(y0, p.y); x1 = Math.max(x1, p.x); y1 = Math.max(y1, p.y); }
    const w = Math.max(420, x1 - x0 + 120), h = Math.max(260, y1 - y0 + 70);
    const view = [Math.round((x0 + x1) / 2 - w / 2), Math.round((y0 + y1) / 2 - h / 2 + 6), Math.round(w), Math.round(h)];
    const svg = svgEl('svg', { id, class: 'kg-force', viewBox: view.join(' '), role: 'img',
                               'aria-label': 'Knowledge graph around ' + focusName });
    edges.forEach((e, k) => {
      const a = ix.get(e.from), b = ix.get(e.to);
      if (a == null || b == null) return;
      const ln = svgEl('line', { class: 'ng-edge' + (ft.tree.has(k) ? '' : ' ft-edge-x'),
                                 'data-a': a, 'data-b': b,
                                 x1: ft.laid[a].x, y1: ft.laid[a].y, x2: ft.laid[b].x, y2: ft.laid[b].y });
      const t = svgEl('title', {});
      t.textContent = nodes[a].name + ' ' + words(e.predicate) + ' ' + nodes[b].name;
      ln.appendChild(t);
      svg.appendChild(ln);
    });
    ft.laid.forEach((p, i) => {
      const n = nodes[i];
      const gr = svgEl('g', { class: 'ng-g' + (n.focus ? ' focus' : ''), 'data-i': i,
                              transform: 'translate(' + p.x + ',' + p.y + ')', tabindex: 0 });
      gr.appendChild(svgEl('circle', { r: n.focus ? 10 : 7, class: p.kids ? 'ft-branch' : 'ng-dot' }));
      const label = svgEl('text', { y: n.focus ? 24 : 20, 'text-anchor': 'middle' });
      label.textContent = n.name;
      gr.appendChild(label);
      const tip = svgEl('title', {});
      tip.textContent = n.name + ' (' + n.type + ')';
      gr.appendChild(tip);
      svg.appendChild(gr);
    });
    // the simulation goes with the SVG, so a node can be dragged once it is on the page
    ftRemember(id, ft.sim, ft.simNodes);
    holder.replaceChildren(svg);
  }

  // A node is a question. d3-drag swallows the click that ends a drag, so
  // dragging a node does not ask about it.
  function nodeAsk(ev) {
    const gr = ev.target.closest && ev.target.closest('g.ng-g[data-i]');
    if (!gr || busy) return;
    const n = graph.nodes[+gr.getAttribute('data-i')];
    if (!n) return;
    audio();
    // the question follows the conversation's language, not the name's: GHQ in a
    // Japanese conversation is still asked about in Japanese
    const last = [...history].reverse().find((m) => m.role === 'user');
    const ja = last ? /[\u3040-\u30ff]/.test(last.content) : isCJK(n.name);
    ask({ text: ja ? n.name + 'について教えてください。' : 'Tell me about ' + n.name + '.',
          focus: n.id, focus_pin: true });
  }

  if ($('graph')) {
    $('gsvg').addEventListener('click', nodeAsk);
    $('gsvg').addEventListener('keydown', (ev) => { if (ev.key === 'Enter') nodeAsk(ev); });
    $('gback').addEventListener('click', back);
    $('ghops').addEventListener('click', toggleHops);
  }

  // ---- wiring ----------------------------------------------------------------
  // Another folder is another conversation: the history and the graph belonged
  // to the old one.
  if (corpusField && corpusField.tagName === 'SELECT') {
    corpusField.addEventListener('change', () => {
      localStorage.setItem('diana_corpus', corpusField.value);
      history.length = 0;
      graph.focus = null; graph.stack = []; graph.hops = 1; graph.nodes = [];
      if ($('graph')) $('graph').hidden = true;
      $('log').replaceChildren();
      status('');
    });
  }
  $('talk').addEventListener('click', () => {
    if (busy) return;
    stopSpeaking();
    if (rec) finishRecording(); else startRecording();
  });
  $('ask').addEventListener('submit', (ev) => {
    ev.preventDefault();
    const t = $('text').value.trim();
    if (!t || busy) return;
    audio();
    $('text').value = '';
    ask({ text: t });
  });
  // The public page names its corpus by slug and asks the server for its title;
  // an unknown slug says so before anybody speaks.
  if (body.dataset.info) {
    if (!fixedCorpus) status('This link does not name a collection to ask about.', true);
    else fetch(body.dataset.info + encodeURIComponent(fixedCorpus))
      .then((r) => r.json().then((j) => ({ ok: r.ok, j })))
      .then(({ ok, j }) => {
        if (ok && j.title) { $('title').textContent = 'Ask Diana about ' + j.title; document.title = $('title').textContent; }
        else status(j.error || 'This collection is not published.', true);
      })
      .catch(() => {});
  }
  if (AUTH === 'bearer' && !localStorage.getItem('tmx_token'))
    status('Sign in to the console first, then open this page from it.', true);
  else if (!window.isSecureContext)
    status('The microphone needs HTTPS on a phone. You can still type a question.');
})();
