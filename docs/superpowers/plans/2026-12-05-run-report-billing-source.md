# Billing source in the run report (#751) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The implement run report on the issue states the billing source (`API key`, `subscription` or `OpenRouter`) in its meta line.

**Architecture:** The trusted `has-api-key` output of the `Detect API key` step becomes an implement-job output, reaches `implement_gate`'s `Post run report` step as `HAS_API_KEY`, and `post-run-report.sh` maps `AGENT` + `HAS_API_KEY` to a `**Billing:**` field. With `HAS_API_KEY` unset the comment is byte-identical to today.

**Tech Stack:** Bash 5, GitHub Actions YAML, fixture-driven Layer-1 bash tests.

**Spec:** `docs/superpowers/specs/2026-12-05-run-report-billing-source-design.md`

## Global Constraints

- Billing is derived from `steps.api_key.outputs.has-api-key` only, never from `apiKeySource` or any agent-written text.
- Rendered values, exactly: `API key`, `subscription`, `OpenRouter`; field format ` · **Billing:** <value>` appended to the meta line after `Plan`.
- Only the exact strings `true` / `false` count for `HAS_API_KEY`; anything else renders no field.
- With `HAS_API_KEY` unset the comment is unchanged — golden files under `tests/fixtures/run-report-golden/` must not be regenerated.
- `ANTHROPIC_API_KEY` itself still reaches only `Detect API key` and `Run Claude Agent SDK` (`tests/run-api-key-billing-tests.sh` stays green, unmodified).
- No change to the hidden `ai-run` marker, the pre-agent failure report, or `scripts/implement-azdo.sh`.

## Review Focus

- `AGENT=opencode` with `HAS_API_KEY=true` (repo has the key, issue routed to OpenRouter) must say `OpenRouter`, not `API key` — covered by a Task 1 test.
- An unexpected `HAS_API_KEY` value (e.g. `yes`, empty when the step was skipped) must render no field rather than a wrong source — covered by Task 1.
- A run with neither `MODEL` nor `AGENT` (pre-agent failure report) must show no meta line at all — unchanged behaviour, guarded by the existing golden cases.
- The output must sit in the implement job's **trusted** block (before the `# Evidence:` comment), not among the post-agent evidence outputs — asserted in Task 2.

---

### Task 1: Render the Billing field in `post-run-report.sh`

**Files:**
- Modify: `scripts/post-run-report.sh` (header env docs above `# Exit codes:`, env read after the `HAS_PLAN=` line, meta-line block after the `HAS_PLAN` `case`)
- Test: `tests/run-script-tests.sh` (after the `HAS_PLAN unset → no Plan field` assertion)

**Interfaces:**
- Consumes: env `AGENT` (existing), new env `HAS_API_KEY`.
- Produces: ` · **Billing:** API key|subscription|OpenRouter` at the end of the `**Model:** … · **Agent:** …` line.

- [ ] **Step 1: Write the failing tests**

Insert in `tests/run-script-tests.sh` directly after the line
`assert_not_contains "$out" '**Plan:**' "HAS_PLAN unset → no Plan field (older runs stay parseable)"`:

```bash

# #751: the meta line names who paid for the run. HAS_API_KEY is the trusted
# has-api-key output of the implement job's "Detect API key" step.
billing_report() {
  RESULT_FILE="$FIXTURES/result-success-cheap.json" ISSUE_NUMBER=42 \
    WORKFLOW_RUN_URL=https://example.test/run/1 RENDER_ONLY=1 \
    MODEL=claude-sonnet-5 HAS_PLAN=true "$@" \
    bash "$ROOT/scripts/post-run-report.sh"
}
out="$(billing_report env AGENT=claude HAS_API_KEY=true)"
assert_contains "$out" '**Plan:** enriched · **Billing:** API key' "claude + key → Billing: API key"
out="$(billing_report env AGENT=claude HAS_API_KEY=false)"
assert_contains "$out" '**Plan:** enriched · **Billing:** subscription' "claude without key → Billing: subscription"
out="$(billing_report env AGENT=opencode HAS_API_KEY=true)"
assert_contains "$out" '**Billing:** OpenRouter' "opencode → Billing: OpenRouter, even with the key set"
out="$(billing_report env AGENT=claude)"
assert_not_contains "$out" '**Billing:**' "HAS_API_KEY unset → no Billing field"
out="$(billing_report env AGENT=claude HAS_API_KEY=yes)"
assert_not_contains "$out" '**Billing:**' "HAS_API_KEY not true/false → no Billing field"
```

`billing_report env AGENT=… HAS_API_KEY=…` expands to
`RESULT_FILE=… … env AGENT=… HAS_API_KEY=… bash post-run-report.sh`: the prefix
assignments go to `env`, which adds the case's variables and execs `bash`.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'Billing|passed|failed'`
Expected: the three `Billing:` positive cases FAIL; the two "no Billing field" cases pass.

- [ ] **Step 3: Implement**

In `scripts/post-run-report.sh`:

1. Header docs — insert directly above the `#` line that precedes `# Exit codes:`:

```bash
#   HAS_API_KEY         "true" | "false" from the implement job's has-api-key
#                       output (#751), set by "Detect API key" before any agent
#                       step. With AGENT it appends a Billing field to the meta
#                       line: "API key" or "subscription" for claude,
#                       "OpenRouter" for opencode. Unset or any other value
#                       adds nothing.
```

2. Env read — insert directly after the line starting `HAS_PLAN="${HAS_PLAN:-}"`:

```bash
HAS_API_KEY="${HAS_API_KEY:-}"  # "true"/"false": steps.api_key.outputs.has-api-key (#751)
```

3. Meta line — inside the `if [[ -n "$MODEL" || -n "$AGENT" ]]; then` block, directly after the `case "$HAS_PLAN" in … esac`:

```bash
  case "$AGENT:$HAS_API_KEY" in
    claude:true)  MODEL_AGENT_LINE+=" · **Billing:** API key" ;;
    claude:false) MODEL_AGENT_LINE+=" · **Billing:** subscription" ;;
    opencode:*)   MODEL_AGENT_LINE+=" · **Billing:** OpenRouter" ;;
  esac
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5 && bash tests/run-run-report-golden-tests.sh 2>&1 | tail -3 && shellcheck -x -e SC1091 scripts/post-run-report.sh`
Expected: all pass; golden tests unchanged and green; shellcheck clean.

- [ ] **Step 5: Commit and push**

```bash
git add scripts/post-run-report.sh tests/run-script-tests.sh
git commit -m "feat(report): show the billing source in the run report (#751)"
git push
```

---

### Task 2: Wire `has-api-key` from the implement job to the report, and document it

**Files:**
- Modify: `.github/workflows/agent-implement.yml` (implement job `outputs:`; `implement_gate` → `Post run report` → `env:`)
- Modify: `tests/run-run-report-golden-tests.sh` (wiring loop)
- Modify: `tests/run-script-tests.sh` (new trusted-output assertion)
- Modify: `docs/CONSUMER-SETUP.md` (`ANTHROPIC_API_KEY` section, "Verify after the first run" bullet)

**Interfaces:**
- Consumes: `steps.api_key.outputs.has-api-key` (existing, #752); `HAS_API_KEY` env (Task 1).
- Produces: implement job output `has-api-key`.

- [ ] **Step 1: Write the failing tests**

In `tests/run-run-report-golden-tests.sh`, add one entry to the `for wiring in \` list
(after the `'ATTEMPT: ${{ needs.implement.outputs.attempt }}' \` line):

```bash
  'HAS_API_KEY: ${{ needs.implement.outputs.has-api-key }}' \
```

In `tests/run-script-tests.sh`, directly after the Task 1 block:

```bash

# #751: has-api-key is captured before any agent step, so it belongs to the
# implement job's trusted outputs, above the post-agent "Evidence" group.
WF751="$ROOT/.github/workflows/agent-implement.yml"
out751="$(awk '/^      has-plan: /{p=1} /# Evidence: produced after the agent ran/{p=0} p' "$WF751")"
assert_contains "$out751" 'has-api-key:         ${{ steps.api_key.outputs.has-api-key }}' \
  "has-api-key is a trusted implement-job output (#751)"
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-run-report-golden-tests.sh 2>&1 | grep -E 'HAS_API_KEY|✗'; bash tests/run-script-tests.sh 2>&1 | grep -E '#751|✗'`
Expected: `wiring: HAS_API_KEY` FAILs and "has-api-key is a trusted implement-job output" FAILs.

- [ ] **Step 3: Implement**

In `.github/workflows/agent-implement.yml`:

1. Implement job `outputs:` — directly after the line `      has-plan:            ${{ steps.issue.outputs.has-plan }}`:

```yaml
      has-api-key:         ${{ steps.api_key.outputs.has-api-key }}
```

2. `implement_gate` → `Post run report` → `env:` — directly after `          HAS_PLAN: ${{ needs.implement.outputs.has-plan }}`:

```yaml
          # #751: trusted pre-agent output; names the billing source in the report.
          HAS_API_KEY: ${{ needs.implement.outputs.has-api-key }}
```

In `docs/CONSUMER-SETUP.md`, replace the bullet

```markdown
- Verify after the first run: download the `claude-raw-output` artifact and
  check that the `init` object reports `apiKeySource: ANTHROPIC_API_KEY`. In
  the Console, the "API credit (Max)" balance goes down while purchased credit
  stays the same.
```

with

```markdown
- Verify after the first run: the run report on the issue shows
  `**Billing:** API key` (without the key it shows `subscription`; OpenCode
  runs show `OpenRouter`). For the deeper proof, download the
  `claude-raw-output` artifact and check that the `init` object reports
  `apiKeySource: ANTHROPIC_API_KEY`. The report names the credential, not the
  credit pool: in the Console, the "API credit (Max)" balance goes down while
  purchased credit stays the same.
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-run-report-golden-tests.sh 2>&1 | tail -3 && bash tests/run-script-tests.sh 2>&1 | tail -3 && bash tests/run-api-key-billing-tests.sh 2>&1 | tail -3 && actionlint .github/workflows/agent-implement.yml`
Expected: all pass; actionlint clean; `run-api-key-billing-tests.sh` unchanged and green.

- [ ] **Step 5: Commit and push**

```bash
git add .github/workflows/agent-implement.yml tests/run-run-report-golden-tests.sh tests/run-script-tests.sh docs/CONSUMER-SETUP.md
git commit -m "feat(implement): pass has-api-key to the run report (#751)"
git push
```
