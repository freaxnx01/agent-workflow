# Scope the Review Jobs' App Tokens Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The three remaining App-token mints in `agent-implement.yml` (`ai_review_ai_merge`, `ai_review_human_merge`, `ai_review_ai_merge_gate`) request only what their job uses — never `actions` — and the #592 mint-scope guard pins them.

**Architecture:** Add explicit `permission-*` inputs, `continue-on-error: true` and a mint-failure warning step to each of the three mints, mirroring `implement` / `implement_gate`. Extend `WANT_MINTS` in `tests/run-agent-isolation-tests.sh` and add a rule that every mint in the file is listed there. Update the per-job table in `docs/PIPELINE-APP-SETUP.md`.

**Tech Stack:** GitHub Actions YAML, bash + embedded Python guard (PyYAML), Markdown.

**Spec:** `docs/superpowers/specs/2026-12-19-scope-review-job-app-tokens-design.md`

## Global Constraints

- Review-job scope (both `ai_review_ai_merge` and `ai_review_human_merge`), verbatim:
  `permission-contents: write`, `permission-pull-requests: write`, `permission-issues: write`,
  `permission-workflows: ${{ inputs.app-token-workflows-write && 'write' || '' }}`.
- `ai_review_ai_merge_gate` scope, verbatim:
  `permission-contents: write`, `permission-pull-requests: write`, `permission-issues: read`,
  `permission-checks: read`, `permission-statuses: read`.
- No mint requests `permission-actions` or `permission-administration`.
- Keep `uses: actions/create-github-app-token@fee1f7d63c2ff003460e3d139729b119787bc349  # v2.2.2` unchanged.
- Do not change which token any other step uses; do not touch `agent-review.yml` or `knowledge-bundle.yml`.
- `actionlint`, `shellcheck`, and `bash tests/run-all.sh` stay green.

## Review Focus

- An installation without Checks/Commit statuses (pre-#482): the gate mint now 422s — the job must continue on `github.token` and the envelope still refuses (gate 5), never crash. Pinned by the `continue-on-error` assertion.
- A self-fix commit touching `.github/workflows/` with `app-token-workflows-write: true`: the review token must carry workflows: write. Pinned by the exact `WANT_MINTS` match.
- A future job adding an unscoped mint: must fail the guard. Pinned by `mutate_add_unlisted_mint`.
- Global seds (`mutate_workflows_always`, `mutate_fatal_mint`) must still be caught after more mints exist — they are, since they now break more jobs; confirm in Task 1 Step 6.
- Requesting `administration: read` "to fix" the protection-count 403 would 422 every standard install; the guard's exact-match rejects it.

---

### Task 1: Scope the three mints and extend the guard

**Files:** `tests/run-agent-isolation-tests.sh`, `.github/workflows/agent-implement.yml`

- Modify: `.github/workflows/agent-implement.yml`, `tests/run-agent-isolation-tests.sh`

**Interfaces:**
- Consumes: `WANT_MINTS`, `check_workflow`, the mutator loop in `tests/run-agent-isolation-tests.sh` (#592).
- Produces: nothing later tasks call.

- [ ] **Step 1: Extend `WANT_MINTS` (failing test)**

Add three entries to `WANT_MINTS` (after `implement_gate`), values exactly as in Global Constraints:

```python
    "ai_review_ai_merge": {
        "permission-contents": "write",
        "permission-pull-requests": "write",
        "permission-issues": "write",
        "permission-workflows": "${{ inputs.app-token-workflows-write && 'write' || '' }}",
    },
    "ai_review_human_merge": {  # same four keys/values as ai_review_ai_merge
    },
    "ai_review_ai_merge_gate": {
        "permission-contents": "write",
        "permission-pull-requests": "write",
        "permission-issues": "read",
        "permission-checks": "read",
        "permission-statuses": "read",
    },
```

(Fill `ai_review_human_merge` with the same four pairs — define the review dict once and reuse it if that reads cleaner.) Update the F8 comment above `WANT_MINTS` to say every mint in the file is listed (#638).

- [ ] **Step 2: Add the "every mint is listed" rule (failing test)**

After the `for job_name, want in WANT_MINTS.items():` loop, add:

```python
for job_name, job in jobs.items():
    has_mint = any("create-github-app-token" in (s.get("uses") or "")
                   for s in (job.get("steps") or []))
    if has_mint and job_name not in WANT_MINTS:
        problems.append(f"{job_name}: mints the App token but is not in WANT_MINTS — "
                        "an unlisted mint is unscoped by default (#638)")
```

- [ ] **Step 3: Add mutators**

Add to the mutator section and to the `for mutator in …` list:

- `mutate_unscope_review_mint` — `sed -i '/^  ai_review_human_merge:/,/^  ai_review_human_merge_gate:/{/permission-/d}' "$1"`
- `mutate_merge_gate_mint_actions` — within `/^  ai_review_ai_merge_gate:/,/^  ai_review_human_merge:/`, append `          permission-actions: write` after the `permission-statuses: read` line.
- `mutate_add_unlisted_mint` — Python (like `mutate_check_before_toolchain`): copy `jobs["ai_review_ai_merge_gate"]` to a new job `extra_mint` whose mint step has every `permission-*` key removed.

- [ ] **Step 4: Run the guard — expect failure**

Run: `bash tests/run-agent-isolation-tests.sh`
Expected: FAIL on the positive check with `ai_review_ai_merge: mint is unscoped`, `ai_review_human_merge: mint is unscoped`, `ai_review_ai_merge_gate: mint is unscoped`, and `… must be continue-on-error` for each.

- [ ] **Step 5: Scope the three mints in `.github/workflows/agent-implement.yml`**

For each mint step (`ai_review_ai_merge` ~`:1772`, `ai_review_ai_merge_gate` ~`:2077`, `ai_review_human_merge` ~`:2384`):
- add `continue-on-error: true` and the SHA-bump comment line used at the `implement_gate` mint (`# See the implement job's mint: a SHA bump must be re-verified …`);
- add the job's `permission-*` inputs from Global Constraints under `with:`, preceded by a short `# #638:` comment naming the call sites (review jobs: self-fix clone/push/PR comment, workflows only with the opt-in; gate: plan-coverage issue read, checks/statuses reads #482, `gh pr ready` + `gh pr merge --auto`; no `actions`, no `administration` — the protection-count 403 already degrades to `gh pr checks --required`).
- add right after the mint a step `Warn when the pipeline App token could not be minted` with `if: ${{ steps.app_token.outcome == 'failure' }}` emitting one `::warning title=App token mint failed::` line. Review jobs: self-fix pushes fall back to `github.token` and their checks will need manual approval (#430). Gate: falls back to `github.token`, which cannot read checks, so gate 5 refuses and the PR stays draft. Both end: `Check the App and installation permissions against docs/PIPELINE-APP-SETUP.md`.

- [ ] **Step 6: Run the guard — expect pass**

Run: `bash tests/run-agent-isolation-tests.sh`
Expected: `0 failed`; every mutator line, including `mutate_workflows_always`, `mutate_fatal_mint`, and the three new ones, reports `is caught by the guard`.

- [ ] **Step 7: Lint**

Run: `actionlint .github/workflows/agent-implement.yml && shellcheck -x -e SC1091 tests/run-agent-isolation-tests.sh`
Expected: no output, exit 0.

- [ ] **Step 8: Commit**

```bash
git add .github/workflows/agent-implement.yml tests/run-agent-isolation-tests.sh
git commit -m "fix(security): scope the review jobs' App tokens (#638)"
```

### Task 2: Document the per-job scopes

**Files:** `docs/PIPELINE-APP-SETUP.md`

- Modify: `docs/PIPELINE-APP-SETUP.md`

**Interfaces:**
- Consumes: the scopes from Task 1.
- Produces: nothing.

- [ ] **Step 1: Extend the per-job table** under *Each job asks for less than the App holds* with three rows:
  - `ai_review_ai_merge`, `ai_review_human_merge` (run the reviewer and self-fix agents) — contents, pull requests, issues: write; workflows: write only with `app-token-workflows-write: true`
  - `ai_review_ai_merge_gate` (promotes and arms auto-merge) — contents, pull requests: write; issues, checks, commit statuses: read

  Change "since #592 each mint requests …" wording to cover #638 too, and change "Neither asks for **Actions**" to "No job asks for **Actions**" (keep the self-cancel reason). Add one sentence: Administration is not requested; the envelope's protection-count read fails without it and falls back to the PR's own required-checks result.

- [ ] **Step 2: Fix the Actions row** in the permissions table: replace "Used by the **review** jobs only: since #592 neither `implement` nor `implement_gate` requests it" with "No pipeline App token requests it since #638 — run reads use `GITHUB_TOKEN`; harmless to hold, not needed for a new App".

- [ ] **Step 3: Update "A scoped mint can fail, so it is never fatal"**: "both mints" → "every mint"; add that a pre-#482 installation now also fails the AI-merge gate's mint, which then refuses via gate 5 rather than merging.

- [ ] **Step 4: Verify** — `grep -n "ai_review_ai_merge_gate" docs/PIPELINE-APP-SETUP.md` prints the new row; `grep -n "Used by the \*\*review\*\* jobs only" docs/PIPELINE-APP-SETUP.md` prints nothing.

- [ ] **Step 5: Commit**

```bash
git add docs/PIPELINE-APP-SETUP.md
git commit -m "docs(app): document the review jobs' token scopes (#638)"
```

### Task 3: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** Run `bash tests/run-all.sh` — expected: every suite passes.
- [ ] **Step 2:** Run `actionlint` over `.github/workflows/` — expected: exit 0.
- [ ] **Step 3:** `git grep -n "permission-actions\|permission-administration" .github/workflows/agent-implement.yml` — expected: no output.
