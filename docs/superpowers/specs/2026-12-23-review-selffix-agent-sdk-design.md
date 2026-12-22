# AI review and self-fix through the Agent SDK (#1042)

> **Status: blocked on a human decision.** Written by `/enrich 1042 --headless`.
> Two [one-way doors](../../glossary.md#one-way-door) are open. Both decide when
> the pipeline spends API credit on review, see
> [Decisions needed](#decisions-needed). There is no implementation plan until
> both are answered. The rest of this design holds for either answer, except
> where it says otherwise.

## Intent

After #714 a repo without `CLAUDE_CODE_OAUTH_TOKEN` runs implement only: AI
review and self-fix are skipped and the PR goes to a human. The Max plan's
monthly API credit covers the Agent SDK but not the `claude` CLI (#752). Running
review and self-fix through the SDK runner lets such a repo keep the AI-review
and AI-merge lanes. The operator chose this port (option B of #714).

## Depends on

**#714 must land first.** It is open, and this design builds on its
`has-oauth-token` output, which is not on `main` yet. #713 (fall back to the
subscription when the credit is used up) touches the same implement steps.

## What exists today

- `review-pr.sh` calls `$AGENT_CMD <prompt-file> <result-file>` (`:483`) and
  validates the JSON verdict itself. `self-fix-pr.sh` calls
  `$FIX_AGENT_CMD <prompt-file>` inside its own checkout (`:160`). Both are
  existing seams, so neither script's verdict contract has to change.
- `agent-cmd-claude.sh` (review, no tool permissions) and
  `agent-cmd-claude-fix.sh` (edit tools) both run the `claude` CLI.
- `run-agent-sdk.mjs` writes the full log to `OUTPUT_FILE` and prints only a
  sanitized summary. It exits 2 when `MODEL`, `MAX_TURNS` or `ALLOWED_TOOLS` is
  empty, and 75 when the API refuses for billing.
- `ANTHROPIC_API_KEY` is declared by `agent-implement.yml` and the
  `claude-implement.yml` shim. `agent-review.yml` does not declare it.
- `review-model` defaults to `claude-opus-5` in both workflows, independent of
  the implement model.
- `docs/CONSUMER-SETUP.md` promises that "the API key only bills the implement
  step", and says purchased credit is spent once the monthly credit is used up.
- `tests/run-api-key-billing-tests.sh` allows the key in two steps of the
  `implement` job and flags it anywhere else.

## Decisions needed

### D1: a repo has both credentials. Which one pays for review and self-fix?

| Option | Effect |
|---|---|
| **a. The OAuth token wins (recommended)** | The key pays only when the run has no OAuth token. No existing repo's spend changes. |
| **b. The API key wins** | Same rule as the implement step. Every repo with both credentials moves its reviews from the subscription to the key. |

### D2: a repo has only the API key. Does review start on its own?

| Option | Effect |
|---|---|
| **a. Yes, when the repo has an `ai-review-*` flow enabled (recommended)** | This is what #1042 asks for. The flow setting is the switch. Reviews can spend purchased credit once the monthly credit is gone, and AI merge works again in such repos. |
| **b. Only with a new opt-in input** | No spend without an explicit yes, at the cost of a new `workflow_call` input on both workflows. |

## Goals

- Under the rule from D1/D2, review and self-fix run on the API key through the
  Agent SDK, never through the `claude` CLI.
- Verdicts, comments, markers, retry and self-fix iterations are the same on
  both runtimes.
- A step gets one Claude credential, never both.

## Non-goals

- Azure DevOps (`implement-azdo.sh`), Forgejo and the autopilot enrich lane.
- A new default `review-model`, or a spend cap.
- Falling back from the key to the subscription. That is #713, for implement.

## Approaches

| Option | Trade-off | Outcome |
|---|---|---|
| **1. New SDK wrappers behind the existing `AGENT_CMD` / `FIX_AGENT_CMD` seams** | `review-pr.sh` and `self-fix-loop.sh` keep their contract, and the runner stays the single SDK entry point | **Picked** |
| **2. Separate `.mjs` entry points for review and self-fix** | Would duplicate the diff handling, retry, validation, comment and marker logic in a second language | Rejected |
| **3. `claude` CLI with the API key** | Smallest change, but the monthly credit does not cover the CLI (#752) | Rejected |

## Design

### Wrappers

- `scripts/lib/agent-cmd-claude-sdk.sh <prompt-file> <result-file>`: runs the
  runner without tools, then writes the final result message's text from
  `OUTPUT_FILE` to `<result-file>`. The runner's stdout is not the reply.
- `scripts/lib/agent-cmd-claude-fix-sdk.sh <prompt-file>`: same tool allowlist
  as `agent-cmd-claude-fix.sh`, same log location.
- Both resolve the runner by absolute path (self-fix runs in another directory),
  apply `allowed_model_or_fallback`, and remove `CLAUDE_CODE_OAUTH_TOKEN` from
  the runner's environment.
- `OUTPUT_FILE` is created with `umask 077` in the runner's temp directory and is
  not uploaded.

### Runner

- A review needs a way to say "no tools". An unset `ALLOWED_TOOLS` stays an
  error, so a forgotten setting still fails. The builder picks the explicit form
  and checks which option of the pinned SDK version (0.3.336) turns tools off.
- `MODEL` stays required in the runner. `review-model: ''` means "the CLI's own
  default" today, so the wrapper must supply a defined model in that case.
- Turn budgets: the CLI wrappers set none, the runner requires one. The wrapper
  sets it high enough that `AGENT_TIMEOUT_SECONDS` (review) and the step timeout
  (self-fix) stay the real limits.
- Setting sources: the runner defaults to `project`, the CLI loads all. Keep
  `project`: a CI runner should not depend on user settings.

### Choosing the runtime

- One value per run, `review-runtime` = `cli`, `sdk` or `none`, computed in a
  tested script from the D1/D2 rule and #714's `has-oauth-token`.
- `self-fix-pr.sh` picks the SDK wrapper inside its `claude` branch. Setting
  `FIX_AGENT_CMD` for the whole step would bypass `AGENT` and break
  `agent: opencode` fixes.
- The self-fix step serves both the Claude re-review and an OpenCode fix. The
  OpenCode wrapper must not see `ANTHROPIC_API_KEY`.

### Workflows

- Both review jobs in `agent-implement.yml` and the review job in
  `agent-review.yml` set up Node and install the runner with `npm ci` when the
  runtime is `sdk`. The CLI install is needed only for `cli`.
- #714's job condition widens from "has an OAuth token" to "runtime is not
  `none`".
- `agent-review.yml` declares `ANTHROPIC_API_KEY`, `required: false`. A caller
  may forward it only once its pinned release declares it.
- The subprocess env scrub (#835) stays set on every step that gets the key.

### Billing refusal

Exit 75 from the runner means the credit is gone. `review-pr.sh` would treat it
as an unusable attempt, call again, and end in `review_failed`. Intended: no
second call, `review_failed` with a reason that names the credit. The PR then
waits for a human, as for any failed review.

### The billing invariant

`tests/run-api-key-billing-tests.sh` keeps its purpose and gets a longer
allowlist, by job and step name:

- `implement`: `Detect API key` and `Run Claude Agent SDK`, as today.
- Both review jobs: the review and self-fix steps, only when the key is gated on
  the `sdk` runtime and the OAuth token on `cli`.
- `agent-review.yml` comes under the same check.

The mutations `leak-review` and `leak-selffix` change from "the key is present"
to "the key is present without its gate". `leak-job-env` stays.

### Reports and docs

- #714's "AI review was skipped" note appears only when the runtime is `none`.
- `integration-status.sh`: `claude-api-key-only` no longer says that review is
  lost.
- The run report names the credential that paid for the review.
- `CONSUMER-SETUP.md`, the secret descriptions, ADR-001 §4 and `CHANGELOG.md`
  drop "the API key only bills the implement step".

## Testing

- Layer 1: both wrappers against a mock `node`, the runtime choice for every
  credential combination, exit 75 without a second call, OpenCode fix without
  the key, the invariant with its mutations, and the runner's no-tools form.
- Layer 2: a key-only case in both `*.test.yml` files.
- Layer 3: one key-only sandbox run with a `request_changes` verdict. Check in
  the Console that the "API credit (Max)" balance pays, not purchased credit.

## Left to the builder

Names of the new scripts and outputs, the explicit no-tools form, and the exact
turn budgets.
