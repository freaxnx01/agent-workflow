#!/usr/bin/env bash
#
# run-billing-label-workflow-tests.sh — structural guard for #824: every Claude
# call of an ai-implement run picks its OAuth secret by the issue's
# `billing:team` / `billing:personal` label.
#
#   1. agent-implement.yml and the claude-implement.yml shim declare
#      CLAUDE_CODE_OAUTH_TOKEN_TEAM and CLAUDE_CODE_OAUTH_TOKEN_PERSONAL,
#      both required: false;
#   2. job `implement` has a step `id: billing` running classify-billing.sh,
#      placed before "Run Claude Code", not gated on has-api-key, and handed
#      only the presence of the two secrets (HAS_TEAM_TOKEN /
#      HAS_PERSONAL_TOKEN), never a value;
#   3. implement.outputs.billing is the step's output;
#   4. no step passes the bare CLAUDE_CODE_OAUTH_TOKEN any more; the five token
#      uses (implement's "Run Claude Code", review + self-fix in both review
#      jobs) are the selection expression, which ends in the bare fallback so a
#      skipped classify step (stub mode) still gets the default token;
#   5. the _TEAM / _PERSONAL secrets appear nowhere else.
#
# Every assertion is also driven against a deliberately broken copy (the
# mutations below), asserting the *delta*: the problem line is absent from the
# unmutated report and present after the mutation. Same pattern as
# run-api-key-billing-tests.sh.
#
# Usage: tests/run-billing-label-workflow-tests.sh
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
TEAM, PERSONAL = "CLAUDE_CODE_OAUTH_TOKEN_TEAM", "CLAUDE_CODE_OAUTH_TOKEN_PERSONAL"
BARE = "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}"
def select(src):
    return (f"${{{{ {src} == 'team' && secrets.{TEAM} || "
            f"{src} == 'personal' && secrets.{PERSONAL} || "
            f"secrets.CLAUDE_CODE_OAUTH_TOKEN }}}}")
WANT_IMPLEMENT = select("steps.billing.outputs.billing")
WANT_NEEDS = select("needs.implement.outputs.billing")
WANT_HAS = {"HAS_TEAM_TOKEN": f"${{{{ secrets.{TEAM} != '' }}}}",
            "HAS_PERSONAL_TOKEN": f"${{{{ secrets.{PERSONAL} != '' }}}}"}
REVIEW_JOBS = ("ai_review_ai_merge", "ai_review_human_merge")
problems = []

def call_secrets(doc):
    on = doc.get("on", doc.get(True)) or {}   # PyYAML reads the key `on` as True
    return (on.get("workflow_call") or {}).get("secrets") or {}

wf, shim = yaml.safe_load(open(wf_path)), yaml.safe_load(open(shim_path))

# 1. declarations
for label, doc in (("agent-implement.yml", wf), ("claude-implement.yml", shim)):
    for name in (TEAM, PERSONAL):
        decl = call_secrets(doc).get(name)
        if decl is None:
            problems.append(f"{label}: does not declare secret {name}")
        elif decl.get("required") is not False:
            problems.append(f"{label}: {name} must be required: false, got {decl.get('required')!r}")

jobs = wf.get("jobs") or {}
implement = jobs.get("implement") or {}
steps = implement.get("steps") or []

# 2. the classify step
billing_idx = next((i for i, s in enumerate(steps) if s.get("id") == "billing"), None)
run_idx = next((i for i, s in enumerate(steps) if s.get("name") == "Run Claude Code"), None)
if run_idx is None:
    problems.append("implement: no step named 'Run Claude Code'")
if billing_idx is None:
    problems.append("implement: no step with id 'billing'")
else:
    billing = steps[billing_idx]
    if "classify-billing.sh" not in str(billing.get("run", "")):
        problems.append("billing step: does not run classify-billing.sh")
    if run_idx is not None and billing_idx > run_idx:
        problems.append("billing step: placed after 'Run Claude Code'")
    if "has-api-key" in str(billing.get("if", "")):
        problems.append("billing step: if must not gate on has-api-key")
    env = billing.get("env") or {}
    for key, want in WANT_HAS.items():
        if str(env.get(key, "")).strip() != want:
            problems.append(f"billing step: env.{key} is {env.get(key)!r}, want {want!r}")

# 3. job output
got_out = str((implement.get("outputs") or {}).get("billing", "")).strip()
if got_out != "${{ steps.billing.outputs.billing }}":
    problems.append(f"implement: outputs.billing is {got_out!r}, want '${{{{ steps.billing.outputs.billing }}}}'")

# 4 + 5. token uses; collect the allowed locations so 5 can skip them.
allowed = set()   # (job, step index)
for i, s in enumerate(steps):
    if s.get("name") == "Run Claude Code":
        got = str((s.get("with") or {}).get("claude_code_oauth_token", "")).strip()
        if got != WANT_IMPLEMENT:
            problems.append(f"implement: 'Run Claude Code' claude_code_oauth_token is {got!r}, want the billing selection")
        allowed.add(("implement", i))
for job_name in REVIEW_JOBS:
    uses = 0
    for i, s in enumerate((jobs.get(job_name) or {}).get("steps") or []):
        env = s.get("env") or {}
        if "CLAUDE_CODE_OAUTH_TOKEN" not in env:
            continue
        uses += 1
        allowed.add((job_name, i))
        got = str(env["CLAUDE_CODE_OAUTH_TOKEN"]).strip()
        if got != WANT_NEEDS:
            problems.append(f"{job_name}: step '{s.get('name')}' CLAUDE_CODE_OAUTH_TOKEN is {got!r}, want the needs.implement billing selection")
    if uses != 2:
        problems.append(f"{job_name}: {uses} steps pass CLAUDE_CODE_OAUTH_TOKEN, want 2 (review + self-fix)")

for job_name, job in jobs.items():
    job_rest = {k: v for k, v in job.items() if k != "steps"}
    for name in (TEAM, PERSONAL):
        if name in str(job_rest):
            problems.append(f"{job_name}: job-level keys reference {name}")
    if BARE in str(job_rest):
        problems.append(f"{job_name}: job-level keys pass the bare CLAUDE_CODE_OAUTH_TOKEN")
    for i, s in enumerate(job.get("steps") or []):
        if BARE in str(s):
            problems.append(f"{job_name}: step '{s.get('name')}' passes the bare CLAUDE_CODE_OAUTH_TOKEN")
        if (job_name, i) in allowed:
            continue
        scan = s
        if job_name == "implement" and s.get("id") == "billing":
            scan = {k: v for k, v in s.items() if k != "env"}
            scan["env"] = {k: v for k, v in (s.get("env") or {}).items() if k not in WANT_HAS}
        for name in (TEAM, PERSONAL):
            if name in str(scan):
                problems.append(f"{job_name}: step '{s.get('name')}' references {name}")

print("\n".join(problems))
PY
}

# mutate <kind> — writes broken copies to $T/wf.yml and $T/shim.yml.
mutate() {
  python3 - "$1" "$WF" "$SHIM" "$T/wf.yml" "$T/shim.yml" <<'PY'
import sys, yaml
kind, wf_in, shim_in, wf_out, shim_out = sys.argv[1:6]
wf, shim = yaml.safe_load(open(wf_in)), yaml.safe_load(open(shim_in))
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
if kind == "drop-wf-secret":
    secrets("agent-implement.yml", wf).pop("CLAUDE_CODE_OAUTH_TOKEN_TEAM", None)
elif kind == "drop-shim-secret":
    secrets("claude-implement.yml", shim).pop("CLAUDE_CODE_OAUTH_TOKEN_PERSONAL", None)
elif kind == "billing-gated-on-api-key":
    s = step("implement", "id 'billing'", lambda s: s.get("id") == "billing")
    s["if"] = "${{ !inputs.stub-claude && steps.api_key.outputs.has-api-key != 'true' }}"
elif kind == "billing-gets-value":
    s = step("implement", "id 'billing'", lambda s: s.get("id") == "billing")
    s.setdefault("env", {})["HAS_TEAM_TOKEN"] = "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}"
elif kind == "review-bare-token":
    s = step("ai_review_human_merge", "a run: of self-fix-loop.sh", lambda s: "self-fix-loop.sh" in str(s.get("run", "")))
    s["env"]["CLAUDE_CODE_OAUTH_TOKEN"] = "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}"
elif kind == "drop-job-output":
    job = (wf.get("jobs") or {}).get("implement")
    if job is None or "billing" not in (job.get("outputs") or {}):
        sys.exit("implement: no outputs.billing to mutate")
    job["outputs"].pop("billing")
elif kind == "leak-team-secret":
    s = step("implement_gate", "any step", lambda s: True)
    s.setdefault("env", {})["X"] = "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}"
else:
    sys.exit(f"unknown mutation {kind}")
yaml.safe_dump(wf, open(wf_out, "w"), sort_keys=False)
yaml.safe_dump(shim, open(shim_out, "w"), sort_keys=False)
PY
}

printf '\n── #824 billing label: shipped workflows are clean ──\n'
if ! out="$(check_workflows "$WF" "$SHIM" 2>"$T/err")"; then
  fail "agent-implement.yml + shim satisfy #824" "the checker itself failed: $(cat "$T/err")"
  out=''
elif [[ -n "$out" ]]; then
  fail "agent-implement.yml + shim satisfy #824" "$out"
else
  pass "agent-implement.yml + shim satisfy #824"
fi

printf '\n── #824 guard catches each broken copy ──\n'
# kind:expected-substring-in-the-problem-report
for spec in \
  "drop-wf-secret:agent-implement.yml: does not declare secret CLAUDE_CODE_OAUTH_TOKEN_TEAM" \
  "drop-shim-secret:claude-implement.yml: does not declare secret CLAUDE_CODE_OAUTH_TOKEN_PERSONAL" \
  "billing-gated-on-api-key:billing step: if must not gate on has-api-key" \
  "billing-gets-value:billing step: env.HAS_TEAM_TOKEN" \
  "review-bare-token:ai_review_human_merge: step 'Self-fix loop" \
  "drop-job-output:implement: outputs.billing" \
  "leak-team-secret:implement_gate: step"; do
  kind="${spec%%:*}"; want="${spec#*:}"
  if ! mutate "$kind" 2>"$T/err"; then
    fail "flags $kind" "the mutation could not be applied: $(cat "$T/err")"
    continue
  fi
  if ! got="$(check_workflows "$T/wf.yml" "$T/shim.yml" 2>"$T/err")"; then
    fail "flags $kind" "the checker failed on the mutated copy: $(cat "$T/err")"
    continue
  fi
  if [[ "$out" == *"$want"* ]]; then
    fail "flags $kind" "not a delta — the unmutated report already contains: $want"
  elif [[ "$got" == *"$want"* ]]; then
    pass "flags $kind"
  else
    fail "flags $kind" "want: $want"$'\n'"got: ${got:-<clean>}"
  fi
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if [[ "$FAIL" -gt 0 ]]; then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
