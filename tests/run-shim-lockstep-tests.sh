#!/usr/bin/env bash
#
# run-shim-lockstep-tests.sh — structural guard for #379: the deprecated
# `claude-implement.yml` shim keeps the same `workflow_call` interface as
# `agent-implement.yml`, which it forwards to.
#
# The shim promises to forward "every input and secret verbatim". It
# had drifted ten inputs and two secrets behind the callee, and GitHub Actions
# *hard-fails* a `workflow_call` job that passes an input the callee does not
# declare — so a consumer following current docs (`ai-review-ai-merge: true`)
# broke every run in their repo, with an error pointing at their own file.
#
# Asserted here:
#   1. the two input sets are identical, name for name;
#   2. each shared input has the same `type` and `required`;
#   3. each shared input has the callee's `default` — except the three FROZEN
#      ones below, which must keep the shim's own value;
#   4. every shim input is forwarded verbatim as `${{ inputs.<name> }}` in
#      `jobs.forward.with`, and nothing undeclared is forwarded;
#   5. the two secret name sets are identical (a caller can only pass a secret
#      the shim declares, even though the shim forwards `secrets: inherit`);
#   6. each shared secret has the same `required` — a shim secret marked
#      required that the callee treats as optional hard-fails every consumer
#      run at startup, the same failure class as a drifted input.
#
# Outputs are deliberately out of scope: the shim's output *keys* are v1-spelled
# aliases on purpose, it re-exports a subset, and a missing output resolves to
# an empty string rather than hard-failing a run.
#
# Every `problems.append` branch in `check()` is driven against a deliberately
# broken copy by the mutation list below: a guard that no longer looks at
# anything must fail here, not pass silently. Each mutation asserts the
# *delta* — the problem line is absent from the unmutated report and present
# after the mutation. `check()`'s two structural `sys.exit` paths (no
# `on.workflow_call`, no `jobs.forward`) have no mutation: they mean a workflow
# was restructured wholesale, and they surface as a checker failure, which the
# harness below reports as a failed assertion either way.
#
# Usage: tests/run-shim-lockstep-tests.sh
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

# check <agent-implement.yml> <claude-implement.yml> — one problem per line.
check() {
  python3 - "$1" "$2" <<'PY'
import sys, yaml

# Frozen on purpose (#379). The shim always passes these three, so its own
# defaults are what shim callers run on today, and must equal these exactly.
# `agent`/`default-model`: aligning them would move existing callers onto a
# different agent/model — `agent: opencode` silently re-routes them to
# OpenRouter billing. `max-turns`: 30 is the worse value (the callee raised its
# floor to 50 after game-tschau-sepp#9 lost a run at 30) and is frozen only so a
# shim caller's run size doesn't change under them — see claude-implement.yml.
FROZEN = {"agent": "claude", "default-model": "claude-sonnet-5", "max-turns": 30}

def workflow_call(label, doc):
    on = doc.get("on", doc.get(True)) or {}   # PyYAML reads the key `on` as True
    call = on.get("workflow_call") or {}
    if not call:
        sys.exit(f"{label}: no on.workflow_call block")
    return call

wf, shim = (yaml.safe_load(open(p)) for p in sys.argv[1:3])
w = workflow_call("agent-implement.yml", wf)
s = workflow_call("claude-implement.yml", shim)
problems = []

wi, si = w.get("inputs") or {}, s.get("inputs") or {}
for name in sorted(set(wi) - set(si)):
    problems.append(f"claude-implement.yml: missing input '{name}'")
for name in sorted(set(si) - set(wi)):
    problems.append(f"claude-implement.yml: input '{name}' not in agent-implement.yml")
for name in sorted(set(wi) & set(si)):
    if wi[name].get("type") != si[name].get("type"):
        problems.append(f"claude-implement.yml: input '{name}' type differs: "
                        f"{si[name].get('type')!r} vs agent-implement.yml's {wi[name].get('type')!r}")
    # An omitted `required:` means `required: false` in GitHub Actions, as for secrets below.
    if bool(si[name].get("required")) != bool(wi[name].get("required")):
        problems.append(f"claude-implement.yml: input '{name}' required differs: "
                        f"{bool(si[name].get('required'))!r} vs "
                        f"agent-implement.yml's {bool(wi[name].get('required'))!r}")
    want = FROZEN.get(name, wi[name].get("default"))
    if si[name].get("default") != want:
        problems.append(f"claude-implement.yml: input '{name}' default is "
                        f"{si[name].get('default')!r}, want {want!r}")

forward = (shim.get("jobs") or {}).get("forward")
if forward is None:
    sys.exit("claude-implement.yml: no jobs.forward to inspect")
fwd = forward.get("with") or {}
for name in sorted(si):
    if str(fwd.get(name, "")).strip() != "${{ inputs.%s }}" % name:
        problems.append(f"claude-implement.yml: input '{name}' not forwarded verbatim")
for name in sorted(set(fwd) - set(si)):
    problems.append(f"claude-implement.yml: forwards undeclared input '{name}'")

ws, ss = w.get("secrets") or {}, s.get("secrets") or {}
for name in sorted(set(ws) - set(ss)):
    problems.append(f"claude-implement.yml: missing secret '{name}'")
for name in sorted(set(ss) - set(ws)):
    problems.append(f"claude-implement.yml: secret '{name}' not in agent-implement.yml")
for name in sorted(set(ws) & set(ss)):
    # Omitted `required:` means optional in GitHub Actions, so normalise before
    # comparing — an explicit `required: false` and no key at all are the same.
    if bool(ss[name].get("required")) != bool(ws[name].get("required")):
        problems.append(f"claude-implement.yml: secret '{name}' required differs: "
                        f"{bool(ss[name].get('required'))!r} vs "
                        f"agent-implement.yml's {bool(ws[name].get('required'))!r}")

print("\n".join(problems))
PY
}

# mutate <kind> — writes broken copies to $T/wf.yml and $T/shim.yml.
mutate() {
  python3 - "$1" "$WF" "$SHIM" "$T/wf.yml" "$T/shim.yml" <<'PY'
import sys, yaml
kind, wf_in, shim_in, wf_out, shim_out = sys.argv[1:6]
wf, shim = yaml.safe_load(open(wf_in)), yaml.safe_load(open(shim_in))

# A missing anchor means a workflow was restructured, which is a finding, not a
# crash: exit with a readable message so the caller reports one failed assertion
# instead of dying mid-loop on a traceback with no summary.
def block(label, doc, key):
    on = doc.get("on", doc.get(True)) or {}   # PyYAML reads the key `on` as True
    found = (on.get("workflow_call") or {}).get(key)
    if found is None:
        sys.exit(f"{label}: no on.workflow_call.{key} block to mutate")
    return found

def entry(label, doc, key, name):
    found = block(label, doc, key).get(name)
    if found is None:
        sys.exit(f"{label}: no {key[:-1]} '{name}' to mutate")
    return found

def drop(label, mapping, what, name):
    if name not in mapping:
        sys.exit(f"{label}: no {what} '{name}' to drop")
    mapping.pop(name)

def forward_with():
    found = ((shim.get("jobs") or {}).get("forward") or {}).get("with")
    if found is None:
        sys.exit("claude-implement.yml: no jobs.forward.with block to mutate")
    return found

if kind == "drop-shim-input":
    drop("claude-implement.yml", block("claude-implement.yml", shim, "inputs"), "input", "self-fix")
elif kind == "add-callee-input":
    block("agent-implement.yml", wf, "inputs")["new-knob"] = {"type": "string", "default": ""}
elif kind == "add-shim-input":
    # Declared *and* forwarded, so only the shim-only branch fires.
    block("claude-implement.yml", shim, "inputs")["shim-only-knob"] = {"type": "string", "default": ""}
    forward_with()["shim-only-knob"] = "${{ inputs.shim-only-knob }}"
elif kind == "drop-forward":
    drop("claude-implement.yml", forward_with(), "forwarded input", "review-model")
elif kind == "add-forward":
    forward_with()["ghost-knob"] = "${{ inputs.ghost-knob }}"
elif kind == "change-type":
    entry("claude-implement.yml", shim, "inputs", "max-attempts")["type"] = "string"
elif kind == "change-required":
    entry("claude-implement.yml", shim, "inputs", "issue-number")["required"] = False
elif kind == "change-default":
    entry("claude-implement.yml", shim, "inputs", "escalate-on-retry")["default"] = False
elif kind == "align-frozen-default":
    entry("claude-implement.yml", shim, "inputs", "agent")["default"] = "opencode"
elif kind == "drop-shim-secret":
    drop("claude-implement.yml", block("claude-implement.yml", shim, "secrets"), "secret", "NTFY_URL")
elif kind == "add-shim-secret":
    block("claude-implement.yml", shim, "secrets")["SHIM_ONLY_SECRET"] = {"required": False}
elif kind == "explicit-required-false":
    # A semantic no-op: an omitted `required:` already means false.
    entry("claude-implement.yml", shim, "inputs", "review-model")["required"] = False
elif kind == "change-secret-required":
    entry("claude-implement.yml", shim, "secrets", "OPENROUTER_API_KEY")["required"] = True
else:
    sys.exit(f"unknown mutation {kind}")

yaml.safe_dump(wf, open(wf_out, "w"), sort_keys=False)
yaml.safe_dump(shim, open(shim_out, "w"), sort_keys=False)
PY
}

summary() {
  printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
  if [[ "$FAIL" -gt 0 ]]; then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
}

printf '\n── #379 the shipped shim is in lockstep with agent-implement.yml ──\n'
if ! out="$(check "$WF" "$SHIM" 2>"$T/err")"; then
  fail "claude-implement.yml matches agent-implement.yml" "the checker itself failed: $(cat "$T/err")"
  # Stop: without a clean report the delta guards below would compare each
  # mutation against an empty baseline and pass vacuously, so a broken checker
  # would read as "mutations look detected" instead of as one hard failure.
  summary
elif [[ -n "$out" ]]; then
  fail "claude-implement.yml matches agent-implement.yml" "$out"
else
  pass "claude-implement.yml matches agent-implement.yml"
fi

printf '\n── #379 guard catches each broken copy ──\n'
# kind:expected-substring-in-the-problem-report
for spec in \
  "drop-shim-input:missing input 'self-fix'" \
  "add-callee-input:missing input 'new-knob'" \
  "add-shim-input:input 'shim-only-knob' not in agent-implement.yml" \
  "drop-forward:input 'review-model' not forwarded verbatim" \
  "add-forward:forwards undeclared input 'ghost-knob'" \
  "change-type:input 'max-attempts' type differs" \
  "change-required:input 'issue-number' required differs" \
  "change-default:input 'escalate-on-retry' default is" \
  "align-frozen-default:input 'agent' default is 'opencode', want 'claude'" \
  "drop-shim-secret:missing secret 'NTFY_URL'" \
  "add-shim-secret:secret 'SHIM_ONLY_SECRET' not in agent-implement.yml" \
  "change-secret-required:secret 'OPENROUTER_API_KEY' required differs"; do
  kind="${spec%%:*}"; want="${spec#*:}"
  if ! mutate "$kind" 2>"$T/err"; then
    fail "flags $kind" "the mutation could not be applied: $(cat "$T/err")"
    continue
  fi
  if ! got="$(check "$T/wf.yml" "$T/shim.yml" 2>"$T/err")"; then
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

printf '\n── #379 guard ignores a semantic no-op ──\n'
if ! mutate explicit-required-false 2>"$T/err"; then
  fail "ignores explicit required: false" "the mutation could not be applied: $(cat "$T/err")"
elif ! got="$(check "$T/wf.yml" "$T/shim.yml" 2>"$T/err")"; then
  fail "ignores explicit required: false" "the checker failed on the mutated copy: $(cat "$T/err")"
elif [[ "$got" == "$out" ]]; then
  pass "ignores explicit required: false"
else
  fail "ignores explicit required: false" "the report changed: ${got:-<clean>}"
fi

summary
