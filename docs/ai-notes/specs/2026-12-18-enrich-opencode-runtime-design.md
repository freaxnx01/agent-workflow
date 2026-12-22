# Quick enrichment on GLM via opencode — design (#505)

Status: **escalated to `needs-human`** — headless `/enrich` stopped before planning.
See *Open decisions* below.

## Problem

Enrichment always runs on Claude: the `claude --print` wrapper
(`scripts/lib/agent-cmd-enrich.sh`, subscription) or the Agent SDK wrapper
(`scripts/lib/agent-cmd-enrich-sdk.sh`, API credit, #758). Implementation
already runs on OpenRouter models through `opencode` (`agent: opencode`). On busy
days enrichment is a large share of the Claude usage that hits the 5-hour limit
(#456). #505 asks for a cheap path: `/enrich <N> --quick` on GLM through
`opencode` with `OPENROUTER_API_KEY`, for **simple** issues only, with the same
output contract.

## Recommended shape

A third enrich runtime in the unattended lane, next to `cli` and `sdk`:

1. **`scripts/lib/agent-cmd-enrich-opencode.sh`**: same contract as the other two
   wrappers (`ENRICH_CMD <issue-number>`, run from the managed clone, logs to
   `$AUTOPILOT_LOG_DIR/enrich-<n>.log`). It runs
   `opencode run -m openrouter/<model> --format json` with the enrich prompt,
   the way `agent-implement.yml:1042-1092` runs the implementer. Default model
   `z-ai/glm-5.2` (the `model:glm` id in `scripts/classify-task.sh:184`).
2. **`enrich_runtime=opencode`** accepted by `scripts/lib/autopilot-config.sh:131-138`
   and resolved by `resolve_enrich_cmd` (`scripts/autopilot.sh:140-149`).
3. **A credit-exhaustion exit code** (proposed `77`), mapped in
   `scripts/autopilot.sh:330-345` to `stop_run_on_refusal`, like the SDK's `75`
   and the CLI's `76`. An empty OpenRouter balance is not the issue's fault and
   would hit every following issue too.
4. **A self-contained enrich prompt.** opencode cannot run `/enrich` as is (see A2).
5. **Routing to "simple" issues** (see A3). Everything else stays on `cli`/`sdk`.
6. **Quality tracking.** The wrapper records runtime and model in the lock or
   result comment so plan quality per model can be compared with the implement
   ship rate later (`scripts/lib/ai-stats.sh`).

Output contract unchanged: spec and plan committed to `docs/ai-notes/`, merged
via PR (main is protected), plan inlined under `## Implementation Plan` with
`### Task N` headings and `**Files:**` lines, `needs-enrichment` cleared,
`needs-human` on escalation.

## Approaches considered

- **A — autopilot runtime (recommended).** Reuses the lane's lock, escalation
  and refusal handling. Local only, so the key stays on the operator box.
- **B — a pipeline job like `agent-implement.yml`.** Needs a new workflow, a
  trigger label and checkout and push rights for spec/plan PRs. Larger, and it
  edits workflow files the App token cannot push by default (#469, #646).
- **C — `claude` CLI pointed at OpenRouter via `ANTHROPIC_BASE_URL`.** Would keep
  `/enrich` and the superpowers skills intact. Not covered by any repo precedent;
  whether GLM drives Claude Code's tool protocol reliably is unknown.

## Open decisions (why no plan was written)

- **A4 ⛔ credentials:** the opencode runtime needs `OPENROUTER_API_KEY` in the
  host-local `~/.config/agent-workflow/autopilot.env` (`docs/AUTOPILOT.md:160`
  shows the same pattern for the SDK key). Whether the pipeline's key, a separate
  key with its own monthly limit, or none at all goes there is the operator's call.
- **A5 ⛔ money:** this moves enrichment spend from the flat subscription onto
  per-token OpenRouter billing. Budget, key limit and whether
  `scripts/check-openrouter-budget.sh` should also watch the enrich key need a
  human decision.
- **A2 [low] prompt source:** port `commands/enrich.md` and the
  brainstorming/writing-plans steps into one self-contained opencode prompt, or
  use approach C.
- **A3 [low] "simple" routing:** nothing classifies issue size at enrich time.
  The options are a per-repo `enrich_runtime=opencode`, an issue label (for example
  `enrich:opencode`), or a heuristic reused from `scripts/classify-task.sh`.

## Out of scope

- Changing the implement path or its model roster.
- Forgejo and Azure DevOps enrich paths.
