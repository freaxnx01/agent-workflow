# Loop and graph engineering: gap analysis

Sources, both summarised in the comments of 2026-12-23 on #305:

- **Blog:** "Getting started with loops", <https://claude.com/blog/getting-started-with-loops>
- **Video:** "Loop & Graph Engineering" (German), <https://www.youtube.com/watch?v=bKt-GZicIlM>, cited by timestamp

Compared with `main` at `56390e3`. Line references are a snapshot of that commit.

**Result:** agent-workflow already is a graph of loops with separate contexts and artifact handoffs. It is behind on checking: the reviewer does not know the acceptance criteria, the implementer has seen every check, and test-first is requested but not verified. Close those before adding more orchestration.

## Core framing

- A loop is "agents repeating cycles of work until a stop condition is met" (blog, Definition). It needs a start criterion, a task, and a success criterion that is answerable with yes or no (video 0:53).
- Four types: turn-based, goal-based, time-based, proactive. Each hands off one thing more: the check, the stop condition, the trigger, the prompt (blog, table).
- A clean success criterion is not enough. Agents take the shortest path to it, so the checker must not be the implementer (video 12:00).
- One loop over a whole feature fills one context window and degrades. A graph splits it into nodes with fresh contexts, and only artifacts travel along the edges (video 13:13, 15:00).

## Already covered here

#305 calls the pipeline "largely one-shot per issue". That is true of the default configuration only.

| Pattern | Implemented as | On by default |
| --- | --- | --- |
| Time-based loop polling a queue (video 16:10, items 1 and 2) | hourly enrich lane over `needs-enrichment` issues: `scripts/autopilot.sh`, `setup/agent-autopilot.timer` | no, per-repo allowlist |
| Goal-based build and review loop with a cap (video 6:50) | `scripts/self-fix-loop.sh`; the goal is an `approve` verdict | no, `self-fix: false`, cap 2 (`.github/workflows/agent-implement.yml:283-300`) |
| Fresh context per node, artifacts as edges (video 13:13) | enrich, implement, review and fix are separate agent sessions; the issue body, the PR and the review JSON travel between them | yes |
| Reviewer separate from implementer; finds but does not fix (video 12:00) | `scripts/review-pr.sh` reviews, `scripts/self-fix-pr.sh` fixes | review is opt-in per repo or issue |
| An agent never declares itself done (video 12:00) | ADR-020: agents produce evidence, a fresh gate job decides | yes |
| No deleting or skipping tests to go green (video 12:00) | automatic-block patterns in `scripts/lib/review-prompt.md` | with review |
| Edges between jobs | ADR-003: `Blocked by:` markers and `.github/workflows/chain-dispatch.yml` | no, `ai-chain` label, depth cap 5 |
| Retry with a stop condition | `scripts/lib/retry-policy.sh`, `scripts/check-attempt-cap.sh` (2 attempts, then parked) | yes |
| Shared state per job (video 16:10, item 9) | labels plus the run and review markers, ADR-021 and ADR-022 | yes |
| Scripts for deterministic work, model matched to the job (blog, Cost) | `scripts/classify-*.sh`, the gate scripts | yes |

## Gaps

Sizes are rough: **S** is one small PR, **M** one normal issue, **L** needs its own design or several issues.

### G1. The reviewer does not see the acceptance criteria

- **Stage:** review. **Size:** M. **Tracked:** #260.
- **Source:** the reviewer gets the spec and the result (video 4:49), and the criteria are the goal condition (6:50).
- **Today:** the prompt in `scripts/lib/review-prompt.md` receives the repo, the PR number, the head SHA and the diff. `approve` means "correct, safe, and tested", not "does what the issue asked". `scripts/check-plan-coverage.sh` checks that planned files changed, not that criteria are met.
- **Missing:** the criteria in the review prompt, and a met / not met answer for each. The self-fix loop would then be goal-based in the source's sense, and turning it on by default becomes worth discussing.

### G2. The implementer has seen every check

- **Stage:** enrich and review. **Size:** L. **Tracked:** no. **Depends on:** G1.
- **Source:** the reviewer gets test scenarios written before implementation that the implementing agent has never seen (video 16:10, item 6).
- **Today:** `/enrich` inlines the whole plan, test code included, in the issue body, and `scripts/build-agent-prompt.sh` hands that body to the implementer.
- **Missing:** a few scenarios written at enrich time and shown only to the reviewer. The hard part is storage: the implementer can read the issue and the repo, so neither can hold them.

### G3. Red-before-green is requested but not checked

- **Stage:** dispatch and review. **Size:** M. **Tracked:** no.
- **Source:** every new test must be shown to fail once before it may pass (video 4:49).
- **Today:** the code variant in `commands/gh/implementation-contract.md` demands failing output in the PR description. Nothing reads it: the reviewer sees only the diff. The contract is also a comment posted by `/gh:implement` and `/gh:assign`. `scripts/autopilot.sh` posts only its dispatch marker, so an autopilot dispatch never carries the contract, including its push-after-every-task rule. The plan's own test steps are then the only prompt to work test-first.
- **Missing:** (a) the contract on every dispatch path, which is **S** on its own; (b) a deterministic check that the new tests fail against the base commit.

### G4. Specs and plans are not write-protected

- **Stage:** merge. **Size:** S. **Tracked:** no.
- **Source:** the spec is write-protected during build and test-writing (video 8:27, 12:00).
- **Today:** the path gate in `scripts/check-merge-envelope.sh` covers `.github/`, secret patterns and the consumer's own blocklist. An implement PR may rewrite the committed spec or plan it is measured against.
- **Missing:** a rule that holds such a PR for a human. Changing the envelope needs an ADR, since ADR-002 fixes its checks. A `.claude-auto-merge-blocklist` entry per consumer works today without one, but it also holds docs PRs that are meant to change a spec.

### G5. No recurring audit of specs against code

- **Stage:** feedback. **Size:** L. **Tracked:** no.
- **Source:** a scheduled `/audit` checks that code has a spec and that each criterion has a test result. It reports code without a spec and does not touch it (video 8:27).
- **Today:** the scheduled jobs watch budget and docs (`pipeline-health.yml`, `knowledge-bundle.yml`). Nothing compares merged code with its spec afterwards.
- **Missing:** a report-only audit, piloted on one repo. The source's second variant, which fixes what it finds, only makes sense once the reports have proved accurate.

### G6. `needs-human` does not notify anyone

- **Stage:** feedback. **Size:** S. **Tracked:** no.
- **Source:** when stuck, the factory must stop the run and notify you (video 16:10, item 8).
- **Today:** stopping works. Notifying does not: `scripts/autopilot.sh` sets the label and writes a log line. `scripts/notify-ntfy.sh` exists but serves only the pause and budget alarms (`docs/ALARMS.md`) and the model-not-found push of #518 (`.github/workflows/agent-implement.yml:1914`).
- **Missing:** one push per run that lists the issues escalated in it.

### G7. The plan has no independent reviewer

- **Stage:** enrich. **Size:** M. **Tracked:** no.
- **Source:** architecture and task plan are verified by an independent agent before implementation starts (video 16:10, item 4).
- **Today:** in quick and headless mode the session that wrote the spec and plan also reviews them. `[low]` assumptions, one-way doors and `size:l` plans go to a human.
- **Verdict:** wait. Pick it up if failed runs trace back to bad plans.

### G8. A cut-off run is not continued

- **Stage:** implement. **Size:** L. **Tracked:** #619.
- **Source:** the loop runs until the goal is met or the cap is reached (blog, section 2), and the intake step may split a job (video 16:10, item 3).
- **Today:** a run that hits its turn cap leaves a partial draft PR, and picking that up is manual. `/enrich` measures plan size and offers a split interactively; headless it escalates.

### G9. Plan freshness is not checked at dispatch

- **Stage:** dispatch. **Size:** M. **Tracked:** #162, #274.
- **Source:** the next loop gets only the artifact (video 13:13), so a stale artifact misleads it with nothing to correct it.
- **Today:** the plan's line references are trusted by contract, and nothing records which commit they were written against.

## Do not adopt

- **A graph framework (LangGraph) or a state database.** Workflow jobs, `Blocked by:` markers and labels already are the nodes, edges and state, and they can be inspected on the issue.
- **Three parallel solutions with a judge for every bug** (blog, section 4). It multiplies the cost of each fix, and enrichment and implementation share one subscription.
- **Direct deploy without a PR** (video 16:10, item 7). Every change goes through a PR here.
- **An intake agent that rejects jobs** (video 16:10, item 3). Handing the issue over with `needs-human` gives the same protection, and the human who filed it decides.

## Suggested order

1. **G1**, because G2 and a goal-based self-fix loop depend on it.
2. **G3 (a)** and **G6**: small, and they affect every unattended run.
3. **G4**, then **G3 (b)**.
4. **G2** and **G5** as separate designs.

The video reaches the same priority for a single app: independent review and goal-driven builds are the useful parts, a full graph less so (19:00).
