# AI Review Budget (20 min) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give every GitHub-pipeline review (first review and self-fix re-review) a 20-minute agent budget, and raise the job caps above them so no job is cancelled on wall clock.

**Architecture:** `scripts/review-pr.sh` already reads `AGENT_TIMEOUT_SECONDS` (default 600). The workflows set it to `1200` on every step that runs `review-pr.sh` directly or via `self-fix-loop.sh`, and the job `timeout-minutes` grow by 10. The script default stays 600, so the Azure DevOps path (`scripts/implement-azdo.sh`) is unchanged.

**Tech Stack:** GitHub Actions YAML, bash Layer-1 tests (`tests/run-script-tests.sh`), actionlint.

**Spec:** [`docs/superpowers/specs/2026-12-19-review-budget-design.md`](../specs/2026-12-19-review-budget-design.md)

## Global Constraints

- Budget value: `AGENT_TIMEOUT_SECONDS: 1200` (a step `env:` entry).
- `scripts/review-pr.sh`'s default stays `600`; do not change it.
- `agent-implement.yml` review jobs `ai_review_ai_merge` and `ai_review_human_merge`: `timeout-minutes: 55` (was 45). Self-fix steps stay `timeout-minutes: 30`.
- `agent-review.yml` job `review`: `timeout-minutes: 30` (was 20).
- Do not touch `ai_review_ai_merge_gate` (65) or its 52-minute wait step.
- Do not edit the #490 tests at `tests/run-script-tests.sh:1370-1386`.
- `actionlint` and `shellcheck` must pass.

## Review Focus

- A self-fix re-review of a large PR: it must receive the same 1200 s budget as the first review (env on the self-fix step), otherwise it fails at 600 s again — pinned in Task 1.
- The human-merge job is easy to miss next to the AI-merge one: both review steps and both self-fix steps need the env — Task 1 asserts a count of 2 each.
- Stub/test-mode paths (`stub-review-verdict`) must not change behaviour: only env entries and caps change, no `if:` conditions.
- Azure DevOps reviews still get 600 s — Task 1 keeps the script default test-free but unchanged (`grep` assertion).
- Comments stating "10 min" / "45-minute" next to the caps must not contradict the new numbers.

---

### Task 1: 20-minute budget in agent-implement.yml

**Files:**
- Modify: `.github/workflows/agent-implement.yml`
- Modify: `scripts/review-pr.sh`
- Test: `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: `AGENT_TIMEOUT_SECONDS` env read by `scripts/review-pr.sh:121`; inherited by the re-review that `scripts/self-fix-loop.sh:233` runs.
- Produces: nothing other tasks use.

- [ ] **Step 1: Write the failing tests**

In `tests/run-script-tests.sh`, in the #474 wiring block (around line 1942, where `WF` and `self_fix_blocks` are defined), change the 45-minute assertion to 55 — the requirement changed, see the spec — and add the budget assertions:

```bash
assert_equals "$(grep -cE '^    timeout-minutes: 55$' "$WF")" "2" \
  "both review jobs are capped at 55 minutes (#474, #707)"

# #707: every review — first review and self-fix re-review — gets 20 minutes.
review_blocks="$(awk '/- name: Run agent review$/{on=1} on&&/^      - name: /&&!/Run agent review$/{on=0} on' "$WF")"
assert_equals "$(printf '%s\n' "$review_blocks" | grep -c 'AGENT_TIMEOUT_SECONDS: 1200')" "2" \
  "both review steps set a 1200s agent budget (#707)"
assert_equals "$(printf '%s\n' "$self_fix_blocks" | grep -c 'AGENT_TIMEOUT_SECONDS: 1200')" "2" \
  "both self-fix steps pass the 1200s budget to their re-review (#707)"
assert_contains "$(cat "$ROOT/scripts/review-pr.sh")" 'AGENT_TIMEOUT_SECONDS="${AGENT_TIMEOUT_SECONDS:-600}"' \
  "review-pr.sh default stays 600s, so the AzDO path is unchanged (#707)"
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-script-tests.sh`
Expected: FAIL on "both review jobs are capped at 55 minutes", "both review steps set a 1200s agent budget", "both self-fix steps pass the 1200s budget".

- [ ] **Step 3: Edit `.github/workflows/agent-implement.yml`**

- Add `AGENT_TIMEOUT_SECONDS: 1200` to the `env:` of both `- name: Run agent review` steps and both `- name: Self-fix loop (...)` steps, with a one-line `# #707:` comment (20 min; the job cap below accounts for it).
- `ai_review_ai_merge` and `ai_review_human_merge`: `timeout-minutes: 45` → `55`.
- Update the comment above each of those caps: review hard-capped at 20 min (`AGENT_TIMEOUT_SECONDS` 1200, set on the step, shared across attempt + retry, #490/#707) + 30 s kill grace + self-fix step's 30-min cap + overhead.
- In `scripts/review-pr.sh:466`, change "The review job's 45-minute cap" to "The review job's 55-minute cap" (comment only).

- [ ] **Step 4: Run the tests and lint**

Run: `bash tests/run-script-tests.sh && actionlint .github/workflows/agent-implement.yml`
Expected: all tests pass, actionlint prints nothing.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-implement.yml scripts/review-pr.sh tests/run-script-tests.sh
git commit -m "fix(review): give pipeline reviews a 20-minute budget (#707)"
```

### Task 2: 20-minute budget in agent-review.yml

**Files:**
- Modify: `.github/workflows/agent-review.yml`
- Test: `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: `REVIEW_CALLEE="$ROOT/.github/workflows/agent-review.yml"` already defined in `tests/run-script-tests.sh` (~line 5490).
- Produces: nothing.

- [ ] **Step 1: Write the failing tests**

Next to the existing `REVIEW_CALLEE` tests:

```bash
# #707: the standalone review gets the same 20-minute budget, and its job cap holds it.
review_job_cap="$(awk '/^  review:/{on=1} on&&/^    timeout-minutes:/{print $2; exit}' "$REVIEW_CALLEE")"
assert_equals "$review_job_cap" "30" "agent-review.yml review job cap holds a 20-min review (#707)"
callee_review_block="$(awk '/- name: Run agent review$/{on=1} on&&/^      - name: /&&!/Run agent review$/{on=0} on' "$REVIEW_CALLEE")"
assert_contains "$callee_review_block" 'AGENT_TIMEOUT_SECONDS: 1200' \
  "agent-review.yml review step sets a 1200s agent budget (#707)"
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-script-tests.sh`
Expected: FAIL on both new assertions (cap is 20, env missing).

- [ ] **Step 3: Edit `.github/workflows/agent-review.yml`**

- Add `AGENT_TIMEOUT_SECONDS: 1200` (with a `# #707:` comment) to the `env:` of `- name: Run agent review`.
- `review` job: `timeout-minutes: 20` → `30`; update the comment above it to "review-pr.sh's agent budget is 20 minutes here (#490, #707); the rest is setup."

- [ ] **Step 4: Run the tests and lint**

Run: `bash tests/run-script-tests.sh && actionlint .github/workflows/agent-review.yml`
Expected: all tests pass, actionlint prints nothing.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-review.yml tests/run-script-tests.sh
git commit -m "fix(review): 20-minute budget for the standalone review (#707)"
```
