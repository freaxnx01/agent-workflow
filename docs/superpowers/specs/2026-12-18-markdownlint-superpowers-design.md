# markdownlint on docs/superpowers — design

Issue: #497

## Problem

`.markdownlint-cli2.yaml` lists `docs/superpowers/**` under `ignores:`, so the
specs and implementation plans in that tree get no markdown rule checks. The
exclusion arrived in #139 (CHANGELOG: "markdownlint now ignores transient agent
working docs"), with the reason "one-time process artifacts, not maintained
prose". That reason no longer holds. `/enrich` inlines every plan verbatim into
an issue body, which the implementing agent reads and humans review, so these
files are rendered and read long after they are written.

## Measurement (2026-12-18, markdownlint-cli2 v0.22.1, repo config minus the ignore)

- 327 files, 1,151 errors in 214 files. The `notes/` file is clean.
- By rule: MD032 750, MD038 113, MD031 100, MD040 61, MD018 44, MD007 26,
  MD001 16, MD036 10, MD022 8, MD024 5, MD056 3, MD034 3, MD012 3, MD005 3,
  MD051 2, MD048 2, MD046 2.

Four rules fire because of how this tree is written. Their output is not broken:

| Rule | Why it fires here | Why it is not a defect |
|---|---|---|
| MD018 no-missing-space-atx | Issue refs wrapped to the start of a line (`#354 body would…`). 43 of 44 hits are `#NNN`. The 44th is `` #N` `` inside a wrapped code span. | GitHub does not render `#354` as a heading. Worse, `--fix` adds the space and turns each one into a real H1. In the trial it produced 44 new MD025 errors plus MD022/MD026 errors. |
| MD038 no-space-in-code | Code spans that quote literal text with deliberate spaces (`` `## ` ``, `` `7 4 1 ` ``, `` ` · **Billing:** ` ``). | The spaces are the content. `--fix` trims them and changes what is quoted. |
| MD032 blanks-around-lists | writing-plans' `**Files:**` paragraph followed directly by a `- Create:` list (sampled: `plans/2026-07-21-consolidate-claude-provisioning.md:79`). | GFM lets a list interrupt a paragraph, so it renders the same. |
| MD001 heading-increment | Plans go straight from `# Title` to `### Task N`, because `/enrich` inlines them under the issue's `## Implementation Plan`. 15 of 16 residual hits are 2026-12-18 plans. | In the issue body, where the plan is meant to be read, the levels are correct. |

## Decision

Lint the tree again. Turn off only the four rules above, and only for this
path. Clear the remaining backlog once.

1. Remove `docs/superpowers/**` from the root `ignores:`.
2. Add `docs/superpowers/.markdownlint-cli2.yaml` with `config:` turning off
   MD001, MD018, MD032 and MD038, each with a one-line reason. markdownlint-cli2
   merges a subdirectory's `config:` into the root config. This was checked:
   MD013 and MD060 stay off and the four rules go off under the subdirectory.
   A plain `.markdownlint.yaml` there would replace the root config instead and
   bring back 9,199 MD013 errors.
3. Replace the root comment with one that points to the new file and records
   why the exclusion was dropped, so the next reader does not have to work it
   out again.
4. Clear the backlog. With the four rules off, 228 errors remain. Running
   `markdownlint-cli2 --fix` clears 143 of them (MD031, MD007, MD022, MD034,
   MD012, MD005) and touches 27 files. The other 85 errors in 45 files are
   fixed by hand:
   - MD040 (61): give each bare fence a language. Use `text` when none fits.
   - MD036 (10): turn a bold line that is really a heading into a heading.
   - MD048 (2) / MD046 (2): convert to backtick fences.
   - MD056 (3): escape the stray `|` in a table cell as `\|`.
   - MD024 (5) / MD051 (2): these mostly quote command text verbatim
     (`plans/2026-08-04-enrich-lock.md` repeats `commands/enrich.md` step
     headings, and `plans/2026-12-18-enrich-headless-blockers.md` links
     `#never-wait`). Use an inline `<!-- markdownlint-disable-next-line MDxxx -->`
     with a reason instead of rewriting the quote.

`docs/ai-notes/**` keeps its exclusion. It is out of scope (see Consequences).

## Rejected alternatives

- **Keep the exclusion and only document the reason.** The issue's Impact
  section rules this out: the files render in issue bodies.
- **Lint only files written after a cutoff date** (a dated ignore glob such as
  `docs/superpowers/*/2026-0[7-9]-*`). markdownlint-cli2 has no
  "new violations only" mode, and CI runs `pre-commit run --all-files`
  (`.github/workflows/lint.yml`). The glob would need editing every month and
  would leave the old plans that `/enrich` re-runs read without checks.
- **Enforce MD032 and MD001 and change the writing-plans and /enrich
  conventions instead.** That is a larger change to shared tooling, and both
  patterns render correctly.

## Safety checks done

- `scripts/check-plan-coverage.sh` gave identical output for all 123
  MD032-affected plans before and after `--fix`.
- `plan_workflow_paths` (`scripts/lib/plan-workflows.sh`) also gave identical
  output on a workflow-editing plan.
- No test reads a `docs/superpowers` file's bytes. The references in
  `tests/run-azdo-plan-pointer-tests.sh` are path strings only.

## Acceptance criteria

- `.markdownlint-cli2.yaml` no longer lists `docs/superpowers/**`, and its
  comment says why.
- `docs/superpowers/.markdownlint-cli2.yaml` turns off exactly MD001, MD018,
  MD032 and MD038, each with a reason.
- `pre-commit run markdownlint-cli2 --all-files` passes, and its count of
  linted files includes the `docs/superpowers` files.
- A new file `docs/superpowers/plans/zz-probe.md` that contains a bare fence
  fails the hook with MD040.
- No `#NNN` issue reference in the tree has become a heading.
- `pre-commit run --all-files` passes.

## Consequences

- From now on, every `/enrich` run (pre-commit hook and PR CI) has to produce
  specs and plans that pass the other rules. A concurrent enrichment that lands
  a non-compliant file after this merges turns `main` red until it is fixed.
- The one-time cleanup touches about 60 historical specs and plans. The edits
  are whitespace, fence languages and headings. Already-closed issues keep
  their old inlined copies.
- `docs/ai-notes/**` keeps the same kind of exclusion. It was not measured
  here.
