# App token expiry: Part A, the agent stops on an auth failure (#974) Implementation Plan

> **Partial plan.** This covers only Part A of the spec
> (`docs/superpowers/specs/2026-12-20-app-token-expiry-long-agent-runs-design.md`).
> Part B, keeping the token valid for agent steps over 60 minutes, is ⛔ blocked on a
> human decision about credentials. It has no plan yet.

**Goal:** On GitHub, when `git push` or `gh` fails with an authentication error, the
implementing agent stops and reports the error. It does not go looking for other
credentials.

**Architecture:** One extra paragraph in the GitHub branch of the closing instructions
that `scripts/build-agent-prompt.sh` writes. Both agents (Claude and OpenCode) get the
same prompt file, so both receive the rule.

**Tech Stack:** Bash, the fixture-driven test in `tests/run-build-agent-prompt-tests.sh`.

**Global Constraints:** No `.github/workflows/` change. The Azure DevOps prompt
branches stay byte-for-byte unchanged.

---

### Task 1: Prompt rule — stop on an auth failure

**Files:** `scripts/build-agent-prompt.sh`, `tests/run-build-agent-prompt-tests.sh`

- [ ] **Step 1: Write the failing test.** In `tests/run-build-agent-prompt-tests.sh`,
  directly after the `section "issue body still reaches the agent"` assertions (after
  the `Closes #42` assertion), add:

```bash
section "auth failure — stop, do not hunt for credentials (#974)"

p="$(build)"
assert_contains "$p" "authentication error" "github prompt names the auth-failure case"
assert_contains "$p" "do NOT look for other credentials" "github prompt forbids the credential hunt"
assert_contains "$p" "name the failed command and its error" "github prompt asks for the error in the closing message"
```

  In the `PROMPT_FORGE=azdo` section, after the existing `az_tail` assertions, add:

```bash
assert_not_contains "$az_tail" "do NOT look for other credentials" "azdo prompt has no GitHub auth-failure rule"
```

- [ ] **Step 2: Run the test and confirm it fails.**
  Run: `bash tests/run-build-agent-prompt-tests.sh`
  Expected: the three new GitHub assertions FAIL. The azdo assertion passes.

- [ ] **Step 3: Implement.** In `scripts/build-agent-prompt.sh`, inside the final
  `else` branch (the GitHub one, after the `searches for that exact phrase` line), add:

```bash
    printf '\n'
    printf 'If git push or gh fails with an authentication error (HTTP 401,\n'
    printf '"Bad credentials", "could not read Username"), the pipeline token has\n'
    printf 'expired. Stop working: do NOT look for other credentials (no reading of\n'
    printf '~/.git-credentials, ~/.config/gh, or the environment for tokens). Your\n'
    printf 'commits are kept. End the run with a closing message, and in it\n'
    printf 'name the failed command and its error.\n'
```

  The test strings `authentication error`, `do NOT look for other credentials`
  and `name the failed command and its error` must appear exactly as above.

- [ ] **Step 4: Run the test and confirm it passes.**
  Run: `bash tests/run-build-agent-prompt-tests.sh`
  Expected: all assertions PASS.

- [ ] **Step 5: Run the full suite and lint.**
  Run: `bash tests/run-all.sh && shellcheck -x -e SC1091 scripts/build-agent-prompt.sh tests/run-build-agent-prompt-tests.sh`
  Expected: exit 0.

- [ ] **Step 6: Commit.**

```bash
git add scripts/build-agent-prompt.sh tests/run-build-agent-prompt-tests.sh
git commit -m "fix(prompt): stop on an auth failure instead of hunting credentials (#974)"
```
