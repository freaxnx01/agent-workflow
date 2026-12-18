# classify-task: run the keyword heuristic over the original issue text only — Design

Issue: #333

## Intent

`/enrich` inlines the implementation plan (plus Acceptance Criteria, Assumptions,
Consequences, Global Constraints) into the issue body, and `classify-task.sh` runs
its keyword heuristic over the whole `ISSUE_BODY` (`scripts/classify-task.sh:222,225`).
Prose written for the implementer therefore picks the model. Observed on
`game-wipfelkratzer#17`: one "Swiss spelling" line in a Global Constraints block
moved a 3D-maths fix from `claude-sonnet-5` to `claude-haiku-4-5`, and the run
failed silently.

Fix: the heuristic only reads the text the issue author wrote — the title plus the
body **above the first enrich-owned heading**. Enrichment can no longer change the
model the heuristic picks.

## Goals

- Keywords below the first enrich-owned `##` heading (`Acceptance Criteria`,
  `Assumptions`, `Consequences`, `Implementation Plan`, `Spec`,
  `Spec & Implementation Plan`) never trigger a heuristic escalation.
- Keywords in the title or the original description keep working exactly as today.
- Un-enriched bodies classify byte-identically to today (the strip is a no-op on them).

## Non-goals

- Tuning the keyword lists or anchoring them to phrases.
- Having `/enrich` set a `model:*` label.
- Changing `classify-turns.sh`, which *needs* the plan headings
  (`scripts/classify-turns.sh:117,129`).
- Azure DevOps HTML descriptions (see Consequences).

## Approaches

1. **Bounded region, reusing `enrich_body_strip_markdown`** (chosen). The repo
   already has a tested filter that cuts a body at the first enrich-owned heading,
   fence-aware and CRLF-safe (`scripts/lib/enrich-body.sh:42-90`). `/enrich` uses it
   to strip a previous enrichment; the classifier wants exactly the same prefix.
   One source of truth for "which headings enrichment owns".
2. **Skip the heuristic for enriched bodies.** Rejected: it throws away the
   author's own signal ("fix typo in README" enriched → no longer Haiku), and
   detection would still need the same heading list.
3. **`/enrich` sets an explicit `model:*` label.** Rejected for this issue: changes
   a second component and its spend policy (labels bypass the attempt-1 cost guard,
   `scripts/classify-task.sh:29-35`), and every enriched issue would then have its
   model chosen by an LLM pass rather than the configured default.
4. **Narrow keywords to whole phrases.** Rejected: tuning without data; changes
   behaviour for un-enriched issues too.

## Design

- `classify-task.sh` sources `scripts/lib/enrich-body.sh` next to the existing
  `blocked-models.sh` source (`scripts/classify-task.sh:76-77`).
- In section 2, after `ISSUE_BODY` is resolved and before the keyword `grep`s, compute
  a local `heuristic_text="$(printf '%s' "$ISSUE_BODY" | enrich_body_strip_markdown)"`
  and grep that instead of `$ISSUE_BODY`.
- `ISSUE_BODY` itself is not modified (other consumers read the full body).
- The `reason=` strings stay byte-identical (`heuristic: default`,
  `heuristic: trivial-edit keywords`, `heuristic: refactor/architecture keywords`).
  No consumer parses them outside the tests, but nothing needs them to change.
- If python3 fails inside the filter, `set -e` aborts the step — same failure mode as
  every other python3 call on this path (`scripts/lib/forge.sh:80,125`).
- Update the header comment (stage 2) to say the heuristic reads the title and the
  original description only, and why (#333).

## Tests (Layer 1, `tests/run-script-tests.sh`, next to the heuristic cases)

- Wipfelkratzer shape: neutral title/description, then `## Implementation Plan`
  containing "Swiss spelling" → `heuristic: default`.
- `refactor` only below `## Assumptions` → `heuristic: default`, not Opus.
- `typo` in the description above `## Acceptance Criteria` → still Haiku.
- `Refactor` in the title line with an enriched body below → still Opus.
- `## Implementation Plan` inside a fenced code block in the original description is
  not a cut point (covered by the filter's fence handling; one case here proves the
  wiring).

## Left to the builder

- Exact fixture wording; placement of the new cases within the classify-task section.
