# Review commands: naming and scope clarity (#202)

Status: **approved (headless quick `/enrich`, 2026-12-18)**. Small change, short design.

Issue: [freaxnx01/agent-workflow#202](https://github.com/freaxnx01/agent-workflow/issues/202)

## Question

`review` and `code-review:code-review` have confusingly similar names for different
scopes (a named PR vs the local diff). Give them a naming/clarity pass so the right
one is obvious at a glance.

## Finding: three review entries, only one of them is ours

The issue quotes `review` with the description "Review a GitHub pull request; for
your working diff use /code-review". No command file in this repo carries that
text: it was a Claude Code **built-in**. Today a session's `/` menu shows three
review entries:

| Entry | Owner | Scope | Editable here? |
|---|---|---|---|
| `/gh:review` | this repo, `commands/gh/review.md` | open agent PRs, checked against **their issue's acceptance criteria**; posts the review, then nudges the owning agent to fix (`commands/gh/review.md:2`, `:6-8`) | **yes** |
| `/code-review` | Claude Code built-in | the current local diff, or a PR / branch / path target; correctness bugs at a chosen effort level | no |
| `/code-review:code-review` | plugin `code-review@claude-plugins-official` (enabled in the operator's `~/.claude/settings.json`) | one pull request, generic code review ("Code review a pull request") | no |

The real distinction is not "PR vs diff" (the built-in does both). It is
**generic code review** (`/code-review`, `/code-review:code-review`) versus
**pipeline review against the issue's AC, with a fix nudge** (`/gh:review`). Our
docs never say this. `/gh:review` appears in `commands/README.md:84` and on the
`docs/COMMAND-CHEATSHEET.md:58` Review row without a word on how it differs from
the other two.

## Goals

- Record the finding (this spec).
- Make `/gh:review`'s `description:` say what sets it apart and name `/code-review`
  for the generic case, so the `/` menu disambiguates on its own.
- Add one "which review?" line to each of the two command listings.

## Non-goals and anti-goals

- **No rename of `/gh:review`.** Its name is referenced by `/commands`
  (`commands/commands.md:43,45`), the cheatsheet, the README and other users' muscle
  memory: a public-interface change, i.e. a one-way door. The finding doesn't need
  it, because the `gh:` namespace already sets it apart once the description says why.
- **No edit to the built-in or the plugin.** Neither lives in this repo.
- **No change to the operator's plugin settings.** Whether to disable the plugin is
  the operator's call (see Consequences).
- **No edit to the body of `commands/gh/review.md`.** Only the `description:` line
  changes.
- No edit to `README.md`: `docs/generated/software-factory-knowledge.md` mirrors it
  (`scripts/build-knowledge-bundle.sh`), and the listings below are enough.

## Approaches

1. **Sharpen `/gh:review`'s description and add a disambiguation line to the
   listings** (chosen). It fixes the visible cause and changes no behaviour.
2. **Rename `/gh:review`** (for example to `/gh:ac-review`). Rejected: it is a
   one-way door on a public command name, and it leaves the two external entries
   exactly as confusing as before.
3. **Close the issue with no change, since the quoted built-in is not ours.**
   Rejected: `/gh:review` now adds to the same naming cluster, and nothing in our
   docs separates the three.

## Design

- `commands/gh/review.md` front-matter, line 2 (body byte-identical):

  ```yaml
  description: Pre-review agent PRs against their issue's acceptance criteria, then nudge the agent to fix — for a generic code review of a diff or PR use /code-review
  ```

- `docs/COMMAND-CHEATSHEET.md`, directly under the path table, a new paragraph:

  ```markdown
  **Which review?** `/gh:review` checks an agent PR against **its issue's acceptance
  criteria** and nudges the agent to fix. For a generic code review, use the
  built-in `/code-review` (local diff, or a PR / branch / path) or the plugin's
  `/code-review:code-review` (one PR). Neither of those reads the issue.
  ```

- `commands/README.md`, on the GitHub-only paragraph, `/gh:review` gets a short gloss:
  `` `/gh:review` — checks agent PRs against their issue's AC (for a generic code
  review use the built-in `/code-review`) ``.

- Test: `tests/run-review-naming-doc-tests.sh` (Layer 1, picked up by
  `tests/run-all.sh`) asserts:
  - the description mentions acceptance criteria and `/code-review`;
  - the cheatsheet has the **Which review?** paragraph naming all three entries;
  - `commands/README.md` names `/code-review` next to `/gh:review`.

## Acceptance criteria

- `commands/gh/review.md`'s `description:` names the AC check and points at
  `/code-review` for generic review; the rest of the file is unchanged.
- `docs/COMMAND-CHEATSHEET.md` has a **Which review?** paragraph that names
  `/gh:review`, `/code-review` and `/code-review:code-review` and their scopes.
- `commands/README.md` glosses `/gh:review` and points at `/code-review`.
- `tests/run-review-naming-doc-tests.sh` exists and passes; `just test` and
  `just lint` pass.
