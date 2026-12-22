# `/status-md` — a committed `STATUS.md` snapshot (#266)

Status: **approved (headless quick `/enrich`, 2026-12-18)**.

Issue: [freaxnx01/agent-workflow#266](https://github.com/freaxnx01/agent-workflow/issues/266)
Draft this lands: `docs/drafts/status-command.md` (deleted by this change)

## Problem

`/roadmap`, `/issues`, `/milestone` and `/queue` answer "what is the state of
things" with live forge queries. After `/clear`, at session start, or in a
subagent that only needs orientation, that answer should be one file read.
`STATUS.md` is that file: generated, committed, never hand-edited. Issues stay
canonical; the file is a cache.

## Findings that change the draft

1. **`/status` is a Claude Code built-in** (version, model, account). A
   user-level `commands/status.md` would collide with it. The command lands as
   **`/status-md`**, named after the file it produces. The file stays `STATUS.md`.
2. **`/done` is a read-only listing** of closed issues (`commands/done.md:2`,
   `:14-20`), not an end-of-work step. The draft's "regenerate at the end of
   `/done`" (`docs/drafts/status-command.md:17-18`) rests on a wrong premise.
3. **`parse-chain.sh` is never installed.** `setup/link-commands.sh` copies
   `scripts/lib/*.sh` and `scripts/autopilot.sh` only (`setup/link-commands.sh:110-140`).
   The draft looks for `$HOME/.claude/scripts/parse-chain.sh`, falls back to
   `scripts/parse-chain.sh` (only present inside this repo), and swallows the
   error (`docs/drafts/status-command.md:193-215`). In every consumer repo,
   "Blocked by" would silently come out empty.
4. **No installer wiring is needed for the command itself.** `link-commands.sh`
   discovers `commands/**/*.md` with `find` (`setup/link-commands.sh:69-85`).
   "Register in `setup/link-commands.sh`" therefore means installing
   `parse-chain.sh`.

## Design

### Shape: thin command, tested lib

Follow the `ai-funnel` split (`commands/ai-funnel.md:16`,
`tests/run-ai-funnel-tests.sh`): the command file parses nothing and calls

```bash
bash "$HOME/.claude/scripts/lib/status-md.sh" $ARGUMENTS
```

`scripts/lib/status-md.sh` owns collection, rendering and writing. It is
installed by the existing `scripts/lib/*.sh` loop, needs no installer change of
its own, and is Layer-1-testable through a `--from <file>` seam.

### Interface

```text
status-md.sh [show|write] [--from FILE]
```

- `show` (default) prints the rendered snapshot. Touches nothing.
- `write` overwrites `./STATUS.md`, prints the summary line, does **not** commit.
- `--from FILE` renders from a normalized JSON file instead of the forge.
- Anything else → usage on stderr, exit 2.

Env: `PARSE_CHAIN` (default `<lib dir>/../parse-chain.sh` — the same relative
position in the repo and under `~/.claude/scripts/`), `STATUS_NOW` (ISO-8601
"now", for deterministic relative dates in tests).

Exit codes: `0` ok · `2` usage · `3` unknown forge · `4` `parse-chain.sh`
missing · `5` collection failed.

### Normalized shape

Both forges normalize to one object; one renderer reads it:

```json
{"total": 7, "issues": [{"number": 42, "title": "…", "body": "…",
  "updated": "2026-12-18T09:00:00Z", "labels": ["P1"], "milestone": "v1",
  "wip": true}]}
```

`total` is the forge's open-issue count (GitHub `totalCount`); on Forgejo it is
`null` when the 100-item page came back full (count unknown), otherwise the
length.

### Collection

- **GitHub:** one GraphQL call, as in the draft (`docs/drafts/status-command.md:110-140`)
  plus `totalCount`. WIP = any `OPEN` PR in `CROSS_REFERENCED_EVENT` or
  `CONNECTED_EVENT` — verbatim `/issues`' rule (`commands/issues.md:83-96`).
- **Forgejo:** `tea api` as in the draft (`docs/drafts/status-command.md:149-181`),
  WIP = open PR whose title/body says `close[sd]/fix(e[sd])/resolve[sd] #N` or
  whose head is `issue-N-*` — verbatim `/issues`' rule (`commands/issues.md:172-194`).
  Temp files via `mktemp`, not fixed `/tmp` paths.
- **Anything else** (Azure DevOps, unknown): exit 3 with the detected host and a
  pointer to `gh auth login` / `tea login add`.

### States and render

States, first match wins: `Parked` (`parked` label) → `Roadmap` (`roadmap`) →
`WIP` → `Blocked` (a `Blocked by:` ref that is still in the open set) → `Ready`.
No new label vocabulary.

Blockers come from `parse-chain.sh`, called once per body that contains
`Blocked by`. If the script is missing, exit 4 before collecting. A non-zero
exit from it fails the run — never swallowed.

Layout follows the draft's example (`docs/drafts/status-command.md:326-364`):
banner comment, summary line, one `## <milestone>` table per milestone
(alphabetical, case-insensitive), `## Unscheduled` for no milestone, one-line
counts for Roadmap and Parked, footer. Table columns: `#`, Title, Prio
(`P0`/`P1`/`P2` label or `—`), Blocked by, State, Updated (relative). Row sort:
state (`Blocked`, `WIP`, `Ready`), then prio, then newest number. `|` in titles
is escaped. A truncation line appears when `total` exceeds the rendered count
or is `null`. Zero issues → banner plus "No open issues." and the footer.

### Regeneration

`/wrap-up` gains one step: **if `STATUS.md` already exists** at the repo root,
run `status-md.sh write` and commit it with `TODO.md` (or alone as
`chore: regenerate STATUS.md`). Presence is the opt-in: repos that never ran
`/status-md write` see no change and no extra forge calls. No git hook.

## Non-goals

- Cross-repo view (`bridge`'s job).
- A `Spec` column — no machine-readable enrichment marker exists yet.
- Changing `/issues`, `/queue` or `parse-chain.sh`.
- Azure DevOps collection.

## Testing

`tests/run-status-md-tests.sh` (auto-discovered by `tests/run-all.sh`) with
`tests/fixtures/status-md-issues.json`: states, blocker resolution against the
open set, sort order, milestone grouping, Unscheduled, Roadmap/Parked counts,
pipe escaping, relative dates under `STATUS_NOW`, truncation line, empty input,
usage exit 2, missing `parse-chain.sh` exit 4, `write` creating `STATUS.md`
without committing, the installer placing `parse-chain.sh`, and the doc wiring
(command file, listings, `/wrap-up` step, draft removed).
