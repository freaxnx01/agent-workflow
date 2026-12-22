# Live headless enrich log (stream-json) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `scripts/lib/agent-cmd-enrich.sh` streams the nested session's tool calls into `enrich-<n>.log` live, then appends the final result text. The exit-code contract stays the same, including the usage-limit exit 76.

**Architecture:** Add `--output-format stream-json --verbose` to the `claude --print` call. Keep stdout and stderr in `enrich-<n>.log`. After exit, a `final_text` helper extracts the last result event's `.result`, falling back to the last non-JSON line. The wrapper appends that text after a separator, and the existing usage-limit regex runs on its last line. `umask 077` keeps the now-detailed log private.

**Tech Stack:** Bash 5, `jq`, Layer-1 fixture tests with a stub `claude` on PATH.

**Spec:** `docs/superpowers/specs/2026-12-19-enrich-log-stream-json-design.md`

## Global Constraints

- Exit status: the nested session's `rc` verbatim; `76` only when `rc != 0` and the last non-empty line of the final text matches `USAGE_LIMIT_RE` (unchanged); `2` on usage error.
- `final_text` failures (jq errors, empty log) must never change the exit status.
- Separator line, verbatim: `--- final result ---`
- Files the wrapper creates are mode `600` (`umask 077`). Without `AUTOPILOT_LOG_DIR`, the log dir is `mktemp -d "${TMPDIR:-/tmp}/agent-workflow-enrich.XXXXXX"`.
- Script prelude stays `set -euo pipefail` / `IFS=$'\n\t'`; shellcheck clean (`shellcheck -x -e SC1091`).
- Never modify existing test assertions to make them green. The existing plain-text stub cases must pass unchanged, because they exercise the non-JSON fallback.
- No changes to `scripts/autopilot.sh` or `scripts/lib/agent-cmd-enrich-sdk.sh`.

## Review Focus

- A result event whose `.result` contains embedded newlines: the 76 check must use only its last non-empty line (test in Task 1).
- Stderr diagnostics printed after the last stream event (e.g. a Node warning) must not hide the result: the extraction keys on the result event, not the file's last line (test in Task 1).
- A stream with no result event and only JSON lines: `final_text` is empty, nothing is appended, and `rc` passes through (test in Task 1).
- A usage-limit string inside an assistant event, followed by a non-limit result: this stays `rc` (test in Task 1).
- A session killed by `timeout`: the log already holds the streamed events. The liveness test proves events are on disk before exit (Task 1).

---

### Task 1: Stream the log and extract the final text

**Files:** `scripts/lib/agent-cmd-enrich.sh`, `tests/run-agent-cmd-enrich-tests.sh`

**Interfaces:**
- Consumes: nothing new.
- Produces: `final_text <log-file>`, a function inside the wrapper (not exported). It prints the final text to stdout and always returns 0.

- [ ] **Step 1: Extend the stub and write the failing tests**

In `tests/run-agent-cmd-enrich-tests.sh`, extend the stub `claude` (do not change its existing behaviour). When `STUB_STREAM` names a file, `cat` it to stdout **before** `STUB_OUT`. When `STUB_WAIT_FOR` names a path, the stub first prints the first line of `STUB_STREAM` and then polls (`sleep 0.1`, max 50 tries) until that path exists, before printing the rest. Write the stream fixtures inline with `printf` into `$TMPDIR_T`. Example events:

```bash
TOOL_EVT='{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"gh issue view 1"}}]}}'
OK_RESULT='{"type":"result","subtype":"success","is_error":false,"result":"Issue is ready"}'
LIMIT_RESULT='{"type":"result","subtype":"success","is_error":true,"result":"Claude AI usage limit reached|1765000000"}'
```

New section `"stream-json (#510)"`, with these assertions:

```bash
# argv
case "$argv" in *"--output-format stream-json"*) pass "requests stream-json output" ;; *) fail "requests stream-json output" "argv was: $argv" ;; esac
case "$argv" in *--verbose*) pass "passes --verbose (required by stream-json)" ;; *) fail "passes --verbose (required by stream-json)" "argv was: $argv" ;; esac

# success: tool event kept, log ends with separator + result text
printf '%s\n%s\n' "$TOOL_EVT" "$OK_RESULT" > "$TMPDIR_T/s-ok"
rc=0; STUB_STREAM="$TMPDIR_T/s-ok" "$WRAPPER" 510 || rc=$?
assert_eq "stream success exits 0" "0" "$rc"
grep -qF '"tool_use"' "$AUTOPILOT_LOG_DIR/enrich-510.log" && pass "log keeps tool-use events" || fail "log keeps tool-use events"
assert_eq "log ends with the final result" $'--- final result ---\nIssue is ready' "$(tail -n 2 "$AUTOPILOT_LOG_DIR/enrich-510.log")"

# usage limit in the result event
printf '%s\n%s\n' "$TOOL_EVT" "$LIMIT_RESULT" > "$TMPDIR_T/s-limit"
rc=0; STUB_RC=1 STUB_STREAM="$TMPDIR_T/s-limit" "$WRAPPER" 511 || rc=$?
assert_eq "usage limit in the result event exits 76" "76" "$rc"

# limit text in an assistant event, non-limit result → rc
# (assistant text event containing 'Claude AI usage limit reached', then a result "Error: boom")
assert_eq "limit text outside the result event is not the refusal" "1" "$rc"

# multi-line result: only its last line counts
# result "Claude AI usage limit reached|1\nError: boom" with STUB_RC=1 → expect "1"
# result "note\nClaude AI usage limit reached|1" with STUB_RC=1 → expect "76"

# stderr after the result event does not hide it
# STUB_STREAM with the limit result, STUB_RC=1; the stub's stderr 'stub-diagnostic-line' must
# come AFTER the stream for this case. Add STUB_DIAG_LAST=1 to the stub to print it last → expect "76"

# truncated stream: no result event, only JSON
printf '%s\n' "$TOOL_EVT" > "$TMPDIR_T/s-trunc"
rc=0; STUB_RC=1 STUB_STREAM="$TMPDIR_T/s-trunc" "$WRAPPER" 512 || rc=$?
assert_eq "truncated stream passes rc through" "1" "$rc"
grep -qF -- '--- final result ---' "$AUTOPILOT_LOG_DIR/enrich-512.log" && fail "no separator without final text" || pass "no separator without final text"

# liveness: the first event is on disk while the session is still running
printf '%s\n%s\n' "$TOOL_EVT" "$OK_RESULT" > "$TMPDIR_T/s-live"
STUB_STREAM="$TMPDIR_T/s-live" STUB_WAIT_FOR="$TMPDIR_T/go" "$WRAPPER" 513 & pid=$!
seen=no; for _ in $(seq 50); do grep -qF '"tool_use"' "$AUTOPILOT_LOG_DIR/enrich-513.log" 2>/dev/null && { seen=yes; break; }; sleep 0.1; done
touch "$TMPDIR_T/go"; wait "$pid" || true
assert_eq "tool events reach the log before the session exits" "yes" "$seen"

# permissions
assert_eq "log is private (600)" "600" "$(stat -c '%a' "$AUTOPILOT_LOG_DIR/enrich-510.log")"
```

Write the three placeholder cases above (assistant-event limit text, multi-line result, stderr-last) as real fixtures in the same style. The comment for each one gives its stream contents and expected rc.

- [ ] **Step 2: Run the tests and confirm the new cases fail**

Run: `tests/run-agent-cmd-enrich-tests.sh`
Expected: the existing cases pass. The new `stream-json (#510)` cases fail: argv lacks the flags, there is no separator, the limit result does not exit 76, and the mode is not 600.

- [ ] **Step 3: Implement in `scripts/lib/agent-cmd-enrich.sh`**

- `umask 077` right after the prelude. `log_dir` is `$AUTOPILOT_LOG_DIR` (with `mkdir -p`) when it is set, else `mktemp -d "${TMPDIR:-/tmp}/agent-workflow-enrich.XXXXXX"`. This mirrors `agent-cmd-enrich-sdk.sh:54-60`.
- `args+=(--output-format stream-json --verbose)`.
- `final_text <log>`: the `.result` of the **last** result event, via `jq -R -s -r '[splits("\n") | fromjson? | select(type == "object" and .type == "result")] | last | .result // empty'`. If that is empty, fall back to the last non-empty line that does not parse as JSON (`jq -R -s -r '[splits("\n") | select(test("\\S")) | select((try fromjson catch null) == null)] | last // empty'`). Guard each jq call with `|| true`, and end the function with `return 0`.
- After `claude … > "$log" 2>&1 || rc=$?`: run `text="$(final_text "$log")"`. If it is non-empty, append `--- final result ---` and `$text` to the log with `printf`. Then take `last_line` from the last non-empty line of `$text`, and run the existing `rc != 0 && USAGE_LIMIT_RE` check on it.
- Update the header comment (lines 26-28, 39-41): the log is a live NDJSON stream plus the appended final result. The 76 check reads the extracted final text. Files are `600`.

- [ ] **Step 4: Run the tests and lint**

Run: `tests/run-agent-cmd-enrich-tests.sh && shellcheck -x -e SC1091 scripts/lib/agent-cmd-enrich.sh tests/run-agent-cmd-enrich-tests.sh`
Expected: `failed: 0`, and shellcheck prints nothing.

- [ ] **Step 5: Run the full suite**

Run: `just test` (or `tests/run-script-tests.sh` if `just` is unavailable)
Expected: all suites pass. `tests/run-autopilot-driver-tests.sh` is unaffected.

- [ ] **Step 6: Commit**

```bash
git add scripts/lib/agent-cmd-enrich.sh tests/run-agent-cmd-enrich-tests.sh
git commit -m "fix(autopilot): stream the headless enrich log live via stream-json (#510)"
```

### Task 2: Document the new log shape

**Files:** `docs/AUTOPILOT.md`

**Interfaces:**
- Consumes: Task 1's behaviour (live NDJSON log, `--- final result ---` tail, mode 600).
- Produces: nothing.

- [ ] **Step 1: Rewrite `docs/AUTOPILOT.md:181-188`**

Replace "unlike the CLI wrapper's `enrich-<n>.log`, which holds only the model's printed text; the wrapper keeps the log directory `chmod 700` for that reason". The new text says that the CLI wrapper's `enrich-<n>.log` is also a full trace, a live stream-json event per line, and that both wrappers create their logs under `umask 077` (files `600`).

- [ ] **Step 2: Update `docs/AUTOPILOT.md:304-306`**

The `failed` pointer says the log streams live, so `tail -f` shows progress during a run. It also says that a hung or timed-out session leaves every event up to the hang, and that a completed session's log ends with `--- final result ---` and the final message.

- [ ] **Step 3: Verify**

Run: `grep -n 'chmod 700\|holds only' docs/AUTOPILOT.md`
Expected: no output.

- [ ] **Step 4: Commit**

```bash
git add docs/AUTOPILOT.md
git commit -m "docs(autopilot): describe the live stream-json enrich log (#510)"
```
