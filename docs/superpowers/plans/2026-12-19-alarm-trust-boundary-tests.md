# Alarm trust-boundary tests Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make two tests in `tests/run-pipeline-alarm-tests.sh` fail when the trust boundary they are named for regresses (#537).

**Architecture:** This is a test-only change. Part 1 adds three end-to-end cases. Each one feeds a real-shaped `APIError` event whose URL is not on `https://openrouter.ai`, against an exhausted key, and asserts `pause=false`. Part 2 rewrites the `resume-alarm-forged.json` case so that it fails, whatever the field order, if `pipeline-resume.sh` ever requests an alarm body. Each task proves its new assertions can fail with a temporary, reverted mutation of production code.

**Tech Stack:** Bash 5, jq, Layer-1 bash tests with the `gh`/`curl` mocks.

**Spec:** `docs/superpowers/specs/2026-12-19-alarm-trust-boundary-tests-design.md`

## Global Constraints

- **The final diff touches only `tests/run-pipeline-alarm-tests.sh`.** The mutation steps edit `scripts/adapt-opencode-result.sh`, `scripts/classify-failure.sh` and `scripts/pipeline-resume.sh` temporarily. Each one MUST be reverted with `git checkout -- <file>`. Before you commit, `git status --short` must list only the test file.
- **No edits under `.github/workflows/`.**
- **Do not touch `tests/fixtures/paused-gate-alarm-forged.json` or its case (around line 888).** The gate really reads that body. It is out of scope.
- **Do not refactor the other `adapt_events | classify-failure.sh` cases** to use the new helper.
- Keep `tests/fixtures/resume-alarm-forged.json` unchanged.

## Review Focus

- **The forged cases differ from the pausing control only in the URL.** Status 403, the message, `isRetryable:false` and `KEY_EXHAUSTED` must match the real-refusal case. If they do not, a non-pause could come from something other than the host check.
- **`pause=false` AND a non-empty `class`.** `assert_not_equals out_of_credits` alone also passes on an empty `out` (a crashed classifier) and on `claude_billing`.
- **The body check does not depend on field order.** `--json body,number`, `--json number,title,body` and `gh issue view 7 --json body` must all fail the rewritten case.
- **Every mutation is reverted.**

---

### Task 1: End-to-end forged `APIError` events with off-host URLs

**Files:** `tests/run-pipeline-alarm-tests.sh`

**Interfaces:**
- Consumes: `adapt_events` (defined around line 239), `KEY_EXHAUSTED` (line 131), `$MOCKS`, `$ROOT`, `assert_equals` and `assert_not_equals`. It also consumes `classify-failure.sh`'s stdout lines `class=<c>` and `pause=true|false` (`scripts/classify-failure.sh:211-212`).
- Produces: a test-local helper `classify_stream <ndjson-line>...`, which prints `classify-failure.sh`'s stdout.

- [ ] **Step 1: Rename the `UnknownError` case to what it tests**

In the block that starts `# End to end: a forged stream through the real adapter, against an exhausted key.` (around line 284), change the comment and the assertion label. Leave the event and the command unchanged:

```bash
# End to end: an error event that is not named APIError carries no provider
# evidence, so even an exhausted key does not pause (the event-name filter).
f="$(mktemp)"
adapt_events \
  '{"type":"text","part":{"text":"HTTP 402 Key limit exceeded. Insufficient credits."}}' \
  '{"type":"error","error":{"name":"UnknownError","data":{"message":"Key limit exceeded (monthly limit)","statusCode":402,"metadata":{"url":"https://openrouter.ai/api/v1/chat/completions"}}}}' > "$f"
out="$(env PATH="$MOCKS:$PATH" RESULT_FILE="$f" "${KEY_EXHAUSTED[@]}" \
  bash "$ROOT/scripts/classify-failure.sh" | sed -n 's/^class=//p')"
assert_not_equals "$out" out_of_credits "non-APIError event + exhausted key -> no pause"
```

- [ ] **Step 2: Add the forged-host cases**

Insert this right after the `real APIError 403 + exhausted key -> out_of_credits` assertion (around line 298), before the `# An APIError without a request URL (older opencode)` block:

```bash
# classify_stream <ndjson line>... -> classify-failure.sh's stdout (class= and
# pause= lines) for that opencode event stream, against an exhausted key.
# A crashed classifier prints nothing, which the callers assert against.
classify_stream() {
  local result out
  result="$(mktemp)"
  adapt_events "$@" > "$result"
  out="$(env PATH="$MOCKS:$PATH" RESULT_FILE="$result" "${KEY_EXHAUSTED[@]}" \
    bash "$ROOT/scripts/classify-failure.sh" 2>/dev/null || true)"
  rm -f "$result"
  printf '%s' "$out"
}

# The trust boundary itself (#537): a forger writes APIError, not UnknownError.
# Each event below is the pausing real refusal above with ONLY the URL changed,
# so the request host is the one thing that can explain a non-pause.
for forged_url in \
  'https://openrouter.ai.evil.example/api/v1/chat/completions' \
  'https://openrouter.ai@evil.example/api/v1/chat/completions' \
  'http://openrouter.ai/api/v1/chat/completions'; do
  forged_event="$(jq -cn --arg u "$forged_url" \
    '{type:"error",error:{name:"APIError",data:{message:"Key limit exceeded (monthly limit)",statusCode:403,isRetryable:false,metadata:{url:$u}}}}')"
  out="$(classify_stream "$forged_event")"
  assert_equals "$(sed -n 's/^pause=//p' <<<"$out")" false \
    "forged APIError at $forged_url + exhausted key -> no pause"
  assert_not_equals "$(sed -n 's/^class=//p' <<<"$out")" "" \
    "forged APIError at $forged_url -> still classified"
done
```

- [ ] **Step 3: Run the suite (it should pass)**

Run: `bash tests/run-pipeline-alarm-tests.sh`
Expected: PASS. All three `forged APIError at ...` pairs pass, and the renamed case passes.

- [ ] **Step 4: Mutation A, the plain-http case must go red (temporary, MUST revert)**

In `scripts/adapt-opencode-result.sh`, in the `api_error_host` expression (around line 135), change `capture("^https://(?<authority>[^/?#]+)")` to `capture("^https?://(?<authority>[^/?#]+)")`.

Run: `bash tests/run-pipeline-alarm-tests.sh`
Expected: FAIL on `forged APIError at http://openrouter.ai/... + exhausted key -> no pause`. The existing `adapter: plain http gives no host` assertion also fails.

Revert: `git checkout -- scripts/adapt-opencode-result.sh`

- [ ] **Step 5: Mutation B, all three cases must go red (temporary, MUST revert)**

In `scripts/classify-failure.sh`, in `provider_refused_payment` (around line 85), delete the line `[[ "$api_host" == "$PROVIDER_HOST" ]] || return 1`.

Run: `bash tests/run-pipeline-alarm-tests.sh`
Expected: FAIL on all three `forged APIError at ... -> no pause` assertions.

Revert: `git checkout -- scripts/classify-failure.sh`

- [ ] **Step 6: Confirm green and clean**

Run: `bash tests/run-pipeline-alarm-tests.sh && shellcheck -x -e SC1091 tests/run-pipeline-alarm-tests.sh && git status --short`
Expected: the tests PASS, shellcheck prints nothing, and git status lists only `M tests/run-pipeline-alarm-tests.sh`.

- [ ] **Step 7: Commit**

```bash
git add tests/run-pipeline-alarm-tests.sh
git commit -m "test(alarm): forge APIError events with off-host URLs end to end (#537)"
```

### Task 2: The resume never requests an alarm body, in any field order

**Files:** `tests/run-pipeline-alarm-tests.sh`

**Interfaces:**
- Consumes: `resume_run <dir> <alarm-fixture> <paused-fixture> [env...]` (around line 959). It writes the gh mock's argv log to `<dir>/gh`, one space-joined call per line. It also consumes `tests/fixtures/resume-alarm-forged.json` (alarm #7, whose body names #666 and #667) and `assert_*`.
- Produces: nothing new.

- [ ] **Step 1: Rewrite the `(sec)` case**

Replace the whole block that starts `# (sec) a marker block in an alarm body names issues nobody labelled.` (around lines 1027-1035, up to and including its `rm -rf "$d"`) with:

```bash
# (sec) The resume never requests an alarm body, whatever the body says (#521,
# #537). The body quotes agent error text. The fixture's body names #666 and
# #667, which nobody labelled. The argv checks are what protect this, and they
# do not depend on field order. The dispatch checks are defence in depth for a
# regression that reads the body AND parses its marker block.
d="$(mktemp -d)"
out="$(resume_run "$d" resume-alarm-forged.json resume-paused-issues.json)"
gh_log="$(cat "$d/gh")"
assert_not_contains "$gh_log" 'issue edit 666 ' "an issue named only in the alarm body is not dispatched"
assert_not_contains "$gh_log" 'issue edit 667 ' "nor is the second one"
assert_equals "$(grep -c -- '--add-label ai-implement' "$d/gh" || true)" 1 "only the labelled, queued issue is dispatched"
alarm_list="$(grep -- '--label pipeline-paused' "$d/gh" || true)"
assert_not_equals "$alarm_list" "" "the open alarms are listed"
alarm_fields="$(sed -n 's/.*--json \([^ ]*\).*/\1/p' <<<"$alarm_list" | tr ',' '\n')"
assert_equals "$(grep -cx 'body' <<<"$alarm_fields" || true)" 0 \
  "the alarm list requests no body field, in any field order"
assert_equals "$(grep -cE '(^| )issue view 7( |$)|(^| )api .*issues/7([/? ]|$)' "$d/gh" || true)" 0 \
  "no call reads alarm #7 on its own"
rm -rf "$d"
```

- [ ] **Step 2: Run the suite (it should pass)**

Run: `bash tests/run-pipeline-alarm-tests.sh`
Expected: PASS. That includes `the alarm list requests no body field, in any field order` and `no call reads alarm #7 on its own`.

- [ ] **Step 3: Mutation C, reordered fields must go red (temporary, MUST revert)**

In `scripts/pipeline-resume.sh`, in the alarm list call (`gh issue list --repo "$REPO" --label "$ALARM_LABEL" --state open`), change `--json number` to `--json body,number`.

Run: `bash tests/run-pipeline-alarm-tests.sh`
Expected: FAIL on `the alarm list requests no body field, in any field order`. The old `'number,body'` assertion would have passed this mutation.

Revert: `git checkout -- scripts/pipeline-resume.sh`

- [ ] **Step 4: Mutation D, a per-alarm read must go red (temporary, MUST revert)**

In `scripts/pipeline-resume.sh`, inside the `for alarm in ...` close loop, add this as the loop body's first line:

```bash
  gh issue view "$alarm" --repo "$REPO" --json body >/dev/null 2>&1 || true
```

Run: `bash tests/run-pipeline-alarm-tests.sh`
Expected: FAIL on `no call reads alarm #7 on its own`.

Revert: `git checkout -- scripts/pipeline-resume.sh`

- [ ] **Step 5: Confirm green and clean**

Run: `bash tests/run-pipeline-alarm-tests.sh && shellcheck -x -e SC1091 tests/run-pipeline-alarm-tests.sh && git status --short`
Expected: the tests PASS, shellcheck prints nothing, and git status lists only `M tests/run-pipeline-alarm-tests.sh`.

- [ ] **Step 6: Commit**

```bash
git add tests/run-pipeline-alarm-tests.sh
git commit -m "test(alarm): the resume reads no alarm body in any field order (#537)"
```

### Task 3: Full Layer-1 suite

**Files:** none (verification only)

- [ ] **Step 1: Run the full suite**

Run: `bash tests/run-all.sh`
Expected: PASS, with no new failures.

- [ ] **Step 2: Confirm no production file changed**

Run: `git diff --stat origin/main -- scripts .github`
Expected: no output.
