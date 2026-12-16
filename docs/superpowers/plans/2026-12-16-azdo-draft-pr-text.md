# Azure DevOps draft PR title and description Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On Azure DevOps, the `ai-implement` draft PR gets a Conventional Commits title and a description built from the agent's closing message, instead of `Implement #N` / `Implements work item #N.`.

**Architecture:** A new pure Bash helper `scripts/lib/azdo-pr-text.sh` computes title and body from the work-item title, the PR's commit subjects and the imported result JSON. `open_draft_pr()` in `scripts/implement-azdo.sh` calls it and passes the result to the existing `forge_pr_create_draft`. The azdo branches of `scripts/build-agent-prompt.sh` ask the agent to shape its closing message as `## Summary` / `## Changes` / `## Testing`.

**Tech Stack:** Bash 5 (`set -euo pipefail`), `jq`, `python3` (character-accurate truncation), fixture-driven Layer-1 tests (`tests/run-*-tests.sh`, auto-discovered by `tests/run-all.sh`).

**Spec:** `docs/superpowers/specs/2026-12-16-azdo-draft-pr-text-design.md`

## Global Constraints

- Description cap: **4000 characters** total (Azure DevOps limit), counted in characters, not bytes.
- Title cap: **400 characters**, ending with `…` when cut.
- The only agent-authored text used is `.result` of the imported `RESULT_FILE`. Add no new handoff across the #591 agent boundary and commit no PR-body file.
- Strip control characters from all agent text and from the work-item title. Keep `\n` and `\t` in the body. In the title, collapse all whitespace to single spaces.
- Truncation marker, verbatim: `\n\n_[truncated; the full agent summary is in the pipeline log]_`
- Work-item line, verbatim: `Implements work item #<n>.`
- Conventional Commits regex, verbatim: `^(feat|fix|perf|refactor|docs|test|chore|ci|build|style|revert)(\([^)]+\))?!?: .+`
- Keep `--work-items <n>` and `--draft` on the `az repos pr create` call. Leave the GitHub path untouched.
- Every script keeps `set -euo pipefail` + `IFS=$'\n\t'`. Each lib file is sourced, not executed, and does not set shell options itself.
- Commit messages reference `(#821)`. Never write `Closes #821` in a commit.

## Review Focus

- **Multibyte text at the cut point** (umlauts, emoji in `.result`): the cut must count characters and never split a code point. Test: `azdo_pr_body_MultibyteAtCut_CountsCharacters` (Task 1).
- **Agent text starting with `-`** (for example a summary that opens with a bullet): `az` must not read it as an option. Test: `forge_pr_create_draft_DashLeadingBody_PassedAsValue` (Task 2), with the adapter switched to `--description=<body>`.
- **Control characters / newlines in the work-item title**: must not reach `--title` raw. Test: `azdo_pr_title_ControlCharsInTitle_Stripped` (Task 1).
- **Whitespace-only `.result`**: treated as empty, so the body is just the work-item line. Test: `azdo_pr_body_WhitespaceOnly_FallsBack` (Task 1).
- **Result exactly at the limit**: a body of exactly 4000 characters is not truncated, and one character more is. Tests: `azdo_pr_body_ExactlyAtCap_NotTruncated`, `azdo_pr_body_OneOverCap_Truncated` (Task 1).

---

### Task 1: Pure title/body helper

**Files:** `scripts/lib/azdo-pr-text.sh`, `tests/run-azdo-pr-text-tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces:
  - `azdo_pr_title <issue-number> <work-item-title>`. Reads commit subjects (oldest first, one per line) on stdin and prints the title on stdout, no trailing newline. Exit 0.
  - `azdo_pr_body <issue-number> <result-file>`. Prints the description on stdout. Exit 0 even when the file is missing, empty or not JSON.

- [ ] **Step 1: Write the failing tests** in `tests/run-azdo-pr-text-tests.sh`

Copy the harness header (PASS/FAIL counters, `section`, `pass`, `fail`, `assert_eq`; add `assert_contains`, `assert_not_contains` and `assert_le` (numeric `actual <= expected`) in the same style, the `TMP` + trap, the summary/exit footer) from `tests/run-azdo-plan-pointer-tests.sh`. Source `$ROOT/scripts/lib/azdo-pr-text.sh`. Write result fixtures with `jq -n --arg r "$text" '{result:$r}' > "$TMP/r.json"`. Cases (name → assertion):

```bash
# title
assert_eq "azdo_pr_title_CcWorkItemTitle_UsesIt" "fix(azdo): richer PR text" \
  "$(printf 'test: add failing test\nfeat: x\n' | azdo_pr_title 7 'fix(azdo): richer PR text')"
assert_eq "azdo_pr_title_PlainTitle_UsesFirstNonTestCcCommit" "feat(pr): build body" \
  "$(printf 'test: add failing test\nfeat(pr): build body\nfix: y\n' | azdo_pr_title 7 'Do the thing')"
assert_eq "azdo_pr_title_NoCcAnywhere_FallsBack" "Implement #7: Do the thing" \
  "$(printf 'mock agent change\n' | azdo_pr_title 7 'Do the thing')"
assert_eq "azdo_pr_title_EmptyTitleNoCommits_Bare" "Implement #7" \
  "$(printf '' | azdo_pr_title 7 '')"
assert_eq "azdo_pr_title_ControlCharsInTitle_Stripped" "Implement #7: Do the thing" \
  "$(printf '' | azdo_pr_title 7 $'Do\nthe\x07 thing')"
long="feat: $(printf 'a%.0s' {1..500})"
out="$(printf '' | azdo_pr_title 7 "$long")"
assert_eq "azdo_pr_title_Long_CutTo400" "400" "$(printf '%s' "$out" | python3 -c 'import sys;print(len(sys.stdin.read()))')"
assert_eq "azdo_pr_title_Long_EndsWithEllipsis" "…" "${out: -1}"

# body — body_for writes {result:<text>} and runs the helper
body_for() { jq -n --arg r "$1" '{result:$r}' > "$TMP/r.json"; azdo_pr_body 7 "$TMP/r.json"; }
chars() { python3 -c 'import sys;print(len(sys.stdin.buffer.read().decode("utf-8")))'; }
tail_line=$'\n\nImplements work item #7.'
marker=$'\n\n_[truncated; the full agent summary is in the pipeline log]_'
assert_eq "azdo_pr_body_Result_ThenWorkItemLine" $'## Summary\nDid it.\n\nImplements work item #7.' "$(body_for $'## Summary\nDid it.')"
assert_eq "azdo_pr_body_MissingFile_OneLiner" "Implements work item #7." "$(azdo_pr_body 7 "$TMP/nope.json")"
printf 'not json' > "$TMP/bad.json"
assert_eq "azdo_pr_body_NotJson_OneLiner" "Implements work item #7." "$(azdo_pr_body 7 "$TMP/bad.json")"
assert_eq "azdo_pr_body_WhitespaceOnly_FallsBack" "Implements work item #7." "$(body_for $'  \n\t ')"
assert_eq "azdo_pr_body_ControlCharsInResult_Stripped" $'abc\nd\n\nImplements work item #7.' "$(body_for $'a\x1bb\x7fc\nd')"
at_cap="$(printf 'x%.0s' $(seq 1 $(( 4000 - ${#tail_line} ))))"
out="$(body_for "$at_cap")"
assert_eq "azdo_pr_body_ExactlyAtCap_NotTruncated" "4000" "$(printf '%s' "$out" | chars)"
assert_not_contains "azdo_pr_body_ExactlyAtCap_NoMarker" "truncated;" "$out"
out="$(body_for "${at_cap}x")"
assert_le "azdo_pr_body_OneOverCap_Truncated: length" "4000" "$(printf '%s' "$out" | chars)"
assert_eq "azdo_pr_body_OneOverCap_Truncated: ends with marker + line" "${marker}${tail_line}" "${out: -$(( ${#marker} + ${#tail_line} ))}"
out="$(body_for "$(printf 'ä%.0s' $(seq 1 5000))")"
assert_le "azdo_pr_body_MultibyteAtCut_CountsCharacters: length" "4000" "$(printf '%s' "$out" | chars)"
assert_contains "azdo_pr_body_MultibyteAtCut_CountsCharacters: marker" "truncated;" "$out"
```

In the truncated case the order is: cut text, marker, blank line, work-item line. The work-item line always comes last and is never cut.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-azdo-pr-text-tests.sh`
Expected: FAIL. The lib file does not exist yet (the `source` fails).

- [ ] **Step 3: Implement `azdo_pr_title` and `azdo_pr_body` in `scripts/lib/azdo-pr-text.sh`**

Add a header comment naming #821 and the two caps and why they exist. Do the character-accurate work in one `python3 -c` per function (strip `[\x00-\x08\x0b-\x1f\x7f]` from the body and `[\x00-\x1f\x7f]` from the title, then collapse whitespace, cut, and assemble). Read `.result` with `jq -r '.result // empty'`, guarded with `2>/dev/null || true`, so a non-JSON file yields empty text. Pass the CC regex to python verbatim from Global Constraints.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-azdo-pr-text-tests.sh && shellcheck -x scripts/lib/azdo-pr-text.sh tests/run-azdo-pr-text-tests.sh`
Expected: all pass, `0 failed`, shellcheck silent.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/azdo-pr-text.sh tests/run-azdo-pr-text-tests.sh
git commit -m "feat(azdo): compute the draft PR title and description (#821)"
```

### Task 2: Use the helper when opening the draft PR

**Files:** `scripts/implement-azdo.sh`, `scripts/lib/forge.sh`, `tests/run-implement-azdo-tests.sh`, `tests/run-forge-adapter-tests.sh`

**Interfaces:**
- Consumes: `azdo_pr_title`, `azdo_pr_body` (Task 1).
- Produces: no new interface. `forge_pr_create_draft`'s signature is unchanged; its azdo branch now passes `--description=<body>` as a single argv element.

- [ ] **Step 1: Write the failing tests**

In `tests/run-implement-azdo-tests.sh`, under `section "one attempt"` after the existing `attempt_success` assertions. The `success` mock commits `mock agent change`, the fixture work-item title is `Do the thing`, and `result-success-cheap.json` has `.result` = `Added the requested hello.md file at the repo root.`:

```bash
assert_contains "attempt_success_PrTitle_FallsBackToWorkItemTitle" "--title Implement #7: Do the thing" "$AZLOG"
assert_contains "attempt_success_PrBody_CarriesAgentSummary" "--description=Added the requested hello.md file at the repo root." "$AZLOG"
assert_contains "attempt_success_PrBody_EndsWithWorkItemLine" "Implements work item #7." "$AZLOG"
assert_contains "attempt_success_PrStillLinked" "--work-items 7" "$AZLOG"
```

In `tests/run-forge-adapter-tests.sh`, next to the other azdo adapter cases, add `forge_pr_create_draft_DashLeadingBody_PassedAsValue`. Call `forge_pr_create_draft head main 'feat: t' '- first bullet' 7` against the az mock, then assert the logged argv contains `--description=- first bullet` and `--work-items 7`. Follow that file's existing az-mock setup for azdo cases.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-implement-azdo-tests.sh; bash tests/run-forge-adapter-tests.sh`
Expected: the new assertions FAIL (title is still `Implement #7`, description still uses the separate-argument form).

- [ ] **Step 3: Implement**

- `scripts/lib/forge.sh` azdo branch of `forge_pr_create_draft`: `args+=("--description=$body")` instead of `args+=(--description "$body")`, with a one-line comment saying why (agent text may start with `-`).
- `scripts/implement-azdo.sh`: source `scripts/lib/azdo-pr-text.sh` next to the other `source "$HERE/lib/…"` lines (with a `# shellcheck source=` comment). In `open_draft_pr()`, before the `forge_pr_create_draft` call:
  - read the title from `ISSUE_JSON` (`jq -r '.title // empty'`);
  - compute `pr_title` from `git log --reverse --format=%s "origin/$DEFAULT_BRANCH..HEAD" | azdo_pr_title "$ISSUE_NUMBER" "$wi_title"`;
  - compute `pr_body="$(azdo_pr_body "$ISSUE_NUMBER" "$RESULT_FILE")"`;
  - pass both in place of the fixed strings.

  Leave everything else in the function unchanged.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-implement-azdo-tests.sh && bash tests/run-forge-adapter-tests.sh && shellcheck -x -e SC1091 scripts/implement-azdo.sh scripts/lib/forge.sh`
Expected: all pass, shellcheck silent.

- [ ] **Step 5: Commit**

```bash
git add scripts/implement-azdo.sh scripts/lib/forge.sh tests/run-implement-azdo-tests.sh tests/run-forge-adapter-tests.sh
git commit -m "fix(azdo): open the draft PR with a real title and description (#821)"
```

### Task 3: Ask the agent for a PR-shaped closing message

**Files:** `scripts/build-agent-prompt.sh`, `tests/run-build-agent-prompt-tests.sh`

**Interfaces:**
- Consumes: nothing from earlier tasks. The text produced here feeds `.result`, which Task 1 reads.
- Produces: no code interface.

- [ ] **Step 1: Write the failing tests**

In `tests/run-build-agent-prompt-tests.sh`, in the existing `PROMPT_FORGE=azdo` section, for both the push (`az_tail`) and the no-push (`PROMPT_PUSH=0`) prompt, using that section's existing variables:

```bash
assert_contains "$az_tail" '## Summary'  "azdo asks for a Summary heading in the closing message"
assert_contains "$az_tail" '## Changes'  "azdo asks for a Changes heading"
assert_contains "$az_tail" '## Testing'  "azdo asks for a Testing heading"
assert_contains "$az_tail" 'PR description' "azdo says the closing message becomes the PR description"
assert_contains "$az_tail" '3500 characters' "azdo states the length budget"
```

Also assert that the GitHub prompt does **not** contain `3500 characters`.

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-build-agent-prompt-tests.sh`
Expected: the new assertions FAIL.

- [ ] **Step 3: Implement**

In `scripts/build-agent-prompt.sh`, after the `if/elif` azdo branches print their closing instructions (and only for `PROMPT_FORGE=azdo`), print one paragraph. It says to end the run with a closing message under `## Summary`, `## Changes` and `## Testing`, that the message becomes the PR description, and to keep it under 3500 characters. Don't duplicate the paragraph across the two azdo branches: emit it once, guarded by the forge check.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-build-agent-prompt-tests.sh && shellcheck -x scripts/build-agent-prompt.sh`
Expected: all pass.

- [ ] **Step 5: Commit**

```bash
git add scripts/build-agent-prompt.sh tests/run-build-agent-prompt-tests.sh
git commit -m "feat(azdo): ask the agent for a PR-shaped closing message (#821)"
```

### Task 4: Full suite and lint

**Files:** none (verification only)

- [ ] **Step 1: Run the whole Layer-1 suite and lint**

Run: `bash tests/run-all.sh && just lint`
Expected: every `run-*-tests.sh` reports `0 failed`; actionlint and shellcheck are clean.
