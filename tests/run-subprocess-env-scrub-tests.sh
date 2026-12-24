#!/usr/bin/env bash
#
# run-subprocess-env-scrub-tests.sh — structural guard for #835: every step that
# hands a Claude credential to an agent takes CLAUDE_CODE_SUBPROCESS_ENV_SCRUB
# from its job's "Decide subprocess env scrub" probe (id scrub_probe), never a
# literal: with a literal 1 the CLI aborts on a runner without bubblewrap. The
# step must run after both "Set up subprocess isolation" and the probe — and the
# probe itself must run after the setup step, or every GitHub-hosted run would
# decide scrub=0. The probe must not be able to fail the job, and every conjunct of the probe's
# `if:` must also be in the Claude step's `if:`, so no gate skips the probe
# while the Claude step runs.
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
import re, sys, yaml
SETUP = "Set up subprocess isolation"
PROBE = "scrub_probe"
EXPR = "${{ steps.scrub_probe.outputs.scrub || '0' }}"
EXEMPT = {"Detect API key"}
EXPECTED = 7

def conjuncts(cond):
    cond = str(cond or "").strip()
    if cond.startswith("${{") and cond.endswith("}}"):
        cond = cond[3:-2]
    return {" ".join(c.split()) for c in cond.split("&&") if c.strip()}

problems, found = [], 0
for path in sys.argv[1:]:
    label = path.rsplit("/", 1)[-1]
    for job_name, job in (yaml.safe_load(open(path)).get("jobs") or {}).items():
        seen_setup, probe = False, None
        for step in job.get("steps") or []:
            name = step.get("name", "")
            if name == SETUP:
                seen_setup = True
                continue
            if step.get("id") == PROBE:
                if not seen_setup:
                    problems.append(f"{label}:{job_name}:{PROBE}: no '{SETUP}' step before the probe")
                probe = step
                continue
            env, with_ = step.get("env") or {}, step.get("with") or {}
            carries = ("CLAUDE_CODE_OAUTH_TOKEN" in env or "ANTHROPIC_API_KEY" in env
                       or "claude_code_oauth_token" in with_)
            if not carries or name in EXEMPT:
                continue
            found += 1
            where = f"{label}:{job_name}:{name}"
            if str(env.get("CLAUDE_CODE_SUBPROCESS_ENV_SCRUB")) != EXPR:
                problems.append(f"{where}: CLAUDE_CODE_SUBPROCESS_ENV_SCRUB is not {EXPR}")
            if not seen_setup:
                problems.append(f"{where}: no '{SETUP}' step before it in its job")
            if probe is None:
                problems.append(f"{where}: no '{PROBE}' step before it in its job")
                continue
            extra = conjuncts(probe.get("if")) - conjuncts(step.get("if"))
            if extra:
                problems.append(f"{where}: probe gated on {sorted(extra)}, which this step is not")
            if probe.get("continue-on-error") is not True:
                problems.append(f"{where}: its probe step can fail the job")
if found < EXPECTED:
    problems.append(f"found {found} Claude credential steps, expected {EXPECTED}")
print("\n".join(problems))
PY
}

printf 'current workflows\n'
base="$(check "$IMPL" "$REVIEW")"
# shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
[[ -z "$base" ]] && pass "every Claude step takes the probed scrub" || fail "every Claude step takes the probed scrub" "$base"

# mutate <file> <python-expr-on-text> → path of the mutated copy (same basename,
# own directory). The expression sees the file text as `t` and `re`.
mutate() {
  local src="$1" out
  # Keep the basename: check() labels problems by it, and the needles name it.
  out="$(mktemp -d "$T/mut.XXXXXX")/$(basename "$src")"
  python3 -c 'import re, sys; t=open(sys.argv[1]).read(); exec(sys.argv[3]); open(sys.argv[2],"w").write(t)' "$src" "$out" "$2"
  printf '%s' "$out"
}
expect_delta() {  # <name> <mutated-report> <needle>
  if [[ "$base" != *"$3"* && "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "needle: $3"$'\n'"report: $2"; fi
}

printf 'mutations\n'
m="$(mutate "$REVIEW" 't=re.sub(r"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: .*", "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: \x271\x27", t, count=1)')"
expect_delta "a literal '1' on the review step is caught" "$(check "$IMPL" "$m")" "agent-review.yml:review:Run agent review: CLAUDE_CODE_SUBPROCESS_ENV_SCRUB is not"

m="$(mutate "$IMPL" 't=t.replace("- name: Set up subprocess isolation", "- name: Something else", 1)')"
expect_delta "a missing setup step in implement is caught" "$(check "$m" "$REVIEW")" "implement:Run Claude Code: no 'Set up subprocess isolation'"

m="$(mutate "$IMPL" 't=t.replace("id: scrub_probe", "id: something_else", 1)')"
expect_delta "a missing probe step in implement is caught" "$(check "$m" "$REVIEW")" "implement:Run Claude Code: no 'scrub_probe'"

m="$(mutate "$IMPL" 't=re.sub(r"\n\s*CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: .*", "", t)')"
expect_delta "scrub removed from every implement step is caught" "$(check "$m" "$REVIEW")" "Self-fix loop (human-merge optional self-fix pass): CLAUDE_CODE_SUBPROCESS_ENV_SCRUB is not"

# Both steps stay before the Claude step, so only the order rule can catch this.
m="$(mutate "$IMPL" '
import yaml
d = yaml.safe_load(t)
s = d["jobs"]["implement"]["steps"]
i = [x.get("name") for x in s].index("Set up subprocess isolation")
j = [x.get("id") for x in s].index("scrub_probe")
s[i], s[j] = s[j], s[i]
t = yaml.safe_dump(d)')"
expect_delta "a probe that runs before the setup step is caught" "$(check "$m" "$REVIEW")" "implement:scrub_probe: no 'Set up subprocess isolation' step before the probe"

# The ai_review_ai_merge probe gets the setup step's stub-review-verdict gate, which
# the self-fix step does not have.
m="$(mutate "$IMPL" 't=re.sub(r"(id: scrub_probe\n(?:\s*#.*\n)*\s*if: \|\n)", lambda g: g.group(1) + "          inputs.stub-review-verdict == \x27\x27 &&\n", t)')"
expect_delta "a probe gate the self-fix step lacks is caught" "$(check "$m" "$REVIEW")" "Self-fix loop (AI-merge optional self-fix pass): probe gated on"

m="$(mutate "$REVIEW" 't=re.sub(r"(id: scrub_probe\n(?:.*\n)*?)\s*continue-on-error: true\n", r"\1", t, count=1)')"
expect_delta "a probe without continue-on-error is caught" "$(check "$IMPL" "$m")" "agent-review.yml:review:Run agent review: its probe step can fail the job"

# shellcheck disable=SC2016  # ${{ }} is workflow syntax for python, not shell
m="$(mutate "$IMPL" 't=t.replace("claude_code_oauth_token:", "oauth_renamed:", 1).replace("CLAUDE_CODE_OAUTH_TOKEN: ${{", "RENAMED_TOKEN: ${{")')"
expect_delta "a guard that finds too few steps fails" "$(check "$m" "$REVIEW")" "expected 7"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
