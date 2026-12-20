# A hosted-runner shutdown during the agent step (#975)

Status: specified. Enrichment ran headless (`/enrich --quick --headless`); every
decision below is an assumption recorded in the issue body.

## Problem

On GitHub-hosted runners the `Run OpenCode` step sometimes dies from outside:
the step's process gets SIGTERM (`exit code 143`), or the runner loses contact
with GitHub entirely. Today the run then:

- uploads **no diagnostics**: `Upload raw OpenCode output (diagnostics)` already
  has `always()`, but its condition also needs
  `steps.opencode_run.outputs.execution_file`
  (`.github/workflows/agent-implement.yml:1099`), and that output is written
  only after `opencode run` returns (`agent-implement.yml:1089`). A killed step
  never writes it, so the upload is skipped;
- reports a **wrong failure class**: `error_invalid_evidence` from the gate, or
  `failed: before the agent started (step: unknown)` from `implement_prefail`,
  with 0 turns, and no retry.

### Measured: three shapes in the cited runs (game-rhyflitzer)

Jobs API (`actions/runs/<id>/jobs`) and check-run annotations, read 2026-12-20:

| Run | `implement` job | `Run OpenCode` step | Annotation | Who reported |
|---|---|---|---|---|
| 50528640666 | failure (3 min) | `failure` | `Process completed with exit code 143.` | `implement_gate` → `error_invalid_evidence` |
| 49403999920 | failure (4 min) | `failure` | `Process completed with exit code 143.` | `implement_gate` → `error_invalid_evidence` |
| 50621293526 | failure (48 min) | started, conclusion `null` | `The hosted runner lost communication with the server…` | `implement_prefail` → `before the agent started (step: unknown)` |
| 49409749910 | **cancelled** (2 h) | `cancelled` | `The job has exceeded the maximum execution time of 2h0m0s` | `implement_gate` → `error_invalid_evidence` |

- **Shape A — step killed** (exit 143): the job survives, later `always()` steps
  run, the gate runs and finds no evidence.
- **Shape B — runner lost**: the job's outputs never arrive, so
  `agent-eligible` is empty and `implement_prefail` reports a pre-agent failure
  (`agent-implement.yml:1253-1255`). `find-failed-step.sh` finds no step with
  conclusion `failure` and says `unknown`.
- **Shape C — job cap**: the OpenCode step has no step-level `timeout-minutes`
  and ran into the 2-hour job cap. Not a runner shutdown (see Non-goals).

The issue's "shutdown signal" text does not appear in the annotations. The
structural signal that separates A and B from a real pre-agent failure is the
**step state in the jobs API**: `Mark the agent step reached` succeeded and
`Run OpenCode` started, then ended `failure` or never ended. GitHub runs the
step under `bash -e` (the file sets no `defaults:`). Every path through it ends
`exit 0` or is guarded — the preflights, `|| true`, `&& oc_rc=0 || oc_rc=$?`
(`agent-implement.yml:1027-1093`) — except one: the bare assignment
`OPENCODE_CONFIG_CONTENT="$(bash .claude-pipeline/scripts/opencode-model-config.sh)"`
(`agent-implement.yml:1075`), which aborts the step with conclusion `failure`
if that script fails. This change guards that line into the same exit-0 path
the preflights use (design §6). After that, a `failure` conclusion on
`Run OpenCode` means the step was killed from outside.

### Why the runner is shut down — still unknown

Nothing records the runner's memory, disk or load before it dies. This spec adds
that record; it does not claim a cause.

## Goals

1. A killed or lost `Run OpenCode` step is reported as its own failure class,
   `runner_shutdown` (subtype `error_runner_shutdown`), in both shapes A and B.
2. That class retries **once** per retry chain, on the same agent and model.
3. Diagnostics survive a killed step (shape A): the raw OpenCode output and log
   are uploaded.
4. The step log records the runner's resource state every 60 s while OpenCode
   runs, so the next shutdown shows whether memory or disk ran out.

## Non-goals

- **Shape C, the job cap.** OpenCode has no wall-clock cap of its own and
  `detect-agent-timeout.sh` handles only Claude (`scripts/detect-agent-timeout.sh:52`).
  Giving OpenCode a cap is a separate change (it also touches #974's token
  question). The detector here ignores a `cancelled` step, so shape C keeps
  today's report.
- **The Claude agent steps.** `Run Claude Code` is an action whose step can fail
  for ordinary reasons, so its `failure` conclusion is not a shutdown signal.
- Finding the cause of the shutdowns. This change only makes the next one
  diagnosable.
- No step in a job survives a VM that is gone. In shape B the upload cannot run;
  only the live-streamed step log (and the report) remain.

## Approaches considered

1. **Jobs-API detector (chosen).** A script reads this run's jobs from the API
   (`actions: read`), finds the implement job's `Run OpenCode` step and decides
   from its state. Trusted (the agent cannot write the jobs API), works in both
   the gate and the prefail job, and has a JSON seam for Layer-1 tests — the
   same pattern as `scripts/find-failed-step.sh`.
2. **Annotation text.** Match `exit code 143` / `lost communication` in the
   check-run annotations. Needs `checks: read`, which neither the gate's
   `github.token` nor the caller stub grants (`agent-implement.yml:1386-1389`),
   and couples the class to GitHub's wording. Rejected.
3. **Write `execution_file` before launching OpenCode.** Would un-skip the
   upload, but also the adapter, export and verify steps, which would then grade
   a truncated event stream — likely `error_agent_cut_off` → `transient`, up to
   three retries. Rejected; the upload condition is changed instead.

## Design

### 1. Detector — `scripts/detect-runner-shutdown.sh`

Env (all optional, same conventions as `find-failed-step.sh`): `REPO`, `RUN_ID`,
`RUN_ATTEMPT`, `JOB_NAME_SUFFIX` (default `Implement issue`), `AGENT_STEP`
(default `Run OpenCode`), `JOBS_JSON` (test seam), `RESULT_FILE`,
`EVIDENCE_VALID`.

Decision: `shutdown=true` exactly when, in the first job whose name ends with
`JOB_NAME_SUFFIX`, the step named `AGENT_STEP` has a non-null `started_at` and a
conclusion of `failure` or `null`. Everything else — `success`, `cancelled`,
`skipped`, step missing, API error, malformed JSON — is `false`. Total: no
required env, always exit 0.

When `EVIDENCE_VALID` is `true`, the answer is `false` without reading the API:
a run that handed over a valid result is graded on it.

When `shutdown=true` and `RESULT_FILE` is set, the script overwrites it with:

```json
{"type":"result","subtype":"error_runner_shutdown","is_error":true,
 "duration_ms":0,"num_turns":0,"total_cost_usd":0,"session_id":"gate",
 "result":"The hosted runner was lost while the agent step ran, so the agent reported no result.",
 "usage":{"input_tokens":0,"output_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}
```

The text carries no digits (`classify-failure.sh` reads digit runs as HTTP
statuses). Output `shutdown=true|false` to stdout and `$GITHUB_OUTPUT`; a
`::warning title=Runner lost::` line when true.

### 2. Gate (shape A)

New step `Detect a runner shutdown` in `implement_gate`, right after `Detect an
agent wall-clock timeout`, before `Classify failure`:
`if: always() && steps.result.outputs.result-file != '' && needs.implement.outputs.agent == 'opencode'`,
`GH_TOKEN: github.token` (the gate holds `actions: write`, which includes read),
`EVIDENCE_VALID: steps.result.outputs.valid`.

### 3. Classifier and retry policy

- `classify-failure.sh`: subtype `error_runner_shutdown` → class
  `runner_shutdown`, matched right after the success check, before every text
  rule. Not a pause class.
- `lib/retry-policy.sh`: `runner_shutdown` retries when the chain attempt is 1
  (`attempt < 2`), delay 60 s; stops otherwise.

### 4. Prefail job (shape B)

`implement_prefail` stays report-only: its `actions: read` and "no dispatch
rights: it only reports" are asserted by `tests/run-script-tests.sh` since #597
(ADR-023), and this change keeps that invariant.

- New step `Detect a runner shutdown` (id `runner_shutdown`) after `Find the
  failed step`, with `RESULT_FILE: runner.temp/prefail-result.json`,
  `EVIDENCE_VALID: false`, `GH_TOKEN: github.token`.
- New step `Plan retry` (id `retry`), `if: steps.runner_shutdown.outputs.shutdown == 'true'`,
  `CLASS: runner_shutdown`, `ATTEMPT: inputs.attempt`, **`DRY_RUN: '1'`** —
  it only decides (`retry-dispatch.sh` prints the decision and neither sleeps
  nor dispatches). The decision becomes a job output, `retry-decision`.
- `Post the pre-agent failure report`: writes the `pre_agent_failure` result
  only when the detector did not write the shutdown one, and passes
  `PRE_AGENT_STEP` only when there was no shutdown, `FAILURE_CLASS:
  runner_shutdown` when there was, and `RETRY_DECISION` from `Plan retry`.

New job `implement_prefail_retry` (`needs: implement_prefail`,
`if: !cancelled() && needs.implement_prefail.outputs.retry-decision == 'retry'`,
`permissions: contents: read, actions: write`): checks out the pipeline scripts
and runs `retry-dispatch.sh` for real. The caller stub already grants
`actions: write` for the gate's retry (`agent-implement.yml:1262-1263`), so no
consumer change. Dispatch rights sit in a job that runs nothing else, the same
reasoning that made the gate its own job (ADR-020).

### 5. Run report

`post-run-report.sh`, subtype `error_runner_shutdown`:

- outcome `:x: failed: runner_shutdown — the hosted runner was lost during the
  agent step`, label `ai:failed`;
- one extra line under the outcome: `> The runner was lost before the agent
  reported turns or cost, so they read 0 here; this run does not count as an
  attempt.`;
- marker `class` = `runner_shutdown` (from `FAILURE_CLASS`), turns 0, cost 0.

Turns and cost stay rendered as `0` / `$0.00`, so `check-attempt-cap.sh` counts
the report as a non-start (`scripts/check-attempt-cap.sh:95-104`), exactly as
today's `error_invalid_evidence` and `pre_agent` reports for these runs. That
keeps `classify_agent`'s lifetime attempt unchanged, so the retry does **not**
trigger `escalate-on-retry` (`scripts/classify-agent.sh:97`) — it reruns the same
model. Repeated shutdowns stay bounded by `MAX_NON_STARTS` (default 5).

### 6. Diagnostics (shape A)

- `Upload raw OpenCode output (diagnostics)` condition becomes
  `always() && !inputs.stub-claude && steps.classify_agent.outputs.agent == 'opencode' && steps.opencode_run.conclusion != 'skipped' && steps.opencode_run.conclusion != ''`,
  and its `path:` lists the fixed files `runner.temp/opencode-output.json`,
  `runner.temp/opencode-output.log` and `runner.temp/runner-resources.log`.
  `if-no-files-found: ignore` stays.
- The adapter, export and verify conditions are unchanged.
- `Run OpenCode`: the `opencode-model-config.sh` assignment becomes
  `if ! OPENCODE_CONFIG_CONTENT="$(…)"; then` → `::error::` line, an empty
  `opencode-output.json`, `execution_file` and `exit_code=66` outputs,
  `exit 0`. A deterministic config bug then reaches the adapter as an empty
  stream instead of looking like a lost runner.

### 7. Resource sampler — `scripts/sample-runner-resources.sh`

Prints one line per interval to stdout **and** appends it to `RESOURCES_LOG`:

```text
runner-resources: 2026-12-20T11:52:06Z mem_avail_mb=5120 swap_used_mb=0 disk_avail_mb=20480 load1=1.52
```

Reads `/proc/meminfo` (`MemAvailable`, `SwapTotal - SwapFree`), `df -Pm` on
`DISK_PATH` (default `$GITHUB_WORKSPACE` or `.`), `/proc/loadavg`. Env:
`INTERVAL_SEC` (default 60), `ITERATIONS` (default 0 = forever),
`MEMINFO_FILE` / `LOADAVG_FILE` (test seams), `RESOURCES_LOG` (required). A
missing field prints `?` rather than failing.

`Run OpenCode` starts it in the background just before `opencode run` and kills
it right after (two lines; stays under the 5-line inline rule). Its stdout is the
step's stdout, which GitHub streams live, so the last sample survives even when
the upload cannot run. OpenCode's own stdout still goes to `opencode-output.json`.

### 8. Decision record

`docs/DECISIONS.md` gets `ADR-027 — A lost runner during the agent step is its
own failure class`: the signal, why not annotations, non-start accounting,
retry once on the same model, prefail staying report-only with the dispatch in
its own job.

## Testing

- `tests/run-runner-shutdown-tests.sh` (new): detector over `JOBS_JSON`
  fixtures for shapes A, B, C, a successful step, a missing step, malformed
  JSON, `EVIDENCE_VALID=true`; result-file rewrite and `GITHUB_OUTPUT`.
  Fixture-less sampler checks with `MEMINFO_FILE`, `LOADAVG_FILE`,
  `ITERATIONS=1`, `INTERVAL_SEC=0`.
- `tests/run-retry-policy-tests.sh`: `runner_shutdown` 1 → retry/60, 2 → stop.
- `tests/run-script-tests.sh`: classify-failure maps `error_runner_shutdown`;
  post-run-report outcome, explanation line, marker class, non-start counting.
- Workflow wiring assertions (grep on `agent-implement.yml`) in the new test
  file: the gate step, the prefail steps (still `actions: read`), the
  `implement_prefail_retry` job, the new upload condition, the sampler
  start/stop. The existing #597 prefail assertions stay unchanged.
- `just lint` (actionlint + shellcheck) and `tests/run-all.sh`.

## What is left to the builder

Exact wording of `::warning` lines, the fixture file names, and where in
`run-script-tests.sh` the new assertions sit.
