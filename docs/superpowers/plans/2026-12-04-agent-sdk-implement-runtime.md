# Agent SDK runtime for the Claude implement step (#752) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When a repo sets `ANTHROPIC_API_KEY`, the Claude implement step runs through the Claude Agent SDK (which the Max plan's monthly API credit covers) instead of `claude-code-base-action` (which it does not).

**Architecture:** A small Node runner (`scripts/sdk-runner/run-agent-sdk.mjs`) calls the SDK's `query()` with the same prompt, model, turn budget and tool allowlist as the base action, and writes the same JSON-array execution log. `agent-implement.yml` gains a `Detect API key` step. With the key set, it runs the SDK steps. Without it, it runs the base action on the OAuth token, exactly as before #540. Both paths feed the existing upload and adapt steps through an `execution_file` fallback.

**Tech Stack:** Node 22 (ESM, `node:test`), `@anthropic-ai/claude-agent-sdk` (exact pin), GitHub Actions YAML, bash + python3/PyYAML structural tests.

**Spec:** `docs/superpowers/specs/2026-12-04-agent-sdk-implement-runtime-design.md`

## Global Constraints

- The SDK is pinned to an exact version in `package.json` (`"0.3.336"` or newer at implementation time, never a range) and installed with `npm ci` from the committed `package-lock.json`.
- The runner lives under `scripts/sdk-runner/`, because consumers sparse-check out only `scripts`, `tests/mocks` and `tests/fixtures` (`agent-implement.yml:567-570`).
- The base action never receives `ANTHROPIC_API_KEY`. Review and self-fix never receive it either.
- `secrets.ANTHROPIC_API_KEY` may be referenced in exactly two steps: `Detect API key` and `Run Claude Agent SDK`.
- Every third-party action is pinned by full commit SHA with a version comment. `actions/setup-node` is `49933ea5288caeca8642d1e84afbd3f7d6820020  # v4.4.0`.
- Do not set `CLAUDE_CODE_ENTRYPOINT` or otherwise disguise the CLI as the SDK.
- The unit tests must run **without** `node_modules` and without network. The runner must not import the SDK statically.
- The secret declarations from #540 stay as they are in `agent-implement.yml`, `claude-implement.yml`, `agent.yml` and `scripts/onboard-consumer.sh`.
- Review and self-fix, the #713 fallback, the #751 report and the OpenCode/Azure DevOps paths are out of scope. Do not touch them.

## Review Focus

1. **Non-numeric or zero `MAX_TURNS`** (for example an empty triage output). The runner exits 2 and writes `[]`, and never calls `query`. Test: Task 1, "MAX_TURNS invalid".
2. **`query()` throws before yielding anything** (bad key, network). `OUTPUT_FILE` still holds a valid JSON array (`[]`) and the exit code is 1, so the adapt step does not choke on a missing or corrupt file. Test: Task 1, "throws before first message".
3. **Several `result` messages in one stream.** The last one decides the exit code, matching the adapt step's `map(select(.type == "result")) | last`. Test: Task 1, "last result wins".
4. **`ALLOWED_TOOLS` with spaces or a trailing comma** (`"Edit, Read,"`) becomes `["Edit","Read"]`, with no empty tool name. Test: Task 1, "allowedTools split".
5. **The CI test job has no `node_modules`.** The unit test imports the runner module, so a top-level SDK import would fail CI. Test: Task 1's tests run before `npm ci`, and Step 4 says so explicitly.

---

## File Structure

| File | Action | Responsibility |
|---|---|---|
| `scripts/sdk-runner/package.json` | Create | Pins the SDK; `"type": "module"`; private |
| `scripts/sdk-runner/package-lock.json` | Create (generated) | Lockfile for `npm ci` |
| `scripts/sdk-runner/run-agent-sdk.mjs` | Create | Env → `query()` options → JSON-array log → exit code |
| `scripts/sdk-runner/run-agent-sdk.test.mjs` | Create | `node:test` unit tests with a fake `query` |
| `tests/run-sdk-runner-tests.sh` | Create | Wraps `node --test`, so `tests/run-all.sh` and CI pick it up |
| `.gitignore` | Modify | Ignore `scripts/sdk-runner/node_modules/` |
| `tests/run-api-key-billing-tests.sh` | Rewrite checker + mutations | Structural guard for the #752 credential routing |
| `.github/workflows/agent-implement.yml` | Modify (~lines 815-912, 1104-1107) | Detect step, gated base action, SDK steps, execution_file fallback |
| `docs/CONSUMER-SETUP.md` | Modify (lines 76-110) | Describe the SDK path, the credit order and how to verify it |

---

### Task 1: SDK runner script with unit tests

**Files:**
- Create: `scripts/sdk-runner/package.json`
- Create: `scripts/sdk-runner/package-lock.json` (generated)
- Create: `scripts/sdk-runner/run-agent-sdk.mjs`
- Create: `scripts/sdk-runner/run-agent-sdk.test.mjs`
- Create: `tests/run-sdk-runner-tests.sh`
- Modify: `.gitignore`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `export async function run({ query, env, cwd, writeFile, readPrompt, log }) → Promise<0|1|2>`.
  - The CLI entry `node scripts/sdk-runner/run-agent-sdk.mjs`. It reads env `PROMPT_FILE`, `MODEL`, `MAX_TURNS`, `ALLOWED_TOOLS` and `OUTPUT_FILE`, runs in `process.cwd()`, and sets `process.exitCode`.
  - The SDK reads `ANTHROPIC_API_KEY` from the inherited environment.

- [ ] **Step 1: Write the failing tests**

Create `scripts/sdk-runner/run-agent-sdk.test.mjs`:

```js
// Unit tests for run-agent-sdk.mjs (#752). A fake query() stands in for the
// SDK, so these run without node_modules and without network.
import { test } from "node:test";
import assert from "node:assert/strict";
import { run } from "./run-agent-sdk.mjs";

const ENV = {
  PROMPT_FILE: "/w/prompt.md",
  MODEL: "claude-opus-5-5",
  MAX_TURNS: "40",
  ALLOWED_TOOLS: "Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash",
  OUTPUT_FILE: "/t/out.json",
};
const SUCCESS = { type: "result", subtype: "success", is_error: false, total_cost_usd: 0.02 };

function fakeQuery(messages, { throwAt } = {}) {
  const calls = [];
  const query = (args) => {
    calls.push(args);
    return (async function* () {
      for (let i = 0; i <= messages.length; i++) {
        if (i === throwAt) throw new Error("boom");
        if (i < messages.length) yield messages[i];
      }
    })();
  };
  query.calls = calls;
  return query;
}

function harness(messages, opts = {}, env = ENV) {
  const writes = {};
  const query = fakeQuery(messages, opts);
  const deps = {
    query,
    env,
    cwd: "/w",
    writeFile: async (p, data) => { writes[p] = data; },
    readPrompt: async () => "do the thing",
    log: () => {},
  };
  return { deps, query, writes };
}

test("query options mirror the env", async () => {
  const { deps, query } = harness([SUCCESS]);
  await run(deps);
  assert.equal(query.calls.length, 1);
  const { prompt, options } = query.calls[0];
  assert.equal(prompt, "do the thing");
  assert.equal(options.model, "claude-opus-5-5");
  assert.equal(options.maxTurns, 40);
  assert.deepEqual(options.allowedTools,
    ["Edit", "Write", "Read", "Glob", "Grep", "MultiEdit", "TodoWrite", "Bash"]);
  assert.equal(options.cwd, "/w");
  assert.deepEqual(options.settingSources, ["project"]);
  assert.deepEqual(options.systemPrompt, { type: "preset", preset: "claude_code" });
});

test("allowedTools split drops spaces and empty entries", async () => {
  const { deps, query } = harness([SUCCESS], {}, { ...ENV, ALLOWED_TOOLS: "Edit, Read," });
  await run(deps);
  assert.deepEqual(query.calls[0].options.allowedTools, ["Edit", "Read"]);
});

test("all messages land in OUTPUT_FILE as one JSON array", async () => {
  const init = { type: "system", subtype: "init", apiKeySource: "ANTHROPIC_API_KEY" };
  const asst = { type: "assistant", message: { content: [] } };
  const { deps, writes } = harness([init, asst, SUCCESS]);
  assert.equal(await run(deps), 0);
  assert.deepEqual(JSON.parse(writes["/t/out.json"]), [init, asst, SUCCESS]);
});

test("exit 1 on is_error: true", async () => {
  const { deps } = harness([{ ...SUCCESS, is_error: true }]);
  assert.equal(await run(deps), 1);
});

test("exit 1 on a non-success subtype", async () => {
  const { deps } = harness([{ type: "result", subtype: "error_max_turns", is_error: false }]);
  assert.equal(await run(deps), 1);
});

test("exit 1 when no result message arrives", async () => {
  const { deps } = harness([{ type: "assistant", message: { content: [] } }]);
  assert.equal(await run(deps), 1);
});

test("last result wins", async () => {
  const { deps } = harness([SUCCESS, { type: "result", subtype: "error_during_execution", is_error: true }]);
  assert.equal(await run(deps), 1);
});

test("log is written when query throws mid-stream", async () => {
  const init = { type: "system", subtype: "init" };
  const { deps, writes } = harness([init, SUCCESS], { throwAt: 1 });
  assert.equal(await run(deps), 1);
  assert.deepEqual(JSON.parse(writes["/t/out.json"]), [init]);
});

test("throws before first message: [] is written, exit 1", async () => {
  const { deps, writes } = harness([SUCCESS], { throwAt: 0 });
  assert.equal(await run(deps), 1);
  assert.deepEqual(JSON.parse(writes["/t/out.json"]), []);
});

for (const key of ["PROMPT_FILE", "MODEL", "MAX_TURNS", "ALLOWED_TOOLS"]) {
  test(`exit 2 when ${key} is missing, query never called`, async () => {
    const env = { ...ENV };
    delete env[key];
    const { deps, query, writes } = harness([SUCCESS], {}, env);
    assert.equal(await run(deps), 2);
    assert.equal(query.calls.length, 0);
    assert.deepEqual(JSON.parse(writes["/t/out.json"]), []);
  });
}

test("exit 2 when OUTPUT_FILE is missing", async () => {
  const env = { ...ENV };
  delete env.OUTPUT_FILE;
  const { deps, query } = harness([SUCCESS], {}, env);
  assert.equal(await run(deps), 2);
  assert.equal(query.calls.length, 0);
});

for (const bad of ["abc", "0", "-3", ""]) {
  test(`MAX_TURNS invalid (${JSON.stringify(bad)}): exit 2`, async () => {
    const { deps, query } = harness([SUCCESS], {}, { ...ENV, MAX_TURNS: bad });
    assert.equal(await run(deps), 2);
    assert.equal(query.calls.length, 0);
  });
}

test("exit 2 when the prompt file cannot be read", async () => {
  const { deps, query } = harness([SUCCESS]);
  deps.readPrompt = async () => { throw new Error("ENOENT"); };
  assert.equal(await run(deps), 2);
  assert.equal(query.calls.length, 0);
});
```

Create `tests/run-sdk-runner-tests.sh`:

```bash
#!/usr/bin/env bash
#
# run-sdk-runner-tests.sh — Layer-1 unit tests for scripts/sdk-runner (#752).
#
# The tests inject a fake query(), so they need neither node_modules nor
# network: CI's test job never runs `npm ci`.
#
# Usage: tests/run-sdk-runner-tests.sh
# Exit codes: 0 all pass; 1 a test failed or node is missing.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if ! command -v node >/dev/null 2>&1; then
  printf 'error: node not found; scripts/sdk-runner tests need Node 22+\n' >&2
  exit 1
fi
node --test "$ROOT/scripts/sdk-runner/run-agent-sdk.test.mjs"
```

Run `chmod +x tests/run-sdk-runner-tests.sh`.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-sdk-runner-tests.sh`
Expected: FAIL with `Cannot find module '.../scripts/sdk-runner/run-agent-sdk.mjs'`.

- [ ] **Step 3: Write the implementation**

Create `scripts/sdk-runner/package.json`:

```json
{
  "name": "agent-workflow-sdk-runner",
  "private": true,
  "type": "module",
  "description": "Runs the Claude implement step through the Claude Agent SDK (#752)",
  "dependencies": {
    "@anthropic-ai/claude-agent-sdk": "0.3.336"
  }
}
```

If `npm view @anthropic-ai/claude-agent-sdk version` reports something newer, pin that exact version instead. Never use `^` or `~`.

Create `scripts/sdk-runner/run-agent-sdk.mjs`:

```js
// run-agent-sdk.mjs — the Claude implement step via the Claude Agent SDK (#752).
//
// The Max plan's monthly API credit covers the Agent SDK but not Claude Code,
// so with ANTHROPIC_API_KEY set the pipeline runs the agent through this
// script instead of claude-code-base-action. It mirrors that action:
// same prompt, model, turn budget and tool allowlist, project settings
// (CLAUDE.md) loaded, the claude_code system prompt, and the same execution
// log shape (one JSON array of every message), so the adapt step, artifact
// upload, gate and cost report work unchanged.
//
// Env: PROMPT_FILE MODEL MAX_TURNS ALLOWED_TOOLS OUTPUT_FILE. The SDK reads
// ANTHROPIC_API_KEY itself. Runs in the current directory.
//
// Exit codes: 0 final result is success; 1 agent error, non-success result or
// no result; 2 bad configuration. OUTPUT_FILE is written in every case where
// it is known, so a failed run stays diagnosable.
import { readFile, writeFile as fsWriteFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

const REQUIRED = ["PROMPT_FILE", "MODEL", "MAX_TURNS", "ALLOWED_TOOLS", "OUTPUT_FILE"];

export async function run({
  query,
  env,
  cwd = process.cwd(),
  writeFile = fsWriteFile,
  readPrompt = (p) => readFile(p, "utf8"),
  log = (msg) => console.error(`run-agent-sdk: ${msg}`),
}) {
  const messages = [];
  const flush = async () => {
    if (env.OUTPUT_FILE) await writeFile(env.OUTPUT_FILE, JSON.stringify(messages));
  };

  const missing = REQUIRED.filter((k) => !env[k]);
  if (missing.length > 0) {
    log(`missing env: ${missing.join(", ")}`);
    await flush();
    return 2;
  }
  const maxTurns = Number(env.MAX_TURNS);
  if (!Number.isInteger(maxTurns) || maxTurns < 1) {
    log(`MAX_TURNS must be a positive integer, got ${JSON.stringify(env.MAX_TURNS)}`);
    await flush();
    return 2;
  }
  const allowedTools = env.ALLOWED_TOOLS.split(",").map((t) => t.trim()).filter(Boolean);

  let prompt;
  try {
    prompt = await readPrompt(env.PROMPT_FILE);
  } catch (err) {
    log(`cannot read PROMPT_FILE ${env.PROMPT_FILE}: ${err?.message ?? err}`);
    await flush();
    return 2;
  }

  try {
    const stream = query({
      prompt,
      options: {
        model: env.MODEL,
        maxTurns,
        allowedTools,
        cwd,
        settingSources: ["project"],
        systemPrompt: { type: "preset", preset: "claude_code" },
      },
    });
    for await (const message of stream) messages.push(message);
  } catch (err) {
    log(`query failed: ${err?.message ?? err}`);
  } finally {
    await flush();
  }

  const result = messages.filter((m) => m?.type === "result").at(-1);
  if (!result) {
    log("no result message");
    return 1;
  }
  return result.subtype === "success" && result.is_error === false ? 0 : 1;
}

// CLI entry. The SDK is imported here, not at the top, so the unit tests can
// import run() without node_modules.
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const { query } = await import("@anthropic-ai/claude-agent-sdk");
  process.exitCode = await run({ query, env: process.env });
}
```

Add to `.gitignore`, after the Python bytecode block:

```gitignore
# Agent SDK runner dependencies, installed by `npm ci` in the implement job (#752)
scripts/sdk-runner/node_modules/
```

Generate the lockfile:

```bash
npm install --package-lock-only --no-audit --no-fund --prefix scripts/sdk-runner
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-sdk-runner-tests.sh`
Expected: PASS, every test `ok`, `# fail 0`. This runs **without** `scripts/sdk-runner/node_modules`, which is exactly CI's situation. If `node_modules` exists locally from experimenting, delete it first.

Then verify that the real CLI entry resolves the SDK:

```bash
npm ci --no-audit --no-fund --prefix scripts/sdk-runner
env -u ANTHROPIC_API_KEY PROMPT_FILE= OUTPUT_FILE=/tmp/sdk-out.json node scripts/sdk-runner/run-agent-sdk.mjs; echo "exit=$?"
cat /tmp/sdk-out.json
```

Expected: `run-agent-sdk: missing env: PROMPT_FILE, MODEL, MAX_TURNS, ALLOWED_TOOLS`, then `exit=2`, then `[]`. No API call is made. Afterwards run `rm -rf scripts/sdk-runner/node_modules /tmp/sdk-out.json`.

- [ ] **Step 5: Run the full Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: `--- run-sdk-runner-tests.sh: OK`, and no runner fails.

- [ ] **Step 6: Commit and push**

```bash
git add scripts/sdk-runner/package.json scripts/sdk-runner/package-lock.json \
        scripts/sdk-runner/run-agent-sdk.mjs scripts/sdk-runner/run-agent-sdk.test.mjs \
        tests/run-sdk-runner-tests.sh .gitignore
git commit -m "feat(implement): add Agent SDK runner script (#752)"
git push
```

---

### Task 2: Route the implement step through the SDK when the key is set

**Files:**
- Modify: `tests/run-api-key-billing-tests.sh` (checker, mutations and header comment)
- Modify: `.github/workflows/agent-implement.yml`:
  - before `Run Claude Code` (~line 815): a new `Detect API key` step;
  - `Run Claude Code` (~line 820): `if:` and `with:`;
  - after `Run Claude Code` (~line 894): the SDK steps;
  - the upload step (lines 903 and 907);
  - the adapt step (lines 1104 and 1107).

**Interfaces:**
- Consumes: Task 1's CLI entry `node .claude-pipeline/scripts/sdk-runner/run-agent-sdk.mjs` and its env contract.
- Produces:
  - step id `api_key` with output `has-api-key` (`true` or `false`);
  - step id `claude_sdk_run` with output `execution_file`.

- [ ] **Step 1: Rewrite the structural guard (failing test first)**

In `tests/run-api-key-billing-tests.sh`, replace the header comment's numbered list (the lines after the first line, up to `# Every assertion is also driven…`) with:

```bash
# run-api-key-billing-tests.sh — structural guard for #540/#752: the optional
# ANTHROPIC_API_KEY bills only the Claude implement step, and only through the
# Agent SDK — the one runtime the Max API credit covers (Claude Code is not).
#
#   1. agent-implement.yml declares the secret, required: false;
#   2. the claude-implement.yml shim declares it, required: false;
#   3. the key is referenced by exactly two steps: "Detect API key" (id
#      api_key) and "Run Claude Agent SDK" (id claude_sdk_run, via env:);
#   4. "Run Claude Code" (the base action) gets no key, gets the plain OAuth
#      token, and is gated on has-api-key != 'true'; the SDK step is gated on
#      == 'true' and carries the same wall-clock cap;
#   5. nothing else (no review, no self-fix, no job-level env) references it;
#   6. the upload and adapt steps read execution_file from either run step.
```

Replace the whole `check_workflows` Python heredoc body with:

```python
import sys, yaml
wf_path, shim_path = sys.argv[1], sys.argv[2]
KEY_REF = "secrets.ANTHROPIC_API_KEY"
WANT_KEY = "${{ secrets.ANTHROPIC_API_KEY }}"
WANT_OAUTH = "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}"
GATE_OFF = "steps.api_key.outputs.has-api-key != 'true'"
GATE_ON = "steps.api_key.outputs.has-api-key == 'true'"
FALLBACK = "steps.claude_run.outputs.execution_file || steps.claude_sdk_run.outputs.execution_file"
ALLOWED = {"Detect API key", "Run Claude Agent SDK"}
problems = []

def load(path):
    return yaml.safe_load(open(path))

def call_secrets(doc):
    on = doc.get("on", doc.get(True)) or {}   # PyYAML reads the key `on` as True
    return (on.get("workflow_call") or {}).get("secrets") or {}

wf, shim = load(wf_path), load(shim_path)
for label, doc in (("agent-implement.yml", wf), ("claude-implement.yml", shim)):
    decl = call_secrets(doc).get("ANTHROPIC_API_KEY")
    if decl is None:
        problems.append(f"{label}: does not declare secret ANTHROPIC_API_KEY")
    elif decl.get("required") is not False:
        problems.append(f"{label}: ANTHROPIC_API_KEY must be required: false, got {decl.get('required')!r}")

named = {}
for job_name, job in (wf.get("jobs") or {}).items():
    job_rest = {k: v for k, v in job.items() if k != "steps"}
    if KEY_REF in str(job_rest):
        problems.append(f"{job_name}: job-level keys reference {KEY_REF}")
    for step in job.get("steps") or []:
        if job_name == "implement":
            named[step.get("name")] = step
        if KEY_REF in str(step) and not (job_name == "implement" and step.get("name") in ALLOWED):
            problems.append(f"{job_name}: step '{step.get('name')}' references {KEY_REF}")

def need(name):
    s = named.get(name)
    if s is None:
        problems.append(f"implement: no step named '{name}'")
    return s

detect = need("Detect API key")
if detect is not None:
    if detect.get("id") != "api_key":
        problems.append(f"Detect API key: id is {detect.get('id')!r}, want 'api_key'")
    if str((detect.get("env") or {}).get("ANTHROPIC_API_KEY", "")).strip() != WANT_KEY:
        problems.append("Detect API key: env.ANTHROPIC_API_KEY must be the secret")

base = need("Run Claude Code")
if base is not None:
    with_ = base.get("with") or {}
    if "anthropic_api_key" in with_:
        problems.append("Run Claude Code: must not pass anthropic_api_key")
    if str(with_.get("claude_code_oauth_token", "")).strip() != WANT_OAUTH:
        problems.append(f"Run Claude Code: claude_code_oauth_token is {with_.get('claude_code_oauth_token')!r}, want {WANT_OAUTH!r}")
    if GATE_OFF not in str(base.get("if", "")):
        problems.append(f"Run Claude Code: if does not gate on {GATE_OFF}")

sdk = need("Run Claude Agent SDK")
if sdk is not None:
    if sdk.get("id") != "claude_sdk_run":
        problems.append(f"Run Claude Agent SDK: id is {sdk.get('id')!r}, want 'claude_sdk_run'")
    if GATE_ON not in str(sdk.get("if", "")):
        problems.append(f"Run Claude Agent SDK: if does not gate on {GATE_ON}")
    if str((sdk.get("env") or {}).get("ANTHROPIC_API_KEY", "")).strip() != WANT_KEY:
        problems.append("Run Claude Agent SDK: env.ANTHROPIC_API_KEY must be the secret")
    if base is not None and sdk.get("timeout-minutes") != base.get("timeout-minutes"):
        problems.append("Run Claude Agent SDK: timeout-minutes differs from Run Claude Code")

for name, fields in (("Upload raw Claude output (diagnostics)", ("if", "with.path")),
                     ("Adapt execution_file -> result.json", ("if", "env.EXECUTION_FILE"))):
    s = need(name)
    if s is None:
        continue
    for field in fields:
        val = s
        for part in field.split("."):
            val = (val or {}).get(part) if isinstance(val, dict) else None
        if FALLBACK not in str(val or ""):
            problems.append(f"{name}: {field} lacks the claude_sdk_run fallback")

print("\n".join(problems))
```

In the `mutate` heredoc, replace the `run = lambda …` line and the `if kind == …` chain up to (not including) `else: sys.exit(f"unknown mutation {kind}")` with:

```python
named = lambda name: step("implement", f"name '{name}'", lambda s: s.get("name") == name)
if kind == "drop-wf-secret":
    secrets("agent-implement.yml", wf).pop("ANTHROPIC_API_KEY", None)
elif kind == "shim-required-true":
    secrets("claude-implement.yml", shim)["ANTHROPIC_API_KEY"] = {"required": True}
elif kind == "key-to-base-action":
    named("Run Claude Code").setdefault("with", {})["anthropic_api_key"] = "${{ secrets.ANTHROPIC_API_KEY }}"
elif kind == "base-action-ungated":
    s = named("Run Claude Code")
    s["if"] = str(s.get("if", "")).replace(" && steps.api_key.outputs.has-api-key != 'true'", "")
elif kind == "sdk-ungated":
    s = named("Run Claude Agent SDK")
    s["if"] = str(s.get("if", "")).replace(" && steps.api_key.outputs.has-api-key == 'true'", "")
elif kind == "sdk-no-timeout":
    named("Run Claude Agent SDK").pop("timeout-minutes", None)
elif kind == "upload-no-fallback":
    named("Upload raw Claude output (diagnostics)")["with"]["path"] = "${{ steps.claude_run.outputs.execution_file }}"
elif kind == "adapt-no-fallback":
    named("Adapt execution_file -> result.json")["env"]["EXECUTION_FILE"] = "${{ steps.claude_run.outputs.execution_file }}"
elif kind == "leak-review":
    s = step("ai_review_ai_merge", "name 'Run agent review'", lambda s: s.get("name") == "Run agent review")
    s.setdefault("env", {})["ANTHROPIC_API_KEY"] = "${{ secrets.ANTHROPIC_API_KEY }}"
elif kind == "leak-selffix":
    s = step("ai_review_human_merge", "a run: of self-fix-loop.sh", lambda s: "self-fix-loop.sh" in str(s.get("run", "")))
    s.setdefault("env", {})["ANTHROPIC_API_KEY"] = "${{ secrets.ANTHROPIC_API_KEY }}"
elif kind == "leak-job-env":
    job = (wf.get("jobs") or {}).get("implement")
    if job is None:
        sys.exit("implement: no such job to mutate")
    job.setdefault("env", {})["ANTHROPIC_API_KEY"] = "${{ secrets.ANTHROPIC_API_KEY }}"
```

Replace the mutation `for spec in \ …; do` list with:

```bash
for spec in \
  "drop-wf-secret:agent-implement.yml: does not declare" \
  "shim-required-true:claude-implement.yml: ANTHROPIC_API_KEY must be required: false" \
  "key-to-base-action:implement: step 'Run Claude Code' references" \
  "base-action-ungated:Run Claude Code: if does not gate" \
  "sdk-ungated:Run Claude Agent SDK: if does not gate" \
  "sdk-no-timeout:Run Claude Agent SDK: timeout-minutes differs" \
  "upload-no-fallback:Upload raw Claude output (diagnostics): with.path lacks" \
  "adapt-no-fallback:Adapt execution_file -> result.json: env.EXECUTION_FILE lacks" \
  "leak-review:ai_review_ai_merge: step 'Run agent review'" \
  "leak-selffix:ai_review_human_merge: step 'Self-fix loop" \
  "leak-job-env:implement: job-level keys"; do
```

In the two `printf` section headers, change `#540` to `#540/#752`.

- [ ] **Step 2: Run the guard to verify it fails**

Run: `bash tests/run-api-key-billing-tests.sh`
Expected: FAIL on `agent-implement.yml + shim satisfy #540/#752`. The report should include `implement: step 'Run Claude Code' references secrets.ANTHROPIC_API_KEY`, `implement: no step named 'Detect API key'` and `implement: no step named 'Run Claude Agent SDK'`. The mutations that need the new steps fail with "could not be applied".

- [ ] **Step 3: Edit `agent-implement.yml`**

3a. Directly after the `Mark the agent step reached` step (id `agent_reached`) and before `Run Claude Code`, insert:

```yaml
      - name: Detect API key
        # #752: picks the runtime for the implement step. A step's `if:` cannot
        # read `secrets.*`, so the split between the base action and the Agent
        # SDK keys off this output. The value itself is never printed.
        id: api_key
        env:
          ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}
        run: |
          if [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then has=true; else has=false; fi
          printf 'has-api-key=%s\n' "$has" >> "$GITHUB_OUTPUT"
```

3b. In `Run Claude Code`, append the gate to the `if:`:

```yaml
        if: ${{ !inputs.stub-claude && steps.classify_agent.outputs.agent == 'claude' && steps.attempt_cap.outputs.proceed != 'false' && steps.pause_gate.outputs.paused != 'true' && steps.api_key.outputs.has-api-key != 'true' }}
```

Replace the credential block. That is the comment starting `# Exactly one credential reaches the CLI (#540).` plus the `anthropic_api_key:` and `claude_code_oauth_token:` lines. The new block is:

```yaml
          # Subscription only. With ANTHROPIC_API_KEY set this step does not
          # run at all: the Max plan's API credit does not cover Claude Code,
          # so a key here would spend purchased credit (#752, measured on
          # agent-action-sandbox#30). "Run Claude Agent SDK" below takes over.
          # tests/run-api-key-billing-tests.sh keeps the key out of this step.
          claude_code_oauth_token: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
```

3c. Directly after `Run Claude Code` and before `Upload raw Claude output (diagnostics)`, so that the one upload step runs after either path, insert:

```yaml
      - name: Set up Node for Agent SDK
        # #752: the SDK path only. Same gate as "Run Claude Agent SDK".
        if: ${{ !inputs.stub-claude && steps.classify_agent.outputs.agent == 'claude' && steps.attempt_cap.outputs.proceed != 'false' && steps.pause_gate.outputs.paused != 'true' && steps.api_key.outputs.has-api-key == 'true' }}
        uses: actions/setup-node@49933ea5288caeca8642d1e84afbd3f7d6820020  # v4.4.0
        with:
          node-version: '22'

      - name: Install Agent SDK
        # Separate from the run step on purpose: install scripts never see
        # ANTHROPIC_API_KEY or GH_TOKEN. Versions come from the committed
        # lockfile only.
        if: ${{ !inputs.stub-claude && steps.classify_agent.outputs.agent == 'claude' && steps.attempt_cap.outputs.proceed != 'false' && steps.pause_gate.outputs.paused != 'true' && steps.api_key.outputs.has-api-key == 'true' }}
        run: npm ci --no-audit --no-fund --prefix .claude-pipeline/scripts/sdk-runner

      - name: Run Claude Agent SDK
        # #752: with ANTHROPIC_API_KEY set, the implement step runs through the
        # Claude Agent SDK, which the Max plan's monthly API credit covers
        # (Claude Code is not). Included credit is spent before purchased
        # credit. The runner mirrors "Run Claude Code": same prompt, model, turn
        # budget, tool allowlist, wall-clock cap and GH_TOKEN, project settings
        # loaded, and the same JSON-array log, so upload/adapt/gate/report work
        # unchanged. execution_file is published before the run so a failed
        # run still uploads its log.
        if: ${{ !inputs.stub-claude && steps.classify_agent.outputs.agent == 'claude' && steps.attempt_cap.outputs.proceed != 'false' && steps.pause_gate.outputs.paused != 'true' && steps.api_key.outputs.has-api-key == 'true' }}
        id: claude_sdk_run
        timeout-minutes: ${{ inputs.claude-timeout-minutes }}
        env:
          ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}
          GH_TOKEN: ${{ steps.app_token.outputs.token || github.token }}
          PROMPT_FILE: ${{ steps.issue.outputs.prompt-file }}
          MODEL: ${{ steps.triage.outputs.model }}
          MAX_TURNS: ${{ steps.triage_turns.outputs.turns }}
          ALLOWED_TOOLS: Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash
        run: |
          out="${RUNNER_TEMP:-/tmp}/claude-sdk-execution.json"
          printf 'execution_file=%s\n' "$out" >> "$GITHUB_OUTPUT"
          OUTPUT_FILE="$out" node .claude-pipeline/scripts/sdk-runner/run-agent-sdk.mjs
```

Then, in `Upload raw Claude output (diagnostics)` (lines 903 and 907), change `if:` and `path:` to:

```yaml
        if: ${{ always() && !inputs.stub-claude && (steps.claude_run.outputs.execution_file || steps.claude_sdk_run.outputs.execution_file) != '' }}
```

```yaml
          path: ${{ steps.claude_run.outputs.execution_file || steps.claude_sdk_run.outputs.execution_file }}
```

3d. In `Adapt execution_file -> result.json` (~line 1104):

```yaml
        if: ${{ !inputs.stub-claude && always() && (steps.claude_run.outputs.execution_file || steps.claude_sdk_run.outputs.execution_file) != '' }}
        id: claude
        env:
          EXECUTION_FILE: ${{ steps.claude_run.outputs.execution_file || steps.claude_sdk_run.outputs.execution_file }}
```

- [ ] **Step 4: Run the guard and the full suite**

Run: `bash tests/run-api-key-billing-tests.sh`
Expected: PASS. All 11 `flags <kind>` lines pass, as does `agent.yml forwards ANTHROPIC_API_KEY`.

Run: `bash tests/run-all.sh`
Expected: `failed: 0`.

Run: `pre-commit run --files .github/workflows/agent-implement.yml tests/run-api-key-billing-tests.sh`. If Docker is unavailable, run `actionlint .github/workflows/agent-implement.yml && shellcheck -x tests/run-api-key-billing-tests.sh` instead.
Expected: clean.

- [ ] **Step 5: Commit and push**

```bash
git add .github/workflows/agent-implement.yml tests/run-api-key-billing-tests.sh
git commit -m "feat(implement): run the Claude implement step via the Agent SDK when ANTHROPIC_API_KEY is set (#752)"
git push
```

---

### Task 3: Consumer documentation

**Files:**
- Modify: `docs/CONSUMER-SETUP.md:76-110` (the `ANTHROPIC_API_KEY` subsection)

**Interfaces:**
- Consumes: the behaviour from Tasks 1 and 2.
- Produces: nothing.

- [ ] **Step 1: Check the stale wording (before)**

Run: `grep -n 'authenticates with the API\|classified as\|Agent SDK' docs/CONSUMER-SETUP.md`
Expected: line ~86 says the "Run Claude Code" step authenticates with the key, and there is no "Agent SDK" match.

- [ ] **Step 2: Rewrite the subsection's intro and bullet list**

Keep the heading, the `gh secret set` block and the last two bullets as they are: the stub-forwarding bullet and **Release ordering matters**. Replace the intro paragraph and the bullets before the stub-forwarding bullet with:

```markdown
By default every Claude run — implement, review, self-fix — counts against the
Max subscription's usage limit. The Max plan also comes with monthly API
credit, which covers the Claude API and the **Claude Agent SDK** but not Claude
Code. A repo can move its **implement** runs onto that credit by setting an API
key from the Console organization linked to the subscription:
```

(the existing `gh secret set` block stays here)

```markdown
- With the secret set, the implement step runs through the Claude Agent SDK
  ("Run Claude Agent SDK") instead of `claude-code-base-action`, with the same
  prompt, model, turn budget and tools. Remove the secret to go back to the
  subscription.
- Anthropic spends included credit before purchased credit, so the monthly
  Max credit is used first. Once it is used up, purchased credit is spent.
  Without a payment method or purchased credit the run fails, and today that
  is classified as a failed run, not as a credit problem (#713).
- Review and self-fix always stay on `CLAUDE_CODE_OAUTH_TOKEN`, so that secret
  is still required.
- `cost-usd` in the run report is then actual spend; track it in the Console.
- Verify after the first run: download the `claude-raw-output` artifact and
  check that the `init` object reports `apiKeySource: ANTHROPIC_API_KEY`. In
  the Console, the "API credit (Max)" balance goes down while purchased credit
  stays the same.
- Self-hosted runners need network access to the npm registry: the SDK path
  runs `npm ci` from a pinned lockfile.
```

- [ ] **Step 3: Verify (after)**

Run: `grep -n 'Agent SDK\|included credit\|apiKeySource' docs/CONSUMER-SETUP.md && npx --yes markdownlint-cli2 docs/CONSUMER-SETUP.md`
Expected: the new lines match and markdownlint reports 0 errors.

- [ ] **Step 4: Commit and push**

```bash
git add docs/CONSUMER-SETUP.md
git commit -m "docs(consumer-setup): describe the Agent SDK path for ANTHROPIC_API_KEY (#752)"
git push
```

---

## Out of the pipeline's hands: Layer 3 (operator)

After merge, the operator verifies in `agent-action-sandbox` with the secret set and the stub pinned to the branch or `main`:

- a small `agent:claude` issue opens a PR;
- the `init` object in `claude-raw-output` shows `apiKeySource: ANTHROPIC_API_KEY`;
- the Console's "API credit (Max)" balance goes down while purchased credit stays the same.
