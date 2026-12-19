# Autopilot: test that the per-run cap is global across repos (#513)

## Problem

#373 requires the per-run cap (`max_per_run`) to hold **globally across repos**.
The code does this: `main` in `scripts/autopilot.sh:487` declares one
`remaining` counter before the repo loop (`:489`), passes it as the candidate
limit (`:500`), decrements it per attempt (`:533`) and stops the loop once it
reaches zero (`:491`). But every cap test in `tests/run-autopilot-driver-tests.sh`
uses a one-repo config (`:63`, and `:588`, `:730`, `:796`, `:855` for other
sections), so a refactor that re-initialised `remaining` per repo would still pass
the suite.

## Goal

One Layer-1 test section that fails if the cap is per-repo instead of per-run.

## Design

A new section in `tests/run-autopilot-driver-tests.sh`, placed right after
`--max overrides the config`, running the driver in `--dry-run` against:

- **Config:** `max_per_run=2`, `repo=o/a:ci.yml`, `repo=o/b:ci.yml` — in that order
  (`AUTOPILOT_REPOS` keeps config order, `scripts/lib/autopilot-config.sh:162`).
- **o/a** answers its issue list with a new one-candidate fixture
  `tests/fixtures/autopilot/issues-one.json` (issue `#7`).
- **o/b** answers with the existing `issues-mixed.json`, which has three eligible
  candidates in age order `#41`, `#49`, `#50`.

Expected with a global cap: `o/a#7` uses one slot, `o/b` gets a limit of 1 and
yields only `o/b#41`. A per-repo cap would give `o/a#7`, `o/b#41`, `o/b#49` — three
lines. Three candidates across two repos, with the first repo holding fewer than
the cap, is the smallest setup where "the second repo gets what remains" is
observable: if o/a held two or more, o/b would never be queried at all.

Assertions:

1. exactly two `would:` lines;
2. `o/a#7` present (first repo processed);
3. `o/b#41` present (second repo gets the remaining slot);
4. `o/b#49` absent (the second repo does not get its own fresh cap).

### Mock map

`gh` mock keys match by substring, first hit wins. The two-repo map is derived from
the suite's main map `$TMPDIR_T/gh.map`: drop its `issue list` and `repos/o/r`
lines, keep the rest (the repo-agnostic eligibility keys, in their order), then
append `issue list --repo o/a`, `issue list --repo o/b`, `repos/o/a`, `repos/o/b`.
Deriving rather than copying means an eligibility key added to the main map later
(e.g. by #512's ruleset check) carries over without touching this section. The
`repos/o/<x>` catch-all lines stay last so they never shadow the protection/runs keys
(the ORDER MATTERS note at the top of the suite, #381).

`issue list` argv is `issue list --repo <repo> --state open …`
(`scripts/lib/autopilot-candidates.sh:32`), so `issue list --repo o/a` matches
only that repo.

## Out of scope

No change to `scripts/autopilot.sh`. No change to the existing one-repo cap tests.

## Acceptance criteria

- The new section passes against the current driver.
- The PR description reports the mutation check: which of the new checks failed
  with `local remaining="$AUTOPILOT_MAX_PER_RUN"` moved inside the repo loop
  (change not committed).
- The full suite and `shellcheck -x` stay green.
