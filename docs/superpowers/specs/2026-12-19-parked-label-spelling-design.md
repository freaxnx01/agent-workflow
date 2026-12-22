# Design: parked/roadmap filters accept an emoji-prefixed label (`🧊 parked`)

**Issue:** [#579](https://github.com/freaxnx01/agent-workflow/issues/579)
**Date:** 2026-12-19
**Status:** approved under `/enrich --quick --headless` — no human gate; the
decisions are recorded as assumptions in the issue body.

---

## Problem

`/issues`, `/queue`, `/triage`, `/milestone triage` and `/parked` recognise a
parked issue by an **exact** label match on `parked`. `freaxnx01/bridge` spells
the label `🧊 parked`, and its dispatcher hard-codes that spelling
(`internal/dispatch/eligible.go`: `LabelParked = "🧊 parked"`), so the label
cannot be renamed there. Result: bridge#197 and bridge#87 were listed as current
work on 2026-10-26.

`roadmap` has the same exact-match shape in the same commands and in `/roadmap`.

## The matcher

One rule, used verbatim at every GitHub/Forgejo site: a label **is** `parked`
when its name is `parked`, optionally preceded by one prefix token made of
non-space characters that are not ASCII letters or digits, then optional
whitespace. Same for `roadmap`.

| Language | Literal |
|---|---|
| jq (inside a single-quoted `--jq`) | `test("^([^\\sA-Za-z0-9]+\\s*)?parked$")` |
| Python | `re.fullmatch(r"(?:[^\sA-Za-z0-9]+\s*)?parked", name)` |

Probed on 2026-12-19 with jq 1.7 and Python 3:

| Label | Match |
|---|---|
| `parked`, `🧊 parked`, `🧊parked` | yes |
| `roadmap`, `🗺️ roadmap` (with VS16) | yes (roadmap form) |
| `unparked`, `parked-later`, `not parked`, `x-parked`, `Parked`, ` parked` | no |

The issue's example `^(\S+\s+)?parked$` was rejected: `\S+` accepts letters, so
`not parked` would count as parked. A `^\W*parked$` form was rejected too: jq's
`\w` treats the emoji variation selector (U+FE0F) as a word character, so
`🗺️ roadmap` fails.

**The prefix is any non-alphanumeric run, by design.** Emoji are not enumerable
across forges, so the prefix token is defined by what it is *not* — which also
admits plain punctuation: `-parked`, `!parked` and `¬parked` all count as
parked. That is accepted, not an oversight. The cost of a false positive here is
one issue in the parked bucket instead of the backlog; the cost of enumerating
emoji is a matcher that silently misses the next repo's spelling. No repo is
known to use a punctuation-prefixed negation label, and `x-parked` (a letter
first) still correctly does not match. `tests/run-parked-label-spelling-tests.sh`
pins the boundary with `-parked`, `!parked` and `¬parked` fixtures.

## Read paths (filters)

| File | GitHub (jq) | Forgejo (Python) |
|---|---|---|
| `commands/issues.md` | exclude parked + roadmap | exclude parked + roadmap |
| `commands/queue.md` | exclude parked + roadmap | exclude parked + roadmap |
| `commands/triage.md` | exclude parked + roadmap | exclude parked + roadmap |
| `commands/milestone.md` (`triage`) | exclude parked/roadmap in `backlog` | same |
| `commands/parked.md` (`list`) | select parked | select parked |
| `commands/roadmap.md` (`list`) | select roadmap | select roadmap |

## Write paths

No command **adds** a parked or roadmap label: `/parked repark` "keeps labels
as-is" (`commands/parked.md:109`, `:319`) and `/roadmap defer` "keeps labels unchanged"
(`commands/roadmap.md:99`, `:262`); `/parked review` only delegates to `unpark`/`repark`.
So the issue's open question ("should repark write the repo's spelling?") has no
write to change.

The writes that do break are the **removals**: `/parked unpark` removes the
literal `parked` (`parked.md:73`, `:282`) and `/roadmap promote` the literal
`roadmap` (`roadmap.md:77`, `:236`). On a repo whose label is `🧊 parked`, the
literal does not exist and the removal fails. Fix: read the issue's labels,
remove **every** label name the matcher accepts (zero, one, or both spellings),
then read back as today. No matching label → no edit call, the read-back still
runs and reports.

## Out of scope (captured, not acted on)

- **Azure DevOps sections** — unchanged. ADO cannot store an emoji tag
  (`commands/parked.md:440`, ADR-016), and `CONTAINS 'parked'` already matches
  whole tags.
- **Pipeline scripts** with the same exact match:
  `scripts/lib/autopilot-candidates.sh:40-44`, `scripts/lib/ai-funnel.sh:192`,
  `scripts/autopilot.sh:403` (`issue_label_state … 'parked'`). Of these,
  `autopilot-candidates.sh` matters most: a `🧊 parked` issue that also carries
  `needs-enrichment` is an autopilot candidate. `scripts/issue-intake.sh:53`
  already lists both spellings. Tracked as #1014.
- **Prose-only gates** read by an agent, not by code: `commands/gh/implement.md`,
  `commands/gh/assign.md`, `commands/route.md`, `commands/enrich.md`.
- Case-insensitive matching (`Parked`) — no repo is known to use it.

## Testing

A new Layer-1 test, `tests/run-parked-label-spelling-tests.sh`, modelled on
`tests/run-backlog-milestone-tests.sh`: it extracts the commands' own ```bash
fences, runs them against fixtures with `gh`/`tea` stubs that apply the
command's `--jq` through the real jq, and asserts which issue numbers survive.
Fixture labels: none, `parked`, `🧊 parked`, `unparked`, `parked-later`,
`roadmap`, `🗺️ roadmap`, `not parked`, `-parked`, `!parked`, `¬parked`. Write paths assert the exact
`--remove-label` / `--remove-labels` argument logged by the stub, which logs one
bracket per argument (`gh [issue] [edit] [42] [--remove-label] [🧊 parked]`) so
that a word-split emoji label is distinguishable from a correctly quoted one.
`tests/run-all.sh` discovers it by `find`, so no registration is needed.

## Acceptance criteria

- [ ] `/issues`, `/queue`, `/triage`, `/milestone triage` exclude issues labelled
      `parked` or `🧊 parked` (and `roadmap` / `🗺️ roadmap`), on GitHub and Forgejo.
- [ ] `/parked list` lists issues labelled `parked` or `🧊 parked`; `/roadmap list`
      lists `roadmap` or `🗺️ roadmap`; on GitHub and Forgejo.
- [ ] `/parked unpark` removes the spelling the issue actually carries
      (`🧊 parked` or `parked`), on GitHub and Forgejo; `/roadmap promote` likewise
      for roadmap.
- [ ] `unparked`, `parked-later` and `not parked` are not treated as parked in any
      of the above; `-parked`, `!parked` and `¬parked` are (any non-alphanumeric prefix is accepted by design).
- [ ] Azure DevOps sections are unchanged.
- [ ] `tests/run-parked-label-spelling-tests.sh` passes, `tests/run-backlog-milestone-tests.sh`
      still passes, and `just lint` is clean.
