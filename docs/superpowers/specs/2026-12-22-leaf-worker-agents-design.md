# Leaf worker agents (`implementer`, `reviewer`) — design

**Issue:** #1040 (follow-up to #560)
**Date:** 2026-12-22
**Status:** approved (quick mode, headless `/enrich`)

## Intent

`/work` and `/subagent-driven` run plans through
`superpowers:subagent-driven-development`, which sends every worker as
`general-purpose`. Its prompts forbid workers to spawn subagents and forbid
reviewers to change the checkout, but nothing enforces either. A role agent with a
`tools:` list does: a worker without the `Agent` tool cannot spawn a second
reviewer, and a reviewer without `Write` and `Edit` cannot fix what it reviews.

## Goals

- Ship `implementer` and `reviewer` next to the agents from #560.
- `/work` and `/subagent-driven` use them for every dispatch the skill makes.

## Non-goals

- The CI pipeline. `agent-implement.yml` allows no `Agent` tool, so
  `claude -p --agents` would have no caller.
- `partials/subagent-driven-default.md`. It covers ad hoc plan runs, which the issue
  does not name.
- Changing the superpowers skill, its prompts or its model rules.
- The installer. `setup/link-agents.sh` (#560) installs every `agents/*.md`.

## Approaches

- **A. Thin agents, upstream prompts unchanged (chosen).** The agent sets the tools
  and a few lines of role; the dispatch prompt stays the filled-in superpowers
  template.
- **B. Move the superpowers prompts into the agents.** Rejected: a copy drifts with
  every plugin update, and the templates carry per-task placeholders anyway.
- **C. Change nothing.** Rejected: the no-subagents rule stays a request, and
  upstream reports that workers broke it.

## Design

| Agent | `tools` | `model` | Used for |
|---|---|---|---|
| `implementer` | Read, Grep, Glob, Bash, Write, Edit, Skill | omitted | `implementer-prompt.md`, fix dispatches |
| `reviewer` | Read, Grep, Glob, Bash | omitted | `task-reviewer-prompt.md`, `re-review-prompt.md`, the final `code-reviewer.md` |

- **Model.** The caller passes `model` on every call, as the skill's Model Selection
  requires. A pin would only hide a forgotten one.
- **`Skill`** lets the implementer load the TDD skill `/work` asks for.
- **`Bash` for the reviewer.** The templates use it for a missing diff file and for one
  focused test. Read-only is therefore only partly enforced: the shell can still
  write, and the role prompt forbids it.
- **Role prompt.** It says that the dispatch prompt decides scope, steps and report
  format, and repeats only the rules that hold for every dispatch.

### Callers

`commands/subagent-driven.md` and both `superpowers:subagent-driven-development`
steps in `commands/work.md` (GitHub, Forgejo) say which agent serves which dispatch.
The Azure DevOps section has no such step and stays as it is. Prompt and `model` do
not change. The caller uses `general-purpose` when the agent is unknown, or when a
task needs a tool the agent lacks (an MCP server, web access).

## Consequences

- A machine without the agents behaves as today.
- Workers lose MCP and web tools unless the caller picks the fallback.
- Ad hoc plan runs outside the two commands still use `general-purpose`.

## Testing

`tests/run-agent-definitions-tests.sh` (#560) checks every agent for name,
description, tools, no `Agent` and a README entry. It gains the exact tool lists and
the missing model pin. A new doc test checks the two commands.
