// TMach browser worker (VAG-17). Two jobs on one page:
//
//   Bench   times and scores chat, speech out and listening ON THIS DEVICE, over the
//           fixed set in bench-set.json, and gives back one results record to copy
//           into docs/ops/voice-deployment-guide.md.
//   Worker  claims infer.chat jobs over the ordinary worker wire and answers them with
//           the chat model loaded here, so a browser tab is one more executor on the
//           fleet view.
//
// The model workers are Diana-ai-core's (WebLLM, transformers.js, kokoro-js), loaded
// from jsDelivr; the weights come from Hugging Face. Both are what the "models" page
// policy permits, and nothing else is.

import { CreateWebWorkerMLCEngine } from "https://cdn.jsdelivr.net/npm/@mlc-ai/web-llm@0.2.89/lib/index.js";
import { errorRate, answerCorrect } from "./score.js";

const $ = (id) => document.getElementById(id);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const secs = (t0) => (performance.now() - t0) / 1000;
const r3 = (x) => (x == null || !isFinite(x) ? null : Math.round(x * 1000) / 1000);
const median = (xs) => {
  const v = xs.filter((x) => x != null && isFinite(x)).sort((a, b) => a - b);
  if (!v.length) return null;
  const m = v.length >> 1;
  return v.length % 2 ? v[m] : (v[m - 1] + v[m]) / 2;
};
const mean = (xs) => { const v = xs.filter((x) => x != null && isFinite(x)); return v.length ? v.reduce((a, b) => a + b, 0) / v.length : null; };
const stripThinking = (s) => String(s || "").replace(/<think>[\s\S]*?<\/think>/g, "").trim();

let SET = null;
const results = { set_version: null, when: null, page: "browser-worker 0.2.0", device: null, chat: null, speech_out: null, listening: null };

// ---------------------------------------------------------------------------
// a worker as a promise per call
function rpc(url) {
  const w = new Worker(new URL(url, import.meta.url), { type: "module" });
  let n = 0; const pending = new Map(); const listeners = [];
  // a worker that fails to start (a refused import, a syntax error) fires `error` and
  // never answers, so every call waiting on it is refused here rather than left hanging
  w.onerror = (e) => {
    const err = new Error(`${url} could not start${e.message ? `: ${e.message}` : " (an import was refused or failed)"}`);
    for (const { reject } of pending.values()) reject(err);
    pending.clear(); listeners.forEach((f) => f({ type: "error", error: err.message }));
  };
  w.onmessage = ({ data }) => {
    if (data.id != null && pending.has(data.id)) {
      const { resolve, reject } = pending.get(data.id); pending.delete(data.id);
      data.ok ? resolve(data) : reject(new Error(data.error));
    } else listeners.forEach((f) => f(data));
  };
  return {
    call(type, args = {}) { const id = ++n; return new Promise((resolve, reject) => { pending.set(id, { resolve, reject }); w.postMessage({ id, type, ...args }); }); },
    on(f) { listeners.push(f); },
    close() {
      w.terminate();
      for (const { reject } of pending.values()) reject(new Error(`${url} was unloaded`));
      pending.clear();
    },
  };
}

function showLoad(what, p) {
  $("load").hidden = p >= 1;
  $("load-fill").style.width = `${Math.round((p || 0) * 100)}%`;
  $("load-text").textContent = `${what}: ${Math.round((p || 0) * 100)}%`;
}

// ---------------------------------------------------------------------------
// this device
async function deviceInfo() {
  const info = { user_agent: navigator.userAgent, cores: navigator.hardwareConcurrency ?? null,
                 memory_gb: navigator.deviceMemory ?? null, isolated: self.crossOriginIsolated === true, webgpu: false };
  try {
    const a = await navigator.gpu?.requestAdapter();
    if (a) {
      info.webgpu = true;
      info.shader_f16 = a.features.has("shader-f16");
      const i = a.info || (a.requestAdapterInfo ? await a.requestAdapterInfo() : {});
      info.gpu = { vendor: i.vendor || null, architecture: i.architecture || null, device: i.device || null, description: i.description || null };
      info.max_buffer_mb = Math.round(a.limits.maxBufferSize / 1048576);
    }
  } catch (e) { info.webgpu_error = String(e?.message || e); }
  return info;
}

// ---------------------------------------------------------------------------
// the three models, loaded on first use and timed
//
// ONE AT A TIME. A phone runs out of memory holding a voice and a recogniser together
// (measured: a 4 GB Galaxy and an iPhone 14 Pro), and a worker gives its GPU buffers
// back only when it ends, so making room means ending the other workers.
let engine = null, engineModel = null, brain = null;
function unloadChat() {
  // terminated rather than engine.unload()ed: that call waits on the worker it is ending
  brain?.terminate(); brain = engine = engineModel = null;
}
function unloadSpeech(which) {
  speech[which]?.close(); speech[which] = null; speech.loaded[which] = null;
}
function modelId() {
  const base = $("model").value;
  return `${base}-${results.device?.shader_f16 ? "q4f16_1" : "q4f32_1"}-MLC`;
}
async function loadChat() {
  const id = modelId();
  if (engine && engineModel === id) return null;
  unloadSpeech("voice"); unloadSpeech("senses");
  if (!results.device?.webgpu) throw new Error("the chat model needs WebGPU, and this browser offers none");
  const t0 = performance.now();
  const onProgress = (p) => showLoad(`chat model ${id}`, p.progress);
  if (engine) await engine.reload(id);
  else {
    // a load that fails (a dropped download, a refused fetch) must take its worker with it,
    // or every retry starts another one and the old ones keep their GPU memory
    const w = new Worker(new URL("./workers/brain.worker.js", import.meta.url), { type: "module" });
    try { engine = await CreateWebWorkerMLCEngine(w, id, { initProgressCallback: onProgress }); brain = w; }
    catch (e) { w.terminate(); showLoad("", 1); throw e; }
  }
  engineModel = id; showLoad("", 1);
  return { model: id, load_s: r3(secs(t0)) };
}

const speech = { senses: null, voice: null, loaded: {} };
async function loadSpeech(which) {
  const forceWasm = $("force-wasm").checked;
  const dtype = $(`${which}-dtype`).value;
  const key = `${forceWasm}:${dtype}`;
  if (speech.loaded[which]?.key === key) return speech.loaded[which];
  if (W.running) throw new Error("the Worker tab is using the chat model; stop it first");
  // the other two, and this one too if it holds different weights
  unloadChat(); unloadSpeech("voice"); unloadSpeech("senses");
  speech[which] = rpc(which === "senses" ? "./workers/senses.worker.js" : "./workers/voice.worker.js");
  speech[which].on((d) => d.type === "progress" && showLoad(d.what, d.progress));
  const t0 = performance.now();
  let r;
  try { r = await speech[which].call("load", { forceWasm, dtype }); }
  catch (e) { unloadSpeech(which); throw e; }
  finally { showLoad("", 1); }
  return (speech.loaded[which] = { key, model: r.model, device: r.device, dtype: r.dtype, load_s: r3(secs(t0)) });
}

// 24 kHz (Kokoro) or a recording's rate down to Whisper's 16 kHz, linear
function to16k(pcm, rate) {
  if (rate === 16000) return pcm;
  const out = new Float32Array(Math.floor(pcm.length * 16000 / rate));
  const step = rate / 16000;
  for (let i = 0; i < out.length; i++) {
    const x = i * step, j = Math.floor(x), f = x - j;
    out[i] = (pcm[j] ?? 0) * (1 - f) + (pcm[j + 1] ?? 0) * f;
  }
  return out;
}

// ---------------------------------------------------------------------------
// chat
async function chatOnce(messages, opts = {}) {
  const t0 = performance.now(); let first = null, text = "", usage = null;
  const chunks = await engine.chat.completions.create({
    messages, stream: true, stream_options: { include_usage: true },
    temperature: opts.temperature ?? 0, max_tokens: opts.max_tokens ?? 96,
    extra_body: { enable_thinking: false },
  });
  for await (const c of chunks) {
    const d = c.choices?.[0]?.delta?.content;
    if (d) { if (first == null) first = performance.now(); text += d; }
    if (c.usage) usage = c.usage;
  }
  const ex = usage?.extra || {};
  return { text: stripThinking(text), ttft_s: r3(first == null ? null : (first - t0) / 1000), total_s: r3(secs(t0)),
           prompt_tokens: usage?.prompt_tokens ?? null, completion_tokens: usage?.completion_tokens ?? null,
           prefill_tps: r3(ex.prefill_tokens_per_s), decode_tps: r3(ex.decode_tokens_per_s) };
}

async function runChat() {
  const st = $("auto-status");
  st.textContent = "Loading the chat model…";
  const loaded = await loadChat();
  const items = [];
  for (const [i, it] of SET.chat.entries()) {
    st.textContent = `Chat ${i + 1} of ${SET.chat.length}: ${it.question}`;
    const r = await chatOnce([{ role: "system", content: SET.system },
                              { role: "user", content: `Passage: ${it.passage}\nQuestion: ${it.question}` }]);
    const s = answerCorrect(r.text, it);
    items.push({ id: it.id, lang: it.lang, answer: r.text, correct: s.correct, facts: s.facts, language: s.language,
                 ttft_s: r.ttft_s, total_s: r.total_s, prefill_tps: r.prefill_tps, decode_tps: r.decode_tps });
  }
  const correct = items.filter((x) => x.correct).length;
  results.chat = { model: engineModel, load_s: loaded?.load_s ?? results.chat?.load_s ?? null,
                   correct, of: items.length,
                   ttft_s_median: r3(median(items.map((x) => x.ttft_s))),
                   prefill_tps_median: r3(median(items.map((x) => x.prefill_tps))),
                   decode_tps_median: r3(median(items.map((x) => x.decode_tps))), items };
  st.textContent = `Chat: ${correct} of ${items.length} correct.`;
  render();
}

// ---------------------------------------------------------------------------
// speech out, scored by round trip through Whisper
async function runSpeechOut() {
  const st = $("auto-status");
  // every sentence is spoken before the first is judged, so the two models are never
  // both loaded; the audio kept in between is a few megabytes
  st.textContent = "Loading Kokoro…";
  const v = await loadSpeech("voice");
  const spoken = [];
  for (const [i, sentence] of SET.read.entries()) {
    st.textContent = `Speaking ${i + 1} of ${SET.read.length}`;
    const t0 = performance.now();
    const s = await speech.voice.call("say", { text: sentence });
    spoken.push({ sentence, gen_s: secs(t0), audio_s: s.pcm.length / s.rate, pcm: to16k(s.pcm, s.rate) });
  }
  st.textContent = "Loading Whisper…";
  const e = await loadSpeech("senses");
  const items = [];
  for (const [i, { sentence, gen_s, audio_s, pcm }] of spoken.entries()) {
    st.textContent = `Judging ${i + 1} of ${spoken.length}`;
    const t1 = performance.now();
    const h = await speech.senses.call("transcribe", { pcm });
    const heard_s = secs(t1);
    const err = errorRate(h.text, sentence);
    items.push({ sentence, heard: h.text, error_rate: r3(err.rate), unit: err.unit,
                 synth_s: r3(gen_s), audio_s: r3(audio_s), synth_rtf: r3(gen_s / audio_s),
                 transcribe_s: r3(heard_s), transcribe_rtf: r3(heard_s / audio_s) });
  }
  results.speech_out = { voice: v.model, voice_device: v.device, voice_dtype: v.dtype, voice_load_s: v.load_s,
                         judge: e.model, judge_device: e.device, judge_dtype: e.dtype, judge_load_s: e.load_s,
                         error_rate_mean: r3(mean(items.map((x) => x.error_rate))),
                         synth_rtf_median: r3(median(items.map((x) => x.synth_rtf))),
                         first_sentence_synth_s: items[0]?.synth_s ?? null,
                         transcribe_rtf_median: r3(median(items.map((x) => x.transcribe_rtf))), items };
  st.textContent = `Speech out: mean error rate ${results.speech_out.error_rate_mean} (judged by Whisper base).`;
  render();
}

let audioCtx = null;
async function play() {
  await loadSpeech("voice");
  audioCtx ??= new AudioContext(); await audioCtx.resume();
  const s = await speech.voice.call("say", { text: SET.read[0] });
  const buf = audioCtx.createBuffer(1, s.pcm.length, s.rate);
  buf.copyToChannel(s.pcm, 0);
  const src = audioCtx.createBufferSource(); src.buffer = buf; src.connect(audioCtx.destination); src.start();
}

// ---------------------------------------------------------------------------
// listening: a person reads the sentences aloud
const listen = { i: -1, items: [], stream: null, rec: null, chunks: [], t0: 0 };

async function decode16k(blob) {
  const bytes = await blob.arrayBuffer();
  const ctx = new OfflineAudioContext(1, 1, 16000);
  const audio = await ctx.decodeAudioData(bytes);
  const off = new OfflineAudioContext(1, Math.ceil(audio.duration * 16000), 16000);
  const src = off.createBufferSource(); src.buffer = audio; src.connect(off.destination); src.start();
  return (await off.startRendering()).getChannelData(0);
}

function listenShow() {
  const done = listen.i >= SET.read.length;
  $("read-line").textContent = done ? "" : SET.read[listen.i];
  $("rec").textContent = done ? "Start the listening test again" : (listen.rec ? "Stop, and score it" : "Record this sentence");
  $("skip").hidden = done || listen.i < 0;
}

async function recToggle() {
  const st = $("listen-status");
  if (listen.i < 0 || listen.i >= SET.read.length) {
    st.textContent = "Loading Whisper…";
    await loadSpeech("senses");
    listen.i = 0; listen.items = []; st.textContent = ""; listenShow(); return;
  }
  if (!listen.rec) {
    listen.stream ??= await navigator.mediaDevices.getUserMedia({ audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true } });
    listen.chunks = [];
    listen.rec = new MediaRecorder(listen.stream);
    listen.rec.ondataavailable = (ev) => ev.data.size && listen.chunks.push(ev.data);
    listen.rec.start(); listenShow(); return;
  }
  const rec = listen.rec; listen.rec = null;
  const stopped = new Promise((r) => (rec.onstop = r)); rec.stop(); await stopped;
  const pcm = await decode16k(new Blob(listen.chunks, { type: rec.mimeType }));
  const audio_s = pcm.length / 16000, sentence = SET.read[listen.i];
  const t0 = performance.now();
  const h = await speech.senses.call("transcribe", { pcm });
  const err = errorRate(h.text, sentence);
  listen.items.push({ sentence, heard: h.text, error_rate: r3(err.rate), unit: err.unit,
                      audio_s: r3(audio_s), transcribe_s: r3(secs(t0)), transcribe_rtf: r3(secs(t0) / audio_s) });
  st.textContent = `Heard: "${h.text}" (error rate ${r3(err.rate)})`;
  listen.i++; listenFinish(); listenShow();
}

function listenFinish() {
  const e = speech.loaded.senses;
  results.listening = { model: e?.model, device: e?.device, dtype: e?.dtype, load_s: e?.load_s,
                        error_rate_mean: r3(mean(listen.items.map((x) => x.error_rate))),
                        transcribe_rtf_median: r3(median(listen.items.map((x) => x.transcribe_rtf))),
                        read: listen.items.length, of: SET.read.length, items: listen.items };
  render();
}

// ---------------------------------------------------------------------------
// results
function render() {
  results.when = new Date().toISOString();
  const rows = [];
  const d = results.device;
  if (d) rows.push(["Device", `${d.gpu?.vendor || "?"} ${d.gpu?.architecture || ""} · WebGPU ${d.webgpu ? "yes" : "no"}${d.shader_f16 ? " (f16)" : ""} · ${d.cores ?? "?"} cores${d.memory_gb ? ` · ${d.memory_gb} GB` : ""}${d.isolated ? " · isolated (WebAssembly threads)" : ""}`]);
  const c = results.chat;
  if (c) rows.push(["Chat", `${c.model}: ${c.correct}/${c.of} correct · first token ${c.ttft_s_median} s · prompt ${c.prefill_tps_median} tok/s · reply ${c.decode_tps_median} tok/s · load ${c.load_s} s`]);
  const s = results.speech_out;
  if (s) rows.push(["Speech out", `Kokoro ${s.voice_dtype} on ${s.voice_device}: first sentence ${s.first_sentence_synth_s} s · ${s.synth_rtf_median}× real time · round-trip error ${s.error_rate_mean}`]);
  const l = results.listening;
  if (l && l.read) rows.push(["Listening", `Whisper base ${l.dtype} on ${l.device}: error rate ${l.error_rate_mean} over ${l.read}/${l.of} · ${l.transcribe_rtf_median}× real time`]);
  const tb = $("summary").tBodies[0]; tb.replaceChildren();
  for (const [k, v] of rows) { const tr = tb.insertRow(); tr.insertCell().textContent = k; tr.insertCell().textContent = v; }
  $("json").textContent = JSON.stringify(results, null, 2);
}

// ---------------------------------------------------------------------------
// the worker: claim infer.chat over the ordinary wire
const W = { running: false, token: null, held: null, wake: null, paused: false };
const wstatus = (m) => ($("worker-status").textContent = m);

async function wire(path, body, keepalive = false) {
  const r = await fetch(path, { method: "POST", keepalive,
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${W.token}` },
    body: JSON.stringify(body) });
  let j = null;
  if (r.status !== 204) { try { j = await r.json(); } catch {} }
  return { code: r.status, body: j };
}
const quietly = (p) => p.catch(() => ({ code: 0, body: null }));

// TMach's json_schema shape is OpenAI's; WebLLM takes a json_object with the schema as a string
function responseFormat(rf) {
  if (!rf || typeof rf !== "object") return undefined;
  if (rf.type === "json_schema" && rf.json_schema?.schema) return { type: "json_object", schema: JSON.stringify(rf.json_schema.schema) };
  if (rf.type === "json_object") return { type: "json_object" };
  return undefined;
}

function jobRow(id, cells) {
  const tr = $("jobs").tBodies[0].insertRow(0);
  [id.slice(0, 8), ...cells].forEach((c) => (tr.insertCell().textContent = c));
}

async function runJob(job) {
  W.held = { id: job.id, token: job.claim_token };
  let stoppedBy = null;
  // a third of the 120-second lease, as the reference worker does
  const hb = setInterval(async () => {
    const r = await quietly(wire(`/api/workers/jobs/${job.id}/heartbeat`, { claim_token: W.held?.token, state: "busy" }));
    if (r.code !== 200 && r.code !== 0) { stoppedBy = r.body?.error || `heartbeat HTTP ${r.code}`; try { engine.interruptGenerate(); } catch {} }
  }, 40000);
  const t0 = performance.now();
  try {
    const p = job.payload || {};
    const req = { messages: p.messages || [], temperature: typeof p.temperature === "number" ? p.temperature : 0.7,
                  max_tokens: Number.isInteger(p.max_tokens) && p.max_tokens > 0 ? p.max_tokens : 512 };
    const rf = responseFormat(p.response_format);
    let r;
    if (rf) {
      // a schema request is not streamed: the whole reply is what gets checked
      const resp = await engine.chat.completions.create({ ...req, response_format: rf, extra_body: { enable_thinking: false } });
      r = { text: stripThinking(resp.choices?.[0]?.message?.content), ttft_s: null, total_s: r3(secs(t0)),
            prompt_tokens: resp.usage?.prompt_tokens, completion_tokens: resp.usage?.completion_tokens };
    } else r = await chatOnce(req.messages, req);
    if (stoppedBy) throw new Error(stoppedBy);
    const tokens = (r.prompt_tokens ?? 0) + (r.completion_tokens ?? 0) || Math.max(1, Math.round(r.text.length / 4));
    const done = await quietly(wire(`/api/workers/jobs/${job.id}/complete`, { result: { reply: r.text, tokens_used: tokens }, claim_token: W.held.token }));
    jobRow(job.id, [r.ttft_s ?? "–", r.total_s, tokens, done.code === 200 ? "done" : `complete HTTP ${done.code}`]);
  } catch (e) {
    // /fail settles a cancelled job as well as a broken one, as the reference worker does
    await quietly(wire(`/api/workers/jobs/${job.id}/fail`, { error: String(e?.message || e).slice(0, 400), claim_token: W.held.token }));
    jobRow(job.id, ["–", r3(secs(t0)), "–", `failed: ${String(e?.message || e).slice(0, 80)}`]);
  } finally { clearInterval(hb); W.held = null; }
}

async function workLoop() {
  while (W.running) {
    if (document.hidden) { await sleep(1000); continue; }
    wstatus(`Waiting for a job as ${engineModel}…`);
    const r = await quietly(wire("/api/workers/claim", { kinds: ["infer.chat"], models: [engineModel], max_wait: 20, state: "ready" }));
    if (!W.running) break;
    if (r.code === 200 && r.body?.id) { wstatus(`Running job ${r.body.id.slice(0, 8)}…`); await runJob(r.body); }
    else if (r.code === 204) continue;
    else if (r.code === 401 || r.code === 403) { wstatus("The token was refused: is it a worker token bound to an executor?"); stopWorker(); }
    else { wstatus(`Claim failed (HTTP ${r.code}); retrying.`); await sleep(3000); }
  }
}

async function startWorker() {
  W.token = $("token").value.trim();
  if (!W.token) { wstatus("Paste a worker token first."); return; }
  $("token").value = "";
  $("start").disabled = true; wstatus("Loading the chat model…");
  try { await loadChat(); } catch (e) { wstatus(String(e?.message || e)); $("start").disabled = false; return; }
  try { W.wake = await navigator.wakeLock?.request("screen"); } catch {}
  W.running = true; $("start").hidden = true; $("stop").hidden = false; $("start").disabled = false;
  workLoop();
}

async function stopWorker() {
  W.running = false;
  // the job is handed back below, so the answer being written is nobody's any more
  if (W.held) { try { engine.interruptGenerate(); } catch {} }
  if (W.held) await quietly(wire(`/api/workers/jobs/${W.held.id}/release`, { claim_token: W.held.token, reason: "shutdown" }));
  if (W.token) await quietly(wire("/api/workers/state", { state: "paused" }));
  try { await W.wake?.release(); } catch {}
  W.token = null; $("start").hidden = false; $("stop").hidden = true; wstatus("Stopped. The token is forgotten.");
}

// a hidden tab is throttled, so it says so rather than going stale (PULL-11)
document.addEventListener("visibilitychange", async () => {
  if (!W.running) return;
  if (document.hidden) { W.paused = true; await quietly(wire("/api/workers/state", { state: "paused" }, true)); }
  else { W.paused = false; try { W.wake = await navigator.wakeLock?.request("screen"); } catch {} }
});
addEventListener("pagehide", () => {
  if (!W.running) return;
  if (W.held) wire(`/api/workers/jobs/${W.held.id}/release`, { claim_token: W.held.token, reason: "shutdown" }, true).catch(() => {});
  wire("/api/workers/state", { state: "paused" }, true).catch(() => {});
});

// ---------------------------------------------------------------------------
function guard(btn, fn, statusEl) {
  return async () => {
    btn.disabled = true;
    try { await fn(); } catch (e) { $(statusEl).textContent = `Failed: ${e?.message || e}`; }
    finally { btn.disabled = false; }
  };
}

async function main() {
  SET = await (await fetch("bench-set.json", { cache: "no-store" })).json();
  results.set_version = SET.version;
  results.device = await deviceInfo();
  const d = results.device;
  $("device-info").textContent = d.webgpu
    ? `WebGPU: ${d.gpu?.vendor || "unknown"} ${d.gpu?.architecture || ""}${d.shader_f16 ? ", half precision available" : ""}. ${d.cores ?? "?"} cores${d.memory_gb ? `, about ${d.memory_gb} GB memory` : ""}.`
    : `No WebGPU here${d.webgpu_error ? ` (${d.webgpu_error})` : ""}: speech runs on WebAssembly and the chat model cannot load.`;
  render();
  for (const b of document.querySelectorAll("button.tab")) b.addEventListener("click", () => {
    for (const x of document.querySelectorAll("button.tab")) x.classList.toggle("on", x === b);
    $("pane-bench").hidden = b.dataset.tab !== "bench"; $("pane-worker").hidden = b.dataset.tab !== "worker";
  });
  $("run-chat").addEventListener("click", guard($("run-chat"), runChat, "auto-status"));
  $("run-speech").addEventListener("click", guard($("run-speech"), runSpeechOut, "auto-status"));
  $("play").addEventListener("click", guard($("play"), play, "auto-status"));
  $("rec").addEventListener("click", guard($("rec"), recToggle, "listen-status"));
  $("skip").addEventListener("click", () => { if (listen.rec) { listen.rec.stop(); listen.rec = null; } listen.i++; listenShow(); });
  $("copy").addEventListener("click", () => navigator.clipboard?.writeText(JSON.stringify(results, null, 2)));
  $("download").addEventListener("click", () => {
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob([JSON.stringify(results, null, 2)], { type: "application/json" }));
    a.download = `tmach-bench-${Date.now()}.json`; a.click();
  });
  $("start").addEventListener("click", startWorker);
  $("stop").addEventListener("click", stopWorker);
  listenShow();
  // tests drive the page through this; nothing else reads it
  window.tmachBench = { runChat, runSpeechOut, results, loadChat };
}
main();
