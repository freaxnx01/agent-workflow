# Token-expiry marker (#1023) Implementation Plan

> **For agentic workers:** Implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Detect the `PIPELINE-TOKEN-EXPIRED` stop inside a code fence or before `.` / `,`, pin the backticked-prose case, and correct the retry comment.

**Architecture:** `scripts/detect-token-expiry.sh` picks one line with `jq` and matches it against a Bash regex. Both get a small extension. `scripts/lib/retry-policy.sh` gets a comment change only.

**Tech Stack:** Bash, `jq`; Layer-1 tests.

**Spec:** `docs/superpowers/specs/2026-12-22-token-expiry-marker-design.md`

## Global Constraints

- Do not change the marker literal, the prompt, retry behaviour or any workflow file.
- Do not change or remove an existing test case.
- No multibyte character inside a bracket expression: it breaks under `LC_ALL=C`.
- `shellcheck -x -e SC1091` must pass on every changed script.

## Review Focus

- `` ```PIPELINE-TOKEN-EXPIRED `` matches today. It must not be skipped as a fence with a language tag.
- A closing message that starts with an ordinary code block and has the marker later stays a success.
- A message that is only a fence line must give `false`, not a crash.
- `PIPELINE-TOKEN-EXPIRED.md` is a file name, not the marker.
- Emphasis can close after the punctuation: `**PIPELINE-TOKEN-EXPIRED.**`.

---

### Task 1: Accept fenced and punctuated markers

**Files:** `scripts/detect-token-expiry.sh`, `tests/run-token-expiry-tests.sh`, `CHANGELOG.md`

- Modify: `scripts/detect-token-expiry.sh`
- Modify: `CHANGELOG.md`
- Test: `tests/run-token-expiry-tests.sh`

- [ ] **Step 1: Write the failing tests**

In `tests/run-token-expiry-tests.sh`, insert before `section "a mention anywhere but the first line is not the marker"`:

```bash
section "a leading fence line is skipped and . or , may follow the marker"
# shellcheck disable=SC2016  # backticks are markdown, not a command substitution
for text in \
  $'```\nPIPELINE-TOKEN-EXPIRED\n```\ngit push failed: HTTP 401' \
  $'```text\n\nPIPELINE-TOKEN-EXPIRED\n```' \
  $'~~~\nPIPELINE-TOKEN-EXPIRED\n~~~' \
  '```PIPELINE-TOKEN-EXPIRED```' \
  $'```PIPELINE-TOKEN-EXPIRED\ngit push failed' \
  'PIPELINE-TOKEN-EXPIRED.' \
  'PIPELINE-TOKEN-EXPIRED, git push failed: HTTP 401' \
  '**PIPELINE-TOKEN-EXPIRED.** git push failed: HTTP 401'; do
  clean_result "$T/fence.json" "$text"
  out="$(detect "$T/fence.json")"
  assert_eq "$(printf '%q' "$text") → token-expired=true" "true" "$(field "$out" token-expired)"
done

# Decided in #1023: accepted. It has the syntax of a real stop, and a false match
# costs one retry while a miss sends unfinished work to review.
# shellcheck disable=SC2016  # backticks are markdown, not a command substitution
clean_result "$T/tick.json" '`PIPELINE-TOKEN-EXPIRED`: new marker added to the prompt.'
out="$(detect "$T/tick.json")"
assert_eq "backticked marker followed by prose → token-expired=true" "true" "$(field "$out" token-expired)"

section "only one fence line is skipped, and a file name is not the marker"
# shellcheck disable=SC2016  # backticks are markdown, not a command substitution
for text in \
  $'```sh\ngit push\n```\nPIPELINE-TOKEN-EXPIRED' \
  $'```\n```\nPIPELINE-TOKEN-EXPIRED' \
  '```' \
  'PIPELINE-TOKEN-EXPIRED.md added'; do
  clean_result "$T/nofence.json" "$text"
  out="$(detect "$T/nofence.json")"
  assert_eq "$(printf '%q' "$text") → token-expired=false" "false" "$(field "$out" token-expired)"
  assert_eq "$(printf '%q' "$text") → subtype untouched" "success" "$(jq -r .subtype "$T/nofence.json")"
done
```

- [ ] **Step 2: Run the tests and see them fail**

Run: `bash tests/run-token-expiry-tests.sh`
Expected: exit 1. Exactly six new cases fail: the first three (fenced) and the three with `.` or `,` in the `true` loop. The other new cases already pass and guard against regressions.

- [ ] **Step 3: Extend the detector**

In `scripts/detect-token-expiry.sh`, replace the `trail=` and `first_line=` lines (`lead=` stays):

```bash
trail='[`*_]*[[:space:]]*($|:|\(|[.,][`*_]*([[:space:]]|$)|(-|–|—)([[:space:]]|$))'
first_line="$(jq -r '(.result // "") | split("\n") | map(select(test("\\S")))
  | if (.[0] // "") | test("^\\s*(`{3,}|~{3,})\\s*[a-z0-9]*\\s*$") then .[1] else .[0] end
  | . // ""' "$RESULT_FILE")"
```

Update the comments to match:

- The block above `lead=`: one leading fence line is skipped, and its language tag is lowercase only so that a marker glued to the fence is not skipped as a tag.
- The TRAILER sentence: add `.` or `,` followed by a space or the end of the line, which keeps `PIPELINE-TOKEN-EXPIRED.md` out.
- Same block: a backticked marker followed by a colon and prose is accepted on purpose (#1023), with the reason from the spec.
- The file header: "FIRST line" becomes the first non-blank line after an optional opening fence.

`shellcheck` reports SC2016 on the new `trail=` line, because it now holds two backticks. Put `# shellcheck disable=SC2016  # literal backticks in a regex, not a command substitution` directly above it.

- [ ] **Step 4: Run the tests and see them pass**

Run: `bash tests/run-token-expiry-tests.sh && LC_ALL=C bash tests/run-token-expiry-tests.sh && bash tests/run-build-agent-prompt-tests.sh`
Expected: exit 0, no failures.

Run: `shellcheck -x -e SC1091 scripts/detect-token-expiry.sh tests/run-token-expiry-tests.sh`
Expected: no output.

- [ ] **Step 5: Add the changelog entry**

In `CHANGELOG.md`, add under `## [Unreleased]` → `### Fixed` at the **top** of the file. Create both headings above the newest release if they are missing. Do not use the old `## [Unreleased]` between v2.0.0 and v1.11.0.

```markdown
- **pipeline:** an expired-token stop is now detected when the agent puts the
  `PIPELINE-TOKEN-EXPIRED` marker in a code fence or ends it with `.` or `,`.
  Before, such a run counted as a success and its unfinished draft went to
  review (#1023).
```

- [ ] **Step 6: Commit**

```bash
git add scripts/detect-token-expiry.sh tests/run-token-expiry-tests.sh CHANGELOG.md
git commit -m "fix(pipeline): detect fenced and punctuated token-expiry markers"
```

### Task 2: Correct the retry-policy comment

**Files:** `scripts/lib/retry-policy.sh`

- Modify: `scripts/lib/retry-policy.sh`

- [ ] **Step 1: Replace the escalation sentence**

In the `token_expired)` branch, replace the comment lines from `# Attempt 2 also escalates the agent` to `# per-class carve-out is not worth the second table.` with:

```bash
      # On the GitHub path the retry does not escalate the agent:
      # check-attempt-cap.sh books a token_expired report as a non-start, so
      # classify-agent.sh sees the same attempt number as before the expiry. The
      # <attempt> argument here is the redispatch counter, which does go up; that
      # is why a second expiry stops.
```

- [ ] **Step 2: Verify that only comments changed**

Run: `git diff -U0 scripts/lib/retry-policy.sh`
Expected: every added or removed line is a comment.

Run: `bash tests/run-retry-policy-tests.sh && just lint && just test`
Expected: exit 0.

- [ ] **Step 3: Commit**

```bash
git add scripts/lib/retry-policy.sh
git commit -m "docs(retry): token_expired retry does not escalate the agent"
```
