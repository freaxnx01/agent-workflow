# Consolidate the session-continuity commands — design (#200)

Status: **draft, waiting on a human decision** (headless `/enrich`, 2026-12-18).
No implementation plan yet. The plan depends on decisions D1 and D2 below.

Issue: [freaxnx01/agent-workflow#200](https://github.com/freaxnx01/agent-workflow/issues/200)

## Intent

Five user-level slash commands cover "save session state / resume it later":
`/handoff`, `/pickup`, `/wrap-up`, `/todo` and `/loose-ends`. All five
descriptions load into every session, whether they are used or not
(`commands/{handoff,pickup,wrap-up,todo,loose-ends}.md:2`). The issue asks for
fewer commands, ideally one save/resume pair, or one command with an explicit
target.

## What exists today

The issue's premise is half right. The two pairs do **not** do the same job:

| | `/handoff` → `/pickup` | `/wrap-up` → `/todo` |
|---|---|---|
| Scope | one in-flight **phase** of one branch | **all** loose ends of a session, repo-wide |
| Artifact | committed `.claude/handoff-<branch-slug>.md` plus a spec/plan file (`commands/handoff.md:8-35`) | append-only ledger `TODO.md`, newest section first (`commands/wrap-up.md:14-28`) |
| Lifetime | deleted once the phase is done (`commands/pickup.md:49-60`) | long-lived; items ticked or removed (`commands/todo.md:18-19`) |
| Machinery | `SessionStart(clear)` hook `hooks/handoff-resume.sh`; derived index `scripts/lib/handoff-index.sh` (ADR-011, `docs/DECISIONS.md:1228`); Herdr `all` fan-out (`commands/handoff.md:114-171`, `commands/pickup.md:62-106`) | none |
| On `main` | commits only when trunk-based (`commands/handoff.md:81-95`) | commits and pushes (`commands/wrap-up.md:30-34`) |

`commands/commands.md:51-53` already documents them as two separate flows.

`/loose-ends` **is** a subset of `/wrap-up`: `/wrap-up` step 1 is "same scan as
`/loose-ends`" (`commands/wrap-up.md:10`). But `/loose-ends` is the only
read-only member. It writes nothing, commits nothing, and pushes nothing
(`commands/loose-ends.md:5-11`).

### Dependents of the command names

- `skills/context-usage/scripts/reset.py:162` and `:215` send `/handoff` and
  `/pickup` to Herdr panes. `:86-102` look for a `handoff*.md` file to verify the
  save.
- `skills/context-usage/SKILL.md:3,51` describes the reset as
  `/handoff → /clear → /pickup`.
- `skills/reclaim-memory/SKILL.md:61-107` sends `/loose-ends` to every idle
  pane as a **read-only probe**, then `/handoff` only to the panes with something
  open. `/wrap-up` could not replace the probe: it would commit and push
  `TODO.md` in every pane it touches.
- `hooks/handoff-resume.sh:1-20` is paired with `/handoff`/`/pickup` by name and
  file convention.
- `README.md:163`, `commands/README.md:40-45` and `commands/commands.md:51-53`
  list the names.
- `setup/link-commands.sh:86-100` prunes every command removed from source on
  each machine's next update. A removed name is gone everywhere, with no alias.

## Options

- **O1 (recommended): fold `/loose-ends` into `/wrap-up` as a dry-run mode**
  (`/wrap-up --dry-run` or `/wrap-up show`). Keep both pairs. This removes one
  description, and `reclaim-memory` switches to the new probe form.
- **O2: one save command and one resume command with a target**
  (`/handoff` = phase target, `/handoff session` = `TODO.md` target; same for
  `/pickup`). This removes `/wrap-up`, `/todo` and `/loose-ends` (three
  descriptions). The merged descriptions get longer, and the two artifacts keep
  their different rules.
- **O3: keep all five, shorten the descriptions only.** No name changes. The
  saving is in tokens, not in the number of commands.
- **O4: deprecation aliases.** Any of O1/O2 plus thin stub files for the old
  names, kept for one release, that redirect to the new form. This keeps
  `reset.py`, `reclaim-memory` and muscle memory working during the move. The
  cost is that the description count only drops after the stubs go.

## Open decisions

- ⛔ **D1 — May any of the five command names be removed or renamed?** Every
  option except O3 does this. It changes a public interface that two shipped
  skills, the `SessionStart(clear)` hook and the operator's habits depend on. The
  installer then prunes the old name on every machine (`setup/link-commands.sh:86-100`).
- ⛔ **D2 — Which shape: O1, O2 or O3, and with or without O4 aliases?** The
  issue itself is undecided ("Consider", "Likely", "if both artifacts are
  genuinely needed"). The evidence above says both artifacts are genuinely
  needed, which points at O1 (+O4). That is a judgement call, not something the
  repo settles.

## Testing (once decided)

The commands are Markdown with no runtime harness. Verification:

- `tests/run-handoff-resume-tests.sh` and `tests/run-handoff-index-tests.sh`
  stay green. They only matter if handoff naming changes.
- `rg -w` over the repo finds no remaining reference to a removed name outside
  `CHANGELOG.md` and historical docs.
- A manual run of `skills/context-usage/scripts/reset.py` and of the
  `reclaim-memory` probe against one Herdr pane.
