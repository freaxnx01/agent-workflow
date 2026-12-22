# classify-task: plan-aware model triage, escalation keeps ESCALATE_MODEL (#516)

Status: approved (quick-mode `/enrich`, headless). Issue: #516.

## Intent

`scripts/classify-task.sh` picks the model for an implement run. Its keyword
heuristic greps the **whole issue body**, and `/enrich` inlines the full plan
into that body, so the grep mostly reads code and test names. Two incidents:

- **game-rhyflitzer #167** (2026-10-11): an 8-task plan resolved to
  `claude-haiku-4-5` via `trivial-edit keywords`. Haiku did tasks 1–3 and the run
  reported `success`.
- **game-rhyflitzer #169 / #170** (2026-10-13): a retry escalated the agent to
  `claude`, `classify-task.sh` substituted `ESCALATE_MODEL`, and then the
  heuristic matched `migrat[ei]` in the plan and chose `claude-opus-5`. That cost
  $9.03 and $5.67 on Opus, where the repo had configured GLM with a Sonnet
  fallback.

Success means:

- A multi-task plan never lands on Haiku through keywords.
- An escalated run runs on the model the operator configured for escalation.
- The heuristic judges the human's description, not the plan's code.

## Goals

1. **Escalation keeps `ESCALATE_MODEL`.** When the agent was chosen by retry
   escalation or by the credential guard, and no `model:*` label is set, the
   model is `ESCALATE_MODEL` and the body heuristic does not run.
2. **Plan size dominates keywords.** With more than `PLAN_SIZE_S_MAX_TASKS` (2)
   plan tasks, the trivial-edit branch cannot pick Haiku. The run falls to
   `DEFAULT_MODEL`.
3. **The keyword grep ignores the plan.** It reads the title plus the body up to
   the first `## Implementation Plan` heading outside a fence.
4. **The keyword grep is SIGPIPE-safe.** Use here-strings rather than
   `printf | grep -q`; the reason is documented at `classify-turns.sh:110-117`.
5. **AC2 has a regression test.** An unfinished #167-shaped plan grades
   `partial` and names the missing tasks. On `main` this is already fixed by #473
   (see A1).

## Non-goals and anti-goals

- **No new `workflow_call` input**, and no edit to
  `.github/workflows/agent-implement.yml`. This repo's `agent.yml` does not opt
  into `app-token-workflows-write`, so the pipeline could not push a workflow
  edit (#646).
- **No change to the model of an explicit `model:*` label.** A label still wins
  over everything, and the attempt>1 cost guard stays last.
- **No change to an explicit `agent:claude` label.** It is not an escalation, so
  the heuristic still runs for it (`docs/FACTORY-MAP.md:165`).
- **No new outcome logic.** The run report already grades plan coverage.

## Design

The precedence in `classify-task.sh` becomes:

1. `model:*` label (unchanged).
2. **New:** if `AGENT_ESCALATED == true`, choose `ESCALATE_MODEL` with the reason
   `agent escalated: escalate model, heuristic skipped`.
3. Heuristic:
   - On a non-claude agent: `DEFAULT_MODEL` (unchanged).
   - Otherwise, the opus keywords are checked against the **pre-plan text**.
   - Then the haiku keywords, against the pre-plan text **and only when the plan
     task count is ≤ 2**.
   - Otherwise `DEFAULT_MODEL`. When the haiku branch is skipped for plan size, the
     reason names it: `heuristic: default (N plan tasks, trivial-edit keywords ignored)`.
4. Cost guard on attempt > 1 (unchanged).

**The escalation signal.** `classify-agent.sh` already knows which stage chose
the agent. It writes `AGENT_ESCALATED=true|false` to `$GITHUB_ENV` when that
variable is set, alongside its existing `$GITHUB_OUTPUT` lines:

- `true` for the retry-escalation stage and for the credential guard.
- `false` otherwise.

`classify-task.sh` runs later in the same job (`agent-implement.yml:726` and
`:781`), so it sees the value without any YAML change. The precedent for this is
`export-issue-context.sh:54`. When the variable is unset, `classify-task.sh`
treats it as `false`.

**Pre-plan text.** A new query, `body_before_plan`, goes in
`scripts/lib/plan-workflows.sh` next to `plan_section` and uses the same
`_FENCE_AWK` prelude. It prints lines until the first non-fenced line matching
`^## implementation plan` (case-insensitive), the same heading contract as
`plan_section`.

It cuts through to the end of the body rather than stopping at the next `##`,
because an inlined plan carries its own `##` headings (the same reasoning as
`enrich_body_strip_markdown`). Without a plan heading it prints the whole body.

**Task count.** Use `plan_task_count` from `scripts/lib/plan-size.sh`, which is
fence-aware. Count only when the body has an Implementation Plan heading, and
compare against `PLAN_SIZE_S_MAX_TASKS`.

`plan-size.sh` sources `plan-workflows.sh`, so sourcing `plan-size.sh` brings in
both. Neither library sets shell options. `blocked-models.sh` is already sourced
the same way.

**Tests.**

- **`tests/run-script-tests.sh`, classify-task section:**
  - The #167 body shape: a description containing `rename`, then an 8-task plan.
    It does not select Haiku.
  - The #170 shape: `AGENT_ESCALATED=true`, `DEFAULT_MODEL=z-ai/glm-5.2`, and
    `Store._migrate()` in the plan. It selects `claude-sonnet-5`.
  - A `model:opus` label combined with `AGENT_ESCALATED=true` still selects Opus.
  - `refactor` appearing only inside the plan does not escalate to Opus, while
    `refactor` in the description still does.
  - A 2-task plan with a trivial keyword still selects Haiku.
  - A large body (`tests/fixtures/issue-body-large-plan.md`) with a pre-plan
    keyword matches deterministically.
- **`tests/run-script-tests.sh`, classify-agent section:**
  - The `$GITHUB_ENV` line on escalation, on the credential guard, on a label and
    on the default, using a temp file.
- **`tests/run-plan-workflows-tests.sh`:**
  - `body_before_plan` cuts at the heading.
  - It ignores a fenced heading.
  - It passes a planless body through unchanged.
- **`tests/run-plan-coverage-tests.sh`:**
  - The #167 shape grades 8 planned and 3 landed as `partial`, with the missing
    tasks `4,5,6,7,8`.

**Unset lists.** `tests/run-script-tests.sh` adds `GITHUB_ENV` and
`AGENT_ESCALATED` to its top-of-file `unset` list. The suite runs inside the
implement job, where the job-wide env would otherwise leak in (#253 and #264
describe the same shape).

## Approaches

- **A, chosen. `$GITHUB_ENV` signal plus pre-plan grep plus task-count floor.**
  Needs no workflow edit, and the dispatch stays pushable by the pipeline.
- **B. Pass `steps.classify_agent.outputs.reason` into the Triage step's
  `env:`.** This is the most explicit option, but it edits a workflow file, and
  the App token cannot push that here (#646). It would have to go through the
  manual-step path.
- **C. Infer escalation inside `classify-task.sh` from "AGENT=claude and
  DEFAULT_MODEL not `claude-*`".** This needs no new signal, but it also matches
  an explicit `agent:claude` label on an opencode-default repo, which must keep
  the heuristic. It also misses escalation on claude-default repos.
- **D. Strip with `enrich_body_strip_markdown`.** It needs `python3`, which
  `docs/RUNNER-REQUIREMENTS.md` does not list. It would also drop the enrich-owned
  AC and Assumptions sections, which this change does not need to drop.

## Left to the builder

- The exact wording of the new reason strings, within the shapes above.
- Updating the header comment of `classify-task.sh` (the stage list) and of
  `classify-agent.sh` (the new `$GITHUB_ENV` output).
