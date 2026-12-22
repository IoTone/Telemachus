// Speech to text: Whisper base (English), through transformers.js (from Diana-ai-core).
// WebGPU when the browser offers an adapter, WebAssembly when it does not.
// Imported when it is first loaded, not at the top: in a cross-origin isolated page Safari
// refuses this library as a static import of a worker (an `error` event with no message),
// and loads the same file through import(). A failure here also reaches the page as text.
const TRANSFORMERS_JS = "https://cdn.jsdelivr.net/npm/@huggingface/transformers@4.3.2";

const WHISPER_MODEL = "onnx-community/whisper-base.en";
let whisper = null, device = null;

function progress() {
  const files = new Map();
  return (p) => {
    if (p.status !== "progress" || !p.total) return;
    files.set(p.file, [p.loaded, p.total]);
    let loaded = 0, total = 0;
    for (const [l, t] of files.values()) { loaded += l; total += t; }
    self.postMessage({ type: "progress", what: "whisper", progress: loaded / total, bytes: total });
  };
}

const jobs = {
  async load({ forceWasm, dtype }) {
    let gpu = false;
    if (!forceWasm) { try { gpu = !!(await navigator.gpu?.requestAdapter()); } catch {} }
    device = gpu ? "webgpu" : "wasm";
    const { pipeline } = await import(TRANSFORMERS_JS);
    // "encoder+decoder"; WebAssembly always takes the 8-bit pair
    dtype = gpu ? dtype || "fp32+q4" : "q8+q8";
    const [encoder_model, decoder_model_merged] = dtype.split("+");
    whisper ??= await pipeline("automatic-speech-recognition", WHISPER_MODEL, gpu
      ? { device: "webgpu", dtype: { encoder_model, decoder_model_merged }, progress_callback: progress() }
      : { device: "wasm", dtype: "q8", progress_callback: progress() });
    return { device, dtype, model: WHISPER_MODEL };
  },
  async transcribe({ pcm }) {            // Float32Array, mono, 16 kHz
    const out = await whisper(pcm);
    return { text: (out.text || "").trim() };
  },
};

self.onmessage = async ({ data }) => {
  const { id, type } = data;
  try { self.postMessage({ id, ok: true, ...(await jobs[type](data)) }); }
  catch (e) { self.postMessage({ id, ok: false, error: String(e?.message || e) }); }
};
