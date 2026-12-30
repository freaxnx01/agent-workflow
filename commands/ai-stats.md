---
description: ai-implement dispatch stats — ship rate, per-issue grade, agent and model breakdown
---

Report how the `ai-implement` pipeline is actually performing: how many issues were
dispatched, how many shipped, what it cost, and which agent/model combinations are
carrying their weight.

Run the collector, then read the report back to me. Arguments passed to `/ai-stats`
go straight through:

```bash
bash "$HOME/.claude/scripts/lib/ai-stats.sh" $ARGUMENTS
```

Common invocations:

| Command | Scope |
|---|---|
| `/ai-stats` | the current repo |
| `/ai-stats --all` | every repo under the authenticated owner that has dispatched |
| `/ai-stats --repo owner/name` | one named repo (repeatable) |
| `/ai-stats --since 30d` | only dispatches in the last 30 days (`Nd` / `Nw` / `Nm`, or an ISO date) |
| `/ai-stats --limit all` | show every row of the per-issue table, not the first 40 |
| `/ai-stats --json` | raw per-issue records, for piping into `jq` |
| `/ai-stats --no-exclude` | include repos excluded by default (see below) |

Sandbox repos (`*-sandbox`) are **excluded from the totals by default** — a sandbox
exists to absorb failed runs, so its zeroes are noise rather than signal. They are
still listed under an **Excluded** heading at the foot of the report, never dropped
silently. `--exclude <glob>` replaces the default globs; `--no-exclude` clears them.
A repo named explicitly with `--repo` always counts.

## Where the numbers come from

Nothing extra is tracked — the report is reconstructed from what the pipeline already
writes to GitHub:

- **Dispatches** — every `ai-implement` label event in an issue's timeline, so a
  redispatch counts as a separate attempt.

- **Outcome, agent, model, turns, cost** — parsed out of the `## ai-implement run`
  comments that `scripts/post-run-report.sh` posts on the issue.

- **Shipped** — the issue was closed by a pull request that was merged. Read from
  **two** sources and unioned, because neither alone is complete:

  - `ClosedEvent.closer` — catches a PR authored by `app/github-actions`, for which
    GitHub forms **no closing reference** at all. That is every PR this pipeline opens,
    so on a pipeline-driven repo this is the source that finds most of them.
  - `closedByPullRequestsReferences` — catches an issue closed by hand that a merged PR
    still points at.

  The `ClosedEvent` selection is queried separately with `last:`, not folded into the
  label-event window: a close is late in an issue's timeline, so sharing one `first:100`
  page with label events would let a heavily relabelled issue push the closer off the
  page.

- **Lane** (`ai-merge` / `human-merge` / `none`) — derived, not marked. For each
  dispatch the review-label history is replayed up to **dispatch + 60s** (never past
  the next dispatch) and the resulting state is read. State, not "added in the same
  call": a redispatch does not re-add a label the issue already carries. The 60s of
  slack exists because `/gh:implement` applies the review label in a *second* call
  after `ai-implement`. **Human-merge wins** when both are present, as the pipeline
  itself decides it, and the deprecated `ai-pre-preview` / `ai-auto-review` spellings
  map onto the new ones per ADR-009. `none` is a claim, not a default: review labels
  share the `first:100` label-event page with `ai-implement`, so when that page is full
  and the replay saw no review event at all, the lane reads `unknown` — the add may
  have fallen off the page — rather than claiming the issue had no review lane.

- **Source** (`manual` / `autopilot` / `bridge`) — a hidden
  `<!-- dispatched-by: … -->` marker in a comment the dispatcher posts immediately
  before applying `ai-implement`. The label event's own actor cannot tell them apart:
  autopilot runs with the same PAT as the user. Writers are `/gh:implement`,
  `scripts/autopilot.sh` and bridge. A marker pairs with a dispatch when it was posted
  from 10 minutes before to 2 minutes after it, and between the neighbouring
  dispatches; the closest one wins. `scripts/retry-dispatch.sh` redispatches through
  `gh workflow run`, which creates no label event — those retries are not dispatches
  here, and carry no marker.

- **Enrichment source** (`autopilot` / `headless` / `interactive`, plus a `quick` /
  `full` mode) — a hidden `<!-- enriched-by: …; mode: … -->` line as the first line of
  the issue body's `## Implementation Plan`, written by `/enrich` and
  `/enrich-phased`. It is read from the **current** body, so a re-enriched issue
  attributes all of its earlier attempts to the latest enrichment.

That means an issue closed by hand with no merged PR, or by a PR that closed nothing,
reads as *not shipped* even if the work landed. Say so when the shipped count looks low
rather than treating it as a pipeline failure.

## JSON fields

The main consumer of this collector is the bridge cockpit's **Stats** tab, not the
terminal: `--json` is the contract, and the Markdown report is only the CLI view. Field
names and value sets below are stable. New fields are only ever **added** — an existing
one never changes its name, type or meaning.

| Field | Type | Values / meaning |
|---|---|---|
| `repo` | string | `owner/name` |
| `issue` | number | issue number |
| `title` | string | issue title |
| `state` | string | `OPEN` \| `CLOSED` |
| `dispatches` | array of ISO timestamps | one per `ai-implement` label event in the window |
| `shipped_prs` | array of numbers | merged PRs that closed the issue |
| `runs` | array of objects | one per `## ai-implement run` comment in the window |
| `attempts` | number | `dispatches \| length` |
| `cost` | number | USD summed over `runs` |
| `shipped` | boolean | `shipped_prs` is non-empty |
| `plan` | string | `enriched` \| `none` \| `unknown` — whether a plan existed at dispatch |
| `grade` | string | `A`–`F`, see below |
| `dispatch_events` | array of `{at, lane, source}` | one per dispatch in the window, in time order; `at` equals the matching `dispatches` entry |
| `dispatched_at` | ISO timestamp | first dispatch in the window |
| `last_dispatched_at` | ISO timestamp | last dispatch in the window |
| `lane` | string | `ai-merge` \| `human-merge` \| `none` \| `unknown` — from the **latest** dispatch in the window |
| `source` | string | `manual` \| `autopilot` \| `bridge` \| `unknown` — from the latest dispatch |
| `enrichment_source` | string | `autopilot` \| `headless` \| `interactive` \| `unknown` |
| `enrichment_mode` | string | `quick` \| `full` \| `unknown` |
| `dispatch_to_pr_s` | number or null | seconds, first dispatch → earliest PR `created_at`; `null` when unknown |
| `pr_to_merge_s` | number or null | seconds, that `created_at` → latest PR `merged_at`; `null` when unknown |
| `failure` | string | `failed` \| `none` \| `unknown` — see "Change failure rate" below |
| `failure_window` | string | `open` \| `closed` \| `unknown` — whether the 14-day follow-up window has elapsed |
| `failed_by` | array of strings | bug issues (`owner/repo#n`) that marked this issue or one of its PRs as the cause, within the window |

Every value set is **closed**. Anything unrecognised — a marker that is absent, a value
outside the set, a `--from` dump taken before these fields existed — reads `unknown`.
It is never guessed. The raw inputs the derivation runs on (`review_events`,
`label_events_capped`, `dispatch_markers`, `enrichment`, `prs`, `failure_refs`) are
internal and may change shape.

`null` means unknown for `dispatch_to_pr_s` and `pr_to_merge_s` — never 0 and never
"instant". A `--from` dump taken before #1099, a PR missing a timestamp, or an issue
that never shipped all read `null`.

**Read lead time and failure rate live, not from an old dump.** A dump does not know
about bugs filed after it was taken, so an aged one shows a closed window with too few
failures. A dump taken with `--since` has lost the earlier dispatches, so reading it
back with `--from` can shorten dispatch → PR.

**Writer contract.** Any dispatcher that wants its dispatches attributed posts, as its
own comment, immediately before it applies `ai-implement`:

```markdown
🚀 Dispatched to `ai-implement` by <who>.

<!-- dispatched-by: bridge -->
```

The marker must be on the comment of its own dispatch — not folded into a comment that
is written once and not re-posted on a redispatch — and it must precede the label, since
the pairing window reaches only 2 minutes past the dispatch.

## Enrichment correlation

The report groups issues by whether they carried an `## Implementation Plan` when
dispatched, so you can see whether enrichment actually predicts shipping. Runs from
before this was recorded show as **unknown** — that is most of the history, so give
the split time to fill in before drawing conclusions from it.

## Per-issue grade

| Grade | Meaning |
|---|---|
| **A** | shipped on the first attempt, under $2 |
| **B** | shipped in one or two attempts |
| **C** | shipped, but took three attempts |
| **D** | shipped only after more than three attempts, or cost $10+ |
| **F** | never shipped |

## Change failure rate

A merged agent PR counts as **failed** when it needs a fix or revert within **14 days**
of merge — merge stands in for deploy, since this pipeline has no separate deploy step.
The failure is recorded on the issue, not reconstructed from history: reverts are
almost absent, and a `fix` PR that mentions an agent PR is as often a review follow-up
as a real regression. Instead, a bug issue carries a hidden marker naming what it was
caused by:

```markdown
<!-- caused-by: owner/repo#N -->
```

`/new`, `/enrich` and `/enrich-phased` write it when the cause is established — never guessed. `N` may
name either the causing PR or the issue it closed; a cause in another repo still
resolves, but only when that repo is also in scope (pass `--all` to cover every repo a
cause might live in, not just the one you're asking about).

The rate is only meaningful over issues whose 14-day window has **closed** — a
same-week dispatch hasn't had time to fail yet, so it is reported separately as
"window open" rather than folded into the rate as a success. **The rate is a lower
bound**: a failure nobody marked is not in it. The report prints the count of bug
issues without a valid marker next to the rate for exactly that reason — never quote
the rate without also giving its sample size and that unmarked count.

## Reading it back

Lead with the headline rates and the spend per shipped issue. Then call out the
outliers rather than reciting every table — the repos and models burning dispatches
without shipping, and any model whose OK rate is far off its cost, and any lane,
source or enrichment source whose ship rate is far off the others. Keep it short; the
full tables are already on screen.

Say plainly when a row is thin: most history predates the `dispatched-by` and
`enriched-by` markers and reads **unknown** in the source and enrichment-source
tables. Lane works on history immediately — the review labels were always there — so
that split is the one worth reading first.

Name which of the two lead-time segments is slower — dispatch → PR or PR → merge —
rather than reading both medians aloud; that's the number worth acting on. Never quote
the change failure rate without its sample size and the unmarked-bug-issue count next
to it: a rate with a thin sample or a high unmarked count is not yet a signal.

If you run into blockers, find a solution and update this command for the future.
