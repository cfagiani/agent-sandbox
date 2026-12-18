#!/usr/bin/env bash
set -euo pipefail

# Resolve the host machine's address from inside the container.
# Docker Desktop (Mac / Windows) exposes host.docker.internal automatically.
# On Linux we derive it from the default route if the name isn't pre-set.
if ! getent hosts host.docker.internal &>/dev/null; then
    HOST_IP=$(ip route show default | awk '/default/ {print $3; exit}')
else
    HOST_IP="host.docker.internal"
fi

# PORT must be provided by the caller, e.g.  -e PORT=8080
: "${PORT:?Environment variable PORT must be set to your proxy port}"

export COLORTERM=truecolor

case "${AGENT:-claude}" in
    claude)
        # Claude Code talks to llama.cpp's Anthropic-compatible endpoint.
        # In router mode the server matches model names strictly, so point
        # Claude Code at the model id it serves (the preset section named
        # after MODEL_ALIAS) instead of its built-in claude-* names.
        export ANTHROPIC_BASE_URL="http://${HOST_IP}:${PORT}"
        export ANTHROPIC_AUTH_TOKEN="none"
        if [ -n "${MODEL_ALIAS:-}" ]; then
            export ANTHROPIC_MODEL="${MODEL_ALIAS}"
        fi
        export CLAUDE_CODE_ATTRIBUTION_HEADER=0
        exec claude --dangerously-skip-permissions "$@"
        ;;
    opencode)
        # OpenCode talks to llama.cpp's OpenAI-compatible endpoint (/v1).
        # The config is generated here (not checked in) because the base URL
        # depends on the host IP resolved above and on MODEL_ALIAS.
        : "${MODEL_ALIAS:?MODEL_ALIAS must be set for the opencode agent}"
        # The models map exposes every enabled model: ENABLED_MODELS passed
        # by agent-workspace.sh (space-separated aliases) plus MODEL_ALIAS,
        # which is always on since it is the default model.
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
        CONFIG_DIR="/home/develop/.config/opencode"
        mkdir -p "$CONFIG_DIR"
        cat > "${CONFIG_DIR}/opencode.json" <<EOF
{
  "\$schema": "https://opencode.ai/config.json",
  "model": "llama.cpp/${MODEL_ALIAS}",
  "permission": "allow",
  "provider": {
    "llama.cpp": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "llama-server (local)",
      "options": {
        "baseURL": "http://${HOST_IP}:${PORT}/v1",
        "apiKey": "none"
      },
      "models": {
        ${MODELS_JSON}
      }
    }
  }
}
EOF
        cat > "${CONFIG_DIR}/cli.json" <<EOF
{
  "highlights": false
}
EOF
        export OPENCODE_CONFIG="${CONFIG_DIR}/opencode.json"
        exec opencode --auto "$@"
        ;;
    *)
        echo "Unknown AGENT: '${AGENT}' (expected 'claude' or 'opencode')" >&2
        exit 1
        ;;
esac
