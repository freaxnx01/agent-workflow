# Default-branch push guard — implementation plan (#743)

> **For agentic workers:** implement task by task, TDD (failing test first), commit and
> push after every task. Spec: `docs/superpowers/specs/2026-12-19-default-branch-push-guard-design.md`.

**Goal:** an `ai-implement` run never moves the consumer's default branch. A re-dispatch
continues on the open pipeline PR's branch, and a bypass fails the run instead of
reporting success.

**Architecture:** two new scripts and one prompt change, wired into
`agent-implement.yml`:

- `scripts/prepare-agent-branch.sh` runs before any agent step. It checks out the
  open PR's branch or a fresh `ai/issue-<N>-<run-id>` branch, installs a pre-push hook
  that refuses the default branch, and records the remote default SHA.
- `build-agent-prompt.sh` names that branch in the GitHub closing text.
- `scripts/check-default-branch-untouched.sh` runs after the agent. It fails the job
  when the remote default branch moved to a commit only this run can have made.

**Global constraints:**

- Bash prelude `set -euo pipefail` + `IFS=$'\n\t'`. Quote every expansion. Use
  `printf`, not `echo`.
- Exit codes: 0 ok, 1 guard tripped, 2 required env missing.
- No network in tests: `origin` is a local bare repo made with `git init --bare` under
  `mktemp -d`. `gh` is never called. `find-pipeline-pr.sh` is fed through its existing
  `PIPELINE_PRS_JSON` seam.
- Inline YAML bash ≤5 lines. Workflow steps are one `run: bash .claude-pipeline/scripts/…` line.
- Azure DevOps prompt texts stay byte-identical.
- `shellcheck -x -e SC1091` and `actionlint` must pass.

---

### Task 1: `prepare-agent-branch.sh` — branch selection

**Files:** `scripts/prepare-agent-branch.sh`, `tests/run-prepare-agent-branch-tests.sh`

**Interface:**

- **Env:** `ISSUE_NUMBER` (required), `DEFAULT_BRANCH` (required), `RUN_ID` (default
  `${GITHUB_RUN_ID:-local}`), `REPO`, `AUTHOR_ALLOWLIST`, `GH_TOKEN`,
  `PIPELINE_PRS_JSON` (test seam, passed through to `find-pipeline-pr.sh`).
- **Output** (`$GITHUB_OUTPUT` when set, and always to stdout as `key=value` lines):
  `branch=`, `pr-number=`, `default-sha=`.
- **Behaviour:**
  - Run `bash "$HERE/find-pipeline-pr.sh"` with `GITHUB_OUTPUT` pointed at a
    `mktemp` file, then read `found`, `head-ref` and `pr-number` from that file.
  - If `found=true` and `head-ref` is non-empty and not the default branch:
    `git fetch origin "+refs/heads/$ref:refs/remotes/origin/$ref"`, then
    `git checkout -B "$ref" "origin/$ref"`.
  - Otherwise, or when the fetch or checkout fails (print `::warning::` with the
    reason), run `git checkout -b "ai/issue-${ISSUE_NUMBER}-${RUN_ID}"` and set
    `pr-number` to empty.
  - `default-sha`: `git ls-remote origin "refs/heads/$DEFAULT_BRANCH" | cut -f1`.
    Empty is allowed, and Task 3's tripwire skips when it is empty.
  - Missing `ISSUE_NUMBER` or `DEFAULT_BRANCH` → exit 2.

**Step 1 — Write the failing test.** Create `tests/run-prepare-agent-branch-tests.sh`
using the same `pass` / `fail` / `assert_equals` / `assert_contains` helpers as
`tests/run-build-agent-prompt-tests.sh`:

```bash
#!/usr/bin/env bash
# run-prepare-agent-branch-tests.sh — Layer-1 tests for scripts/prepare-agent-branch.sh (#743).
# A re-dispatched run committed on the checked-out default branch and pushed it.
# These pin: the agent never starts on the default branch, and a re-dispatch with an
# open pipeline PR starts on that PR's head branch.
set -euo pipefail
IFS=$'\n\t'
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../scripts/prepare-agent-branch.sh"
PASS=0; FAIL=0; FAIL_NAMES=()
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); printf '  ✗ %s\n' "$1"; [[ -n "${2:-}" ]] && printf '    %s\n' "$2"; }
assert_equals() { if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3" "expected '$2' got '$1'"; fi; }
assert_contains() { if [[ "$1" == *"$2"* ]]; then pass "$3"; else fail "$3" "missing: $2"; fi; }

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL="$tmp/gitconfig"
git config --global user.name t; git config --global user.email t@t
git config --global init.defaultBranch main

# Fresh origin (bare) + clone on main, optionally with a PR branch on origin.
make_repo() {
  local name="$1"
  git init -q --bare "$tmp/$name.git"
  git clone -q "$tmp/$name.git" "$tmp/$name" 2>/dev/null
  ( cd "$tmp/$name" && git commit -q --allow-empty -m init && git push -q origin main )
}
prs_json() {  # $1 = head ref
  printf '[{"number":1297,"isDraft":true,"headRefOid":"x","headRefName":"%s","author":{"login":"github-actions[bot]"},"closingIssuesReferences":[{"number":1284,"repository":{"name":"r","owner":{"login":"o"}}}]}]' "$1"
}
run_prepare() {  # $1 = repo dir; remaining = env assignments
  local dir="$1"; shift
  ( cd "$dir" && env ISSUE_NUMBER=1284 DEFAULT_BRANCH=main RUN_ID=42 REPO=o/r \
      GITHUB_OUTPUT="$tmp/out" "$@" bash "$SCRIPT" )
}

printf '\n── fresh branch when no PR is open ──\n'
make_repo fresh
: > "$tmp/out"
run_prepare "$tmp/fresh" PIPELINE_PRS_JSON='[]' >/dev/null
assert_equals "$(git -C "$tmp/fresh" rev-parse --abbrev-ref HEAD)" "ai/issue-1284-42" "HEAD is a fresh run branch"
assert_contains "$(cat "$tmp/out")" "branch=ai/issue-1284-42" "branch output"
assert_contains "$(cat "$tmp/out")" "pr-number=" "pr-number output present"
assert_contains "$(cat "$tmp/out")" "default-sha=$(git -C "$tmp/fresh" rev-parse origin/main)" "default-sha recorded"

printf '\n── existing PR branch is continued ──\n'
make_repo reuse
( cd "$tmp/reuse" && git switch -q -c fix/1284-x && git commit -q --allow-empty -m wip \
  && git push -q origin fix/1284-x && git switch -q main && git branch -q -D fix/1284-x )
: > "$tmp/out"
run_prepare "$tmp/reuse" PIPELINE_PRS_JSON="$(prs_json fix/1284-x)" >/dev/null
assert_equals "$(git -C "$tmp/reuse" rev-parse --abbrev-ref HEAD)" "fix/1284-x" "HEAD is the PR head branch"
assert_equals "$(git -C "$tmp/reuse" log -1 --format=%s)" "wip" "PR branch tip checked out"
assert_contains "$(cat "$tmp/out")" "pr-number=1297" "pr-number output"

printf '\n── PR branch missing on origin falls back to a fresh branch ──\n'
make_repo gone
: > "$tmp/out"
run_prepare "$tmp/gone" PIPELINE_PRS_JSON="$(prs_json fix/deleted)" >/dev/null 2>&1
assert_equals "$(git -C "$tmp/gone" rev-parse --abbrev-ref HEAD)" "ai/issue-1284-42" "fallback branch"

printf '\n── missing env exits 2 ──\n'
rc=0; ( cd "$tmp/fresh" && env -u ISSUE_NUMBER DEFAULT_BRANCH=main bash "$SCRIPT" ) >/dev/null 2>&1 || rc=$?
assert_equals "$rc" "2" "exit 2 without ISSUE_NUMBER"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 )) || { printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; }
```

**Step 2 — Run it and watch it fail:** `bash tests/run-prepare-agent-branch-tests.sh`.
It should fail because the script does not exist.

**Step 3 — Implement.** Write `scripts/prepare-agent-branch.sh` with a header comment
explaining #743 (measured cause, why the run id is in the branch name), keeping
functions small: `find_open_pr`, `checkout_pr_branch`, `checkout_fresh_branch`,
`record_default_sha`, `emit`. If `find-pipeline-pr.sh` refuses the
`PIPELINE_PRS_JSON` fixture shape, read its fixture parsing and match it (see
`agent-implement.yml:1838` for the shape the stub uses). Do not change the finder.

**Step 4 — Run it and watch it pass.** Then run `bash tests/run-all.sh`.

**Step 5 — Commit and push:** `fix(pipeline): start implement runs on a non-default branch (#743)`.

---

### Task 2: pre-push hook refusing the default branch

**Files:** `scripts/prepare-agent-branch.sh`, `tests/run-prepare-agent-branch-tests.sh`

**Interface:** `prepare-agent-branch.sh` additionally writes
`$(git rev-parse --git-dir)/hooks/pre-push` (mode 0755) when
`git config core.hooksPath` is empty. The hook reads stdin lines
`<local-ref> <local-sha> <remote-ref> <remote-sha>`. If any `remote-ref` equals
`refs/heads/<default>`, it prints
`pre-push: refusing to push to the default branch '<default>' from an ai-implement run (#743) — push your work branch instead`
to stderr and exits 1. Otherwise it exits 0. The default-branch name is baked into the
hook at write time.

When `core.hooksPath` is set, the script writes nothing and prints
`::notice::core.hooksPath is set — default-branch pre-push hook not installed; the post-run tripwire still applies`.

**Step 1 — Write the failing tests.** Append these to
`tests/run-prepare-agent-branch-tests.sh`, before the summary:

```bash
printf '\n── pre-push hook refuses the default branch ──\n'
make_repo hook
run_prepare "$tmp/hook" PIPELINE_PRS_JSON='[]' >/dev/null
( cd "$tmp/hook" && git commit -q --allow-empty -m agent-work )
rc=0; git -C "$tmp/hook" push -q origin HEAD:main 2>"$tmp/err" || rc=$?
assert_equals "$rc" "1" "push to main refused"
assert_contains "$(cat "$tmp/err")" "refusing to push to the default branch 'main'" "refusal message"
assert_equals "$(git -C "$tmp/hook" ls-remote origin refs/heads/main | cut -f1)" \
  "$(git -C "$tmp/hook" rev-parse origin/main)" "origin main unchanged"
rc=0; git -C "$tmp/hook" push -q -u origin HEAD 2>/dev/null || rc=$?
assert_equals "$rc" "0" "push of the work branch allowed"

printf '\n── core.hooksPath set: no hook written ──\n'
make_repo hookspath
git -C "$tmp/hookspath" config core.hooksPath .husky
run_prepare "$tmp/hookspath" PIPELINE_PRS_JSON='[]' >"$tmp/stdout"
[[ ! -e "$tmp/hookspath/.git/hooks/pre-push" ]] && pass "no pre-push written" || fail "no pre-push written"
assert_contains "$(cat "$tmp/stdout")" "core.hooksPath is set" "notice printed"
```

**Step 2 — Run them and watch them fail.**

**Step 3 — Implement** `install_pre_push_hook` in the script. Write the hook with
`printf` from a heredoc. Use `#!/usr/bin/env bash` and the strict prelude inside the
hook.

**Step 4 — Run them and watch them pass.** Run `tests/run-all.sh` as well.

**Step 5 — Commit and push:** `fix(pipeline): refuse default-branch pushes from the implement runner (#743)`.

---

### Task 3: post-agent tripwire `check-default-branch-untouched.sh`

**Files:** `scripts/check-default-branch-untouched.sh`, `tests/run-check-default-branch-untouched-tests.sh`

**Interface:**

- **Env:** `DEFAULT_BRANCH` (required), `DEFAULT_SHA_BEFORE` (empty → print a notice
  and exit 0).
- **Behaviour:** `now=$(git ls-remote origin "refs/heads/$DEFAULT_BRANCH" | cut -f1)`.
  Never fetch.
  - `now == before` → print `default branch untouched` and exit 0.
  - `now != before` and `git cat-file -e "${now}^{commit}"` succeeds → the run made it.
    Print `::error title=Run pushed to the default branch::<default> moved <before>..<now> during this run (#743)`,
    append a `> [!CAUTION]` block to `$GITHUB_STEP_SUMMARY` when it is set, and
    exit 1.
  - Otherwise print `::notice::<default> moved during the run, but not by this run` and
    exit 0.

**Step 1 — Write the failing test.** Use the same helpers and `make_repo` as in Task 1.

```bash
#!/usr/bin/env bash
# run-check-default-branch-untouched-tests.sh — Layer-1 tests for the #743 tripwire.
set -euo pipefail
IFS=$'\n\t'
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../scripts/check-default-branch-untouched.sh"
PASS=0; FAIL=0; FAIL_NAMES=()
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); printf '  ✗ %s\n' "$1"; [[ -n "${2:-}" ]] && printf '    %s\n' "$2"; }
assert_equals() { if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3" "expected '$2' got '$1'"; fi; }
assert_contains() { if [[ "$1" == *"$2"* ]]; then pass "$3"; else fail "$3" "missing: $2"; fi; }
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL="$tmp/gitconfig"
git config --global user.name t; git config --global user.email t@t
git config --global init.defaultBranch main
git init -q --bare "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$tmp/run" 2>/dev/null
( cd "$tmp/run" && git commit -q --allow-empty -m init && git push -q origin main )
before="$(git -C "$tmp/run" rev-parse HEAD)"
check() { ( cd "$tmp/run" && env DEFAULT_BRANCH=main GITHUB_STEP_SUMMARY="$tmp/summary" "$@" bash "$SCRIPT" ); }

printf '\n── untouched ──\n'
rc=0; check DEFAULT_SHA_BEFORE="$before" >/dev/null || rc=$?
assert_equals "$rc" "0" "unchanged default passes"

printf '\n── foreign concurrent push passes ──\n'
git clone -q "$tmp/origin.git" "$tmp/human" 2>/dev/null
( cd "$tmp/human" && git commit -q --allow-empty -m human && git push -q origin main )
rc=0; out="$(check DEFAULT_SHA_BEFORE="$before")" || rc=$?
assert_equals "$rc" "0" "unknown new sha is not this run"
assert_contains "$out" "not by this run" "notice printed"

printf '\n── run-created push fails ──\n'
( cd "$tmp/run" && git pull -q --ff-only origin main && git commit -q --allow-empty -m agent \
  && git push -q origin main )
before2="$(git -C "$tmp/run" rev-parse HEAD~1)"
: > "$tmp/summary"
rc=0; out="$(check DEFAULT_SHA_BEFORE="$before2")" || rc=$?
assert_equals "$rc" "1" "run-created default move fails"
assert_contains "$out" "::error title=Run pushed to the default branch::" "error annotation"
assert_contains "$(cat "$tmp/summary")" "[!CAUTION]" "step summary written"

printf '\n── no recorded sha skips ──\n'
rc=0; check DEFAULT_SHA_BEFORE= >/dev/null || rc=$?
assert_equals "$rc" "0" "empty before-sha skips"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 )) || { printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; }
```

**Step 2 — Run it and watch it fail.**

**Step 3 — Implement** the script, with a header explaining #743 and the
"exists locally ⇒ made by this run" reasoning. The reasoning only holds because nothing
fetches between checkout and this step.

**Step 4 — Run it and watch it pass.** Run `tests/run-all.sh` as well.

**Step 5 — Commit and push:** `fix(pipeline): fail the run when it moved the default branch (#743)`.

---

### Task 4: prompt names the branch

**Files:** `scripts/build-agent-prompt.sh`, `tests/run-build-agent-prompt-tests.sh`

**Interface:** there are new optional env vars `AGENT_BRANCH`, `AGENT_PR_NUMBER` and
`DEFAULT_BRANCH`. They affect only the GitHub `else` branch at
`build-agent-prompt.sh:140-145`.

- **`AGENT_BRANCH` empty:** the current three-line text, unchanged.
- **`AGENT_BRANCH` set, `AGENT_PR_NUMBER` set:**

  ```text
  You are on branch `<b>`, the head of the open draft pull request #<pr> for this
  issue. Continue there: commit and push to this branch (`git push origin HEAD`).
  Do NOT open a new pull request -- update PR #<pr>'s description instead.
  Never push to the default branch `<default>`.
  ```

- **`AGENT_BRANCH` set, `AGENT_PR_NUMBER` empty:**

  ```text
  You are on branch `<b>`, created for this run. Commit there, push it with
  `git push -u origin HEAD`, and open a DRAFT pull request.
  The PR body MUST include "Closes #<n>" on its own line so the
  pipeline can link the PR back to this issue (find-pipeline-pr.sh
  searches for that exact phrase).
  Never push to the default branch `<default>`.
  ```

  When `DEFAULT_BRANCH` is empty, drop the backticked name: "Never push to the
  default branch."

Document the three vars in the header's optional-env list.

**Step 1 — Write the failing tests.** Add them to `tests/run-build-agent-prompt-tests.sh`,
reusing its existing `$tmp/issue.json` fixture and `build` helper. Assert the following:

- With `AGENT_BRANCH=fix/1284-x AGENT_PR_NUMBER=1297 DEFAULT_BRANCH=main`, the prompt
  contains `` You are on branch `fix/1284-x` ``,
  `Do NOT open a new pull request`, and `` Never push to the default branch `main` ``.
  It does not contain `open a DRAFT pull request`.
- With `AGENT_BRANCH=ai/issue-1284-42 DEFAULT_BRANCH=main`, the prompt contains
  `created for this run`, `Closes #` and `` Never push to the default branch `main` ``.
- With `AGENT_BRANCH` unset, the prompt contains the old line
  `Implement the change on a new branch and open a DRAFT pull request.` and does not
  contain `You are on branch`.
- With `PROMPT_FORGE=azdo AGENT_BRANCH=x`, the prompt does not contain
  `You are on branch`.

**Step 2 — Run them and watch them fail.** **Step 3 — Implement** as a small
`github_closing_text` function. **Step 4 — Run them and watch them pass**, along with
`tests/run-all.sh`.

**Step 5 — Commit and push:** `fix(pipeline): tell the agent which branch it is on (#743)`.

---

### Task 5: wire into `agent-implement.yml`

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-prepare-agent-branch-tests.sh`

**Modify:** `.github/workflows/agent-implement.yml`

**Step 1 — Write the failing wiring test.** Append to
`tests/run-prepare-agent-branch-tests.sh`:

```bash
printf '\n── workflow wiring ──\n'
WF="$HERE/../.github/workflows/agent-implement.yml"
line_of() { grep -n -F "$1" "$WF" | head -1 | cut -d: -f1; }
prep="$(line_of 'scripts/prepare-agent-branch.sh')"
fetch="$(line_of 'scripts/build-agent-prompt.sh')"
first_agent="$(line_of 'name: Run Claude Code')"
trip="$(line_of 'scripts/check-default-branch-untouched.sh')"
last_agent="$(line_of 'name: Run OpenCode')"
verify="$(line_of 'scripts/verify-or-recover-pr.sh')"
[[ -n "$prep" && "$prep" -lt "$fetch" && "$prep" -lt "$first_agent" ]] \
  && pass "prepare runs before prompt and agent" || fail "prepare runs before prompt and agent"
[[ -n "$trip" && "$trip" -gt "$last_agent" && "$trip" -lt "$verify" ]] \
  && pass "tripwire runs after agent, before verify" || fail "tripwire runs after agent, before verify"
grep -q 'AGENT_BRANCH: ${{ steps.agent_branch.outputs.branch }}' "$WF" \
  && pass "prompt step receives AGENT_BRANCH" || fail "prompt step receives AGENT_BRANCH"
```

**Step 2 — Run it and watch it fail.**

**Step 3 — Implement:**

- **New step "Put the agent on a work branch (#743)",** `id: agent_branch`, placed right
  after "Configure git identity for the agent's commits":
  - `if: ${{ !inputs.stub-claude }}`
  - env:
    - `ISSUE_NUMBER: ${{ inputs.issue-number }}`
    - `REPO: ${{ github.repository }}`
    - `DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}`
    - `RUN_ID: ${{ github.run_id }}`
    - `GH_TOKEN: ${{ steps.app_token.outputs.token || github.token }}`
    - `AUTHOR_ALLOWLIST: ${{ inputs.pipeline-author-allowlist }}`
  - `run: bash .claude-pipeline/scripts/prepare-agent-branch.sh`
  - A comment explaining #743 (the checkout leaves HEAD on the default branch).
- **"Fetch issue context" step:** add these to its env:
  - `AGENT_BRANCH: ${{ steps.agent_branch.outputs.branch }}`
  - `AGENT_PR_NUMBER: ${{ steps.agent_branch.outputs.pr-number }}`
  - `DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}`
- **New step "Fail if this run moved the default branch (#743)",** placed after "Upload
  raw OpenCode output (diagnostics)" and before the stub-run step / "Verify or recover
  PR":
  - `if: ${{ always() && steps.agent_branch.outputs.default-sha != '' }}`
  - env:
    - `DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}`
    - `DEFAULT_SHA_BEFORE: ${{ steps.agent_branch.outputs.default-sha }}`
  - `run: bash .claude-pipeline/scripts/check-default-branch-untouched.sh`

**Step 4 — Run the checks.** The wiring test must pass, then run:

- `actionlint .github/workflows/agent-implement.yml`
- `shellcheck -x -e SC1091` on the three scripts
- `bash tests/run-all.sh`

**Step 5 — Commit and push:** `ci(pipeline): wire the default-branch guard into implement runs (#743)`.

---

### Task 6: changelog and docs

**Files:** `CHANGELOG.md`, `docs/CONSUMER-SETUP.md`

- `CHANGELOG.md` `[Unreleased]` → `### Fixed`: "Implement runs no longer push to the
  consumer's default branch. The agent starts on the open pipeline PR's branch or a
  fresh `ai/issue-<N>-<run-id>` branch, a pre-push hook refuses the default branch, and
  a run that moved it anyway fails (#743)."
- `docs/CONSUMER-SETUP.md`: add a short note near the branch-protection recommendation.
  It should say that the runner installs a default-branch pre-push hook unless
  `core.hooksPath` is set, and that branch protection remains the only server-side
  guarantee.

Commit and push: `docs(pipeline): document the default-branch push guard (#743)`.

---

### Task 7: open the PR

**Files:** none (verification only)

Run `bash tests/run-all.sh` and `actionlint` one final time. Make sure the draft PR body
contains `Closes #743` and the TDD evidence (RED and GREEN commands with their output)
for Tasks 1–4.
