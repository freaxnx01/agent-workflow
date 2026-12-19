# Headless `/enrich` Step 7: no `/gh:implement` instruction — design (#511)

## Problem

`commands/enrich.md`, GitHub section, `### Step 7 — Confirm`, ends with:

> "Issue is ready — run `/gh:implement $ISSUE` to trigger the agent-workflow."

That line is printed on every run, `--headless` included. A headless run's
output lands in `enrich-<n>.log` (autopilot) or a subagent report
(`/enrich-batch`), where the line reads as a manual step somebody skipped.
No headless caller expects the reader to run `/gh:implement`:

- `scripts/autopilot.sh` applies `ai-implement,ai-review-ai-merge` itself
  after the session returns (the `dispatch_labels` write in the per-issue
  function), or — on an enrich-only repo — stops at
  "enriched (enrich-only, not dispatched)" and leaves dispatch to
  `bridge dispatch`.
- `commands/enrich-batch.md` (### Scope boundary) never dispatches and tells
  its session not to relay Step 7's `/gh:implement` line.

So "the caller dispatches" is not true for every caller either. The only
statement true for all three is: this headless run applied no dispatch label;
dispatch is left to whatever launched it.

## Design

1. In the **GitHub** section's Step 7 (not the Forgejo Step 7 — Forgejo has no
   headless mode), add a headless bullet that replaces the closing line:

   > - Under `--headless`, in place of the line below (and in place of the
   >   workflow-file line above): "Issue is enriched. Headless run — this
   >   session applied no dispatch label; dispatch is left to whatever
   >   launched it." Do not print `/gh:implement` …

   The `size:l` escalation bullet keeps precedence — it is not a "ready"
   outcome. The workflow-file *warning text* is still printed under headless;
   only its `/gh:implement will stop` sentence is replaced.
2. Scope the existing closing bullet to non-headless runs
   ("Without `--headless`: …").
3. Update the stale sentence in `commands/enrich-batch.md` ### Scope boundary
   that says Step 7 "ends with run `/gh:implement`" — headless Step 7 no longer
   does. Keep the "do not relay a dispatch step" rule.
4. Extend `tests/run-enrich-headless-doc-tests.sh` with assertions on the
   GitHub Step 7 block (extracted from the first `### Step 7 — Confirm` up to
   the next `## ` heading, so the Forgejo Step 7 is never matched):
   - a bullet starting `- Under \`--headless\`` exists;
   - that bullet says "no dispatch label";
   - the exact headless message string is present, and contains no
     `/gh:implement`;
   - the `/gh:implement $ISSUE` closing line is scoped by `Without \`--headless\``.

## Acceptance criteria

- GitHub Step 7 has a `--headless` bullet whose printed line names no
  `/gh:implement` and states no dispatch label was applied.
- The default closing line is scoped to non-headless runs.
- The Forgejo Step 7 is unchanged.
- `commands/enrich-batch.md` no longer claims Step 7 always ends with
  `/gh:implement`.
- `tests/run-enrich-headless-doc-tests.sh` covers the above and passes;
  `just test` (`tests/run-all.sh`) passes.

## Out of scope

- `scripts/autopilot.sh` applies `ai-implement` without the workflow-file check
  Step 5.5 defers to `/gh:implement`. That is a separate gap; not touched here.
