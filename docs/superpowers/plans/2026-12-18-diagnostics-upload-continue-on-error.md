# Diagnostics Upload continue-on-error Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A failed diagnostics artifact upload no longer fails job `implement`, so the review jobs still run (#404).

**Architecture:** Add `continue-on-error: true` to the two `actions/upload-artifact` steps in `.github/workflows/agent-implement.yml`, guarded by a new layer-1 structural test that parses the workflow with PyYAML.

**Tech Stack:** GitHub Actions YAML, bash, python3 + PyYAML (already used by `tests/run-billing-label-workflow-tests.sh`).

**Spec:** `docs/superpowers/specs/2026-12-18-diagnostics-upload-continue-on-error-design.md`

### Global Constraints

- Only the two diagnostics upload steps change: `Upload raw Claude output (diagnostics)` (`agent-implement.yml:985`) and `Upload raw OpenCode output (diagnostics)` (`agent-implement.yml:1095`). The issue's `:701` / `:~792` are stale.
- Keep `if:`, `uses:` (pinned SHA `ea165f8d65b6e75b540449e92b4886f43607fa02`), `if-no-files-found: ignore` and `retention-days: 7` unchanged.
- Test script prelude: `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`; must pass `shellcheck -x -e SC1091`; workflow must pass `actionlint`.
- Test file is named `tests/run-*-tests.sh` so `tests/run-all.sh` discovers it — no registration.

### Review Focus

- A future third `upload-artifact` step added without `continue-on-error` — the test asserts over **every** such step, not the two by name.
- The test passing vacuously because the step lookup finds nothing (e.g. a job/step rename) — the test asserts at least 2 upload steps are found.
- `continue-on-error: "true"` (string) or `false` — the test requires the YAML boolean `True`.
- The check itself silently broken — the test drives a mutated copy with the key removed and asserts the problem is reported.

---

### Task 1: Diagnostics uploads are continue-on-error

**Files:** `tests/run-diagnostics-upload-tests.sh`, `.github/workflows/agent-implement.yml`

- Create: `tests/run-diagnostics-upload-tests.sh`
- Modify: `.github/workflows/agent-implement.yml:985-999`, `.github/workflows/agent-implement.yml:1095-1107`

**Interfaces:**
- Consumes: nothing.
- Produces: `tests/run-diagnostics-upload-tests.sh` (exit 0 all pass, 1 any failure).

- [ ] **Step 1: Write the failing test**

Create `tests/run-diagnostics-upload-tests.sh`, modelled on `tests/run-billing-label-workflow-tests.sh` (same `pass`/`fail` helpers, `mktemp -d` + `trap` cleanup, summary + exit code). Core check, one problem per line on stdout:

```bash
# check_workflow <agent-implement.yml> — one problem per line.
check_workflow() {
  python3 - "$1" <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
uploads = []
for job_id, job in (doc.get("jobs") or {}).items():
    for step in job.get("steps") or []:
        if str(step.get("uses", "")).startswith("actions/upload-artifact@"):
            uploads.append((job_id, step.get("name", "<unnamed>"), step))
if len(uploads) < 2:
    print(f"expected >=2 upload-artifact steps, found {len(uploads)}")
for job_id, name, step in uploads:
    if step.get("continue-on-error") is not True:
        print(f"{job_id}: '{name}' lacks continue-on-error: true")
PY
}
```

Assertions:

1. `check_workflow "$WF"` prints nothing → `pass "every upload-artifact step is continue-on-error"`.
2. Mutation: copy `$WF` to `$T/mut.yml`, delete the `continue-on-error: true` line that belongs to the `Upload raw Claude output (diagnostics)` step (e.g. with a python3 YAML-preserving line edit keyed on the step name), and assert the output contains `'Upload raw Claude output (diagnostics)' lacks continue-on-error: true`.
3. Mutation: replace both `uses: actions/upload-artifact@` lines in a copy with a different action and assert the output contains `expected >=2 upload-artifact steps, found 0`.

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run-diagnostics-upload-tests.sh`
Expected: FAIL — assertion 1 reports both `Upload raw Claude output (diagnostics)` and `Upload raw OpenCode output (diagnostics)` lacking `continue-on-error: true` (assertion 2 may also fail since there is no line to delete yet).

- [ ] **Step 3: Add `continue-on-error: true` to both steps in `.github/workflows/agent-implement.yml`**

On each of the two upload steps, insert after the `if:` line and before `uses:`:

```yaml
        # Diagnostics only (#404): a full artifact quota must not fail the job
        # and skip the review jobs. The step still runs and shows its failure.
        continue-on-error: true
```

- [ ] **Step 4: Run tests and lint to verify they pass**

Run: `bash tests/run-diagnostics-upload-tests.sh && shellcheck -x -e SC1091 tests/run-diagnostics-upload-tests.sh && actionlint .github/workflows/agent-implement.yml && bash tests/run-all.sh`
Expected: all assertions `✓`, no shellcheck/actionlint output, `run-all.sh` exits 0.

- [ ] **Step 5: Commit**

```bash
git add tests/run-diagnostics-upload-tests.sh .github/workflows/agent-implement.yml
git commit -m "fix(implement): don't fail the job when the diagnostics upload fails

Closes #404"
```
