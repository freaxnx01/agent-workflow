# Enrich lock: tidy two review nits (#236) — design

Status: approved in headless quick mode (`/enrich 236 --quick --headless`).

## Intent

The review of #233 (the `/enrich` concurrency lock) left two cosmetic nits.
Neither is a functional bug. Both are wording problems in the prompt files that
could mislead a future editor:

1. `commands/enrich.md`, GitHub Step 2.5: `gh issue edit $ISSUE --add-label
   enrichment-ongoing` (now `commands/enrich.md:301`) has no `2>/dev/null || true`
   guard. The Step 6 readiness-label removals do have one. The difference is
   deliberate: a failed acquisition must stop the run rather than go on as if the
   lock were held. But the file never says so, so someone could "fix" it by
   adding the guard.
2. The tie-break for a same-second race is worded differently per forge:
   - "the one listed first wins" on GitHub: `commands/enrich.md:315` and
     `commands/enrich-phased.md:144`
   - "lowest comment `id` wins" on Forgejo: `commands/enrich.md:913` and
     `commands/enrich-phased.md:426`

   The rule is the same in all four places (the comment created first wins),
   so the wording should be the same too.

## Goals

- Add a short note right after the Step 2.5 add-label block in
  `commands/enrich.md` saying that the missing guard is deliberate (fail closed).
- Use the same tie-break phrase in all four places, with a short hint per forge
  on how to tell which comment came first.
- Add a Layer-1 doc test so the two fixes stay in place.

## Non-goals

- No behaviour change. The commands still run the same calls in the same order.
- No edits to the Azure DevOps section. It has no race re-check and therefore
  no tie-break.
- No changes to the installed copies under `~/.claude/commands/`. Those are
  refreshed by `/update-commands`.

## Approaches

- **Document the missing guard (chosen).** The run should fail closed. The
  release path already explains its own missing guard
  (`commands/enrich.md:338-341`), and `commands/enrich-phased.md` already
  explains its add-label call ("Verify this succeeded before continuing",
  directly after its line 126).
- **Add the guard (rejected).** The run would fail open: it would brainstorm
  without holding the lock, which is the overlap #233 exists to prevent.
- **Tie-break: pick one forge's wording (rejected).** "listed first" says
  nothing about the Forgejo raw API output, and "comment `id`" does not show
  up in `gh issue view --comments`. One neutral phrase plus a forge hint is
  correct on both forges.

## Design

**Note after `commands/enrich.md:301`.** It follows the wording of the
`enrich-phased.md` paragraph:

> No `2>/dev/null || true` here, unlike the readiness-label removals in Step 6
> — deliberately. If this call fails the run does not hold the lock, even
> though the timestamp comment says it does, so continuing would brainstorm
> unlocked. Stop without brainstorming, and tell the user the lock could not
> be acquired.

**Unified tie-break phrase.** All four sites read
`same second → the earlier-created comment wins`, followed by a forge hint:

- GitHub sites: `(the one listed first in `gh issue view --comments`)`
- Forgejo sites: `(the lower comment `id`)`

**Doc test** `tests/run-enrich-lock-doc-tests.sh`. `tests/run-all.sh` picks it
up automatically. It asserts that:

- neither file still contains `listed first wins` or ``lowest comment `id` wins``;
- each file contains `the earlier-created comment wins` exactly twice;
- in `commands/enrich.md`, the text between the Step 2.5 add-label line and
  `**Then re-check for a competitor.**` mentions `2>/dev/null || true` and
  "lock".

## Left to the builder

- The exact line breaks of the reflowed prose. Keep lines at about 85 columns
  or less, matching the surrounding text.
