**Review a ready-for-review pipeline PR instead of dropping it (#322) — Implementation Plan**

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** In issue mode, `scripts/find-pipeline-pr.sh` selects a non-draft PR from an allowlisted author whose body closes the issue, and flags it with a `::warning::` annotation. On `found=false` its `reason` output names the condition that failed. The docs that claim "drafts only" are reworded, and the time-bound cheat-sheet row is deleted.

**Architecture:** The jq selector loses its `isDraft == true` condition and sorts drafts first. The shared jq defs (`norm`, `closes_issue`) move into one shell variable so a second jq program (`diagnose_from_json`) can reuse them. Annotations are plain `::warning title=…::` lines on stdout, so no workflow changes are needed. PR mode (`PR_NUMBER`, #739) is untouched: `pr_refusal` still refuses a non-draft before the selector runs.

**Tech Stack:** Bash 5, jq, Markdown.

**Spec:** [`docs/superpowers/specs/2026-12-18-non-draft-pipeline-pr-design.md`](../specs/2026-12-18-non-draft-pipeline-pr-design.md)

### Global constraints

- Do NOT edit any file under `.github/workflows/`. This repo's dispatch cannot push workflow changes.
- Do NOT change PR mode: `pr_refusal`'s `PR is not a draft` branch and the test at `tests/run-script-tests.sh:3295` stay as they are.
- Do NOT loosen the author allowlist or the `closes_issue` check. Both conditions stay in the selector, character for character.
- Keep the stdout summary line format (`found=… pr-number=… head-sha=… head-ref=… issue-number=… reason=…`). `scripts/verify-or-recover-pr.sh:103-111` parses it.
- Keep `reason` single-line. It goes to `$GITHUB_OUTPUT` as `reason=%s`.
- `shellcheck -x -e SC1091` must pass on every changed `.sh`, and `just test` must pass in full.

### Review focus

- The selector still requires an allowlisted author AND a closing reference. Only the draft condition is gone.
- With a valid draft and a valid non-draft both present, the draft is selected even when it has the lower number.
- PR mode output is byte-identical to before for every existing fixture.

---

### Task 1: Accept a non-draft PR in issue mode, drafts first, with a warning

**Files:** `scripts/find-pipeline-pr.sh`, `tests/run-script-tests.sh`

- [ ] **Step 1: Write the failing tests**

In `tests/run-script-tests.sh`, replace the existing block:

```bash
# Only a non-draft PR exists (somehow promoted already) → not found
out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r \
        PIPELINE_PRS_JSON='[{"number":17,"isDraft":false,"headRefOid":"x","author":{"login":"github-actions[bot]"},"closingIssuesReferences":[{"number":42,"repository":{"name":"r","owner":{"login":"o"}}}]}]')"
assert_contains "$out" 'found=false'        "only non-draft → found=false"
assert_contains "$out" 'pr-number='         "no pr-number when not found"
```

with the following. The flip from `found=false` to `found=true` is what #322's first acceptance criterion requires:

```bash
# #322: a ready-for-review PR from an allowlisted author that closes the issue
# IS selected. Draft-ness is not a security property; the allowlist is.
out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r \
        PIPELINE_PRS_JSON='[{"number":17,"isDraft":false,"headRefOid":"x","author":{"login":"github-actions[bot]"},"closingIssuesReferences":[{"number":42,"repository":{"name":"r","owner":{"login":"o"}}}]}]')"
assert_contains "$out" 'found=true'         "only non-draft, allowlisted → found=true (#322)"
assert_contains "$out" 'pr-number=17'       "  → selects the non-draft PR (#322)"

# The selection is annotated: stdout carries a ::warning:: naming the PR.
log="$(env -u GITHUB_OUTPUT ISSUE_NUMBER=42 REPO=o/r \
        PIPELINE_PRS_JSON='[{"number":17,"isDraft":false,"headRefOid":"x","author":{"login":"app/github-actions"},"body":"Closes #42","closingIssuesReferences":[]}]' \
        bash "$FIND_PR")"
assert_contains "$log" 'found=true'         "non-draft, app/github-actions author, body keyword → found=true (#322)"
assert_contains "$log" '::warning title=Pipeline PR is not a draft::PR #17' \
  "non-draft selection → warning annotation names the PR (#322)"

# A draft selection emits no such warning.
log="$(env -u GITHUB_OUTPUT ISSUE_NUMBER=42 REPO=o/r \
        PIPELINE_PRS_JSON='[{"number":17,"isDraft":true,"headRefOid":"x","author":{"login":"github-actions[bot]"},"body":"Closes #42","closingIssuesReferences":[]}]' \
        bash "$FIND_PR")"
assert_not_contains "$log" 'Pipeline PR is not a draft' "draft selection → no draft warning (#322)"

# The security gate is untouched: a non-draft from a non-allowlisted author
# is still rejected, and nothing is selected.
log="$(env -u GITHUB_OUTPUT ISSUE_NUMBER=42 REPO=o/r \
        PIPELINE_PRS_JSON='[{"number":18,"isDraft":false,"headRefOid":"evil","author":{"login":"some-human"},"body":"Closes #42","closingIssuesReferences":[]}]' \
        bash "$FIND_PR")"
assert_contains     "$log" 'found=false'                "non-draft, non-allowlisted → still rejected (#322)"
assert_not_contains "$log" 'Pipeline PR is not a draft' "  → no draft warning for a rejected PR (#322)"

# Drafts win a tie: a valid draft beats a higher-numbered valid non-draft
# (e.g. an older run's PR that was already promoted and is still open).
out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r \
        PIPELINE_PRS_JSON='[{"number":20,"isDraft":true,"headRefOid":"draft","author":{"login":"github-actions[bot]"},"body":"Closes #42","closingIssuesReferences":[]},{"number":21,"isDraft":false,"headRefOid":"ready","author":{"login":"github-actions[bot]"},"body":"Closes #42","closingIssuesReferences":[]}]')"
assert_contains "$out" 'pr-number=20'       "valid draft preferred over higher-numbered non-draft (#322)"
assert_contains "$out" 'head-sha=draft'     "  → head-sha is the draft's (#322)"
```

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '#322|FAIL' | head -20`
Expected: the new `#322` assertions FAIL (`found=false` for the non-draft, no warning line).

- [ ] **Step 3: Implement**

In `scripts/find-pipeline-pr.sh`, replace the whole `select_from_json()` function (currently lines 117-133) with a shared defs variable plus the new selector:

```bash
# jq definitions shared by the selector and the found=false diagnosis.
JQ_DEFS='
  def norm: (. // "") | sub("^app/"; "") | sub("\\[bot\\]$"; "");
  def closes_issue($n; $r):
    ((.closingIssuesReferences // [])
       | any(.number == ($n | tonumber)
             and ((.repository.owner.login + "/" + .repository.name) == $r)))
    or ((.body // "")
          | test("(?i)\\b(close[sd]?|fix(es|ed)?|resolve[sd]?)\\s+#" + $n + "\\b"));
'

# select_from_json <json> <allowed_json> <issue_number> <repo> → the selected
# PR object (or {}). Drafts sort first, then the highest number (#322): a
# ready-for-review PR is accepted, but only when no valid draft exists.
select_from_json() {
  printf '%s' "$1" \
    | jq -c --argjson allow "$2" --arg issue "$3" --arg repo "$4" "$JQ_DEFS"'
      ($allow | map(norm)) as $a
      | [ .[]
          | select(((.author.login | norm) as $au | ($a | index($au)) != null)
                   and closes_issue($issue; $repo)) ]
      | sort_by([(if .isDraft == true then 0 else 1 end), -.number])
      | .[0] // {}'
}

# warn_if_not_draft — annotate a selected PR the agent opened ready-for-review.
warn_if_not_draft() {
  [[ "$(printf '%s' "$SELECTED" | jq -r '.isDraft // false')" == 'true' ]] && return 0
  printf '::warning title=Pipeline PR is not a draft::PR #%s was opened ready-for-review, not as a draft (the implementation contract says gh pr create --draft); reviewing it anyway (#322).\n' \
    "$pr_number"
}
```

Then change the `found` block:

```bash
if [[ -n "$pr_number" ]]; then
  found=true
  warn_if_not_draft
else
  found=false
fi
```

Update the comment block above the selector, which today reads *"Pick the highest-numbered draft PR that closes the issue AND whose author is in the allowlist"*. It should now say: pick the valid PR that closes the issue and whose author is allowlisted, drafts before non-drafts, then highest-numbered; and that draft-ness is not a gate (#322) because the allowlist is. Leave the rest of that comment (normalization, #343 prefilter) as it is.

Also update the file header: line 3-8 ("Locate the draft PR …", "searches for the draft PR") → "Locate the PR the pipeline opened for an issue … normally a draft; a ready-for-review PR is accepted with a warning (#322)".

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5`
Expected: all pass, including every pre-existing `find-pipeline-pr` and `PR mode:` assertion.

- [ ] **Step 5: Lint and commit**

```bash
shellcheck -x -e SC1091 scripts/find-pipeline-pr.sh tests/run-script-tests.sh
git add scripts/find-pipeline-pr.sh tests/run-script-tests.sh
git commit -m "fix(find-pipeline-pr): review a ready-for-review agent PR, with a warning (#322)"
git push
```

---

### Task 2: `found=false` names the condition that failed (issue mode)

**Files:** `scripts/find-pipeline-pr.sh`, `tests/run-script-tests.sh`

- [ ] **Step 1: Write the failing tests**

Append to the `find-pipeline-pr` section of `tests/run-script-tests.sh`, after the Task 1 block:

```bash
# --- found=false names the failed condition (#322) ---------------------

reason_of() { printf '%s\n' "$1" | sed -n 's/^reason=//p'; }

out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r PIPELINE_PRS_JSON='[]')"
assert_equals "$(reason_of "$out")" 'no open PR mentions #42 in its body' \
  "empty candidate list → reason says no PR mentions the issue (#322)"

out="$(find_pr_run env ISSUE_NUMBER=11 REPO=o/r \
        PIPELINE_PRS_JSON='[{"number":28,"isDraft":true,"headRefOid":"wrong","author":{"login":"github-actions[bot]"},"body":"chairs at cells 5 and 11","closingIssuesReferences":[]}]')"
assert_contains "$(reason_of "$out")" 'no candidate closes #11 — #28' \
  "non-closing candidate → reason names it and the missing closing reference (#322)"

out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r \
        PIPELINE_PRS_JSON='[{"number":9,"isDraft":false,"headRefOid":"h","author":{"login":"some-human"},"body":"Closes #42","closingIssuesReferences":[]}]')"
assert_equals "$(reason_of "$out")" '#9 by some-human close #42, but no author is in the pipeline author allowlist' \
  "closing but non-allowlisted → reason names PR number and author (#322)"

out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r \
        PIPELINE_PRS_JSON='[{"number":17,"isDraft":true,"headRefOid":"x","author":{"login":"github-actions[bot]"},"body":"Closes #42","closingIssuesReferences":[]}]')"
assert_equals "$(reason_of "$out")" '' "found=true → reason stays empty in issue mode (#322)"

log="$(env -u GITHUB_OUTPUT ISSUE_NUMBER=42 REPO=o/r PIPELINE_PRS_JSON='[]' bash "$FIND_PR")"
assert_contains "$log" '::warning title=No pipeline PR selected::no open PR mentions #42 in its body' \
  "found=false → the reason is also a warning annotation (#322)"

# The retry path diagnoses from the last fetched list, too.
shim3="$(mktemp)"; ctr3="$(mktemp)"; : > "$ctr3"
make_flaky_pr_list "$shim3" 99 '[]' "$ctr3"
out="$(find_pr_run env ISSUE_NUMBER=42 REPO=o/r \
        PIPELINE_PRS_JSON_SEQUENCE_CMD="$shim3" \
        FIND_PR_RETRY_SLEEP_CMD=: FIND_PR_RETRY_MAX=2)"
assert_equals "$(reason_of "$out")" 'no open PR mentions #42 in its body' \
  "retry path exhausted → reason from the last fetch (#322)"
rm -f "$shim3" "$ctr3"
```

Place the retry-path assertion **after** the `make_flaky_pr_list` helper definition, which is in the `retry-on-empty-result (#249)` subsection. Either put this whole block after that subsection, or move only the last assertion there.

- [ ] **Step 2: Run the tests and confirm they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'FAIL' | head -20`
Expected: the new reason assertions FAIL (reason is empty in issue mode today).

- [ ] **Step 3: Implement**

In `scripts/find-pipeline-pr.sh`, add after `select_from_json`:

```bash
# diagnose_from_json <json> <issue_number> <repo> → one line naming why no PR
# was selected (#322). Draft state is not a condition in issue mode, so the
# three ways to fail are: no candidates, none closes the issue, none of the
# closing ones has an allowlisted author.
diagnose_from_json() {
  printf '%s' "$1" \
    | jq -r --arg issue "$2" --arg repo "$3" "$JQ_DEFS"'
      [ .[] | select(closes_issue($issue; $repo)) ] as $closing
      | if length == 0 then
          "no open PR mentions #\($issue) in its body"
        elif ($closing | length) == 0 then
          "no candidate closes #\($issue) — "
            + (map("#\(.number)") | join(", "))
            + " carry no closing keyword or link for it"
        else
          ($closing | map("#\(.number) by \(.author.login // "unknown")") | join(", "))
            + " close #\($issue), but no author is in the pipeline author allowlist"
        end'
}
```

Track the last candidate list. Initialise `CANDIDATES='[]'` next to `REASON=''`. In the `PIPELINE_PRS_JSON` branch set `CANDIDATES="$PIPELINE_PRS_JSON"`, and in the retry loop set `CANDIDATES="$PRS_JSON"` right after `PRS_JSON="$(fetch_prs)"`.

Extend the `found` block from Task 1:

```bash
if [[ -n "$pr_number" ]]; then
  found=true
  warn_if_not_draft
else
  found=false
  [[ -n "$PR_NUMBER" ]] || REASON="$(diagnose_from_json "$CANDIDATES" "$ISSUE_NUMBER" "$REPO")"
  [[ -z "$REASON" ]] || printf '::warning title=No pipeline PR selected::%s\n' "$REASON"
fi
```

The `PR_NUMBER` guard keeps PR mode's own `reason` (set by `select_by_pr`) unchanged. Update the header's `reason` output doc from "(PR mode only; empty when found)" to "why no PR was selected, in either mode; empty when found".

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5`
Expected: all pass. Every `PR mode:` reason assertion is unchanged.

- [ ] **Step 5: Lint and commit**

```bash
shellcheck -x -e SC1091 scripts/find-pipeline-pr.sh tests/run-script-tests.sh
git add scripts/find-pipeline-pr.sh tests/run-script-tests.sh
git commit -m "fix(find-pipeline-pr): say which condition failed when no PR is found (#322)"
git push
```

---

### Task 3: The held-review comment stops claiming "draft"

**Files:** `scripts/post-auto-review-block.sh`, `tests/run-script-tests.sh`

- [ ] **Step 1: Write the failing test**

In `tests/run-script-tests.sh`, extend the existing *"No PR found (FOUND=false, no PR_NUMBER)"* block (around line 2047) with two assertions after its current two:

```bash
assert_not_contains "$calls" 'draft PR'          "missing PR → reason no longer claims a draft is required (#322)"
assert_contains     "$calls" 'No pipeline PR selected' "missing PR → reason points at the find step's annotation (#322)"
```

- [ ] **Step 2: Run the test and confirm it fails**

Run: `bash tests/run-script-tests.sh 2>&1 | grep '#322' | grep FAIL`
Expected: both new assertions FAIL.

- [ ] **Step 3: Implement**

In `scripts/post-auto-review-block.sh`, replace the `FOUND != true` reason (line 95):

```bash
  reason='the review job found no pipeline PR for this issue — the "No pipeline PR selected" warning on the run names the condition that failed (closing reference or author allowlist)'
```

Update the header bullet *"find-pipeline-pr.sh produced no allowlisted pipeline-opened PR"* only if it says "draft". At present it does not, so leave it.

- [ ] **Step 4: Run the tests and confirm they pass**

Run: `bash tests/run-script-tests.sh 2>&1 | tail -5`
Expected: all pass.

- [ ] **Step 5: Lint and commit**

```bash
shellcheck -x -e SC1091 scripts/post-auto-review-block.sh
git add scripts/post-auto-review-block.sh tests/run-script-tests.sh
git commit -m "fix(review): drop the draft claim from the no-PR hold reason (#322)"
git push
```

---

### Task 4: Reword the "drafts only" docs and retire the cheat-sheet note

**Files:** `commands/gh/implementation-contract.md`, `scripts/lib/forge.sh`, `docs/PIPELINE-APP-SETUP.md`, `docs/COMMAND-CHEATSHEET.md`

- [ ] **Step 1: Contract wording** (`commands/gh/implementation-contract.md`)

The `--draft` instruction stays (it was added by #352). Only the justification changes, because it is now false.

Lines 101-103, replace:

```text
  with \`gh pr create --draft\`, never ready-for-review: \`find-pipeline-pr.sh\`
  selects only drafts, so a ready PR gets no pipeline review at all (#322). Say in
```

with:

```text
  with \`gh pr create --draft\`, never ready-for-review: the pipeline promotes
  the draft itself once review passes, and a ready PR is flagged as a deviation
  on the run (#322). Say in
```

Lines 195-197, replace:

```text
  \`gh pr create --draft\`, never ready-for-review, since \`find-pipeline-pr.sh\`
  selects only drafts (#322) — and note in its
```

with:

```text
  \`gh pr create --draft\`, never ready-for-review, since the pipeline promotes
  the draft itself and flags a ready PR as a deviation (#322) — and note in its
```

Keep the escaped backticks (`\``). The file embeds this text inside a shell heredoc.

- [ ] **Step 2: forge.sh comment** (`scripts/lib/forge.sh:319-321`)

Replace:

```bash
# Echoes the created PR's NUMBER on success. Draft, always: find-pipeline-pr.sh
# selects only drafts, so a ready-for-review PR gets no pipeline review at all
# (agent-workflow#322).
```

with:

```bash
# Echoes the created PR's NUMBER on success. Draft, always: the pipeline
# promotes it after review, and find-pipeline-pr.sh flags a ready-for-review
# PR as a deviation (agent-workflow#322).
```

- [ ] **Step 3: PIPELINE-APP-SETUP quotes** (`docs/PIPELINE-APP-SETUP.md`)

Line 89-90, replace *"could not find a pipeline-opened draft PR … from an allowlisted author"* with the new wording *"found no pipeline PR for this issue"*, plus: the run's *"No pipeline PR selected"* warning then names the rejected author.

Line 137, replace *"could not find a pipeline-opened draft PR"* with *"found no pipeline PR and the run's warning names your App as a non-allowlisted author"*.

- [ ] **Step 4: Cheat sheet** (`docs/COMMAND-CHEATSHEET.md`)

Delete the row:

```text
| Review "held", PR exists | the PR was opened ready-for-review, not draft | review by hand; [#322](https://github.com/freaxnx01/agent-workflow/issues/322) |
```

Rewrite the callout at lines 159-163 so it names only the remaining time-bound note (#321). Record #322's removal next to #319's as the mechanism working, e.g.:

```text
> One note in this page is **time-bound** and named as such: the parked-issue remedy
> (#321). That issue carries an acceptance criterion to delete its note from here when
> it lands, so a fixed bug does not leave wrong advice behind. (#319's divergence note
> and #322's review-held row were removed when they landed — that is the mechanism
> working.)
```

- [ ] **Step 5: Verify nothing else claims drafts-only**

Run: `rg -n "selects only drafts|pipeline-opened draft PR" --glob '!docs/superpowers/**' --glob '!docs/ai-notes/**' --glob '!CHANGELOG.md' --glob '!docs/generated/**' --glob '!docs/DECISIONS.md' .`
Expected: no hits outside `tests/run-build-agent-prompt-tests.sh` (a fixture string, leave it) and `.github/workflows/` (out of scope per Global constraints, list it in the PR description as a manual follow-up if present). `docs/DECISIONS.md` is excluded because ADRs are historical records. Do not edit them.

- [ ] **Step 6: Commit**

```bash
git add commands/gh/implementation-contract.md scripts/lib/forge.sh docs/PIPELINE-APP-SETUP.md docs/COMMAND-CHEATSHEET.md
git commit -m "docs(contract): ready PRs are reviewed with a warning; retire the #322 cheat-sheet note"
git push
```

---

### Task 5: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** `just lint`, which must pass (actionlint + shellcheck).
- [ ] **Step 2:** `just test`, where every Layer-1 runner must pass, not only `run-script-tests.sh`.
- [ ] **Step 3:** Confirm PR mode is unchanged: `bash tests/run-script-tests.sh 2>&1 | grep 'PR mode:'`. Every line passes, including `PR mode: ready PR refused (A5)`.
- [ ] **Step 4:** Update the PR description: tasks done, and the manual follow-ups. One is to make the untolerated `gh pr ready "$PR_NUMBER"` calls at `.github/workflows/agent-implement.yml:2280` and `.github/workflows/agent-review.yml:662` tolerate an already-ready PR with `|| true`, as `:2727` / `agent-review.yml:491` already do. gh exits 0 there today, so this is belt-and-braces. The other is wiring `find_pr.outputs.reason` into the post-auto-review-block step env in `.github/workflows/agent-implement.yml`, so the hold comment quotes the reason directly).
