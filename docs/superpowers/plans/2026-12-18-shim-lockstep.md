# claude-implement shim lockstep (#379) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A consumer calling the deprecated `claude-implement.yml` shim can set every input and pass every secret `agent-implement.yml` accepts, and a Layer-1 test fails the moment the two diverge again.

**Architecture:** Additive edit to the shim's `workflow_call` block and `jobs.forward.with`, guarded by a new PyYAML structural test `tests/run-shim-lockstep-tests.sh` (auto-discovered by `tests/run-all.sh`) that self-checks through mutations. Then the consumer migration note in `docs/CONSUMER-SETUP.md` is corrected.

**Tech Stack:** Bash 5, Python 3 + PyYAML (already used by `tests/run-api-key-billing-tests.sh`), GitHub Actions YAML, `actionlint`, `shellcheck`.

**Spec:** `docs/superpowers/specs/2026-12-18-shim-lockstep-design.md`

**Global Constraints:**

- Every input added to the shim carries **exactly** `agent-implement.yml`'s `type` and `default` — never a different default (that would change behaviour for existing shim callers, who get the callee default today).
- Do **not** change the shim defaults of `agent` (`claude`), `default-model` (`claude-sonnet-5`), `max-turns` (`30`). They are frozen on purpose: aligning `agent` moves shim callers onto opencode/OpenRouter billing.
- Do not add any job, step, or `permissions:` block to the shim. It stays a pure `uses:` pass-through.
- Do not touch outputs, and do not touch `agent-implement.yml`.
- Do not remove the shim; it is removed at v3.
- Test script prelude: `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`; temp files via `mktemp -d` + `trap … EXIT`; no network.

**Review Focus:**

- A future input added to `agent-implement.yml` only → the test must fail naming it (Task 1 mutation `add-callee-input`).
- A shim input declared but never forwarded → silently uses the callee default; must fail (mutation `drop-forward`).
- Someone "fixes" a frozen default to match the callee → must fail (mutation `align-frozen-default`), because it silently re-routes billing.
- A callee secret added without the shim declaring it → a caller passing it explicitly hard-fails; must fail (mutation `drop-shim-secret`).
- The checker crashing (e.g. YAML shape change) must report as a failure, not as a clean pass (clean-run branch checks the checker's exit status).

---

### Task 1: Drift test, then restore the shim to lockstep

**Files:**
- Create: `tests/run-shim-lockstep-tests.sh`
- Modify: `.github/workflows/claude-implement.yml`

**Interfaces:**
- Produces: `tests/run-shim-lockstep-tests.sh` — exit 0 all pass, 1 any failure. Inside it, `check <callee.yml> <shim.yml>` prints one problem per line (empty = clean), and `mutate <kind>` writes broken copies to `$T/wf.yml` and `$T/shim.yml`.

- [ ] **Step 1: Write the failing test**

Mirror the harness of `tests/run-api-key-billing-tests.sh` (header comment, `pass`/`fail` counters, clean run, mutation-delta loop, summary + exit code). The checker and the expected problem strings are the contract:

```bash
WF="$ROOT/.github/workflows/agent-implement.yml"
SHIM="$ROOT/.github/workflows/claude-implement.yml"

# check <agent-implement.yml> <claude-implement.yml> — one problem per line.
check() {
  python3 - "$1" "$2" <<'PY'
import sys, yaml
wf, shim = (yaml.safe_load(open(p)) for p in sys.argv[1:3])
# PyYAML reads the bare `on:` key as the boolean True.
w, s = wf[True]["workflow_call"], shim[True]["workflow_call"]
# Frozen on purpose (#379): aligning these would move existing shim callers
# onto a different agent/model. Must equal these values exactly.
FROZEN = {"agent": "claude", "default-model": "claude-sonnet-5", "max-turns": 30}
problems = []
wi, si = w.get("inputs") or {}, s.get("inputs") or {}
for name in sorted(set(wi) - set(si)):
    problems.append(f"claude-implement.yml: missing input '{name}'")
for name in sorted(set(si) - set(wi)):
    problems.append(f"claude-implement.yml: input '{name}' not in agent-implement.yml")
for name in sorted(set(wi) & set(si)):
    for key in ("type", "required"):
        if wi[name].get(key) != si[name].get(key):
            problems.append(f"claude-implement.yml: input '{name}' {key} differs")
    want = FROZEN.get(name, wi[name].get("default"))
    if si[name].get("default") != want:
        problems.append(f"claude-implement.yml: input '{name}' default is "
                        f"{si[name].get('default')!r}, want {want!r}")
fwd = shim["jobs"]["forward"].get("with") or {}
for name in sorted(si):
    if str(fwd.get(name, "")).strip() != "${{ inputs.%s }}" % name:
        problems.append(f"claude-implement.yml: input '{name}' not forwarded verbatim")
for name in sorted(set(fwd) - set(si)):
    problems.append(f"claude-implement.yml: forwards undeclared input '{name}'")
ws, ss = set(w.get("secrets") or {}), set(s.get("secrets") or {})
for name in sorted(ws - ss):
    problems.append(f"claude-implement.yml: missing secret '{name}'")
for name in sorted(ss - ws):
    problems.append(f"claude-implement.yml: secret '{name}' not in agent-implement.yml")
print("\n".join(problems))
PY
}
```

`mutate <kind>` copies both files into `$T`, applies one edit with PyYAML (`yaml.safe_dump(..., sort_keys=False)`), and the loop asserts each expected string is **absent** from the clean report and **present** in the mutated one:

| kind | edit | expected substring |
|---|---|---|
| `drop-shim-input` | delete shim input `self-fix` | `missing input 'self-fix'` |
| `add-callee-input` | add callee input `new-knob` (`type: string`, `default: ''`) | `missing input 'new-knob'` |
| `drop-forward` | delete `jobs.forward.with['review-model']` | `input 'review-model' not forwarded verbatim` |
| `change-type` | set shim `max-attempts.type` to `string` | `input 'max-attempts' type differs` |
| `change-default` | set shim `escalate-on-retry.default` to `False` | `input 'escalate-on-retry' default is` |
| `align-frozen-default` | set shim `agent.default` to `opencode` | `input 'agent' default is 'opencode', want 'claude'` |
| `drop-shim-secret` | delete shim secret `NTFY_URL` | `missing secret 'NTFY_URL'` |

The clean run must fail (not pass) when `check` itself exits non-zero, as in `run-api-key-billing-tests.sh`.

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-shim-lockstep-tests.sh`
Expected: the clean-run assertion FAILs listing the 10 missing inputs (`ai-review-ai-merge`, `ai-review-human-merge`, `claude-timeout-minutes`, `escalate-model`, `escalate-on-retry`, `max-attempts`, `review-model`, `self-fix`, `self-fix-max-iterations`, `stub-self-fix-verdict-sequence`) and secrets `NTFY_TOKEN`, `NTFY_URL`. Mutations whose string the clean report already carries (`drop-shim-input`, `drop-shim-secret`) FAIL as "not a delta". Exit 1.

- [ ] **Step 3: Restore lockstep in `.github/workflows/claude-implement.yml`**

- Add the 10 inputs, each with `type`/`default` copied from `agent-implement.yml`, in the order they appear there. Current callee values: `review-model` string `claude-opus-5`; `claude-timeout-minutes` number `10`; `escalate-on-retry` boolean `true`; `escalate-model` string `claude-sonnet-5`; `max-attempts` number `2`; `ai-review-ai-merge` boolean `false`; `ai-review-human-merge` boolean `false`; `self-fix` boolean `false`; `self-fix-max-iterations` number `2`; `stub-self-fix-verdict-sequence` string `''`. Re-read the callee before copying in case they moved.
- Forward each in `jobs.forward.with` as `<name>: ${{ inputs.<name> }}`.
- Declare secrets `NTFY_TOKEN` and `NTFY_URL` with `required: false`.
- Add a one-line comment on each of `agent`, `default-model`, `max-turns`: frozen shim default, intentionally differs from `agent-implement.yml`, see `FROZEN` in `tests/run-shim-lockstep-tests.sh`.
- Header (lines 14-16): replace "(identical interface)" with "identical interface except three frozen defaults: `agent`, `default-model`, `max-turns`"; replace "removed at the next major (v2)" with "removed at v3"; say lockstep is enforced by `tests/run-shim-lockstep-tests.sh`.

- [ ] **Step 4: Run the test, lint, and the full suite**

Run: `bash tests/run-shim-lockstep-tests.sh` — Expected: all ✓, exit 0.
Run: `actionlint .github/workflows/claude-implement.yml` — Expected: no output.
Run: `shellcheck -x -e SC1091 tests/run-shim-lockstep-tests.sh` — Expected: no output.
Run: `bash tests/run-all.sh` — Expected: exit 0 (in particular `run-agent-isolation-tests.sh`, `run-api-key-billing-tests.sh`, `run-billing-label-workflow-tests.sh`, `run-plan-workflows-tests.sh`, which also read the shim, stay green).

- [ ] **Step 5: Commit**

```bash
git add tests/run-shim-lockstep-tests.sh .github/workflows/claude-implement.yml
git commit -m "fix(workflows): restore claude-implement shim lockstep with agent-implement (#379)"
```

### Task 2: Correct the consumer migration note

**Files:**
- Modify: `docs/CONSUMER-SETUP.md`

**Interfaces:**
- Consumes: the frozen defaults and v3 removal from Task 1.

- [ ] **Step 1: Rewrite the "Migrating from `claude-implement.yml`?" note (`docs/CONSUMER-SETUP.md:205-209`)**

It must state:
- Consumers belong on `uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2`. The shim is kept through v2 (same inputs and secrets, enforced by `tests/run-shim-lockstep-tests.sh`) and removed at **v3** — replace the stale "removed at `v2`".
- Migrating is the `uses:` path change, **plus**: the shim's defaults for `agent` (`claude`), `default-model` (`claude-sonnet-5`) and `max-turns` (`30`) differ from `agent-implement.yml`'s; a consumer who relied on them sets them explicitly in `with:`, otherwise the switch moves the run to `opencode` and the OpenRouter model.
- A shim pinned at `@v1` resolves `agent-implement.yml` at v1 and never sees inputs added later (e.g. `ai-review-ai-merge`); such consumers must migrate rather than add the input.

Leave the following "Also rename your trigger stub" paragraph untouched.

- [ ] **Step 2: Verify**

Run: `grep -n 'removed at `v2`\|removed at v2' docs/CONSUMER-SETUP.md .github/workflows/claude-implement.yml`
Expected: no output.
Run: `grep -n 'run-shim-lockstep-tests.sh' docs/CONSUMER-SETUP.md`
Expected: one match.

- [ ] **Step 3: Commit**

```bash
git add docs/CONSUMER-SETUP.md
git commit -m "docs(consumer-setup): say which implement path to use and how to migrate off the shim (#379)"
```
