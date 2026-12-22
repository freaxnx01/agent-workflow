# AI review budget: 20 minutes in the GitHub pipeline (#707)

## Why

The AI review of PR #705 (diff 67,726 bytes, 15 files, five plan tasks) ended
`review_failed` twice: the first attempt used the whole 600 s budget and the
retry found it exhausted. The budget is `AGENT_TIMEOUT_SECONDS`, default 600 in
`scripts/review-pr.sh:121`, and no workflow sets it. A fully enriched multi-task
issue produces exactly the diff that needs a review most, and gets none.

## Goal

The GitHub review steps (first review and self-fix re-reviews) get a 20-minute
agent budget, and every wall-clock cap above them grows to match, so a job is
never cancelled on wall clock (the silent failure #384/#474 fixed).

## Non-goals

- Azure DevOps. `scripts/implement-azdo.sh:827` keeps the script default of
  600 s; its 240-minute job budget in `docs/AZDO-PIPELINE-SETUP.md` §11/§12.6
  stays correct.
- A consumer-facing input. GitHub Actions expressions have no arithmetic, so a
  `timeout-minutes` cap cannot be derived from an input; an input would let a
  consumer set a budget the job cap cannot hold.
- Changing the shared deadline between attempt and retry (#490). Its tests at
  `tests/run-script-tests.sh:1370-1386` stay as they are.

## Approaches

1. **Flat 20-minute budget set by the workflows (chosen).** `AGENT_TIMEOUT_SECONDS: 1200`
   in the env of every step that runs `review-pr.sh` (directly or through
   `self-fix-loop.sh`), job caps raised by 10 minutes. Small, fully bounded,
   leaves the script and AzDO untouched. A raised ceiling costs nothing on
   reviews that finish early.
2. **Scale with diff size inside `review-pr.sh`.** The job caps must still be
   sized for the maximum scaled value, so it buys nothing over (1) except a
   faster failure of a hung agent on a small diff — and it changes AzDO too.
3. **Separate retry budget.** Doubles the worst case, and the retry prompt
   ("your previous reply was not a single JSON object") is wrong after a
   timeout. Contradicts #490.

## Design

| Place | Today | After |
|---|---|---|
| `agent-implement.yml` "Run agent review" (×2) | unset → 600 s | `AGENT_TIMEOUT_SECONDS: 1200` |
| `agent-implement.yml` "Self-fix loop" (×2) | unset → 600 s | `AGENT_TIMEOUT_SECONDS: 1200` (inherited by `self-fix-loop.sh:233`'s re-review) |
| `agent-implement.yml` review jobs `ai_review_ai_merge`, `ai_review_human_merge` | `timeout-minutes: 45` | `55` |
| `agent-implement.yml` self-fix steps | `timeout-minutes: 30` | unchanged |
| `agent-review.yml` "Run agent review" | unset → 600 s | `AGENT_TIMEOUT_SECONDS: 1200` |
| `agent-review.yml` `review` job | `timeout-minutes: 20` | `30` |
| `scripts/review-pr.sh` default | 600 | unchanged |

Arithmetic, review jobs: review 20 min + 30 s SIGKILL grace + self-fix step 30
min + ~4 min setup/overhead = 55. Today it is 10 + 0.5 + 30 + ~4.5 = 45, so the
overhead allowance is unchanged. `agent-review.yml`: 20 + 0.5 + ~9.5 setup = 30
(today 10 + 10 = 20).

The 52/65-minute caps of `ai_review_ai_merge_gate` belong to the required-checks
wait in a separate job and are not affected.

Comments that hard-code "10 min" next to these caps
(`agent-implement.yml:1735`, `:2349`, `agent-review.yml:154`) are updated to
20 minutes. The test asserting the 45-minute cap
(`tests/run-script-tests.sh:1942`) changes with the requirement to 55, and new
wiring assertions pin the budget env on all five steps and the 30-minute
`agent-review.yml` cap.

## Left to the builder

Exact comment wording; placement of the env line within each step's `env:`.
