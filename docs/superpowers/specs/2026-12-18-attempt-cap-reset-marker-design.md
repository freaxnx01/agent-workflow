# Attempt cap: a re-enrichment reset marker — design (#321)

## Intent

`scripts/check-attempt-cap.sh` parks an issue after `MAX_ATTEMPTS` real runs and
tells the operator to re-enrich it. Nothing lets a re-enrichment count: the cap
counts every `## ai-implement run` comment ever posted, and those are append-only.
An operator who rewrites the plan exactly as asked is parked again on the next
dispatch (`anim-bossinfo-ch/BI-ArchiveUploader#305`). The cap must tell
**"tried again"** from **"tried again at something else"** without weakening the
guard for the first case.

## Goals

- A materially re-enriched issue can be dispatched again without raising
  `max-attempts` repo-wide.
- An issue redispatched without re-enrichment is parked at the same threshold.
- No run-report comment is edited or deleted — `/ai-stats` keeps its audit trail.
- The park comment names the concrete unpark sequence.

## Non-goals

- Resetting the **non-start** ceiling. Non-starts are a credential/runner problem;
  their park message says "Do not re-enrich" (`scripts/check-attempt-cap.sh:173`).
- `/ai-funnel` distinguishing "parked, re-enriched" (#318 consumes the marker later).
- Posting the marker from the Forgejo or Azure DevOps `/enrich` sections.
- Filtering comments by author.

## Approaches

1. **Reset marker comment (chosen).** `/enrich` posts a comment whose first line is
   `## enrichment revised` after it rewrites the body of an issue that already has
   run reports; the cap counts only run reports positioned after the most recent
   marker. Self-documenting in the timeline, reuses the comment scan the cap
   already does, and the decision sits with the command that rewrote the plan.
2. **Compare against `issue.lastEditedAt`.** No new convention, but any body edit
   (a typo fix, a label-adjacent tweak) resets the cap — too loose; and the
   `ISSUE_COMMENTS_JSON` seam is `{body}`-only, so it would need a second seam.
3. **Per-issue `max-attempts` override label.** Keeps the count, raises the cap per
   issue. Unbounded by construction (bump again each time) and says nothing about
   whether anything changed.

## Design

### The marker

A comment whose body starts with `## enrichment revised`, followed by a short
explanation:

```markdown
## enrichment revised

The spec and plan of this issue were rewritten after it was last dispatched.
The attempt cap counts only `## ai-implement run` reports posted after this comment.
```

### `check-attempt-cap.sh`

- Find the index of the **last** comment whose body starts with
  `## enrichment revised` (none → -1).
- Real attempts = real run reports **after** that index. Non-starts are counted
  over **all** comments, as today.
- Ordering is array position. GitHub's `gh issue view --json comments` is
  chronological; the AzDO path already assumes ascending order
  (`scripts/implement-azdo.sh:715` appends new reports with `. + [...]`).
- Outputs are unchanged (`attempt`, `max-attempts`, `non-starts`,
  `max-non-starts`, `proceed`).
- The attempt-cap park comment is rewritten to name the mechanism:
  `/parked unpark N` → `/enrich N` (posts the marker) → `/gh:implement N`, and the
  manual alternative — post a comment whose first line is `## enrichment revised`
  after rewriting the body by hand. It states that redispatching without either is
  parked again.

### `scripts/lib/enrichment-revised.sh` (new)

`enrichment_revised_post <issue>` — reads the issue's comments with `gh`, and
posts the marker **only if** at least one `## ai-implement run` comment exists
after the most recent marker (so a first-time enrich adds no noise and a repeated
enrich does not stack markers). Prints `posted` or `skipped: <reason>`; exit 0 on
both, 1 when the read or the post fails. Installed to `~/.claude/scripts/lib`
by `setup/link-commands.sh` like every other lib.

### Command wiring

- `commands/enrich.md` GitHub Step 6: after the body write succeeds and before
  the label clearing, call `enrichment_revised_post`. A failure does not abort —
  the body is already rewritten — but Step 7 reports it with the manual fallback.
- `commands/enrich-phased.md` Phase `issue`: the same call after its body write.
- `/enrich-batch` fans out `/enrich --headless`, so it is covered.

### Cheat sheet

`docs/COMMAND-CHEATSHEET.md`: the `parked` after N runs row's interim procedure
("raise `max-attempts` by one…") is replaced by the real sequence, and the
time-bound callout drops #321 the way it already records #319's removal.

## Constraints

- Bash conventions of the CI stack; no workflow-file edits (the cap is invoked by
  the existing step at `.github/workflows/agent-implement.yml:725`).
- Fixtures in `tests/run-script-tests.sh` for: marker before N reports, marker after
  N reports, no marker, non-starts across a marker.

## Left to the builder

Exact jq shape, test helper names, the wording of `skipped:` reasons.
