# Role agent definitions (`enricher`, `doc-writer`) — draft design

**Issue:** #560
**Date:** 2026-12-19
**Status:** draft — written by a headless `/enrich` run and handed to a human
(`needs-human`). The `[low]` decisions under *Open decisions* have to be settled
before a plan is written; there is no plan yet on purpose.

## Intent

Commands that fan out subagents (`/enrich-batch`, `/work`, `/subagent-driven`)
spawn `general-purpose` agents today and repeat the model and tool expectations
in prose every time (`commands/enrich-batch.md:110-112`). A Claude Code role
agent (`.claude/agents/<name>.md` with `model:` / `tools:` frontmatter) states
that once, so a caller writes `subagent_type: "enricher"` and gets the right tool
set and a short role prompt. Inspiration: the thin `frontend-dev` /
`backend-dev` / `qa-engineer` configs in AlexPEClub/ai-coding-starter-kit, which
set only model, tool access and turn limit.

## Goals

- Ship role agent definitions from this repo and install them the same way
  commands, skills and partials are installed.
- Callers in this repo use them by `subagent_type` instead of `general-purpose`.
- No regression in the per-issue model choice made by `/enrich-batch`
  (cost rules, #456).

## Non-goals

- The CI pipeline (`agent-implement.yml`). It runs `claude -p` with its own
  prompt and `--model`; `--agents` injection is a separate change.
- opencode: it has no agent-definition equivalent. The agents are Claude-only and
  nothing may depend on them existing (a caller falls back to `general-purpose`).
- Relying on nested spawning (subagents spawning subagents, Claude Code
  ≥ 2.1.172). Reported flaky for `general-purpose`; no agent here gets the
  `Agent` tool.

## Findings that change the issue's sketch

1. **An `enricher` cannot be read-only.** `/enrich` writes the spec and plan,
   commits, pushes (`commands/enrich.md:404`), takes and releases a label lock
   (`commands/enrich.md:271`) and rewrites the issue body
   (`commands/enrich.md:594`). Removing `Write`/`Edit`/`Bash` breaks every step
   after brainstorming. The issue's "read-only tools" only fits a *research*
   role, not the role that runs `/enrich`.
2. **A pinned model fights the cost rules.** `/enrich-batch` picks Sonnet / Opus
   / Fable per issue and passes it as the Agent tool's `model` parameter
   (`commands/enrich-batch.md:68-112`). That parameter overrides the agent's
   `model:` frontmatter, so a pinned "strong model" would only apply to callers
   that forget to pass one — the exact case where a cheap default is wanted.
3. **"Markdown-only" is not expressible as a tool list.** `tools:` allows or
   denies `Write`/`Edit` as a whole; it cannot scope them to `*.md`. Enforcing it
   needs either a prompt rule (advisory) or a `PreToolUse` hook (real, but a new
   hook to ship through `setup/link-hooks.sh`).

## Approaches

- **A. User-level agents, installed by `setup/link-agents.sh` (recommended).**
  Source in `agents/*.md`, copied to `~/.claude/agents/` with a manifest for
  pruning, exactly like `setup/link-skills.sh:39-97`; wired into
  `setup/bootstrap.sh:53-56` before `link-partials`. Works from any repo, which
  is where `/enrich` and `/work` run.
- **B. Project-level `.claude/agents/` in each consumer**, distributed by
  `/sync-ai-instructions`. Rejected: the commands that use the agents are
  user-level, so the agent would be missing in every repo not yet re-synced.
- **C. Pipeline-only via `claude -p --agents`.** Rejected for v1: the pipeline
  has no subagent fan-out today, so there is no caller.

## Proposed design (if A is accepted)

| Agent | `tools` | `model` | Role prompt (summary) |
|---|---|---|---|
| `enricher` | Read, Grep, Glob, Bash, Write, Edit, Skill | omitted (inherit; callers pass `model`) | Run `/enrich <n> --quick --headless`; never prompt; follow the command's cost rules |
| `doc-writer` | Read, Grep, Glob, Write, Edit | `sonnet` | Edit Markdown only; never touch code, workflows or scripts |

- `agents/README.md` lists each agent and its contract.
- `/enrich-batch` switches `subagent_type` to `enricher`, still passing `model`.
- `tests/` gains a fixture test for `link-agents.sh` (copy, idempotence, prune via
  manifest, `--no-sync`), mirroring the existing `link-skills` test.
- Implementer/reviewer leaf workers: deferred to a follow-up issue.

## Open decisions (for the human)

See the `## Assumptions` block on #560. Most important first:

1. Is the `enricher` meant to run `/enrich` (needs write tools) or to be a
   read-only research helper that `/enrich` itself spawns?
2. Pin a model on `enricher` or leave it to the caller?
3. Is a prompt-level "Markdown only" enough for `doc-writer`, or does it need a
   `PreToolUse` hook?
4. Are implementer/reviewer workers in scope now or a follow-up?

## Left to the builder

Exact role-prompt wording, the test layout, and README placement.
