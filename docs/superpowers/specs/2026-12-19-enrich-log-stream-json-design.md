# Stream the headless enrich log live (#510) — design

## Intent

`scripts/lib/agent-cmd-enrich.sh:73` runs `claude --print … > enrich-<n>.log 2>&1`.
In text mode the CLI prints only the final message, and only when the session
exits. During a ~3-minute enrichment the log stays empty, and a session that hangs
until `autopilot.sh`'s `timeout` (`scripts/autopilot.sh:326`) leaves an empty log
behind. So the operator cannot see progress, and a hang leaves nothing to diagnose.

Goal: tool calls show up in `enrich-<n>.log` as they happen. A hung or killed
session leaves everything up to the hang. The log still ends with a plain-text
final message, and the wrapper's exit-code contract does not change.

## Non-goals

- The SDK wrapper (`agent-cmd-enrich-sdk.sh`). It already writes a full execution
  log (`enrich-<n>.json`) and is out of scope.
- Any change to `autopilot.sh`, its log lines or its exit-code handling.
- A pretty-printer or progress UI for the stream. Raw NDJSON can be read with
  `tail -f`/`jq`.

## Anti-goals

- A spent 5-hour window (exit 76) must never be misreported as an ordinary failure
  that escalates the issue to `needs-human`.
- No change to the session's exit status as passed through.

## Approaches

1. **Stream into `enrich-<n>.log` and append the extracted final text (chosen).**
   `--output-format stream-json --verbose` writes NDJSON live into the same file the
   driver docs already point at (`docs/AUTOPILOT.md:305`). After exit, the wrapper
   appends a separator line and the final result text. A timeout kill leaves the
   stream in place. Only the appended summary is lost, and that matters least.
2. **Split files: stream to `enrich-<n>.jsonl`, final text to `enrich-<n>.log`.**
   This mirrors the SDK wrapper (`.json` plus `.log`). The `failed` pointer in
   `docs/AUTOPILOT.md:305` would then name a file that is empty after a hang unless
   the docs point at the `.jsonl` instead. That is two files to explain, for no gain.
3. **`--verbose` in text mode.** Text output still prints only the final message.
   It does not show tool calls, so it does not meet the goal.

## Design

In `agent-cmd-enrich.sh`:

- `args` gains `--output-format stream-json --verbose`. The CLI requires `--verbose`
  for stream-json under `--print`.
- `umask 077` before anything is created. The log now holds tool inputs and outputs,
  including file contents from the target repo, the same exposure as the SDK
  wrapper's `.json` (`agent-cmd-enrich-sdk.sh:48-53`). The fallback log directory
  without `AUTOPILOT_LOG_DIR` becomes a fresh `mktemp -d`, never the shared
  `${TMPDIR:-/tmp}`.
- stdout and stderr still go to `enrich-<n>.log` (`> file 2>&1`), so CLI
  diagnostics stay interleaved in arrival order.
- `rc` is captured first. After that, a helper `final_text <log>` returns:
  - the `.result` string of the **last** `type == "result"` event in the log;
  - otherwise (no result event: crash, truncation, or a CLI that printed plain
    text) the last non-empty line that does **not** parse as JSON;
  - otherwise empty.

  It uses `jq -R 'fromjson? …'` so that non-JSON lines never abort it. `jq` is
  already a driver prerequisite (`scripts/autopilot.sh:126`). Every failure inside
  the helper is swallowed (`|| true`): extraction must never change `rc`.
- If `final_text` is non-empty, it is appended to the log after a separator line
  `--- final result ---`.
- The usage-limit check (`USAGE_LIMIT_RE`, unchanged) runs on the **last non-empty
  line of `final_text`**, still only when `rc != 0`. That is the same rule as
  today, applied to the extracted text instead of the raw last line, which is now
  a JSON event.

`docs/AUTOPILOT.md`: lines 181-188 currently say the CLI log holds "only the
model's printed text" and that the wrapper keeps the directory `chmod 700`. Neither
is true after this change, and the second was not true before it. Rewrite that
sentence: both wrappers now log every tool call, and both create their files under
`umask 077`. Line 305: say that the log streams live and ends with the final
result.

The header comment of the wrapper (lines 26-28 and 39-41) is updated to match.

## Testing

Layer 1, `tests/run-agent-cmd-enrich-tests.sh`. The existing plain-text stub cases
stay green unchanged: they exercise the non-JSON fallback. New cases:

- argv contains `--output-format stream-json` and `--verbose`;
- a stream-json success: the log keeps the tool-use event and ends with the
  separator and the result text;
- an `is_error` result event whose `.result` is a usage-limit string, with rc 1 →
  exit 76;
- a usage-limit string inside an earlier assistant event, with the result event
  saying something else → keeps rc 1;
- a truncated stream (no result event) with rc 1 → rc passes through, and no
  separator is appended;
- liveness: the stub emits a tool-use event and then blocks until the test sees
  that event in the log, which proves the log is written before exit;
- the log file is created mode `600`.

## Left to the builder

Exact helper naming, the stub's mechanism for emitting stream-json (e.g. a
`STUB_STREAM` file to cat), and the exact docs wording.
