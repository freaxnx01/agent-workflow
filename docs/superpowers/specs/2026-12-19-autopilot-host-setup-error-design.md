# Autopilot: a missing `claude` stops the run instead of escalating every issue (#825)

## Problem

On a fresh install every autopilot run failed with `enrich exited 127` and
escalated each issue it touched to `needs-human`, three per hourly run, so the
lane walked the whole backlog into `needs-human`.

Two causes, both confirmed in the code:

1. `setup/agent-autopilot.service` sets no `PATH`. A `--user` unit gets
   systemd's minimal PATH, which lacks `~/.local/bin`, where the native
   `claude` installer puts the binary. `scripts/lib/agent-cmd-enrich.sh:70`
   calls bare `claude`, the shell returns 127, and the wrapper passes it
   through (`exit "$rc"`, line 78). Dry run and manual shell runs pass because
   the interactive shell has the right PATH.
2. `scripts/autopilot.sh:345-356` treats every non-zero enrich exit other than
   75/76 (and 124 for the reason text) as the issue's fault and calls
   `escalate_issue`. Exit 126/127 mean "command not executable / not found":
   the host is broken, not the issue.

## Design

### 1. Unit sets PATH

Add to `[Service]` in `setup/agent-autopilot.service`, with a comment saying
why:

```ini
Environment=PATH=%h/.local/bin:/usr/local/bin:/usr/bin:/bin
```

`systemd.exec(5)` documents that specifier expansion is performed on
`Environment=`, so `%h` resolves to the user's home like it already does in
`EnvironmentFile=`/`WorkingDirectory=`/`ExecStart=` of the same unit.
`direnv exec` and the driver inherit it.

### 2. Driver: 126/127 stop the run, never escalate

In `process_issue`, after the 75/76 branches and before the generic crash
escalation, map `rc` 126 and 127 to `stop_run_on_refusal` with the reason
`host setup error — enrich exited <rc>, command not executable|not found`.
This is the same shape as the usage-limit stop: logged, no label write, lock
state reported, the run stops before the next issue.

Unlike 75/76 this is **not** restricted to one resolved wrapper: 126/127 are
shell/`timeout` conventions that mean the same thing whatever `ENRICH_CMD` is,
including `timeout` failing to exec `ENRICH_CMD` itself or the SDK wrapper
failing to find `node`.

`stop_run_on_refusal` additionally records the reason in
`AUTOPILOT_STOP_REASON`; the main loop logs `stopping: <reason>` instead of
the hardcoded `stopping: API unavailable` (already wrong for the 76 path).

### 3. Up-front `claude` check

New `require_cli_runtime`, mirroring `require_sdk_runtime`: only when
`ENRICH_CMD` resolved to the CLI wrapper, only on a real run, `command -v
claude` or `die … 3` with a message pointing at the unit's PATH. Called next
to `require_sdk_runtime` in `main`. The header and `docs/AUTOPILOT.md` list
`claude` under exit 3.

### 4. Tests

- Driver: `ENRICH_RC=127` and `ENRICH_RC=126` through the existing stub with
  `--max 2` — skip line logged, no `issue edit`, `#49` never attempted,
  `stopping: host setup error` logged.
- Driver: the usage-limit path now logs `stopping: usage limit …`.
- Driver: `require_cli_runtime` on the sourced driver — exit 3 with an empty
  PATH and the CLI wrapper, exit 0 with a `claude` on PATH, exit 0 with the
  SDK wrapper.
- Doc tests: the unit carries `Environment=PATH=%h/.local/bin`, the doc names
  the new log line.

### 5. Docs

`docs/AUTOPILOT.md`: a log-table row for the new skip line, the
`failed (enrich exited <rc>)` row excludes 126/127, exit code 3 lists
`claude`, Setup step 5 notes the unit's PATH, and a "When something is
wedged" bullet for the 127 case including cleanup of issues an earlier
broken run escalated (remove `needs-human`, re-add `needs-enrichment`).
`docs/generated/software-factory-knowledge.md` is generated and not edited.

## Out of scope

- Making the `claude` binary path configurable.
- A CHANGELOG edit (git-cliff generates it).
