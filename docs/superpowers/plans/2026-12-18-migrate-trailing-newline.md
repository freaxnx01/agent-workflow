# migrate-consumers: keep the stub's trailing newline — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `--to` and `--rename-flow` write back a stub whose trailing newlines match the original byte for byte.

**Architecture:** The main loop in `scripts/migrate-consumers.sh` reads the stub with a sentinel so command substitution keeps its trailing newlines. After the rewrites (which go through `$(…)` and lose them again), it re-appends the original's newline suffix before the compare and the write. `rewrite_pin` and `rewrite_flow` do not change.

**Tech Stack:** Bash 5, `tests/run-script-tests.sh` (Layer 1), `tests/mocks/gh`.

**Spec:** `docs/superpowers/specs/2026-12-18-migrate-trailing-newline-design.md`

## Global Constraints

- `shellcheck -x` clean.
- The full Layer-1 suite passes (`bash tests/run-all.sh`).
- Do not touch the `--fix-perms` write (`"$new"$'\n'`) or the `--add-milestone-guard` write (`"$stub"$'\n'`). Both are deliberate normalisation and out of scope.
- Do not edit the awk bodies of `rewrite_pin` or `rewrite_flow`.

## Review Focus

- **A stub that ends in `\n` (the fleet's real case).** It must still end in exactly `\n` after `--rename-flow`. The Task 1 test pins this.
- **A stub with no trailing newline.** It must not gain one. The Task 1 test pins this.
- **`--to` and `--rename-flow` share the write.** Both get a fixture in Task 1.
- **A test that decodes via `$(… | base64 -d)`.** That decode strips the newline and hides the bug. Task 1 decodes with a sentinel.
- **"No change needed" detection.** It must still fire for an already-migrated stub whose content is exact. The existing tests plus the unchanged compare line cover this.

---

### Task 1: Preserve the trailing newline on the `--to` / `--rename-flow` write

**Files:** `scripts/migrate-consumers.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Consumes: the main loop's `content`, `new`, `put_stub <repo> <sha> <content> <message>` (unchanged).
- Produces: nothing new for other tasks.

- [ ] **Step 1: Write the failing test**

Add a new section to `tests/run-script-tests.sh` directly after the
`section "migrate-consumers — inventory flags stubs that under-grant (#434)"`
block (which ends `rm -rf "$mig_tmp"`). Use the same gh-mock map pattern as that block:

```bash
section "migrate-consumers — a rewrite keeps the stub's trailing newline (#463)"

eol_tmp="$(mktemp -d)"
printf 'deadbeef\n' > "$eol_tmp/sha"
EOL_STUB=$'jobs:\n  claude:\n    uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v1\n    with:\n      pre-preview: true'
printf '%s\n' "$EOL_STUB" | base64 -w0 > "$eol_tmp/nl.b64"
printf '%s'   "$EOL_STUB" | base64 -w0 > "$eol_tmp/nonl.b64"
# ORDER MATTERS: the mock returns the first match, and only the sha call carries `.sha`.
printf '.sha\t%s\nrepos/o/nl/contents\t%s\nrepos/o/nonl/contents\t%s\n' \
  "$eol_tmp/sha" "$eol_tmp/nl.b64" "$eol_tmp/nonl.b64" > "$eol_tmp/map"

eol_written() {  # <repo> [args...] ; prints the decoded content= of the PUT, bytes exact
  : > "$eol_tmp/log"
  local repo="$1"; shift
  PATH="$MOCKS:$PATH" GH_MOCK_LOG="$eol_tmp/log" GH_MOCK_STDOUT_MAP="$eol_tmp/map" \
    CONSUMERS="$repo" bash "$MIGRATE" "$@" --apply >/dev/null 2>&1 || true
  grep -o 'content=[A-Za-z0-9+/=]*' "$eol_tmp/log" | head -1 | sed 's/^content=//' | base64 -d
}

# A $(…) decode would strip the very newline under test, so read with a sentinel.
got="$(eol_written o/nl --rename-flow; printf .)"; got="${got%.}"
assert_equals "$got" "${EOL_STUB/pre-preview:/ai-review-human-merge:}"$'\n' \
  "--rename-flow keeps a trailing newline (all 40 fleet stubs lost theirs)"

got="$(eol_written o/nonl --rename-flow; printf .)"; got="${got%.}"
assert_equals "$got" "${EOL_STUB/pre-preview:/ai-review-human-merge:}" \
  "  → and does not add one where there was none"

got="$(eol_written o/nl --to v2; printf .)"; got="${got%.}"
assert_equals "$got" "${EOL_STUB/@v1/@v2}"$'\n' "--to keeps a trailing newline"

got="$(eol_written o/nonl --to v2; printf .)"; got="${got%.}"
assert_equals "$got" "${EOL_STUB/@v1/@v2}" "  → and does not add one where there was none"
rm -rf "$eol_tmp"
```

- [ ] **Step 2: Run the suite and confirm the new assertions fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -A2 '#463'`
Expected: the two "keeps a trailing newline" assertions FAIL. The two "does not add one" assertions already pass.

- [ ] **Step 3: Implement in `scripts/migrate-consumers.sh`, main loop**

- Where `content` is read (currently `content="$(printf '%s' "$blob" | base64 -d)"`), read it bytes-exact with a sentinel:
  `content="$(printf '%s' "$blob" | base64 -d; printf .)"; content="${content%.}"`.
  Add a short comment that `$(…)` drops trailing newlines (#463).
- After the `if [[ "$RENAME_FLOW" == "true" ]]; then … rewrite_flow … fi` block and **before** `if [[ "$new" == "$content" ]]`, re-append the original suffix:
  `new+="${content##*[!$'\n']}"`.
  Add a comment explaining that the rewrites run through `$(…)`, which strips the suffix.
- Leave everything else alone. `--fix-perms` now receives an exact `content`, but it rebuilds `new` through `$(…)` and appends `$'\n'` as before, so its output is unchanged for every stub that ended in one newline.

- [ ] **Step 4: Run the suite and lint**

Run: `bash tests/run-all.sh && shellcheck -x -e SC1091 scripts/migrate-consumers.sh tests/run-script-tests.sh`
Expected: all green, including the existing `--fix-perms` assertion `the written stub is exactly the rewriter's output`, and no shellcheck findings.

- [ ] **Step 5: Commit**

```bash
git add scripts/migrate-consumers.sh tests/run-script-tests.sh
git commit -m "fix(migrate): keep the stub's trailing newline on --to and --rename-flow

Command substitution stripped it on read and after each rewrite, so every
stub migrated by #451 lost its final newline.

Closes #463"
```
