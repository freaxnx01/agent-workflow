# Headless enrichment through the Agent SDK (#758) — design

## Intent

The autopilot lane (`scripts/autopilot.sh`) enriches each issue in a nested
`claude --print` session (`scripts/lib/agent-cmd-enrich.sh`). That bills the
Max subscription and is the main consumer of its 5-hour limit (#456).

The Max plan's monthly API credit covers the Claude Agent SDK but not Claude
Code (#752). The CLI with `ANTHROPIC_API_KEY` bills purchased credit instead
(agent-action-sandbox#30), so the unit strips the key
(`env -u ANTHROPIC_API_KEY` in `setup/agent-autopilot.service`).

Goal: an opt-in runtime that runs the same headless enrichment through
`@anthropic-ai/claude-agent-sdk`, so the lane draws the API credit. The CLI
path stays the default.

Decided with the operator (2026-12-05):

- Reuse `scripts/sdk-runner/run-agent-sdk.mjs` from #752; no second runner.
- Opt in per host with an `autopilot.conf` key, not per repo.
- The default model on the SDK path is `claude-sonnet-5` when `MODEL` is unset.

## Goals

1. `autopilot.conf` accepts `enrich_runtime=cli|sdk`. Default `cli`, which is
   byte-for-byte today's behaviour.
2. With `sdk`, the driver's default `ENRICH_CMD` becomes a new wrapper
   `scripts/lib/agent-cmd-enrich-sdk.sh`, with the same contract as
   `agent-cmd-enrich.sh`. An explicit `ENRICH_CMD` env still wins.
3. The wrapper runs `/enrich <N> --quick --headless [--accept-low]` through
   `run-agent-sdk.mjs` with user, project and local settings loaded, so the
   user-level `/enrich` command, `~/.claude/CLAUDE.md` and the enabled
   plugins (superpowers) are available, as they are to the CLI.
4. The API key reaches only the Node process. The unit keeps stripping
   `ANTHROPIC_API_KEY`; the key lives in `autopilot.env` as
   `AUTOPILOT_ANTHROPIC_API_KEY`, and the wrapper maps it to
   `ANTHROPIC_API_KEY` for the runner alone, with `CLAUDE_CODE_OAUTH_TOKEN`
   removed from that process.
5. A paused or unfunded API (org spend limit reached, credit too low) is not an
   enrichment failure: the runner exits `75`, the driver logs it, does **not**
   escalate the issue to `needs-human`, and ends the run.
6. With `sdk` selected, the driver refuses to start (exit `3`, before any
   write) when `node` or the runner's `node_modules` is missing, and (exit `4`)
   when `AUTOPILOT_ANTHROPIC_API_KEY` is unset. `--dry-run` skips the key and
   dependency checks but names the runtime.

## Non-goals

- Interactive `/enrich` in a Claude Code session (stays on the subscription).
- Implement, review, self-fix (#752 covers implement).
- Per-repo runtime selection, a per-issue cost cap (`maxBudgetUsd`), or cost
  totals in the driver log. The org spend limit is the cap; the runner's JSON
  log holds `total_cost_usd`.
- Changing the CLI wrapper or its tests.

## Design

### Runner — `scripts/sdk-runner/run-agent-sdk.mjs`

- New optional env `SETTING_SOURCES`: comma-separated subset of
  `user,project,local`. Unset or empty → `["project"]` (implement path
  unchanged). Any other token → exit `2` (bad configuration).
- New exit code `75` (EX_TEMPFAIL): the API refused for billing reasons. It is
  returned when any collected message is an assistant message with
  `error === "billing_error"`, or when the last result's `result` text matches
  `/usage limits|credit balance is too low/i`. Checked before the
  success/failure decision. Existing codes 0/1/2 keep their meaning.
- `stdout` stays the sanitized two-line summary; `OUTPUT_FILE` stays the full
  JSON array.

Implement-path impact: `SETTING_SOURCES` is never set there, so options are
identical; a billing refusal now exits `75` instead of `1`, and the workflow
step treats any non-zero exit as failure, as before.

### Wrapper — `scripts/lib/agent-cmd-enrich-sdk.sh`

Contract identical to `agent-cmd-enrich.sh`: `ENRICH_CMD <issue-number>`,
inherits the clone as cwd, `ENRICH_ACCEPT_LOW=1` appends `--accept-low`,
exit status is the session's, `2` on usage error. Steps:

1. Validate the issue number (`^[0-9]+$`), else exit `2`.
2. `MODEL="$(allowed_model_or_fallback "${MODEL:-claude-sonnet-5}")"`.
3. Require `AUTOPILOT_ANTHROPIC_API_KEY`; missing → message on stderr, exit `2`.
4. Write the prompt to `$log_dir/enrich-<n>.prompt`.
5. Run, as the last command:

   ```bash
   env -u CLAUDE_CODE_OAUTH_TOKEN \
     ANTHROPIC_API_KEY="$AUTOPILOT_ANTHROPIC_API_KEY" \
     PROMPT_FILE=… MODEL="$MODEL" MAX_TURNS="${ENRICH_MAX_TURNS:-300}" \
     ALLOWED_TOOLS='Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash' \
     SETTING_SOURCES=user,project,local \
     OUTPUT_FILE="$log_dir/enrich-<n>.json" \
     node "$RUNNER" > "$log_dir/enrich-<n>.log" 2>&1
   ```

   `RUNNER` defaults to `$ROOT/scripts/sdk-runner/run-agent-sdk.mjs` and is
   overridable via `ENRICH_SDK_RUNNER` (tests point it at a stub).

### Config — `scripts/lib/autopilot-config.sh`

New key `enrich_runtime`, values `cli` or `sdk`, else the usual
`error: <file>:<line>: enrich_runtime must be cli or sdk: <value>` and return
1. Sets `AUTOPILOT_ENRICH_RUNTIME` (default `cli`, reset on every load).

### Driver — `scripts/autopilot.sh`

- `ENRICH_CMD` resolution moves after config load: an env `ENRICH_CMD` wins;
  otherwise `cli` → `agent-cmd-enrich.sh`, `sdk` → `agent-cmd-enrich-sdk.sh`.
- `require_sdk_runtime` after config load, real runs only, when the runtime is
  `sdk` and `ENRICH_CMD` was not set by env: `node` on PATH and
  `scripts/sdk-runner/node_modules/@anthropic-ai/claude-agent-sdk` present,
  else `die … 3`; `AUTOPILOT_ANTHROPIC_API_KEY` non-empty, else `die … 4`.
- Dry run: each issue line names the runtime when it is `sdk`
  (`would: enrich headless via sdk, then dispatch`). With `cli` the dry-run
  lines are unchanged.
- In `process_issue`, `rc == 75` → log
  `skipped (API unavailable — spend limit or credit; not escalated)`, set
  `AUTOPILOT_STOP=1`, return 0. `main` breaks out of both loops when
  `AUTOPILOT_STOP` is 1. No label write for that issue.

### Unit and docs

- `setup/agent-autopilot.service`: comment only — the SDK runtime reads
  `AUTOPILOT_ANTHROPIC_API_KEY` from `autopilot.env`; the `env -u` stays.
- `setup/autopilot.conf.example`: documented, commented `#enrich_runtime=sdk`.
- `docs/AUTOPILOT.md`: a section "Enriching on the API credit (SDK runtime)":
  opt-in, `npm ci` in `scripts/sdk-runner`, the env var, the spend-limit
  behaviour, the model default, and that the Console shows the spend.

## Testing

- `scripts/sdk-runner/run-agent-sdk.test.mjs`: `SETTING_SOURCES` unset →
  `["project"]`; `user,project,local` → that array; `bogus` → exit 2 and no
  query; a `billing_error` assistant message → 75; a result text with "usage
  limits" → 75; an ordinary error result still → 1.
- `tests/run-agent-cmd-enrich-sdk-tests.sh` (new, discovered by
  `tests/run-all.sh`): a stub runner records env and the prompt file. Asserts
  the prompt, `--accept-low` only for `1`, `SETTING_SOURCES`, default model
  `claude-sonnet-5`, `MODEL` override, a `fable` model replaced, the key
  mapped, `CLAUDE_CODE_OAUTH_TOKEN` absent, missing key → 2, exit status
  passed through (incl. 75), usage errors.
- `tests/run-autopilot-config-tests.sh`: default `cli`, `sdk` accepted, a bad
  value rejected with its line.
- `tests/run-autopilot-driver-tests.sh`: `sdk` without the key → exit 4 and no
  `gh issue edit`; dry run names the runtime; `ENRICH_RC=75` → the skip line,
  no `issue edit`, and a second candidate is never enriched; `cli` default
  still runs the CLI wrapper path (existing tests stay green).

## Acceptance criteria

- `enrich_runtime` unset or `cli`: every existing autopilot test passes
  unchanged.
- `enrich_runtime=sdk` runs headless enrich through `run-agent-sdk.mjs` with
  settings `user,project,local`, model `claude-sonnet-5` by default, and
  `ANTHROPIC_API_KEY` set only for that process from
  `AUTOPILOT_ANTHROPIC_API_KEY`.
- A billing refusal exits 75 from the runner, and the driver logs it without
  `needs-human` and stops the run.
- Missing Node deps or key with `sdk` stop the driver before any write.
- The implement path's runner options are unchanged when `SETTING_SOURCES` is
  unset.
- `docs/AUTOPILOT.md` documents the runtime.

## Risks

- **Billing classification is an assumption.** That a spend-limit refusal
  surfaces as `billing_error` or the matched text is inferred from the SDK
  types, not observed. Missed, it falls back to today's behaviour: exit 1 and
  `needs-human`.
- **Plugin loading on the SDK path is unverified live.** With all setting
  sources the spawned Claude Code reads `~/.claude/settings.json`, including
  `enabledPlugins`; the first real run (sandbox issue) proves it. If skills
  are missing, `/enrich` escalates rather than enriching wrongly.
- **Credit pool.** The run report and Console show the spend; whether it hits
  the Max credit or purchased credit is checked in the Console after the first
  run, as for #752.
