# Review Agent Token and Marker Trust Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The review agent child never sees `GH_TOKEN`/`GITHUB_TOKEN`, and a `<!-- review-pr:<head> -->` marker counts only when a pipeline identity wrote it.

**Architecture:** `review-pr.sh` launches `$AGENT_CMD` through `env -u GH_TOKEN -u GITHUB_TOKEN`. A new jq filter `trusted_comment_bodies` in `scripts/lib/review-marker.sh` keeps only comments by `github-actions`, the PR author, or an `AUTHOR_ALLOWLIST` login (normalised: strip `app/` prefix and `[bot]` suffix). Both GitHub comment readers (`check-review-exists.sh`, `forge_pr_comments_json`) pipe `gh pr view --json author,comments` through it.

**Tech Stack:** Bash 5, jq, gh CLI, fixture tests in `tests/run-script-tests.sh` with `tests/mocks/`.

**Spec:** `docs/superpowers/specs/2026-12-19-review-agent-token-and-marker-trust-design.md`

## Global Constraints

- No `.github/workflows/*.yml` edits. No new `workflow_call` input.
- `EXISTING_COMMENTS` (the stub seam) keeps its format and bypasses the filter. It already carries trusted bodies.
- The azdo branch of `forge_pr_comments_json` stays unfiltered.
- Do not touch `CLAUDE_CODE_OAUTH_TOKEN` handling (#835) or App-token mint scopes (#638).
- Login normalisation is identical to `norm_login` in `scripts/check-merge-envelope.sh:107`: strip one leading `app/`, then one trailing `[bot]`.
- `shellcheck -x`, `actionlint`, and `bash tests/run-all.sh` stay green.

## Review Focus

- A comment with `author: null` (deleted "ghost" user). It must be dropped, not crash jq. Pinned in Task 2.
- `AUTHOR_ALLOWLIST` with blank lines or surrounding whitespace. Blank entries must not match an empty or null login. Pinned in Task 2.
- A `gh` read failure in `check-review-exists.sh`. It must still exit 1 (pipefail through the filter), not report `exists=false`. Pinned in Task 2.
- A trusted `review_failed` marker. It still must not count (#739 behaviour preserved). Pinned in Task 2.
- An agent timeout. `env` execs the agent, so `timeout` still kills it and still yields `agent timed out`. Covered by the existing `AGENT_SLEEP` test, which must stay green in Task 1.

---

### Task 1: Strip the GitHub token from the review agent child

**Files:** `scripts/review-pr.sh`, `tests/mocks/agent-review`, `tests/run-script-tests.sh`

- Modify: `scripts/review-pr.sh` (`run_review_attempt`, the `timeout … "$AGENT_CMD"` line)
- Modify: `tests/mocks/agent-review` (new `AGENT_ENV_COPY` seam)
- Test: `tests/run-script-tests.sh` (section "review-pr — verdict paths + idempotency + oversized diff")

**Interfaces:**
- Produces: `AGENT_ENV_COPY=<file>`. The mock writes `env` output to `<file>` on each call. Document it in the mock's header next to the other seams.

- [ ] **Step 1: Add the seam to `tests/mocks/agent-review`**

  Next to `AGENT_PROMPT_COPY`, add: `[[ -n "${AGENT_ENV_COPY:-}" ]] && env > "$AGENT_ENV_COPY"`. Write it as an `if` block, to match the file's style.

- [ ] **Step 2: Write the failing test** (append after the existing `review_run` cases)

```bash
ENV_COPY="$(mktemp)"
out="$(review_run review-approve.json env GH_TOKEN=gh-secret GITHUB_TOKEN=gha-secret AGENT_ENV_COPY="$ENV_COPY")"
assert_contains "$out" 'verdict=approve' "token strip: review still runs (#845)"
assert_not_contains "$(cat "$ENV_COPY")" 'GH_TOKEN=' "agent child has no GH_TOKEN (#845)"
assert_not_contains "$(cat "$ENV_COPY")" 'GITHUB_TOKEN=' "agent child has no GITHUB_TOKEN (#845)"
assert_not_contains "$(cat "$ENV_COPY")" 'gh-secret' "token value absent from agent env (#845)"
rm -f "$ENV_COPY"
```

- [ ] **Step 3: Run it and check that it fails**

  Run: `bash tests/run-script-tests.sh 2>&1 | grep '#845'`

  Expected: FAIL on `agent child has no GH_TOKEN`.

- [ ] **Step 4: Implement the change**

  In `run_review_attempt`, change the call to
  `timeout -k 30s "${budget}s" env -u GH_TOKEN -u GITHUB_TOKEN "$AGENT_CMD" "$prompt" "$RESULT_FILE" || rc=$?`.

  Add a one-line comment: `# #845: the agent reads untrusted PR content; it must not hold a GitHub token. post_or_skip still has it.`

- [ ] **Step 5: Run the full suite and check that it passes**

  Run: `bash tests/run-all.sh`

  Expected: all pass, including the existing `AGENT_SLEEP` timeout test and the posting tests.

- [ ] **Step 6: Commit**

```bash
git add scripts/review-pr.sh tests/mocks/agent-review tests/run-script-tests.sh
git commit -m "fix(review): keep the GitHub token out of the review agent process (#845)"
```

### Task 2: Count review markers only from pipeline identities

**Files:** `scripts/lib/review-marker.sh`, `scripts/lib/forge.sh`, `scripts/check-review-exists.sh`, `tests/run-script-tests.sh`, `tests/fixtures/pr-comments-authored.json`

- Modify: `scripts/lib/review-marker.sh` (add `trusted_comment_bodies`; update the header)
- Modify: `scripts/lib/forge.sh` (`forge_pr_comments_json`, GitHub branch plus header comment at lines ~26-29 and ~478-482)
- Modify: `scripts/check-review-exists.sh` (`read_comments`; source `forge.sh` is not needed because it sources `review-marker.sh` already)
- Create: `tests/fixtures/pr-comments-authored.json`
- Test: `tests/run-script-tests.sh` (section "check-review-exists — pre-check before any agent call (#739)", and a new `review-pr` case)

**Interfaces:**
- Produces: `trusted_comment_bodies`.
  - stdin: JSON from `gh pr view <n> --json author,comments`. Shape:
    `{author:{login}, comments:[{author:{login}|null, body}]}`.
  - stdout: the bodies of trusted comments, one after another, the same as `--jq '.comments[].body'` emits.
  - Reads env `AUTHOR_ALLOWLIST`, which is optional and newline-separated.
  - Returns jq's exit status.
- The trusted set is the normalised `github-actions`, the normalised PR `.author.login`, and each non-blank, trimmed `AUTHOR_ALLOWLIST` line, normalised.
- A comment whose `author` is null or whose login is empty never matches.

- [ ] **Step 1: Create the fixture `tests/fixtures/pr-comments-authored.json`**

  Write the PR author as `app/freaxnx01-pipeline`. Use the literal SHA `aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa` (the suite's `SHA_A`). Add five comments, each a review block in the `usable_comment` format:

  1. Author `outsider`: a `review-pr:SHA_A` block with verdict `approve`, plus the word `outsider-marker`.
  2. Author `null`: a `review-pr:SHA_A` block with verdict `approve`.
  3. Author `github-actions`: a `review-pr:SHA_A` block with verdict `review_failed`.
  4. Author `freaxnx01-pipeline`: a plain body, `pipeline-author-note`.
  5. Author `allowed-bot`: a plain body, `allowlisted-bot-note`.

  Build the bodies with `usable_comment`'s exact text so the marker parser matches. A test helper that generates the JSON with `jq -n` in the suite is fine instead of a static file. If you go that way, drop the fixture from this task's files.

- [ ] **Step 2: Write the failing tests**

  These are unit tests on the filter plus end-to-end tests through the gh mock. Comment `printf` building is the implementer's choice. The assertions:

```bash
# unit: filter
. "$ROOT/scripts/lib/review-marker.sh"
J="$FIXTURES/pr-comments-authored.json"
out="$(trusted_comment_bodies < "$J")"
assert_not_contains "$out" 'outsider-marker'     "outsider comment dropped (#845)"      # comment 1's body also carries the word outsider-marker
assert_contains     "$out" 'pipeline-author-note' "PR author (app/x vs x) trusted (#845)"
assert_not_contains "$out" 'allowlisted-bot-note' "allowlist login not trusted when AUTHOR_ALLOWLIST unset (#845)"
out="$(AUTHOR_ALLOWLIST=$'\n  allowed-bot[bot]  \n' trusted_comment_bodies < "$J")"
assert_contains     "$out" 'allowlisted-bot-note' "AUTHOR_ALLOWLIST login trusted, trimmed + normalised (#845)"
if trusted_comment_bodies < "$J" | head_has_usable_review "$SHA_A"; then fail "only outsider approve + trusted review_failed → not usable (#845)"; else pass "only outsider approve + trusted review_failed → not usable (#845)"; fi

# e2e: check-review-exists through the gh mock
map="$(mktemp)"; printf 'pr view\t%s\n' "$J" > "$map"; log="$(mktemp)"
out="$(PATH="$MOCKS:$PATH" GH_MOCK_LOG="$log" GH_MOCK_STDOUT_MAP="$map" exists_run env PR_NUMBER=5 REPO=o/r HEAD_SHA="$SHA_A")"
assert_contains "$out" 'exists=false' "outsider marker does not suppress review (#845)"
assert_contains "$(cat "$log")" 'author,comments' "check-review-exists reads authors (#845)"

# e2e: gh read failure still exits 1
fmap="$(mktemp)"; printf 'pr view\n' > "$fmap"
rc=0; PATH="$MOCKS:$PATH" GH_MOCK_LOG="$log" GH_MOCK_FAIL_MAP="$fmap" PR_NUMBER=5 REPO=o/r HEAD_SHA="$SHA_A" bash "$EXISTS" >/dev/null 2>&1 || rc=$?
assert_equals "$rc" "1" "gh read failure → exit 1, not exists=false (#845)"

# e2e: review-pr posts despite an outsider marker
out="$(PATH="$MOCKS:$PATH" GH_MOCK_LOG="$log" GH_MOCK_STDOUT_MAP="$map" FORGE=github \
  PR_NUMBER=42 REPO=o/r AGENT=claude HEAD_SHA="$SHA_A" DIFF_FILE="$TINY_DIFF" DRY_RUN=1 \
  AGENT_CMD="$AGENT_MOCK" AGENT_FIXTURE="$FIXTURES/review-approve.json" bash "$REVIEW" 2>/dev/null)"
assert_contains     "$out" 'dry-run: would post comment' "review-pr ignores outsider marker (#845)"
assert_not_contains "$out" 'skip-post:'                  "no skip-post over outsider marker (#845)"
rm -f "$map" "$fmap" "$log"
```

  Also add a positive e2e: a second fixture or a `jq` transform in which comment 1's author is `github-actions`. Expect `exists=true`.

  If the gh mock map also matches the `pr diff` call that `review-pr.sh` makes, use a more specific substring (`author,comments`). Check the mock's first-match rule.

- [ ] **Step 3: Run the tests and check that they fail**

  Run: `bash tests/run-script-tests.sh 2>&1 | grep '#845'`

  Expected: FAIL. `trusted_comment_bodies` is not defined, and the outsider marker yields `exists=true`.

- [ ] **Step 4: Implement `trusted_comment_bodies` in `scripts/lib/review-marker.sh`**

  Use one `jq -r --arg allow "${AUTHOR_ALLOWLIST:-}"` program:

  - Define `def norm: sub("^app/";"") | sub("\\[bot\\]$";"");`.
  - Build the trusted set from:
    - `"github-actions"`
    - `(.author.login // "" | norm)`
    - `$allow | split("\n") | map(gsub("^\\s+|\\s+$";"") | select(length>0) | norm)`
  - Drop empty strings from the set.
  - Emit `.comments[] | select((.author.login // "") as $l | $l != "" and ($set | index($l|norm)) != null) | .body`.

  Update the file header to say that only pipeline-identity comments count (#845).

- [ ] **Step 5: Wire the two readers**

  - `check-review-exists.sh` `read_comments`: replace the `gh … --jq '.comments[].body'` with `gh pr view "$PR_NUMBER" --repo "$REPO" --json author,comments | trusted_comment_bodies`. `set -o pipefail` keeps a gh failure fatal. Update the header comment.
  - `forge.sh` `forge_pr_comments_json` GitHub branch: same pipeline with `"$pr"`.
    - `forge.sh` must not hard-depend on the caller. Source `review-marker.sh` from `forge.sh` if `trusted_comment_bodies` is not yet defined, using the `SCRIPT_DIR`-independent `$(dirname "${BASH_SOURCE[0]}")` path and a `# shellcheck source=` line.
    - Update both header comments: "echoes the bodies of comments by pipeline identities (#845); azdo: every comment".

- [ ] **Step 6: Run the full suite and lint, and check that they pass**

  Run: `bash tests/run-all.sh && bash tests/run-azdo-review-tests.sh && shellcheck -x -e SC1091 scripts/lib/review-marker.sh scripts/lib/forge.sh scripts/check-review-exists.sh scripts/review-pr.sh`

  Expected: all pass. The existing `EXISTING_COMMENTS` tests are unchanged and green.

- [ ] **Step 7: Commit**

```bash
git add scripts/lib/review-marker.sh scripts/lib/forge.sh scripts/check-review-exists.sh tests/run-script-tests.sh tests/fixtures/pr-comments-authored.json
git commit -m "fix(review): count review markers only from pipeline identities (#845)"
```
