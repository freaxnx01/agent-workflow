# #305: gap analysis against loop and graph engineering patterns

Status: ready. Written 2026-12-18 as a blocked findings file, rewritten 2026-12-23 after both sources were posted on the issue.

## Question

#305 asks how agent-workflow compares with the loop and graph patterns in two sources, and what it would need to add to reach that level:

- Blog: <https://claude.com/blog/getting-started-with-loops>
- Video (German): <https://www.youtube.com/watch?v=bKt-GZicIlM>

Neither is readable from a headless session. The summaries in the two issue comments of 2026-12-23 are the working copy: the blog by section, the video by timestamp.

## Deliverable

1. `docs/ai-notes/2026-12-23-loop-graph-gap-analysis.md`, in the shape of `docs/ai-notes/2026-08-19-coding-agent-to-software-factory.md`: core framing, already covered, gaps, do not adopt.
2. One entry in `docs/ideas.md` per gap that is worth pursuing and has no issue yet.

Each gap names its pipeline stage, a rough size (S/M/L), the source passage, the repo evidence, and the issue that tracks it, if any.

Non-goals: building anything, filing issues, changing files outside `docs/`.

## Corrections to the 2026-12-18 findings

The first version offered two hypotheses. Both are wrong:

- "No loop inside the implement run; review findings are not fed back." `scripts/self-fix-loop.sh` runs fix and re-review cycles. It is opt-in: `self-fix` defaults to `false`, with a cap of 2 (`.github/workflows/agent-implement.yml:283-300`).
- "No graph of dependent issues." ADR-003 defines `Blocked by:` edges, and `.github/workflows/chain-dispatch.yml` walks them for issues labelled `ai-chain`.

## Findings

The pipeline is already a graph in the video's sense: stages with separate contexts, joined by artifacts. What is missing is mostly on the **checking** side.

| Gap | Stage | Size | Tracked |
| --- | --- | --- | --- |
| G1 Review does not see the acceptance criteria | review | M | #260 |
| G2 No check the implementer has not seen | enrich, review | L | no |
| G3 Red-before-green is asked for, not checked, and autopilot dispatches do not ask | dispatch, review | M | no |
| G4 Spec and plan files are not write-protected | merge | S | no |
| G5 No recurring audit of specs against code | feedback | L | no |
| G6 `needs-human` does not notify anyone | feedback | S | no |
| G7 The plan has no independent reviewer | enrich | M | no |
| G8 A cut-off run is not continued, oversized plans are not split headlessly | implement | L | #619 |
| G9 Plan freshness is not checked at dispatch | dispatch | M | #162, #274 |

G2 to G6 become `docs/ideas.md` entries. G7 stays in the note: `needs-human` escalation and the PR review already bound a bad plan, so it waits for evidence. The tracked ones are linked, not duplicated.

Order: G1 first, because G2 and a goal-based self-fix loop both need a reviewer that knows the criteria. The video says the same for a single app (19:00): independent review and goal-driven builds matter, a full graph less so.

## Approaches

- **Chosen: the plan carries the finished note text.** The analysis is the work, and it was done here against the code and the sources.
- Rejected: the plan tells the implementer to do the comparison. That repeats the research without web access and leaves the main task undefined.
- Rejected: one issue per gap. The repo files outside-source findings as a note plus ideas; a human promotes them.

## Assumptions

- **A1** [high] The issue comments are the authority for what the sources say. The operator posted them for this purpose.
- **A2** [high] Note plus ideas entries, not issues. Precedent: the 2026-08-19 note and the ideas entry `2026-08-19-gate-results-as-evidence`.
- **A3** [med] One ideas entry per untracked gap. Rejected: a single grouped entry like the 2026-08-19 one. Five unrelated ideas are easier to promote or drop one at a time.
- **A4** [med] Sizes and order are judgement, not measurement.
- **A5** [med] G7 is left out of the ideas file.

## Consequences

- Line references in the note are a snapshot of `main` at 56390e3 and will drift.
- G3 records that autopilot dispatches skip the implementation contract. That is a finding about live behaviour, and nothing in #305 fixes it.
