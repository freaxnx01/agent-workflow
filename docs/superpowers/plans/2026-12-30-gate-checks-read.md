# implement_gate checks read Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `implement_gate` can read PR checks on private repositories, and a failed read is reported as such instead of as "no checks".

**Architecture:** Add `permission-actions: read` to one mint and pin it in the scope guard. Give `check-pr-checks-runnable.sh` a third result, `unknown`/`read-failed`, and render it in the run report without the `ai:checks-blocked` label.

**Tech Stack:** GitHub Actions YAML, bash, embedded Python guard (PyYAML), Markdown.

**Spec:** `docs/superpowers/specs/2026-12-30-gate-checks-read-design.md`

## Global Constraints

- **Baseline is `origin/main` at `a7dbc4bee0cdcbbf3f021e93cf6a8cc045ea9909`.** Before implementing, check the plan
  still applies: `git fetch --unshallow 2>/dev/null; git log --oneline a7dbc4bee0cdcbbf3f021e93cf6a8cc045ea9909..origin/main -- . ':!docs/superpowers/specs' ':!docs/superpowers/plans'`
  — the implementing checkout is shallow (`fetch-depth: 1`), so unshallow first
  or `a7dbc4bee0cdcbbf3f021e93cf6a8cc045ea9909` is absent and `git log` fails with `fatal: bad object` instead of
  running; empty output after that means nothing outside the enrichment docs
  has changed since the plan was written, otherwise re-read the files the
  listed commits touch.
- **#638 (PR #1129) lands first** and edits the same guard, docs and ADR passages. Find every edit by its quoted text, not by line number. Where a step names text "from #638" that is not there, skip that one edit.
- `implement_gate` scope, exactly: contents read, issues write, pull-requests read, checks read, statuses read, actions read. No other mint changes.
- New values, exactly: `checks-runnable=unknown`, `checks-blocked-reason=read-failed`.
- `check-pr-checks-runnable.sh` keeps exit 0 for every determination and exit 2 for a missing `PR_NUMBER`.
- Do not change existing assertions or existing golden files.
- No new packages. `actionlint` and `shellcheck -x -e SC1091` stay clean.

## Review Focus

- A read that fails first and then succeeds: normal result, no warning (Task 2).
- `gh` exits 0 but prints nothing: a failed read, not zero checks (Task 2).
- Multi-line gh error containing `::`: one annotation line, no second workflow command (Task 2).
- No App configured and the read fails: the `no-app-token` remedy stays, with the error shown (Task 2).
- `unknown` on a high-context run: `ctx:high` stays, no `ai:checks-blocked` (Task 3).

---

### Task 1: Scope the gate's token to read workflow runs

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-agent-isolation-tests.sh`

**Interfaces:**
- Produces: the `implement_gate` mint (step id `app_token`) carries `permission-actions: read`.

- [ ] **Step 1: Write the failing test.** In `WANT_MINTS`, make `"permission-actions": "read",` the **first** key of the `("implement_gate", "app_token")` entry, with a comment: the checks diagnostic reads each check's workflow run, which needs it on a private repo; no agent runs here and read cannot cancel a run (#1128).

- [ ] **Step 2: Add two mutators** next to `mutate_unlisted_mint`, inside the same `{ … }` block:

```bash
# #1128
mutate_gate_mint_no_actions() {
  yaml_edit "$1" 'm = next(s for s in wf["jobs"]["implement_gate"]["steps"] if s.get("id") == "app_token"); m["with"].pop("permission-actions", None)'
}
mutate_gate_mint_actions_write() {
  yaml_edit "$1" 'm = next(s for s in wf["jobs"]["implement_gate"]["steps"] if s.get("id") == "app_token"); m["with"]["permission-actions"] = "write"'
}
```

and their entries in `POST_MINT_MUTATORS`:

```bash
  "mutate_gate_mint_no_actions|implement_gate/app_token: mint scope is"
  "mutate_gate_mint_actions_write|implement_gate/app_token: mint scope is"
```

- [ ] **Step 3: Run it.** `bash tests/run-agent-isolation-tests.sh`
Expected: FAIL on "agent-implement.yml is structurally sound", with `implement_gate/app_token: mint scope is`.

- [ ] **Step 4: Change the workflow**, only in the `implement_gate` job:
  - Add `permission-actions: read` after `permission-statuses: read` in the mint.
  - In the comment above the scope, replace the sentence starting "No `actions` — this token never dispatches" with: `actions: read` because that rollup also reads each check's workflow run, which a private repo refuses without it (#1128); read only, as this token never dispatches: retry-dispatch.sh uses the job's own GITHUB_TOKEN, which holds `actions: write` (#351).
  - In the comment above `continue-on-error`, name `actions` beside `checks`/`statuses` as a scope an older installation may lack.
  - In "Warn when the pipeline App token could not be minted", change `(Checks and Commit statuses, read)` to `(Actions, Checks and Commit statuses, read)`.

- [ ] **Step 5: Run it.** `bash tests/run-agent-isolation-tests.sh && actionlint .github/workflows/agent-implement.yml`
Expected: `0 failed`, both new mutators "caught by the guard", no actionlint output.

- [ ] **Step 6: Commit.** `fix(pipeline): let implement_gate read workflow runs (#1128)`

### Task 2: Report a failed checks read as a failed read

**Files:** `scripts/check-pr-checks-runnable.sh`, `tests/run-check-pr-checks-runnable-tests.sh`

**Interfaces:**
- Produces: `checks-runnable=true|false|unknown` and `checks-blocked-reason=|no-app-token|rollup-empty|read-failed`, on stdout and in `$GITHUB_OUTPUT`. `unknown` always comes with `read-failed`.

- [ ] **Step 1: Write the failing tests.** Insert before the section "polls until the checks appear". Add an `assert_not_contains` helper beside `assert_contains`, with the same argument order.

```bash
section "a failed read is not 'no checks' (#1128)"

gh_error='GraphQL: Resource not accessible by integration (repository.pullRequest)'
printf 'pr view\t%s\n' "$gh_error" > "$tmp/failmap-err.tsv"

ec=0; gh_out="$tmp/gh_output_unknown"; : > "$gh_out"
out="$(run_probe PR_NUMBER=7 REPO=o/r POLL_TIMEOUT=0 APP_TOKEN_CONFIGURED=true \
  GITHUB_OUTPUT="$gh_out" GH_MOCK_FAIL_MAP="$tmp/failmap-err.tsv")" || ec=$?
assert_equals "$ec" "0"                                    "app configured, read fails → exit 0"
assert_contains "$out" "checks-runnable=unknown"           "app configured, read fails → unknown"
assert_contains "$out" "checks-blocked-reason=read-failed" "app configured, read fails → read-failed"
assert_contains "$out" "::warning title=Could not read PR checks::" "read fails → annotation"
assert_contains "$out" "$gh_error"                         "read fails → gh's error is shown"
assert_not_contains "$out" "has no checks"                 "read fails → does not claim 'no checks'"
assert_contains "$(cat "$gh_out")" "checks-runnable=unknown" "GITHUB_OUTPUT → unknown"

out="$(run_probe PR_NUMBER=7 REPO=o/r POLL_TIMEOUT=0 APP_TOKEN_CONFIGURED=false \
  GH_MOCK_FAIL_MAP="$tmp/failmap-err.tsv")"
assert_contains "$out" "checks-blocked-reason=no-app-token" "no app, read fails → reason unchanged"
assert_contains "$out" "$gh_error"                          "no app, read fails → error shown"

# The mock exits 0 and prints nothing when no map matches.
out="$(run_probe PR_NUMBER=7 REPO=o/r POLL_TIMEOUT=0 APP_TOKEN_CONFIGURED=true)"
assert_contains "$out" "checks-blocked-reason=read-failed" "empty answer → read-failed, not zero"

err_dir="$tmp/err-shim"; mkdir -p "$err_dir"
cat > "$err_dir/gh" <<'SHIM'
#!/usr/bin/env bash
printf 'first line\n::error::injected\n' >&2
exit 1
SHIM
chmod +x "$err_dir/gh"
out="$(env PATH="$err_dir:$PATH" POLL_INTERVAL=0 POLL_TIMEOUT=0 APP_TOKEN_CONFIGURED=true \
  PR_NUMBER=7 REPO=o/r bash "$SCRIPT" 2>&1)"
assert_equals "$(grep -c '^::' <<< "$out")" "1" "multi-line error → one workflow command"

flaky_dir="$tmp/flaky-shim"; mkdir -p "$flaky_dir"
cat > "$flaky_dir/gh" <<SHIM
#!/usr/bin/env bash
if [[ ! -e "$tmp/flaky.seen" ]]; then : > "$tmp/flaky.seen"; printf 'timeout\n' >&2; exit 1; fi
printf '2\n'
SHIM
chmod +x "$flaky_dir/gh"
out="$(env PATH="$flaky_dir:$PATH" POLL_INTERVAL=0 POLL_TIMEOUT=60 APP_TOKEN_CONFIGURED=true \
  PR_NUMBER=7 REPO=o/r bash "$SCRIPT" 2>&1)"
assert_contains "$out" "checks-runnable=true"  "read fails, then succeeds → runnable"
assert_not_contains "$out" "::warning"         "read fails, then succeeds → no warning"
```

- [ ] **Step 2: Run it.** `bash tests/run-check-pr-checks-runnable-tests.sh`
Expected: FAIL, among others "app configured, read fails → unknown".

- [ ] **Step 3: Implement in `scripts/check-pr-checks-runnable.sh`.**
  - `rollup_count` prints gh's stdout, sends gh's stderr to a `mktemp` file (truncated on each call, removed by an `EXIT` trap), and returns gh's exit status. A file, because the function runs in a command substitution where variables are lost. Drop the `|| printf '0'`.
  - The poll loop sets `read_failed=true|false` on **every** probe: `true` when `rollup_count` fails or its output is not `^[0-9]+$`. It keeps polling after a failed read, as today.
  - After the loop, if not runnable and `read_failed` is `true`, call a new function `warn_read_failed`. It prints `::warning title=Could not read PR checks::PR #<n>: <error>` to stderr. `<error>` is the stderr file with newlines and carriage returns turned into spaces, `%` escaped as `%25`, cut to 300 characters before escaping; if empty, `gh returned no check count`.
  - Then choose the reason by the spec's table. For `read-failed`, print `The checks of PR #<n> could not be read, so whether they run is unknown.` and `See docs/PIPELINE-APP-SETUP.md` to stderr, and `emit unknown read-failed`.
  - Update the header (`Output` enums) and the comment above `rollup_count`, which says a failure counts as zero.

- [ ] **Step 4: Run it.** `bash tests/run-check-pr-checks-runnable-tests.sh && shellcheck -x -e SC1091 scripts/check-pr-checks-runnable.sh tests/run-check-pr-checks-runnable-tests.sh`
Expected: `0 failed`, including the unchanged "gh failing → treated as not runnable"; no shellcheck output.

- [ ] **Step 5: Commit.** `fix(pipeline): report a failed checks read instead of "no checks" (#1128)`

### Task 3: Render the unknown state in the run report

**Files:** `scripts/post-run-report.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: `CHECKS_RUNNABLE=unknown` (Task 2, already passed through by the workflow's "Post run report" step).

- [ ] **Step 1: Write the failing test** at the end of the section "checks-blocked warning (#364)" in `tests/run-script-tests.sh`:

```bash
# #1128: a failed read says nothing about the checks, so it must not label the issue.
out="$(CHECKS_RUNNABLE=unknown CHECKS_BLOCKED_REASON=read-failed \
  render_only result-high-context.json exec-high-context.ndjson)"
assert_contains "$out" 'could not be read'                 "unknown → says the checks could not be read"
assert_contains "$out" 'docs/PIPELINE-APP-SETUP.md'        "unknown → points at the runbook"
assert_contains "$out" 'LABELS: ai:done,ctx:high'          "unknown → outcome and ctx label unchanged"
assert_not_contains "$out" 'ai:checks-blocked'             "unknown → no checks-blocked label"
assert_not_contains "$out" 'Required checks could not run' "unknown → does not claim the checks cannot run"
```

- [ ] **Step 2: Run it.** `bash tests/run-script-tests.sh`
Expected: FAIL on "unknown → says the checks could not be read".

- [ ] **Step 3: Implement.** Add a separate variable `CHECKS_UNREAD_BLOCK`, empty by default and set when `CHECKS_RUNNABLE` is `unknown`. Do not reuse `CHECKS_BLOCKED_BLOCK`: `labels_csv` adds the label whenever that one is non-empty. Exact text, with the same leading and trailing newline as its neighbours:

```text
> [!WARNING]
> **This PR's checks could not be read.**
> Whether they run is unknown, so look at the PR directly. The run log has the
> error. Often the App or its installation lacks Actions, Checks or Commit
> statuses (read). See `docs/PIPELINE-APP-SETUP.md`.
```

Render it directly after `${CHECKS_BLOCKED_BLOCK}` on the same template line. Update the header entries for `CHECKS_RUNNABLE` and `CHECKS_BLOCKED_REASON`, and the inline comment listing the reasons.

- [ ] **Step 4: Run it.** `bash tests/run-script-tests.sh`, `bash tests/run-run-report-golden-tests.sh` and `shellcheck -x -e SC1091 scripts/post-run-report.sh`
Expected: `0 failed` in both suites with no golden file changed; no shellcheck output.

- [ ] **Step 5: Commit.** `fix(report): say when a PR's checks could not be read (#1128)`

### Task 4: Docs

**Files:** `docs/PIPELINE-APP-SETUP.md`, `docs/DECISIONS.md`, `CHANGELOG.md`

- [ ] **Step 1: `docs/PIPELINE-APP-SETUP.md`.**
  - Permission table, **Actions** row: `implement_gate` and `ai_review_ai_merge_gate` request it, to read the workflow run behind each check. Replaces "Used by the **review** jobs only …", or from #638 "only `ai_review_ai_merge_gate` requests it".
  - Per-job table, `implement_gate`: `actions, contents, pull requests, checks, commit statuses: read; issues: write (the pipeline alarm)`.
  - "Neither asks for **Actions**": the agent's job asks for no Actions scope, and no job in the table asks for Actions write. From #638 this already reads "No job asks for **Actions: write**"; leave that.
  - From #638, "Only `ai_review_ai_merge_gate` asks for **Actions: read**": both gates ask for it. Without it, a private repo's checks cannot be read; the AI-merge gate then refuses every PR and `implement_gate` cannot tell whether checks run. Neither job runs an agent.
  - "A scoped mint can fail": name Actions beside Checks and Commit statuses as a grant an older installation may lack. Replace "the checks diagnostic may report an App-authored PR's checks as unable to run" with: the run report may say the PR's checks could not be read (#1128).

- [ ] **Step 2: `docs/DECISIONS.md`.** Append to ADR-020, after its last amendment:

```markdown
**Amendment (<date of the change>, #1128).** `implement_gate`'s token also requests
`actions: read`. On a private repository the checks of a PR cannot be read without
it. The job runs no agent, and read access cannot cancel a run.
```

- [ ] **Step 3: `CHANGELOG.md`.** First entry under `[Unreleased]` → `### Fixed`:

```markdown
- **pipeline:** on private repositories the gate no longer reports a PR's checks as
  blocked while they are green: its App token now requests `actions: read`. A failed
  checks read shows gh's error and says the checks could not be read, without the
  `ai:checks-blocked` label (#1128).
```

- [ ] **Step 4: Check for leftovers.** `grep -niE "only .?ai_review_ai_merge_gate|Neither asks for|review\*\* jobs only" docs/PIPELINE-APP-SETUP.md`
Expected: no output.

- [ ] **Step 5: Run everything.** `bash tests/run-all.sh`, plus `actionlint` and the repo's shellcheck command from `.github/workflows/lint.yml`.
Expected: all suites pass, no lint output.

- [ ] **Step 6: Commit.** `docs: implement_gate requests actions: read (#1128)`
