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
//
// Everything the server sends is written with textContent, never innerHTML: an
// answer and a document's excerpt are somebody's words.
(() => {
  'use strict';
  const body = document.body;
  const ENDPOINT = body.dataset.endpoint;
  const AUTH = body.dataset.auth || 'bearer';
  const TARGET_RATE = 16000;
  const MAX_SECONDS = 30;
  const $ = (id) => document.getElementById(id);

  const params = new URLSearchParams(location.search);
  const fixedCorpus = body.dataset.corpus || (AUTH === 'none' ? params.get('c') : null);
  const corpusField = $('corpus');
  if (corpusField) {
    if (fixedCorpus) corpusField.closest('label').hidden = true;
    else corpusField.value = params.get('corpus') || localStorage.getItem('diana_corpus') || 'pickleball';
  }
  const corpus = () => fixedCorpus || (corpusField && corpusField.value.trim()) || '';

  const history = [];
  let ctx = null, playing = null, rec = null, busy = false;

  function status(text, bad) {
    const s = $('status');
    s.textContent = text || '';
    s.classList.toggle('bad', !!bad);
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

  function stopSpeaking() {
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

  async function play(b64) {
    const bin = atob(b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    const ac = audio();
    const buf = await ac.decodeAudioData(bytes.buffer);
    stopSpeaking();
    const node = ac.createBufferSource();
    node.buffer = buf;
    node.connect(ac.destination);
    node.onended = () => { if (playing === node) playing = null; };
    node.start();
    playing = node;
  }

  // ---- one question ---------------------------------------------------------
  async function ask(input) {
    const c = corpus();
    if (!c) { status('Name a corpus first, like pickleball.', true); return; }
    if (corpusField && !fixedCorpus) localStorage.setItem('diana_corpus', c);
    busy = true;
    $('talk').disabled = true; $('send').disabled = true;
    status('Thinking…');
    stopSpeaking();
    try {
      const r = await fetch(ENDPOINT, {
        method: 'POST', headers: headers(),
        body: JSON.stringify(Object.assign({ corpus: c, messages: history.slice(-6) }, input)),
      });
      const j = await r.json().catch(() => ({}));
      if (!r.ok) {
        status(r.status === 401 ? 'Sign in to the console first, then open this page from it.'
               : r.status === 429 ? 'Too many questions — wait a minute and ask again.'
               : (j.error || ('The server answered ' + r.status)), true);
        return;
      }
      if (j.heard_nothing) { status("I didn't hear anything."); return; }
      show(j);
      history.push({ role: 'user', content: j.question }, { role: 'assistant', content: j.spoken || j.answer });
      status(j.timings ? timing(j.timings) : '');
      if (j.audio) await play(j.audio);
    } catch (e) {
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

  // ---- wiring ----------------------------------------------------------------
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
