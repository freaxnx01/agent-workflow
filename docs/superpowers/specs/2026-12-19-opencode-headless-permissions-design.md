# opencode headless permissions — no `ask` may reach a pipeline run (#525)

## Problem

opencode resolves some tool calls to the permission action `ask`. In a headless
pipeline run nobody can answer, the ask is rejected (`PermissionRejectedError`), and the
session ends. Two triggers are on record:

- `doom_loop` (game-rhyflitzer#249, run 38288743497, opencode 1.15.13): chunked reads of
  a large file look like repeated identical calls → `doom_loop` → `ask` → rejected after
  2 turns.
- `external_directory` (game-rhyflitzer#226, run 38443588192): the agent wrote a helper
  to `/tmp` and was not allowed to read it back → rejected after 7 turns.

Today these runs are misclassified. The real stream shape (fixture
`tests/fixtures/opencode-cut-after-tool-calls.json`, from #558) is a `tool_use` whose
`state.error` is `The user rejected permission to use this specific tool call.`, no
`error` event, and a last `step_finish` with `reason: "tool-calls"`.
`adapt-opencode-result.sh` turns that into `error_agent_cut_off`, so `classify-failure.sh`
returns `transient` and the run is retried up to 3× — each retry can die the same way —
and the report counts as an attempt against `MAX_ATTEMPTS`.

## Measured opencode behaviour (1.15.13, the pinned version)

Re-run with:

```bash
curl -fsSL https://registry.npmjs.org/opencode-linux-x64/-/opencode-linux-x64-1.15.13.tgz | tar xz
strings package/bin/opencode | grep -oE '.{0,40}doom_loop:"ask".{0,420}'
strings package/bin/opencode | grep -oE 'function [A-Za-z0-9$_]+\([$A-Za-z0-9_]+,[$A-Za-z0-9_]+,\.\.\.[$A-Za-z0-9_]+\)\{return [$A-Za-z0-9_]+\.flat\(\)\.findLast.{0,120}'
strings package/bin/opencode | grep -oE 'instanceof [A-Za-z0-9$_.]+RejectedError\|\|[^)]{0,80}\)[^;]{0,60}'
```

- **Defaults:** `{"*":"allow", doom_loop:"ask", external_directory:{"*":"ask", <opencode
  tmp + config dirs>:"allow"}, question:"deny", plan_enter:"deny", plan_exit:"deny",
  repo_clone:"deny", repo_overview:"deny", read:{"*":"allow", "*.env":"ask",
  "*.env.*":"ask", "*.env.example":"allow"}}`.
- **Build agent:** `merge(defaults, {question:"allow", plan_enter:"allow"}, userConfig)`.
  The user's `permission` config is merged **last**.
- **Evaluation:** `rules.findLast(r => match(permission, r.permission) && match(pattern,
  r.pattern)) ?? {action:"ask"}`. Wildcards match. A string value `"x": "allow"` becomes
  one rule with pattern `"*"`. The last matching rule wins.
- **Blocking:** only `PermissionRejectedError` and `QuestionRejectedError` set
  `blocked` and end the session. `PermissionDeniedError` (`deny`) goes back to the model
  as a tool error, and the run continues.

So the asks a headless run can hit are `doom_loop`, `external_directory`, and `read` of
`*.env` / `*.env.*`. `question` is `allow` for the build agent. If the tool fires, it
asks the user and its rejection kills the run the same way.

## Goals

1. The permission config the pipeline injects into every opencode run resolves every
   known `ask` to `allow` or `deny`.
2. A run that is still killed by a rejected ask gets its own failure class. It is not
   retried and not counted against `MAX_ATTEMPTS`, but it is bounded.
3. A test fails today and passes after the change. It proves the effective rules
   resolve none of the known asks to `ask`.

Non-goals: Claude path; ntfy alert for the new class; changing `.github/workflows/`;
ai-stats aggregation; the `failure-class` output description in `agent-implement.yml`.

## Approaches

- **A — Explicit per-permission overrides in the injected config (chosen).** Set
  `doom_loop`, `external_directory`, `read` env rules and `question` explicitly.
- **B — Catch-all `{"*":"allow"}`.** Because the user config merges last and rules are
  evaluated `findLast`, this also flips `question`, `plan_*`, `repo_clone`, and
  `repo_overview` from `deny` to `allow`, and it lets the agent read `.env` files.
  Rejected.
- **C — An opencode.json file in the checkout.** It would land in the agent's checkout
  and could be committed. The pipeline already injects through
  `OPENCODE_CONFIG_CONTENT` (#518), so this is rejected.

## Design

### Permission config

A new sourced library, `scripts/lib/opencode-permissions.sh`, exposes
`opencode_headless_permissions_json`, which prints:

```json
{"doom_loop":"allow",
 "external_directory":"allow",
 "read":{"*.env":"deny","*.env.*":"deny","*.env.example":"allow"},
 "question":"deny"}
```

The key order inside `read` matters: `*.env.example` also matches `*.env.*`, so it must
come last.

- `scripts/opencode-model-config.sh` adds it as `.permission` next to `.provider`.
- `scripts/opencode-permission-config.sh` (new, no inputs) prints `{"permission": …}`
  alone.
- `scripts/lib/agent-cmd-opencode-fix.sh` always exports `OPENCODE_CONFIG_CONTENT`. With
  a model, it uses the model config. Without one, it uses the permission-only config.
  The existing assertion "self-fix without a model → nothing injected" changes on
  purpose.
- `agent-implement.yml` already exports `opencode-model-config.sh`'s output, so the
  implement path is covered with no workflow edit.

### Effective-rule test

`tests/fixtures/opencode-default-permissions-1.15.13.json` holds the measured build-agent
defaults: the defaults above plus the build agent's `question`/`plan_enter` override.
External-dir entries stand in for opencode's own dirs.

A jq evaluator in the test flattens `defaults + injected`, converts `*` globs to
anchored regexes, and resolves `(permission, pattern)` with `findLast`. It asserts:

- the baseline (defaults alone) resolves `doom_loop` to `ask`, which keeps the test
  honest;
- with the injected config, none of the probe pairs resolves to `ask`: `doom_loop/read`,
  `external_directory//tmp/x`, `external_directory//home/runner/work/_temp/x`,
  `read/repo/.env`, `read/repo/.env.local`, `read/repo/.env.example`,
  `read/src/main.sh`, `question/*`;
- `.env` → `deny`, `.env.example` → `allow`, `question` → `deny`.

A guard asserts that a defaults fixture exists for the `OPENCODE_VERSION` pinned in
`scripts/ensure-toolchain.sh`, so a version bump forces the defaults to be extracted
again. A plain "no `ask` string in the config" assertion is kept too, as the issue asks.

### Detection (adapter)

`adapt-opencode-result.sh` marks a stream as **permission-rejected** when there is no
`APIError` call evidence (`$call` null) and either:

- a `tool_use` event has `.part.state.status == "error"` and `.part.state.error` equals
  `The user rejected permission to use this specific tool call.` or
  `The user dismissed this question` (exact strings from the binary), or
- an `error` event has `.error.name` of `PermissionRejectedError` or
  `QuestionRejectedError`, or its `.error.data.message` equals one of those strings.

The adapter then emits `subtype: "error_permission_rejected"`, `is_error: true`, and the
fixed result `OpenCode asked for a permission in a headless run and the ask was
rejected; the run ended. Tool: <tool or unknown>. Model: <MODEL>`. Every other field is
unchanged. This check takes precedence over cut-off. The result is matched on exact
strings from opencode-written channels, never on `.result` / `text` events (#521).

### Classification and retry

- `classify-failure.sh`: right after the `success` branch, `subtype ==
  error_permission_rejected` → `class=permission_rejected`.
- `retry-policy.sh`: `permission_rejected` → `stop`. A recurrence means the injected
  config misses a permission, and a retry would hit it again.

### Report and attempt cap

- `post-run-report.sh`: `STATUS_TEXT='failed: permission_rejected'`, `ai:failed`, plus a
  warning block. The block says opencode asked for a permission nobody can grant
  headless, and points to the raw log artifact (`opencode-output.log`,
  `service=permission … asking`) and to `scripts/lib/opencode-permissions.sh`. It also
  says the run does not count as an attempt.
- `check-attempt-cap.sh`: the `nonstart` rule also matches a report whose body contains
  `**Outcome:** :x: failed: permission_rejected`. That makes it a non-start, bounded by
  `MAX_NON_STARTS`.

## Acceptance criteria

See the issue body. The criteria are mirrored there.

## Left to the builder

Wording of the report block and test names, within the plan.
