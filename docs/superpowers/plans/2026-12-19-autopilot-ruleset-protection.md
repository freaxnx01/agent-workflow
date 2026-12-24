# Autopilot ruleset-protection eligibility Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make `repo_eligible` accept a default branch whose required status checks come from an active ruleset when the classic protection endpoint returns 404 (#512).

**Architecture:** One new helper in `scripts/lib/autopilot-eligible.sh` reads `repos/<repo>/rules/branches/<branch>` and echoes the number of distinct required contexts. `repo_eligible` calls it only on the classic-404 path. Fixture tests use the existing `gh` mock.

**Tech Stack:** Bash 5, `jq`, `gh` (mocked by `tests/mocks/gh`), shellcheck.

**Spec:** `docs/superpowers/specs/2026-12-19-autopilot-ruleset-protection-design.md`

## Global Constraints

- Fall back to the rules endpoint **only** when the classic call fails with a 404 signature (`HTTP 404|Not Found` in stderr). A readable classic rule, with or without contexts, behaves exactly as today.
- Count expression: `[.[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[]?.context] | unique | length`
- Reason strings, verbatim:
  - `eligibility check failed (rulesets)`
  - `no branch protection or ruleset requiring status checks on <branch> (or the token cannot read classic protection)`
  - `eligible (gate <gate> ran on a pull request; <branch> requires <n> check(s) via ruleset)`
- Existing reason strings for the classic path stay unchanged.
- Script prelude, quoting and `mktemp` + `RETURN` trap conventions follow the existing file. Extract scalars with an explicit `| jq` pipe, not `gh --jq`. The mock ignores `--jq` (`scripts/lib/autopilot-eligible.sh:79-81`).
- Do not edit `CHANGELOG.md`.

## Review Focus

- Rules endpoint returns `[]` → refuse with the "no branch protection or ruleset…" reason, never "eligible (… 0 check(s))". Covered by the `neither` test.
- Rules exist but none are `required_status_checks` (e.g. only `pull_request`) → refuse. Covered by `rules-other-only.json`.
- The rules call fails opaquely (outage) → `check failed (rulesets)`, not "no branch protection". Covered by the outage test.
- A classic outage (non-404) must not fall through to the rules call. Covered by the existing "protection outage" test plus a new assertion that no `rules/branches` call was logged.
- Two rules (two rulesets) listing the same context count once. Covered by `rules-required.json` repeating `ci` in a second rule, with the reason asserted to say `1 check(s)`.

---

### Task 1: Ruleset fallback in `repo_eligible`, with fixture tests

**Files:** `scripts/lib/autopilot-eligible.sh`, `tests/run-autopilot-eligible-tests.sh`, `tests/fixtures/autopilot/rules-none.json`, `tests/fixtures/autopilot/rules-required.json`, `tests/fixtures/autopilot/rules-other-only.json`

**Interfaces:**
- Produces: `ruleset_required_check_count <owner/repo> <branch>`. It prints an integer count to stdout and returns 0. If the `gh api` call fails, it returns 1 and prints nothing. Sourced along with `repo_eligible`.

- [ ] **Step 1: Add fixtures**

`rules-none.json`:

```json
[]
```

`rules-required.json` has two rulesets that both require `ci`, which must count once:

```json
[
  {"type": "required_status_checks", "ruleset_source_type": "Repository", "ruleset_source": "o/r", "ruleset_id": 1,
   "parameters": {"strict_required_status_checks_policy": true, "required_status_checks": [{"context": "ci", "integration_id": 15368}]}},
  {"type": "pull_request", "ruleset_source_type": "Repository", "ruleset_source": "o/r", "ruleset_id": 1,
   "parameters": {"required_approving_review_count": 0}},
  {"type": "required_status_checks", "ruleset_source_type": "Organization", "ruleset_source": "o", "ruleset_id": 2,
   "parameters": {"strict_required_status_checks_policy": false, "required_status_checks": [{"context": "ci"}]}}
]
```

`rules-other-only.json`:

```json
[{"type": "pull_request", "ruleset_source_type": "Repository", "ruleset_source": "o/r", "ruleset_id": 1, "parameters": {"required_approving_review_count": 1}}]
```

- [ ] **Step 2: Extend `write_map` and write the failing tests**

In `tests/run-autopilot-eligible-tests.sh`:
- Give `write_map` a 6th parameter, `local rules="${6:-$FIX/rules-none.json}"`.
- Emit `printf 'rules/branches/main\t%s\n' "$rules"` **before** the `repos/o/r` line. That line is a catch-all substring, and the mock returns the first match.
- Add a comment saying why the order matters.

Add a helper `rules_called` that returns 0 if `rules/branches` appears in `$GH_MOCK_LOG`. Truncate the log with `: > "$GH_MOCK_LOG"` before each call that the helper checks.

Add these sections. They run after the existing ones, and the existing tests are left unchanged:

```bash
section "classic protection readable — rules endpoint not consulted (#512)"
# classic-only: the existing good map (default rules-none.json)
: > "$GH_MOCK_LOG"
rc=0
reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/good.map" repo_eligible o/r ci.yml)" || rc=$?
assert_eq "classic-only returns 0" "0" "$rc"
# assert: rules_called is false → pass "classic-only makes no rules call"

# both: classic readable + rules-required.json
write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/both.map" \
  "$FIX/runs-one.json" "$FIX/protection-required.json" "$FIX/rules-required.json"
# rc 0; reason must NOT contain "via ruleset"; rules_called false

section "ruleset-only protection (#512)"
write_map "$FIX/agent-yml-good.yml" "$FIX/runs-one.json" "$TMPDIR_T/rulesonly.map" \
  "$FIX/runs-one.json" "$FIX/protection-required.json" "$FIX/rules-required.json"
printf 'branches/main/protection\tHTTP 404: Not Found\n' > "$TMPDIR_T/rulesonly.fail"
# GH_MOCK_FAIL_MAP=rulesonly.fail → rc 0
# reason contains "via ruleset"; reason contains "requires 1 check(s)" (duplicate ci counted once)

section "neither classic nor ruleset protection (#512)"
# classic 404 + rules-none.json → rc 1, reason contains "no branch protection"
#   and contains "ruleset"
# classic 404 + rules-other-only.json → rc 1, reason contains "no branch protection"

section "rules endpoint unreadable (#512)"
printf 'branches/main/protection\tHTTP 404: Not Found\nrules/branches\n' > "$TMPDIR_T/rulesdown.fail"
# rc 1; reason contains "check failed (rulesets)"; reason does NOT contain "no branch protection"
```

Also extend the existing "protection outage" case:
- Truncate the log before the call.
- Assert that `rules_called` is false: `"a classic outage does not fall through to rulesets"`.

Use the file's `assert_eq` and `case … pass/fail` style for every assertion. Each comment above stands for one assertion.

- [ ] **Step 3: Run the tests and confirm they fail**

Run: `tests/run-autopilot-eligible-tests.sh`
Expected: FAIL. The "ruleset-only returns 0" and "rules endpoint unreadable" assertions fail, and the existing assertions still pass.

- [ ] **Step 4: Implement**

In `scripts/lib/autopilot-eligible.sh`:
- Add `ruleset_required_check_count()` above `repo_eligible`. It calls `gh api "repos/$repo/rules/branches/$branch"`, discarding stderr, because any failure is reported as unreadable. On failure it returns 1. Otherwise it pipes the output to `jq -r` with the Global Constraints count expression, prints the result, and returns 0.
- In `repo_eligible`, inside the classic-404 branch (currently lines 160-164), replace the immediate refusal:
  - Call the helper. If it fails, print `eligibility check failed (rulesets)` and return 1.
  - If the count is empty, `null` or `0`, print the "no branch protection or ruleset…" reason and return 1.
  - Otherwise, print the `… via ruleset)` eligible reason and return 0.
- Update the header comment (lines 13-17) and the block at lines 148-153. Protection may come from a classic rule or, when the classic endpoint 404s, from an active ruleset. The rules endpoint omits `evaluate` and `disabled` rulesets.

- [ ] **Step 5: Run the tests and lint**

Run: `tests/run-autopilot-eligible-tests.sh && shellcheck -x -e SC1091 scripts/lib/autopilot-eligible.sh tests/run-autopilot-eligible-tests.sh`
Expected: `failed: 0`, and shellcheck prints nothing.

- [ ] **Step 6: Commit**

```bash
git add scripts/lib/autopilot-eligible.sh tests/run-autopilot-eligible-tests.sh tests/fixtures/autopilot/rules-*.json
git commit -m "fix(autopilot): read ruleset-required checks when classic protection 404s (#512)"
```

### Task 2: Document ruleset protection in AUTOPILOT.md

**Files:** `docs/AUTOPILOT.md`

**Interfaces:**
- Consumes: the reason strings from Task 1, verbatim.

- [ ] **Step 1: Edit `docs/AUTOPILOT.md:54`**

The bullet becomes: the default branch requires at least one status check, through classic branch protection or, when there is none, an **active** ruleset. Evaluate-mode rulesets do not count.

- [ ] **Step 2: Edit the `skipped (<reason>)` row at `docs/AUTOPILOT.md:282`**

Change the "no branch protection" wording to "no branch protection or ruleset requiring status checks". Add `(rulesets)` to the list of `eligibility check failed (…)` variants, after `(protection)`.

- [ ] **Step 3: Run the doc tests and the full suite**

Run: `tests/run-autopilot-doc-tests.sh && tests/run-all.sh`
Expected: both exit 0.

- [ ] **Step 4: Commit**

```bash
git add docs/AUTOPILOT.md
git commit -m "docs(autopilot): note ruleset-based protection in eligibility (#512)"
```
