// The chat model on WebGPU, through WebLLM (from Diana-ai-core). The page talks to it
// with the OpenAI-style API WebLLM exposes across this worker boundary.
import { WebWorkerMLCEngineHandler } from "https://cdn.jsdelivr.net/npm/@mlc-ai/web-llm@0.2.89/lib/index.js";

const handler = new WebWorkerMLCEngineHandler();
self.onmessage = (msg) => handler.onmessage(msg);
