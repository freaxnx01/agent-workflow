# Grade empty ai-implement runs truthfully — design

**Issue:** #362 · **Status:** approved (quick mode, headless, 2026-12-18)

## What already ships

Most of the issue body is done. Re-proposing it would duplicate work:

- A clean exit with no PR is graded `ai:failed` with the text
  "failed: run completed but no PR was opened" (`scripts/post-run-report.sh:499-504`, #100).
  The #38 run was graded this way. The owner's first comment confirms it.
- A wall-clock timeout is detected and graded: `ai:failed` without a PR,
  `ai:partial` with one (`scripts/post-run-report.sh:478-495`,
  `scripts/detect-agent-timeout.sh`, #567). That covers #40 and the
  "a timeout sets no label" comment.
- The raw-output upload already runs under `always()`
  (`.github/workflows/agent-implement.yml:993`).

## What is still open

1. **The workflow run is green on an empty run.** `implement_gate`'s last step,
   "Fail the job when the agent run failed", fires only on `outcome == 'failed'`
   (`agent-implement.yml:1690`). `outcome` is derived from `.is_error` alone
   (`:1580-1588`). A clean exit with no PR has `is_error: false`, so the run is
   green while the issue says `ai:failed`. That green run is what misled the
   handoff note on #38.
2. **A gitlink-only salvage is graded success.** `salvage_worktree` runs
   `git add -A` and commits whatever is there (`scripts/verify-or-recover-pr.sh:146-158`).
   An agent working in a `git worktree` under `.claude/worktrees/` leaves only a
   mode-160000 gitlink in the main checkout. The salvage commits it, opens a PR,
   and the report says `success (salvaged …)` + `ai:done`
   (`post-run-report.sh:512-517`). That is game-wipfelkratzer#52 (PR #71).
3. **The failure text does not say which empty shape occurred.** "No branch",
   "branch without commits", "commits but the PR could not be opened" and
   "only a worktree gitlink" share one sentence.
4. **No transcript on a timeout.** The upload step needs the agent step's
   `execution_file` output (`agent-implement.yml:993`). The pinned
   `claude-code-base-action` writes `claude-execution-output.json` only after its
   loop ends or in its catch block (`src/run-claude-sdk.ts:214,222` at
   `b95ab06`). The SDK runner writes `OUTPUT_FILE` only at the end
   (`scripts/sdk-runner/run-agent-sdk.mjs:94`). A step killed by its
   `timeout-minutes` leaves neither file. The Claude Code CLI does write its
   session transcript incrementally, as `~/.claude/projects/<cwd-slug>/<session>.jsonl`.
   Both agent paths run the CLI.
5. **The contract does not name the two causes.** `commands/gh/implementation-contract.md`
   says nothing about background work (#38) or `git worktree` (#52).

## Design

### 1. Red run on a clean empty run

Extract the inline bash of "Fail the job when the agent run failed" into
`scripts/fail-gate-job.sh`. Widen its `if:` to:

```yaml
if: ${{ always() && !inputs.stub-claude && (steps.outputs.outputs.outcome == 'failed' || (steps.outputs.outputs.outcome == 'success' && steps.find_pr.outputs.found == 'false')) }}
```

The script keeps today's two messages for `OUTCOME=failed`: the pause warning and
the failure error. For `OUTCOME=success` with `PR_FOUND=false` it prints
`::error title=Implement failed::run completed but no PR was opened (shape=<shape>)`
and exits 1. `find_pr` is the gate's own lookup (#535), so the red run rests on
trusted evidence. `outcome` is not redefined, because `ai_review_ai_merge` keys on it.

### 2. Never salvage a gitlink

New `scripts/lib/salvage-gitlinks.sh` with `unstage_added_gitlinks`. After
`git add -A`, it removes from the index every entry *added* with mode 160000
(`git diff --cached --raw`, source mode `000000`, destination mode `160000`). A
pre-existing submodule whose pointer moved is left alone. `salvage_worktree`
calls it. If the index is then empty, salvage returns 3 ("nothing but
gitlinks") and commits nothing. With no PR, the gate's `find_pr` finds nothing,
and the report grades `ai:failed` through the existing #100 branch.

### 3. Name the empty-run shape

`verify-or-recover-pr.sh` emits a new output, `empty-shape`:

| Value | When |
|---|---|
| `no-branch` | branch empty / `HEAD` / the default branch, or not on the remote; worktree clean |
| `no-commits` | branch on the remote, zero commits ahead; worktree clean |
| `gitlink-only` | salvage found only added gitlinks |
| `salvage-failed` | salvage's checkout/commit/push failed |
| `commits-no-pr` | a branch (recovered or salvaged) exists, but opening the PR failed |
| empty | a PR exists, or `IS_ERROR=true` |

The implement job exports it as `empty-shape`, next to `salvaged`. The gate
passes it to `post-run-report.sh` as `EMPTY_SHAPE`. In the no-PR branch the report
appends one sentence:
`failed: run completed but no PR was opened — <sentence>`. The prefix stays,
because `tests/run-script-tests.sh:168,4514` and `commands/factory-advisor.md:51`
key on it. An unknown value adds nothing.

The shape is post-agent evidence (#535 / ADR-020). It only selects explanatory
text on a grade the gate already decided from its own `find_pr`, the same
trust level `SALVAGED` has today.

### 4. Upload the CLI session transcript

Add a step after "Upload raw Claude output", named
`Upload Claude session transcript (diagnostics)`:

- artifact `claude-session-transcript`
- path `~/.claude/projects/**/*.jsonl`
- `include-hidden-files: true`, because upload-artifact v4.4+ skips dot-directories by default
- `if-no-files-found: ignore`, `retention-days: 7`
- `if:` true when either Claude agent step actually ran (outcome `success`,
  `failure` or `cancelled`), under `always()` and `!inputs.stub-claude`

A step-level timeout marks the step `failure`, so the upload still runs.

### 5. Contract bullets

Add two bullets to both "Turn budget discipline" sections (Code and Buildless):

- no background work: no Bash `run_in_background`, no background subagent
- work in the runner's checkout, not a `git worktree`

## Out of scope

- **Push before the kill / recover a pushed branch after a timeout (#64 shape).**
  `verify_pr` needs a result file (`agent-implement.yml:1222`), which a killed
  step never writes. Recovery is prevention and salvage, which is #250's side.
  The issue body asks for the two to stay apart.
- **An `ai:timeout` label.** #567 already grades timeouts and names them in the
  report text.
- **The opencode path's transcript.** It has its own upload (`:1099`).

## Testing

- Layer 1: `tests/run-salvage-gitlinks-tests.sh` uses a real temp repo with a
  nested repo, the #52 replay.
- Layer 1: `verify-or-recover-pr` seam tests for every shape, plus one real-git
  gitlink-only run.
- Layer 1: `post-run-report` shape texts, plus replays of #38, #40 and #52.
- Layer 1: `tests/run-fail-gate-job-tests.sh`.
- Layer 1: static workflow assertions.
- Layer 3: one sandbox run that times out shows the `claude-session-transcript`
  artifact. This is manual and not part of the PR.
