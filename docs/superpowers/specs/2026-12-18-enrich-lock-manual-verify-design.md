# Enrich lock: manual verification campaign (#245) — design (blocked)

Status: **blocked — handed to a human** by `/enrich 245 --quick --headless`.
No implementation plan was written; see *Why this is blocked*.

## Intent

#245 asks for the manual dry-run scenarios in two lock specs to be run against
real scratch issues:

- `docs/superpowers/specs/2026-08-04-enrich-lock-design.md:212-231` (`/enrich`, 5 scenarios)
- `docs/superpowers/specs/2026-08-04-enrich-phased-lock-design.md:236` onwards
  (`/enrich-phased`, 7 scenarios)

A scenario that does not behave as documented gets a bug report, not a silent
workaround.

## Why this is blocked

The issue is a **manual QA campaign**, not a code change. The `ai-implement`
pipeline runs one unattended agent session, and that session cannot carry out
most of the scenarios:

- **Stale-lock takeover** needs someone to answer a yes/no prompt
  (`commands/enrich.md:251`, `commands/enrich-phased.md:73`).
- **Abort at the approval gate** needs someone to decline the spec
  (`commands/enrich.md:348`).
- **Every `/enrich-phased` scenario** needs a real `/clear` between phases. Only
  the user can type `/clear` (`commands/enrich-phased.md:20-22`).
- **Lost race** needs two sessions running at once, or a hand-edited comment
  added inside a window of a few seconds.
- **Forgejo** needs the homelab `git-home` login, which the pipeline runner
  doesn't have.

Every full-run scenario also runs a complete brainstorm. Those runs use the
same subscription as pipeline dispatches (the `/enrich` *Cost rules*), so the
campaign costs real quota. Each scenario also creates scratch issues and
comments on GitHub, which is visible outside the repo.

## Options for the human

1. **Run the campaign by hand, as the issue says (recommended).** An operator
   follows the scenario lists in the two lock specs in an interactive Claude
   Code session, against scratch issues in a private sandbox repo. Any bug that
   turns up is filed with `/new`. The pipeline is not involved.
2. **Reframe it as automated Layer-1 doc tests.** Assert the lock wording and
   step order in `commands/enrich.md` and `commands/enrich-phased.md`, following
   the `tests/run-enrich-*-doc-tests.sh` pattern. The pipeline could do this,
   but it checks the text, not the behaviour, and it drops the issue's
   "real scratch issues" requirement.
3. **Split it.** The pipeline writes a runbook (scratch-repo setup, the exact
   `gh` commands that fake each lock state, the expected label and comment
   after each step). A human then runs it. The AC "all scenarios run" stays
   with the human.

## Non-goals

- No change to the lock mechanics in either command.
- No scratch issues created by this enrichment run.
