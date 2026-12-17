# ai-stats: dispatch lane, dispatch source and enrichment source (#843)

**Issue:** freaxnx01/agent-workflow#843
**Status:** approved (headless quick enrich, 2026-12-17)
**Main consumer:** the bridge cockpit **Stats** tab, which reads `ai-stats.sh --json`
(freaxnx01/bridge `docs/superpowers/specs/2026-10-24-bridge-cockpit-design.md:201`).

## Problem

`/ai-stats` (`scripts/lib/ai-stats.sh`) counts every `ai-implement` label event the
same way. It cannot tell:

- **which lane** a dispatch went into: AI-merge (`ai-review-ai-merge`) or
  human-merge (`ai-review-human-merge`),
- **who dispatched it**: a person running `/gh:implement`, the autopilot driver
  (`scripts/autopilot.sh`) or bridge (`bridge dispatch`),
- **how the plan was made**: autopilot's nested headless `/enrich`, a manual
  `--headless` / `/enrich-batch` run, or an interactive `/enrich` / `/enrich-phased`
  session, in quick or full mode.

The label event's actor does not help: autopilot runs with the same PAT as the user.
Nothing durable records the dispatcher or the enrichment mode today.

## Design

Three independent signals, each written once by the tool that knows it and read back
by `ai-stats.sh`. Nothing new is tracked outside GitHub.

### 1. Lane: derived from review-label state at dispatch

The lane needs no new marker. For each `ai-implement` LabeledEvent at time `t`, the
collector replays the review labels' LabeledEvent/UnlabeledEvent history up to
`t + 60s` (bounded above by the next dispatch) and reads the state:

| Review labels on the issue at `t + 60s` | `lane` |
|---|---|
| `ai-review-human-merge` or the deprecated `ai-pre-preview` | `human-merge` |
| otherwise `ai-review-ai-merge` or the deprecated `ai-auto-review` | `ai-merge` |
| none of them | `none` |
| no label history in the record (a `--from` dump from before this change) | `unknown` |

- **State, not "added in the same call".** A redispatch does not re-add the review
  label: it is already on the issue. Only the replayed state classifies it.
- **The 60s slack** exists because `/gh:implement` applies the review label in a
  second call after `ai-implement` (`commands/gh/implement.md:253-256`).
- **Human-merge wins** when both are present, as in the pipeline itself
  (`.github/workflows/agent-implement.test.yml:485`, "human-merge wins over
  ai-merge").
- Old label names map per ADR-009 (`docs/DECISIONS.md:1061-1062`).

UnlabeledEvents are fetched under their own alias, so they do not eat into the
`first:100` window that the dispatch count depends on.

### 2. Source: a hidden marker in a dispatch comment

Every dispatcher posts one comment immediately **before** it applies `ai-implement`:

```markdown
🚀 Dispatched to `ai-implement` by <who>.

<!-- dispatched-by: autopilot -->
```

Value set: `manual` | `autopilot` | `bridge`. Writers in this repo:

- `scripts/autopilot.sh`: `autopilot`, posted just before the single dispatch-label
  call (`scripts/autopilot.sh:438-440`). Best-effort: a failed comment is logged and
  the dispatch still happens, because a missing statistic is cheaper than a stalled
  lane. A dry run posts nothing (the driver test already asserts that).
- `commands/gh/implement.md`: `manual`, a separate comment on **every** dispatch.
  The implementation-contract comment cannot carry it, because it is not re-posted on
  a redispatch (`commands/gh/implement.md:145-160`).
- Bridge (`freaxnx01/bridge` `internal/dispatch/config.go:75`) writes `bridge`. That
  writer is out of this repo; this spec defines the contract it follows.

**Pairing.** Sort the issue's dispatches. A marker belongs to dispatch `i` when its
comment's `createdAt` is after dispatch `i-1`, at most 10 minutes before and at most
120s after dispatch `i`, and before dispatch `i+1`. If several qualify, the one closest to dispatch `i`
wins. No qualifying marker means `source: unknown`. A marker whose label edit later
failed has no dispatch to pair with and drops out.

`scripts/retry-dispatch.sh` redispatches through `gh workflow run`, which creates no
label event. Retries are not counted as dispatches today and get no marker.

### 3. Enrichment source: a hidden line in the plan section

`/enrich` and `/enrich-phased` write, as the first line under the issue body's
`## Implementation Plan` heading:

```markdown
<!-- enriched-by: autopilot; mode: quick -->
```

- `enriched-by`: `autopilot` when the run got `--autopilot`; otherwise `headless`
  when it got `--headless`; otherwise `interactive`.
- `mode`: `quick` when `$QUICK` is `yes` (also implied by `--headless`), otherwise
  `full`. `/enrich-phased` always writes `interactive; mode: full`.

`--autopilot` is a new boolean flag for `/enrich`. Like `--accept-low` it is read
**only** from the command arguments, never inferred from the issue or the repo.
`scripts/lib/parse-enrich-args.sh` resolves it into two new output lines,
`ENRICHED_BY=` and `ENRICH_MODE=`, so the rule lives in one tested place. Both
autopilot wrappers (`scripts/lib/agent-cmd-enrich.sh`,
`scripts/lib/agent-cmd-enrich-sdk.sh`) append `--autopilot` to the prompt.

The line travels with the plan: `enrich_body_strip_markdown` cuts the whole
`## Implementation Plan` section on re-enrichment, so a re-run overwrites it.

`ai-stats.sh` fetches the issue `body` and extracts the marker that follows the
`## Implementation Plan` heading. A missing marker, or a value outside the set, is
`unknown`. Never guessed.

### `--json`: the contract bridge consumes

The change is **additive**. Every existing field keeps its name, type and meaning
(`dispatches` stays an array of ISO timestamps). Each record gains:

| Field | Type | Values / meaning |
|---|---|---|
| `dispatch_events` | array of `{at, lane, source}` | one per dispatch in the window, in time order; `at` equals the matching `dispatches` entry |
| `dispatched_at` | ISO timestamp | first dispatch in the window |
| `last_dispatched_at` | ISO timestamp | last dispatch in the window |
| `lane` | string | `ai-merge` \| `human-merge` \| `none` \| `unknown`, from the **latest** dispatch in the window |
| `source` | string | `manual` \| `autopilot` \| `bridge` \| `unknown`, from the latest dispatch in the window |
| `enrichment_source` | string | `autopilot` \| `headless` \| `interactive` \| `unknown` |
| `enrichment_mode` | string | `quick` \| `full` \| `unknown` |

A record read with `--from` from a dump taken before this change has none of the raw
fields; every new field then defaults to `unknown` (timestamps still derive from
`dispatches`). The field list and value sets are documented in a `## JSON fields`
section of `commands/ai-stats.md`, which is the reference bridge codes against.

### Markdown report (CLI view)

Three tables, same columns as **By enrichment** plus cost:

- **By lane**: grouped by the record's `lane` (its latest dispatch); rows in the fixed
  order `ai-merge`, `human-merge`, `none`, `unknown`, empty rows skipped.
- **By source**: `manual`, `autopilot`, `bridge`, `unknown`.
- **By enrichment source**: `autopilot`, `headless`, `interactive`, `unknown`.

Columns: `| <Key> | Issues | Shipped | Rate | Attempts/issue | Cost |`. The report
does not need to show everything bridge shows; the JSON carries the detail
(per-dispatch events, mode).

### Collector changes (`issue_query`)

- `body` on each issue node.
- `unlabeledEvents: timelineItems(first:100, itemTypes:[UNLABELED_EVENT])` with
  `createdAt label{name}`.
- `comments(first:60)` becomes `comments(last:100)`. Marker comments add one comment
  per dispatch, which would push run reports out of a `first:60` window on churned
  issues; the newest comments are the ones the report needs.

`shape_program` keeps the raw inputs (`review_events`, `dispatch_markers`,
`enrichment`) and `grade_program` derives the fields above, so `--from` dumps and
fixtures exercise the derivation without the network.

## Out of scope

- The bridge-side marker writer (`dispatched-by: bridge`). Separate change in
  freaxnx01/bridge.
- Forgejo and Azure DevOps: `ai-stats` is GitHub-only, and neither forge's body
  inlines the plan.
- Backfilling markers on past issues. History reads `unknown`.
- `ai-funnel.sh`.

## Acceptance criteria

- `ai-stats.sh --json` records carry `dispatch_events`, `dispatched_at`,
  `last_dispatched_at`, `lane`, `source`, `enrichment_source`, `enrichment_mode`
  with exactly the value sets above; existing fields are unchanged.
- Lane is derived from review-label state at each dispatch, human-merge wins, a
  redispatch with the label already present still classifies, and the second-call
  review label of `/gh:implement` within 60s classifies as `human-merge`.
- Source pairs a `dispatched-by` marker to the dispatch it precedes; no marker gives
  `unknown`; an orphan marker is ignored.
- Enrichment source reads the marker under `## Implementation Plan`; no marker gives
  `unknown`.
- A `--from` dump without the new raw fields renders and grades as before, with the
  new fields `unknown`.
- The report has **By lane**, **By source** and **By enrichment source** tables.
- `autopilot.sh` posts the autopilot marker comment before the dispatch-label call,
  posts none on a dry run, and still dispatches when the comment fails.
- `/gh:implement` posts the manual marker comment on every dispatch, before
  `ai-implement`.
- `parse_enrich_args` emits `ENRICHED_BY` and `ENRICH_MODE`; both autopilot wrappers
  pass `--autopilot`; `/enrich` Step 6 and `/enrich-phased` write the enriched-by
  line as the first line of `## Implementation Plan`.
- `commands/ai-stats.md` documents the JSON fields and value sets.
- `tests/run-all.sh` passes.
