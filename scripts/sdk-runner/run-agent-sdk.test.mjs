// Unit tests for run-agent-sdk.mjs (#752). A fake query() stands in for the
// SDK, so these run without node_modules and without network.
import { test } from "node:test";
import assert from "node:assert/strict";
import { run, summarizeForLog, parseSettingSources, isBillingRefusal } from "./run-agent-sdk.mjs";

const ENV = {
  PROMPT_FILE: "/w/prompt.md",
  MODEL: "claude-opus-5-5",
  MAX_TURNS: "40",
  ALLOWED_TOOLS: "Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash",
  OUTPUT_FILE: "/t/out.json",
};
const SUCCESS = { type: "result", subtype: "success", is_error: false, total_cost_usd: 0.02 };

function fakeQuery(messages, { throwAt, throwMessage = "boom" } = {}) {
  const calls = [];
  const query = (args) => {
    calls.push(args);
    return (async function* () {
      for (let i = 0; i <= messages.length; i++) {
        if (i === throwAt) throw new Error(throwMessage);
        if (i < messages.length) yield messages[i];
      }
    })();
  };
  query.calls = calls;
  return query;
}

function harness(messages, opts = {}, env = ENV) {
  const writes = {};
  const emitted = [];
  const query = fakeQuery(messages, opts);
  const deps = {
    query,
    env,
    cwd: "/w",
    writeFile: async (p, data) => { writes[p] = data; },
    readPrompt: async () => "do the thing",
    log: () => {},
    emit: (line) => { emitted.push(line); },
  };
  return { deps, query, writes, emitted };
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

test("assistant, user and tool messages emit nothing", async () => {
  const msgs = [
    { type: "assistant", message: { content: [{ type: "tool_use", input: { command: "cat secret" } }] } },
    { type: "user", message: { content: [{ type: "tool_result", content: "SECRET FILE BODY" }] } },
    { type: "tool_progress", tool_name: "Bash" },
  ];
  const { deps, emitted } = harness(msgs);
  await run(deps);
  assert.deepEqual(emitted, []);
});

test("init emits only the sanitized summary with the model", async () => {
  const init = { type: "system", subtype: "init", model: "claude-opus-5-5", cwd: "/w", tools: ["Bash"] };
  const { deps, emitted } = harness([init]);
  await run(deps);
  assert.deepEqual(emitted, [JSON.stringify(
    { type: "system", subtype: "init", message: "Claude Code initialized", model: "claude-opus-5-5" }) + "\n"]);
});

test("init without a model reports unknown", () => {
  assert.equal(summarizeForLog({ type: "system", subtype: "init" }).model, "unknown");
});

test("result emits the summary fields and no result text", async () => {
  const res = {
    type: "result", subtype: "success", is_error: false, duration_ms: 1234, num_turns: 7,
    total_cost_usd: 0.02, result: "LEAKY FINAL TEXT", permission_denials: [{}, {}],
    modelUsage: { x: 1 },
  };
  const { deps, emitted } = harness([res]);
  await run(deps);
  assert.equal(emitted.length, 1);
  const out = JSON.parse(emitted[0]);
  assert.deepEqual(out, {
    type: "result", subtype: "success", is_error: false, duration_ms: 1234, num_turns: 7,
    total_cost_usd: 0.02, permission_denials_count: 2,
  });
  assert.ok(!("result" in out));
  assert.ok(!emitted[0].includes("LEAKY"));
});

test("result without permission_denials counts 0", () => {
  assert.equal(summarizeForLog(SUCCESS).permission_denials_count, 0);
});

test("OUTPUT_FILE still holds the full messages despite the sanitized log", async () => {
  const asst = { type: "assistant", message: { content: [{ type: "text", text: "full" }] } };
  const res = { ...SUCCESS, result: "full text" };
  const { deps, writes } = harness([asst, res]);
  await run(deps);
  assert.deepEqual(JSON.parse(writes["/t/out.json"]), [asst, res]);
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

test("a billing_error message that the session recovered from is still success", async () => {
  const msgs = [
    { type: "assistant", error: "billing_error", message: { content: [] } },
    SUCCESS,
  ];
  const { deps } = harness(msgs);
  assert.equal(await run(deps), 0);
  assert.equal(isBillingRefusal(msgs), false);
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

test("an error result that only quotes a billing phrase exits 1, not 75", async () => {
  const msgs = [{ type: "result", subtype: "success", is_error: true,
    result: "Could not finish: the doc says a run logs 'usage limits' and stops." }];
  const { deps } = harness(msgs);
  assert.equal(await run(deps), 1);
});

test("an ordinary error result still exits 1", async () => {
  const msgs = [{ type: "result", subtype: "error_during_execution", is_error: true, result: "boom" }];
  const { deps } = harness(msgs);
  assert.equal(await run(deps), 1);
});

test("a thrown error carrying the billing text exits 75, not 1", async () => {
  const { deps } = harness([], { throwAt: 0, throwMessage: "Credit balance is too low" });
  assert.equal(await run(deps), 75);
});

test("a thrown error not carrying the billing text still exits 1", async () => {
  const { deps } = harness([], { throwAt: 0, throwMessage: "boom" });
  assert.equal(await run(deps), 1);
});
