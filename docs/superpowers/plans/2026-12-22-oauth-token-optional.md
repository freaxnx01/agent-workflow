# Optional `CLAUDE_CODE_OAUTH_TOKEN` (#714) Implementation Plan

> **For agentic workers:** Implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A repo with only `ANTHROPIC_API_KEY` can run the pipeline: implement runs, AI review and self-fix are skipped, and the draft PR visibly goes to a human.

**Architecture:** The `implement` job computes one trusted boolean, `has-oauth-token`, before any agent runs. A pre-flight script fails a Claude run that has neither credential. The two review jobs gain one condition on the boolean, the run report names the skip, and `agent-review.yml` and `integration-status.sh` learn the same state.

**Tech Stack:** Bash 5, jq, GitHub Actions YAML, Python 3 with PyYAML (existing workflow-structure tests), `act` for Layer 2.

**Spec:** `docs/superpowers/specs/2026-12-19-oauth-token-optional-design.md`

## Global Constraints

- `secrets.ANTHROPIC_API_KEY` stays referenced by exactly two steps, `Detect API key` and `Run Claude Agent SDK`. Everything else reads `steps.api_key.outputs.has-api-key` / `needs.implement.outputs.has-api-key`. `tests/run-api-key-billing-tests.sh` must pass unmodified.
- `secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM` / `_PERSONAL` gain no new references. `tests/run-billing-label-workflow-tests.sh` must pass unmodified.
- The presence expression, verbatim, in both workflows: `${{ steps.billing.outputs.billing == 'team' || steps.billing.outputs.billing == 'personal' || secrets.CLAUDE_CODE_OAUTH_TOKEN != '' }}`
- No new `workflow_call` inputs or outputs. No token value is ever printed.
- No inline bash over 5 lines in YAML. Script prelude and lint rules as in `CLAUDE.md`.
- Do not hand-edit `docs/generated/`.
- Find workflow steps by name. Other PRs move the line numbers.

## Review Focus

- A repo with only a `_TEAM` token and a `billing:team` label must still get its AI review. Pinned in Task 2 (the expression).
- A paused or attempt-capped run in a repo with no credential must stay green. Pinned in Task 2 (the check step's `if`).
- An `agent: opencode` run without any Claude credential must still implement. Pinned in Task 1.
- An API key that is set on the repo but not forwarded by the stub must read as broken, not as key-only. Pinned in Task 5.
- A failed run in a key-only repo must not claim that a review was skipped. Pinned in Task 3.

---

### Task 1: Credential pre-flight script

**Files:** `scripts/check-claude-credentials.sh`, `tests/run-check-claude-credentials-tests.sh`

- Create: `scripts/check-claude-credentials.sh`
- Create: `tests/run-check-claude-credentials-tests.sh`

**Interfaces:**
- Produces: `scripts/check-claude-credentials.sh`. Env in: `AGENT` (required), `HAS_OAUTH_TOKEN`, `HAS_API_KEY` (`"true"`; anything else, including unset, counts as absent). Exit codes: `0` a credential is present or the agent is not `claude`; `1` agent is `claude` and neither is present; `2` `AGENT` unset or empty.

- [ ] **Step 1: Write the failing tests**

Copy the pass/fail harness of `tests/run-classify-billing-tests.sh`. `run_case <agent> <has_oauth> <has_key>` sets `OUT` (stdout and stderr) and `RC`.

```bash
run_case claude true false;    assert_rc "claude + OAuth -> 0" 0;            assert_silent "claude + OAuth prints no annotation"
run_case claude true true;     assert_rc "claude + both -> 0" 0;             assert_silent "claude + both prints no annotation"
run_case claude false true;    assert_rc "claude + key only -> 0" 0;         assert_has "key only -> notice" '^::notice::.*AI review and self-fix are skipped'
run_case claude false false;   assert_rc "claude + neither -> 1" 1;          assert_has "neither -> error names both secrets" '^::error::.*CLAUDE_CODE_OAUTH_TOKEN.*ANTHROPIC_API_KEY'
run_case claude '' '';         assert_rc "empty flags count as absent -> 1" 1
run_case opencode false false; assert_rc "opencode needs no Claude credential -> 0" 0; assert_has "opencode without OAuth -> notice" '^::notice::.*AI review and self-fix are skipped'
run_case '' true true;         assert_rc "missing AGENT -> 2" 2
```

`assert_silent` fails when `OUT` contains `::`. `assert_has` uses `grep -Eq` on `OUT`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-check-claude-credentials-tests.sh`
Expected: FAIL, the script does not exist.

- [ ] **Step 3: Implement the script**

Header comment documents env and exit codes and cites #714. Exact messages:

- error: `::error::No Claude credential: set CLAUDE_CODE_OAUTH_TOKEN (subscription) or ANTHROPIC_API_KEY (API credit, implement only) and forward it in the caller's secrets: block. See docs/CONSUMER-SETUP.md.`
- notice, for every exit-0 case without an OAuth token: `::notice::No CLAUDE_CODE_OAUTH_TOKEN: AI review and self-fix are skipped, the PR goes to a human (#714).`

- [ ] **Step 4: Verify**

Run: `bash tests/run-check-claude-credentials-tests.sh && shellcheck -x -e SC1091 scripts/check-claude-credentials.sh tests/run-check-claude-credentials-tests.sh`
Expected: all pass, no findings.

- [ ] **Step 5: Commit**

```bash
git add scripts/check-claude-credentials.sh tests/run-check-claude-credentials-tests.sh
git commit -m "feat(implement): add a pre-flight check for Claude credentials (#714)"
```

### Task 2: Make the token optional in the implement workflow

**Files:** `.github/workflows/agent-implement.yml`, `.github/workflows/claude-implement.yml`, `.github/workflows/agent-implement.test.yml`, `tests/run-oauth-optional-workflow-tests.sh`

- Create: `tests/run-oauth-optional-workflow-tests.sh`
- Modify: `.github/workflows/agent-implement.yml`
- Modify: `.github/workflows/claude-implement.yml`
- Modify: `.github/workflows/agent-implement.test.yml`

**Interfaces:**
- Consumes: Task 1's script.
- Produces: implement-job output `has-oauth-token` (`"true"` / `"false"`), used by Task 3. The test file's `check_implement` function, next to which Task 4 adds `check_review`.

- [ ] **Step 1: Write the failing structure test**

Same shape as `tests/run-api-key-billing-tests.sh`: a Python checker that prints one problem per line, a clean run against the shipped files, then mutations that assert the delta. `check_implement <agent-implement.yml> <claude-implement.yml>` reports:

| Requirement | Problem line starts with |
|---|---|
| both files declare `CLAUDE_CODE_OAUTH_TOKEN` with `required: false` | `<file>: CLAUDE_CODE_OAUTH_TOKEN must be required: false` |
| step `Detect OAuth token`, id `oauth_token`, no `if`, `env.HAS_OAUTH_TOKEN` equal to the presence expression | `Detect OAuth token:` |
| step order `Classify billing` < `Detect API key` < `Detect OAuth token` < `Check Claude credentials` < `Mark the agent step reached` | `implement: step order` |
| `Check Claude credentials` runs `check-claude-credentials.sh`; its `if` contains `!inputs.stub-claude`, `steps.pause_gate.outputs.paused != 'true'` and `steps.attempt_cap.outputs.proceed != 'false'` | `Check Claude credentials:` |
| implement output `has-oauth-token` is `${{ steps.oauth_token.outputs.has-oauth-token }}` | `implement: outputs.has-oauth-token` |
| the `if` of `ai_review_ai_merge` and of `ai_review_human_merge` contains `needs.implement.outputs.has-oauth-token == 'true'` | `<job>: if does not require has-oauth-token` |

Mutations, each expecting its problem line: `secret-required` (set `required: true`), `check-after-marker` (move `Check Claude credentials` behind the marker), `check-ignores-pause` (drop the pause clause), `presence-ignores-billing` (reduce the expression to the default secret), `review-ungated` (drop the clause from `ai_review_ai_merge`).

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-oauth-optional-workflow-tests.sh`
Expected: FAIL, the clean run lists every requirement.

- [ ] **Step 3: Edit `agent-implement.yml` and the shim**

- Secrets: `required: false` in both files. Description in `agent-implement.yml`: optional since #714; without it the implement step needs `ANTHROPIC_API_KEY`, and AI review, self-fix and AI merge are skipped. In the `ANTHROPIC_API_KEY` description, replace the "Review and self-fix stay on" sentence with: they never use this key, and are skipped when no OAuth token is set.
- Move the whole `Detect API key` step, with its comment, to directly after `Classify billing`.
- Add after it:

```yaml
      - name: Detect OAuth token
        # #714: true when the token this run would use is set. classify-billing.sh
        # answers team/personal only when that secret is set, so its answer
        # stands in for them. Skipped classify (stub mode) → the default secret.
        id: oauth_token
        env:
          HAS_OAUTH_TOKEN: ${{ steps.billing.outputs.billing == 'team' || steps.billing.outputs.billing == 'personal' || secrets.CLAUDE_CODE_OAUTH_TOKEN != '' }}
        run: printf 'has-oauth-token=%s\n' "$HAS_OAUTH_TOKEN" >> "$GITHUB_OUTPUT"

      - name: Check Claude credentials
        # #714: before "Mark the agent step reached", so implement_prefail
        # reports a missing credential and the run costs no attempt. A paused or
        # capped run must stay green.
        if: ${{ !inputs.stub-claude && steps.attempt_cap.outputs.proceed != 'false' && steps.pause_gate.outputs.paused != 'true' }}
        env:
          AGENT: ${{ steps.classify_agent.outputs.agent }}
          HAS_OAUTH_TOKEN: ${{ steps.oauth_token.outputs.has-oauth-token }}
          HAS_API_KEY: ${{ steps.api_key.outputs.has-api-key }}
        run: bash .claude-pipeline/scripts/check-claude-credentials.sh
```

- Implement job outputs, directly under `has-api-key` (above the "Evidence" comment): `has-oauth-token: ${{ steps.oauth_token.outputs.has-oauth-token }}`.
- Both review jobs: append `&& needs.implement.outputs.has-oauth-token == 'true'` to the job `if`, with a comment: without a token the PR stays a draft for a human (#714). Leave the gate jobs alone, they already need the review job's `success`.
- If #713 has landed and `Run Claude Code`'s `if` contains `subscription-fallback == 'true'`, tighten that clause to `(steps.claude_sdk_run.outputs.subscription-fallback == 'true' && steps.oauth_token.outputs.has-oauth-token == 'true')`. Otherwise there is nothing to do.

- [ ] **Step 4: Add the Layer-2 cases**

In `agent-implement.test.yml`, copy `call-human-merge-approve` to `call-no-oauth-human-merge` (issue 9023) and `call-ai-merge-approve-safe` to `call-no-oauth-ai-merge` (issue 9024). If a number is taken, use the next free one. Their `secrets:` block holds only `ANTHROPIC_API_KEY: not-used-by-stub`. One verify job per call asserts:

```bash
[[ "$OUTCOME" == "success" ]] || { echo "::error::outcome=$OUTCOME (want success)"; exit 1; }
[[ -z "$READY" ]]     || { echo "::error::ready-attempted=$READY (want empty: no gate may run)"; exit 1; }
[[ -z "$ATTEMPTED" ]] || { echo "::error::merge-attempted=$ATTEMPTED (want empty: no gate may run)"; exit 1; }
```

`OUTCOME` is `outputs.outcome`. The human-merge job reads `ai-review-human-merge-ready-attempted` and `ai-review-human-merge-merge-attempted`. The AI-merge job reads `ai-review-ai-merge-merge-attempted` and has no `READY` line.

- [ ] **Step 5: Verify**

Run: `bash tests/run-oauth-optional-workflow-tests.sh && bash tests/run-api-key-billing-tests.sh && bash tests/run-billing-label-workflow-tests.sh && bash tests/run-script-tests.sh && actionlint`
Expected: all pass, no actionlint findings. The Layer-2 workflow runs on the PR.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/agent-implement.yml .github/workflows/claude-implement.yml .github/workflows/agent-implement.test.yml tests/run-oauth-optional-workflow-tests.sh
git commit -m "feat(implement): make CLAUDE_CODE_OAUTH_TOKEN optional (#714)"
```

### Task 3: Say in the run report that review was skipped

**Files:** `scripts/post-run-report.sh`, `.github/workflows/agent-implement.yml`, `tests/run-script-tests.sh`, `tests/run-run-report-golden-tests.sh`

- Modify: `scripts/post-run-report.sh`
- Modify: `.github/workflows/agent-implement.yml`
- Modify: `tests/run-script-tests.sh`
- Modify: `tests/run-run-report-golden-tests.sh`

**Interfaces:**
- Consumes: `needs.implement.outputs.has-oauth-token` from Task 2.
- Produces: env `REVIEW_SKIPPED_NO_OAUTH` of `post-run-report.sh` (`"true"` or anything else).

- [ ] **Step 1: Write the failing tests**

In `tests/run-script-tests.sh`, after the `billing_report` cases (#751):

```bash
# #714: a key-only repo's skipped AI review is named on the issue.
skip714='**AI review was skipped: no `CLAUDE_CODE_OAUTH_TOKEN` is configured.**'
out="$(billing_report env AGENT=claude HAS_API_KEY=true PR_PRESENT=true REVIEW_SKIPPED_NO_OAUTH=true)"
assert_contains "$out" "$skip714" "review skipped + PR → the report says so (#714)"
out="$(billing_report env AGENT=claude HAS_API_KEY=true PR_PRESENT=true REVIEW_SKIPPED_NO_OAUTH=false)"
assert_not_contains "$out" "$skip714" "review not skipped → no note (#714)"
out="$(billing_report env AGENT=claude HAS_API_KEY=true PR_PRESENT=false REVIEW_SKIPPED_NO_OAUTH=true)"
assert_not_contains "$out" "$skip714" "no PR → no note (#714)"
out="$(billing_report env AGENT=claude HAS_API_KEY=true PR_PRESENT=true REVIEW_SKIPPED_NO_OAUTH=true RESULT_FILE="$FIXTURES/result-max-turns.json")"
assert_not_contains "$out" "$skip714" "failed run → no note (#714)"
```

Add `# shellcheck disable=SC2016` with a reason above the literal. In the wiring loop of `tests/run-run-report-golden-tests.sh`, add:

```bash
  'REVIEW_SKIPPED_NO_OAUTH: ${{ needs.implement.outputs.has-oauth-token == '"'false'"' && (needs.implement.outputs.ai-review-ai-merge-enabled == '"'true'"' || needs.implement.outputs.ai-review-human-merge-enabled == '"'true'"') }}' \
```

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/run-script-tests.sh; bash tests/run-run-report-golden-tests.sh`
Expected: the first note case and the wiring case fail.

- [ ] **Step 3: Implement**

`post-run-report.sh`: document and default the variable next to `HAS_API_KEY`. Build `REVIEW_SKIPPED_BLOCK` after `IS_ERROR` and `SUBTYPE` are read. It is non-empty only when the variable is `true`, `PR_PRESENT` is `true`, `IS_ERROR` is not `true` and `SUBTYPE` does not start with `error_`. Same leading and trailing newline as `CHECKS_BLOCKED_BLOCK`, appended to the same template line after `PERMISSION_FIX_BLOCK`. Exact text:

```text
> [!NOTE]
> **AI review was skipped: no `CLAUDE_CODE_OAUTH_TOKEN` is configured.**
> Review and self-fix run on the subscription only, never on the API key. The
> PR stays a draft: review it, mark it ready and merge it yourself.
```

It adds no label. In `agent-implement.yml`, add the wiring line from Step 1 to the `Post run report` env, below `HAS_API_KEY`.

- [ ] **Step 4: Verify**

Run: `bash tests/run-script-tests.sh && bash tests/run-run-report-golden-tests.sh && shellcheck -x -e SC1091 scripts/post-run-report.sh && actionlint`
Expected: pass, and `git diff --stat` shows no golden fixture changed.

- [ ] **Step 5: Commit**

```bash
git add scripts/post-run-report.sh .github/workflows/agent-implement.yml tests/run-script-tests.sh tests/run-run-report-golden-tests.sh
git commit -m "feat(report): name an AI review skipped for want of an OAuth token (#714)"
```

### Task 4: Refuse a review-only run without a token

**Files:** `.github/workflows/agent-review.yml`, `.github/workflows/agent-review.test.yml`, `tests/run-oauth-optional-workflow-tests.sh`

- Modify: `.github/workflows/agent-review.yml`
- Modify: `.github/workflows/agent-review.test.yml`
- Modify: `tests/run-oauth-optional-workflow-tests.sh`

**Interfaces:**
- Consumes: the test file from Task 2 and the presence expression.
- Produces: step output `steps.oauth_token.outputs.has-oauth-token` in job `review`.

- [ ] **Step 1: Write the failing structure test**

Add `check_review <agent-review.yml>`: the secret is `required: false`; `Detect OAuth token` (id `oauth_token`, no `if`, the presence expression) follows `Classify billing`; `Report a missing OAuth token` exists and its `if` contains `steps.oauth_token.outputs.has-oauth-token != 'true'`; and the `if` of each of `Install Claude Code CLI`, `Set up subprocess isolation`, `Decide subprocess env scrub`, `Run agent review` and `Stub agent review (test mode)` contains `steps.oauth_token.outputs.has-oauth-token == 'true'`. Problem line for the last group: `review: step '<name>' does not require has-oauth-token`. Mutation `review-step-ungated` drops the clause from `Run agent review`.

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-oauth-optional-workflow-tests.sh`
Expected: the `agent-review.yml` clean run fails, the Task 2 cases still pass.

- [ ] **Step 3: Edit `agent-review.yml`**

- Secret: `required: false`; description says a run without it reviews nothing and reports why.
- Add `Detect OAuth token` (as in Task 2) after `Classify billing`, then:

```yaml
      - name: Report a missing OAuth token
        # #714: ends green like the other refusals. The verdict stays empty, so
        # neither gate job runs.
        if: |
          steps.find_pr.outputs.found == 'true'
          && steps.exists.outputs.exists == 'false'
          && steps.self_mod_guard.outputs.blocked != 'true'
          && steps.oauth_token.outputs.has-oauth-token != 'true'
        env:
          PR_NUMBER: ${{ steps.find_pr.outputs.pr-number }}
        run: |
          msg="No CLAUDE_CODE_OAUTH_TOKEN is configured, so PR #$PR_NUMBER was not reviewed. The API key never pays for reviews (#714)."
          printf '::error::%s\n' "$msg"
          printf '%s\n' "$msg" >> "$GITHUB_STEP_SUMMARY"
```

- Append `&& steps.oauth_token.outputs.has-oauth-token == 'true'` to the five steps listed in Step 1.

- [ ] **Step 4: Add the Layer-2 case**

In `agent-review.test.yml`, copy `call-approve` to `call-no-oauth` (`pr-number: 9107`, and `"number":9107` in the JSON) and remove its `secrets:` block. The verify job asserts `lane == human-merge`, and that `verdict`, `ready-attempted` and `merge-attempted` are all empty.

- [ ] **Step 5: Verify**

Run: `bash tests/run-oauth-optional-workflow-tests.sh && bash tests/run-script-tests.sh && actionlint`
Expected: all pass.

- [ ] **Step 6: Commit**

```bash
git add .github/workflows/agent-review.yml .github/workflows/agent-review.test.yml tests/run-oauth-optional-workflow-tests.sh
git commit -m "feat(review): refuse a review-only run without an OAuth token (#714)"
```

### Task 5: Grade key-only repos in the integration report

**Files:** `scripts/lib/integration-status.sh`, `tests/run-integration-status-tests.sh`, `commands/integration.md`

- Modify: `scripts/lib/integration-status.sh`
- Modify: `tests/run-integration-status-tests.sh`
- Modify: `commands/integration.md`

**Interfaces:**
- Produces: finding codes `claude-api-key-only` and `claude-credential-missing`, both `degraded`. `auth-secret-missing` stays `broken`.

- [ ] **Step 1: Write the failing tests**

New section. A helper `auth_finding <agent> <secrets_set-json> <secrets_forwarded-json>` takes the `freaxnx01/rules-no-key` record from `$FIXTURE`, sets those three fields plus `instructions.rules = {count: 0, opencode_instructions: null}`, pipes it through `grade` and prints `<verdict> <code>:<severity>` with the finding codes joined by spaces. That record is healthy, so only the credential finding can appear.

```bash
section "Claude credentials (#714)"
assert_eq "$(auth_finding claude '["ANTHROPIC_API_KEY"]' '["ANTHROPIC_API_KEY"]')" "degraded claude-api-key-only:degraded" "API key set and forwarded → key-only"
assert_eq "$(auth_finding claude '["ANTHROPIC_API_KEY"]' '["*"]')" "degraded claude-api-key-only:degraded" "secrets: inherit forwards the key"
assert_eq "$(auth_finding claude '["ANTHROPIC_API_KEY"]' '["CLAUDE_CODE_OAUTH_TOKEN"]')" "broken auth-secret-missing:broken" "API key not forwarded → broken"
assert_eq "$(auth_finding claude '[]' '["*"]')" "broken auth-secret-missing:broken" "neither credential → broken"
assert_eq "$(auth_finding opencode '["OPENROUTER_API_KEY"]' '["OPENROUTER_API_KEY"]')" "degraded claude-credential-missing:degraded" "opencode with its own key still runs"
assert_eq "$(auth_finding claude '["ANTHROPIC_API_KEY","CLAUDE_CODE_OAUTH_TOKEN"]' '["*"]')" "healthy " "both credentials → no finding"
```

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/run-integration-status-tests.sh`
Expected: the key-only and opencode cases fail.

- [ ] **Step 3: Implement**

In `GRADE_JQ`, add `def usable(r; $name)`: true when `$name` is in `r.secrets_set` and `r.workflow.secrets_forwarded` contains it or `"*"`. Replace the `auth-secret-missing` block with this ladder (`index` returns `0` for the first entry, which jq treats as true):

1. `CLAUDE_CODE_OAUTH_TOKEN` in `secrets_set` → `empty`.
2. `usable(r; "ANTHROPIC_API_KEY")` → `claude-api-key-only`, degraded: `only ANTHROPIC_API_KEY is set: implement runs on API credit, but AI review, self-fix and AI merge are skipped and PRs stay drafts for a human`
3. `ANTHROPIC_API_KEY` in `secrets_set` → `auth-secret-missing`, broken: `CLAUDE_CODE_OAUTH_TOKEN is not set, and ANTHROPIC_API_KEY is set but not forwarded in secrets:, so Claude runs have no credential`
4. `$w.agent == "opencode"` and `usable(r; "OPENROUTER_API_KEY")` → `claude-credential-missing`, degraded: `no Claude credential is set: opencode runs, but AI review is skipped and a per-issue agent:claude label fails before the agent starts`
5. Otherwise → `auth-secret-missing`, broken: `neither CLAUDE_CODE_OAUTH_TOKEN nor ANTHROPIC_API_KEY is set on the repo`

`GRADE_JQ` is a single-quoted shell string: no apostrophes in it. Add no lines to the file's header block, because `--help` prints a fixed line range.

In `commands/integration.md`, add both new codes to the findings section, one short bullet each, and correct its count of silent failure modes if the bullets fall under that list.

- [ ] **Step 4: Verify**

Run: `bash tests/run-integration-status-tests.sh && shellcheck -x -e SC1091 scripts/lib/integration-status.sh tests/run-integration-status-tests.sh`
Expected: all pass, no findings.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/integration-status.sh tests/run-integration-status-tests.sh commands/integration.md
git commit -m "feat(integration): grade API-key-only repos as degraded, not broken (#714)"
```

### Task 6: Docs, onboarding text and the full suite

**Files:** `docs/DECISIONS.md`, `docs/CONSUMER-SETUP.md`, `scripts/onboard-consumer.sh`, `CHANGELOG.md`

- Modify: `docs/DECISIONS.md`
- Modify: `docs/CONSUMER-SETUP.md`
- Modify: `scripts/onboard-consumer.sh`
- Modify: `CHANGELOG.md`

- [ ] **Step 1: Amend ADR-001 §4 "Auth model"**

Append, leaving the original text: `**Amendment (2026-12-22, #714):** CLAUDE_CODE_OAUTH_TOKEN is now required: false. A Claude run needs it or ANTHROPIC_API_KEY, and check-claude-credentials.sh fails the run before the agent starts when both are missing. Review and self-fix still authenticate with the OAuth token only. Without one they are skipped, the PR stays a draft for a human, and nothing is AI-merged. The API key never pays for them, because the claude CLI is not covered by the included API credit (#752).` Put identifiers in code spans.

- [ ] **Step 2: Update `docs/CONSUMER-SETUP.md`**

- §1 "Add the auth secret": the OAuth token is the default and is needed for AI review, self-fix and AI merge. A repo may run on `ANTHROPIC_API_KEY` alone.
- In the `ANTHROPIC_API_KEY` section, replace the bullet that ends "so one is still required" and add a subsection `Running on the API key alone`: what is skipped; the PR stays a draft; the note in the run report; onboard with `scripts/onboard-consumer.sh --no-secret` and set the key with `gh secret set`; leave the `ai-review-*` flows off; and the pinned release must contain #714, because an older one still declares the OAuth secret required and the run dies at `startup_failure`.
- In the "Drop in" list, `CLAUDE_CODE_OAUTH_TOKEN` becomes "or `ANTHROPIC_API_KEY` alone, without AI review".

- [ ] **Step 3: Update `scripts/onboard-consumer.sh`**

Text only, no behaviour change and no added lines in the header: the `--no-secret` help reads `Skip setting CLAUDE_CODE_OAUTH_TOKEN (already set, or API key only).`

- [ ] **Step 4: Changelog**

Create `## [Unreleased]` above the newest release if it is missing. Under `### Changed`: `- **pipeline:** CLAUDE_CODE_OAUTH_TOKEN is optional. A repo with only ANTHROPIC_API_KEY runs implement on API credit; AI review, self-fix and AI merge are skipped and the draft PR goes to a human. A Claude run with neither credential fails before the agent starts (#714).` Put the secret names in code spans.

- [ ] **Step 5: Verify everything**

Run: `just lint && bash tests/run-all.sh`
Expected: exit 0, no failures.

- [ ] **Step 6: Commit**

```bash
git add docs/DECISIONS.md docs/CONSUMER-SETUP.md scripts/onboard-consumer.sh CHANGELOG.md
git commit -m "docs: document running the pipeline on the API key alone (#714)"
```
