// Speech out: Kokoro-82M through kokoro-js (from Diana-ai-core). Its own worker because
// kokoro-js bundles its own ONNX runtime, which must not share a scope with Whisper's.
// Imported when it is first loaded, not at the top: in a cross-origin isolated page Safari
// refuses this library as a static import of a worker (an `error` event with no message),
// and loads the same file through import(). A failure here also reaches the page as text.
const KOKORO_JS = "https://cdn.jsdelivr.net/npm/kokoro-js@1.2.1/dist/kokoro.web.js";

const KOKORO_MODEL = "onnx-community/Kokoro-82M-v1.0-ONNX";
let tts = null, device = null;

const jobs = {
  async load({ forceWasm, dtype }) {
    let gpu = false;
    if (!forceWasm) { try { gpu = !!(await navigator.gpu?.requestAdapter()); } catch {} }
    device = gpu ? "webgpu" : "wasm";
    const { KokoroTTS } = await import(KOKORO_JS);
    const files = new Map();
    tts ??= await KokoroTTS.from_pretrained(KOKORO_MODEL, {
      dtype: (dtype = gpu ? dtype || "fp32" : "q8"), device,
      progress_callback: (p) => {
        if (p.status !== "progress" || !p.total) return;
        files.set(p.file, [p.loaded, p.total]);
        let loaded = 0, total = 0;
        for (const [l, t] of files.values()) { loaded += l; total += t; }
        self.postMessage({ type: "progress", what: "kokoro", progress: loaded / total, bytes: total });
      },
    });
    return { device, dtype, model: KOKORO_MODEL };
  },
  async say({ text, voice }) {
    const out = await tts.generate(text, { voice: voice || "af_heart" });
    return { pcm: out.audio, rate: out.sampling_rate };
  },
};

self.onmessage = async ({ data }) => {
  const { id, type } = data;
  try {
    const r = await jobs[type](data);
    self.postMessage({ id, ok: true, ...r }, r?.pcm ? [r.pcm.buffer] : []);
  } catch (e) { self.postMessage({ id, ok: false, error: String(e?.message || e) }); }
};
