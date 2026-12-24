# Headless enrichment through the Agent SDK (#758) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An opt-in `enrich_runtime=sdk` for the autopilot lane that runs headless `/enrich` through the Claude Agent SDK, so it draws the Max plan's API credit instead of the subscription.

**Architecture:** The existing SDK runner (`scripts/sdk-runner/run-agent-sdk.mjs`, #752) gains an optional `SETTING_SOURCES` env and a billing-refusal exit code `75`. A new `ENRICH_CMD` wrapper (`scripts/lib/agent-cmd-enrich-sdk.sh`) calls it with the key mapped from `AUTOPILOT_ANTHROPIC_API_KEY`. The config gets `enrich_runtime=cli|sdk`; the driver picks the wrapper from it, checks key and deps before any write, and on exit `75` logs without escalating and stops the run.

**Tech Stack:** Bash 5 (`set -euo pipefail`), Node 22 (`node --test`), `@anthropic-ai/claude-agent-sdk` 0.3.336, fixture tests with stubs.

**Spec:** `docs/superpowers/specs/2026-12-05-autopilot-enrich-agent-sdk-design.md`

## Global Constraints

- Default runtime is `cli`; with it, every existing autopilot test passes unchanged.
- Implement path unchanged: with `SETTING_SOURCES` unset the runner passes `settingSources: ["project"]` exactly as today.
- Default SDK model: `claude-sonnet-5`, always through `allowed_model_or_fallback` (`scripts/lib/blocked-models.sh`).
- The key never appears in argv or logs: export it inside the wrapper, never `env KEY=… cmd`.
- Billing-refusal exit code is exactly `75`.
- New test scripts are named `tests/run-*-tests.sh` so `tests/run-all.sh` discovers them; no network, no real `node` SDK call.
- `shellcheck -x -e SC1091` must pass on every touched script.

## Review Focus

1. A successful enrich whose final text happens to contain "usage limits" must **not** exit 75 — the text match only applies when the result `is_error` is true (Task 1 test).
2. A runtime of `sdk` with an explicit `ENRICH_CMD` env (tests, operator overrides) must not trigger the key/deps checks (Task 4 test).
3. `--dry-run` with `sdk` and no key must still run and exit 0 (Task 4 test).
4. Exit 75 on the first issue must stop the run: the second candidate is never enriched and no `gh issue edit` is made (Task 4 test).
5. `autopilot.sh --help` must still end at the exit-code-5 line after the header grows (existing test; Task 4 updates the `usage()` line range).

---

### Task 1: Runner — `SETTING_SOURCES` and billing-refusal exit 75

**Files:**
- Modify: `scripts/sdk-runner/run-agent-sdk.mjs`
- Test: `scripts/sdk-runner/run-agent-sdk.test.mjs`

**Interfaces:**
- Produces: env `SETTING_SOURCES` (comma list of `user`,`project`,`local`; unset/empty → `["project"]`; other token → exit 2); exit code `75` on billing refusal; exported helpers `parseSettingSources(value)` → `string[] | null` and `isBillingRefusal(messages)` → `boolean`.

- [ ] **Step 1: Write the failing tests** — append to `run-agent-sdk.test.mjs` (the file's `harness`, `ENV`, `SUCCESS` helpers already exist; extend the import line to `import { run, summarizeForLog, parseSettingSources, isBillingRefusal } from "./run-agent-sdk.mjs";`):

```js
test("SETTING_SOURCES unset keeps the implement default", async () => {
  const { deps, query } = harness([SUCCESS]);
  await run(deps);
  assert.deepEqual(query.calls[0].options.settingSources, ["project"]);
});

test("SETTING_SOURCES selects the listed sources", async () => {
  const { deps, query } = harness([SUCCESS], {}, { ...ENV, SETTING_SOURCES: "user,project,local" });
  assert.equal(await run(deps), 0);
  assert.deepEqual(query.calls[0].options.settingSources, ["user", "project", "local"]);
});

test("an unknown SETTING_SOURCES token is bad configuration", async () => {
  const { deps, query, writes } = harness([SUCCESS], {}, { ...ENV, SETTING_SOURCES: "user,bogus" });
  assert.equal(await run(deps), 2);
  assert.equal(query.calls.length, 0);
  assert.equal(writes["/t/out.json"], "[]");
});

test("parseSettingSources", () => {
  assert.deepEqual(parseSettingSources(undefined), ["project"]);
  assert.deepEqual(parseSettingSources(""), ["project"]);
  assert.deepEqual(parseSettingSources(" user , local "), ["user", "local"]);
  assert.equal(parseSettingSources("project,cloud"), null);
});

test("a billing_error assistant message exits 75", async () => {
  const msgs = [
    { type: "assistant", error: "billing_error", message: { content: [] } },
    { type: "result", subtype: "success", is_error: true, result: "API Error: 400" },
  ];
  const { deps } = harness(msgs);
  assert.equal(await run(deps), 75);
});

test("a usage-limit error result exits 75", async () => {
  const msgs = [{ type: "result", subtype: "success", is_error: true,
    result: "API Error: 400 You have reached your specified API usage limits." }];
  const { deps } = harness(msgs);
  assert.equal(await run(deps), 75);
});

test("a low credit balance error result exits 75", async () => {
  const msgs = [{ type: "result", subtype: "success", is_error: true,
    result: "Credit balance is too low" }];
  const { deps } = harness(msgs);
  assert.equal(await run(deps), 75);
});

test("a successful result mentioning usage limits is still success", async () => {
  const msgs = [{ type: "result", subtype: "success", is_error: false,
    result: "Documented the API usage limits behaviour." }];
  const { deps } = harness(msgs);
  assert.equal(await run(deps), 0);
  assert.equal(isBillingRefusal(msgs), false);
});

test("an ordinary error result still exits 1", async () => {
  const msgs = [{ type: "result", subtype: "error_during_execution", is_error: true, result: "boom" }];
  const { deps } = harness(msgs);
  assert.equal(await run(deps), 1);
});
```

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/run-sdk-runner-tests.sh`
Expected: FAIL — `parseSettingSources` / `isBillingRefusal` not exported; settingSources/75 assertions fail.

- [ ] **Step 3: Implement** in `run-agent-sdk.mjs`:

  - Header comment: add `SETTING_SOURCES` to the `Env:` line ("optional, comma list of user,project,local; default project (#758)") and `75 the API refused for billing — spend limit or credit (#758)` to the exit codes.
  - Below `REQUIRED`:

```js
const SETTING_SOURCE_NAMES = ["user", "project", "local"];
const BILLING_TEXT = /usage limits|credit balance is too low/i;
export const EXIT_API_UNAVAILABLE = 75;

// Setting sources for query(). Unset keeps the implement default (project
// only, which loads CLAUDE.md); enrich needs user too, for the user-level
// /enrich command and the enabled plugins (#758). null on an unknown token.
export function parseSettingSources(value) {
  const list = (value ?? "").split(",").map((s) => s.trim()).filter(Boolean);
  if (list.length === 0) return ["project"];
  return list.every((s) => SETTING_SOURCE_NAMES.includes(s)) ? list : null;
}

// True when the API refused for billing: the org spend limit or an empty
// credit balance. Not an agent failure, so the caller must not escalate it.
export function isBillingRefusal(messages) {
  if (messages.some((m) => m?.type === "assistant" && m.error === "billing_error")) return true;
  const result = messages.filter((m) => m?.type === "result").at(-1);
  return result?.is_error === true && typeof result.result === "string" && BILLING_TEXT.test(result.result);
}
```

- In `run()`, right after the `MAX_TURNS` check:

```js
  const settingSources = parseSettingSources(env.SETTING_SOURCES);
  if (!settingSources) {
    log(`SETTING_SOURCES must list only ${SETTING_SOURCE_NAMES.join(",")}, got ${JSON.stringify(env.SETTING_SOURCES)}`);
    await flush();
    return 2;
  }
```

- In the `query()` options replace `settingSources: ["project"],` with `settingSources,`.
- After the `finally` block, before `const result = …`:

```js
  if (isBillingRefusal(messages)) {
    log("API refused for billing (spend limit or credit balance)");
    return EXIT_API_UNAVAILABLE;
  }
```

- [ ] **Step 4: Run to verify they pass**

Run: `bash tests/run-sdk-runner-tests.sh`
Expected: all tests pass, including the existing "query options mirror the env".

- [ ] **Step 5: Commit**

```bash
git add scripts/sdk-runner/run-agent-sdk.mjs scripts/sdk-runner/run-agent-sdk.test.mjs
git commit -m "feat(sdk-runner): add SETTING_SOURCES and a billing-refusal exit code (#758)"
git push
```

---

### Task 2: Wrapper — `scripts/lib/agent-cmd-enrich-sdk.sh`

**Files:**
- Create: `scripts/lib/agent-cmd-enrich-sdk.sh` (mode 755)
- Test: `tests/run-agent-cmd-enrich-sdk-tests.sh` (new, mode 755)

**Interfaces:**
- Consumes: runner env contract from Task 1 (`PROMPT_FILE MODEL MAX_TURNS ALLOWED_TOOLS OUTPUT_FILE SETTING_SOURCES`, exit 75).
- Produces: `agent-cmd-enrich-sdk.sh <issue-number>`; env in: `AUTOPILOT_ANTHROPIC_API_KEY` (required), `MODEL`, `ENRICH_ACCEPT_LOW`, `ENRICH_MAX_TURNS` (default 300), `AUTOPILOT_LOG_DIR`, `ENRICH_SDK_RUNNER` (default `scripts/sdk-runner/run-agent-sdk.mjs`). Exit: runner's status verbatim; `2` on usage error or missing key.

- [ ] **Step 1: Write the failing test** `tests/run-agent-cmd-enrich-sdk-tests.sh`. Copy the prelude, colour, `section`/`pass`/`fail`/`assert_eq` helpers and the final summary block verbatim from `tests/run-agent-cmd-enrich-tests.sh`; the body:

```bash
WRAPPER="$ROOT/scripts/lib/agent-cmd-enrich-sdk.sh"

# A `node` stub on PATH: records the runner path, the env the runner would
# see and the prompt file, exits $STUB_RC.
mkdir -p "$TMPDIR_T/bin"
cat > "$TMPDIR_T/bin/node" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
{
  printf 'runner=%s\n' "$1"
  printf 'key=%s\n' "${ANTHROPIC_API_KEY-unset}"
  printf 'oauth=%s\n' "${CLAUDE_CODE_OAUTH_TOKEN-unset}"
  printf 'autopilot_key=%s\n' "${AUTOPILOT_ANTHROPIC_API_KEY-unset}"
  printf 'model=%s\n' "$MODEL"
  printf 'turns=%s\n' "$MAX_TURNS"
  printf 'tools=%s\n' "$ALLOWED_TOOLS"
  printf 'sources=%s\n' "$SETTING_SOURCES"
  printf 'output=%s\n' "$OUTPUT_FILE"
} > "$NODE_STUB_ENV"
cp "$PROMPT_FILE" "$NODE_STUB_PROMPT"
exit "${STUB_RC:-0}"
STUB
chmod +x "$TMPDIR_T/bin/node"
export PATH="$TMPDIR_T/bin:$PATH"
export NODE_STUB_ENV="$TMPDIR_T/env" NODE_STUB_PROMPT="$TMPDIR_T/prompt"
export AUTOPILOT_LOG_DIR="$TMPDIR_T/logs"
export AUTOPILOT_ANTHROPIC_API_KEY='sk-test-key'
export CLAUDE_CODE_OAUTH_TOKEN='oauth-test'
unset MODEL ENRICH_ACCEPT_LOW ENRICH_MAX_TURNS ENRICH_SDK_RUNNER

field() { sed -n "s/^$1=//p" "$NODE_STUB_ENV"; }

section "the prompt"

rc=0; "$WRAPPER" 758 || rc=$?
assert_eq "returns 0 when the runner succeeds" "0" "$rc"
assert_eq "prompt is the headless enrich command" "/enrich 758 --quick --headless" "$(cat "$NODE_STUB_PROMPT")"
rc=0; ENRICH_ACCEPT_LOW=1 "$WRAPPER" 758 || rc=$?
assert_eq "ENRICH_ACCEPT_LOW=1 adds --accept-low" "/enrich 758 --quick --headless --accept-low" "$(cat "$NODE_STUB_PROMPT")"
for v in 0 yes ''; do
  rc=0; ENRICH_ACCEPT_LOW="$v" "$WRAPPER" 758 || rc=$?
  assert_eq "ENRICH_ACCEPT_LOW='$v' stays strict" "/enrich 758 --quick --headless" "$(cat "$NODE_STUB_PROMPT")"
done

section "the runner env"

"$WRAPPER" 758
assert_eq "runs the SDK runner" "$ROOT/scripts/lib/../sdk-runner/run-agent-sdk.mjs" "$(field runner)"
assert_eq "maps the key to ANTHROPIC_API_KEY" "sk-test-key" "$(field key)"
assert_eq "drops the OAuth token" "unset" "$(field oauth)"
assert_eq "does not pass AUTOPILOT_ANTHROPIC_API_KEY on" "unset" "$(field autopilot_key)"
assert_eq "loads user, project and local settings" "user,project,local" "$(field sources)"
assert_eq "default model is Sonnet" "claude-sonnet-5" "$(field model)"
assert_eq "default turn budget" "300" "$(field turns)"
assert_eq "tool allowlist matches the CLI wrapper" "Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash" "$(field tools)"
assert_eq "execution log path" "$AUTOPILOT_LOG_DIR/enrich-758.json" "$(field output)"

MODEL=claude-opus-5 ENRICH_MAX_TURNS=120 "$WRAPPER" 758
assert_eq "MODEL overrides the default" "claude-opus-5" "$(field model)"
assert_eq "ENRICH_MAX_TURNS overrides the budget" "120" "$(field turns)"
MODEL=claude-fable-5-1 "$WRAPPER" 758 2>/dev/null
assert_eq "a blocked model falls back" "claude-sonnet-5" "$(field model)"
ENRICH_SDK_RUNNER=/x/runner.mjs "$WRAPPER" 758
assert_eq "ENRICH_SDK_RUNNER overrides the runner" "/x/runner.mjs" "$(field runner)"

section "exit status"

rc=0; STUB_RC=75 "$WRAPPER" 758 || rc=$?
assert_eq "a billing refusal (75) passes through" "75" "$rc"
rc=0; STUB_RC=1 "$WRAPPER" 758 || rc=$?
assert_eq "a runner failure passes through" "1" "$rc"

section "usage"

rc=0; "$WRAPPER" >/dev/null 2>&1 || rc=$?
assert_eq "missing issue number is a usage error" "2" "$rc"
rc=0; "$WRAPPER" abc >/dev/null 2>&1 || rc=$?
assert_eq "non-numeric issue is a usage error" "2" "$rc"
rm -f "$NODE_STUB_ENV"
rc=0; AUTOPILOT_ANTHROPIC_API_KEY='' "$WRAPPER" 758 >/dev/null 2>&1 || rc=$?
assert_eq "a missing key exits 2" "2" "$rc"
if [[ -e "$NODE_STUB_ENV" ]]; then fail "a missing key never starts the runner"; else pass "a missing key never starts the runner"; fi
if grep -rq 'sk-test-key' "$AUTOPILOT_LOG_DIR"; then fail "the key is not written to the log dir"; else pass "the key is not written to the log dir"; fi
```

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-agent-cmd-enrich-sdk-tests.sh`
Expected: FAIL — wrapper does not exist.

- [ ] **Step 3: Implement** `scripts/lib/agent-cmd-enrich-sdk.sh`:

```bash
#!/usr/bin/env bash
#
# agent-cmd-enrich-sdk.sh — autopilot.sh's ENRICH_CMD for enrich_runtime=sdk (#758).
#   Contract: ENRICH_CMD <issue-number>   (the same as agent-cmd-enrich.sh)
#
# Runs ONE headless quick-mode enrichment through the Claude Agent SDK
# (scripts/sdk-runner/run-agent-sdk.mjs) instead of `claude --print`. The Max
# plan's monthly API credit covers the Agent SDK but not Claude Code, so this
# path bills the credit, not the subscription.
#
# The unit strips ANTHROPIC_API_KEY so CLI sessions never see it. The key comes
# in as AUTOPILOT_ANTHROPIC_API_KEY (autopilot.env) and is exported as
# ANTHROPIC_API_KEY for the runner only, with CLAUDE_CODE_OAUTH_TOKEN removed.
# Exported, never passed as `env KEY=…`, so it stays out of argv.
#
# Settings user,project,local load the user-level /enrich command,
# ~/.claude/CLAUDE.md and the enabled plugins, as the CLI does.
#
# Env: AUTOPILOT_ANTHROPIC_API_KEY (required), MODEL (default claude-sonnet-5,
# through the blocked-models denylist), ENRICH_ACCEPT_LOW (1 appends
# --accept-low, #550), ENRICH_MAX_TURNS (default 300), AUTOPILOT_LOG_DIR,
# ENRICH_SDK_RUNNER (default: the runner in this clone).
#
# Writes $AUTOPILOT_LOG_DIR/enrich-<n>.prompt, .log (sanitized summary and
# runner stderr) and .json (full execution log).
#
# Exits with the runner's status (75 = the API refused for billing); 2 on usage
# error or a missing key.
set -euo pipefail
IFS=$'\n\t'

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/blocked-models.sh disable=SC1091
source "$LIB_DIR/blocked-models.sh"

issue="${1:-}"
if ! [[ "$issue" =~ ^[0-9]+$ ]]; then
  printf 'usage: %s <issue-number>\n' "$(basename "$0")" >&2
  exit 2
fi
if [[ -z "${AUTOPILOT_ANTHROPIC_API_KEY:-}" ]]; then
  printf 'error: AUTOPILOT_ANTHROPIC_API_KEY is not set (see docs/AUTOPILOT.md)\n' >&2
  exit 2
fi

model="$(allowed_model_or_fallback "${MODEL:-claude-sonnet-5}")"
runner="${ENRICH_SDK_RUNNER:-$LIB_DIR/../sdk-runner/run-agent-sdk.mjs}"
log_dir="${AUTOPILOT_LOG_DIR:-${TMPDIR:-/tmp}}"
mkdir -p "$log_dir"

prompt="/enrich $issue --quick --headless"
if [[ "${ENRICH_ACCEPT_LOW:-0}" == "1" ]]; then
  prompt+=" --accept-low"
fi
printf '%s' "$prompt" > "$log_dir/enrich-$issue.prompt"

export ANTHROPIC_API_KEY="$AUTOPILOT_ANTHROPIC_API_KEY"
unset AUTOPILOT_ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN

PROMPT_FILE="$log_dir/enrich-$issue.prompt" \
MODEL="$model" \
MAX_TURNS="${ENRICH_MAX_TURNS:-300}" \
ALLOWED_TOOLS='Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash' \
SETTING_SOURCES='user,project,local' \
OUTPUT_FILE="$log_dir/enrich-$issue.json" \
  node "$runner" > "$log_dir/enrich-$issue.log" 2>&1
```

`chmod +x scripts/lib/agent-cmd-enrich-sdk.sh tests/run-agent-cmd-enrich-sdk-tests.sh`.

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/run-agent-cmd-enrich-sdk-tests.sh && shellcheck -x -e SC1091 scripts/lib/agent-cmd-enrich-sdk.sh tests/run-agent-cmd-enrich-sdk-tests.sh`
Expected: all pass, no shellcheck findings.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/agent-cmd-enrich-sdk.sh tests/run-agent-cmd-enrich-sdk-tests.sh
git commit -m "feat(autopilot): add the Agent SDK enrich wrapper (#758)"
git push
```

---

### Task 3: Config — `enrich_runtime=cli|sdk`

**Files:**
- Modify: `scripts/lib/autopilot-config.sh`
- Test: `tests/run-autopilot-config-tests.sh`

**Interfaces:**
- Produces: global `AUTOPILOT_ENRICH_RUNTIME` (`cli` default, or `sdk`), reset on every `load_autopilot_config`.

- [ ] **Step 1: Write the failing tests** — add a section before the final summary block of `tests/run-autopilot-config-tests.sh`:

```bash
section "enrich_runtime= (#758)"

rc=0; load_autopilot_config "$TMPDIR_T/minimal.conf" >/dev/null 2>&1 || rc=$?
assert_eq "enrich_runtime defaults to cli" "cli" "$AUTOPILOT_ENRICH_RUNTIME"

printf 'enrich_runtime=sdk\nrepo=o/r:ci.yml\n' > "$TMPDIR_T/sdk.conf"
rc=0; load_autopilot_config "$TMPDIR_T/sdk.conf" >/dev/null 2>&1 || rc=$?
assert_eq "enrich_runtime=sdk returns 0" "0" "$rc"
assert_eq "enrich_runtime=sdk parsed" "sdk" "$AUTOPILOT_ENRICH_RUNTIME"

rc=0; load_autopilot_config "$TMPDIR_T/minimal.conf" >/dev/null 2>&1 || rc=$?
assert_eq "a reload resets enrich_runtime to cli" "cli" "$AUTOPILOT_ENRICH_RUNTIME"

printf 'repo=o/r:ci.yml\nenrich_runtime=api\n' > "$TMPDIR_T/bad-runtime.conf"
rc=0; err="$(load_autopilot_config "$TMPDIR_T/bad-runtime.conf" 2>&1)" || rc=$?
assert_eq "a bad enrich_runtime is rejected" "1" "$rc"
case "$err" in
  *"bad-runtime.conf:2: enrich_runtime must be cli or sdk: api"*) pass "the error names line and value" ;;
  *) fail "the error names line and value" "error was: $err" ;;
esac
```

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-autopilot-config-tests.sh`
Expected: FAIL — `AUTOPILOT_ENRICH_RUNTIME` unbound / unknown key.

- [ ] **Step 3: Implement** in `scripts/lib/autopilot-config.sh`:

  - Header list, after `AUTOPILOT_ENRICH_TIMEOUT`:
    `#   AUTOPILOT_ENRICH_RUNTIME  cli (default, claude --print) or sdk (the Agent SDK, #758)`
  - In `load_autopilot_config`, after `AUTOPILOT_ENRICH_TIMEOUT=1800`:

    ```bash
      # shellcheck disable=SC2034  # consumed by the caller after sourcing, not in this file
      AUTOPILOT_ENRICH_RUNTIME=cli
    ```

  - A case arm after `enrich_timeout)`:

    ```bash
          enrich_runtime)
            if [[ "$value" != cli && "$value" != sdk ]]; then
              printf 'error: %s:%d: enrich_runtime must be cli or sdk: %s\n' "$file" "$lineno" "$value" >&2
              return 1
            fi
            # shellcheck disable=SC2034  # consumed by the caller after sourcing, not in this file
            AUTOPILOT_ENRICH_RUNTIME="$value"
            ;;
    ```

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/run-autopilot-config-tests.sh && shellcheck -x -e SC1091 scripts/lib/autopilot-config.sh`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/autopilot-config.sh tests/run-autopilot-config-tests.sh
git commit -m "feat(autopilot): add the enrich_runtime config key (#758)"
git push
```

---

### Task 4: Driver — pick the runtime, check it, stop on a billing refusal

**Files:**
- Modify: `scripts/autopilot.sh`
- Test: `tests/run-autopilot-driver-tests.sh`

**Interfaces:**
- Consumes: `AUTOPILOT_ENRICH_RUNTIME` (Task 3), wrapper path `scripts/lib/agent-cmd-enrich-sdk.sh` (Task 2), exit 75 (Tasks 1–2).
- Produces: `resolve_enrich_cmd`, `require_sdk_runtime`, env `AUTOPILOT_SDK_RUNNER_DIR` (default `$ROOT/scripts/sdk-runner`), global `AUTOPILOT_STOP`.

- [ ] **Step 1: Write the failing tests** — add a section before the "the unit loads GH_TOKEN through direnv (#509)" section of `tests/run-autopilot-driver-tests.sh` (it reuses `gh-clean.map`, `enrich-stub.sh`, `ENRICH_STUB_LOG`, `GH_MOCK_LOG`, `AUTOPILOT_CACHE_DIR` defined earlier in the file):

```bash
section "the SDK runtime (#758)"

printf 'max_per_run=2\nenrich_runtime=sdk\nrepo=o/r:ci.yml\n' > "$TMPDIR_T/ap-sdk.conf"
mkdir -p "$TMPDIR_T/sdk-empty" "$TMPDIR_T/sdk-ok/node_modules/@anthropic-ai/claude-agent-sdk"

rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
rc=0; out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" env -u ENRICH_CMD -u AUTOPILOT_ANTHROPIC_API_KEY \
  AUTOPILOT_SDK_RUNNER_DIR="$TMPDIR_T/sdk-ok" "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" 2>&1)" || rc=$?
assert_eq "sdk without the key exits 4" "4" "$rc"
case "$out" in
  *AUTOPILOT_ANTHROPIC_API_KEY*) pass "the error names the key variable" ;;
  *) fail "the error names the key variable" "output was: $out" ;;
esac
if grep -q 'issue edit' "$GH_MOCK_LOG"; then fail "no issue write without the key"; else pass "no issue write without the key"; fi

rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"
rc=0; GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" env -u ENRICH_CMD AUTOPILOT_ANTHROPIC_API_KEY=k \
  AUTOPILOT_SDK_RUNNER_DIR="$TMPDIR_T/sdk-empty" "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" >/dev/null 2>&1 || rc=$?
assert_eq "sdk without the runner's node_modules exits 3" "3" "$rc"

rm -rf "$AUTOPILOT_CACHE_DIR"
rc=0; out="$(env -u ENRICH_CMD -u AUTOPILOT_ANTHROPIC_API_KEY \
  "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" --dry-run 2>&1)" || rc=$?
assert_eq "a dry run with sdk and no key still exits 0" "0" "$rc"
case "$out" in
  *"would: enrich headless via sdk, then dispatch"*) pass "the dry run names the sdk runtime" ;;
  *) fail "the dry run names the sdk runtime" "output was: $out" ;;
esac

rm -rf "$AUTOPILOT_CACHE_DIR"
out="$("$DRIVER" --config "$TMPDIR_T/ap.conf" --dry-run --max 1 2>&1)"
case "$out" in
  *"via sdk"*) fail "a cli dry run does not mention sdk" "output was: $out" ;;
  *) pass "a cli dry run does not mention sdk" ;;
esac

# An explicit ENRICH_CMD wins: no key or deps check, the stub runs.
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
rc=0; GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" env -u AUTOPILOT_ANTHROPIC_API_KEY \
  "$DRIVER" --config "$TMPDIR_T/ap-sdk.conf" --max 1 >/dev/null 2>&1 || rc=$?
assert_eq "an explicit ENRICH_CMD skips the sdk checks" "0" "$rc"
assert_eq "an explicit ENRICH_CMD is the command that runs" "41" "$(cat "$ENRICH_STUB_LOG")"

# A billing refusal: logged, not escalated, and the run stops.
rm -rf "$AUTOPILOT_CACHE_DIR"; : > "$GH_MOCK_LOG"; : > "$ENRICH_STUB_LOG"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-clean.map" ENRICH_RC=75 \
  "$DRIVER" --config "$TMPDIR_T/ap.conf" --max 2 2>&1)"
case "$out" in
  *"o/r#41 skipped (API unavailable — spend limit or credit; not escalated)"*) pass "exit 75 logs the skip" ;;
  *) fail "exit 75 logs the skip" "output was: $out" ;;
esac
assert_eq "exit 75 stops the run before the next issue" "41" "$(cat "$ENRICH_STUB_LOG")"
if grep -q 'issue edit' "$GH_MOCK_LOG"; then
  fail "exit 75 writes no label" "$(grep 'issue edit' "$GH_MOCK_LOG")"
else
  pass "exit 75 writes no label"
fi

# resolve_enrich_cmd, called on the sourced driver.
resolved="$(ENRICH_CMD='' bash -c 'source "$1"; AUTOPILOT_ENRICH_RUNTIME=sdk; resolve_enrich_cmd; printf %s "$ENRICH_CMD"' _ "$DRIVER")"
assert_eq "sdk resolves to the SDK wrapper" "$ROOT/scripts/lib/agent-cmd-enrich-sdk.sh" "$resolved"
resolved="$(ENRICH_CMD='' bash -c 'source "$1"; AUTOPILOT_ENRICH_RUNTIME=cli; resolve_enrich_cmd; printf %s "$ENRICH_CMD"' _ "$DRIVER")"
assert_eq "cli resolves to the CLI wrapper" "$ROOT/scripts/lib/agent-cmd-enrich.sh" "$resolved"
```

Note: `tests/fixtures/autopilot/issues-mixed.json` has several eligible issues (41, 46, 47, …; 41 is the oldest), so with `--max 2` a run that does not stop would enrich a second one; the "stops the run" assertion is therefore not vacuous. Keep `ROOT` as defined at the top of the test file.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-autopilot-driver-tests.sh`
Expected: FAIL on the new section.

- [ ] **Step 3: Implement** in `scripts/autopilot.sh`:

  - Header `Env:` block: change the `ENRICH_CMD` line to
    `#   ENRICH_CMD              per-issue enrich command. Default by enrich_runtime: scripts/lib/agent-cmd-enrich.sh (cli) or agent-cmd-enrich-sdk.sh (sdk, #758)`
    and add after the `MODEL` line:

    ```text
    #   AUTOPILOT_ANTHROPIC_API_KEY  the API key for enrich_runtime=sdk (autopilot.env)
    #   AUTOPILOT_SDK_RUNNER_DIR     the SDK runner dir. Default scripts/sdk-runner
    ```

  - Exit codes: `3  missing dependency (with enrich_runtime=sdk also node or the runner's node_modules)` and `4  config invalid or unreadable, or enrich_runtime=sdk without AUTOPILOT_ANTHROPIC_API_KEY`.
  - `usage()` prints a fixed line range (`sed -n '3,50p'`). After editing the header, set the range end to the line holding the last exit-code-5 text (the line before `set -euo pipefail`), so the existing help tests still pass.
  - Replace `ENRICH_CMD="${ENRICH_CMD:-$ROOT/scripts/lib/agent-cmd-enrich.sh}"` with:

    ```bash
    ENRICH_CMD="${ENRICH_CMD:-}"
    SDK_RUNNER_DIR="${AUTOPILOT_SDK_RUNNER_DIR:-$ROOT/scripts/sdk-runner}"
    SDK_ENRICH_CMD="$ROOT/scripts/lib/agent-cmd-enrich-sdk.sh"
    AUTOPILOT_STOP=0
    ```

  - New functions after `require_gh_token`:

    ```bash
    # The per-issue enrich command (#758): an explicit ENRICH_CMD wins, else the
    # config's enrich_runtime picks the CLI or the Agent SDK wrapper.
    resolve_enrich_cmd() {
      [[ -n "$ENRICH_CMD" ]] && return 0
      if [[ "${AUTOPILOT_ENRICH_RUNTIME:-cli}" == sdk ]]; then
        ENRICH_CMD="$SDK_ENRICH_CMD"
      else
        ENRICH_CMD="$ROOT/scripts/lib/agent-cmd-enrich.sh"
      fi
    }

    # With the SDK wrapper, a missing key or runner would fail every issue and
    # escalate each one to needs-human. Refuse the run before any write instead.
    require_sdk_runtime() {
      [[ "$ENRICH_CMD" == "$SDK_ENRICH_CMD" ]] || return 0
      [[ -n "${AUTOPILOT_ANTHROPIC_API_KEY:-}" ]] \
        || die 'enrich_runtime=sdk needs AUTOPILOT_ANTHROPIC_API_KEY in autopilot.env (see docs/AUTOPILOT.md)' 4
      command -v node >/dev/null 2>&1 || die 'missing dependency: node (enrich_runtime=sdk)' 3
      [[ -d "$SDK_RUNNER_DIR/node_modules/@anthropic-ai/claude-agent-sdk" ]] \
        || die "missing dependency: run 'npm ci' in $SDK_RUNNER_DIR (enrich_runtime=sdk)" 3
    }
    ```

  - In `main`, right after the `MAX_OVERRIDE` line:

    ```bash
      resolve_enrich_cmd
      (( DRY_RUN )) || require_sdk_runtime
    ```

  - In `process_issue`, after the `enrich_only` block:

    ```bash
      if [[ "${AUTOPILOT_ENRICH_RUNTIME:-cli}" == sdk ]]; then
        mode+=' via sdk'
      fi
    ```

  - In `process_issue`, directly after the `( cd "$dir" && … ) || rc=$?` line, before `if (( rc != 0 ))`:

    ```bash
      # 75: the API refused for billing — org spend limit or credit (#758). Not
      # the issue's fault, so no needs-human; every further issue would hit the
      # same wall, so the run stops.
      if (( rc == 75 )); then
        log_issue "$repo" "$n" "skipped (API unavailable — spend limit or credit; not escalated)"
        AUTOPILOT_STOP=1
        return 0
      fi
    ```

  - In `main`'s inner loop, after `remaining=$((remaining - 1))`:

    ```bash
          if (( AUTOPILOT_STOP )); then
            log "stopping: API unavailable"
            break 2
          fi
    ```

- [ ] **Step 4: Run to verify it passes**

Run: `bash tests/run-autopilot-driver-tests.sh && bash tests/run-all.sh && shellcheck -x -e SC1091 scripts/autopilot.sh tests/run-autopilot-driver-tests.sh`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add scripts/autopilot.sh tests/run-autopilot-driver-tests.sh tests/fixtures
git commit -m "feat(autopilot): select the enrich runtime and stop on a billing refusal (#758)"
git push
```

---

### Task 5: Docs, config example, unit comment

**Files:**
- Modify: `docs/AUTOPILOT.md`, `setup/autopilot.conf.example`, `setup/agent-autopilot.service`

- [ ] **Step 1: `setup/autopilot.conf.example`** — after the `enrich_timeout` block:

```text
# Optional: the enrich runtime. cli (default) runs each enrichment in
# `claude --print` and bills the Max subscription. sdk runs it through the
# Claude Agent SDK and bills the Max plan's monthly API credit (#758). sdk
# needs AUTOPILOT_ANTHROPIC_API_KEY in autopilot.env and `npm ci` in
# scripts/sdk-runner — see docs/AUTOPILOT.md.
#enrich_runtime=sdk
```

- [ ] **Step 2: `setup/agent-autopilot.service`** — in the comment block above `EnvironmentFile=`, add:

```text
# With enrich_runtime=sdk (#758) this file also holds
#   AUTOPILOT_ANTHROPIC_API_KEY=…
# under that name on purpose: the `env -u ANTHROPIC_API_KEY` below still
# strips the plain name, so CLI sessions never see a key, and the SDK wrapper
# hands it to the Agent SDK process alone.
```

- [ ] **Step 3: `docs/AUTOPILOT.md`** — a new section `## Enriching on the API credit (SDK runtime)` before `## Setup`, covering:
  - What: `enrich_runtime=sdk` in `autopilot.conf` runs the same headless `/enrich` through the Claude Agent SDK; the Max plan's monthly API credit covers the SDK, not Claude Code (#752), so this moves enrichment off the 5-hour subscription limit (#456).
  - Setup: `npm ci` in `scripts/sdk-runner`; `AUTOPILOT_ANTHROPIC_API_KEY=…` in `autopilot.env` (0600); why not `ANTHROPIC_API_KEY` (the unit strips it).
  - Model: `claude-sonnet-5` unless `MODEL` is set in `autopilot.env`; Fable is refused.
  - Spend limit: the Console org spend limit counts credit-funded usage and pauses the API when hit. The run then logs `skipped (API unavailable — spend limit or credit; not escalated)` and stops; no `needs-human`. If a session had already taken the `enrichment-ongoing` lock, that lock stays — see "When something is wedged".
  - Verify: after the first run, `enrich-<n>.json` in the log dir shows `"apiKeySource"` in the init message and `total_cost_usd` in the result; the Console's "API credit (Max)" balance drops.
  - A one-line pointer from `## Reading the log` to the new skip line.

- [ ] **Step 4: Verify**

Run: `bash tests/run-all.sh`
Expected: all pass (doc tests included).

- [ ] **Step 5: Commit**

```bash
git add docs/AUTOPILOT.md setup/autopilot.conf.example setup/agent-autopilot.service
git commit -m "docs(autopilot): document the Agent SDK enrich runtime (#758)"
git push
```
