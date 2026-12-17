#!/usr/bin/env bash
#
# run-api-key-billing-tests.sh — structural guard for #540/#752: the optional
# ANTHROPIC_API_KEY bills only the Claude implement step, and only through the
# Agent SDK — the one runtime the Max API credit covers (Claude Code is not).
#
#   1. agent-implement.yml declares the secret, required: false;
#   2. the claude-implement.yml shim declares it, required: false;
#   3. the key is referenced by exactly two steps: "Detect API key" (id
#      api_key) and "Run Claude Agent SDK" (id claude_sdk_run, via env:);
#   4. "Run Claude Code" (the base action) gets no key, gets the OAuth token
#      selected by the issue's billing:* label (#824 — the _TEAM / _PERSONAL
#      secret, falling back to CLAUDE_CODE_OAUTH_TOKEN), and is gated on
#      has-api-key != 'true'; the SDK step is gated on == 'true' and carries
#      the same wall-clock cap;
#   5. nothing else (no review, no self-fix, no job-level env) references it;
#   6. the upload and adapt steps read execution_file from either run step.
#
# Every assertion is also driven against a deliberately broken copy (the
# mutations below): a guard that no longer looks at anything must fail here,
# not pass silently. Each mutation asserts the *delta* — the problem line is
# absent from the unmutated report and present after the mutation. Matching
# the mutated report alone would pass on a baseline that is already broken for
# an unrelated reason, i.e. exactly when the guard has to earn its keep.
#
# Usage: tests/run-api-key-billing-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WF="$ROOT/.github/workflows/agent-implement.yml"
SHIM="$ROOT/.github/workflows/claude-implement.yml"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0; FAIL_NAMES=()
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }

# check_workflows <agent-implement.yml> <claude-implement.yml> — one problem per line.
check_workflows() {
  python3 - "$1" "$2" <<'PY'
import sys, yaml
wf_path, shim_path = sys.argv[1], sys.argv[2]
KEY_REF = "secrets.ANTHROPIC_API_KEY"
WANT_KEY = "${{ secrets.ANTHROPIC_API_KEY }}"
WANT_OAUTH = ("${{ steps.billing.outputs.billing == 'team' && secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM || "
              "steps.billing.outputs.billing == 'personal' && secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL || "
              "secrets.CLAUDE_CODE_OAUTH_TOKEN }}")   # #824: OAuth secret picked by billing label
GATE_OFF = "steps.api_key.outputs.has-api-key != 'true'"
GATE_ON = "steps.api_key.outputs.has-api-key == 'true'"
FALLBACK = "steps.claude_run.outputs.execution_file || steps.claude_sdk_run.outputs.execution_file"
ALLOWED = {"Detect API key", "Run Claude Agent SDK"}
problems = []

def load(path):
    return yaml.safe_load(open(path))

def call_secrets(doc):
    on = doc.get("on", doc.get(True)) or {}   # PyYAML reads the key `on` as True
    return (on.get("workflow_call") or {}).get("secrets") or {}

wf, shim = load(wf_path), load(shim_path)
for label, doc in (("agent-implement.yml", wf), ("claude-implement.yml", shim)):
    decl = call_secrets(doc).get("ANTHROPIC_API_KEY")
    if decl is None:
        problems.append(f"{label}: does not declare secret ANTHROPIC_API_KEY")
    elif decl.get("required") is not False:
        problems.append(f"{label}: ANTHROPIC_API_KEY must be required: false, got {decl.get('required')!r}")

named = {}
for job_name, job in (wf.get("jobs") or {}).items():
    job_rest = {k: v for k, v in job.items() if k != "steps"}
    if KEY_REF in str(job_rest):
        problems.append(f"{job_name}: job-level keys reference {KEY_REF}")
    for step in job.get("steps") or []:
        if job_name == "implement":
            named[step.get("name")] = step
        if KEY_REF in str(step) and not (job_name == "implement" and step.get("name") in ALLOWED):
            problems.append(f"{job_name}: step '{step.get('name')}' references {KEY_REF}")

def need(name):
    s = named.get(name)
    if s is None:
        problems.append(f"implement: no step named '{name}'")
    return s

detect = need("Detect API key")
if detect is not None:
    if detect.get("id") != "api_key":
        problems.append(f"Detect API key: id is {detect.get('id')!r}, want 'api_key'")
    if str((detect.get("env") or {}).get("ANTHROPIC_API_KEY", "")).strip() != WANT_KEY:
        problems.append("Detect API key: env.ANTHROPIC_API_KEY must be the secret")

base = need("Run Claude Code")
if base is not None:
    with_ = base.get("with") or {}
    if "anthropic_api_key" in with_:
        problems.append("Run Claude Code: must not pass anthropic_api_key")
    if str(with_.get("claude_code_oauth_token", "")).strip() != WANT_OAUTH:
        problems.append(f"Run Claude Code: claude_code_oauth_token is {with_.get('claude_code_oauth_token')!r}, want {WANT_OAUTH!r}")
    if GATE_OFF not in str(base.get("if", "")):
        problems.append(f"Run Claude Code: if does not gate on {GATE_OFF}")

sdk = need("Run Claude Agent SDK")
if sdk is not None:
    if sdk.get("id") != "claude_sdk_run":
        problems.append(f"Run Claude Agent SDK: id is {sdk.get('id')!r}, want 'claude_sdk_run'")
    if GATE_ON not in str(sdk.get("if", "")):
        problems.append(f"Run Claude Agent SDK: if does not gate on {GATE_ON}")
    if str((sdk.get("env") or {}).get("ANTHROPIC_API_KEY", "")).strip() != WANT_KEY:
        problems.append("Run Claude Agent SDK: env.ANTHROPIC_API_KEY must be the secret")
    if base is not None and sdk.get("timeout-minutes") != base.get("timeout-minutes"):
        problems.append("Run Claude Agent SDK: timeout-minutes differs from Run Claude Code")

for name, fields in (("Upload raw Claude output (diagnostics)", ("if", "with.path")),
                     ("Adapt execution_file -> result.json", ("if", "env.EXECUTION_FILE"))):
    s = need(name)
    if s is None:
        continue
    for field in fields:
        val = s
        for part in field.split("."):
            val = (val or {}).get(part) if isinstance(val, dict) else None
        if FALLBACK not in str(val or ""):
            problems.append(f"{name}: {field} lacks the claude_sdk_run fallback")

print("\n".join(problems))
PY
}

# mutate <kind> — writes broken copies to $T/wf.yml and $T/shim.yml.
mutate() {
  python3 - "$1" "$WF" "$SHIM" "$T/wf.yml" "$T/shim.yml" <<'PY'
import sys, yaml
kind, wf_in, shim_in, wf_out, shim_out = sys.argv[1:6]
wf, shim = yaml.safe_load(open(wf_in)), yaml.safe_load(open(shim_in))
# A missing anchor means the workflow was restructured, which is a finding, not
# a crash: exit with a readable message so the caller reports one failed
# assertion instead of dying mid-loop on a traceback with no summary.
def secrets(label, doc):
    on = doc.get("on", doc.get(True)) or {}   # PyYAML reads the key `on` as True
    block = (on.get("workflow_call") or {}).get("secrets")
    if block is None:
        sys.exit(f"{label}: no on.workflow_call.secrets block to mutate")
    return block
def step(job, what, pred):
    for s in ((wf.get("jobs") or {}).get(job) or {}).get("steps") or []:
        if pred(s):
            return s
    sys.exit(f"{job}: no step matching {what} to mutate")
named = lambda name: step("implement", f"name '{name}'", lambda s: s.get("name") == name)
if kind == "drop-wf-secret":
    secrets("agent-implement.yml", wf).pop("ANTHROPIC_API_KEY", None)
elif kind == "shim-required-true":
    secrets("claude-implement.yml", shim)["ANTHROPIC_API_KEY"] = {"required": True}
elif kind == "key-to-base-action":
    named("Run Claude Code").setdefault("with", {})["anthropic_api_key"] = "${{ secrets.ANTHROPIC_API_KEY }}"
elif kind == "base-action-ungated":
    s = named("Run Claude Code")
    s["if"] = str(s.get("if", "")).replace(" && steps.api_key.outputs.has-api-key != 'true'", "")
elif kind == "sdk-ungated":
    s = named("Run Claude Agent SDK")
    s["if"] = str(s.get("if", "")).replace(" && steps.api_key.outputs.has-api-key == 'true'", "")
elif kind == "sdk-no-timeout":
    named("Run Claude Agent SDK").pop("timeout-minutes", None)
elif kind == "upload-no-fallback":
    named("Upload raw Claude output (diagnostics)")["with"]["path"] = "${{ steps.claude_run.outputs.execution_file }}"
elif kind == "adapt-no-fallback":
    named("Adapt execution_file -> result.json")["env"]["EXECUTION_FILE"] = "${{ steps.claude_run.outputs.execution_file }}"
elif kind == "leak-review":
    s = step("ai_review_ai_merge", "name 'Run agent review'", lambda s: s.get("name") == "Run agent review")
    s.setdefault("env", {})["ANTHROPIC_API_KEY"] = "${{ secrets.ANTHROPIC_API_KEY }}"
elif kind == "leak-selffix":
    s = step("ai_review_human_merge", "a run: of self-fix-loop.sh", lambda s: "self-fix-loop.sh" in str(s.get("run", "")))
    s.setdefault("env", {})["ANTHROPIC_API_KEY"] = "${{ secrets.ANTHROPIC_API_KEY }}"
elif kind == "leak-job-env":
    job = (wf.get("jobs") or {}).get("implement")
    if job is None:
        sys.exit("implement: no such job to mutate")
    job.setdefault("env", {})["ANTHROPIC_API_KEY"] = "${{ secrets.ANTHROPIC_API_KEY }}"
else:
    sys.exit(f"unknown mutation {kind}")
yaml.safe_dump(wf, open(wf_out, "w"), sort_keys=False)
yaml.safe_dump(shim, open(shim_out, "w"), sort_keys=False)
PY
}

printf '\n── #540/#752 ANTHROPIC_API_KEY: shipped workflows are clean ──\n'
if ! out="$(check_workflows "$WF" "$SHIM" 2>"$T/err")"; then
  fail "agent-implement.yml + shim satisfy #540/#752" "the checker itself failed: $(cat "$T/err")"
  out=''
elif [[ -n "$out" ]]; then
  fail "agent-implement.yml + shim satisfy #540/#752" "$out"
else
  pass "agent-implement.yml + shim satisfy #540/#752"
fi

printf '\n── #540/#752 guard catches each broken copy ──\n'
# kind:expected-substring-in-the-problem-report
for spec in \
  "drop-wf-secret:agent-implement.yml: does not declare" \
  "shim-required-true:claude-implement.yml: ANTHROPIC_API_KEY must be required: false" \
  "key-to-base-action:implement: step 'Run Claude Code' references" \
  "base-action-ungated:Run Claude Code: if does not gate" \
  "sdk-ungated:Run Claude Agent SDK: if does not gate" \
  "sdk-no-timeout:Run Claude Agent SDK: timeout-minutes differs" \
  "upload-no-fallback:Upload raw Claude output (diagnostics): with.path lacks" \
  "adapt-no-fallback:Adapt execution_file -> result.json: env.EXECUTION_FILE lacks" \
  "leak-review:ai_review_ai_merge: step 'Run agent review'" \
  "leak-selffix:ai_review_human_merge: step 'Self-fix loop" \
  "leak-job-env:implement: job-level keys"; do
  kind="${spec%%:*}"; want="${spec#*:}"
  if ! mutate "$kind" 2>"$T/err"; then
    fail "flags $kind" "the mutation could not be applied: $(cat "$T/err")"
    continue
  fi
  if ! got="$(check_workflows "$T/wf.yml" "$T/shim.yml" 2>"$T/err")"; then
    fail "flags $kind" "the checker failed on the mutated copy: $(cat "$T/err")"
    continue
  fi
  # The delta, not just the presence: a problem line the clean report already
  # carries proves nothing about this mutation.
  if [[ "$out" == *"$want"* ]]; then
    fail "flags $kind" "not a delta — the unmutated report already contains: $want"
  elif [[ "$got" == *"$want"* ]]; then
    pass "flags $kind"
  else
    fail "flags $kind" "want: $want"$'\n'"got: ${got:-<clean>}"
  fi
done

printf '\n── #540/#752 this repo'\''s own caller forwards the key ──\n'
# shellcheck disable=SC2016  # literal Actions expression, not shell
if grep -qF 'ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}' "$ROOT/.github/workflows/agent.yml"; then
  pass "agent.yml forwards ANTHROPIC_API_KEY"
else
  fail "agent.yml forwards ANTHROPIC_API_KEY" "missing in .github/workflows/agent.yml"
fi

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if [[ "$FAIL" -gt 0 ]]; then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
