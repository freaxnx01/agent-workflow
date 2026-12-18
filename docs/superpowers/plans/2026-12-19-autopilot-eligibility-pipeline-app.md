# Autopilot eligibility requires the pipeline App — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `repo_eligible` refuses a repo whose `agent.yml` cannot have the pipeline's own PR authored by the pipeline App. The refused cases are: the App secrets are not forwarded, or no allowlist names an App bot.

**Architecture:** Two pure text helpers go into `scripts/lib/autopilot-eligible.sh`. Both work on the `agent.yml` text that `repo_eligible` already fetches. A new check runs right after the `ai-review-ai-merge` check and makes no extra API call. Layer-1 fixture tests go through the existing `gh` mock.

**Tech Stack:** Bash 5 (`set -euo pipefail`), grep/awk, the `tests/mocks/gh` fixture mock, shellcheck.

**Spec:** `docs/superpowers/specs/2026-12-19-autopilot-eligibility-pipeline-app-design.md`

## Global Constraints

- Reason prefix, verbatim: `no pipeline App — checks cannot run unattended`
- Secrets reason, verbatim: `no pipeline App — checks cannot run unattended (agent.yml does not forward PIPELINE_APP_ID and PIPELINE_APP_PRIVATE_KEY)`
- Allowlist reason, verbatim: `no pipeline App — checks cannot run unattended (agent.yml has no pipeline-author-allowlist naming the App bot)`
- No new `gh` call. The check runs on `$yaml` only.
- `secrets: inherit` counts as forwarding, the same rule as `scripts/lib/integration-status.sh:310-320`.
- Default logins that do NOT count as an App bot: `github-actions[bot]`, `app/github-actions`.
- `shellcheck -x -e SC1091` clean. Every new script line follows the repo's bash conventions (quote everything, `[[ ]]`, `printf`).

## Review Focus

- The allowlist is a `|` block scalar spanning several lines (`docs/CONSUMER-SETUP.md:442`). Expect eligible when any line holds a non-default login. Pinned in Task 1 (`agent-yml-app-inherit-block.yml`).
- The secret lines are commented out (`# PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}`). Expect refused. Pinned in Task 1 (`agent-yml-app-commented.yml`).
- Only `PIPELINE_APP_ID` is forwarded. Expect refused. Pinned in Task 1 (`agent-yml-app-id-only.yml`).
- The allowlist names only the default, quoted: `pipeline-author-allowlist: 'github-actions[bot]'`. Expect refused. Pinned in Task 1 (`agent-yml-allowlist-default.yml`).
- A different key ends in the same text (e.g. `my-pipeline-author-allowlist:`). The key match must be anchored to start-of-line plus indentation. The block-scalar fixture pins this indirectly. The builder should anchor with `^[[:space:]]*pipeline-author-allowlist:`.

---

### Task 1: The pipeline-App eligibility gate

**Files:** `scripts/lib/autopilot-eligible.sh`, `tests/run-autopilot-eligible-tests.sh`, `tests/fixtures/autopilot/agent-yml-good.yml`, `tests/fixtures/autopilot/agent-yml-app-explicit.yml`, `tests/fixtures/autopilot/agent-yml-app-inherit-block.yml`, `tests/fixtures/autopilot/agent-yml-no-app.yml`, `tests/fixtures/autopilot/agent-yml-app-id-only.yml`, `tests/fixtures/autopilot/agent-yml-app-commented.yml`, `tests/fixtures/autopilot/agent-yml-no-allowlist.yml`, `tests/fixtures/autopilot/agent-yml-allowlist-default.yml`

**Interfaces:**
- Produces: `agent_yml_forwards_app_secrets <yaml-text>` returns 0 or 1 and prints nothing.
- Produces: `agent_yml_allowlists_app_bot <yaml-text>` returns 0 or 1 and prints nothing.
- Unchanged: `repo_eligible <owner/repo> <gate>`. It keeps its signature and stdout reason contract.

- [ ] **Step 1: Add the fixtures**

Every new fixture is `agent-yml-good.yml`'s shape, with `ai-review-ai-merge: true` under `with:`. They differ as follows:

| Fixture | secrets | allowlist |
|---|---|---|
| `agent-yml-good.yml` (modify) | `secrets: inherit` (as today) | add `pipeline-author-allowlist: freaxnx01-pipeline[bot]` under `with:` |
| `agent-yml-app-explicit.yml` | mapping with `CLAUDE_CODE_OAUTH_TOKEN`, `PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}`, `PIPELINE_APP_PRIVATE_KEY: ${{ secrets.PIPELINE_APP_PRIVATE_KEY }}` | `pipeline-author-allowlist: my-app[bot]` |
| `agent-yml-app-inherit-block.yml` | `secrets: inherit` | `pipeline-author-allowlist: \|` then two more-indented lines `github-actions[bot]` and `app/my-app`, then a following key `runner-labels: '["ubuntu-latest"]'` |
| `agent-yml-no-app.yml` | mapping with only `CLAUDE_CODE_OAUTH_TOKEN` | `pipeline-author-allowlist: my-app[bot]` |
| `agent-yml-app-id-only.yml` | mapping with `CLAUDE_CODE_OAUTH_TOKEN`, `PIPELINE_APP_ID` | `pipeline-author-allowlist: my-app[bot]` |
| `agent-yml-app-commented.yml` | mapping with `CLAUDE_CODE_OAUTH_TOKEN`, then both App lines prefixed `# ` | `pipeline-author-allowlist: my-app[bot]` |
| `agent-yml-no-allowlist.yml` | explicit mapping as in `app-explicit` | none |
| `agent-yml-allowlist-default.yml` | explicit mapping as in `app-explicit` | `pipeline-author-allowlist: 'github-actions[bot]'` |

- [ ] **Step 2: Write the failing tests**

Add a section `pipeline App forwarded (#508)` to `tests/run-autopilot-eligible-tests.sh`, before the summary block. Use the existing `write_map <agent_yml> <runs> <dest>` helper with `$FIX/runs-one.json`. The cases are:

```bash
# eligible cases
for f in agent-yml-app-explicit agent-yml-app-inherit-block; do
  write_map "$FIX/$f.yml" "$FIX/runs-one.json" "$TMPDIR_T/$f.map"
  rc=0
  reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/$f.map" repo_eligible o/r ci.yml)" || rc=$?
  assert_eq "$f is eligible" "0" "$rc"
done

# refused: secrets
for f in agent-yml-no-app agent-yml-app-id-only agent-yml-app-commented; do
  write_map "$FIX/$f.yml" "$FIX/runs-one.json" "$TMPDIR_T/$f.map"
  rc=0
  reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/$f.map" repo_eligible o/r ci.yml)" || rc=$?
  assert_eq "$f returns 1" "1" "$rc"
  assert_eq "$f names the unforwarded secrets" \
    "no pipeline App — checks cannot run unattended (agent.yml does not forward PIPELINE_APP_ID and PIPELINE_APP_PRIVATE_KEY)" "$reason"
done

# refused: allowlist
for f in agent-yml-no-allowlist agent-yml-allowlist-default; do
  write_map "$FIX/$f.yml" "$FIX/runs-one.json" "$TMPDIR_T/$f.map"
  rc=0
  reason="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/$f.map" repo_eligible o/r ci.yml)" || rc=$?
  assert_eq "$f returns 1" "1" "$rc"
  assert_eq "$f names the missing allowlist" \
    "no pipeline App — checks cannot run unattended (agent.yml has no pipeline-author-allowlist naming the App bot)" "$reason"
done
```

Also add one assertion that the refusal makes no further API call: after the `agent-yml-no-app` case, `grep -c 'protection' "$GH_MOCK_LOG"` is unchanged from its value before that case.

- [ ] **Step 3: Run the tests and watch them fail**

Run: `bash tests/run-autopilot-eligible-tests.sh`
Expected: FAIL. The five refused cases return 0 with an `eligible (...)` reason.

- [ ] **Step 4: Implement the helpers and the gate in `scripts/lib/autopilot-eligible.sh`**

- `agent_yml_forwards_app_secrets`:
  - Return 0 if a line matches `^[[:space:]]*secrets:[[:space:]]*inherit[[:space:]]*(#|$)`.
  - Otherwise return 0 only if both of these lines exist:
    - `^[[:space:]]*PIPELINE_APP_ID:[[:space:]]*\$\{\{[[:space:]]*secrets\.[A-Za-z0-9_]+[[:space:]]*\}\}`
    - the same pattern with `PIPELINE_APP_PRIVATE_KEY`.
  - Comment lines cannot match, because the patterns are anchored to indentation then the key.
- `agent_yml_allowlists_app_bot`:
  - Use awk to collect the value of the first `^[[:space:]]*pipeline-author-allowlist:` line.
  - If the inline value is `|`, `>`, or one of those followed by a chomping indicator (`|-`, `>+`, ...), take the following lines indented deeper than the key, until the first line that is not.
  - Strip `#` comments and surrounding `'`/`"` quotes, then split on whitespace.
  - Return 0 if any entry is non-empty and is neither `github-actions[bot]` nor `app/github-actions`.
- In `repo_eligible`, directly after the `ai-review-ai-merge` check, print the secrets reason and `return 1` when the first helper fails. Then print the allowlist reason and `return 1` when the second fails. Use the verbatim strings from Global Constraints.
- Update the header comment from "Two conditions, both required" to three. Describe condition 3 and say why it exists (#508: a PR authored by `github-actions[bot]` holds its required checks at `action_required`, so gate 5 never passes).

- [ ] **Step 5: Run the tests and watch them pass**

Run: `bash tests/run-autopilot-eligible-tests.sh && bash tests/run-autopilot-driver-tests.sh && bash tests/run-integration-status-tests.sh`
Expected: all three suites print `failed: 0` and exit 0.

- [ ] **Step 6: Lint**

Run: `shellcheck -x -e SC1091 scripts/lib/autopilot-eligible.sh tests/run-autopilot-eligible-tests.sh`
Expected: no output, exit 0.

- [ ] **Step 7: Commit**

```bash
git add scripts/lib/autopilot-eligible.sh tests/run-autopilot-eligible-tests.sh tests/fixtures/autopilot/agent-yml-*.yml
git commit -m "fix(autopilot): require the pipeline App for unattended eligibility (#508)"
```

### Task 2: Document the new skip reason

**Files:** `docs/AUTOPILOT.md`

**Interfaces:**
- Consumes: the two reason strings from Task 1.

- [ ] **Step 1: Update the `skipped (<reason>)` row**

In the outcome table in `docs/AUTOPILOT.md`, the row starts `` | `skipped (<reason>)` | ``. Add the new gate to its list of `agent.yml` eligibility gates, after "`ai-review-ai-merge` not set": "the pipeline App not wired (`no pipeline App — checks cannot run unattended (...)`: the App secrets are not forwarded, or no `pipeline-author-allowlist` names the App bot — see `docs/PIPELINE-APP-SETUP.md`)".

- [ ] **Step 2: Verify**

Run: `grep -c 'no pipeline App — checks cannot run unattended' docs/AUTOPILOT.md`
Expected: `1` or more.

- [ ] **Step 3: Commit**

```bash
git add docs/AUTOPILOT.md
git commit -m "docs(autopilot): list the pipeline-App eligibility gate (#508)"
```
