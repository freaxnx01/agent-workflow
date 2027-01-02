# agent-workflow — user-level slash commands

These are **user-level** Claude Code slash commands: installed into
`~/.claude/commands/` by [`../setup/link-commands.sh`](../setup/link-commands.sh),
so they work from **any** repo. They are the human-facing front-end of this
pipeline — the issue→PR workflow you drive it with — and are **forge-agnostic**:
GitHub Actions today (`gh:*`), Forgejo Actions later (`fj:*`).

> **Not to be confused with** this repo's project-scoped
> [`.claude/commands/`](../.claude/commands/) (`commit`, `push`), which
> are active only inside agent-workflow. `commands/` here is user-level and global;
> `.claude/commands/` is project-local. See `docs/DECISIONS.md` (ADR-005).

## Install

`config`'s one-URL bootstrap installs these automatically (it clones this repo and
calls `setup/link-commands.sh`). To install just the console directly:

```bash
curl -fsSL https://raw.githubusercontent.com/freaxnx01/agent-workflow/main/setup/link-commands.sh | bash
```

Installs as **copies** by default, so the console stays pinned until an explicit
re-run rather than following whatever branch this checkout is on — meaning `git pull`
here does *not* update your commands. Pass `--link` to opt into symlinks while
actively editing commands; `--no-sync` to reinstall from the current working tree
without pulling. (`--copy` is accepted as a no-op.)

See the [root README](../README.md#slash-commands--where-they-come-from-and-how-they-get-there)
for how this fits alongside the plugin and project-scoped command sources.

## Commands

> **Driving the pipeline?** [`docs/COMMAND-CHEATSHEET.md`](../docs/COMMAND-CHEATSHEET.md)
> is the task-shaped view: the issue→PR path in the order you chain it, the two
> measurement points (`/ai-funnel` before dispatch, `/ai-stats` after), what
> "ship rate" actually divides by, and a symptom→cause table for when a dispatch
> goes nowhere. The listing below is the inventory; that page is the route.

**Session hygiene**: `/loose-ends` · `/clear-check` · `/todo` · `/wrap-up`

**Phase handoff** (pairs with the `SessionStart(clear)` hook in `hooks/`):
`/handoff` · `/pickup` — both regenerate the derived overview
(`.claude/handoffs.md` per repo, `~/.claude/handoffs.md` per machine) via
`scripts/lib/handoff-index.sh`, and both take `all` under Herdr to fan out across
every open session.

**Worktree** (`wt/`): `/wt:status` · `/wt:finish`

**UI workflow** (`ui/`): `/ui:brainstorm` · `/ui:flow` · `/ui:build` · `/ui:review` —
a **gated four-phase sequence**, not four independent commands. Each phase has an
approval gate; the next refuses to start until the previous one is signed off, and no
component code is written before the wireframe is approved. Stack-neutral: component-library
vocabulary (MudBlazor, shadcn/ui, Flutter widgets, …) comes from the project's active
`.ai/stacks/<stack>.md` overlay when one is synced, otherwise from the existing codebase.

**Meta**: `/commands` · `/update-commands`

**Superpowers**: `/subagent-driven`

**Forge-agnostic** (detect GitHub vs Forgejo from the `origin` remote internally):
`/issues` · `/prs` · `/parked` · `/triage` · `/queue` · `/done` · `/new` ·
`/enrich` · `/enrich-phased` · `/route` · `/work` · `/milestone` · `/roadmap`

`/issues`, `/triage`, `/queue` and `/done` take `--milestone <name>` (or just the
name, or `pick`) and then show only that milestone's issues. Without it their
output is unchanged. An unknown name is never reported as an empty list — they
list the milestones and ask.

Every open issue has a milestone. Unscheduled work lives in the standing
`backlog` milestone: `/parked repark` and `/roadmap defer` move an issue there,
and `/milestone triage` walks `backlog` (minus `parked`/`roadmap`) plus anything
with no milestone. None of them creates `backlog`; run `/milestone new backlog`
once per repo.

**Release** (forge-agnostic, drives the repo's justfile): `/release-package [<customer>]`
— `bump-auto → release → package` via the recipes ai-instructions syncs, then asks
before `push-release`. Stops and names any missing recipe instead of improvising.

**Idea capture** (forge-agnostic, local — precedes the issue funnel):
`/capture-idea <idea>` — jot an idea into the current repo's `docs/ideas.md`.
`/manual-test [done]` — show a manual-test checklist of user-facing changes on
`main` since your last bookmark, or advance the bookmark once you're done
testing.

**Focus** (relies on `gh`, across all repos): `/focus` — one screen with the main
project's goal, what waits for you and the one next step, from a private `FOCUS.md`
with at most 3 active projects. `/focus idea <text>` parks an idea, `/focus switch
<project>` makes room before it starts something new, `/focus review` is the weekly look.

> **Feedback intake** is no longer a command. Paste tester notes and the
> [`processing-test-feedback`](../skills/processing-test-feedback/SKILL.md) skill
> engages on its own — or invoke it as `/processing-test-feedback`. It triages a
> batch into Issue / `TODO.md` / implement-now with dedup and a resumable worklog.

**GitHub-only** (`gh/`, no Forgejo equivalent): `/gh:assign` · `/gh:implement` ·
`/gh:implementation-contract` · `/gh:review` · `/autopilot` — the unattended
version of the `/enrich → /gh:implement` hop, dry-run by default · `/enrich-batch`
— its interactive counterpart: groups the backlog, interviews you before and
after, and fans out `/enrich --headless` subagents (never dispatches)

**Advisor** (relies on `gh`, so GitHub-only): `/factory-advisor <topic>` — turns the session
into the Software Factory advisor: reads `docs/ADVISOR-PROMPT.md` and
`docs/FACTORY-MAP.md`, then works one topic, verifying runs from `gh` evidence
rather than labels. Launch with `claude --settings setup/advisor-settings.json` to
enforce its never-merge guardrail.

Each `.md` file's `description:` front-matter shows in the `/` autocomplete menu.
