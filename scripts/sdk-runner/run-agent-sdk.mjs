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
// stdout gets only a sanitized summary, like the base action without
// show_full_output: one line for init and one for the result, nothing for
// other messages. Tool inputs/outputs would otherwise leak file contents into
// the public Actions step log. The full log lives only in OUTPUT_FILE.
//
// Env: PROMPT_FILE MODEL MAX_TURNS ALLOWED_TOOLS OUTPUT_FILE, and optionally
// SETTING_SOURCES (comma list of user,project,local; default project (#758)).
// The SDK reads ANTHROPIC_API_KEY itself. Runs in the current directory.
//
// Exit codes: 0 final result is success; 1 agent error, non-success result or
// no result; 2 bad configuration; 75 the API refused for billing — spend
// limit or credit (#758). OUTPUT_FILE is written in every case where it is
// known, so a failed run stays diagnosable.
import { readFile, writeFile as fsWriteFile } from "node:fs/promises";
import { pathToFileURL } from "node:url";

const REQUIRED = ["PROMPT_FILE", "MODEL", "MAX_TURNS", "ALLOWED_TOOLS", "OUTPUT_FILE"];
const SETTING_SOURCE_NAMES = ["user", "project", "local"];
// The billing phrases. A thrown SDK error is the SDK's own text, so the phrase
// anywhere counts. A result's text is the agent's final output, which can
// quote these phrases (docs/AUTOPILOT.md does), so there the phrase must open
// the text as the API error itself, not sit somewhere inside it.
const BILLING_TEXT = /usage limits|credit balance is too low/i;
const BILLING_RESULT = /^\s*(?:API Error: \d{3}\b[^\n]*?(?:usage limits|credit balance is too low)|credit balance is too low)/i;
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
// Gated on the final result, not just on a billing_error message appearing
// anywhere in the stream: a mid-session refusal that the session recovered
// from is not a refusal the caller should act on.
export function isBillingRefusal(messages) {
  const result = messages.filter((m) => m?.type === "result").at(-1);
  if (result && result.is_error !== true) return false;
  if (messages.some((m) => m?.type === "assistant" && m.error === "billing_error")) return true;
  return typeof result?.result === "string" && BILLING_RESULT.test(result.result);
}

// Sanitized log line for a message, or null to print nothing. Mirrors
// claude-code-base-action's sanitizeSdkOutput without show_full_output.
export function summarizeForLog(message) {
  if (message?.type === "system" && message.subtype === "init") {
    return {
      type: "system",
      subtype: "init",
      message: "Claude Code initialized",
      model: message.model ?? "unknown",
    };
  }
  if (message?.type === "result") {
    return {
      type: "result",
      subtype: message.subtype,
      is_error: message.is_error,
      duration_ms: message.duration_ms,
      num_turns: message.num_turns,
      total_cost_usd: message.total_cost_usd,
      permission_denials_count: message.permission_denials?.length ?? 0,
    };
  }
  return null;
}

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

  const settingSources = parseSettingSources(env.SETTING_SOURCES);
  if (!settingSources) {
    log(`SETTING_SOURCES must list only ${SETTING_SOURCE_NAMES.join(",")}, got ${JSON.stringify(env.SETTING_SOURCES)}`);
    await flush();
    return 2;
  }

  let prompt;
  try {
    prompt = await readPrompt(env.PROMPT_FILE);
  } catch (err) {
    log(`cannot read PROMPT_FILE ${env.PROMPT_FILE}: ${err?.message ?? err}`);
    await flush();
    return 2;
  }

  let queryError;
  try {
    const stream = query({
      prompt,
      options: {
        model: env.MODEL,
        maxTurns,
        allowedTools,
        cwd,
        settingSources,
        systemPrompt: { type: "preset", preset: "claude_code" },
      },
    });
    for await (const message of stream) {
      messages.push(message);
      const summary = summarizeForLog(message);
      if (summary) emit(JSON.stringify(summary) + "\n");
    }
  } catch (err) {
    queryError = err;
    log(`query failed: ${err?.message ?? err}`);
  } finally {
    await flush();
  }

  // The refusal can surface as a thrown error with no result message at all,
  // not only as a result-shaped message — the SDK's own failure mode, not
  // documented behaviour. Falling through to "no result message" there would
  // return 1 and the caller would escalate a billing refusal to needs-human.
  if (isBillingRefusal(messages) || BILLING_TEXT.test(String(queryError?.message ?? queryError ?? ""))) {
    log("API refused for billing (spend limit or credit balance)");
    return EXIT_API_UNAVAILABLE;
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
