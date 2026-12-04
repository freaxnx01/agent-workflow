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
// Every message is also streamed live to stdout as one JSON line, so the
// step log shows progress while the agent runs.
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
  emit = (line) => process.stdout.write(line),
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
    for await (const message of stream) {
      messages.push(message);
      emit(JSON.stringify(message) + "\n");
    }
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
