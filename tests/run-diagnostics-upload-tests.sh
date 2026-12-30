#!/usr/bin/env bash
#
# run-diagnostics-upload-tests.sh — structural guard for #404: a failed
# diagnostics artifact upload (e.g. a full Actions storage quota) must not fail
# job `implement`, while a real agent failure still turns the run red.
#
#   1. every actions/upload-artifact step in agent-implement.yml carries
#      `continue-on-error: true`, and at least two such steps exist;
#   2. those steps still attempt the upload also after a failed agent step
#      (`always()` in the `if:`);
#   3. nothing else got more tolerant: the three agent steps and the jobs
#      `implement` / `implement_gate` have no continue-on-error, and the gate
#      keeps its last step that exits 1 on `outcome == 'failed'`.
#
# Every assertion is also driven against a deliberately broken copy, asserting
# the *delta*: the problem line is absent from the unmutated report and present
# after the mutation. Same pattern as run-billing-label-workflow-tests.sh.
#
# Usage: tests/run-diagnostics-upload-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WF="$ROOT/.github/workflows/agent-implement.yml"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0; FAIL_NAMES=()
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }

# check_workflow <agent-implement.yml> — one problem per line.
check_workflow() {
  python3 - "$1" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1], encoding="utf-8")).get("jobs") or {}
problems = []

def tolerant(node):
    return node.get("continue-on-error", False) is not False

uploads = [(job_id, step) for job_id, job in jobs.items()
           for step in job.get("steps") or []
           if str(step.get("uses", "")).startswith("actions/upload-artifact@")]
if len(uploads) < 2:
    problems.append(f"expected >=2 upload-artifact steps, found {len(uploads)}")
for job_id, step in uploads:
    name = step.get("name", "<unnamed>")
    if step.get("continue-on-error") is not True:
        problems.append(f"{job_id}: '{name}' lacks continue-on-error: true")
    if "always()" not in str(step.get("if", "")):
        problems.append(f"{job_id}: '{name}' does not run under always()")

for job_id in ("implement", "implement_gate"):
    if job_id not in jobs:
        problems.append(f"no job {job_id}")
    elif tolerant(jobs[job_id]):
        problems.append(f"{job_id}: job-level continue-on-error hides a failed run")

agent_steps = {s.get("name"): s for s in (jobs.get("implement") or {}).get("steps") or []}
for name in ("Run Claude Code", "Run Claude Agent SDK", "Run OpenCode"):
    if name not in agent_steps:
        problems.append(f"implement: no step '{name}'")
    elif tolerant(agent_steps[name]):
        problems.append(f"implement: '{name}' has continue-on-error")

FAIL_STEP = "Fail the job when the agent run failed"
gate_steps = (jobs.get("implement_gate") or {}).get("steps") or []
red = next((s for s in gate_steps if s.get("name") == FAIL_STEP), None)
if red is None:
    problems.append(f"implement_gate: no step '{FAIL_STEP}'")
else:
    cond = str(red.get("if", ""))
    if tolerant(red):
        problems.append(f"implement_gate: '{FAIL_STEP}' has continue-on-error")
    if "always()" not in cond or "steps.outputs.outputs.outcome == 'failed'" not in cond:
        problems.append(f"implement_gate: '{FAIL_STEP}' lost its failed-outcome condition")
    if not str(red.get("run", "")).rstrip().endswith("exit 1"):
        problems.append(f"implement_gate: '{FAIL_STEP}' does not end in exit 1")

print("\n".join(problems))
PY
}

# mutate <kind> — writes a broken copy to $T/mut.yml; fails if there is
# nothing to break.
mutate() {
  python3 - "$1" "$WF" "$T/mut.yml" <<'PY'
import sys, yaml
kind, src, dst = sys.argv[1:4]
doc = yaml.safe_load(open(src, encoding="utf-8"))
jobs = doc["jobs"]
def step(job, name):
    for s in jobs[job]["steps"]:
        if s.get("name") == name:
            return s
    sys.exit(f"{job}: no step '{name}' to mutate")
CLAUDE_UP = "Upload raw Claude output (diagnostics)"
OPENCODE_UP = "Upload raw OpenCode output (diagnostics)"
RED = "Fail the job when the agent run failed"
if kind == "claude-upload-fatal":
    if step("implement", CLAUDE_UP).pop("continue-on-error", None) is None:
        sys.exit("no continue-on-error to remove")
elif kind == "opencode-upload-string":
    step("implement", OPENCODE_UP)["continue-on-error"] = "true"
elif kind == "uploads-gone":
    for name in (CLAUDE_UP, OPENCODE_UP):
        step("implement", name)["uses"] = "actions/other@0"
elif kind == "upload-not-always":
    s = step("implement", CLAUDE_UP)
    s["if"] = s["if"].replace("always() && ", "")
elif kind == "agent-tolerant":
    step("implement", "Run Claude Code")["continue-on-error"] = True
elif kind == "job-tolerant":
    jobs["implement"]["continue-on-error"] = True
elif kind == "gate-tolerant":
    step("implement_gate", RED)["continue-on-error"] = True
elif kind == "gate-no-exit":
    s = step("implement_gate", RED)
    s["run"] = s["run"].replace("exit 1", "exit 0")
else:
    sys.exit(f"unknown mutation {kind}")
yaml.safe_dump(doc, open(dst, "w", encoding="utf-8"), sort_keys=False)
PY
}

printf '\n── #404 diagnostics uploads: shipped workflow is clean ──\n'
if ! out="$(check_workflow "$WF" 2>"$T/err")"; then
  fail "agent-implement.yml satisfies #404" "the checker itself failed: $(cat "$T/err")"
  out=''
elif [[ -n "$out" ]]; then
  fail "agent-implement.yml satisfies #404" "$out"
else
  pass "agent-implement.yml satisfies #404"
fi

printf '\n── #404 guard catches each broken copy ──\n'
# kind:expected-substring-in-the-problem-report
for spec in \
  "claude-upload-fatal:'Upload raw Claude output (diagnostics)' lacks continue-on-error: true" \
  "opencode-upload-string:'Upload raw OpenCode output (diagnostics)' lacks continue-on-error: true" \
  "uploads-gone:expected >=2 upload-artifact steps, found 0" \
  "upload-not-always:'Upload raw Claude output (diagnostics)' does not run under always()" \
  "agent-tolerant:implement: 'Run Claude Code' has continue-on-error" \
  "job-tolerant:implement: job-level continue-on-error" \
  "gate-tolerant:'Fail the job when the agent run failed' has continue-on-error" \
  "gate-no-exit:'Fail the job when the agent run failed' does not end in exit 1"; do
  kind="${spec%%:*}"; want="${spec#*:}"
  if ! mutate "$kind" 2>"$T/err"; then
    fail "flags $kind" "the mutation could not be applied: $(cat "$T/err")"
    continue
  fi
  if ! got="$(check_workflow "$T/mut.yml" 2>"$T/err")"; then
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
