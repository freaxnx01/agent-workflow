# `/ai-stats`: lead time and change failure rate — design

Issue: freaxnx01/agent-workflow#1099.

## Problem

`/ai-stats` says whether a dispatch shipped and what it cost. It does not say how long the
change took or whether it broke something afterwards. Without both, nobody can tell whether
more autonomy pays off.

## Goals

- Median and p90 for dispatch → PR opened and PR opened → merged, shown separately so human
  waiting time does not count as pipeline time.
- A change failure rate per review lane.
- Missing data reads as unknown, never as zero or as "no failure".

Non-goals: backfilling markers on old issues, showing the new fields in bridge, a failure
rate for changes the pipeline did not make.

## Approaches

1. **Extend `/ai-stats` and add an explicit `caused-by` marker (chosen).** The collector
   already links issues to merged PRs, and the marker follows the `dispatched-by` /
   `enriched-by` pattern.
2. Infer failures from `fix` PRs that mention an agent PR. Rejected: in a sample, many hits
   were review follow-ups or incidental references. Reverts are almost absent.
3. A separate command. Rejected: it would duplicate the collection.

## Design

### Lead time

- Starts at the issue's **first** dispatch, so retries are included. Under `--since` it is
  still the first dispatch of all, not the first in the window.
- "PR opened" is the earliest creation and "merged" the latest merge among the issue's
  shipped PRs.
- Unknown when a timestamp is missing or the PR was opened before the first dispatch.

### Failure

- A shipped issue **failed** when a bug issue naming its PR was **opened** from 0 to 14
  days after that PR was merged. Merge stands in for deploy.
- The marker is a line of its own in the bug issue's body, above any section `/enrich`
  writes: `<!-- caused-by: owner/repo#N -->`. `N` is the PR, or the issue it closed. Several
  markers are allowed. A malformed one is ignored, so the bug counts as unmarked.
- The rate covers only issues whose 14-day window has **closed**. Younger ones are listed
  beside it with their failures so far, otherwise the rate would look too good.
- A **bug issue** has a title of type `fix`, the label `bug`, or a valid marker. Those
  without a marker are counted next to the rate. The rate is a lower bound, and the report
  says so.
- A marker in a repo that was not scanned is not seen. `--all` is the scope for cross-repo
  causes.

### Who writes the marker

`/new`, `/enrich` and `/enrich-phased`, on GitHub only, and only when the causing PR is
established: the user named it, or the investigation traced the defect to it. They never
guess and never ask for it.

### Contract

`--json` stays an array of per-issue records and only gains fields. `shipped_prs` stays an
array of numbers. The count of unmarked bugs is not a per-issue fact, so it appears only in
the live report; a report rendered with `--from` says it is not recorded.
