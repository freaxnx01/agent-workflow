# Knowledge bundle: drop the `push` trigger — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop the knowledge-bundle workflow from running on docs pushes to `main`, so its auto-merged regen PR no longer leaves every open PR BEHIND (#609).

**Architecture:** Remove the `push:` block from the workflow's `on:` map, keeping `schedule` (nightly `17 3 * * *`) and `workflow_dispatch`. Pin it with a Layer-1 structure assertion and update the README's "Regeneration" bullet.

**Tech Stack:** GitHub Actions YAML, Bash Layer-1 tests (`tests/run-knowledge-bundle-tests.sh`), Markdown.

**Spec:** `docs/superpowers/specs/2026-12-19-knowledge-bundle-no-push-trigger-design.md`

## Global Constraints

- Keep `workflow_dispatch:` and `schedule: - cron: '17 3 * * *'` exactly as they are.
- Do not touch the concurrency group, the job `if:` guard, `permissions:`, action pins, or either `scripts/*knowledge-bundle.sh` script.
- Do not edit `CHANGELOG.md` (git-cliff generates it) or the #601 spec/plan.
- `actionlint` and `shellcheck` must stay clean.

## Review Focus

- A `push:` reintroduced anywhere in the `on:` map (with or without `paths:`) must fail the test — the assertion checks the `on:` block, not the two old path strings.
- The word "push" elsewhere in the file (step name "Push branch, open or update PR…", header comments) must not trip the assertion — scope it to the `on:` block.
- README must not still claim the workflow runs "on pushes to `main`".

---

### Task 1: Remove the `push` trigger, pinned by a structure test

**Files:**
- Modify: `.github/workflows/knowledge-bundle.yml`
- Modify: `README.md`
- Test: `tests/run-knowledge-bundle-tests.sh`

**Interfaces:**
- Consumes: the existing helpers `assert_contains` / `assert_not_contains <haystack> <needle> <name>` and `$WF` in `tests/run-knowledge-bundle-tests.sh`.
- Produces: nothing later tasks use.

- [ ] **Step 1: Write the failing test**

In the "workflow — structure" section of `tests/run-knowledge-bundle-tests.sh` (around lines 225–227), delete the two push-path assertions:

```bash
assert_contains "$W" "- '!docs/generated/**'" "push trigger excludes the generated directory"
assert_contains "$W" "- 'docs/knowledge-bundle.txt'" "push trigger names the list file"
```

and add, next to the `workflow_dispatch:` / `schedule:` assertions:

```bash
# No push trigger (#609): every regen PR auto-merges and moves main, which
# leaves every open PR BEHIND under "require branches up to date".
triggers="$(awk '/^on:$/{f=1;next} f && /^[^ #]/{exit} f' "$WF" 2>/dev/null || true)"
assert_contains "$triggers" "workflow_dispatch:" "on: block keeps the dispatch trigger"
assert_not_contains "$triggers" "push:" "no push trigger — regen PRs would leave open PRs BEHIND"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `bash tests/run-knowledge-bundle-tests.sh`
Expected: FAIL on "no push trigger — regen PRs would leave open PRs BEHIND"; every other assertion passes.

- [ ] **Step 3: Remove the trigger in `.github/workflows/knowledge-bundle.yml`**

Delete the `push:` block (current lines 25–31: `push:`, `branches: [main]`, `paths:` and its four entries). The `on:` map keeps only `workflow_dispatch:` and `schedule:`. Add one short paragraph to the header comment stating there is deliberately no `push` trigger and why (each regen PR moves `main` and leaves open PRs BEHIND; nightly lag is acceptable — #609).

- [ ] **Step 4: Update the README "Regeneration" bullet (`README.md`, ~line 330)**

Replace "runs nightly, on pushes to `main` touching `README.md` or `docs/`, and on demand" with wording that it runs nightly and on demand (`workflow_dispatch`), so a docs change reaches the bundle by the next nightly run — dispatch the workflow to refresh sooner. Keep the rest of the bullet.

- [ ] **Step 5: Run tests and lint to verify**

Run: `bash tests/run-knowledge-bundle-tests.sh && actionlint .github/workflows/knowledge-bundle.yml && shellcheck -x -e SC1091 tests/run-knowledge-bundle-tests.sh`
Expected: all assertions PASS, no actionlint/shellcheck output.

Run: `grep -n "pushes to" README.md`
Expected: no line about the knowledge-bundle workflow.

Then run the full Layer-1 suite (`just test`, or the repo's `tests/run-*-tests.sh` set if `just` is unavailable). Expected: all green.

- [ ] **Step 6: Commit**

```bash
git add tests/run-knowledge-bundle-tests.sh .github/workflows/knowledge-bundle.yml README.md
git commit -m "ci(knowledge-bundle): drop push trigger that leaves open PRs BEHIND" -m "Closes #609"
```
