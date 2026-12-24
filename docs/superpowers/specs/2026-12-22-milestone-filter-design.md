# Milestone filter for the list commands (#1003) — design

Status: **approved** under `/enrich --headless` (self-review passed; assumptions
are listed in the issue).

## Intent

Answer "what is left in this batch?" from any list command. #149 (decision 2)
split this read-side filter from the `/new --milestone` write side.

## What exists today

| Command | Milestone scope today |
|---|---|
| `/issues` | positional `[<milestone> \| pick]`, all three forges |
| `/triage` | positional, but the Azure DevOps section never applies it |
| `/queue` | none; the file says it takes no arguments |
| `/done` | none |
| `/ai-funnel`, `/enrich-batch` | already have `--milestone` |

Four defects would make a flag give wrong answers:

1. `gh issue list --milestone "<unknown>"` prints `[]` and exits 0 (checked
   2026-12-22). `/triage` skips the lookup for a title it takes to be exact, so a
   typo reads as "nothing open".
2. An Azure DevOps iteration node's `path` is `\Project\Iteration\Sprint 1`, while
   `System.IterationPath` stores `Project\Sprint 1`. `/issues` step 5 never says
   to convert it.
3. `children[]` and `azdo_iterations` return first-level nodes only, so a nested
   sprint cannot be resolved, whatever `--depth` is.
4. `/done` fetches 30 rows (Forgejo) or 30 days (Azure DevOps). Filtering after
   that would hide most of an older milestone.

## Goals

- `/issues`, `/triage`, `/queue` and `/done` accept `--milestone <name>` on
  GitHub, Forgejo and Azure DevOps.
- Without a milestone, each command's output is unchanged.
- An unknown name is never reported as an empty list.

## Non-goals

- `--milestone current`. What "active" means is open in #149. Until then
  `current` is an ordinary name.
- `/parked`, `/roadmap`: verb commands whose issues sit in `backlog` by design.
- `/prs`, `/ai-stats`: they do not list issues.
- Changing `/ai-funnel` or `/enrich-batch`.
- Forgejo's unverified `&milestones=` parameter, and its sort parameters (#331).

## Approaches considered

1. **One argument grammar in the four command files, plus two Azure DevOps
   helpers (chosen).** It extends the convention `/issues` and `/triage` already
   follow. The commands stay self-contained.
2. **A shared shell argument parser.** Rejected: the commands are prompts, the
   resolution step may need to ask the user, and `$ARGUMENTS` with quotes in it
   does not pass safely through a shell string.
3. **Flag only, dropping the positional form.** Rejected: it breaks existing use.

## Design

### Arguments (all four commands)

| Argument | Meaning |
|---|---|
| *(none)* | no scope, as today |
| `<name>` or `--milestone <name>` or `--milestone=<name>` | scope to one milestone |
| `pick` or a bare `--milestone` | list the milestones and ask |

- The name is everything after the flag, minus one pair of surrounding quotes, so
  titles with spaces work.
- Text before the flag, or any other flag: print the usage line and stop.
- Resolution stays as documented in `/issues`: exact title, else a unique
  case-insensitive substring (say which title it resolved to), else ask. Never
  fall back to all issues, never create a milestone.
- The lookup always runs, on every forge, even for a title that looks exact.
- `/issues`, `/triage` and `/queue` look up open milestones. `/done` looks up open
  and closed ones, because a finished batch is usually closed.
- A scoped run names the milestone it used, also when the list is empty.

### GitHub

- `/issues`: filter unchanged.
- `/triage`: filter unchanged; the lookup becomes mandatory.
- `/queue`: the pattern `/issues` uses, `filterBy:{milestoneNumber:$ms}` with
  `-f ms=<number>`, and the whole flag omitted when unscoped.
- `/done`: `--milestone "<title>" --limit 100` when scoped. The unscoped command
  stays as it is.

### Forgejo

Client-side title check (`want`), as `/issues` does. `/done` raises `limit` from 30
to 100 when scoped and reports the fetched count, so truncation can be stated.

### Azure DevOps

Two helpers in `scripts/lib/azdo.sh`:

- `azdo_iteration_dates`: one line per iteration at any depth up to 3, root
  included: `<System.IterationPath><TAB><YYYY-MM-DD, or 9999-12-31>`. The second
  path segment is dropped by position, because it is localized. #991's plan
  specifies the same function; whichever lands first defines it.
- `azdo_iteration_clause <path>`: the WIQL condition. Empty path: prints nothing.
  Project root: `=`. Anything else: `UNDER`. Single quotes are doubled.

The root needs `=` because `UNDER` the root matches every work item. The root is
this forge's `backlog`, so the name `backlog` resolves to it unless an iteration
is really called that. A name matches the last path segment or the full path; two
iterations sharing a last segment count as ambiguous.

`/done` drops its 30-day window when scoped.

### `/queue` and blockers outside the milestone

A scoped fetch does not contain blockers from other milestones. Today's rule would
call them "gone". When scoped, look the blocker up: if it is open, keep the blocked
issue at the end of the list and say it waits on `#N` in the other milestone. Only
a closed or missing blocker is gone.

## Testing

A new Layer-1 runner executes the commands' own fences against fixtures, scoped and
unscoped, for each forge. The helpers get cases in `run-azdo-lib-tests.sh`.
`tests/run-parked-label-spelling-tests.sh` selects fences by index and must pass
unmodified.
