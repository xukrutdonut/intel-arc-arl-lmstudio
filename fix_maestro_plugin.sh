#!/bin/bash
# ═══════════════════════════════════════════════════════════════
#  fix_maestro_plugin.sh — Repara el plugin brdcastro/maestro
#  en LM Studio cuando da ERR_MODULE_NOT_FOUND o
#  "_KVConfigSchematics not instance of" en Linux
#
#  Uso: bash fix_maestro_plugin.sh
#  NO requiere sudo
# ═══════════════════════════════════════════════════════════════

set -euo pipefail

PLUGIN_DIR="$HOME/.lmstudio/extensions/plugins/brdcastro/maestro"

echo "════════════════════════════════════════════════════"
echo "  fix_maestro_plugin.sh — Plugin maestro para LM Studio"
echo "════════════════════════════════════════════════════"

# Verificar que el plugin está instalado
if [[ ! -d "$PLUGIN_DIR" ]]; then
    echo "❌ Plugin no encontrado en: $PLUGIN_DIR"
    echo "   Instálalo primero desde LM Studio → Plugins → brdcastro/maestro"
    exit 1
fi

echo ""
echo "[ 1/3 ] Creando src/index.ts (shim hacia dist/)..."
mkdir -p "$PLUGIN_DIR/src"
cat > "$PLUGIN_DIR/src/index.ts" << 'EOF'
// Re-export from compiled dist — src not included in published build
export { main } from "../dist/index.js";
EOF
echo "  ✅ src/index.ts creado"

echo ""
echo "[ 2/3 ] Creando entry unificado (SDK único)..."
cat > "$PLUGIN_DIR/.lmstudio/entry_unified.js" << 'EOF'
// Unified entry: LM Studio plugin runtime + maestro dist
// Uses single @lmstudio/sdk instance to avoid _KVConfigSchematics class mismatch
"use strict";
const { LMStudioClient } = require("@lmstudio/sdk");
const maestro = require("../dist/index.js");

const clientIdentifier = process.env.LMS_PLUGIN_CLIENT_IDENTIFIER;
const clientPasskey    = process.env.LMS_PLUGIN_CLIENT_PASSKEY;
const baseUrl          = process.env.LMS_PLUGIN_BASE_URL;

const client = new LMStudioClient({ clientIdentifier, clientPasskey, baseUrl });
globalThis.__LMS_PLUGIN_CONTEXT = true;

let predictionLoopHandlerSet  = false;
let promptPreprocessorSet     = false;
let configSchematicsSet       = false;
let globalConfigSchematicsSet = false;
let toolsProviderSet          = false;
let generatorSet              = false;

const selfRegistrationHost = client.plugins.getSelfRegistrationHost();

const pluginContext = {
  withPredictionLoopHandler: (g) => {
    if (predictionLoopHandlerSet) throw new Error("PredictionLoopHandler already registered");
    if (toolsProviderSet) throw new Error("PredictionLoopHandler cannot be used with a tools provider");
    predictionLoopHandlerSet = true;
    selfRegistrationHost.setPredictionLoopHandler(g);
    return pluginContext;
  },
  withPromptPreprocessor: (p) => {
    if (promptPreprocessorSet) throw new Error("PromptPreprocessor already registered");
    promptPreprocessorSet = true;
    selfRegistrationHost.setPromptPreprocessor(p);
    return pluginContext;
  },
  withConfigSchematics: (c) => {
    if (configSchematicsSet) throw new Error("Config schematics already registered");
    configSchematicsSet = true;
    selfRegistrationHost.setConfigSchematics(c);
    return pluginContext;
  },
  withGlobalConfigSchematics: (c) => {
    if (globalConfigSchematicsSet) throw new Error("Global config schematics already registered");
    globalConfigSchematicsSet = true;
    selfRegistrationHost.setGlobalConfigSchematics(c);
    return pluginContext;
  },
  withToolsProvider: (t) => {
    if (toolsProviderSet) throw new Error("Tools provider already registered");
    if (predictionLoopHandlerSet) throw new Error("Tools provider cannot be used with a predictionLoopHandler");
    toolsProviderSet = true;
    selfRegistrationHost.setToolsProvider(t);
    return pluginContext;
  },
  withGenerator: (g) => {
    if (generatorSet) throw new Error("Generator already registered");
    generatorSet = true;
    selfRegistrationHost.setGenerator(g);
    return pluginContext;
  },
};

Promise.resolve()
  .then(() => maestro.main(pluginContext))
  .then(() => selfRegistrationHost.initCompleted())
  .catch((err) => {
    console.error("Failed to execute the main function of the plugin.");
    console.error(err);
  });
EOF
echo "  ✅ entry_unified.js creado"

echo ""
echo "[ 3/3 ] Bundleando production.js con esbuild..."
cd "$PLUGIN_DIR"

npx --yes esbuild \
  .lmstudio/entry_unified.js \
  --bundle \
  --platform=node \
  --format=cjs \
  --external:@lmstudio/sdk \
  --external:better-sqlite3 \
  --external:puppeteer \
  --external:sharp \
  --external:fluent-ffmpeg \
  --external:duck-duck-scrape \
  --external:mammoth \
  --external:node-notifier \
  --external:pdf-parse \
  --external:simple-git \
  --external:sql.js \
  --external:zod \
  --outfile=.lmstudio/production.js \
  --log-level=warning

LINES=$(wc -l < .lmstudio/production.js)
echo "  ✅ production.js generado ($LINES líneas)"

# Crear install-state si no existe
if [[ ! -f "install-state.json" ]]; then
    echo "{\"by\":\"node-plugin-installer-v1\",\"at\":$(date +%s%3N | head -c 13)}" > install-state.json
    echo "  ✅ install-state.json creado"
fi

echo ""
echo "════════════════════════════════════════════════════"
echo "✅ Plugin maestro reparado"
echo "════════════════════════════════════════════════════"
echo ""
echo "  Acción necesaria en LM Studio:"
echo "  → Plugins → brdcastro/maestro → toggle OFF → toggle ON"
echo ""
echo "  Verifica en el log:"
echo "  grep 'maestro' ~/.lmstudio/server-logs/\$(date +%Y-%m)/\$(date +%Y-%m-%d).*.log | tail -5"
