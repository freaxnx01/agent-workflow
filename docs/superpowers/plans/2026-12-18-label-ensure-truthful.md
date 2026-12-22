# ensure-issue-labels truthful failures (#383) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `ensure-issue-labels.sh` reports `created:` / `present:` / `failed:` accurately. Under `ENSURE_LABELS_STRICT=1` it exits 64 when any label is missing, and the `/autopilot` lane's pre-dispatch guard sets that flag, so a genuine per-label failure skips the repo before a paid enrich session.

**Architecture:**

- `create()` no longer guesses why a create failed. It records the failure and moves on to the next label.
- After the last create, one `forge_label_names` read (a new verb in `scripts/lib/forge.sh`) sorts each failed name into present or failed. If the read itself fails, the names count as failed (fail closed).
- Strict exit is opt-in, so the in-pipeline step and onboarding keep exiting 0. No workflow file is edited.

**Tech Stack:** Bash 5, `gh` CLI, the Layer-1 `tests/mocks/gh` seams (`GH_MOCK_FAIL_MAP` with stderr, `GH_MOCK_STDOUT_MAP`), `shellcheck`.

**Spec:** `docs/superpowers/specs/2026-12-18-label-ensure-truthful-design.md`

**Global Constraints:**

- Do not edit `.github/workflows/*.yml`. The default (non-strict) exit stays 0.
- Do not change `forge_label_ensure`. `pipeline-pause.sh:197` and `check-attempt-cap.sh:188` depend on its current contract.
- Do not match `gh` error text to decide presence. Presence comes from `forge_label_names` only.
- `gh label list` must pass `--limit 1000`. The default of 30 would make later labels read as missing.
- The exit code for "a label is missing" is `64`. Exit `2` (REPO unset) is unchanged.
- Every label in the registry is still attempted after a failure. `create()` must return 0.
- Script prelude stays `set -euo pipefail` + `IFS=$'\n\t'`. All expansions quoted. No network in tests.

**Review Focus:**

- A failed `label list` read must yield `failed:` and strict exit 64, never `present:` (the #377 pattern).
- The autopilot test must use the **real** script with an injected per-label failure, not the stubbed `ensure_repo_labels` from test 3.
- `create()` must keep `set -e` from killing the script at the first failing label.

---

### Task 1: `forge_label_names` read verb

**Files:** `scripts/lib/forge.sh`, `tests/run-forge-adapter-tests.sh`

**Interfaces:**
- Produces: `forge_label_names` takes no args and needs `REPO`. It prints one label name per line and returns 0. On an unimplemented forge it returns 2 with the message `forge.sh: no label adapter for this forge yet (#253)`. On azdo it returns 0 with empty output.

- [ ] **Step 1: Write the failing tests.** In `tests/run-forge-adapter-tests.sh`, directly after the existing `assert_eq "label ensure" …` line (around line 275), add:

```bash
assert_eq "label names reads every label, not gh's default 30" \
  "label list --repo o/r --limit 1000 --json name --jq .[].name" \
  "$(run_write forge_label_names)"
```

After the existing `label ensure on an unimplemented forge returns 2` line (around line 303), add:

```bash
assert_eq "label names on an unimplemented forge returns 2" "2" "$(azdo_rc forge_label_names)"
```

- [ ] **Step 2: Run and confirm failure.** Run: `bash tests/run-forge-adapter-tests.sh`. Expected: both new assertions FAIL (`forge_label_names: command not found`).

- [ ] **Step 3: Implement.** In `scripts/lib/forge.sh`, directly after `forge_label_ensure()` closes (around line 294), add:

```bash
# forge_label_names
#
# Every label name defined on $REPO, one per line. ensure-issue-labels.sh uses
# it to tell "create failed because the label exists" from a real failure,
# without parsing gh's error text (#383). --limit matters: gh label list stops
# at 30 by default, and every label after that would read as missing.
forge_label_names() {
  : "${REPO:?REPO must be set}"
  case "$(detect_forge | awk '{print $1}')" in
    github) gh label list --repo "$REPO" --limit 1000 --json name --jq '.[].name' ;;
    azdo)
      # forge_label_ensure is a no-op that succeeds on azdo, so nothing ever
      # asks this question there. Empty and successful, not an error.
      return 0
      ;;
    *) printf 'forge.sh: no label adapter for this forge yet (#253)\n' >&2; return 2 ;;
  esac
}
```

- [ ] **Step 4: Verify.** Run: `bash tests/run-forge-adapter-tests.sh && shellcheck -x -e SC1091 scripts/lib/forge.sh`. Expected: all pass, no shellcheck findings.

- [ ] **Step 5: Commit.**

```bash
git add scripts/lib/forge.sh tests/run-forge-adapter-tests.sh
git commit -m "feat(forge): add forge_label_names read verb (#383)"
```

### Task 2: `ensure-issue-labels.sh` reports failures and has a strict exit

**Files:** `scripts/ensure-issue-labels.sh`, `tests/run-script-tests.sh`, `tests/fixtures/label-names-two.txt`

**Interfaces:**
- Consumes: `forge_label_names` from Task 1.
- Produces: the stdout vocabulary below. Lines for creates appear in registry order. The `present:` / `failed:` lines come after them.
  - `created: <name>`
  - `present: <name>`
  - `failed: <name>: <reason>`
- Produces: `ENSURE_LABELS_STRICT=1` makes the script exit 64 when any label is `failed:`. Unset, it exits 0. REPO unset still exits 2.

- [ ] **Step 1: Write the fixture.** Create `tests/fixtures/label-names-two.txt` with exactly two lines:

```text
ai-implement
needs-human
```

- [ ] **Step 2: Write the failing tests.** In `tests/run-script-tests.sh`, directly after the line `assert_equals "$ec" "2" "missing REPO → exit 2"` that closes the `ensure-issue-labels — issues label-create calls under gh mock` section (around line 4105), add:

```bash
section "ensure-issue-labels — truthful failure reporting (#383)"

EIL_DIR="$(mktemp -d)"
EIL_LOG="$EIL_DIR/gh.log"
EIL_FAIL="$EIL_DIR/fail.map"
EIL_OUT="$EIL_DIR/out.map"

# Runs the script under the gh mock; prints stdout, then "EC=<code>".
run_eil() {
  : > "$EIL_LOG"
  local ec=0 out
  out="$(env PATH="$MOCKS:$PATH" GH_MOCK_LOG="$EIL_LOG" REPO=owner/repo "$@" \
    bash "$ROOT/scripts/ensure-issue-labels.sh" 2>/dev/null)" || ec=$?
  printf '%s\nEC=%s\n' "$out" "$ec"
}

# 1. every create succeeds → created:, no list read, strict exit 0
out="$(run_eil ENSURE_LABELS_STRICT=1)"
assert_contains "$out" 'created: ai-implement' "all creates succeed → created:"
assert_contains "$out" 'EC=0' "all creates succeed → strict exit 0"
assert_not_contains "$(cat "$EIL_LOG")" 'label list' "no failed create → no label list read"

# 2. creates fail with "already exists" and the list shows them → present:, exit 0
printf 'label create ai-implement\tlabel with name "ai-implement" already exists; use `--force` to update its color and description\n' > "$EIL_FAIL"
printf 'label create needs-human\tlabel with name "needs-human" already exists; use `--force` to update its color and description\n' >> "$EIL_FAIL"
printf 'label list\t%s\n' "$FIXTURES/label-names-two.txt" > "$EIL_OUT"
out="$(run_eil ENSURE_LABELS_STRICT=1 GH_MOCK_FAIL_MAP="$EIL_FAIL" GH_MOCK_STDOUT_MAP="$EIL_OUT")"
assert_contains "$out" 'present: ai-implement' "existing label → present:"
assert_contains "$out" 'present: needs-human' "existing label → present: (second)"
assert_not_contains "$out" 'failed:' "existing labels → no failed: line"
assert_contains "$out" 'EC=0' "existing labels → strict exit 0"

# 3. a 403 on one label that is not listed → failed:, later labels still attempted
printf 'label create enrichment-ongoing\tHTTP 403: Resource not accessible by integration\n' > "$EIL_FAIL"
out="$(run_eil GH_MOCK_FAIL_MAP="$EIL_FAIL" GH_MOCK_STDOUT_MAP="$EIL_OUT")"
assert_contains "$out" 'failed: enrichment-ongoing: HTTP 403: Resource not accessible by integration' "403 → failed: with reason"
assert_not_contains "$out" 'present: enrichment-ongoing' "403 → never reported present:"
assert_contains "$out" 'EC=0' "403 without strict → exit 0 (pipeline default)"
assert_contains "$(cat "$EIL_LOG")" 'label create size:l' "labels after a failure are still attempted"
out="$(run_eil ENSURE_LABELS_STRICT=1 GH_MOCK_FAIL_MAP="$EIL_FAIL" GH_MOCK_STDOUT_MAP="$EIL_OUT")"
assert_contains "$out" 'EC=64' "403 with strict → exit 64"

# 4. the label list read itself fails → fail closed
printf 'label create ai-implement\tlabel with name "ai-implement" already exists\nlabel list\tHTTP 502: Bad Gateway\n' > "$EIL_FAIL"
out="$(run_eil ENSURE_LABELS_STRICT=1 GH_MOCK_FAIL_MAP="$EIL_FAIL")"
assert_contains "$out" 'failed: ai-implement:' "unreadable label list → failed:, never present:"
assert_contains "$out" '(label list unreadable)' "unreadable label list → says so"
assert_contains "$out" 'EC=64' "unreadable label list → strict exit 64"

rm -rf "$EIL_DIR"
```

- [ ] **Step 3: Run and confirm failure.** Run: `bash tests/run-script-tests.sh 2>&1 | grep -A40 'truthful failure reporting'`. Expected: cases 2, 3 and 4 FAIL, because today every failure prints `present:` and the script exits 0.

- [ ] **Step 4: Implement.** In `scripts/ensure-issue-labels.sh`, replace the whole `create()` function with:

```bash
# Names whose create call failed, and the first stderr line of each. A failed
# create is not yet a verdict: "already exists" fails too. report_failed_creates
# settles each one by reading the label list once (#383).
FAILED_NAMES=()
declare -A FAILED_REASON=()
MISSING=0

create() {
  local name="$1" color="$2" desc="$3" err
  if err="$(forge_label_ensure "$name" "$color" "$desc" 2>&1 >/dev/null)"; then
    printf 'created: %s\n' "$name"
    return 0
  fi
  FAILED_NAMES+=("$name")
  FAILED_REASON["$name"]="${err%%$'\n'*}"
}

report_failed_creates() {
  (( ${#FAILED_NAMES[@]} > 0 )) || return 0
  local names suffix="" name
  if ! names="$(forge_label_names 2>/dev/null)"; then
    names=""
    suffix=" (label list unreadable)"
  fi
  for name in "${FAILED_NAMES[@]}"; do
    if [[ -z "$suffix" ]] && grep -qxF -- "$name" <<<"$names"; then
      printf 'present: %s\n' "$name"
    else
      printf 'failed: %s: %s%s\n' "$name" "${FAILED_REASON[$name]:-unknown error}" "$suffix"
      MISSING=$((MISSING + 1))
    fi
  done
}
```

At the very end of the script, after the `for size in s m l; do … done` loop, append:

```bash
report_failed_creates
if (( MISSING > 0 )) && [[ "${ENSURE_LABELS_STRICT:-}" == "1" ]]; then
  exit 64
fi
```

Update the header comment:

- Replace the `# Idempotent: …` paragraph with a description of the three output lines. Say that presence is decided by one `forge_label_names` read after the creates, never by `gh`'s error text, and that an unreadable list counts as failed.
- Add `ENSURE_LABELS_STRICT` under the environment variables: set to `1` to exit 64 on any `failed:` label. `scripts/autopilot.sh` sets it. The implement-job step and `onboard-consumer.sh` leave it unset, so they exit 0. That is because `pipeline-ref` defaults to `main`, and a tag-pinned consumer could run this script under older workflow YAML.
- Change the exit codes block to:

```bash
# Exit codes:
#   0   done; without ENSURE_LABELS_STRICT=1 also when a label is `failed:`
#   2   REPO unset
#   64  ENSURE_LABELS_STRICT=1 and at least one label is `failed:` (#383)
```

- [ ] **Step 5: Verify.** Run: `bash tests/run-script-tests.sh && bash tests/run-plan-size-tests.sh && bash tests/run-pipeline-alarm-tests.sh && bash tests/run-enrich-headless-doc-tests.sh && shellcheck -x -e SC1091 scripts/ensure-issue-labels.sh`. Expected: all pass. The existing label-create assertions still hold, because the mock exits 0 by default.

- [ ] **Step 6: Commit.**

```bash
git add scripts/ensure-issue-labels.sh tests/run-script-tests.sh tests/fixtures/label-names-two.txt
git commit -m "fix(labels): report real label-create failures and add a strict exit (#383)"
```

### Task 3: autopilot guard runs strict, proven with an injected label failure

**Files:** `scripts/autopilot.sh`, `tests/run-autopilot-driver-tests.sh`

**Interfaces:**
- Consumes: `ENSURE_LABELS_STRICT=1` / exit 64 from Task 2.
- Produces: no new interface. `ensure_repo_labels` returns non-zero on any per-label failure, and the existing `skipped (label ensure failed)` path (`autopilot.sh:520-523`) handles it.

- [ ] **Step 1: Write the failing test.** In `tests/run-autopilot-driver-tests.sh`, directly after test 3's last assertion (`a label-ensure failure dispatches nothing (#380)`, around line 590) and before the `# --- a clone that cannot be synced ---` block, add:

```bash
# --- 4. the REAL ensure-issue-labels.sh, one label failing with a 403 (#383).
#     Before #383 create() reported every failure as `present:` and exited 0,
#     so this exact case enriched the issue and then failed the dispatch. ---
printf 'label create needs-human\tHTTP 403: Resource not accessible by integration\n' \
  > "$TMPDIR_T/gh-fail-label-383.map"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" \
  GH_MOCK_FAIL_MAP="$TMPDIR_T/gh-fail-label-383.map" run_driver)"
case "$out" in
  *"o/r skipped (label ensure failed)"*)
    pass "a genuine per-label failure trips the pre-dispatch guard (#383)" ;;
  *) fail "a genuine per-label failure trips the pre-dispatch guard (#383)" "output was: $out" ;;
esac
assert_eq "a per-label failure never runs the (paid) enrich session (#383)" "" "$(cat "$ENRICH_STUB_LOG")"
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "a per-label failure dispatches nothing (#383)" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "a per-label failure dispatches nothing (#383)"
fi
```

- [ ] **Step 2: Run and confirm failure.** Run: `bash tests/run-autopilot-driver-tests.sh`. Expected: the three new `(#383)` assertions FAIL, because the lane proceeds to enrich.

- [ ] **Step 3: Implement.** In `scripts/autopilot.sh`, change the body of `ensure_repo_labels` to:

```bash
ensure_repo_labels() {
  local repo="$1"
  REPO="$repo" ENSURE_LABELS_STRICT=1 bash "$ROOT/scripts/ensure-issue-labels.sh" >/dev/null 2>&1
}
```

Replace the second paragraph of the comment above it (from `# Because per-label failures are swallowed inside ensure-issue-labels.sh,` through `# human flagged.`) with:

```bash
# ENSURE_LABELS_STRICT=1 makes the script exit non-zero when any label is
# still missing after its create, e.g. a token without issues: write (#383),
# not only when the whole call breaks. That is exactly what must stop THIS
# repo cold: proceeding to enrich an issue we then cannot label is the live
# #380 failure, a paid nested session spent on an issue that comes back
# enriched with zero labels and no human flagged.
```

In the same comment's first paragraph, change `(a per-label `gh label create` failure is swallowed by design, so a consumer's customized color survives unchanged)` to `(it never passes --force, so a consumer's customized color survives unchanged)`.

In `tests/run-autopilot-driver-tests.sh`, change the test-3 comment lines `#     sourcing the driver and stubbing ensure_repo_labels — the real` / `#     ensure-issue-labels.sh only fails outright on REPO being unset, which` / `#     the driver always sets correctly, so this is the only way to exercise` / `#     the failure branch (same technique as Fix 5's issue_label_state stub` / `#     above). ---` to:

```bash
#     sourcing the driver and stubbing ensure_repo_labels, which pins the
#     driver's handling of a non-zero return on its own. Test 4 below proves
#     the real script produces one (#383). ---
```

- [ ] **Step 4: Verify.** Run: `bash tests/run-autopilot-driver-tests.sh && shellcheck -x -e SC1091 scripts/autopilot.sh tests/run-autopilot-driver-tests.sh`. Expected: all pass, including tests 1–3 of the `#380` wiring section.

- [ ] **Step 5: Commit.**

```bash
git add scripts/autopilot.sh tests/run-autopilot-driver-tests.sh
git commit -m "fix(autopilot): run the label ensure strict so per-label failures skip the repo (#383)"
```

### Task 4: Changelog and full suite

**Files:** `CHANGELOG.md`

- [ ] **Step 1: Add the changelog entry.** Under `## [Unreleased]` in `CHANGELOG.md`, add a `### Fixed` subsection if none exists (keep Keep-a-Changelog section order: Added, Changed, Deprecated, Removed, Fixed, Security), with:

```markdown
- **labels:** `ensure-issue-labels.sh` no longer reports every failed label
  create as `present:`. It reads the label list once to tell "already exists"
  from a real failure, prints `failed: <name>: <reason>`, and exits 64 under
  `ENSURE_LABELS_STRICT=1`. The `/autopilot` lane sets that flag, so a repo
  whose labels cannot be created is skipped before a paid enrich session.
  The implement-job step and onboarding keep exiting 0 (#383).
```

- [ ] **Step 2: Run the full suite and lint.** Run: `just test && just lint`. Expected: everything passes.

- [ ] **Step 3: Commit.**

```bash
git add CHANGELOG.md
git commit -m "docs(changelog): note truthful label-ensure failures (#383)"
```
