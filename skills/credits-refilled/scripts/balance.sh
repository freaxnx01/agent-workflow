#!/usr/bin/env bash
# OpenRouter balance as JSON: account credits left, and the pipeline key's remaining limit.
# The key comes from Passbolt at runtime; it is never printed.
set -euo pipefail
IFS=$'\n\t'
SECRET=${OPENROUTER_SECRET:-"OpenRouter API Key 'OpenCode'"}
pb() { passbolt list resource --json 2>/dev/null \
  | python3 -I -c "import sys,json;print(next(r['id'] for r in json.load(sys.stdin) if r.get('name')==sys.argv[1]))" "$1" \
  | xargs -I{} passbolt get resource --id {} --json 2>/dev/null \
  | python3 -I -c "import sys,json;print(json.load(sys.stdin)['password'])"; }
KEY=$(pb "$SECRET")
# The header goes to curl on stdin (-K -), so the key never shows up in argv.
get() { printf 'header = "Authorization: Bearer %s"\n' "$KEY" | curl -K - -s -m 20 "$1"; }
credits=$(get https://openrouter.ai/api/v1/credits)
keyinfo=$(get https://openrouter.ai/api/v1/key)
unset KEY
python3 -I - "$credits" "$keyinfo" <<'PY'
import json, sys
c = (json.loads(sys.argv[1] or "{}").get("data") or {})
k = (json.loads(sys.argv[2] or "{}").get("data") or {})
out = {}
if c:
    out["account_left"] = round(c["total_credits"] - c["total_usage"], 2)
if k:
    out["key_limit"] = k.get("limit")
    out["key_remaining"] = k.get("limit_remaining")
print(json.dumps(out))
PY
