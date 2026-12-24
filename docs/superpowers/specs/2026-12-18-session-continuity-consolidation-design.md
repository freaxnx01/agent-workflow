# Consolidate the session-continuity commands — design (#200)

Status: **approved**. The operator decided D1 and D2 on 2026-12-22 (see
*Decisions*). Plan:
[2026-12-22-session-continuity-consolidation.md](../plans/2026-12-22-session-continuity-consolidation.md).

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

## Approaches

- **O1 (chosen): fold `/loose-ends` into `/wrap-up` as a dry-run mode**
  (`/wrap-up --dry-run` or `/wrap-up show`). Keep both pairs. This removes one
  description, and `reclaim-memory` switches to the new probe form.
- **O2: one save command and one resume command with a target**
  (`/handoff` = phase target, `/handoff session` = `TODO.md` target; same for
  `/pickup`). This removes `/wrap-up`, `/todo` and `/loose-ends` (three
  descriptions). The merged descriptions get longer, and the two artifacts keep
  their different rules.
- **O3: keep all five, shorten the descriptions only.** No name changes. The
  saving is in tokens, not in the number of commands.
- **O4 (chosen, with O1): deprecation aliases.** Any of O1/O2 plus thin stub files for the old
  names, kept for one release, that redirect to the new form. This keeps
  `reset.py`, `reclaim-memory` and muscle memory working during the move. The
  cost is that the description count only drops after the stubs go.

## Decisions

- **D1 (operator, 2026-12-22):** command names may be removed, with one-release
  redirect stubs (O4). Dependents change in the same PR.
- **D2 (operator, 2026-12-22):** O1 + O4. Fold `/loose-ends` into `/wrap-up` as a
  dry-run mode. Keep the `/handoff` + `/pickup` and `/wrap-up` + `/todo` pairs.

## Design

### `/wrap-up --dry-run`

- `commands/wrap-up.md` gets `argument-hint: "[--dry-run]"` and reads `$ARGUMENTS`.
- It owns the scan text. Today step 1 points at `/loose-ends`.
- With `--dry-run` anywhere in the arguments it prints the loose ends and stops:
  no file written, nothing staged, committed or pushed. With nothing open it
  replies exactly `Nothing outstanding.`, as `/loose-ends` does today.
- Any other argument that starts with `--` is reported as unknown and the command
  stops. The default mode pushes, so a mistyped `--dryrun` must not reach it. Free
  text stays allowed as extra context.
- Without arguments nothing changes.

### `/loose-ends` stub

- A short redirect to `/wrap-up --dry-run`, deleted one release later.
- It is a prompt, not an alias, so it repeats the read-only rule itself. A model
  that drops the argument must still not commit.
- `disable-model-invocation: true` keeps its description out of every session's
  context, so the saving arrives now and not when the stub goes. Typing the
  command still works.

### Dependents

- `skills/reclaim-memory/SKILL.md` sends the dry run as its probe. That skill
  targets old idle sessions, and one of them may still hold the previous
  `/wrap-up`, which commits and pushes. So the probe carries the rule in its own
  text: `/wrap-up --dry-run (read-only: list loose ends, do not write, commit or push)`.
- `skills/context-usage/scripts/reset.py` needs no edit. It sends only `/handoff`,
  `/clear` and `/pickup` (`:162`, `:195`, `:215`), and D2 keeps those names. A
  test pins that every custom command it sends exists.
- `README.md`, `commands/README.md`, `commands/commands.md` and
  `partials/README.md` name the new form.

### Non-goals

- No change to `/handoff`, `/pickup`, `/todo`, `/clear-check` or the hook.
- No edit to historical specs, plans or ADRs, nor to `docs/generated/`, which a
  workflow regenerates.

## Testing

- New `tests/run-wrap-up-dry-run-doc-tests.sh`: the dry-run contract, the stub, the
  probe, the commands `reset.py` sends, and no stale `/loose-ends` reference.
- `tests/run-handoff-resume-tests.sh` and `tests/run-handoff-index-tests.sh` stay
  green, as does the whole suite (`just test`).
