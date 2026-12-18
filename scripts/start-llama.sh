#!/usr/bin/env bash
# ────────────────────────────────────────────────────────────────
# start-llama.sh
#
# Ensures llama-server is running on the configured port in router
# mode: model presets are generated from presets.ini.template with
# envsubst (using the variables from .env) and served via
# --models-preset. --models-max 1 keeps a single model loaded; the
# others are loaded on demand.
#
# MODEL_ALIAS (from .env or a positional argument) selects the
# default model: its preset section (section names are the model ids
# exposed by the server API) gets "load-on-startup = true" in the
# generated ini. Router mode does not use --alias.
#
# Can be sourced by localAgent.sh / agent-workspace.sh (which
# load .env before sourcing) or run directly (loads .env itself).
#
# Usage:
#   ./start-llama.sh [MODEL_ALIAS]
# ────────────────────────────────────────────────────────────────
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# exported so envsubst can expand it in presets.ini.template
# (qwen3.8-27B references $SCRIPT_DIR/qwenChatTemplate.jinja)
export SCRIPT_DIR

PRESET_TEMPLATE="$SCRIPT_DIR/presets.ini.template"
PRESETS_INI="/tmp/presets.ini"

# ── load .env ────────────────────────────────────────────────────
if [ -f "$SCRIPT_DIR/.env" ]; then
    set -a
    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/.env"
    set +a
fi

# ── resolve MODEL_ALIAS ──────────────────────────────────────────
# When run directly, accepts an optional positional argument to override
# MODEL_ALIAS from .env (e.g. ./start-llama.sh qwen3.6-27B).
# When sourced, callers should set MODEL_ALIAS before sourcing to override.
if [[ "${BASH_SOURCE[0]}" != "${0}" ]]; then
    # Sourced — $1 belongs to the caller; don't touch it.
    : "${MODEL_ALIAS:=local}"
elif [ $# -ge 1 ]; then
    # Run directly with a positional argument — override .env value.
    MODEL_ALIAS="$1"
else
    : "${MODEL_ALIAS:=local}"
fi

LLAMA_SERVER="${LLAMA_SERVER:?LLAMA_SERVER is not set in .env}"
MODEL_DIR="${MODEL_DIR:?MODEL_DIR is not set in .env}"
: "${CONTEXT_SIZE:=32768}"

# ── generate the presets ini from the template ───────────────────
if ! command -v envsubst >/dev/null 2>&1; then
    echo "envsubst not found — install gettext (e.g. 'brew install gettext' on macOS)" >&2
    exit 1
fi
if [ ! -f "$PRESET_TEMPLATE" ]; then
    echo "preset template not found: $PRESET_TEMPLATE" >&2
    exit 1
fi

# Expand the .env variables (MODEL_DIR, CONTEXT_SIZE, MMPROJ_FILE,
# REASONING_EFFORT, SCRIPT_DIR, ...) into the "real" ini file.
envsubst < "$PRESET_TEMPLATE" > "$PRESETS_INI"

# Aliases without a section in the template fall back to a generic
# single-file configuration (same options the old case block used).
if ! grep -qxF "[$MODEL_ALIAS]" "$PRESETS_INI"; then
    {
        echo ""
        echo "[$MODEL_ALIAS]"
        echo "model = ${MODEL_DIR}/${MODEL_ALIAS}.gguf"
        echo "temp = 0.7"
        echo "flash-attn = on"
        echo "n-gpu-layers = 99"
        echo "presence-penalty = 1.0"
    } >> "$PRESETS_INI"
fi

# Post-process the generated ini:
#  - drop options whose value expanded to empty (e.g. unset MMPROJ_FILE
#    or REASONING_EFFORT), which llama-server would otherwise reject
#  - make exactly one model load at startup: the one selected via
#    MODEL_ALIAS (.env); every other model is loaded on demand
awk -v alias="$MODEL_ALIAS" '
    /^[[:space:]]*[a-zA-Z_]/ && /=([[:space:]]*)$/ { next }
    /^[[:space:]]*load-on-startup[[:space:]]*=/ { next }
    {
        print
        if ($0 == "[" alias "]") {
            print "load-on-startup = true"
        }
    }
' "$PRESETS_INI" > "${PRESETS_INI}.tmp"
mv "${PRESETS_INI}.tmp" "$PRESETS_INI"

# ── start the server ─────────────────────────────────────────────
start_server() {
    echo "→ Starting llama-server on port $PORT (router mode, presets: $PRESETS_INI, default model: $MODEL_ALIAS)..."
    nohup "$LLAMA_SERVER" \
        --models-preset "$PRESETS_INI" \
        --models-max 1 \
        --port "$PORT" \
        --fit off \
        > /tmp/llama-server.log 2>&1 &
    sleep 2
    echo "→ llama-server started"
}

if lsof -iTCP:"$PORT" -sTCP:LISTEN -t >/dev/null 2>&1; then
    # Something is on the port — ask it to (re)load its presets from disk
    # and check whether the model we want is available. The router serves
    # any preset section on demand, so no restart is needed to switch
    # models; a server not running in router mode simply ignores the
    # reload parameter and reports what it serves.
    MODEL_IDS="$(curl -sf "http://localhost:$PORT/v1/models?reload=1" 2>/dev/null \
        | jq -r '.data[]?.id' 2>/dev/null || true)"

    if printf '%s\n' "$MODEL_IDS" | grep -qxF "$MODEL_ALIAS"; then
        echo "→ llama-server already running on port $PORT ('$MODEL_ALIAS' available)"
    else
        FOUND="$(printf '%s\n' "$MODEL_IDS" | tr '\n' ' ' | sed 's/ $//')"
        echo "→ Model '$MODEL_ALIAS' not served on port $PORT (found: ${FOUND:-unknown}) — killing"
        lsof -iTCP:"$PORT" -sTCP:LISTEN -t | xargs kill >/dev/null 2>&1 || true
        sleep 1
        start_server
    fi
else
    start_server
fi