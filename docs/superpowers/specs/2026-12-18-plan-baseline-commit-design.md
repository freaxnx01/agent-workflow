# Record the baseline commit in enrich plans — design (#274)

## Intent

`/enrich` inlines the full implementation plan into the issue body. A plan's
value is in its file paths, line numbers and code blocks, and those go out of
date fastest. Nothing in the body says which commit the plan was written
against. A run that sits `queued` while `main` moves therefore implements a
stale plan verbatim: the implementation contract tells the agent to trust the
plan's line numbers and diffs. A real case on a
work repository: the run sat queued for about 21 hours and would have created a
duplicate of a class that had just shipped.

If the plan records its baseline, a staleness check becomes one command
instead of a judgement call.

## Goals

- Every plan written by `/enrich` and `/enrich-phased` opens its
  `## Global Constraints` section with one baseline line. The line gives the
  `origin/main` commit the plan was written against and the command that
  checks for drift.
- The line reaches the issue body the implementing agent reads.
  `/enrich` Step 6 asserts it is there before writing.
- A Layer-1 doc test pins the wording, so the rule cannot drift out of either
  command.

## Non-goals

- **A dispatch gate in `/gh:implement`.** The issue calls it "arguably the
  stronger fix" and also "happy to split that out". Recording the baseline is
  the prerequisite either way. This change is that prerequisite only.
- **Changing the implementation contract** (`commands/gh/implementation-contract.md:108`,
  `:200`, "Trust the plan's line numbers and diffs"). That changes the pipeline
  contract every consumer runs under. It belongs with the gate follow-up.
- **The "remove `ai-implement` before editing a queued issue" operator note.**
  It is a different concern. `/enrich` already refuses an issue that carries
  `ai-implement` (Step 1).

## Anti-goals

- A check that is never empty. The plan's own docs commit lands on `main`
  after the baseline (Step 5), and the plans of other enrichments land there
  too. A plain `git log <sha>..origin/main` would therefore always print
  something. That would teach readers to ignore it and make it useless as a
  future gate.

## Design

### Which commit is the baseline

The baseline is the newest `origin/main` commit the working tree contains when
writing-plans runs:

```bash
git fetch origin && git merge-base HEAD origin/main
```

Why not the alternatives:

- **`git rev-parse HEAD`** can include the spec commit Step 3 just made, which
  is not on the remote yet.
- **`origin/main` alone** can be ahead of a working tree that was not rebased.
  The plan was then written against older code than the SHA claims.
- **The post-push SHA** cannot work: the plan file cannot contain the SHA of
  the commit that adds it.

### The line

The plan's `## Global Constraints` section opens with this line, where
`<sha>` is the full 40-character SHA:

```markdown
- **Baseline is `origin/main` at `<sha>`.** Before implementing, check the plan
  still applies: `git log --oneline <sha>..origin/main -- . ':!<specs-dir>' ':!<plans-dir>'`
  — empty output means nothing outside the enrichment docs has changed since the
  plan was written; otherwise re-read the files the listed commits touch.
```

`<specs-dir>` and `<plans-dir>` are the directories Step 4 resolved, for
example `docs/superpowers/specs`. Excluding them removes the plan's own docs
commit and other enrichments' docs from the output, so empty output means
"still valid". The pathspec exclusion `':!dir'` is standard git (≥ 1.9).

### Where it is written

| File | Section | Change |
|---|---|---|
| `commands/enrich.md` | GitHub Step 4 | Resolve the baseline before invoking writing-plans; tell writing-plans the line rule explicitly, the same way the `**Files:**` rule is handled |
| `commands/enrich.md` | Forgejo Step 4 | The same rule. Forgejo links the plan file, so the line living in the plan is enough |
| `commands/enrich.md` | GitHub Step 6 | Assert that the composed body's `## Implementation Plan` contains a `**Baseline is \`origin/main\` at \`<40-hex>\`.**` line. It sits next to the `**Files:**` awk check |
| `commands/enrich-phased.md` | Phase `plan` (GitHub and Forgejo) | The same rule. Point at `/enrich` Step 4 as the source of truth for the wording |
| `tests/run-enrich-baseline-doc-tests.sh` | new | Layer-1 doc test |

The elision rules (`commands/enrich.md` Step 6, "Keep, always: … Global
Constraints") already keep the line in an elided body, so they need no change.

## Approaches considered

1. **Record in the plan, assert in Step 6 (chosen).** Changes only the prompts,
   is cheap, and is the prerequisite the issue names.
2. **Record plus a warn-only check in `/gh:implement`.** Turns the line into a
   gate now. Rejected for this issue: the issue offers to split it, and the
   gate's warn-vs-block policy is a separate decision.
3. **Record the baseline as an issue label or comment instead of in the plan.**
   Rejected: the issue body is the only thing the agent reads, and Forgejo
   bodies only link the plan.

## Left to the builder

- The exact sentence that tells writing-plans the rule, provided the line
  format above is what ends up in plans.
- How the doc test is split into assertions.
