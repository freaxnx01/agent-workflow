# `/epic` — slash command to manage epics (#179)

Status: **draft, blocked on a human decision** (A3 below, the Forgejo mapping).
Written by a headless `/enrich` run; no implementation plan exists yet, because a
plan built on an undecided Forgejo mapping would be speculative.

## Intent

`docs/glossary.md` separates three axes: an **epic** is *what work, what scope*, a
**milestone** is *when does this ship*, a **label** only marks. #172 gave the
milestone axis `/milestone`; epics were explicitly out of scope there. This adds
the epic axis so an operator can create an epic, attach issues to it, and see its
progress without leaving Claude Code.

## Goals

- Create an epic tracker issue.
- Attach an existing issue to an epic, and detach it again.
- List open epics with child progress (`done/total`).
- Show one epic with its children and their state.
- Report every write from a read-back, never from an exit code (same rule as
  `/milestone`, `commands/milestone.md:42-47`).

## Non-goals

- Converting the existing checklist-style epics (#2, #3, #4 — all closed) to the
  new mapping.
- Nested epics (an epic inside an epic). GitHub allows it; the command does not
  create or render it.
- Any change to `/enrich`, `/queue`, autopilot or the pipeline.
- Azure DevOps (see A4).

## Anti-goals

- An epic must never be picked up by enrichment or dispatch. `/epic new` must not
  apply `needs-enrichment` (which `/new` applies by default and autopilot keys on).
- No silent re-parenting: attaching an issue that already has a parent epic stops
  and reports the current parent.
- No fuzzy matching of epic names — an epic is addressed by issue number.

## Approaches considered (GitHub)

1. **Native sub-issues + `epic` label** *(chosen)*. The epic is an ordinary issue
   labelled `epic`; children are linked with GitHub's sub-issue REST API through
   `gh api`. GitHub keeps the parent/child relation and the progress count
   (`sub_issues_summary`) itself.
2. **Tracking issue with a `- [ ] #N` checklist.** Works on every forge, and is
   what epics #2–#4 used. Rejected for GitHub: the glossary calls its bookkeeping
   manual — nothing keeps the checklist in sync with the issues
   (`docs/glossary.md:41-43`); the command would have to edit body text to add or
   remove a child.
3. **Label only** (`epic:<name>` on each child). Rejected: the glossary says a
   label is not a grouping mechanism (`docs/glossary.md:60-70`).

## Design

### Shape

One forge-detecting command file, `commands/epic.md`, with `## GitHub`,
`## Forgejo`, `## Azure DevOps` and `## Unknown host` sections, exactly like
`commands/milestone.md`. No `/gh:epic` / `/fj:epic` split.

### Verbs

Five verbs; anything else prints the usage block and stops. No argument → `list`.

```text
/epic list
/epic show <epic>
/epic new <title>
/epic add <issue> to <epic>
/epic remove <issue> from <epic>
```

### GitHub mechanics

- `gh` has no sub-issue command (`docs/glossary.md:49-51`); everything goes
  through `gh api`. Probed 2026-12-18 on this repo:
  `GET repos/{repo}/issues/179/sub_issues` returns `[]`,
  `GET repos/{repo}/issues/179` carries
  `sub_issues_summary {total, completed, percent_completed}` and `id`,
  `GET repos/{repo}/issues/179/parent` returns 404 "No parent issue found".
- **`list`** — `gh issue list --label epic --state open --json number,title`, then
  per epic `sub_issues_summary` from `gh api repos/{repo}/issues/<n>`. Render
  `#n title  completed/total`.
- **`show <epic>`** — `gh api repos/{repo}/issues/<epic>/sub_issues` →
  number, title, state per child. Refuse if `<epic>` lacks the `epic` label.
- **`new <title>`** — ensure the label exists
  (`gh label create epic … || true`), then
  `gh issue create --title "[epic] <title>" --label epic --body …`. The `[epic] `
  prefix follows #2–#4. Read back the label; no `needs-enrichment`.
- **`add <issue> to <epic>`** — check `GET …/issues/<issue>/parent`: 404 → no
  parent, continue; 200 → stop and report the existing parent. Then
  `POST repos/{repo}/issues/<epic>/sub_issues` with
  `-F sub_issue_id=<child .id>`. **The body takes the child's numeric REST `id`
  (e.g. `4989250250`), not its issue number, and must be sent typed (`-F`), not
  as a string (`-f`).** Verify this against the API before relying on it. Read
  back via `GET …/issues/<issue>/parent`.
- **`remove <issue> from <epic>`** —
  `DELETE repos/{repo}/issues/<epic>/sub_issue` with `-F sub_issue_id=<id>`; read
  back `…/parent` → 404.

### Forgejo mechanics — **undecided (A3)**

Forgejo has no native sub-issues. Two candidates:

- **Checklist tracker**: epic issue labelled `epic`, children as `- [ ] #N` lines
  in its body; `add`/`remove` rewrite the body, `show` reads the checklist and
  each child's state. Glossary's "works everywhere" option
  (`docs/glossary.md:41-43`).
- **Issue dependencies**: child "blocks" the epic via
  `repos/{repo}/issues/<epic>/dependencies`. Structured, but means *blocks*, not
  *contains*, and Forgejo then refuses to close the epic while children are open.

A human has to pick before the plan is written.

### Azure DevOps

Out of scope for this issue: the section prints "not supported on Azure DevOps —
use the native Epic work-item type" and stops. AzDO has a native `Epic` type
(`commands/new.md:259`), so parity is a separate, simpler follow-up.

## Tests

A Layer-1 doc-contract test `tests/run-epic-doc-tests.sh` (style of
`tests/run-milestone-due-tests.sh`) asserting at least: all five verbs in the
usage block; `sub_issue_id` is sent with `-F`; `new` does not mention
`needs-enrichment` as a label it applies; a read-back after every write; the
four forge sections exist. Discovered automatically by `tests/run-all.sh`.

## Docs

- `commands/README.md:61-63` — add `/epic` to the forge-agnostic list.
- `docs/COMMAND-CHEATSHEET.md` — one line next to `/milestone`.
- `docs/glossary.md` `## Epic` — name `/epic` as the command for the axis.

## Left to the builder

Exact rendering of `list` / `show`, the `new` body template, error wording.
