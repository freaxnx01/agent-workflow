#!/usr/bin/env bash
#
# run-enrich-batch-doc-tests.sh — Layer-1 checks on commands/enrich-batch.md
# (#453). The command is a prompt, not a script, so these assert the shape the
# batch session depends on:
#   - selection through autopilot-candidates.sh, narrowed by number or milestone;
#   - three groups, an interview before and after dispatch;
#   - one worktree subagent per issue under the enrich.md Cost rules;
#   - housekeeping of locks, drafts and worktrees;
#   - a scope boundary that never dispatches, reviews or merges.
#
# Usage: tests/run-enrich-batch-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/commands/enrich-batch.md"

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}

# check NAME TEXT PATTERN [grep flags] — assert PATTERN matches TEXT.
check() {
  local name="$1" text="$2" pattern="$3" flags="${4:--E}"
  # Here-string, not `printf | grep -q`: grep -q exits on the first match and
  # printf dies of SIGPIPE before it finished writing, which pipefail reports
  # as "no match" (#660).
  if grep -q "$flags" -- "$pattern" <<< "$text"; then
    pass "$name"
  else
    fail "$name" "no match for: $pattern"
  fi
}

# section HEADING-REGEX — the lines from the first heading matching the regex
# up to the next heading of any level. Lines inside ``` fences are never
# headings: a `# comment` in a bash block must not end the section.
section() {
  [[ -f "$DOC" ]] || return 0
  awk -v re="$1" '
    /^```/{fence=!fence}
    !fence && on && /^#+ /{exit}
    !fence && /^#+ / && $0 ~ re {on=1}
    on{print}
  ' "$DOC"
}

if [[ -f "$DOC" ]]; then
  pass "commands/enrich-batch.md exists"
  doc="$(cat "$DOC")"
else
  fail "commands/enrich-batch.md exists" "missing: $DOC"
  doc=""
fi

# 1. Frontmatter.
frontmatter="$(awk 'NR==1 && /^---$/{on=1; next} on && /^---$/{exit} on{print}' "$DOC" 2>/dev/null || true)"
check "frontmatter has description:" "$frontmatter" '^description: '
check "frontmatter has argument-hint:" "$frontmatter" '^argument-hint: '
check "argument-hint takes --repo" "$frontmatter" '--repo <owner/name>' -F

# 2. Forge detection; non-GitHub forges unsupported.
check "sources detect-forge.sh" "$doc" 'detect-forge\.sh'
check "has a Forgejo or Other forges heading" "$doc" '^## (Forgejo|Other forges)'
check "says other forges are not supported" "$doc" 'not supported|GitHub-only' -Ei

# 3. Selection.
check "sources autopilot-candidates.sh" "$doc" 'autopilot-candidates\.sh'
check "calls autopilot_candidates" "$doc" 'autopilot_candidates '
check "mentions --milestone" "$doc" '--milestone' -F

# 4. Grouping.
for group in 'quick and clear' 'needs decisions' 'cause-finding'; do
  check "names the '$group' group" "$doc" "$group" -Fi
done

# 5. Interview first.
first="$(section 'Interview first')"
check "has an Interview first heading" "$first" '^#+ .*Interview first'
check "interview first uses AskUserQuestion" "$first" 'AskUserQuestion' -F
check "interview first passes answers as [confirmed]" "$first" '[confirmed]' -F
check "interview first recommends an option" "$first" 'recommend' -Fi

# 6. Dispatch.
check "mentions isolation" "$doc" 'isolation' -F
check "mentions worktree" "$doc" 'worktree' -F
check "runs /enrich <n> --headless" "$doc" '--headless' -F
check "links enrich.md#cost-rules" "$doc" 'enrich.md#cost-rules' -F
check "states which model it picked" "$doc" 'which model' -Fi
check "every subagent prompt carries the confirmed answers" "$doc" 'every (subagent )?prompt.*confirmed' -Ei

# 7. Bugs.
check "bugs are reproduced" "$doc" 'reproduc' -Fi
check "unreproducible bugs go to needs-human" "$doc" 'needs-human' -F
bad_playwright="$(printf '%s\n' "$doc" | grep -F 'Playwright' | grep -Eiv 'e\.g\.|for example|such as' || true)"
if [[ -z "$bad_playwright" ]]; then
  pass "Playwright is only ever an example"
else
  fail "Playwright is only ever an example" "mandated on: $bad_playwright"
fi

# 8. Interview after.
after="$(section 'Interview after')"
check "has an Interview after heading" "$after" '^#+ .*Interview after'
check "interview after asks about [med] assumptions" "$after" '[med]' -F
check "interview after amends" "$after" 'amend' -Fi
check "interview after names the spec" "$after" 'spec' -Fi
check "interview after names the plan" "$after" 'plan' -Fi
check "interview after names the issue body" "$after" 'issue body' -Fi

# 9. Housekeeping.
house="$(section 'Housekeeping')"
check "has a Housekeeping heading" "$house" '^#+ .*Housekeeping'
check "releases enrichment-ongoing locks" "$house" '--remove-label enrichment-ongoing' -F
check "saves cut-off drafts to the scratchpad" "$house" 'scratchpad' -Fi
check "removes worktrees only when clean" "$house" 'clean' -F
# shellcheck disable=SC2016  # literal $wt: the doc text, not an expansion
check "tests cleanliness with status --porcelain" "$house" 'git( -C "\$wt")? status --porcelain' -E
check "removes worktrees only with nothing missing from main" "$house" 'missing from main|not on main' -Ei
check "checks commits against origin/main" "$house" 'origin/main..HEAD' -F
# shellcheck disable=SC2016  # literal $wt: the doc text, not an expansion
check "falls back to git cherry for rebased merges" "$house" 'git -C "$wt" cherry origin/main' -F
check "fetches origin before comparing" "$house" 'fetch origin' -F
check "records the landing order" "$house" 'landing order' -Fi

# 10. Scope boundary.
scope="$(section 'Scope boundary')"
check "has a Scope boundary heading" "$scope" '^#+ .*Scope boundary'
check "never applies ai-implement" "$scope" 'never.*ai-implement|ai-implement.*never' -Ei

# 10b. Outside the target repo (#618).
pre="$(section 'Step 0')"
check "has a Step 0 for target repo and credentials" "$pre" '^#+ .*Step 0.*(Target|credentials)' -Ei
check "Step 0 is a no-op in the in-repo case" "$pre" 'no-op|nothing below changes' -Ei
check "Step 0 takes --repo" "$pre" '--repo <owner/name>' -F
check "Step 0 resolves the target clone" "$pre" 'target clone' -Fi
check "Step 0 verifies the clone's origin" "$pre" 'remote get-url origin' -F
check "Step 0 falls back to the autopilot clone" "$pre" 'sync_autopilot_clone' -F
check "Step 0 probes label write with gh label" "$pre" 'gh label (create|edit) enrichment-ongoing' -E
check "Step 0 keeps the cache clone out of the autopilot lane's" "$pre" 'AUTOPILOT_CACHE_DIR' -F
check "Step 0 probe reads the label before writing it" "$pre" 'gh label list --repo' -F
check "Step 0 probe can undo a label it created" "$pre" 'gh label delete enrichment-ongoing' -F
# The batch worktrees are in info/exclude, so `status --porcelain` on the shared
# cache clone reads clean while another session has subagents mid-run (#618).
check "Step 0 detects a concurrent session with worktree list" "$pre" 'worktree list --porcelain' -F
check "Step 0 orders the check before the sync" "$pre" 'sync_autopilot_clone "<owner/name>"   # clone already there? run the worktree check below first' -F
check "Step 0 looks for the other session's enrich worktrees" "$pre" '\.worktrees/enrich-' -F
check "Step 0 resolves the target's default branch" "$pre" 'symbolic-ref --short refs/remotes/origin/HEAD' -F
check "Step 0 finds the wrapper with direnv status" "$pre" 'direnv status' -F
# shellcheck disable=SC2016  # backticks are markdown in the doc text, not a subshell
check "Step 0 accepts both direnv allowed spellings" "$pre" '`true` or `0`' -F
check "Step 0 wraps with direnv exec" "$pre" 'direnv exec' -F
check "Step 0 stops before dispatch when nothing can write labels" "$pre" 'before dispatch|do not dispatch' -Ei
check "Step 0 never logs in interactively" "$pre" 'interactive login' -Fi

disp="$(section 'Step 4')"
check "isolation worktree only when cwd is the target" "$disp" 'only when.*(cwd|current).*target' -Ei
check "creates the worktree in the target clone" "$disp" 'git -C <clone> worktree add <clone>/.worktrees/enrich-<n> -b enrich/<n> origin/main' -F
check "clears an existing worktree before re-dispatching an issue" "$disp" 'git -C <clone> worktree remove --force <clone>/.worktrees/enrich-<n>' -F
check "never clears a worktree this session did not dispatch" "$disp" 'worktree this session dispatched' -F
check "prompt names the worktree path and branch" "$disp" 'Your worktree' -F
check "prompt carries the auth wrapper" "$disp" '<wrapper> gh' -F
# shellcheck disable=SC2016  # literal $GH_TOKEN: the doc text, not an expansion
check "prompt bridges GH_TOKEN to GITHUB_TOKEN for push" "$disp" 'GITHUB_TOKEN="\$\{GH_TOKEN:-\$GITHUB_TOKEN\}"' -E
check "prompt never carries a token value" "$disp" 'never.*token' -Ei

# shellcheck disable=SC2016  # literal $clone: the doc text, not an expansion
check "cleanup removes the worktree via the owning clone" "$house" 'git -C "\$clone" worktree remove' -E
check "cleanup derives the clone from the git common dir" "$house" 'git-common-dir' -F

# 11. Self-improvement closing line.
last="$(grep -v '^[[:space:]]*$' "$DOC" 2>/dev/null | tail -n 1 || true)"
if [[ "$last" == 'If you run into blockers, find a solution and update this command for the future.' ]]; then
  pass "ends with the self-improvement line"
else
  fail "ends with the self-improvement line" "last line: $last"
fi

# 12. Listed in the command docs.
for listing in commands/README.md docs/COMMAND-CHEATSHEET.md; do
  if grep -qF '/enrich-batch' "$ROOT/$listing"; then
    pass "$listing lists /enrich-batch"
  else
    fail "$listing lists /enrich-batch"
  fi
done

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
