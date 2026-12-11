#!/usr/bin/env bash
# Route the existing Claude Code tool loop to the Codex model provider.
#
# The router listens on loopback. The upstream URL and bearer token stay in
# this process and its mode-0600 config; the agent only receives a random
# router key. Run this before scripts/*/run_agent.sh.
set -euo pipefail

command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 1; }
command -v openssl >/dev/null || { echo "openssl is required" >&2; exit 1; }
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
plugin_file="$script_dir/codex_router_transformer.js"
[ -f "$plugin_file" ] || { echo "Codex router transformer is missing: $plugin_file" >&2; exit 1; }

# A self-hosted runner can keep the corporate credential on its own disk instead
# of uploading it to GitHub. GitHub-hosted runners use repository secrets.
codex_env_file=${CODEX_ENV_FILE:-${HOME:-}/.mobile-agent-testers/codex.env}
requested_model=${CODEX_MODEL:-${MODEL:-}}
if [ -z "${CODEX_CHAT_COMPLETIONS_URL:-}" ] || [ -z "${CODEX_API_KEY:-}" ] \
  || [ -z "$requested_model" ]; then
  if [ -f "$codex_env_file" ]; then
    if ! python3 - "$codex_env_file" <<'PY'
import os
import stat
import sys

path = sys.argv[1]
mode = stat.S_IMODE(os.stat(path).st_mode)
if mode & 0o077:
    raise SystemExit("refusing a Codex env file readable by group or others")
PY
    then
      exit 1
    fi
    # shellcheck disable=SC1090
    source "$codex_env_file"
  fi
fi
if [ -n "$requested_model" ]; then
  CODEX_MODEL=$requested_model
fi

: "${CODEX_CHAT_COMPLETIONS_URL:?CODEX_CHAT_COMPLETIONS_URL is required (or put it in CODEX_ENV_FILE)}"
: "${CODEX_API_KEY:?CODEX_API_KEY is required (or put it in CODEX_ENV_FILE)}"
codex_model=${CODEX_MODEL:-${MODEL:-}}
: "${codex_model:?CODEX_MODEL or MODEL is required}"

CODEX_CHAT_COMPLETIONS_URL=$(python3 - "$CODEX_CHAT_COMPLETIONS_URL" <<'PY'
import sys
from urllib.parse import urlsplit, urlunsplit

parts = urlsplit(sys.argv[1])
if parts.scheme not in ("http", "https") or not parts.hostname:
    raise SystemExit("CODEX_CHAT_COMPLETIONS_URL must be an http(s) URL")
if parts.username is not None or parts.password is not None:
    raise SystemExit("CODEX_CHAT_COMPLETIONS_URL must not contain user credentials")
path = parts.path.rstrip("/")
if path in ("", "/"):
    path = "/v1/chat/completions"
elif path.endswith("/v1"):
    path += "/chat/completions"
elif not path.endswith("/chat/completions"):
    raise SystemExit("CODEX_CHAT_COMPLETIONS_URL must end in /v1 or /chat/completions")
print(urlunsplit((parts.scheme, parts.netloc, path, parts.query, parts.fragment)))
PY
)
case "$codex_model" in
  ""|*[!A-Za-z0-9._:/+-]*) echo "CODEX_MODEL contains unsupported characters" >&2; exit 1 ;;
esac

command -v ccr >/dev/null || { echo "claude-code-router (ccr) is not installed" >&2; exit 1; }
command -v curl >/dev/null || { echo "curl is required" >&2; exit 1; }

router_home=${1:-${RUNNER_TEMP:-/tmp}/mobile-agent-codex-router}
config_dir="$router_home/.claude-code-router"
config_file="$config_dir/config.json"
start_log="$config_dir/start.log"
port=${CCR_PORT:-}
if [ -z "$port" ]; then
  port=$(python3 - <<'PY'
import socket

with socket.socket() as sock:
    sock.bind(("127.0.0.1", 0))
    print(sock.getsockname()[1])
PY
  )
fi
case "$port" in
  ""|*[!0-9]*) echo "CCR_PORT must be an integer" >&2; exit 1 ;;
esac
if [ "$port" -lt 1024 ] || [ "$port" -gt 65535 ]; then
  echo "CCR_PORT must be between 1024 and 65535" >&2
  exit 1
fi
router_key=${CCR_ROUTER_KEY:-}
[ -n "$router_key" ] || router_key=$(openssl rand -hex 32)
reasoning_effort=${CODEX_REASONING_EFFORT:-medium}
case "$reasoning_effort" in
  minimal|low|medium|high) ;;
  *) echo "CODEX_REASONING_EFFORT must be minimal, low, medium, or high" >&2; exit 1 ;;
esac

mkdir -p "$config_dir"
chmod 700 "$router_home" "$config_dir"

CCR_PORT="$port" CCR_ROUTER_KEY="$router_key" CODEX_MODEL="$codex_model" \
  CODEX_CHAT_COMPLETIONS_URL="$CODEX_CHAT_COMPLETIONS_URL" CODEX_API_KEY="$CODEX_API_KEY" \
  CODEX_ROUTER_PLUGIN="$plugin_file" CODEX_REASONING_EFFORT="$reasoning_effort" \
  python3 - "$config_file" <<'PY'
import json
import os
import sys

model = os.environ["CODEX_MODEL"]
path = sys.argv[1]
config = {
    "HOST": "127.0.0.1",
    "PORT": int(os.environ.get("CCR_PORT", "34567")),
    "APIKEY": os.environ["CCR_ROUTER_KEY"],
    "LOG": False,
    "NON_INTERACTIVE_MODE": True,
    "API_TIMEOUT_MS": 600000,
    "transformers": [{
        "path": os.environ["CODEX_ROUTER_PLUGIN"],
        "options": {
            "reasoning_effort": os.environ["CODEX_REASONING_EFFORT"],
            "min_max_tokens": 4096,
        },
    }],
    "Providers": [{
        "name": "codex",
        "api_base_url": os.environ["CODEX_CHAT_COMPLETIONS_URL"],
        "api_key": os.environ["CODEX_API_KEY"],
        "models": [model],
        "transformer": {"use": ["codex-model"]},
    }],
    "Router": {
        key: f"codex,{model}"
        for key in ("default", "background", "think", "longContext", "webSearch", "image")
    },
}
with open(path, "w", encoding="utf-8") as handle:
    json.dump(config, handle, indent=2)
    handle.write("\n")
PY
chmod 600 "$config_file"

# A self-hosted runner may reuse a home directory. Stop an old router first so
# it cannot keep stale upstream credentials or a different model.
HOME="$router_home" ccr stop >/dev/null 2>&1 || true
HOME="$router_home" CCR_PORT="$port" env -u CODEX_CHAT_COMPLETIONS_URL \
  -u CODEX_API_KEY -u CODEX_MODEL nohup ccr start >"$start_log" 2>&1 &
launcher=$!
disown "$launcher" 2>/dev/null || true

health_url="http://127.0.0.1:$port/health"
ready=0
for _ in $(seq 1 90); do
  if curl -fsS --max-time 2 "$health_url" >/dev/null 2>&1; then
    ready=1
    break
  fi
  if ! kill -0 "$launcher" 2>/dev/null && ! HOME="$router_home" ccr status >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
if [ "$ready" -ne 1 ]; then
  echo "Codex model router did not become ready; details stay in $start_log" >&2
  HOME="$router_home" ccr stop >/dev/null 2>&1 || true
  exit 1
fi

emit_env() {
  local key=$1 value=$2
  if [ -n "${GITHUB_ENV:-}" ]; then
    printf '%s=%s\n' "$key" "$value" >> "$GITHUB_ENV"
  else
    printf 'export %s=%q\n' "$key" "$value"
  fi
}

ANTHROPIC_BASE_URL="http://127.0.0.1:$port"
ANTHROPIC_AUTH_TOKEN="$router_key"
ANTHROPIC_API_KEY=""
CLAUDE_CODE_OAUTH_TOKEN=""
LLM_BASE_URL=""
LLM_API_KEY=""
MODEL="$codex_model"
CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
API_TIMEOUT_MS=600000
FORCE_PROMPT_CACHING_5M=1
CODEX_ROUTER_ACTIVE=1

emit_env ANTHROPIC_BASE_URL "$ANTHROPIC_BASE_URL"
emit_env ANTHROPIC_AUTH_TOKEN "$ANTHROPIC_AUTH_TOKEN"
emit_env ANTHROPIC_API_KEY "$ANTHROPIC_API_KEY"
emit_env CLAUDE_CODE_OAUTH_TOKEN "$CLAUDE_CODE_OAUTH_TOKEN"
emit_env LLM_BASE_URL "$LLM_BASE_URL"
emit_env LLM_API_KEY "$LLM_API_KEY"
emit_env MODEL "$MODEL"
emit_env CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC "$CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"
emit_env API_TIMEOUT_MS "$API_TIMEOUT_MS"
emit_env FORCE_PROMPT_CACHING_5M "$FORCE_PROMPT_CACHING_5M"
emit_env CODEX_ROUTER_ACTIVE "$CODEX_ROUTER_ACTIVE"
for key in ANTHROPIC_MODEL ANTHROPIC_DEFAULT_OPUS_MODEL ANTHROPIC_DEFAULT_SONNET_MODEL \
  ANTHROPIC_DEFAULT_HAIKU_MODEL CLAUDE_CODE_SUBAGENT_MODEL; do
  emit_env "$key" "$codex_model"
done

echo "Codex model router ready on 127.0.0.1:$port for $codex_model"
