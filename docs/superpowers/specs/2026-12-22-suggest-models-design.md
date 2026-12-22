# Suggest models from Artificial Analysis data (#454) — design

Status: **approved** under `/enrich --headless`. Scope decided by the operator on
2026-12-22: the advisory reading. Nothing in the pipeline changes automatically.

## Intent

The model roster (`model:*` labels, each repo's `default-model`) is picked by
hand. The operator wants to see which models Artificial Analysis (AA) rates well
for their price, in order to decide what to benchmark or adopt next.

## What exists today

- `scripts/classify-task.sh` maps 17 `model:*` labels to exact model ids: 4
  Claude, 13 OpenRouter.
- `default-model` lives in each consumer's `agent.yml`
  (`docs/DEFAULT-MODEL-CHEATSHEET.md`).
- `docs/model-comparison.md` holds the repo's own benchmark rounds, which it
  calls thin evidence.
- `setup/link-commands.sh` installs only `scripts/lib/*.sh` and
  `scripts/autopilot.sh`. An installed command cannot read `classify-task.sh`.

## Data source

OpenRouter's public list, `https://openrouter.ai/api/v1/models`, carries the AA
indices per model under `benchmarks.artificial_analysis`, next to `pricing` and
`supported_parameters`. It needs no key, costs nothing, and is keyed by the id
the pipeline uses. `scripts/check-opencode-model.sh` already reads it.

Measured on 2026-12-22, over 487 listed ids:

| Field | Ids with a value |
|---|---|
| `intelligence_index` | 73 |
| `coding_agent_index` | 65 |
| `coding_index` | 0 |

- `z-ai/glm-5.2`, the `qwen/qwen3.8-max-*` ids and all other OpenRouter models on
  the current roster have neither index. Their successors `z-ai/glm-5.4` and
  `qwen/qwen4-max` have an intelligence index but no coding-agent index.
- `:batch`, `:tee` and `:free` variants repeat the score of their base id.

## Approaches considered

1. **OpenRouter's public list (chosen).** No credential and no name mapping. The
   limit is that it shows only what OpenRouter republishes.
2. **AA's own API.** Needs an API key and a hand-maintained table from AA names
   to OpenRouter ids. Rejected: it adds a credential and upkeep for the same
   indices.
3. **A hand-maintained table in `docs/`.** Rejected: it goes stale with every
   model release.

## Design

`/suggest-models` runs `scripts/lib/suggest-models.sh` and reads the report back.

**Candidates.** An id qualifies when all of these hold:

- `supported_parameters` contains `tools` (OpenCode edits through tool calls)
- both prices are numbers greater than 0
- the id has no `:` suffix and does not start with `~` (an alias)
- the index being ranked by is not null

**Ranking.** By `intelligence_index`, or by `coding_agent_index` with
`--by coding`. Highest first, then cheaper first, then by id. Both indices are
always shown. A missing one shows as `-` and is never replaced by the other.

**Price.** USD per million tokens: input, output, and a blend of three parts
input to one part output, `(3 × in + out) / 4`.

**Best value (★).** A candidate is marked when no other candidate scores at least
as high for the same price or less, with at least one of the two strictly better.
A score-per-dollar ratio was rejected because it puts weak, nearly free models on
top.

**Label.** The `model:*` label that selects the model, or `none`. Models matching
`scripts/lib/blocked-models.sh` get ` (guarded)` appended.

**Current labels without a ranking.** A second table lists every `model:*` label
whose model did not qualify, with the reason: `not listed`, `no score`, or
`not a candidate` (no tool use, or no positive price). Without it the label
column would be nearly empty and look broken.

**Label table.** The script holds its own label-to-id table, since the installed
copy cannot read `classify-task.sh`. Claude ids are stored in OpenRouter spelling
(`claude-haiku-4-5` → `anthropic/claude-haiku-4.5`). A test compares the table
with `classify-task.sh` and fails on any difference.

**Failure.** The command fails loudly, with no partial table, when the list
cannot be read after one retry, is not a non-empty model list, or has no
candidate with the chosen index. A `--max-price` that leaves nothing is a normal
empty result.

**Report notes.** The output names Artificial Analysis and OpenRouter as the
source, says that Claude prices are API list prices while the pipeline's Claude
runs use the subscription, and says that a suggestion is a candidate for a round
in `docs/model-comparison.md`.

## Non-goals

- No change to `classify-task.sh`, any workflow, any `default-model`, or the label
  roster. Adding a label for a suggested model is a separate decision.
- No AA API key and no scheduled run.

## Testing

Layer-1 tests against a small fixture, with `curl` mocked. No network.
