# Size labels written by /enrich (#694) — design

**Issue:** [#694](https://github.com/freaxnx01/agent-workflow/issues/694)
**Status:** approved (headless `/enrich --quick` self-review)
**Date:** 2026-12-07

## Problem

Bridge's dispatch ladder already sorts by size: `sizeRank` in bridge
`internal/dispatch/order.go` reads `size:s` / `size:m` / `size:l`
(case-insensitive; unlabelled ranks as `m`). Nothing in agent-workflow writes those
labels, so that rung is inert, and an oversized issue reaches dispatch with nothing
having said "this is too big for one run".

The size is known the moment `/enrich` has written the implementation plan: the
plan names its tasks and the files each task touches. This design makes `/enrich`
measure the plan, write exactly one size label, and stop an oversized plan before
dispatch — by proposing a split when a human is present, by escalating to
`needs-human` when nobody is.

## Scope

In scope (GitHub path of `/enrich` only):

1. A fence-aware sizing library, `scripts/lib/plan-size.sh`.
2. `scripts/ensure-issue-labels.sh` creates `size:s`, `size:m`, `size:l`.
3. `/enrich` (GitHub section) sizes the plan in a new **Step 5.6** and writes
   exactly one size label in Step 6.
4. `size:l` with a human present: `/enrich` proposes a split into sub-issues linked
   by ADR-003 `Blocked by:` markers.
5. `size:l` under `--headless`: a new escalation trigger — `needs-human` with a
   one-line reason, never a split.
6. Layer-1 tests.

Out of scope:

- The post-implement diff-size backstop (`max-diff-lines`, `implement_gate`, new
  run-report class, envelope note, golden run reports) — moved to #781.
- Forgejo and Azure DevOps size labels/tags.
- Feeding the size into `classify-turns.sh` (open point of #578).
- Automatic splitting in the headless lane.
- `docs/generated/` (bridge's knowledge bundle lists size labels as "Manual
  (operator)"; that row is regenerated from bridge, not edited here).

## Relation to #578

#578 ("define issue size labels size:S/M/L/XL centrally") proposed a `sizing`
category in `ensure-issue-labels.sh` and "/enrich sets the size". #694
**supersedes those two points** and picks a different vocabulary:

- Three lowercase labels `size:s|m|l`, because bridge's `sizeRank` is the only
  consumer and knows exactly those three. A `size:xl` label would hit its default
  branch and rank as `m` — ahead of `size:l`, the wrong way round.
- #578's `size:XL` ("split before dispatching") is folded into `size:l`, which in
  this design is exactly the "split before dispatch" size.

#578 stays open for what #694 does not cover: the glossary definition, whether
size should feed the turn budget, and tidying the hand-made `size:S/M/L/XL`
labels in the one repo that has them. #694 does **not** depend on #578 and carries
no `Blocked by: #578` marker.

## Design

### 1. `scripts/lib/plan-size.sh`

Sourced library, installed to `~/.claude/scripts/lib/` by `setup/link-commands.sh`
like every other `scripts/lib/*.sh`. It sources its sibling
`plan-workflows.sh` for the shared `_FENCE_AWK` prelude, so fenced example blocks
in a plan are never counted.

Functions (all queries):

| Function | Input | Output |
|---|---|---|
| `plan_task_count` | plan text on stdin | number of `## Task N` / `### Task N` headings outside fences |
| `plan_file_count` | plan text on stdin | number of distinct paths on file-list lines (`Create`, `Modify`, `Edit`, `Delete`, `Rename`, `Test`) outside fences, `:line` suffixes stripped |
| `plan_size_for <tasks> <files>` | two integers | `s`, `m` or `l` |
| `size_label_color <s\|m\|l>` | size | hex colour |
| `size_label_desc <s\|m\|l>` | size | label description |

Thresholds, as named constants at the top of the file:

| Size | Rule |
|---|---|
| `l` | tasks ≥ 8 **or** files ≥ 30 |
| `s` | tasks ≤ 2 **and** files ≤ 5 |
| `m` | everything else |

Measured against the 116 plans in `docs/superpowers/plans/` on 2026-12-07 this
gives s=20, m=84, l=12.

The file-list parsing reuses `plan_workflow_paths`'s line rules (trailing
` — ` commentary cut, backticked tokens read; a line with no backticks is read
whole), extended with `Test:` because test files are written too. Only path-like
tokens count (no whitespace, only `[A-Za-z0-9_./-]`, at least one `.` or `/`), so
a backticked note on a file line, such as `HAS_PLAN=`, is not a file.

The label colours and descriptions live in this library only, the way
`intake-label.sh` holds `needs-enrichment`'s, so `ensure-issue-labels.sh` and
`/enrich` cannot drift:

| Label | Colour | Description |
|---|---|---|
| `size:s` | `C2E0C6` | `Small plan: at most 2 tasks and 5 files (set by /enrich)` |
| `size:m` | `FEF2C0` | `Medium plan: between size:s and size:l (set by /enrich)` |
| `size:l` | `F9D0C4` | `Large plan: 8+ tasks or 30+ files, split before dispatch (set by /enrich)` |

### 2. `ensure-issue-labels.sh`

New `sizing` category in the header comment, and the three labels created from
the library's colour/description functions.

### 3. `/enrich` Step 5.6 — Size the plan

Runs after Step 5.5, against the committed plan file. One bash fence, no forge
calls: it sources `plan-size.sh`, computes tasks, files and size, and writes one
line `size=<s|m|l> tasks=<n> files=<n>` to `plan-size.txt` (and stdout). The
heuristic and thresholds are documented in the step's prose.

Then, by size and mode:

- `s` / `m` → nothing more; Step 6 writes the label.
- `l`, `--headless` → see §5.
- `l`, otherwise (interactive and `--quick`) → split proposal, §4.

### 4. Split proposal (size `l`, a human present)

`/enrich` asks one `AskUserQuestion`: **Split into sub-issues (Recommended)** or
**Keep as one issue**. The question shows the proposed parts: consecutive task
ranges of the plan, each part small enough to size `m` or below, cut at natural
seams (a part never ends mid-way through a task's TDD pair).

- **Split** → for each part, `gh issue create` with label `needs-enrichment`, a
  title `<parent title> — part <k>/<n>: <slice summary>`, and a body naming the
  parent issue, the parent spec and plan paths, and the task range it covers. Part
  k>1 carries an ADR-003 `Blocked by: #<number of part k-1>` line when it depends
  on the earlier part. The parent's Step 6 body then carries a `## Split into`
  list of the part issues in place of the inlined plan, keeps `size:l`, and has its
  readiness labels cleared as usual (it is a tracking issue now, not a dispatch
  target). Step 7 lists the part URLs and says to run `/enrich` on each.
- **Keep as one issue** → Step 6 runs unchanged with `size:l`.

### 5. Headless `size:l`

`size:l` joins the trigger list in `## Headless mode` (one-way door, ⛔ Blocked,
`[low]`). The Accept-low policy says explicitly that `--accept-low` does not loosen
it. The run still completes Step 6 in full — body with the inlined plan, `size:l`
label, readiness labels cleared — so the human arrives at a complete plan and
decides between splitting and dispatching as is. Then it posts one comment

`⚠️ size:l (<tasks> tasks, <files> files): split into sub-issues or dispatch by hand — headless /enrich does not split on its own.`

and the lock release is the headless escalation edit
(`--add-label needs-human --remove-label enrichment-ongoing`, one call, with the
read-back). `scripts/autopilot.sh:349-362` already refuses to dispatch while
`needs-human` is set, so no driver change is needed.

### 6. Step 6 label write

Before the readiness-label removal:

```bash
source "$HOME/.claude/scripts/lib/plan-size.sh"
size=$(sed -n 's/^size=\([sml]\) .*/\1/p' plan-size.txt)
for s in s m l; do
  gh label create "size:$s" --color "$(size_label_color "$s")" \
    --description "$(size_label_desc "$s")" 2>/dev/null || true
done
others=$(for s in s m l; do [[ $s == "$size" ]] || printf 'size:%s,' "$s"; done)
gh issue edit $ISSUE --add-label "size:$size" --remove-label "${others%,}"
```

Labels are created first (a missing label fails the whole edit, #455/#458), and
the two other size labels are removed in the same call, so a re-enriched issue
ends with exactly one size label (bridge's `sizeRank` takes the first match).

## Acceptance criteria

- [ ] `scripts/lib/plan-size.sh` counts plan tasks and plan files outside fenced
  blocks and maps them to `s`/`m`/`l` with the thresholds above.
- [ ] `ensure-issue-labels.sh` creates `size:s`, `size:m`, `size:l` with the
  library's colours and descriptions.
- [ ] `/enrich` (GitHub) Step 5.6 documents the heuristic and thresholds and
  writes `plan-size.txt`; Step 6 writes exactly one size label and removes the
  other two.
- [ ] For `size:l`, interactive and `--quick` `/enrich` propose a split into
  sub-issues linked with ADR-003 `Blocked by:` markers.
- [ ] For `size:l`, `/enrich --headless` writes the full body and the label, posts
  the one-line reason, and escalates with `needs-human`; `--accept-low` does not
  change that.
- [ ] Layer-1 tests: size per fixture plan (s, m, l by tasks, l by files, fenced
  headings and file lines ignored); the Step 5.6 and Step 6 fences executed
  against a `gh` stub; the headless section lists the `size:l` trigger.

## Assumptions

- **A1** [confirmed] Scope. Answer: "#694 = only the enrich side: /enrich writes
  size:s/m/l, ensure-issue-labels.sh creates them, interactive /enrich proposes a
  split for size:l, headless /enrich labels needs-human for size:l. The
  post-implement backstop (max-diff-lines in implement_gate, new run-report
  class) moved to the new issue #781."
- **A2** [high] Labels are lowercase `size:s|m|l`. Rejected: #578's
  `size:S/M/L/XL`. Bridge `order.go` `sizeRank` matches exactly `size:s`,
  `size:m`, `size:l` after `strings.ToLower`, and ranks anything else as `m`.
- **A3** [med] #694 supersedes #578's "sizing category in ensure-issue-labels.sh"
  and "/enrich sets the size" points; #578 stays open for the glossary, the
  turn-budget question and the existing hand-made labels. Rejected: making #694
  wait for #578 (a `Blocked by: #578` marker would park #694 under ADR-003 for an
  issue that may never close).
- **A4** [med] Thresholds: `l` = ≥ 8 tasks or ≥ 30 files; `s` = ≤ 2 tasks and
  ≤ 5 files. Rejected: aligning `l` with `classify-turns.sh`'s top tier (≥ 6
  tasks, `scripts/classify-turns.sh:130`), which marks 22 of 116 historical plans
  `l` against 12 here; most 6- and 7-task plans in `docs/superpowers/plans/`
  shipped in one run. #781's diff-size data is the calibration source.
- **A5** [med] Size is measured from the plan file (task headings + file-list
  paths), not from the issue body. The plan is the artifact Step 4 just
  committed; the body may be elided to fit the 65,536-character cap.
- **A6** [med] `Test:` lines count as files. Rejected: counting only
  `Create/Modify/Edit/Delete/Rename` as `plan_workflow_paths` does
  (`scripts/lib/plan-workflows.sh:54-56`); test files are written by the run too,
  and a TDD plan's diff includes them.
- **A7** [med] `--quick` without `--headless` still asks the split question. A
  human is present, the AC says "interactive", and creating issues is outside
  what quick mode decides alone.
- **A8** [med] Headless `size:l` completes Step 6 in full (plan inlined, readiness
  labels cleared) before escalating. Rejected: stopping before Step 6 like a
  one-way door; the plan is valid, and the human's decision is only "split or
  dispatch as is", which a complete body makes cheaper.
- **A9** [high] Colours and descriptions live once, in `plan-size.sh`, sourced by
  both writers. Precedent: `scripts/lib/intake-label.sh` for `needs-enrichment`.
- **A10** [high] GitHub path only. The AC names "GitHub; ADO as a follow-up";
  the headless mode is GitHub-only (`commands/enrich.md:58-60`).

## Consequences

- About 10 % of lane enrichments (12 of 116 historical plans) would now stop at
  `needs-human` instead of dispatching unattended.
- Bridge's size rung becomes live for every enriched issue: `size:s` issues now
  sort ahead of unlabelled and `size:m` ones within the same type rung.
- In a repo that already has hand-made `size:S`/`size:M`/`size:L` labels, GitHub
  treats label names case-insensitively: `gh label create size:s` reports the
  existing label as present, and the hand-made colour/description stay.
- A re-enrichment that changes the plan also changes the size label.
