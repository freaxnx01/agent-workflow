# Self-fix re-review stamped with a stale head SHA (#738) — design

## Intent

After a self-fix push, the re-review must carry the SHA that the fix pushed.
Today it can carry the previous head, so the merge gate and bridge's merge card
read an approving verdict as belonging to an older commit and block the PR as
`review on older commit`.

## Cause (measured, not assumed)

PR #635 (issue #501), agent run `44324955601`, job "AI review, human merge",
2026-11-18 UTC.

| Time | Event | SHA |
|---|---|---|
| 14:40:33 | first review comment, marker `review-pr:ec27572…` | `ec27572` |
| 14:45:56 | commit `address self-review (iteration 1)` | `b6c797c` |
| 14:45:57.8 | loop log `fixed=true` (iteration 1 fix done) | |
| 14:53:13 | commit `address self-review (iteration 2)` | `4b9849f` |
| 14:53:14.9 | loop log `fixed=true` (iteration 2 fix done) | |
| 14:56:55 | second and last review comment, marker `review-pr:b6c797c…` | `b6c797c` |
| 14:56:55.9 | loop log `head-sha=b6c797ca…`, `iterations-used=2` | `b6c797c` |

- The loop's `head-sha` output is the value it handed to `review-pr.sh` as
  `HEAD_SHA` for the last re-review (`scripts/self-fix-loop.sh:166-178`, one
  variable `head_sha`). It is `b6c797c`, the commit that was already the PR head
  before iteration 2 pushed `4b9849f`. The read-back ran about one second after
  the push (`fixed=true` 14:53:14.9, the push-triggered run `44329236703` created
  14:53:16), and the workflow does not set `NEW_HEAD_SHA`, so the only source of
  that value is `forge_pr_head_sha` (`self-fix-loop.sh:168`), which on GitHub is
  `gh pr view --json headRefOid` (`scripts/lib/forge.sh:445`). The API returned
  the head from before the push.
- PR #635 holds exactly two `review-pr:` comments, `ec27572` and `b6c797c`;
  there is none for iteration 1's commit. `review-pr.sh` skips posting when a
  comment already carries the marker (`scripts/review-pr.sh:163`, `:244-251`),
  and the loop discards its stdout (`self-fix-loop.sh:179`, `>/dev/null`), so the
  skip leaves no trace in the log.
- Not measurable from the log: the SHA iteration 1 passed. The run log has no
  line for it, because the loop hides the re-review's stdout. Iteration 1
  receiving the stale `ec27572` is the inference that explains the missing
  comment, and the timing agrees (a real review takes about 3 minutes here,
  14:37:40 to 14:40:34 and 14:53:15 to 14:56:55; the gap between the two fix runs
  leaves room for none). Iteration 2's stale read is directly measured.
- Why the gate sees it: the loop's `head-sha` is job output
  `head-sha` (`agent-implement.yml:1721`, `:2308`) and is compared to the PR's
  actual head as `CLAIMED_HEAD_SHA` / `GATE_HEAD_SHA` (`:2139-2142`,
  `:2631-2634`).

`self-fix-pr.sh` already knows the right answer: it pushes with
`git push origin HEAD:$HEAD_REF` (`scripts/self-fix-pr.sh:173`) from a work
directory whose `HEAD` is the pushed commit. On Azure DevOps the checkout's
`HEAD` is the answer (`forge.sh:446`), so that path was never wrong.

## Goals

- The re-review after iteration *i* gets the SHA that iteration *i* pushed, on
  GitHub and Azure DevOps.
- A pushed SHA that cannot be determined aborts the iteration with the existing
  warning; the loop never reviews an unconfirmed head.
- The loop's `head-sha` output equals the PR head after the last iteration.
- The rule is written down: the reviewed SHA is the pushed SHA, never an API
  read-back.

## Non-goals

- The review-only re-run for an existing PR (#739), and the operator follow-up
  for #635 itself.
- Changing the ai-review marker format (ADR-022) or `review-pr.sh`.
- A new workflow input: the poll bound is an optional env var, not an input.

## Design

### 1. Report the pushed SHA through a file

`self-fix-loop.sh` creates a temp file per run and passes its path to `FIX_CMD`
as `SELF_FIX_SHA_FILE`, truncating it before each iteration. After a successful
push the fix command writes the pushed commit SHA into it (one line, `git
rev-parse HEAD` of the work directory). A file, not stdout, for the same reason
`SELF_FIX_STOP_FILE` is a file (`azdo-self-fix.sh:31`): the agent runs inside
that process tree and inherits its stdout, so a stdout line could be spoofed
by agent output and would have to be parsed out of everything else the fix
prints.

- `self-fix-pr.sh` writes the file only when it actually pushed (`SKIP_PUSH`
  not `1`), right after `git push`. With `SKIP_PUSH=1` it writes nothing: its
  `HEAD` is not the pushed commit then (Azure DevOps pipeline mode commits in
  the agent workspace and pushes later).
- `azdo-self-fix.sh` writes `git rev-parse HEAD` after `push_branch`
  succeeds. `require_pr_branch` has already refused a checkout that is off
  `HEAD_REF`, so `HEAD` is the pushed tip.

### 2. The loop takes `head_sha` from the file

In `self-fix-loop.sh`, after `FIX_CMD` succeeds the loop reads the file and
accepts the value only if it is 40 or 64 lowercase hex characters (the same shape
`review-pr.sh:180` accepts for the marker's `head_sha`). Anything else, empty
file included, calls `abort_iteration "pushed SHA unknown after fix" "$i"` and
stops. `head_sha` is set to the pushed SHA at once, so the `head-sha` output is
the real PR head even when the iteration aborts later.

### 3. Wait for the PR to show the pushed head

`review-pr.sh` reads the diff through `forge_pr_diff`, which on GitHub is
`gh pr diff` (`forge.sh:421`): the same asynchronous API view. Stamping the right
SHA on a diff read from the old head would pair a new SHA with old content,
which is worse than the present bug. So before the re-review the loop polls
`forge_pr_head_sha` until it equals the pushed SHA, at most
`SELF_FIX_HEAD_WAIT_SECONDS` (default 30), every `SELF_FIX_HEAD_POLL_SECONDS`
(default 3). On timeout: `abort_iteration "PR head did not reach the pushed
commit" "$i"`. The read-back is used only to confirm, never as the value to
review. On Azure DevOps the read-back is `git rev-parse HEAD`, equal to the
pushed SHA on the first look.

The `NEW_HEAD_SHA` test seam stays and now stands in for that read-back only.

### 4. Document the rule

An addendum to ADR-004 in `docs/DECISIONS.md`, and the header comments of
`self-fix-loop.sh`: the reviewed SHA is the pushed SHA, and the API read-back
only confirms.

## Testing

Layer 1 only (`tests/run-script-tests.sh`, `tests/run-azdo-review-tests.sh`):

- Loop: a `gh` stub on `PATH` whose `headRefOid` returns the previous SHA twice
  and then the pushed SHA — the re-review receives the pushed SHA (the review
  stub records `HEAD_SHA`). A read-back that never catches up aborts the
  iteration with the warning and `head-sha` equal to the pushed SHA.
- Loop: a fix command that writes no SHA, or a non-hex one, aborts the iteration
  with the existing warning and the review stub is never called.
- Loop: the `head-sha` output equals the last iteration's pushed SHA.
- `self-fix-pr.sh`: with a real local bare remote, the file holds the pushed
  `HEAD`; with `SKIP_PUSH=1` it stays empty.
- `azdo-self-fix.sh`: after a successful run the file holds the remote branch tip.

## Consequences

See the issue's `## Consequences`.
