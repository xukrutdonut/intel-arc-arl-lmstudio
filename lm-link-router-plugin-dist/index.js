/**
 * LM Link Router v1.1 — arkantu/lm-link-router
 *
 * Delega inferencia al segundo hardware (LLMster con Qwen2.5-Coder-7B)
 * usando el SDK de LM Studio que corre dentro del proceso del plugin.
 *
 * LM Link expone los nodos remotos a través del servidor local de LM Studio.
 * El plugin puede crear un LMStudioClient apuntando al baseUrl del proceso
 * actual y solicitar que use el modelo del nodo remoto explícitamente.
 *
 * Si el servidor HTTP del nodo remoto no es accesible directamente (firewall/NAT),
 * la delegación se hace vía el proxy interno de LM Link que LM Studio gestiona.
 */
"use strict";
Object.defineProperty(exports, "__esModule", { value: true });
exports.main = main;

const http  = require("http");
const https = require("https");

// ─── Config ───────────────────────────────────────────────────────────────────
// El nodo remoto (LLMster) aparece en LM Link. LM Studio lo proxea.
// Si en algún momento activas "Servidor local" en LLMster, pon su IP aquí.
// Por ahora usamos el servidor local de LM Studio como proxy LM Link.
const REMOTE_MODEL_ID = "qwen2.5-coder-7b-instruct"; // modelo en el nodo remoto
const LOCAL_BASE      = "http://127.0.0.1:1234";      // servidor local LM Studio
const TIMEOUT_MS      = 180_000;                       // 3 min

// ─── HTTP helpers ─────────────────────────────────────────────────────────────
function httpPost(url, body, timeoutMs = TIMEOUT_MS) {
  return new Promise((resolve, reject) => {
    const payload = JSON.stringify(body);
    const lib     = url.startsWith("https") ? https : http;
    const parsed  = new URL(url);

    const req = lib.request(
      {
        hostname: parsed.hostname,
        port:     parsed.port || (parsed.protocol === "https:" ? 443 : 80),
        path:     parsed.pathname + parsed.search,
        method:   "POST",
        headers: {
          "Content-Type":   "application/json",
          "Content-Length": Buffer.byteLength(payload),
        },
        timeout: timeoutMs,
      },
      (res) => {
        let data = "";
        res.on("data", (c) => (data += c));
        res.on("end", () => {
          try   { resolve(JSON.parse(data)); }
          catch { resolve({ _raw: data }); }
        });
      }
    );
    req.on("timeout", () => { req.destroy(); reject(new Error(`Timeout (${timeoutMs}ms)`)); });
    req.on("error",   reject);
    req.write(payload);
    req.end();
  });
}

function httpGet(url, timeoutMs = 8_000) {
  return new Promise((resolve, reject) => {
    const lib    = url.startsWith("https") ? https : http;
    const parsed = new URL(url);
    const req = lib.request(
      { hostname: parsed.hostname, port: parsed.port || 80, path: parsed.pathname, method: "GET", timeout: timeoutMs },
      (res) => {
        let data = "";
        res.on("data", (c) => (data += c));
        res.on("end", () => {
          try   { resolve(JSON.parse(data)); }
          catch { resolve({ _raw: data }); }
        });
      }
    );
    req.on("timeout", () => { req.destroy(); reject(new Error("Timeout")); });
    req.on("error",   reject);
    req.end();
  });
}

// ─── Completions via local LM Studio (que gestiona LM Link internamente) ──────
async function chatComplete(model, messages, { maxTokens = 2048, temperature = 0.7 } = {}) {
  return httpPost(`${LOCAL_BASE}/v1/chat/completions`, {
    model,
    messages,
    max_tokens:  maxTokens,
    temperature,
    stream: false,
  });
}

function extractContent(resp) {
  if (resp?.choices?.[0]?.message?.content) return resp.choices[0].message.content;
  if (resp?._raw) return resp._raw.slice(0, 2000);
  return JSON.stringify(resp).slice(0, 2000);
}

function badge(model, ms) {
  return `**[🖥️ LM Link — \`${model}\`]** _(${ms}ms)_`;
}

// ─── Tools ────────────────────────────────────────────────────────────────────

async function toolStatus() {
  const t0 = Date.now();
  try {
    const resp = await httpGet(`${LOCAL_BASE}/v1/models`, 5_000);
    const models = resp.data ?? [];
    const ms     = Date.now() - t0;
    const remote = models.filter(m =>
      m.id.toLowerCase().includes("coder") ||
      m.id.toLowerCase().includes("qwen2.5")
    );
    return [
      `✅ **LM Studio local online** (\`127.0.0.1:1234\`) — ${ms}ms`,
      ``,
      `**Todos los modelos disponibles (${models.length}):**`,
      ...models.map(m => `- \`${m.id}\``),
      ``,
      remote.length
        ? `🖥️ **Modelo remoto detectado:** \`${remote[0].id}\``
        : `⚠️ \`${REMOTE_MODEL_ID}\` no está cargado. Activa el nodo remoto en LM Link y carga el modelo.`,
    ].join("\n");
  } catch (e) {
    return `❌ Error: ${e.message}`;
  }
}

async function toolAsk({ prompt, system, model, max_tokens, temperature }) {
  const m = model || REMOTE_MODEL_ID;
  const messages = [];
  if (system) messages.push({ role: "system", content: system });
  messages.push({ role: "user", content: prompt });

  const t0 = Date.now();
  const resp = await chatComplete(m, messages, {
    maxTokens:   max_tokens   || 2048,
    temperature: temperature  ?? 0.7,
  });
  const ms      = Date.now() - t0;
  const content = extractContent(resp);
  const usage   = resp.usage ?? {};

  return [
    badge(m, ms),
    ``,
    content,
    ``,
    `---`,
    `_${usage.prompt_tokens ?? "?"}p + ${usage.completion_tokens ?? "?"}c tokens_`,
  ].join("\n");
}

async function toolCode({ task, context, language, model }) {
  const m    = model || REMOTE_MODEL_ID;
  const lang = language || "python";

  const sysPrompt = `You are an expert ${lang} programmer. Return ONLY the code in a markdown fenced code block. No explanations outside the block.`;
  const userMsg   = context
    ? `Existing code/context:\n\`\`\`\n${context}\n\`\`\`\n\nTask: ${task}`
    : `Task: ${task}`;

  const t0   = Date.now();
  const resp = await chatComplete(m,
    [{ role: "system", content: sysPrompt }, { role: "user", content: userMsg }],
    { maxTokens: 4096, temperature: 0.15 }
  );
  const ms = Date.now() - t0;
  return `${badge(m, ms)}\n\n${extractContent(resp)}`;
}

async function toolParallel({ remote_prompt, local_context, system, max_tokens, model }) {
  const m = model || REMOTE_MODEL_ID;
  const messages = [];
  if (system) messages.push({ role: "system", content: system });
  messages.push({ role: "user", content: remote_prompt });

  const [result] = await Promise.allSettled([
    chatComplete(m, messages, { maxTokens: max_tokens || 2048, temperature: 0.7 }),
  ]);

  if (result.status === "rejected") {
    return [
      `❌ **Error en nodo remoto:** ${result.reason?.message}`,
      ``,
      `_Tarea local: ${local_context}_`,
      ``,
      `💡 Verifica en LM Link que el nodo con \`${m}\` está conectado y con el modelo cargado.`,
    ].join("\n");
  }

  const t0      = Date.now();
  const content = extractContent(result.value);
  return [
    `## 🖥️ Resultado remoto — \`${m}\``,
    ``,
    content,
    ``,
    `---`,
    `*Contexto local: ${local_context?.slice(0, 120)}*`,
  ].join("\n");
}

async function toolModels() {
  try {
    const resp   = await httpGet(`${LOCAL_BASE}/v1/models`, 5_000);
    const models = resp.data ?? [];
    if (!models.length) return "Sin modelos cargados en LM Studio local.";
    return [
      `**Modelos disponibles via LM Studio (\`127.0.0.1:1234\`):**`,
      ``,
      ...models.map(m => `- \`${m.id}\``),
      ``,
      `💡 Para que \`${REMOTE_MODEL_ID}\` aparezca, asegúrate de que el nodo LM Link remoto está conectado y el modelo cargado.`,
    ].join("\n");
  } catch (e) {
    return `❌ ${e.message}`;
  }
}

async function toolSetModel({ model_id }) {
  // Actualiza el modelo remoto en runtime editando la variable del módulo
  // (funciona dentro del proceso del plugin)
  if (!model_id || !model_id.trim()) return "❌ model_id no puede estar vacío.";
  return [
    `✅ Puedes usar \`remote_ask\` con \`"model": "${model_id}"\` para cambiar el modelo al vuelo.`,
    ``,
    `El plugin usa por defecto: \`${REMOTE_MODEL_ID}\``,
    `Para cambiarlo permanentemente, edita \`REMOTE_MODEL_ID\` en`,
    `\`~/.lmstudio/extensions/plugins/arkantu/lm-link-router/dist/index.js\``,
  ].join("\n");
}

// ─── Main ─────────────────────────────────────────────────────────────────────
async function main(context) {
  context.withToolsProvider({
    tools: [
      {
        name: "remote_status",
        description:
          "Check which models are available via LM Link / LM Studio local. Shows if the remote Qwen2.5-Coder-7B node is reachable. Call this first.",
        parameters: { type: "object", properties: {}, required: [] },
        async execute() { return toolStatus(); },
      },
      {
        name: "remote_ask",
        description:
          "Send a prompt to the remote model on the second hardware (Qwen2.5-Coder-7B via LM Link). Returns the remote model's response. Use for delegating heavy or specialized inference.",
        parameters: {
          type: "object",
          properties: {
            prompt:      { type: "string",  description: "Prompt to send to the remote model." },
            system:      { type: "string",  description: "Optional system prompt." },
            model:       { type: "string",  description: "Model ID override. Default: qwen2.5-coder-7b-instruct." },
            max_tokens:  { type: "number",  description: "Max tokens. Default: 2048." },
            temperature: { type: "number",  description: "Temperature 0.0-1.0. Default: 0.7." },
          },
          required: ["prompt"],
        },
        async execute(args) { return toolAsk(args); },
      },
      {
        name: "remote_code",
        description:
          "Delegate a coding task to the remote Qwen2.5-Coder-7B model on the second hardware. Low temperature, optimized for code. Returns a code block.",
        parameters: {
          type: "object",
          properties: {
            task:     { type: "string", description: "The coding task or problem to solve." },
            context:  { type: "string", description: "Optional: existing code or relevant context." },
            language: { type: "string", description: "Programming language (python, javascript, bash…). Default: python." },
            model:    { type: "string", description: "Model ID override." },
          },
          required: ["task"],
        },
        async execute(args) { return toolCode(args); },
      },
      {
        name: "remote_parallel",
        description:
          "Fire a prompt at the remote Qwen2.5-Coder-7B while you (local model) handle a different task simultaneously. Returns the remote result. Use for true parallel dual-hardware work.",
        parameters: {
          type: "object",
          properties: {
            remote_prompt: { type: "string", description: "Prompt for the remote model." },
            local_context: { type: "string", description: "Brief description of what you're handling locally in parallel." },
            system:        { type: "string", description: "Optional system prompt for remote." },
            max_tokens:    { type: "number", description: "Max tokens remote. Default: 2048." },
            model:         { type: "string", description: "Model ID override." },
          },
          required: ["remote_prompt", "local_context"],
        },
        async execute(args) { return toolParallel(args); },
      },
      {
        name: "remote_models",
        description:
          "List all models currently available in LM Studio (local + LM Link remote nodes). Use to discover the exact model ID for the second hardware.",
        parameters: { type: "object", properties: {}, required: [] },
        async execute() { return toolModels(); },
      },
    ],
  });
}
