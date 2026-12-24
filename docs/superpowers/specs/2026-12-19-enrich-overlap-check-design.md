# Design: `/enrich` checks recent merges and issue comments for overlap (#620)

## Intent

While enriching bridge#387, `/enrich` designed a new per-tick log although a comment
on the issue already pointed out that #379 (PR #398, merged the same day) had added
exactly that journal. The implementing agent noticed and adapted, but the spec and
plan in the issue body were wrong. `/enrich` must notice work that already landed,
or that an issue comment points at, **before** it designs — and once more right
before it writes the plan, because `main` moves while enriching.

## Current state

- `commands/enrich.md:225-227` (GitHub Step 1) already fetches the issue **with**
  comments (`gh issue view $ISSUE --comments`), and the Forgejo Step 1 fetches the
  comments API. The comments are read, but only Step 1.5/2.5 use them (lock
  detection). Nothing tells brainstorming to treat them as design input.
- Nothing in `/enrich` or `/enrich-phased` looks at what merged since the issue was
  filed, and nothing re-checks `origin/main` before the plan is written.
- Step numbers are referenced by name elsewhere (`scripts/autopilot.sh`,
  `docs/AUTOPILOT.md`, `tests/run-autopilot-driver-tests.sh` name "Step 2.5"), and
  `tests/run-enrich-cost-rules-doc-tests.sh` expects exactly two `(#cost-rules)`
  links, one per Step 3.

## Goals

1. Every issue comment (other than the lock comments) is design input. A comment
   that names another issue/PR or says overlap/duplicate/already-done is followed:
   the referenced item is opened and its relation to this issue is decided.
2. Before proposing approaches, brainstorming lists what landed on `origin/main`
   since the issue was created on the paths the design will touch, and the spec
   records the result.
3. Right before writing the plan, `/enrich` fetches `origin/main` again and re-runs
   the same query on the plan's file paths, adapting the plan when something new
   landed.

## Non-goals

- No new script, no new label, no new escalation trigger. An overlap finding is a
  design input, not a reason to stop.
- No change to `/gh:implement` (the dispatch-time spec-freshness check is #162).
- No step renumbering.

## Anti-goals

- Listing every merge of the last month into the context window — on this repo that
  is hundreds of commits. The query is scoped to paths.
- Treating "query found nothing" and "query failed" the same.

## Approaches

1. **Chosen — one shared `## Overlap check` section in `commands/enrich.md`,
   forge-neutral `git log`**, linked from the GitHub and Forgejo Step 3 and Step 4
   and from `/enrich-phased`'s `spec` and `plan` phases. The query is
   `git log --since=<issue createdAt> --format='%h %ad %s' --date=short origin/main -- <paths>`.
   Squash-merge subjects carry the PR number (`… (#913)`), so the PR is
   identifiable without the PR API. Works identically on GitHub, Forgejo and Azure
   DevOps checkouts.
2. `gh pr list --state merged --search "merged:>=<date>" --json number,title,files`.
   Rejected: GitHub-only, needs a limit tuned to repo volume, and file lists are
   truncated per PR.
3. A new `scripts/lib/enrich-overlap.sh` helper with fixture tests. Rejected for
   now: the logic is a single `git log` call plus judgment; a library would wrap one
   line. Revisit if the query grows logic.

## Design

### The `## Overlap check` section (new, top level in `commands/enrich.md`)

Placed after `## Cost rules`, before `## GitHub`. It has three parts:

**Comments are design input.** Read every comment fetched in Step 1 except the
`🔒`/`🔓` lock lines. For each comment that references another issue or PR (`#N`,
a PR URL) or says the work overlaps, is a duplicate, or already exists: open the
referenced item (`gh pr view N` / `gh issue view N` on GitHub, `tea` on Forgejo)
and decide its relation — **build on**, **supersedes this issue**, or
**unrelated** — with a one-line reason.

**Before designing — what landed since the issue was filed.** Once brainstorming's
codebase exploration has named the files and directories the design will touch,
and before it proposes approaches:

```bash
git fetch origin
git rev-parse origin/main          # remember as <base-sha> for the re-check
git log --since=<issue createdAt> --format='%h %ad %s' --date=short origin/main -- <paths>
```

`<issue createdAt>` comes from `gh issue view $ISSUE --json createdAt -q .createdAt`
(Forgejo: the issue's `created_at`). Open every listed commit/PR whose subject is
not obviously unrelated and judge it the same way as a referenced comment.

**Record it.** The spec gets a `## Prior art / overlap` section listing each
referenced item and each relevant commit with its relation, or the line
`None found — checked comments and origin/main since <createdAt> on <paths>.` In
quick mode every **build on** / **supersedes** relation is also an Assumption
(with the commit hash or PR number as evidence). A **supersedes** finding is a
Blocked (⛔) item: the issue may not need implementing at all, and that is the
human's call.

**Before the plan — re-check `origin/main`.** Right before invoking writing-plans:

```bash
git fetch origin
git log --format='%h %ad %s' --date=short <base-sha>..origin/main -- <paths the plan will change>
```

Anything listed is read and the plan built on it; if it changes the design, the
spec is amended in the same commit. Empty output is the normal case.

**Failure is not "nothing found".** If `git fetch` fails, follow the existing
rules: interactive — tell the user; headless — [Never wait](#never-wait). <!-- markdownlint-disable-line MD051 -- verbatim quote of commands/enrich.md, where the anchor lives -->

### Links

- GitHub Step 3 and Forgejo Step 3: one sentence linking `(#overlap-check)` for
  the comment and pre-design parts. The existing `(#cost-rules)` sentence stays.
- GitHub Step 4 and Forgejo Step 4: one sentence linking `(#overlap-check)` for the
  re-check, before writing-plans is invoked.
- `commands/enrich-phased.md`: Phase `spec` (both forges) points at
  `enrich.md`'s Overlap check before brainstorming; Phase `plan` (both forges)
  points at its re-check before writing-plans. `enrich-phased` already defers to
  `/enrich` as source of truth for shared blocks (its Step 6 references).

### Test

`tests/run-enrich-overlap-doc-tests.sh` (Layer-1 doc test, discovered by
`tests/run-all.sh`) asserts: the section exists; it names comments as design
input, `git fetch`, `git log --since`, `origin/main`, `createdAt`, the
`<base-sha>..origin/main` re-check, `Prior art / overlap`, and the
"None found" line; exactly four `(#overlap-check)` links in `enrich.md`
(two Step 3, two Step 4); `enrich-phased.md` references `#overlap-check` at least
four times; and the `(#cost-rules)` count stays at two.

## Left to the builder

Exact wording and line placement within the named steps.

## Prior art / overlap

- #162 (open, `/gh:implement` spec-freshness precondition) — **unrelated**: it
  checks at dispatch time; this checks at enrichment time.
- #198 (open, consolidate enrich/enrich-phased duplication) — **unrelated**, but
  the shared-section approach is in its spirit.
- `git log --since=2026-11-16 origin/main -- commands/enrich.md commands/enrich-phased.md`:
  #913, #833, #806, #789, #634, #786, #720, #696, #610 — none adds an overlap or
  freshness check.
