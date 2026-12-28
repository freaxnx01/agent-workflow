#!/usr/bin/env bash
#
# run-enrich-robustness-doc-tests.sh — Layer-1 checks on commands/enrich.md for
# the headless blockers of #455. The GitHub and Headless sections are prompts,
# not scripts, so these assert the shape each fix depends on:
#   D2  comments are read as JSON, never in flaky text mode;
#   D3  label edits run under with_backoff and are read back;
#   D1  Step 5 always goes through a PR on docs/enrich-<n>;
#   D5  a cut-off run resumes from its pushed draft branch;
#   D4  ad-hoc files go in a per-issue scratchpad subfolder;
#   D6  a refused compound snippet may be split once.
#
# Usage: tests/run-enrich-robustness-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/commands/enrich.md"

PASS=0
FAIL=0
FAIL_NAMES=()

section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}

# slice <text> <start-regex> <stop-regex> — from the first line matching start
# up to, not including, the next line matching stop. Here-string input: an awk
# that exits early must never sit at the end of a pipe (#831).
slice() {
  awk -v a="$2" -v b="$3" '$0 ~ a {on=1; print; next} on && $0 ~ b {exit} on {print}' <<< "$1"
}

assert_has() { # <name> <text> <fixed-string>
  if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "missing: $3"; fi
}
assert_lacks() { # <name> <text> <fixed-string>
  if grep -qF -- "$3" <<< "$2"; then fail "$1" "found: $3"; else pass "$1"; fi
}

doc="$(cat "$DOC")"
github="$(slice "$doc" '^## GitHub$' '^## ')"
headless="$(slice "$doc" '^## Headless mode$' '^## ')"
[[ -n "$github" && -n "$headless" ]] \
  || { printf 'could not slice the GitHub/Headless sections of %s\n' "$DOC" >&2; exit 1; }

# step <n> — the GitHub section's "### Step <n> — …", up to the next ##/### heading.
step() { slice "$github" "^### Step $1 " '^(## |### )'; }

# --- D2: comments as JSON ----------------------------------------------------

section "comments are read as JSON (D2)"

# shellcheck disable=SC2016  # literal doc text, not an expansion
assert_lacks "no text-mode comment read in the GitHub section" "$github" 'gh issue view $ISSUE --comments'
assert_has "Step 1 reads comments as JSON" "$(step 1)" '--json comments'
assert_has "Step 2.5's re-check reads comments as JSON" "$(step 2.5)" '--json comments'

# --- D3: label edits retried and read back -----------------------------------

section "label edits are retried and read back (D3)"

both="$github"$'\n'"$headless"
# Scan prose as well as fences: the [Never wait] lock release was an inline
# `gh issue edit …` in a numbered list, so a fences-only scan missed the one
# edit whose transient failure strands the issue for the whole lock window.
# `(with_backoff )?` is optional-greedy and grep is leftmost-longest, so a
# wrapped edit is captured together with its wrapper.
# shellcheck disable=SC2016  # literal doc text, not an expansion
edits="$(grep -oE '(with_backoff )?gh issue edit [^`]*--(add|remove)-label[^`]*' <<< "$both" || true)"
bare="$(grep -Ev '^with_backoff ' <<< "$edits" || true)"
if [[ -n "$edits" && -z "$bare" ]]; then
  pass "every label edit runs under with_backoff, fenced or inline"
else
  fail "every label edit runs under with_backoff, fenced or inline" "bare: $bare"
fi

# Each fence that calls with_backoff must source the helper itself: fences run
# as separate shells, so a function sourced in an earlier fence is gone.
unsourced="$(awk '
  /^```bash$/ { f = 1; wb = 0; src = 0; n++; next }
  f && /^```$/ { f = 0; if (wb && !src) print n; next }
  f && /with_backoff/ { wb = 1 }
  f && /gh-retry\.sh/ { src = 1 }
' <<< "$both")"
if [[ -z "$unsourced" ]]; then
  pass "every fence using with_backoff sources gh-retry.sh"
else
  fail "every fence using with_backoff sources gh-retry.sh" "fences: $unsourced"
fi

assert_lacks "comments are never retried" "$both" 'with_backoff gh issue comment'
assert_has "Step 2.5 reads the lock label back" "$(step 2.5)" 'index("enrichment-ongoing") != null'
assert_has "Step 6 reads the released lock back" "$(step 6)" 'index("enrichment-ongoing") == null'

# Sourcing gh-retry.sh turns on `set -euo pipefail`, so an exhausted with_backoff
# aborts the fence and the read-back below it never runs. Both sites must say
# that no output means the same as `false`.
assert_has "Step 2.5 covers a read-back that never runs" "$(step 2.5)" 'including no output at all'
assert_has "Step 6 covers a read-back that never runs" "$(step 6)" 'No output counts as'

# --- D1: Step 5 always goes through a PR -------------------------------------

section "Step 5 always goes through a PR (D1)"

s5="$(step 5)"
assert_lacks "Step 5 never pushes at main" "$s5" ':main'
assert_lacks "the unprotected direct-push branch is gone" "$s5" 'push at main directly'
# shellcheck disable=SC2016  # literal doc text
assert_has "the draft branch is docs/enrich-\$ISSUE" "$s5" 'HEAD:docs/enrich-$ISSUE'
assert_has "Step 5 quotes the base rule" "$s5" 'All changes go through a PR, including docs-only ones'
assert_has "Step 5 names the classifier refusal" "$s5" 'Merge Without Review'
# shellcheck disable=SC2016  # literal doc text
assert_has "the unprotected path checks the PR's files first" "$s5" 'gh pr diff docs/enrich-$ISSUE --name-only'
assert_has "Step 5 merges the PR" "$s5" 'gh pr merge'

# --- D5: resume from the pushed draft ----------------------------------------

section "a cut-off run resumes from its pushed draft (D5)"

s26="$(step 2.6)"
# shellcheck disable=SC2016  # literal doc text
checkpoint='git push --force-with-lease -u origin HEAD:docs/enrich-$ISSUE'
# shellcheck disable=SC2016  # literal doc text
assert_has "Step 2.6 looks for the draft branch" "$s26" 'git ls-remote --heads origin docs/enrich-$ISSUE'
# shellcheck disable=SC2016  # literal doc text
assert_has "Step 2.6 looks for a PR in any state" "$s26" 'gh pr list --head docs/enrich-$ISSUE --state all'
assert_has "Step 2.6 cites why local drafts cannot survive" "$s26" 'autopilot-clone.sh'
assert_has "Step 2.6 routes a merged PR past Step 5" "$s26" 'Step 5.5'
# A --rebase merge appends no `(#N)`, so the landed files come from the PR itself.
assert_has "Step 2.6 names a merged PR's files from the PR" "$s26" 'gh pr diff <number> --name-only'
# shellcheck disable=SC2016  # literal doc text
assert_lacks "Step 2.6 does not search the log for the issue number" "$s26" '--grep "#$ISSUE"'
assert_has "Step 3 checkpoints the spec" "$(step 3)" "$checkpoint"
assert_has "Step 4 checkpoints the plan" "$(step 4)" "$checkpoint"
assert_has "quick-mode specs carry their assumptions" "$(step 3)" '## Assumptions'

# --- D4 / D6: scratchpad and compound snippets -------------------------------

section "scratchpad subfolder and compound snippets (D4, D6)"

scratch="$(slice "$github" '^### Scratch files$' '^(## |### )')"
# shellcheck disable=SC2016  # literal doc text
assert_has "ad-hoc files go in a per-issue scratchpad subfolder" "$scratch" '<scratchpad>/enrich-$ISSUE/'
assert_has "no helper script named after a stdlib module" "$scratch" 'standard-library module'
assert_has "Python helpers run isolated" "$scratch" 'python3 -I'
assert_has "Step 7 removes the subfolder" "$(step 7)" '<scratchpad>/enrich-'

never="$(slice "$headless" '^### Never wait$' '^(## |### )')"
assert_has "a refused compound snippet may be split once" "$never" 'separate plain commands'
assert_has "a refused plain command still stops" "$never" 'single plain command'

# --- summary -----------------------------------------------------------------

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf '  failed: %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
