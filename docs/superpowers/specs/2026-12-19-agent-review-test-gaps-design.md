# agent-review: test gaps and the inline-bash waiver (#847)

Follow-up from the #739 reviews (PR #844). Five non-blocking findings on
`agent-review.yml` and the two scripts it introduced. This spec closes each.

## Goal

- Every gate outcome of `agent-review.yml` that stub mode can reach has a Layer-2 scenario.
- Every exit path of `check-review-exists.sh` and `find-pipeline-pr.sh`'s PR mode has a Layer-1 test.
- `agent-review.yml` has no inline bash over 5 lines for mirroring scripts.
- A failed CLI install leaves a mark on the PR, as it does in `agent-implement.yml`.

## Design

### 1. Mirror step → `scripts/mirror-local-scripts.sh`

The three identical "Mirror local scripts to .claude-pipeline (self-test mode)"
steps (`agent-review.yml:204-216`, `:426-438`, `:575-587`) become one script:

- `scripts/mirror-local-scripts.sh`, env-driven:
  - `SRC_ROOT` (default `.`)
  - `DEST` (default `.claude-pipeline`)
- It copies `scripts/` always. It copies `tests/mocks/` and `tests/fixtures/` only when they exist.
- Exit codes:
  - `0` copied.
  - `2` when `$SRC_ROOT/scripts` is missing. Fail fast: a mirror without scripts would make every later step fail with a confusing "file not found".

Each step becomes `run: bash scripts/mirror-local-scripts.sh`, a path relative
to the workspace root. It cannot be `.claude-pipeline/scripts/…`: this step is
what creates `.claude-pipeline/`. The relative path works because the step only
runs under `local-scripts: true`, where the checked-out repo is agent-workflow
itself.

The Layer-1 test lives in a new `tests/run-mirror-local-scripts-tests.sh`,
which `tests/run-all.sh` discovers automatically. It covers:

- a full copy
- `tests/mocks` absent
- `tests/fixtures` absent
- missing `scripts/` returns exit 2

### 2. Layer-2 scenarios in `agent-review.test.yml`

New callers, each with its own PR number (9107–9109; the header comment's
"9101–9106" becomes "9101–9109"):

| Caller | Lane | Verdict | Asserts |
|---|---|---|---|
| `call-lane-none` (9107) | neither opt-in | approve | `lane=none`, `verdict=approve`, ready ≠ true, merge ≠ true |
| `call-binding-mismatch` (9108) | human-merge | approve | `verdict=approve`, `ready=false`, `merge=false`, `outcome-label=ai:review-blocked` |
| `call-ai-merge-request-changes` (9109) | ai-merge | request_changes | `verdict=request_changes`, `ready=false`, `merge=false`, `outcome-label=ai:review-blocked` |

`verify-ai-merge-approve` also asserts `verdict=approve` and
`ready-attempted=true`. Line 662 runs `gh pr ready` before the merge.

Two seams make these assertions possible. Both are test-only and additive, in
the style of the existing `stub-*` inputs (`agent-review.yml:74-95`):

- **`stub-gate-pr-json` input.** When non-empty, the gate jobs' `Find the pipeline PR` step uses it instead of `stub-pr-json`. Without it a binding mismatch cannot happen in stub mode: both jobs read the same stub, so the head SHAs always agree.
- **`outcome-label` output.** Both gate jobs expose `verify_mock`'s `outcome-label`, and the workflow exposes it as human `||` ai. `verify-gh-mock-merge.sh` already computes it. `agent-implement.yml:425-432` is the precedent. Without it, "blocked" and "nothing ran" both read as `merge=false`.

The lane-`none` outcome is "the review comment is the whole outcome". Stub mode
posts no comment, so the scenario asserts only that no gate acted.

The self-mod-blocked path stays unreachable in stub mode
(`agent-review.yml:307-320`). It remains covered by reasoning only, as the
existing comment says.

### 3. `find-pipeline-pr.sh`: PR mode tells "not found" from "could not read"

Today `fetch_pr` (`find-pipeline-pr.sh:141-149`) ends in
`2>/dev/null || printf '{}'`, so an auth or network error reads as
`PR not found`. The new behaviour captures stderr:

- stderr contains `Could not resolve to a PullRequest` → `{}` → `reason=PR not found`, as now.
- any other failure → `found=false`, `reason=could not read PR #<n>: <first stderr line>`, exit 0.

Exit 0 is deliberate. In the gate jobs a non-zero exit would fail the job
before `post-auto-review-block.sh` runs, so nothing would be posted. With
`found=false` the gate's binding fails and the block is posted with a reason
that names the read failure. In the review job, the refusal step annotates it.

Issue mode is unchanged. Two new tests check that it emits `issue-number=42`
and an empty `reason=`.

### 4. `check-review-exists.sh`

- New test: exit 1 when the comment fetch fails. `EXISTING_COMMENTS` unset, `tests/mocks` on `PATH`, `GH_MOCK_FAIL_MAP` failing `pr view`.
- Header: a line saying the script is GitHub-only. It calls `gh pr view`, not `forge_pr_comments_json` (`scripts/lib/forge.sh:478`).

### 5. A trace when the CLI install fails

`agent-implement.yml:1912-1924` posts `ai:runner-blocked` through
`post-runner-block.sh` when the install fails. `agent-review.yml`'s review job
gets the same step, after `Install Claude Code CLI`:

- `if: failure() && steps.install_cli.outcome == 'failure'`
- `ISSUE_NUMBER` / `PR_NUMBER` come from `steps.find_pr.outputs`.
- `EXIT_CODE` comes from `steps.install_cli.outputs.exit-code`.
- `JOB_NAME: AI review (review-only rerun)`.

The step is not reachable under act, because stub mode skips the install.
`post-runner-block.sh` already has Layer-1 tests.

A failed *review* needs no new step. `review-pr.sh` exits 0 on every verdict and
posts `review_failed` itself (`review-pr.sh:71-75`). The gate then labels
`ai:review-failed`.

## Out of scope

- The other 12 copies of the mirror step: `agent-implement.yml` ×7, plus `issue-intake`, `chain-dispatch`, `pipeline-health`, `backlog-milestone` and `game-release`.
- Issue mode's `gh pr list … || printf '[]'` in `find-pipeline-pr.sh:81-86`, which swallows errors the same way.
