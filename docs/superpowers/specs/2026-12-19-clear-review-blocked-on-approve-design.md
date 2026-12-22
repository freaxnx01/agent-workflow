# Clear `ai:review-blocked` when a later review approves — design

Issue: #846 (follow-up from the #739 whole-branch review, PR #844).

## Intent

`post-auto-review-block.sh` stamps `ai:review-blocked` (or `ai:review-failed`,
#490) on the issue whenever a gate refuses to promote the PR. Nothing ever takes
it off. Since #739 added the review-only re-run (`agent-review.yml`), a PR that
was blocked can be re-reviewed, approved and promoted, yet its issue keeps
saying "human action required". Watchers filtering on the label see work that
is no longer blocked.

Success: when a gate **promotes** a PR, the stale outcome label goes off the
originating issue. That applies in both `agent-review.yml` and
`agent-implement.yml`, and in both lanes.

## Goals

- The promote path in each of the four gates clears `ai:review-blocked` and
  `ai:review-failed` from the issue.
- The clear is a separate step that runs only when the promote step ran. It
  uses the promote step's own `if:`, so it inherits the verdict binding,
  coverage and envelope checks. "Approve on the current head" means exactly
  what promotion means.
- A failure to clear the label never fails the gate job. Promotion has already
  happened by then.

## Non-goals

- `ai:runner-blocked` (`post-runner-block.sh`). It is a different signal (the
  runner's toolchain), and the issue does not ask for it.
- Changes to `post-auto-review-block.sh`'s refusal logic.
- New `workflow_call` inputs.

## Anti-goals

- Clearing the label on an approve verdict that a later gate step refuses. One
  example is an AI-merge approve whose envelope fails, where the block step
  would re-add the label in the same run.

## Approaches

1. **A new script `scripts/clear-review-blocked.sh`, called from a new step
   after each promote step (chosen).** It is testable with the gh mock, keeps
   the YAML under the 5-line inline-bash cap, and runs with `github.token`
   (every gate job has `issues: write`).
2. Add a `--remove-label` line to each promote step's `run:` block. Rejected:
   two of the promote steps run with the App token, whose Issues permission is
   not guaranteed. A failure there would also fail the promote step itself.
3. Add a "clear" mode to `post-auto-review-block.sh`. Rejected: that script is
   the refusal-path command, so a mode would put two jobs in one script, behind
   a flag argument.

## Design

`scripts/clear-review-blocked.sh`:

- Env: `REPO` (required), `ISSUE_NUMBER` (empty → print a skip message and
  exit 0), `GH_TOKEN`.
- One unconditional
  `gh issue edit "$ISSUE_NUMBER" --repo "$REPO" --remove-label ai:review-blocked --remove-label ai:review-failed`.
  Removing a label the issue does not carry is a no-op. Both labels exist
  because `ensure-issue-labels.sh` creates them. The edit is unconditional, not
  read-then-remove, so the act gh mock (which returns nothing for `issue view`)
  still records the call.
- If `gh` fails: print `::warning::could not clear review-block labels on #N`
  plus the gh error, then exit 0.
- Exit codes: 0 always, except 2 when `REPO` is unset.

Workflow steps, `Clear stale review-block label`, placed right after each
promote step with that step's `if:` copied verbatim:

| Workflow | Job | Issue number |
|---|---|---|
| `agent-review.yml` | `gate_human_merge` | `needs.review.outputs.issue-number` |
| `agent-review.yml` | `gate_ai_merge` | `needs.review.outputs.issue-number` |
| `agent-implement.yml` | `ai_review_ai_merge_gate` | `inputs.issue-number` |
| `agent-implement.yml` | `ai_review_human_merge_gate` | `inputs.issue-number` |

`GH_TOKEN: ${{ github.token }}` in all four.

Test plumbing: `verify-gh-mock-merge.sh` gains a `cleared-labels` output. It is
built from `issue edit … --remove-label X` lines in the mock log, as a
comma-joined list of label names, empty when there are none. In
`agent-review.yml` it is exposed as a gate job output and as a test-only
workflow output `cleared-labels`, next to `ready-attempted`.
`agent-review.test.yml` asserts that `cleared-labels` contains
`ai:review-blocked` in `verify-approve` and `verify-ai-merge-approve`, and that
it is empty in `verify-request-changes`.

## Left to the builder

- Exact wording of the skip and warning messages.
- The order of the new Layer-1 cases within `tests/run-script-tests.sh`.
