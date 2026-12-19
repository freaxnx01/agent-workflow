# Milestone stub passes `pipeline-repo` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The generated `issue-milestone.yml` stub passes `pipeline-repo`, equal to the repo in its `uses:` line, so a fork's consumer checks out the fork's scripts (#672).

**Architecture:** One line added to the heredoc in `build_milestone_yml` (`scripts/lib/milestone-stub.sh`). Both callers (`onboard-consumer.sh`, `migrate-consumers.sh --add-milestone-guard`) already pass the right repo as the first argument.

**Tech Stack:** Bash, GitHub Actions YAML, fixture-driven bash tests.

**Spec:** `docs/superpowers/specs/2026-12-19-milestone-stub-pipeline-repo-design.md`

## Global Constraints

- The value of `pipeline-repo:` is the function's first argument (`$pipeline_repo`), the same one used in `uses:` — never a hardcoded `freaxnx01/agent-workflow`.
- Do not change `.github/workflows/backlog-milestone.yml` or this repo's own `.github/workflows/issue-milestone.yml` (it uses `local-scripts: true`).
- No `CHANGELOG.md` edit — release commits generate it.
- The stub must still pass actionlint and yamllint (existing checks in both test files).

## Review Focus

- A non-default repo (`o/p`): the stub must say `pipeline-repo: o/p`, not the upstream default — pinned in Task 1's migrate-guard test.
- The `--apply` path writes exactly the function's output (`tests/run-migrate-guard-tests.sh:393` compares against it) — it follows automatically; confirm that test still passes.
- Indentation: the new key must sit at the same 6-space indent as `issue-number:` under `with:`, or the YAML is invalid — covered by the existing actionlint/yamllint checks.

---

### Task 1: Pass `pipeline-repo` in the milestone stub

**Files:** `scripts/lib/milestone-stub.sh`, `tests/run-migrate-guard-tests.sh`, `tests/run-onboard-stub-tests.sh`, `docs/CONSUMER-SETUP.md`

**Interfaces:**
- Consumes: `build_milestone_yml <pipeline-repo> <ref>` — unchanged signature, prints the stub on stdout.
- Produces: the same function; its output's `with:` block now holds `issue-number`, `pipeline-repo`, `pipeline-ref`, in that order.

- [ ] **Step 1: Write the failing tests**

In `tests/run-migrate-guard-tests.sh`, section "milestone stub — one source for onboarding and the rollout" (argument order there is `message, haystack, needle`):

```bash
assert_contains "checks out the scripts from the called repo" "$stub" '      pipeline-repo: freaxnx01/agent-workflow'
```

after the existing `pipeline-ref: v2` assertion, and after the `o/p` assertions:

```bash
assert_contains "a fork's stub checks out the fork's scripts" "$other" '      pipeline-repo: o/p'
```

and change the existing message `"passes only the issue number, unexpanded"` to `"passes the issue number, unexpanded"` (needle unchanged). Leave `tests/run-backlog-milestone-guard-tests.sh:303` alone — it checks this repo's own `local-scripts` caller, not the generated stub.

In `tests/run-onboard-stub-tests.sh`, section "milestone stub — issues without a milestone land in backlog (#646)" (argument order there is `needle, haystack, message`), add:

```bash
assert_contains 'pipeline-repo: freaxnx01/agent-workflow' "$milestone" "checks out scripts from the called repo"
```

and change the message of the existing `issue-number` assertion from `"passes only the issue number"` to `"passes the issue number"` (the needle stays the same).

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-migrate-guard-tests.sh; bash tests/run-onboard-stub-tests.sh`
Expected: the three new assertions FAIL; everything else passes.

- [ ] **Step 3: Add the line to `build_milestone_yml` in `scripts/lib/milestone-stub.sh`**

In the heredoc's `with:` block, between `issue-number:` and `pipeline-ref:`:

```yaml
      pipeline-repo: $pipeline_repo
```

- [ ] **Step 4: Update the copy-paste stub in `docs/CONSUMER-SETUP.md`**

In the `# .github/workflows/issue-milestone.yml` snippet (around line 789), add `      pipeline-repo: freaxnx01/agent-workflow` between `issue-number:` and `pipeline-ref: v2`.

- [ ] **Step 5: Run the tests to verify they pass**

Run: `bash tests/run-migrate-guard-tests.sh && bash tests/run-onboard-stub-tests.sh && shellcheck -x -e SC1091 scripts/lib/milestone-stub.sh tests/run-migrate-guard-tests.sh tests/run-onboard-stub-tests.sh`
Expected: all PASS, including actionlint/yamllint on the generated stub (when installed) and the `--apply` content comparison.

- [ ] **Step 6: Run the full layer-1 suite**

Run: `just test` (or `bash tests/run-script-tests.sh` if no justfile recipe)
Expected: all PASS.

- [ ] **Step 7: Commit**

```bash
git add scripts/lib/milestone-stub.sh tests/run-migrate-guard-tests.sh tests/run-onboard-stub-tests.sh docs/CONSUMER-SETUP.md
git commit -m "fix(milestone): pass pipeline-repo in the issue-milestone stub

Closes #672"
```
