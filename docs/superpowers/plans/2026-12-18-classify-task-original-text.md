# classify-task: heuristic over the original issue text only — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `scripts/classify-task.sh` runs its keyword heuristic over the title plus the body above the first enrich-owned heading, so an inlined plan can no longer change the chosen model (#333).

**Architecture:** Reuse `enrich_body_strip_markdown` from `scripts/lib/enrich-body.sh` (already used by `/enrich` to cut a previous enrichment). Pipe `ISSUE_BODY` through it into a local `heuristic_text` and grep that. `ISSUE_BODY` itself is untouched.

**Tech Stack:** Bash 5 (`set -euo pipefail`, `IFS=$'\n\t'`), python3 (inside the existing lib), Layer-1 tests in `tests/run-script-tests.sh`.

**Spec:** [`docs/superpowers/specs/2026-12-18-classify-task-original-text-design.md`](../specs/2026-12-18-classify-task-original-text-design.md)

## Global Constraints

- Enrich-owned headings are exactly those in `enrich_body_strip_markdown` (`Acceptance Criteria`, `Assumptions`, `Consequences`, `Implementation Plan`, `Spec`, `Spec & Implementation Plan`). Do not duplicate the list in `classify-task.sh`.
- `reason=` strings stay byte-identical: `heuristic: default`, `heuristic: trivial-edit keywords`, `heuristic: refactor/architecture keywords`.
- Do not modify `ISSUE_BODY`, `classify-turns.sh`, `export-issue-context.sh`, `scripts/lib/forge.sh`, or any workflow file.
- Keyword regexes are unchanged.
- No CHANGELOG edit (git-cliff generates it from the commit).
- Must pass `shellcheck -x -e SC1091` and the full `tests/run-all.sh`.

## Review Focus

- A body with no enrich-owned heading (un-enriched issue) must classify exactly as before — existing heuristic tests cover this; none may change.
- A keyword in the **title** (first line of `ISSUE_BODY`) must still fire even when the body below is enriched.
- An `## Implementation Plan` line inside a fenced code block in the original description must not cut the text early.
- CRLF bodies (GitHub web editor) must still cut at the heading — the lib handles `\r\n`; one test pins the wiring.
- A body that is *only* enrichment (empty original description) yields just the title — must fall to `heuristic: default`, not error.

---

### Task 1: Heuristic reads only the original issue text

**Files:** `scripts/classify-task.sh`, `tests/run-script-tests.sh`

- Modify: `scripts/classify-task.sh:19-28` (header comment, stage 2), `:76-77` (source the lib), `:222,225` (grep `heuristic_text`)
- Test: `tests/run-script-tests.sh` — new cases right after the existing `no match → default sonnet` case in the `classify-task` section

**Interfaces:**
- Consumes: `enrich_body_strip_markdown` — stdin → stdout filter from `scripts/lib/enrich-body.sh`; exits non-zero only if python3 fails.
- Produces: no new interface; `chosen:` / `reason=` output format unchanged.

- [ ] **Step 1: Write the failing tests**

Add to `tests/run-script-tests.sh` (`$CLASSIFY`, `assert_contains`, `assert_not_contains` already exist in that section):

```bash
# #333: enrichment inlines the plan into the body; only the author's text
# (title + description above the first enrich-owned heading) may pick the model.
enriched=$'Camera FOV wrong on resize\nDerive horizontal FOV from camera.aspect.\n\n## Implementation Plan\n\n## Global Constraints\n\n- **German UI throughout.** Swiss spelling (`ss`, never `ß`).\n'
out="$(ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='ai-implement' ISSUE_BODY="$enriched" bash "$CLASSIFY")"
assert_contains "$out" 'claude-sonnet-5 (heuristic: default)' "#333: 'spelling' in an inlined plan does not downgrade"

enriched=$'Add an export button\nUsers want CSV.\n\n## Assumptions\n\n- This should not become a refactor.\n'
out="$(ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='ai-implement' ISSUE_BODY="$enriched" bash "$CLASSIFY")"
assert_contains "$out" 'claude-sonnet-5 (heuristic: default)' "#333: 'refactor' in Assumptions does not escalate"

enriched=$'Docs fix\nFix typo in the README.\n\n## Acceptance Criteria\n\n- [ ] Architecture section untouched\n'
out="$(ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='ai-implement' ISSUE_BODY="$enriched" bash "$CLASSIFY")"
assert_contains "$out" 'claude-haiku-4-5 (heuristic: trivial-edit keywords)' "#333: keyword in the original description still fires"

enriched=$'Refactor the auth middleware\n\n## Implementation Plan\n\n### Task 1: add a test\n'
out="$(ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='ai-implement' ISSUE_BODY="$enriched" bash "$CLASSIFY")"
assert_contains "$out" 'claude-opus-5 (heuristic: refactor/architecture keywords)' "#333: keyword in the title still fires"

enriched=$'Add a hello.md file\n```\n## Implementation Plan\n```\nThen fix typo in it.\n\n## Spec\n\nrefactor\n'
out="$(ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='ai-implement' ISSUE_BODY="$enriched" bash "$CLASSIFY")"
assert_contains "$out" 'claude-haiku-4-5 (heuristic: trivial-edit keywords)' "#333: a fenced heading in the description is not a cut point"

enriched=$'Add a hello.md file\r\n\r\n## Implementation Plan\r\n\r\nrefactor\r\n'
out="$(ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='ai-implement' ISSUE_BODY="$enriched" bash "$CLASSIFY")"
assert_contains "$out" 'claude-sonnet-5 (heuristic: default)' "#333: CRLF body still cuts at the owned heading"

enriched=$'Add a hello.md file\n## Acceptance Criteria\n\n- [ ] rename nothing\n'
out="$(ISSUE_NUMBER=1 REPO=o/r ISSUE_LABELS='ai-implement' ISSUE_BODY="$enriched" bash "$CLASSIFY")"
assert_contains "$out" 'claude-sonnet-5 (heuristic: default)' "#333: body that is only enrichment falls to default"
```

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '#333|FAIL'`
Expected: the `does not downgrade`, `does not escalate`, `CRLF` and `only enrichment` cases FAIL (the title/description/fence cases may already pass).

- [ ] **Step 3: Implement in `scripts/classify-task.sh`**

- Source the lib directly under the `blocked-models.sh` source, same style:
  `# shellcheck source=scripts/lib/enrich-body.sh disable=SC1091` + `source "$HERE/lib/enrich-body.sh"`.
- In section 2, after `ISSUE_BODY` is resolved and before the `AGENT` check, add
  `heuristic_text="$(printf '%s' "$ISSUE_BODY" | enrich_body_strip_markdown)"` with a one-line comment citing #333.
- Change the two `printf '%s' "$ISSUE_BODY" | grep -qiE …` lines to read `"$heuristic_text"`.
- Header comment, stage 2: state the heuristic reads the title and the original description only — everything from the first enrich-owned heading down is the enrichment's prose, not a signal about the task (#333).

- [ ] **Step 4: Run tests and lint**

Run: `bash tests/run-script-tests.sh && bash tests/run-all.sh && shellcheck -x -e SC1091 scripts/classify-task.sh`
Expected: all pass, no shellcheck findings, no pre-existing classify-task case changed.

- [ ] **Step 5: Commit**

```bash
git add scripts/classify-task.sh tests/run-script-tests.sh
git commit -m "fix(triage): keep enrichment prose out of the model heuristic

Closes #333"
```
