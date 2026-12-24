# Agent token scoping: take the write token away from the agent step (#554, #535 R4)

Status: **approved** by the operator decisions on #554 of 2026-12-22 (B1: approach A;
B2: keep a read-only token; B3: contract and job-graph change accepted). The parts
marked *call* below were settled in the headless `/enrich` run of the same day.

## Intent

#535 moved the pipeline's *decisions* (verdict, merge envelope, labels) into gate jobs
the agent cannot reach. The agent's own *capabilities* are unchanged: the implement and
self-fix agents run with a write token, so a prompt-injected issue can make the agent
push to any unprotected branch, run `gh pr ready` / `gh pr merge --auto` on its own PR,
or leak a token that stays valid for up to an hour.

Goal: **no job that runs an agent in `agent-implement.yml` holds a write token or the
key to mint one.** Pushes, PR creation, PR comments and PR state changes happen in jobs
that run no agent.

Success: closes R4 for implement and self-fix, and unblocks `ai-review-ai-merge: true`
(game-rhyflitzer, #551).

### Non-goals

- R1–R3, R5, R6 of #535.
- Azure DevOps / Forgejo (`implement-azdo.sh`). Azure DevOps pipeline mode already
  separates the agent from the push (ADR-024).
- `agent-review.yml`, the standalone re-review. Its reviewer has no edit or push tools,
  but its job still holds `pull-requests: write`. Follow-up (*call*, A8).
- Rulesets (operator: "no rulesets for now").
- Stopping read-token exfiltration (accepted residual, B2).

### Anti-goals

- A token that is narrower on paper but still lets the agent merge or push.
- A design that needs consumer setup before it is safe. Consumers change nothing.

## Constraints

1. **A GitHub token cannot be scoped to one branch.** `contents: write` reaches every
   unprotected branch, so the agent gets no write token at all.
2. **Steps after an agent step are agent-reachable** (#535): the agent can plant hooks,
   edit scripts, alter `$HOME`. Writes need a separate job on a fresh checkout.
3. **A secret referenced by a job is in that job's runner process.** An agent with
   `sudo` on a hosted runner could read it. So the agent's jobs must not reference
   `PIPELINE_APP_PRIVATE_KEY` at all, not even to mint a read-only token.

## Approaches

- **A. Bundle hand-off to a push job. Chosen (B1).** Works the same for App and
  `GITHUB_TOKEN` consumers, with no consumer setup. Costs extra jobs.
- **B. A second, narrower App for the agent.** Rejected: per-consumer App, secrets and
  ruleset; a leak still yields a write token.
- **C. Rulesets only.** Rejected for now: rulesets cannot tell the agent from the gate
  when both use the same App.

## Design

### Job graph

```text
preflight ──> implement ──> push_work ──> implement_gate ──┬─> ai_review_ai_merge ────┐
(issues:w)    (agent, all   (App token,   (judges)         └─> ai_review_human_merge ─┤
              read-only)     no agent)                         (agent, all read-only) │
                                                                                      v
                                       ai_review_*_merge_gate <── publish_review (App token, no agent)
```

| Job | Runs an agent | Token |
|---|---|---|
| `preflight` (new) | no | `issues: write` |
| `implement` | **yes** | `contents`, `pull-requests`, `issues`: read |
| `push_work` (new) | no | fresh App token, else `GITHUB_TOKEN` with write |
| `implement_prefail`, `implement_gate` | no | unchanged |
| `ai_review_ai_merge`, `ai_review_human_merge` | **yes** | read only |
| `publish_review` (new) | no | fresh App token, else `GITHUB_TOKEN` with write |
| `ai_review_*_merge_gate` | no | unchanged |

**B3.** Only jobs are added. The `implement` job keeps its id and its display name.
Verified on 2026-12-22: 88 personal repos and 16 business repos were read, and none of
them requires a check named after a job of this workflow. Such a check could not work
anyway: the run is triggered by an issue event, so its checks never land on a PR head.

### `preflight`

`check-pipeline-pause.sh` and `check-attempt-cap.sh` write labels and comments, and
swallow a failed write. In a read-only job, parking and pause marking would fail
silently. Both move here. Outputs: `paused`, `proceed`, `attempt`. A failed preflight
skips `implement`, so `implement_prefail` must report that case too (#597).

### `implement`

- `permissions:` all `read`. No App mint, no reference to the App secrets.
- Agent steps get `GH_TOKEN: ${{ github.token }}` (read-only, B2). It lives as long as
  the job, so the one-hour App-token expiry (#974) no longer touches the agent.
- `persist-credentials: false` on every checkout.
- After the agent, `bundle-agent-work.sh` writes `work.bundle` (`base..tip`) and
  `result.json` (the closing message) to an artifact. `always()`: committed work
  survives an error, a turn limit and a timeout.
- Uncommitted work is salvaged only when the run ended without an error **and** nothing
  was committed. That is today's rule.

### `push_work`

`push-agent-work.sh` runs on a fresh checkout and never checks out the agent's tree.

1. Verify the bundle: size cap (100 MB), exactly one head with the expected ref name,
   `git bundle verify`, `fsck` on fetch, base is an ancestor. The base is `github.sha`,
   which the agent cannot influence.
2. Refuse a change under `.github/workflows/` unless `app-token-workflows-write`. The
   whole push is refused, the reason goes on the run report, and the bundle artifact is
   kept for 7 days.
3. Push to `ai/issue-<n>`. The pipeline picks the name, never the agent. If that branch
   exists with other work, push to `ai/issue-<n>-r<run>-<attempt>`. Never force.
4. Open the draft PR. Title and body reuse `lib/azdo-pr-text.sh`: agent text is
   stripped of control characters, `@` and `#<n>` are neutralised, and the pipeline
   appends `Closes #<n>`.

Every write uses a token minted in this job, after the agent has ended. This is the
push job #974 option 4 asks for.

### Review and self-fix

- `review-pr.sh` gets `COMMENT_OUT_DIR`: it writes the rendered comment to a file
  instead of posting it.
- `self-fix-loop.sh` gets `SELF_FIX_LOCAL=1`: one clone for the whole loop, each fix is
  a local commit, and each re-review reads a local diff against a merge base that was
  resolved before the first fix.
- `self-fix-pr.sh` loses its clone and push code, and with it the token in the remote URL.
- `publish_review` verifies the bundle against the PR head found before any agent ran,
  pushes it to the PR's branch, waits until the PR shows the new head, posts the
  comments in order, and posts the runner-blocked notice. Both merge gates need it.

The gates' verdict binding is unchanged and stays the backstop: if the push fails, the
PR head differs from the reviewed head and promotion is refused.

### Prompt contract

The GitHub prompt says: commit after every task, do not push, do not open a PR, end with
a closing message that becomes the PR description. Contract comments already on queued
issues say the opposite, and the prompt tells the agent that comments govern, so the
closing text overrides them explicitly.

## Failure modes

| Case | Result |
|---|---|
| Agent errors or hits the turn limit after commits | Draft PR with the finished tasks, run graded failed |
| Agent step or job timeout | Same after a step timeout. After a job timeout this relies on `always()` steps still running: unverified until the sandbox run covers it |
| Runner lost mid-run | All work lost. Worse than today, where pushed commits survived |
| Bundle invalid or oversized | No PR, reason on the report, `push_work` red |
| Plan edits workflow files without opt-in | Whole push refused, reason on the report |
| Self-fix push rejected (branch moved) | Gate refuses on the head mismatch |

## Residual risk

- The agent holds a read token for the job's lifetime (B2), and its model credential.
- Bundle content is untrusted code in a draft PR, exactly as today.
- Review comments and the post-self-fix verdict are still evidence from an
  agent-reachable job (#535). Unchanged.

## Testing

- **Layer 1:** `tests/run-agent-bundle-tests.sh` drives the three new scripts against
  local bare remotes. `tests/run-agent-isolation-tests.sh` asserts, with a mutator per
  rule, that agent jobs hold no write permission, mint no token, reference no App secret
  and persist no credentials, and that no push or PR-state script shares a job with an
  agent.
- **Layer 2:** `agent-implement.test.yml` runs `dry-run`, so both write jobs are skipped
  there. It proves the graph still resolves.
- **Layer 3:** one real run on the sandbox repo before the major tag moves: App consumer,
  `request_changes` with self-fix, and a private repo.

## Follow-ups (not in this change)

- #1026: closed by this change, since the agent no longer pushes. Confirm and close.
- Remove the then-unused `token_expired` class and `detect-token-expiry.sh`.
- The same split for `agent-review.yml`.
