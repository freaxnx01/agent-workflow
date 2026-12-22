# Autopilot: pick the enrich model per issue — design

Issue: #486 (follow-up to #456). Status: **approved**. The one
open decision (`model:fable`) was settled by the operator on 2026-12-22, see
"Decided" below. Written by headless `/enrich --quick` runs.

## Intent

#456 added cost rules to `commands/enrich.md` (Sonnet for simple issues, Opus
for architectural/cross-cutting work and bugs with an unknown cause, Fable for
new graphics/design). The unattended lane (`scripts/autopilot.sh`) still hands
one `MODEL` to every nested `/enrich --headless` session in a run. This change
makes the lane pick Sonnet or Opus per issue, pass it to the enrich wrapper, and
log the pick so the cost effect can be measured.

## Goals

- `autopilot.sh` resolves a model per issue (Sonnet or Opus only) and passes it
  to `ENRICH_CMD` as `MODEL=…`, the variable both `agent-cmd-enrich.sh` and
  `agent-cmd-enrich-sdk.sh` already read. The `ENRICH_CMD <n>` contract is
  unchanged.
- The choice and its reason appear in the lane log, real run and `--dry-run`.
- Layer-1 fixture tests cover every branch of the classifier.

## Non-goals

- No paid pre-classification call (one extra model call per issue, and a new
  failure mode on the lane's critical path).
- No Haiku on this route — the #456 cost table has no Haiku row.
- No Fable on this route — `blocked-models.sh` refuses it for unattended runs.
- No change to the implement pipeline's `classify-task.sh`.

## Approaches

1. **Label override + keyword heuristic, in a small sourced lib** (chosen).
   A pure function `autopilot_enrich_model <labels> <title+body>` in
   `scripts/lib/autopilot-model.sh`, mirroring the stages of
   `scripts/classify-task.sh:127-232` (explicit `model:*` label → keyword
   heuristic → default) but clamped to Sonnet/Opus. Free, deterministic,
   fixture-testable with no network.
2. **Call `classify-task.sh` directly** with `ISSUE_LABELS`/`ISSUE_BODY`
   injected. Rejected: it can return Haiku (`classify-task.sh:225-226`), passes
   `model:fable` straight through on attempt 1 (`:175`), and writes
   `GITHUB_OUTPUT`-shaped results meant for the implement workflow — clamping all
   of that from the outside is more code than the small lib.
3. **Cheap pre-classification model call.** Rejected: spends money on every
   issue.

## Design

### Classification (first match wins)

1. **Operator pin.** `MODEL` set in the lane's environment (`autopilot.env`)
   wins for every issue; reason `MODEL pinned`. Today `MODEL` already applies to
   every issue (`docs/AUTOPILOT.md:167`), so this keeps an operator's explicit
   choice intact. The driver handles this stage: it skips the issue read, and it
   resolves the pin through `allowed_model_or_fallback` first, so the log names
   the model that really runs.
2. **Explicit label.** `model:opus` → `claude-opus-5`; `model:sonnet` →
   `claude-sonnet-5`. `model:haiku` → Sonnet (clamped). Other `model:*` labels
   (OpenRouter ids) are implement-pipeline choices and are ignored here.
3. **`model:fable`** (the only design signal — the heuristic never picks Fable,
   `blocked-models.sh:23`) → Opus; reason `label model:fable, Opus for enrich`.
   The label is not touched, so the implement run still uses Fable.
4. **`bug` label** → Opus; reason `label bug`. The lane cannot tell a known
   cause from an unknown one, and at enrichment time the cause is usually
   unknown.
5. **Keyword heuristic** over title + body, the same regex as
   `classify-task.sh:222`: `refactor|redesign|architecture|migrat[ei]|complex|cross-cutting`
   → Opus; reason `heuristic: architecture keywords`.
6. **Default** → `claude-sonnet-5`; reason `default`.

Labels are compared as whole lines, so `debug` is not `bug`. With several
`model:*` labels the order is opus, sonnet, haiku, fable.

Stages 2 to 6 are the lib's: one line `<model>\t<reason>` on stdout.
Query-only, no `gh` calls.

### Driver wiring (`scripts/autopilot.sh`)

- In `process_issue`, before the dry-run branch, read
  `gh issue view <n> --repo <repo> --json labels,title,body`. If the read fails,
  classify with empty labels/body (→ default Sonnet) and reason
  `default (issue read failed)`. A wrong model is a cost question, not a safety
  one; the post-enrich label re-reads still gate dispatch. Empty or invalid
  JSON counts as a failed read.
- Strip a previous enrichment from the body before classifying
  (`enrich_body_strip_markdown`, `scripts/lib/enrich-body.sh`). Every inlined
  plan holds the word "Architecture", so without this any re-enriched issue
  would go to Opus. If the strip fails, classify the raw body.
- The pick is a local variable. It never becomes the global `MODEL`, or the
  first issue's pick would pin the rest of the run.
- Log a separate line `model: <model> (<reason>)` via `log_issue`, in both real
  and dry runs. Separate, not a suffix: existing driver tests match the
  `would: enrich …` and outcome lines as substrings
  (`tests/run-autopilot-driver-tests.sh:744,829,878`), and
  `docs/AUTOPILOT.md:280-305` documents them.
- Pass it into the subshell: `MODEL="$model" ENRICH_ACCEPT_LOW=… timeout …`.
  The wrappers still run it through `allowed_model_or_fallback`.

### Docs

`docs/AUTOPILOT.md`: replace the "Model:" paragraph with the classification
order, and add the `model: <model> (<reason>)` row to the log-line table.
Update the `MODEL` line in `autopilot.sh`'s header comment, and the sentence in
`commands/enrich.md` that says the lane takes one `MODEL` per run.

## Decided

**`model:fable` (graphics/design) issues on the lane fall back to Opus**
(operator, 2026-12-22, comment on #486). The lane keeps moving, the spec for
design work is written by the strongest allowed model, and the label stays on
the issue for the implement run. Rejected: escalating to `needs-human` without
running a session.

## Effect on the closed-stdout contract

The `model:` line is printed before the nested session, so a real run whose
stdout is already closed now exits `0` before it spends anything. The contract
itself is unchanged: exit `0` before any write, exit `1` after one. The driver
test "SIGPIPE after a write exits exactly 1" assumed `enriched` was the only
line of a clean run. Its setup must change so that stdout closes after the
`model:` line; its assertions stay as they are.

## Left to the builder

Nothing that changes behaviour; the plan fixes names, log text and fixtures.
