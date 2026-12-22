#!/usr/bin/env bash
#
# run-subprocess-env-scrub-tests.sh — structural guard for #835: every step that
# hands a Claude credential to an agent sets CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1
# and runs after its job's "Set up subprocess isolation" step.
#
# A credential step is one whose env: carries CLAUDE_CODE_OAUTH_TOKEN or
# ANTHROPIC_API_KEY, or whose with: carries claude_code_oauth_token. "Detect API
# key" is exempt: it only tests whether the key is set and runs no agent.
#
# Each rule is also driven against a mutated copy, asserting the delta, so a
# guard that stops looking fails here instead of passing silently.
#
# Usage: tests/run-subprocess-env-scrub-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMPL="$ROOT/.github/workflows/agent-implement.yml"
REVIEW="$ROOT/.github/workflows/agent-review.yml"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }

# check <implement.yml> <review.yml> — one problem per line, empty when clean.
check() {
  python3 - "$1" "$2" <<'PY'
import sys, yaml
SETUP = "Set up subprocess isolation"
EXEMPT = {"Detect API key"}
EXPECTED = 7
problems, found = [], 0
for path in sys.argv[1:]:
    label = path.rsplit("/", 1)[-1]
    for job_name, job in (yaml.safe_load(open(path)).get("jobs") or {}).items():
        seen_setup = False
        for step in job.get("steps") or []:
            name = step.get("name", "")
            if name == SETUP:
                seen_setup = True
                continue
            env, with_ = step.get("env") or {}, step.get("with") or {}
            carries = ("CLAUDE_CODE_OAUTH_TOKEN" in env or "ANTHROPIC_API_KEY" in env
                       or "claude_code_oauth_token" in with_)
            if not carries or name in EXEMPT:
                continue
            found += 1
            where = f"{label}:{job_name}:{name}"
            if str(env.get("CLAUDE_CODE_SUBPROCESS_ENV_SCRUB")) != "1":
                problems.append(f"{where}: missing CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'")
            if not seen_setup:
                problems.append(f"{where}: no '{SETUP}' step before it in its job")
if found < EXPECTED:
    problems.append(f"found {found} Claude credential steps, expected {EXPECTED}")
print("\n".join(problems))
PY
}

printf 'current workflows\n'
base="$(check "$IMPL" "$REVIEW")"
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
[[ -z "$base" ]] && pass "every Claude step is scrubbed and isolated" || fail "every Claude step is scrubbed and isolated" "$base"

# mutate <file> <python-expr-on-text> → path of the mutated copy (same basename,
# own directory)
mutate() {
  local src="$1" out
  # Keep the basename: check() labels problems by it, and the needles name it.
  out="$(mktemp -d "$T/mut.XXXXXX")/$(basename "$src")"
  python3 -c 'import sys; t=open(sys.argv[1]).read(); exec(sys.argv[3]); open(sys.argv[2],"w").write(t)' "$src" "$out" "$2"
  printf '%s' "$out"
}
expect_delta() {  # <name> <mutated-report> <needle>
  if [[ "$base" != *"$3"* && "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "needle: $3"$'\n'"report: $2"; fi
}

printf 'mutations\n'
m="$(mutate "$REVIEW" "t=t.replace(\"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'\", \"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '0'\", 1)")"
expect_delta "scrub set to 0 on the review step is caught" "$(check "$IMPL" "$m")" "agent-review.yml:review:Run agent review: missing CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"

m="$(mutate "$IMPL" "t=t.replace('- name: Set up subprocess isolation', '- name: Something else', 1)")"
expect_delta "a missing setup step in implement is caught" "$(check "$m" "$REVIEW")" "implement:Run Claude Code: no 'Set up subprocess isolation'"

m="$(mutate "$IMPL" "import re; t=re.sub(r\"\\n\\s*CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'\", '', t)")"
expect_delta "scrub removed from every implement step is caught" "$(check "$m" "$REVIEW")" "Self-fix loop (human-merge optional self-fix pass): missing CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"

m="$(mutate "$IMPL" "t=t.replace('claude_code_oauth_token:', 'oauth_renamed:', 1).replace('CLAUDE_CODE_OAUTH_TOKEN: \${{', 'RENAMED_TOKEN: \${{')")"
expect_delta "a guard that finds too few steps fails" "$(check "$m" "$REVIEW")" "expected 7"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
