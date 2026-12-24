# Role agent definitions (`enricher`, `doc-writer`) — design

**Issue:** #560
**Date:** 2026-12-19, approved 2026-12-22
**Status:** approved. The operator confirmed the open decisions on #560 on
2026-12-22. Where the issue's original sketch differs ("read-only tools and a
strong model" for `enricher`), this document wins.

## Intent

Commands that fan out subagents spawn `general-purpose` agents today and repeat
the role expectations in prose (`commands/enrich-batch.md`, Step 4). A Claude
Code role agent (`<name>.md` with `tools:` / `model:` frontmatter) states that
once: a caller writes `subagent_type: "enricher"` and gets the right tool set
and a short role prompt. Inspiration: the thin configs in
AlexPEClub/ai-coding-starter-kit.

## Goals

- Ship role agent definitions from this repo and install them the way commands,
  skills and partials are installed.
- `/enrich-batch` uses `enricher` instead of `general-purpose`.
- No regression in the per-issue model choice of `/enrich-batch` (cost rules,
  #456).

## Non-goals

- The CI pipeline (`agent-implement.yml`). It has no subagent fan-out.
- opencode. It has no agent-definition equivalent, so nothing may depend on the
  agents existing: a caller falls back to `general-purpose`.
- Nested spawning. No agent here gets the `Agent` tool.
- Implementer/reviewer leaf workers: #1040.

## Decisions

Confirmed by the operator (2026-12-22, "A2–A5: as proposed"):

1. **`enricher` has write tools.** `/enrich` writes and commits the spec and
   plan, pushes, holds a label lock and rewrites the issue body. A read-only
   agent cannot run it.
2. **`enricher` pins no model.** `/enrich-batch` passes `model` per issue, and
   that parameter overrides frontmatter anyway. A pin would only hit callers
   that forgot to pass one.
3. **`doc-writer` is Markdown-only by its role prompt**, on Sonnet. `tools:`
   cannot scope `Write`/`Edit` to `*.md`; a `PreToolUse` hook was rejected.
4. **Leaf workers are a follow-up** (#1040).

## Approaches

- **A. User-level agents, installed by `setup/link-agents.sh` (chosen).** Source
  in `agents/*.md`, copied to `~/.claude/agents/`. Works from any repo, which is
  where the user-level commands run.
- **B. Project-level `.claude/agents/`** through `/sync-ai-instructions`.
  Rejected: missing in every repo not yet re-synced.
- **C. Pipeline-only via `claude -p --agents`.** Rejected: no caller.

## Design

### Agents

| Agent | `tools` | `model` | Role |
|---|---|---|---|
| `enricher` | Read, Grep, Glob, Bash, Write, Edit, Skill | omitted | Run `/enrich <n> --headless` for one issue; never prompt; defer to the command for every rule |
| `doc-writer` | Read, Grep, Glob, Write, Edit | `sonnet` | Edit Markdown files only; report needed code changes instead of making them |

Descriptions are narrow, because Claude also delegates on them unprompted.
`agents/README.md` lists each agent and its contract.

### Installer

`setup/link-agents.sh` takes `--copy` (default), `--link` and `--no-sync`, like
its siblings. Agents are flat files, so:

- it installs every `agents/*.md` except `README.md`;
- the manifest `~/.claude/agents/.agent-workflow-agents` lists the file names it
  installed; a later run removes the ones gone upstream, including dangling
  symlinks, and nothing else;
- a file of the same name that it did not install is **kept**, with a warning on
  stderr, unless its content already equals the source. The names are generic
  enough (`doc-writer`) for a hand-written agent to collide. The run still
  exits 0.

`setup/bootstrap.sh` runs it after `link-skills` and before `link-partials`,
which stays last because it can hard-fail on user-owned state.

### Caller

`/enrich-batch` Step 4 uses `subagent_type: "enricher"`, keeps `isolation` and
`model`, and says: if the Agent tool does not know `enricher`, send the same call
with `general-purpose`.

## Consequences

- A machine needs a `bootstrap.sh` / `/update-commands` run to get the agents.
  Until then `/enrich-batch` uses the fallback.
- `enricher` has no web or MCP tools, which `general-purpose` had. An enrichment
  that needs web research works from the repo and `gh` only.
- `doc-writer` has no Bash, so its caller lints and commits.
- `doc-writer` has no caller in this repo yet; it is used by name or by
  delegation on its description.

## Left to the builder

Test layout beyond the named cases and README prose.
