#!/usr/bin/env bash

set -euo pipefail

########################################
# Configuration
########################################

# ── load .env ────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$SCRIPT_DIR/.env" ]; then
    set -a
    # shellcheck disable=SC1091
    source "$SCRIPT_DIR/.env"
    set +a
fi

AGENT="${AGENT:-claude}"
PORT="${PORT:-11434}"

MODEL_DIR="${MODEL_DIR:?MODEL_DIR is not set in .env}"
LLAMA_SERVER="${LLAMA_SERVER:?LLAMA_SERVER is not set in .env}"
MODEL_ALIAS="${MODEL_ALIAS:?MODEL_ALIAS is not set in .env}"

########################################
# Ensure llama-server is running
########################################

# shellcheck disable=SC1091
source "$SCRIPT_DIR/start-llama.sh"

export COLORTERM=truecolor

########################################
# Run the selected agent with forwarded arguments
########################################

case "$AGENT" in
    claude)
        # Claude Code talks to llama.cpp's Anthropic-compatible endpoint.
        # In router mode the server matches model names strictly, so point
        # Claude Code at the model id it serves (the preset section named
        # after MODEL_ALIAS) instead of its built-in claude-* names.
        export ANTHROPIC_BASE_URL="http://localhost:$PORT"
        export ANTHROPIC_AUTH_TOKEN="none"
        export ANTHROPIC_MODEL="${MODEL_ALIAS}"
        export CLAUDE_CODE_ATTRIBUTION_HEADER=0
        exec claude "$@"
        ;;
    opencode)
        # OpenCode talks to llama.cpp's OpenAI-compatible endpoint (/v1).
        # Both run on the host, so localhost is the correct base URL.
        # The models map exposes every enabled model: ENABLED_MODELS from
        # .env (space-separated aliases) plus MODEL_ALIAS, which is always
        # on since it is the default model.
        MODELS_JSON=""
        SEEN=" "
        # shellcheck disable=SC2086 # word-splitting the space-separated list is intentional
        for m in "$MODEL_ALIAS" ${ENABLED_MODELS:-}; do
            case "$SEEN" in *" $m "*) continue ;; esac
            SEEN="${SEEN}${m} "
            entry="\"${m}\": { \"name\": \"${m} (local)\" }"
            if [ -n "$MODELS_JSON" ]; then
                MODELS_JSON="${MODELS_JSON},
        ${entry}"
            else
                MODELS_JSON="${entry}"
            fi
        done
        OCODE_DIR="$HOME/.agent-sandbox/local"
        mkdir -p "$OCODE_DIR"
        cat > "$OCODE_DIR/opencode.json" <<EOF
{
  "\$schema": "https://opencode.ai/config.json",
  "model": "llama.cpp/${MODEL_ALIAS}",
  "permission": "allow",
  "provider": {
    "llama.cpp": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "llama-server (local)",
      "options": {
        "baseURL": "http://localhost:${PORT}/v1",
        "apiKey": "none"
      },
      "models": {
        ${MODELS_JSON}
      }
    }
  }
}
EOF
        export OPENCODE_CONFIG="$OCODE_DIR/opencode.json"
        exec opencode --auto "$@"
        ;;
    *)
        echo "Unknown AGENT: '${AGENT}' (expected 'claude' or 'opencode')" >&2
        exit 1
        ;;
esac
