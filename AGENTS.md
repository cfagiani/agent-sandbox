# AGENTS.md

This repo is a set of bash scripts plus one Dockerfile that run a coding agent (Claude Code or OpenCode) against a local llama.cpp server. There is no application code, no test suite, and no lint/typecheck.

## Commands

- `./scripts/agent-workspace.sh` — main entrypoint. Starts colima and llama-server if needed, builds the image if missing, runs the agent in a container with the current directory mounted at `/workspace`.
- `./scripts/localAgent.sh` — same, but runs the agent directly on the host (no Docker).
- `./scripts/build-image.sh` — builds `<IMAGE_NAME>-base` (from `docker/base.Dockerfile`, a cached no-op unless that file changes), then the agent images named in `BUILD_AGENTS` (`scripts/.env`; both by default) on top of it (`--agent <name>` overrides `BUILD_AGENTS` for one; `--no-cache` bypasses the cache for the agent image only, e.g. to pick up new agent versions — the base is never rebuilt by it).
- `./scripts/start-llama.sh [MODEL_ALIAS]` — starts or reuses llama-server in router mode: generates `/tmp/presets.ini` from `scripts/presets.ini.template` (envsubst with `.env`) and serves it via `--models-preset` with `--models-max 1`; the section matching `MODEL_ALIAS` gets `load-on-startup = true`. Kills and restarts the server if the port doesn't serve `MODEL_ALIAS`.

Verify script changes with `bash -n <script>` (and shellcheck if available).

## Configuration

- `scripts/.env` (gitignored, machine-specific) — copy from `scripts/.env.example`. `MODEL_DIR`, `LLAMA_SERVER`, and `MODEL_ALIAS` are required; scripts hard-fail (`:?`) without them. `AGENT` defaults to `claude`; `BUILD_AGENTS` (space-separated, used by `build-image.sh`) defaults to both agents.
- `MODEL_ALIAS` is dual-purpose: it selects the preset section in `scripts/presets.ini.template` (section names are the model ids served by the router) that gets `load-on-startup = true`, and it is the model id in the generated agent configs (`ANTHROPIC_MODEL` for claude, `opencode.json` for opencode). Adding a new model means adding a section to the template; an alias without a section falls back to a generic `$MODEL_DIR/<alias>.gguf` preset.
- The `qwen3.8-27B` preset section additionally depends on `scripts/qwenChatTemplate.jinja` (referenced as `$SCRIPT_DIR/qwenChatTemplate.jinja` + `jinja = on`).
- `MMPROJ_FILE` and `REASONING_EFFORT` (optional) become global (`[*]`) defaults in the generated presets; empty/unset values are stripped from the generated ini. `MMPROJ_FILE` applies to whichever model is loaded — keep it in sync with `MODEL_ALIAS`.
- `ENABLED_MODELS` (optional, space-separated) lists the model aliases to enable ("on"): `localAgent.sh` and `docker/entrypoint.sh` expose them — plus `MODEL_ALIAS`, always the default — in the generated `opencode.json` models map. `agent-workspace.sh` forwards the variable into the container.

## Gotchas

- Two Dockerfiles, three images: `docker/base.Dockerfile` builds the common base (`<IMAGE_NAME>-base`); `docker/Dockerfile` adds the agent selected at build time via `--build-arg AGENT=claude|opencode` (base supplied via `--build-arg BASE_IMAGE`). Agent rebuilds never re-run the base layers; `--no-cache` only busts the agent layer. `agent-workspace.sh` skips the build if the image already exists — `docker rmi <image>` (add `<IMAGE_NAME>-base` to also drop the base) or `build-image.sh --no-cache` to force a rebuild.
- OpenCode's `opencode.json` is generated at runtime by `docker/entrypoint.sh` (or `localAgent.sh`) because it depends on the resolved host IP and `MODEL_ALIAS`. Never check it in.
- Per-workspace sandbox: `~/.agent-sandbox/workspaces/<sha256(pwd)[:16]>` is mounted as the agent's config dir. For claude, `settings.json` is seeded from `claude/initial_settings.json` on first run.
- `agent-workspace.sh` assumes macOS colima (`colima start --memory 6`); on a Linux host without colima it will fail at that step.
- `docker/entrypoint.sh` resolves the host address: `host.docker.internal` if it resolves, otherwise the default-route IP.
- `start-llama.sh` works both sourced (caller sets `MODEL_ALIAS` first) and run directly (positional arg overrides `.env`). Preserve that dual mode when editing.
- `start-llama.sh` needs `envsubst` (macOS: `brew install gettext`) and regenerates `/tmp/presets.ini` on every run, asking a running server to pick it up via `GET /v1/models?reload=1` — template edits apply without a restart. Router mode matches request model names strictly against preset section names (plus each section's `alias` list); there is no `--alias` fallback, which is why `MODEL_ALIAS` must equal a section name and claude is pointed at it via `ANTHROPIC_MODEL`.
- Every script loads `scripts/.env` itself and uses `set -euo pipefail`; keep new scripts self-contained in the same style.

## Conventions

- Commit messages are short and lowercase (see `git log`).
- Never commit `scripts/.env` (contains local paths); keep `scripts/.env.example` in sync when adding variables.
- `.idea/` is untracked IDE config — do not commit it.
