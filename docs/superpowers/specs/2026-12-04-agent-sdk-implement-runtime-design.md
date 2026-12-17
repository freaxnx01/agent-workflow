# Agent SDK runtime for the Claude implement step (#752) — design

## Intent

#540 let a consumer set `ANTHROPIC_API_KEY` so the Claude implement step bills
API credit instead of the Max subscription. The Layer-3 test
(agent-action-sandbox#30, 2026-12-04) showed the key works, but the spend came
off **purchased** credit: `claude-code-base-action` runs the Claude Code CLI,
and the monthly Max API credit does not cover Claude Code.

Anthropic's
[API credits for Max, Ultra, and Team plans](https://platform.claude.com/docs/en/about-claude/api-credits-for-subscribers)
lists the credit as covering the Claude API, Managed Agents, **the Claude Agent
SDK** and the playground, and not Claude Code. A spike on 2026-12-04 confirmed
this on the real account: one `@anthropic-ai/claude-agent-sdk` 0.3.336 call with
the same key (`apiKeySource: ANTHROPIC_API_KEY`, $0.02) reduced the "API credit
(Max)" balance from 100.00 to 99.97 and left purchased credit at 9.55.

The goal: when a repo sets `ANTHROPIC_API_KEY`, the Claude implement step runs
through the real Agent SDK, so it spends the Max API credit first. Without the
key, nothing changes.

Decided with the operator (2026-12-04): the SDK path is selected
**automatically by the presence of the key**, with no separate switch.

## Goals

- With `ANTHROPIC_API_KEY` set, the implement step runs via the Agent SDK. The
  `claude-code-base-action` step does not run.
- Without it, the base action runs with `CLAUDE_CODE_OAUTH_TOKEN` exactly as
  before #540.
- The base action never receives `ANTHROPIC_API_KEY` again. The #540
  combination (base action plus key), which only spends purchased credit, is
  removed.
- The SDK path behaves like the base-action path for everything downstream:
  - same prompt file, model, turn budget, tool allowlist, wall-clock cap and
    `GH_TOKEN`;
  - project settings (`CLAUDE.md`) loaded;
  - same execution-log shape, so result adaptation, the artifact upload, the
    gate and the cost report keep working unchanged.
- Review and self-fix stay on the subscription.

## Non-goals

- Running review or self-fix through the SDK.
- Falling back to the subscription when the credit is exhausted (#713).
- The OpenCode lane and Azure DevOps.
- Showing the billing source in the report (#751).
- Disguising the CLI as the SDK (for example by setting
  `CLAUDE_CODE_ENTRYPOINT`). That would misrepresent the product to billing
  and is rejected outright.

## Design

### Runner script — `scripts/sdk-runner/`

The script lives under `scripts/` because the consumer job sparse-checks out
only `scripts`, `tests/mocks` and `tests/fixtures` into `.claude-pipeline/`
(`agent-implement.yml:567-570`).

- `package.json` and `package-lock.json` pin `@anthropic-ai/claude-agent-sdk`
  to an exact version (0.3.336 or newer at implementation time). The step
  installs it with `npm ci`, never with a floating version.
- `run-agent-sdk.mjs` reads its configuration from the environment:

  | Env var | Meaning |
  |---|---|
  | `PROMPT_FILE` | the agent prompt, same file the base action gets |
  | `MODEL` | from `steps.triage.outputs.model` |
  | `MAX_TURNS` | from `steps.triage_turns.outputs.turns` |
  | `ALLOWED_TOOLS` | comma list, same allowlist as the base action |
  | `OUTPUT_FILE` | where the execution log is written |

  It calls `query()` with these options:
  - `model`, `maxTurns` and `allowedTools` from the table above;
  - `cwd` set to the workspace;
  - `settingSources: ["project"]`, so the repo's `CLAUDE.md` and project
    settings load as they do for the CLI;
  - `systemPrompt: { type: "preset", preset: "claude_code" }`.
- Every message `query()` yields is collected and written to `OUTPUT_FILE` as
  one JSON array, the same shape the base action writes today. The adapt step
  already accepts arrays (`agent-implement.yml:1110-1115`).
- **Exit code:**
  - 0 when the final `result` message has `subtype: "success"` and
    `is_error: false`;
  - 1 otherwise, including when no `result` message arrives;
  - 2 on bad configuration (a missing env var).

  The log is written before exiting in every case, so a failed run stays
  diagnosable.
- The `query` function is injectable: the module exports
  `run({ query, env, writeFile })`. Tests pass a fake that yields fixed
  messages and never touch the network.

### Workflow — `agent-implement.yml`

- **`Detect API key`** (new, before the agent steps). It gets
  `ANTHROPIC_API_KEY` in its `env:` and writes `has-api-key=true|false` to
  `$GITHUB_OUTPUT`. It never echoes the value. This step is needed because a
  step's `if:` cannot reference `secrets.*`.
- **`Run Claude Code`** (existing, `id: claude_run`):
  - its `if:` gains `steps.api_key.outputs.has-api-key != 'true'`;
  - `anthropic_api_key` is removed;
  - `claude_code_oauth_token` goes back to plain
    `${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}`.
- **`Set up Node for Agent SDK`** (new, `actions/setup-node` pinned by SHA, Node
  22). Same gate as the SDK step.
- **`Run Claude Agent SDK`** (new, `id: claude_sdk_run`):
  - It runs under the same guard as `Run Claude Code`, but with
    `has-api-key == 'true'`.
  - It also takes the same `timeout-minutes`.
  - Its `env:` carries `ANTHROPIC_API_KEY`, `GH_TOKEN` (the App token or
    `github.token`, as today) and the runner variables above.
  - It runs `npm ci` in `.claude-pipeline/scripts/sdk-runner`, then the script.
  - It writes `execution_file=<path>` to `$GITHUB_OUTPUT` before running the
    script, so the path exists even when the script fails.
- **Consumers** of `steps.claude_run.outputs.execution_file`:
  - `Upload raw Claude output`: its `if:` and `path:` (lines 903 and 907);
  - `Adapt execution_file -> result.json`: its `if:` and `env:` (lines 1104
    and 1107).

  Each switches to
  `steps.claude_run.outputs.execution_file || steps.claude_sdk_run.outputs.execution_file`.
  The artifact keeps its name `claude-raw-output`.

The `ANTHROPIC_API_KEY` secret declaration from #540 stays in all three
workflows, along with the consumer-stub forwarding and the onboard script.
Only its use moves.

### Documentation

`docs/CONSUMER-SETUP.md`, in the `ANTHROPIC_API_KEY` section:

- With the key set, the implement step runs via the Claude Agent SDK and draws
  the Max plan's monthly API credit first. Anthropic spends included credits
  before purchased ones.
- When the included credit is used up, purchased credit is spent. Without a
  payment method or purchased credit, the run fails, and today it is
  classified as a failed run (#713).
- Review and self-fix stay on `CLAUDE_CODE_OAUTH_TOKEN`.
- To verify a run, check that the `init` object in `claude-raw-output` reports
  `apiKeySource: ANTHROPIC_API_KEY`, and that the Console shows the "API credit
  (Max)" balance going down.

## Testing

- **Layer 0:** `actionlint` and `shellcheck` stay green.
- **Layer 1, `node --test scripts/sdk-runner/`** with a fake `query`:
  1. The options passed to `query` match the env (model, `maxTurns` as a
     number, `allowedTools` split, `settingSources`, `systemPrompt` preset).
  2. All yielded messages land in `OUTPUT_FILE` as one JSON array.
  3. Exit codes:
     - 0 on a success result;
     - 1 on `is_error: true`;
     - 1 on a non-`success` subtype;
     - 1 when no result arrives;
     - 2 when `PROMPT_FILE` is missing.
  4. The log is written even when the fake throws mid-stream.
- **Layer 1, `tests/run-api-key-billing-tests.sh`** (updated). Each assertion
  is also run against a mutated copy, which must fail:
  1. `ANTHROPIC_API_KEY` reaches exactly two steps: `Detect API key` and `Run
     Claude Agent SDK`.
  2. `Run Claude Code` passes no `anthropic_api_key` and gates on
     `has-api-key != 'true'`.
  3. `Run Claude Agent SDK` gates on `has-api-key == 'true'`.
  4. No review or self-fix step references `ANTHROPIC_API_KEY`.
  5. Both consumers of `execution_file` read the `claude_sdk_run` fallback.
- **The `node --test` suite is wired into `tests/run-all.sh`**, so CI runs it.
- **Layer 3 (manual, operator):** in `agent-action-sandbox`, with the secret
  set and the stub pinned to the branch:
  - a small `agent:claude` issue opens a PR;
  - the `init` object in `claude-raw-output` shows
    `apiKeySource: ANTHROPIC_API_KEY`;
  - the Console's "API credit (Max)" balance goes down while purchased credit
    stays the same.

## Acceptance criteria

- Without the secret, the base-action path runs with the OAuth token only, and
  existing tests stay green.
- With the secret, the SDK step runs and the base action is skipped.
- The base action never receives `ANTHROPIC_API_KEY`. Review and self-fix never
  receive it either. Both are enforced by a test.
- The SDK step's execution log flows through the existing artifact upload,
  result adaptation, gate and cost report with no new adapter.
- The runner script is unit-tested with a fake `query`, and the test runs in
  CI.
- `docs/CONSUMER-SETUP.md` describes the SDK path, the credit order, and how to
  verify it.

## Risks

- **Behavioural drift between the SDK and the CLI.** The SDK bundles the same
  agent loop, but its defaults differ: no settings sources and a minimal
  system prompt unless set. The design sets both explicitly. The Layer-3 run
  is the proof.
- **SDK API churn.** The version is pinned by lockfile. Upgrades are deliberate,
  like the base-action SHA pin.
- **Silent spend once the credit is gone.** The included credit is spent first,
  then purchased credit. An account without a payment method stops at zero
  and the run fails, which the docs state.
- **Runner prerequisites.** Self-hosted runners need network access to the npm
  registry for `npm ci`. `setup-node` provides Node itself.
