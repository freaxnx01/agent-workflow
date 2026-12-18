# Out-of-harness implementation contract — design (#320)

Status: **approved via headless `/enrich --quick`** (2026-12-18). The self-review
passed and no one-way door was found. Assumptions are recorded in the issue body.

Issue: [freaxnx01/agent-workflow#320](https://github.com/freaxnx01/agent-workflow/issues/320)

## Problem

`commands/gh/implementation-contract.md` picks one of three contract variants with
an ordered rule (`:14-48`):

- **docs-only** — rules 1–3
- **buildless** — rule 4, only when the *whole repo* has no test runner
  (`:32-45`)
- **code** — rule 5, everything else

The code contract opens with "No production code without a failing test first"
(`:84`).

So a repo with a working harness, plus a change whose files no harness reaches,
lands on code and is asked for something impossible. The agent can only satisfy
that by scaffolding test infrastructure the plan forbids, or by fabricating
RED/GREEN output. Two live cases from `anim-bossinfo-ch/BI-ArchiveUploader`, both
from the same day:

- **#259**: guards a `just lint-yaml` recipe. It changes `justfile` and
  `AGENT-NOTES.md`. The only CI job that runs Pester does not install `just`.
- **#261**: a console tool with no test project. The spec decided not to add one,
  because the logic it calls is already covered by `BaseConfigResolverTests`.

The deciding question is per change, not per repo: **can this change be reached by
the harness this repo has?**

## Design

### A fourth variant: `out-of-harness`

This is a new, separately named variant, not a qualifier on buildless. Two reasons:

- `/gh:implement` prints "one line naming the variant chosen and the rule that
  selected it" (`commands/gh/implement.md:142-144`). A distinct name keeps that
  line unambiguous and lets the re-dispatch staleness check
  (`commands/gh/implement.md:146-160`) compare by variant.
- Buildless's body asserts "This repo has **no test runner**". AC 4 forbids the new
  body from saying that.

The existing three bodies are unchanged. The change is additive.

### Selection: the new rule 5

It goes between buildless (rule 4) and the fallback, which becomes rule 6.

> 5. **Change is out of harness reach** → **out-of-harness**. The repo has a
>    runner, but the issue body records that this change's files are outside every
>    configured test target. All of the following must hold:
>    - The issue body contains a line beginning with the marker
>      `**Out of harness reach:**` that names the changed files and why no test
>      target reaches them. `/enrich` writes it into the plan header.
>    - The issue's plan contains no "Write the failing test" step.
>
>    Disqualifiers. Any one of them drops through to code:
>    - **No marker.** An issue that merely *omits* tests, or whose plan has no
>      test step without saying why, is not this case. Use code.
>    - **An AC mandates tests**: "new tests cover X", "the full suite passes with
>      a new test for Y".
>    - **Mixed change.** The marker covers only some of the changed files, or the
>      plan also changes files a test target does reach. Use code. The reachable
>      part gets its test, and the agent says in the PR which files had none.

The issue suggests the hard condition ("changed files are outside every configured
test target") should be recorded by `/enrich` rather than re-derived. The selector
trusts the recorded marker. It does not re-derive harness reach. A fixed, greppable
marker keeps a loosely worded hand-written issue from triggering the variant by
accident.

### Where `/enrich` records the marker

In `commands/enrich.md` Step 4, both the GitHub and Forgejo sections get a
paragraph:

- When the repo has a test runner but the plan deliberately has no failing-test
  step, the plan header carries one line:
  `**Out of harness reach:** <files> — <why no configured test target reaches them>`.
- In quick mode, also record the decision as an Assumption, with the evidence
  `file:line` (the CI job, the missing test project).

It sits in the plan header, not in a new `##` section. That way it reaches the
issue body through the verbatim plan inline (Step 6), and a re-run replaces it
along with the plan. A new heading would need adding to
`enrich_body_strip_markdown`'s owned-heading list.

### Contract body

The body is buildless's, minus the buildless claim:

- Heading: `## Implementation contract — change outside the test harness`.
- It says the repo **does** have a test harness, and that **this change's** files
  (`<files>`) are outside every test target because `<why>`. Both are filled in
  from the marker line.
- Do not add a test project, test framework or new test infrastructure to reach
  them. Do not modify existing tests.
- If the plan names an existing test that already covers the logic (#261's
  `BaseConfigResolverTests`), run it and paste the output.
- The BEFORE/AFTER evidence from the plan's verification commands is the same as
  buildless. The `git diff --name-only` requirement is the same.
- Manual check: if the plan lists one, do not claim you ran it. List it as the
  outstanding human verification.
- The "AC contradicts observation" clause and the turn-budget section are taken
  verbatim from buildless.
- Like buildless, if the plan has no verification commands, stop rather than post.

### Trap list

"Four traps" becomes "Five traps". The new entry names
`BI-ArchiveUploader#259` and `#261` as worked examples, in the style of the
existing `game-geography-quiz#18` entry. The existing trap that says "Rule 5 used
to be rule 4" is renumbered to read "the fallback (now rule 6) used to be rule 4".

### Stale counts elsewhere

These already say "two" while there are three variants. They are reworded to carry
no count, so a fifth variant does not make them stale again:

- `commands/gh/implement.md:139-140`: "the two contract variants"
- `commands/gh/assign.md:34-35`: the same
- The frontmatter `description:` (`implementation-contract.md:2`) and the "Three
  variants" sentence (`:6`) are updated to list four.

### Test

There is a new Layer-1 doc test, `tests/run-implementation-contract-doc-tests.sh`,
following `tests/run-autopilot-doc-tests.sh`. It uses grep-F asserts and is
auto-discovered by `tests/run-all.sh`. It asserts:

- the out-of-harness variant heading and body exist
- the body does not contain "no test runner"
- the rule list has a rule 6 fallback
- the trap list names `#259` and `#261`
- `/enrich` documents the `**Out of harness reach:**` marker

It also asserts the code variant still contains the strings
`tests/run-build-agent-prompt-tests.sh:93-95` depends on.

This makes #320's own contract **code**: the change touches `tests/**`, so rule 3
does not apply.

## Out of scope

- Automatically deriving harness reach from CI config (the issue calls it the
  hardest part).
- `CHANGELOG.md`: it is generated by git-cliff (`cliff.toml`).
- Re-posting contracts on the two BI-ArchiveUploader issues. Their interim
  superseding comments stay.
