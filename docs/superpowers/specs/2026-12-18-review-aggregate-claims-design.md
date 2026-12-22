# Review prompt: check aggregate claims against the verified set (#348)

**Size:** small change — one prompt section plus one test assertion.

## Intent

The agent review (`scripts/review-pr.sh`, prompt `scripts/lib/review-prompt.md`)
verifies itemised claims one by one and then never holds the sentence that
**summarises** them against the set it just derived. Observed on
`BI-ArchiveUploader` PR #440: every recipe→fixture row was verified correctly,
yet the opening line "Four recipes, four fixtures." (there are three fixtures)
went unflagged. Counts and quantifiers ("all", "both", "every", "none", "N
things") are where docs drift re-enters, so the fix is a targeted instruction,
not a generic "be more thorough".

## Goals

- After verifying an itemised set, the reviewer re-reads every counting or
  quantified statement about that set — in docs prose, headings, code comments,
  PR-visible text in the diff — and checks it against the derived set.
- A false aggregate claim is reported as a concern like any other factual error.

## Non-goals

- Loading the linked issue's acceptance criteria — that is #260 (a missing
  input). This change does not depend on it, but the wording is general enough
  that once #260 feeds AC into the prompt, AC-style summary claims are covered
  too.
- Changing the JSON reply schema, verdict semantics, or the ADR-002 §2.4
  auto-block rules.

## Anti-goals

- A broad "double-check everything" sentence that does not name the failure
  shape (counts/quantifiers vs. the verified items).
- Making aggregate mismatches auto-block: they are ordinary findings.

## Approaches

1. **New short section "Aggregate claims" in `review-prompt.md`, placed after
   the "Focus on" list and before the auto-block rules** (chosen). Names the
   step explicitly as a final pass over what was verified, with the #348 shape
   as a one-line example. Cheap: the derivation has already been done.
2. One extra bullet in the "Focus on" list. Rejected: the list is about *what
   kinds* of defect to look for; this is a *procedure step* (close the loop
   after itemised verification), and a bullet among four reads as one more
   category to skim.
3. A second review pass (separate agent call) that only checks summary claims.
   Rejected: doubles review cost and latency for a defect a single instruction
   addresses.

## Design

- Section heading: `## Aggregate claims — check the rollup`.
- Content: when the diff states a count, or a quantifier (`all`, `both`,
  `every`, `each`, `none`, `only`, "N things"), about a set whose members you
  verified individually, recount against your own per-item findings before
  returning. Report a mismatch as a concern with `file:line`, at the severity
  you would give the itemised error it implies (a wrong count in user-facing
  docs is typically `medium`). Include the worked example in one line
  ("Four recipes, four fixtures" where one recipe spans two fixtures → three
  fixtures).
- Test: `tests/run-script-tests.sh` asserts the section heading is present in
  the template, mirroring the #490 assertion (`tests/run-script-tests.sh:1311`),
  so a future edit dropping it fails CI.

## Left to the builder

Exact wording of the section body, within the content above.
