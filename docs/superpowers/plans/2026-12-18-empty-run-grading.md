# Grade empty ai-implement runs truthfully — Implementation Plan (#362)

**Goal:** An `ai-implement` run that leaves no PR ends **red**, never salvages
a worktree gitlink into a "success", and names its empty-run shape in the
report. A run that times out leaves a transcript artifact. The implementation
contract forbids the two causes.

**Architecture:** Five independent pieces:

- one new lib, `scripts/lib/salvage-gitlinks.sh`
- one new script, `scripts/fail-gate-job.sh`
- a new output in `scripts/verify-or-recover-pr.sh`
- a new env in `scripts/post-run-report.sh`
- wiring plus one upload step in `.github/workflows/agent-implement.yml`, and two contract bullets

Grading stays on the gate's own `find_pr` (#535). The new shape output is
explanatory text only.

**Global constraints:**

- Bash prelude `set -euo pipefail` + `IFS=$'\n\t'` in every new script.
- No new action pins. The new upload step reuses the existing
  `actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02  # v4.6.2`.
- Keep the substring `no PR was opened` in the status text, because tests and
  `commands/factory-advisor.md:51` key on it.
- Do not redefine the gate's `outcome` output, because `ai_review_ai_merge`
  reads it.
- `actionlint` and `shellcheck -x -e SC1091` must pass. Run
  `bash tests/run-all.sh` at the end.
- Pipeline-wide: a PR may be open concurrently on `post-run-report.sh`,
  `run-script-tests.sh` and `agent-implement.yml` (#168 / PR #875). Rebase on
  `origin/main` before pushing, and resolve by keeping both changes.

**Spec:** `docs/superpowers/specs/2026-12-18-empty-run-grading-design.md`

---

### Task 1: Gitlink filter library

**Files:** `scripts/lib/salvage-gitlinks.sh`, `tests/run-salvage-gitlinks-tests.sh`

- Create: `scripts/lib/salvage-gitlinks.sh`
- Create: `tests/run-salvage-gitlinks-tests.sh`, discovered automatically by `tests/run-all.sh`

- [ ] **Step 1: Write the failing test** `tests/run-salvage-gitlinks-tests.sh`:

```bash
#!/usr/bin/env bash
#
# run-salvage-gitlinks-tests.sh — Layer-1 tests for scripts/lib/salvage-gitlinks.sh
# (#362). Real temp repos, no network: a nested repo under .claude/worktrees/
# is exactly what game-wipfelkratzer#52 left behind.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib/salvage-gitlinks.sh
source "$ROOT/scripts/lib/salvage-gitlinks.sh"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

new_repo() {
  local dir="$1"
  git init -q -b main "$dir"
  git -C "$dir" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
}
add_nested_repo() {
  local dir="$1/.claude/worktrees/agent-x"
  mkdir -p "$dir"
  new_repo "$dir"
}

# 1. Only a gitlink → nothing staged afterwards (the #52 replay).
r="$TMP/only"; new_repo "$r"; add_nested_repo "$r"
( cd "$r" && git add -A 2>/dev/null && unstage_added_gitlinks )
if git -C "$r" diff --cached --quiet; then pass "gitlink-only → index empty"; else fail "gitlink-only → index empty"; fi

# 2. Gitlink + a real file → the file stays staged, the gitlink does not.
r="$TMP/mixed"; new_repo "$r"; add_nested_repo "$r"; printf 'x\n' > "$r/game.js"
( cd "$r" && git add -A 2>/dev/null && unstage_added_gitlinks )
staged="$(git -C "$r" diff --cached --name-only)"
[[ "$staged" == "game.js" ]] && pass "mixed → only game.js staged" || fail "mixed → only game.js staged (got: $staged)"

# 3. No gitlink → index untouched.
r="$TMP/plain"; new_repo "$r"; printf 'x\n' > "$r/a.txt"
( cd "$r" && git add -A && unstage_added_gitlinks )
[[ "$(git -C "$r" diff --cached --name-only)" == "a.txt" ]] && pass "plain → a.txt still staged" || fail "plain → a.txt still staged"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
```

- [ ] **Step 2: Run it and expect a failure.** Run `bash tests/run-salvage-gitlinks-tests.sh`.
  Expected: it fails because the source file does not exist.

- [ ] **Step 3: Implement** `scripts/lib/salvage-gitlinks.sh`:

```bash
#!/usr/bin/env bash
#
# salvage-gitlinks.sh — keep worktree gitlinks out of a salvage commit (#362).
#
# An agent that works in a `git worktree` (e.g. .claude/worktrees/agent-*)
# leaves only a gitlink (mode 160000) in the main checkout. `git add -A` stages
# it, and a salvage commit of it looks like a diff while carrying nothing: the
# repository it points at dies with the runner (game-wipfelkratzer#52, PR #71).
#
# unstage_added_gitlinks — removes from the index every entry ADDED with mode
# 160000. A pre-existing submodule whose pointer moved (160000 → 160000) is a
# real change and is left alone. Run inside the repo, after `git add`.
# Returns 0; git errors propagate.

unstage_added_gitlinks() {
  local line path
  while IFS= read -r line; do
    [[ "$line" == ":000000 160000 "* ]] || continue
    path="${line#*$'\t'}"
    git rm --cached -q -- "$path" >/dev/null
  done < <(git diff --cached --raw --no-abbrev)
}
```

- [ ] **Step 4: Run it and expect it to pass.** Run `bash tests/run-salvage-gitlinks-tests.sh` (3 passed)
  and `shellcheck -x -e SC1091 scripts/lib/salvage-gitlinks.sh tests/run-salvage-gitlinks-tests.sh`.

- [ ] **Step 5: Commit and push**: `feat(salvage): never stage a worktree gitlink (#362)`.

### Task 2: Emit the empty-run shape and refuse gitlink-only salvage

**Files:** `scripts/verify-or-recover-pr.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/verify-or-recover-pr.sh`
- Modify: `tests/run-script-tests.sh`, section `verify-or-recover-pr — make run status PR-aware` (~`:4327`)

- [ ] **Step 1: Write the failing tests.** Append them to the verify-or-recover section,
  before the "Missing required env" test:

```bash
# #362: empty-run shapes.
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main \
        PIPELINE_PRS_JSON='[]' BRANCH=main BRANCH_REMOTE_EXISTS=false BRANCH_AHEAD=false \
        WORKTREE_DIRTY=false)"
assert_contains "$out" 'empty-shape=no-branch'  "#38 replay: no branch, clean tree → no-branch"

out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main \
        PIPELINE_PRS_JSON='[]' BRANCH=ai/issue-42 BRANCH_REMOTE_EXISTS=false BRANCH_AHEAD=true \
        WORKTREE_DIRTY=false)"
assert_contains "$out" 'empty-shape=no-branch'  "branch never pushed → no-branch"

out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main \
        PIPELINE_PRS_JSON='[]' BRANCH=ai/issue-42 BRANCH_REMOTE_EXISTS=true BRANCH_AHEAD=false \
        WORKTREE_DIRTY=false)"
assert_contains "$out" 'empty-shape=no-commits' "pushed branch, zero commits → no-commits"

ctr_np="$(mktemp)"; : > "$ctr_np"
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main \
        PIPELINE_PRS_JSON='[]' BRANCH=ai/issue-42 BRANCH_REMOTE_EXISTS=true BRANCH_AHEAD=true \
        GH_RETRY_SLEEP_CMD=: GH_RETRY_NO_JITTER=1 \
        GH_MOCK_PR_CREATE_FAIL_TIMES=9 GH_MOCK_PR_CREATE_CTR="$ctr_np" \
        GH_MOCK_PR_CREATE_STDERR='not permitted to create or approve pull requests')"
assert_contains "$out" 'empty-shape=commits-no-pr' "commits but PR create failed → commits-no-pr"

out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main \
        PIPELINE_PRS_JSON='[]' BRANCH=main WORKTREE_DIRTY=true WORKTREE_GITLINK_ONLY=true SALVAGE_APPLY=0)"
assert_contains "$out" 'empty-shape=gitlink-only' "seam: gitlink-only salvage → gitlink-only"
assert_contains "$out" 'pr-present=false'         "  → no PR"
assert_not_contains "$out" 'pr create'            "  → never opens a salvage PR"

out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false \
        PIPELINE_PRS_JSON='[{"number":17,"isDraft":true,"headRefOid":"x","author":{"login":"github-actions[bot]"},"body":"Closes #42"}]')"
shape="$(printf '%s\n' "$out" | sed -n 's/^empty-shape=//p')"
assert_contains "$out" 'empty-shape='             "PR present → empty-shape emitted"
[[ -z "$shape" ]] && pass "PR present → empty-shape empty" || fail "PR present → empty-shape empty (got: $shape)"
out="$(verify_run env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=true)"
shape="$(printf '%s\n' "$out" | sed -n 's/^empty-shape=//p')"
assert_contains "$out" 'empty-shape='             "IS_ERROR=true → empty-shape emitted"
[[ -z "$shape" ]] && pass "IS_ERROR=true → empty-shape empty" || fail "IS_ERROR=true → empty-shape empty (got: $shape)"

# #362: #52 replay against a real repo. The only leftover is a nested repo
# under .claude/worktrees/, so salvage must commit nothing and open no PR.
gl_repo="$(mktemp -d)"; gl_remote="$(mktemp -d)"
git init -q --bare "$gl_remote"
git init -q -b main "$gl_repo"
git -C "$gl_repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$gl_repo" remote add origin "$gl_remote"
git -C "$gl_repo" push -q origin main
mkdir -p "$gl_repo/.claude/worktrees/agent-x"
git init -q -b main "$gl_repo/.claude/worktrees/agent-x"
git -C "$gl_repo/.claude/worktrees/agent-x" -c user.name=t -c user.email=t@t commit -q --allow-empty -m work
out="$(cd "$gl_repo" && verify_run env ISSUE_NUMBER=52 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main \
        PIPELINE_PRS_JSON='[]' SALVAGE_APPLY=1)"
assert_contains "$out" 'empty-shape=gitlink-only' "#52 replay (real git): gitlink-only"
assert_contains "$out" 'pr-present=false'         "#52 replay: no PR, so no ai:done"
assert_not_contains "$out" 'pr create'            "#52 replay: no salvage PR opened"
if git -C "$gl_remote" rev-parse -q --verify refs/heads/salvage/issue-52 >/dev/null; then
  fail "#52 replay: nothing pushed"; else pass "#52 replay: nothing pushed"; fi
rm -rf "$gl_repo" "$gl_remote"
```

Check against the existing `verify_run` helper (`tests/run-script-tests.sh:~4331`).
It runs with `PATH="$MOCKS:$PATH"`. If `git` is not mocked there, real git
runs, which the replay needs. If it is mocked, call the script directly in this
block with the same `GITHUB_OUTPUT` capture.

- [ ] **Step 2: Run the tests and expect them to fail.** Run `bash tests/run-script-tests.sh 2>&1 | grep -E '✗|passed'`.
  Expected: the new assertions fail (there is no `empty-shape` output, and the
  replay opens a salvage PR).

- [ ] **Step 3: Implement** in `scripts/verify-or-recover-pr.sh`:

  1. Header: document the new seam `WORKTREE_GITLINK_ONLY` and the output
     `empty-shape=<no-branch|no-commits|gitlink-only|salvage-failed|commits-no-pr|empty>`.
  2. Source the lib next to `gh-retry.sh`:

     ```bash
     # shellcheck source=scripts/lib/salvage-gitlinks.sh
     source "$HERE/lib/salvage-gitlinks.sh"
     ```

  3. Add a global next to `PR_NUMBER_OUT`: `EMPTY_SHAPE_OUT=''`. In `emit()`,
     append `empty-shape=%s` to the printf line, and
     `printf 'empty-shape=%s\n' "$EMPTY_SHAPE_OUT"` to the `GITHUB_OUTPUT` block.
  4. Replace `salvage_worktree` with this version. It returns 3 for "nothing but gitlinks":

     ```bash
     salvage_worktree() {
       local head="$1"
       if [[ -n "${WORKTREE_GITLINK_ONLY:-}" ]]; then
         [[ "$WORKTREE_GITLINK_ONLY" == "true" ]] && return 3
       fi
       salvage_apply_enabled || {
         printf 'salvage: not applying git writes (set SALVAGE_APPLY=1 to force)\n' >&2
         return 0
       }
       git checkout -b "$head" >/dev/null 2>&1 || git checkout "$head" >/dev/null 2>&1 || return 1
       git add -A || return 1
       unstage_added_gitlinks || return 1
       # #362: a worktree gitlink is never a result (game-wipfelkratzer#52).
       git diff --cached --quiet && return 3
       git -c user.name="${SALVAGE_AUTHOR_NAME:-github-actions[bot]}" \
           -c user.email="${SALVAGE_AUTHOR_EMAIL:-github-actions[bot]@users.noreply.github.com}" \
           commit -m "chore(salvage): uncommitted work from the run on #${ISSUE_NUMBER}" || return 1
       git push -u origin "$head" || return 1
     }
     ```

  5. In the "branch unusable" block, set the shapes:

     ```bash
     if [[ -z "$branch" || "$branch" == "HEAD" || "$branch" == "$default_branch" ]] \
        || ! remote_exists || ! branch_ahead; then
       if ! worktree_dirty; then
         if [[ -n "$branch" && "$branch" != "HEAD" && "$branch" != "$default_branch" ]] && remote_exists; then
           EMPTY_SHAPE_OUT='no-commits'
         else
           EMPTY_SHAPE_OUT='no-branch'
         fi
         emit false false false false
         exit 0
       fi

       salvage_branch="salvage/issue-${ISSUE_NUMBER}"
       salvage_rc=0
       salvage_worktree "$salvage_branch" || salvage_rc=$?
       if (( salvage_rc == 3 )); then
         EMPTY_SHAPE_OUT='gitlink-only'
         emit false false false false
         exit 0
       elif (( salvage_rc != 0 )); then
         EMPTY_SHAPE_OUT='salvage-failed'
         emit false false false false
         exit 0
       fi
       # … open_draft_pr unchanged; in its `*)` arm set EMPTY_SHAPE_OUT='commits-no-pr' before emit
     ```

  6. In step 4 ("Recover"), the `*)` arm sets `EMPTY_SHAPE_OUT='commits-no-pr'` before `emit false false false`.

- [ ] **Step 4: Run the tests and expect them to pass.** Run `bash tests/run-script-tests.sh` (all green) and
  `shellcheck -x -e SC1091 scripts/verify-or-recover-pr.sh`.

- [ ] **Step 5: Commit and push**: `feat(salvage): report the empty-run shape, refuse gitlink-only salvage (#362)`.
  After this first task passes, open the draft PR.

### Task 3: Name the shape in the run report

**Files:** `scripts/post-run-report.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/post-run-report.sh`. Edit the header env docs (~`:57`) and the `PR_PRESENT == false` branch (`:499-504`).
- Modify: `tests/run-script-tests.sh`, after the #100 block (~`:174`)

- [ ] **Step 1: Write the failing tests:**

```bash
# #362: the no-PR text names the empty-run shape.
out="$(PR_PRESENT=false EMPTY_SHAPE=no-branch render_only result-success-cheap.json)"
assert_contains "$out" 'LABELS: ai:failed'              "#38 replay: clean exit, no branch → ai:failed"
assert_contains "$out" 'no PR was opened — the agent never pushed a branch' "  → names no-branch"
out="$(PR_PRESENT=false EMPTY_SHAPE=no-commits render_only result-success-cheap.json)"
assert_contains "$out" 'has no commits ahead of the default branch' "no-commits sentence"
out="$(PR_PRESENT=false EMPTY_SHAPE=commits-no-pr render_only result-success-cheap.json)"
assert_contains "$out" 'has commits, but opening the PR failed'      "commits-no-pr sentence"
out="$(PR_PRESENT=false EMPTY_SHAPE=gitlink-only render_only result-success-cheap.json)"
assert_contains "$out" 'LABELS: ai:failed'              "#52 replay: gitlink-only → ai:failed, not ai:done"
assert_contains "$out" 'git worktree'                   "  → names the worktree cause"
out="$(PR_PRESENT=false EMPTY_SHAPE=salvage-failed render_only result-success-cheap.json)"
assert_contains "$out" 'salvaging it failed'            "salvage-failed sentence"
out="$(PR_PRESENT=false EMPTY_SHAPE='$(evil)' render_only result-success-cheap.json)"
assert_contains "$out" 'failed: run completed but no PR was opened' "unknown shape → generic text"
assert_not_contains "$out" 'evil'                        "  → unknown value never rendered"
# #40 replay: a timeout without a PR stays ai:failed (already #567; guarded here).
out="$(PR_PRESENT=false render_only result-agent-timeout.json)"
assert_contains "$out" 'LABELS: ai:failed'              "#40 replay: timeout, no PR → ai:failed"
```

- [ ] **Step 2: Run the tests and expect them to fail.** Run `bash tests/run-script-tests.sh 2>&1 | grep -E '✗|passed'`.

- [ ] **Step 3: Implement.** Document `EMPTY_SHAPE` in the header env list as
  "verify-or-recover-pr.sh's empty-shape (#362). Post-agent evidence; selects
  explanatory text only, never the grade." Initialise
  `EMPTY_SHAPE="${EMPTY_SHAPE:-}"` beside `SALVAGED` (`:126`). Add this helper
  near the other helpers:

```bash
# empty_shape_sentence <shape> — #362. Allowlisted; an unknown value prints nothing.
empty_shape_sentence() {
  case "$1" in
    no-branch)      printf 'the agent never pushed a branch' ;;
    no-commits)     printf "the agent's branch has no commits ahead of the default branch" ;;
    commits-no-pr)  printf "the agent's branch has commits, but opening the PR failed" ;;
    gitlink-only)   printf 'the only leftover was a git worktree link (mode 160000) — the work stayed in a worktree and was lost with the runner' ;;
    salvage-failed) printf 'uncommitted work was left behind and salvaging it failed' ;;
  esac
}
```

Replace the `PR_PRESENT == false` branch body with:

```bash
  STATUS_EMOJI=':x:'
  STATUS_TEXT='failed: run completed but no PR was opened'
  shape_sentence="$(empty_shape_sentence "$EMPTY_SHAPE")"
  [[ -n "$shape_sentence" ]] && STATUS_TEXT+=" — ${shape_sentence}"
  STATUS_LABEL='ai:failed'
```

- [ ] **Step 4: Run the tests and expect them to pass.** Run `bash tests/run-script-tests.sh`,
  `bash tests/run-run-report-golden-tests.sh` (the goldens must be unchanged,
  because no golden sets `EMPTY_SHAPE`), and `shellcheck -x -e SC1091 scripts/post-run-report.sh`.

- [ ] **Step 5: Commit and push**: `feat(report): name the empty-run shape in the no-PR status (#362)`.

### Task 4: Red gate job on a clean empty run

**Files:** `scripts/fail-gate-job.sh`, `tests/run-fail-gate-job-tests.sh`

- Create: `scripts/fail-gate-job.sh`
- Create: `tests/run-fail-gate-job-tests.sh`

- [ ] **Step 1: Write the failing test** `tests/run-fail-gate-job-tests.sh`:

```bash
#!/usr/bin/env bash
#
# run-fail-gate-job-tests.sh — Layer-1 tests for scripts/fail-gate-job.sh (#362).
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/fail-gate-job.sh"
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; }
run() { local ec=0 out; out="$(env "$@" bash "$SCRIPT" 2>&1)" || ec=$?; printf '%s\nEXIT=%s\n' "$out" "$ec"; }
expect() { [[ "$1" == *"$2"* ]] && pass "$3" || fail "$3 (got: $1)"; }

out="$(run OUTCOME=failed FAILURE_CLASS=task_failure FAILURE_PAUSES=false RETRY_DECISION=stop)"
expect "$out" '::error title=Implement failed::agent run failed (class=task_failure, retry=stop)' "failed → today's error"
expect "$out" 'EXIT=1' "failed → exit 1"

out="$(run OUTCOME=failed FAILURE_CLASS=out_of_credits FAILURE_PAUSES=true)"
expect "$out" '::warning title=Pipeline paused::out_of_credits' "pause → warning"
expect "$out" 'EXIT=1' "pause → still red"

out="$(run OUTCOME=success PR_FOUND=false EMPTY_SHAPE=no-branch)"
expect "$out" '::error title=Implement failed::run completed but no PR was opened (shape=no-branch)' "#38 replay → red with shape"
expect "$out" 'EXIT=1' "#38 replay → exit 1"

out="$(run OUTCOME=success PR_FOUND=false EMPTY_SHAPE='x y')"
expect "$out" '(shape=unknown)' "unknown shape → shape=unknown"

out="$(run OUTCOME=success PR_FOUND=true)"
expect "$out" 'EXIT=0' "success with PR → exit 0"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
```

- [ ] **Step 2: Run it and expect a failure** (the script is missing): `bash tests/run-fail-gate-job-tests.sh`.

- [ ] **Step 3: Implement** `scripts/fail-gate-job.sh`. The two `OUTCOME=failed`
  messages are moved verbatim from the workflow step (`agent-implement.yml:1700-1712`).

```bash
#!/usr/bin/env bash
#
# fail-gate-job.sh — implement_gate's last step: turn the run red when the
# agent run did not produce reviewable work (#439, #362).
#
# Env: OUTCOME (failed|success), FAILURE_CLASS, FAILURE_PAUSES (true|false),
#      RETRY_DECISION, PR_FOUND (the gate's own find_pr: true|false|empty),
#      EMPTY_SHAPE (verify-or-recover-pr.sh's empty-shape; text only).
# Exit: 1 when the run must be red, 0 otherwise.
set -euo pipefail
IFS=$'\n\t'

OUTCOME="${OUTCOME:-}"
PR_FOUND="${PR_FOUND:-}"

if [[ "$OUTCOME" == "failed" ]]; then
  # A pause class is not a failure of this issue (#517) — the run is still red,
  # because the dispatch did not do the work, but an ::error would read as
  # "this issue broke" while the cause is one alarm issue away.
  if [[ "${FAILURE_PAUSES:-}" == "true" ]]; then
    printf '::warning title=Pipeline paused::%s — the issue stays queued; see the pipeline-paused alarm\n' \
      "${FAILURE_CLASS:-}"
  else
    printf '::error title=Implement failed::agent run failed (class=%s, retry=%s); see the run report on the issue\n' \
      "${FAILURE_CLASS:-}" "${RETRY_DECISION:-none}"
  fi
  exit 1
fi

if [[ "$OUTCOME" == "success" && "$PR_FOUND" == "false" ]]; then
  # #362: a clean exit with no PR is ai:failed on the issue; the run must not
  # stay green (#38 looked fine in `gh run list` for exactly this reason).
  shape="${EMPTY_SHAPE:-}"
  [[ "$shape" =~ ^[a-z-]+$ ]] || shape='unknown'
  printf '::error title=Implement failed::run completed but no PR was opened (shape=%s); see the run report on the issue\n' "$shape"
  exit 1
fi
exit 0
```

  `EMPTY_SHAPE` unset reaches the regex as an empty string, fails it, and prints `shape=unknown`. That is fine.

- [ ] **Step 4: Run it and expect it to pass.** Run `bash tests/run-fail-gate-job-tests.sh` and `shellcheck -x -e SC1091 scripts/fail-gate-job.sh tests/run-fail-gate-job-tests.sh`.

- [ ] **Step 5: Commit and push**: `feat(gate): fail-gate-job.sh turns a no-PR run red (#362)`.

### Task 5: Wire it into the workflow and upload the session transcript

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-script-tests.sh`

- Modify: `.github/workflows/agent-implement.yml`
- Modify: `tests/run-script-tests.sh` (static wiring assertions, in the verify-or-recover section next to the #478 `verify_pr_block` check)

- [ ] **Step 1: Write the failing static tests:**

```bash
# #362: workflow wiring.
wf="$ROOT/.github/workflows/agent-implement.yml"
# shellcheck disable=SC2016  # literal GitHub Actions expressions
assert_contains "$(cat "$wf")" 'empty-shape:         ${{ steps.verify_pr.outputs.empty-shape }}' \
  "implement job exports empty-shape (#362)"
report_block="$(awk '/^      - name: Post run report$/{on=1;next} on&&/^      - name: /{on=0} on' "$wf")"
# shellcheck disable=SC2016
assert_contains "$report_block" 'EMPTY_SHAPE: ${{ needs.implement.outputs.empty-shape }}' \
  "Post run report receives EMPTY_SHAPE (#362)"
fail_block="$(awk '/^      - name: Fail the job when the agent run failed$/{on=1;next} on&&/^  [a-z_]+:$/{on=0} on' "$wf")"
assert_contains "$fail_block" "steps.find_pr.outputs.found == 'false'" "fail step also fires on a clean no-PR run (#362)"
assert_contains "$fail_block" 'scripts/fail-gate-job.sh'               "fail step runs fail-gate-job.sh (#362)"
transcript_block="$(awk '/^      - name: Upload Claude session transcript/{on=1;next} on&&/^      - name: /{on=0} on' "$wf")"
assert_contains "$transcript_block" 'always()'                    "transcript upload runs under always() (#362)"
assert_contains "$transcript_block" 'include-hidden-files: true'  "transcript upload includes ~/.claude (#362)"
assert_contains "$transcript_block" '.claude/projects/**/*.jsonl' "transcript upload path (#362)"
```

- [ ] **Step 2: Run the tests and expect them to fail.** Run `bash tests/run-script-tests.sh 2>&1 | grep -E '✗|passed'`.

- [ ] **Step 3: Implement** the following in `.github/workflows/agent-implement.yml`:

  1. In the implement job `outputs:`, directly under `salvaged:` (`:494`), add:
     `      empty-shape:         ${{ steps.verify_pr.outputs.empty-shape }}`
  2. Directly after the `Upload raw Claude output (diagnostics)` step (ends `:999`), add:

     ```yaml
      - name: Upload Claude session transcript (diagnostics)
        # #362: the raw-output upload above needs the agent step's
        # execution_file, which a step killed by its timeout-minutes never
        # writes (the action and the SDK runner both write it at the end).
        # The CLI's own session transcript is written as it goes, so a
        # timed-out run (#40) still leaves something to diagnose. Same
        # exposure as claude-raw-output: prompt + tool output, 7 days.
        if: ${{ always() && !inputs.stub-claude && (contains(fromJSON('["success","failure","cancelled"]'), steps.claude_run.outcome) || contains(fromJSON('["success","failure","cancelled"]'), steps.claude_sdk_run.outcome)) }}
        uses: actions/upload-artifact@ea165f8d65b6e75b540449e92b4886f43607fa02  # v4.6.2
        with:
          name: claude-session-transcript
          path: ~/.claude/projects/**/*.jsonl
          include-hidden-files: true
          if-no-files-found: ignore
          retention-days: 7
     ```

  3. In `Post run report` (`:1643`) env, after `SALVAGED:`, add:

     ```yaml
          # #362: text only — the grade stays on this job's own find_pr.
          EMPTY_SHAPE: ${{ needs.implement.outputs.empty-shape }}
     ```

  4. Replace the `Fail the job when the agent run failed` step's `if:` and `run:`, and extend its `env:`. Keep its comment block, and add one line to it:
     "#362: also red on a clean exit with no PR — the issue already says ai:failed."

     ```yaml
        if: ${{ always() && !inputs.stub-claude && (steps.outputs.outputs.outcome == 'failed' || (steps.outputs.outputs.outcome == 'success' && steps.find_pr.outputs.found == 'false')) }}
        env:
          OUTCOME: ${{ steps.outputs.outputs.outcome }}
          PR_FOUND: ${{ steps.find_pr.outputs.found }}
          EMPTY_SHAPE: ${{ needs.implement.outputs.empty-shape }}
          FAILURE_CLASS: ${{ steps.classify_failure.outputs.class }}
          FAILURE_PAUSES: ${{ steps.classify_failure.outputs.pause }}
          RETRY_DECISION: ${{ steps.retry.outputs.decision }}
        run: bash .claude-pipeline/scripts/fail-gate-job.sh
     ```

     Keep the existing comments on `FAILURE_PAUSES`. Delete the old inline
     `run: |` body, which now lives in `scripts/fail-gate-job.sh`.

- [ ] **Step 4: Run the checks and expect them to pass.** Run `bash tests/run-script-tests.sh`,
  `actionlint .github/workflows/agent-implement.yml`, and `bash tests/run-all.sh`.

- [ ] **Step 5: Commit and push**: `ci(implement): red run on no-PR, export empty-shape, upload session transcript (#362)`.

### Task 6: Contract bullets against background work and worktrees

**Files:** `commands/gh/implementation-contract.md`

- Modify: `commands/gh/implementation-contract.md`. This touches both
  "Turn budget discipline" lists: Code (`:97-112`) and Buildless (`:193-201`).

- [ ] **Step 1: Run a check that should fail.** Run `grep -c 'run_in_background' commands/gh/implementation-contract.md`.
  Expected: `0`.

- [ ] **Step 2: Add two bullets** to **both** lists, directly after the "Open the draft PR…" bullet. They sit inside the `--body "…"` string, so escape backticks as `\``:

```markdown
- **Do all work in your own main loop — nothing in the background.** No Bash
  \`run_in_background\`, no background subagent. The runner is torn down the
  moment your main loop ends, and whatever is still running dies with it:
  #38 ended green with zero commits after delegating the plan and exiting.
- **Work in the runner's checkout, not a \`git worktree\`.** The pipeline only
  sees the main checkout, where a worktree is a gitlink pointing at a
  directory that dies with the runner (game-wipfelkratzer#52 lost every commit
  that way).
```

- [ ] **Step 3: Verify.** `grep -c 'run_in_background' commands/gh/implementation-contract.md` prints `2`, and
  `grep -c 'not a \\\`git worktree\\\`' commands/gh/implementation-contract.md` prints `2`.

- [ ] **Step 4: Commit and push**: `docs(contract): forbid background work and git worktrees in implement runs (#362)`.

### Task 7: Full verification

**Files:** none (verification only)

- [ ] Run `bash tests/run-all.sh`. Every runner passes, including the two new ones.
- [ ] Run `actionlint` and `find scripts tests -type f -name '*.sh' | sort | xargs shellcheck -x -e SC1091`. Both must be clean.
- [ ] Update the PR description. List the tasks as done, and name the
  outstanding Layer-3 check: one sandbox run that hits `claude-timeout-minutes`
  must show a `claude-session-transcript` artifact.
