# Suggest models from Artificial Analysis data (#454) Implementation Plan

> **For agentic workers:** Implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A read-only `/suggest-models` command that ranks models by their Artificial Analysis index against price and shows which already have a `model:*` label.

**Architecture:** One script, `scripts/lib/suggest-models.sh`, fetches OpenRouter's public model list (which carries the Artificial Analysis indices), filters and ranks it with `jq`, and prints Markdown or JSON. A thin slash command runs it. The pipeline is not touched.

**Tech Stack:** Bash, `jq`, `curl`; Layer-1 tests with the existing `tests/mocks/curl`.

**Spec:** `docs/superpowers/specs/2026-12-22-suggest-models-design.md`

## Global Constraints

- Do not change `scripts/classify-task.sh`, any workflow, or any label.
- The request sends no credential. Do not read or require any API key.
- Default URL `https://openrouter.ai/api/v1/models`, overridable with `OPENROUTER_MODELS_URL`.
- Use `coding_agent_index` for coding. `coding_index` is null for every model.
- Tests use no network. Script prelude and lint rules as in `CLAUDE.md`.

## Review Focus

- A model with a null index must show `-` or be left out, never count as 0.
- `:batch` / `:tee` / `:free` ids repeat their base id's score and must not appear.
- A failed fetch must not print an empty table that reads as "no suggestions".
- `--limit` cuts only the rows shown. A label ranked below the cut must not move to the second table.
- Prices are strings in USD per token. Rounding must not print `3.9999999`.

---

### Task 1: Ranking script

**Files:** `scripts/lib/suggest-models.sh`, `tests/run-suggest-models-tests.sh`, `tests/fixtures/openrouter-models-benchmarks.json`

- Create: `scripts/lib/suggest-models.sh`
- Create: `tests/fixtures/openrouter-models-benchmarks.json`
- Test: `tests/run-suggest-models-tests.sh`

**Interfaces:**
- Consumes: `model_is_blocked <model>` from `scripts/lib/blocked-models.sh`; the `CURL_MOCK_*` seams in `tests/mocks/curl`.
- Produces: `suggest-models.sh [--by intelligence|coding] [--limit <n>|all] [--max-price <usd>] [--json] [--from <file>]`, and `model_label_table`, which prints 17 `label<TAB>openrouter-id` lines when the script is sourced.

- [ ] **Step 1: Write the fixture**

`{"data": [...]}` with these models. Each has `id`, `pricing.prompt` / `pricing.completion` (strings, USD per token), `supported_parameters`, and `benchmarks.artificial_analysis` with `intelligence_index`, `coding_agent_index` and `coding_index: null`. Prices below are USD per **million**, so `4` is stored as `"0.000004"`.

| id | intelligence | coding agent | in | out | tools |
|---|---|---|---|---|---|
| `anthropic/claude-opus-5.6` | 65 | 60 | 4 | 20 | yes |
| `anthropic/claude-fable-5.2` | 62 | 58 | 8 | 40 | yes |
| `qwen/qwen4-max` | 39 | null | 1.425 | 4.275 | yes |
| `deepseek/deepseek-v4.1-flash-1214` | 38 | 49 | 0.15 | 0.6 | yes |
| `deepseek/deepseek-v4.1-flash-1214:batch` | 38 | 49 | 0.045 | 0.11 | yes |
| `z-ai/glm-4.7-flash` | 26 | 37 | 0.11 | 0.6 | yes |
| `example/tie` | 26 | 20 | 0.11 | 0.6 | yes |
| `z-ai/glm-5.2` | null | null | 0.62 | 2.42 | yes |
| `google/gemini-2.5-flash` | 90 | 90 | 0.1 | 0.4 | no |
| `example/free` | 80 | 80 | 0 | 0 | yes |
| `~example/latest` | 70 | 70 | 1 | 1 | yes |

Add `example/no-benchmarks` with `"benchmarks": null`, tools, and prices 1 / 1. The scores are partly invented for the tests.

- [ ] **Step 2: Write the failing tests**

Copy the pass/fail scaffolding from `tests/run-ai-funnel-tests.sh`. Assert:

```bash
json="$(bash "$SCRIPT" --from "$FIXTURE" --json)"
assert_eq "$(jq -r '[.[].id]|join(" ")' <<< "$json")" \
  'anthropic/claude-opus-5.6 anthropic/claude-fable-5.2 qwen/qwen4-max deepseek/deepseek-v4.1-flash-1214 example/tie z-ai/glm-4.7-flash' \
  "default: ranked by intelligence, non-candidates left out"
assert_eq "$(jq -r '[.[]|select(.best_value)|.id]|join(" ")' <<< "$json")" \
  'anthropic/claude-opus-5.6 qwen/qwen4-max deepseek/deepseek-v4.1-flash-1214 example/tie z-ai/glm-4.7-flash' \
  "best value: dominated model unmarked, exact tie marks both"
assert_eq "$(jq -c '[.[].price_blended]' <<< "$json")" '[8,16,2.1375,0.2625,0.2325,0.2325]' "blend is 3:1, rounded"
assert_eq "$(jq -r '[.[]|select(.guarded)|.id]|join(" ")' <<< "$json")" 'anthropic/claude-fable-5.2' "guarded models flagged"
assert_eq "$(jq -r '.[]|select(.id=="z-ai/glm-4.7-flash").label' <<< "$json")" 'model:glm-flash' "label joined by id"
assert_eq "$(jq -r '.[]|select(.id=="qwen/qwen4-max")|"\(.label) \(.coding_agent)"' <<< "$json")" 'null null' "no label, no coding score"

coding="$(bash "$SCRIPT" --from "$FIXTURE" --by coding --json)"
assert_eq "$(jq -r '[.[].id]|join(" ")' <<< "$coding")" \
  'anthropic/claude-opus-5.6 anthropic/claude-fable-5.2 deepseek/deepseek-v4.1-flash-1214 z-ai/glm-4.7-flash example/tie' \
  "--by coding: ranked by coding agent index, unscored left out"
assert_eq "$(jq -r '[.[]|select(.best_value)|.id]|join(" ")' <<< "$coding")" \
  'anthropic/claude-opus-5.6 deepseek/deepseek-v4.1-flash-1214 z-ai/glm-4.7-flash' "--by coding: best value uses that index"

assert_eq "$(bash "$SCRIPT" --from "$FIXTURE" --max-price 1 --json | jq length)" 3 "--max-price filters on the blend"

report="$(bash "$SCRIPT" --from "$FIXTURE" --limit 1)"
assert_contains "$report" '| 1 | `anthropic/claude-opus-5.6` | 65 | 60 | 4 | 20 | 8 | ★ | none |' "report row"
assert_not_contains "$report" 'qwen/qwen4-max' "--limit cuts the rows"
assert_contains "$report" '| `model:glm` | `z-ai/glm-5.2` | no score |' "unscored label reported"
assert_contains "$report" '| `model:gemini-flash` | `google/gemini-2.5-flash` | not a candidate |' "label without tool use reported"
assert_contains "$report" '| `model:opus` | `anthropic/claude-opus-5` | not listed |' "unlisted label reported"
assert_not_contains "$report" 'model:glm-flash' "a label ranked below the cut is not called unranked"
assert_contains "$report" 'Artificial Analysis' "source named"

full="$(bash "$SCRIPT" --from "$FIXTURE" --limit all)"
assert_contains "$full" '| `qwen/qwen4-max` | 39 | - |' "missing index shows as -"
assert_contains "$full" 'none (guarded)' "guarded shown in the label cell"
```

Also test these, each on exit code and output:

| Case | Expected |
|---|---|
| `--max-price 0.01` with `--from` | exit 0, stdout contains `No model matches` |
| `CURL_MOCK_FIXTURE=$FIXTURE`, `CURL_MOCK_LOG`, no `--from` | exit 0; the log has the default URL and no `Authorization` |
| `CURL_MOCK_FAIL=1` | exit 1, empty stdout, 2 lines in the log |
| `CURL_MOCK_FIXTURE=tests/fixtures/openrouter-models-malformed.json` | exit 1, empty stdout |
| `--from` a file holding `{"data":[]}` | exit 1, empty stdout |
| `--from tests/fixtures/openrouter-models.json` (no scores at all) | exit 1, stderr contains `no candidate` |
| `--by speed`, `--limit x`, `--max-price x`, `--from /nonexistent`, `--bogus`, `--by` with no value | exit 2 each |

And the drift guard:

```bash
expected="$(grep -oE "chosen=[^;]+; +reason='label model:[^']+'" "$ROOT/scripts/classify-task.sh" \
  | sed -E "s/^chosen=([^;]+); +reason='label (model:[^']+)'$/\2\t\1/" \
  | sed -E 's/\tclaude-/\tanthropic\/claude-/; s/(\tanthropic\/claude-[a-z]+-[0-9]+)-([0-9]+)$/\1.\2/' | sort)"
actual="$(bash -c 'source "$1"; model_label_table' _ "$SCRIPT" | sort)"
assert_eq "$(wc -l <<< "$expected" | tr -d ' ')" 17 "drift guard still finds the classify-task.sh labels"
assert_eq "$actual" "$expected" "label table matches classify-task.sh"
```

- [ ] **Step 3: Run the tests to see them fail**

Run: `bash tests/run-suggest-models-tests.sh`
Expected: FAIL, the script does not exist.

- [ ] **Step 4: Implement `scripts/lib/suggest-models.sh`**

- Header comment in the style of `ai-funnel.sh`: purpose, usage, options, exit codes `0` success, `1` data unavailable or unusable, `2` usage error, `3` `jq` or `curl` missing. Say why the label table is a copy (only `scripts/lib/*.sh` is installed) and which test guards it.
- Guard `main "$@"` with the `BASH_SOURCE` check, as `ai-funnel.sh` does.
- `model_label_table`: the 17 pairs. Claude ids: `anthropic/claude-opus-5`, `anthropic/claude-sonnet-5`, `anthropic/claude-haiku-4.5`, `anthropic/claude-fable-5.1`. The others exactly as in `classify-task.sh`.
- Fetch with `curl -sS -f --max-time 15`, one retry. Validate that `.data` is a non-empty array, for `--from` input too.
- Candidate rules, sort order, blend and ★ definition: exactly as in the spec's Design section. Compute ★ over all candidates, before `--max-price` and `--limit`. Round prices to 4 decimals.
- Defaults: `--by intelligence`, `--limit 20`. `--max-price` compares against the blend. `--json` ignores `--limit`.
- JSON fields: `id`, `intelligence`, `coding_agent`, `price_in`, `price_out`, `price_blended`, `best_value`, `guarded`, `label` (null when there is none).
- Get `guarded` from `model_is_blocked`, not from a second pattern.
- Report columns: `#`, `Model`, `Intelligence`, `Coding agent`, `$ in/M`, `$ out/M`, `$ blended/M`, `Best value`, `Label`. Then `### Current labels without a ranking` with `Label`, `Model`, `Reason`. Reason order: `not listed`, then `not a candidate`, then `no score`.
- Close the report with the spec's three report notes and one line defining ★.

- [ ] **Step 5: Run the tests and lint**

Run: `bash tests/run-suggest-models-tests.sh && shellcheck -x -e SC1091 scripts/lib/suggest-models.sh tests/run-suggest-models-tests.sh`
Expected: all pass, no findings.

- [ ] **Step 6: Commit**

```bash
git add scripts/lib/suggest-models.sh tests/run-suggest-models-tests.sh tests/fixtures/openrouter-models-benchmarks.json
git commit -m "feat(models): rank models by Artificial Analysis index and price"
```

### Task 2: Slash command and docs

**Files:** `commands/suggest-models.md`, `commands/README.md`, `docs/COMMAND-CHEATSHEET.md`, `docs/DEFAULT-MODEL-CHEATSHEET.md`, `tests/run-suggest-models-tests.sh`

- Create: `commands/suggest-models.md`
- Modify: `commands/README.md`
- Modify: `docs/COMMAND-CHEATSHEET.md`
- Modify: `docs/DEFAULT-MODEL-CHEATSHEET.md`
- Test: `tests/run-suggest-models-tests.sh`

**Interfaces:**
- Consumes: the options of `suggest-models.sh` from Task 1.

- [ ] **Step 1: Add failing doc tests** to `tests/run-suggest-models-tests.sh`

```bash
for listing in commands/README.md docs/COMMAND-CHEATSHEET.md docs/DEFAULT-MODEL-CHEATSHEET.md; do
  assert_contains "$(cat "$ROOT/$listing")" '/suggest-models' "$listing mentions /suggest-models"
done
assert_contains "$(cat "$ROOT/commands/suggest-models.md")" \
  'bash "$HOME/.claude/scripts/lib/suggest-models.sh" $ARGUMENTS' "command runs the installed script"
```

- [ ] **Step 2: Run to see them fail**

Run: `bash tests/run-suggest-models-tests.sh`
Expected: the four new assertions fail.

- [ ] **Step 3: Write `commands/suggest-models.md`**

Model it on `commands/ai-funnel.md`: frontmatter `description: Suggest models to try — Artificial Analysis index against price, with existing model:* labels`, the run block, and a table of invocations (no arguments, `--by coding`, `--max-price 1`, `--limit all`, `--json`). Then tell Claude how to read the result back:

- Lead with the ★ rows, and name two or three worth trying that have no label yet.
- Say when a current label's model has no score. That means "not measured", not "bad".
- A suggestion is a candidate for a round in `docs/model-comparison.md`. The index does not measure OpenCode tool use, the result contract or turn limits.
- Change nothing: no label, no `default-model`, no roster edit.

End with: `If you run into blockers, find a solution and update this command for the future.`

- [ ] **Step 4: Update the three docs**

- `commands/README.md`: a `**Model choice**: /suggest-models` entry next to the other groups (command in backticks), one sentence.
- `docs/COMMAND-CHEATSHEET.md`: a short `/suggest-models` subsection after `/integration`, with two example calls. Say it is advisory and is not a fourth measurement point.
- `docs/DEFAULT-MODEL-CHEATSHEET.md`: one sentence in "Picking a model id", before "Known-good models", pointing to `/suggest-models` for candidates.

- [ ] **Step 5: Run the full suite and lint**

Run: `just test && just lint`
Expected: every runner OK, all hooks pass. If `pre-commit` or Docker is missing, say so in the PR.

- [ ] **Step 6: Commit**

```bash
git add commands/suggest-models.md commands/README.md docs/COMMAND-CHEATSHEET.md docs/DEFAULT-MODEL-CHEATSHEET.md tests/run-suggest-models-tests.sh
git commit -m "feat(commands): add /suggest-models"
```
