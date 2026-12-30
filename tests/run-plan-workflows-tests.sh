#!/usr/bin/env bash
#
# run-plan-workflows-tests.sh — Layer-1 tests for scripts/lib/plan-workflows.sh
# and the command text that calls it (#664): /enrich Step 5.5 warns, and
# /gh:implement's Workflow-file guard stops.
#
# The command tests run the doc's ```bash fences, not grep them: each fence is
# pulled out of its section and executed against fixture plans, with `gh`
# replaced by a stub that serves fixtures and logs every call.
#
# Usage: tests/run-plan-workflows-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
# shellcheck disable=SC2016  # backticks and paths in single quotes are literal text, not expansions
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/plan-workflows.sh"
ENRICH="$ROOT/commands/enrich.md"
IMPLEMENT="$ROOT/commands/gh/implement.md"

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
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi
}
assert_has() {
  if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "missing: $2 | in: $3"; fi
}
assert_lacks() {
  if [[ "$3" == *"$2"* ]]; then fail "$1" "unexpected: $2 | in: $3"; else pass "$1"; fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# shellcheck source=../scripts/lib/plan-workflows.sh
source "$LIB"

# fences <file> <heading> — the ```bash fences under the level-2/3 heading whose
# text starts with <heading>, up to the next heading of the same or higher level.
fences() {
  awk -v want="$2" '
    /^##+ / {
      level = match($0, /[^#]/) - 1
      if (on && level <= onlevel) on = 0
      if (index($0, substr($0, 1, level) " " want) == 1) { on = 1; onlevel = level }
    }
    on && /^```bash$/ { code = 1; next }
    code && /^```$/ { code = 0; next }
    code && on { print }
  ' "$1"
}

# --- fixture plans ----------------------------------------------------------

cat > "$WORK/plan-workflow.md" <<'EOF'
# Plan

The goal mentions `.github/workflows/prose.yml` in passing; that is not a write.

#### Add the check

**Files:**
- Create: `.github/workflows/check-a.yml`
- Modify: `.github/workflows/lint.yml:10-30`
- Test: `.github/workflows/never-listed.yml`
- Create: `scripts/check.sh`

#### Example block

```markdown
- Modify: `.github/workflows/inside-fence.yml`
```

**Delete:** `.github/workflows/old.yml`
EOF

cat > "$WORK/plan-clean.md" <<'EOF'
#### Docs only

**Files:**
- Modify: `commands/enrich.md`
- Test: `tests/run-x.sh`

Mentions `.github/workflows/lint.yml` as prose only.
EOF

# --- detection --------------------------------------------------------------

section "plan_workflow_paths"

got="$(plan_workflow_paths < "$WORK/plan-workflow.md")"
want=$'.github/workflows/check-a.yml\n.github/workflows/lint.yml\n.github/workflows/old.yml'
assert_eq "create, modify and delete lines are found; prose, Test: and fenced lines are not" "$want" "$got"

got="$(plan_workflow_paths < "$WORK/plan-clean.md")"
assert_eq "a plan with no workflow writes yields nothing" "" "$got"

got="$(plan_workflow_paths < /dev/null; echo "rc=$?")"
assert_eq "empty input yields nothing and exits 0" "rc=0" "$got"

# A plan quoted inside a four-backtick block holds its own three-backtick example;
# the inner fence must not end the outer one.
{
  printf '%s\n' '````markdown' '```markdown' '- Modify: `.github/workflows/nested.yml`' '```' \
    '- Delete: `.github/workflows/nested-two.yml`' '````' '- Create: `.github/workflows/real.yml`'
} > "$WORK/plan-nested.md"
got="$(plan_workflow_paths < "$WORK/plan-nested.md")"
assert_eq "a nested shorter fence does not end the outer fence" ".github/workflows/real.yml" "$got"

# Trailing commentary on a file line is normal in this repo's plans, and a hard
# stop has no override — so a workflow path named in a comment about another file
# is not a write.
{
  printf '%s\n' \
    '- Modify: `docs/CONSUMER-SETUP.md` — document the `.github/workflows/agent.yml` stub' \
    '- Modify: `scripts/a.sh` — see `gates` for context'
} > "$WORK/plan-commentary.md"
got="$(plan_workflow_paths < "$WORK/plan-commentary.md")"
assert_eq "a workflow path in a file line's trailing commentary is not a write" "" "$got"

{
  printf '%s\n' \
    '- Create: `.github/workflows/commented.yml` — the new lint job' \
    '- Rename: `.github/workflows/from.yml` → `.github/workflows/to.yml`' \
    '- Create: .github/workflows/no-backticks.yml'
} > "$WORK/plan-paths.md"
got="$(plan_workflow_paths < "$WORK/plan-paths.md")"
want=$'.github/workflows/commented.yml\n.github/workflows/from.yml\n.github/workflows/no-backticks.yml\n.github/workflows/to.yml'
assert_eq "a real write survives commentary; rename names both paths; a bare path still counts" "$want" "$got"

section "plan_workflow_paths reads Files blocks (#1106)"

# writes_in <label> <want> <line>... — the workflow paths of a plan made of these lines.
writes_in() {
  local label="$1" want="$2"
  shift 2
  assert_eq "$label" "$want" "$(printf '%s\n' "$@" | plan_workflow_paths)"
}

wf='.github/workflows'
writes_in "a path on a one-line Files entry is a write" "$wf/a.yml" \
  "**Files:** \`$wf/a.yml\`, \`tests/x.sh\`"
writes_in "an unquoted path on the Files line is a write" "$wf/a.yml" "**Files:** $wf/a.yml"
writes_in "bullets under a Files line are writes" "$wf/a.yml"$'\n'"$wf/b.yml"$'\n'"$wf/c.yml" \
  '**Files:**' '' "- \`$wf/a.yml\`" "- $wf/b.yml" "- Modify (docs only): \`$wf/c.yml\`"
writes_in "paths nested under a Create bullet are writes" "$wf/a.yml" \
  '**Files:**' '' '- Create:' "  - \`$wf/a.yml\`"
writes_in "a none line that names a workflow is not a write" "" "**Files:** none (see \`$wf/a.yml\`)"
writes_in "Read, Test and Do-not-modify bullets are not writes" "" \
  '**Files:**' "- Read: \`$wf/a.yml\`" "- Test: \`$wf/b.yml\`" "- Test (e2e): \`$wf/c.yml\`" \
  "- **Do not modify:** \`$wf/d.yml\`" '- `scripts/x.sh`'
writes_in "paths nested under Read and Test bullets are not writes" "" \
  '**Files:**' '- Read:' "  - \`$wf/a.yml\`" '- Test:' "  - \`$wf/b.yml\`"
writes_in "commentary on the Files line is not a write" "" "**Files:** \`scripts/x.sh\` — see \`$wf/a.yml\`"
writes_in "a bullet after the block is not a write" "" \
  '**Files:**' '- `scripts/x.sh`' '' "- \`$wf/a.yml\`"
writes_in "a Files block inside a fence is not a write" "" \
  '```markdown' '**Files:**' "- \`$wf/a.yml\`" '```'

section "plan_section"

# Built with printf, not a heredoc, so no level-2 heading sits at column 0 of this
# file: plans are inlined into issue bodies, and tools that split a body on `## `
# would cut through a heredoc fixture.
printf '%s\n' \
  'Original description.' \
  '- Create: `.github/workflows/in-description.yml`' \
  '' '## Implementation Plan' '' \
  '- Create: `.github/workflows/in-plan.yml`' \
  '' '## Spec' '' \
  '- Create: `.github/workflows/after-plan.yml`' > "$WORK/body.md"
got="$(plan_section < "$WORK/body.md" | plan_workflow_paths)"
assert_eq "only the Implementation Plan section is scanned" ".github/workflows/in-plan.yml" "$got"
got="$(printf 'no plan here\n- Create: `.github/workflows/x.yml`\n' | plan_section | plan_workflow_paths)"
assert_eq "a body without the section yields nothing" "" "$got"

# Precondition 5 accepts the heading as a case-insensitive prefix
# (`grep -qi '^## Implementation Plan'`), so the guard has to see those bodies
# too — otherwise they dispatch with the guard finding nothing.
for heading in '## Implementation plan' '## Implementation Plan (revised)' '## IMPLEMENTATION PLAN'; do
  printf '%s\n' 'Original description.' '' "$heading" '' \
    '- Create: `.github/workflows/in-plan.yml`' > "$WORK/body-heading.md"
  got="$(plan_section < "$WORK/body-heading.md" | plan_workflow_paths)"
  assert_eq "the section is found under '$heading'" ".github/workflows/in-plan.yml" "$got"
done

# writing-plans puts its own level-2 sections between the plan header and the
# tasks (#839). They are part of the plan: only a heading /enrich writes around
# the plan ends the section.
printf '%s\n' \
  'Original description.' \
  '' '## Implementation Plan' '' \
  '# Some Plan' '' '**Goal:** fix it.' '' \
  '## Global Constraints' '' '- Keep it small.' '' \
  '## Review Focus' '' '- Check the edge.' '' \
  '---' '' '### Task 1: Do it' '' \
  '**Files:** `.github/workflows/in-task.yml`' '' \
  '- Modify: `.github/workflows/in-task.yml`' '' \
  '## Spec' '' \
  '- Create: `.github/workflows/after-plan.yml`' > "$WORK/body-plan-headings.md"
got="$(plan_section < "$WORK/body-plan-headings.md" | plan_workflow_paths)"
assert_eq "a plan's own ## sections do not end the section (#839)" ".github/workflows/in-task.yml" "$got"

# Every heading /enrich writes around the plan ends it — each one, on its own.
while IFS= read -r end_heading; do
  printf '%s\n' '## Implementation Plan' '' '- Create: `.github/workflows/in-plan.yml`' '' \
    "## $end_heading" '' '- Create: `.github/workflows/after.yml`' > "$WORK/body-end.md"
  got="$(plan_section < "$WORK/body-end.md" | plan_workflow_paths)"
  assert_eq "'## $end_heading' ends the section" ".github/workflows/in-plan.yml" "$got"
done <<< "$PLAN_SECTION_END_HEADINGS"

# Trailing blanks and a CRLF line end still end it — a body edited on Windows.
printf '## Implementation Plan\r\n- Create: `.github/workflows/in-plan.yml`\r\n## Spec  \r\n- Create: `.github/workflows/after.yml`\r\n' \
  > "$WORK/body-crlf.md"
got="$(plan_section < "$WORK/body-crlf.md" | plan_workflow_paths)"
assert_eq "'## Spec' with trailing blanks and CRLF ends the section" ".github/workflows/in-plan.yml" "$got"

# Matching is exact: a plan heading that merely starts like an owned one stays inside.
printf '%s\n' '## Implementation Plan' '' '## Spec coverage' '' \
  '- Create: `.github/workflows/still-plan.yml`' > "$WORK/body-prefix.md"
got="$(plan_section < "$WORK/body-prefix.md" | plan_workflow_paths)"
assert_eq "'## Spec coverage' does not end the section" ".github/workflows/still-plan.yml" "$got"

# The end set is enrich_body_strip_markdown's owned set minus the heading that
# opens the section. If one side changes, this fails.
owned="$(awk '/^OWNED = re.compile\(/{on=1; next} on && /^\)/{on=0} on' "$ROOT/scripts/lib/enrich-body.sh" \
  | sed -nE 's/^[[:space:]]*r"\|?([A-Z][^"]*)"$/\1/p' \
  | { grep -vx 'Implementation Plan' || true; } | sort)"
assert_eq "the end set matches enrich-body.sh's owned headings" \
  "$owned" "$(printf '%s\n' "$PLAN_SECTION_END_HEADINGS" | sort)"

section "body_before_plan"

# The complement of plan_section, for readers that want the human description
# only — classify-task.sh's keyword heuristic (#516).
printf 'Title\nrename a thing\n\n## Implementation Plan\n\n### Task 1: x\nrefactor\n## Spec\n' > "$WORK/bbp.md"
assert_eq "cuts at the plan heading and drops everything after it" \
  $'Title\nrename a thing' "$(body_before_plan < "$WORK/bbp.md")"

printf 'desc\n```\n## Implementation Plan\n```\nmore\n## Implementation plan (revised)\nplan\n' > "$WORK/bbp-fence.md"
assert_eq "a fenced heading does not cut; a suffixed lower-case heading does" \
  $'desc\n```\n## Implementation Plan\n```\nmore' "$(body_before_plan < "$WORK/bbp-fence.md")"

planless=$'just a description\n## Notes\nrefactor'
assert_eq "a planless body passes through unchanged" \
  "$planless" "$(body_before_plan <<< "$planless")"

section "agent_yml_sets_workflows_write"

# No `uses:` names an implement workflow here, so the opt-in cannot be attributed
# to a job and counts — the documented fallback to the unscoped read.
if printf 'jobs:\n  x:\n    with:\n      app-token-workflows-write: true\n' | agent_yml_sets_workflows_write; then
  pass "true is recognised"
else
  fail "true is recognised"
fi
if printf '      # app-token-workflows-write: true\n' | agent_yml_sets_workflows_write; then
  fail "a commented-out line is not recognised"
else
  pass "a commented-out line is not recognised"
fi
if printf '      app-token-workflows-write: false\n' | agent_yml_sets_workflows_write; then
  fail "false is not recognised"
else
  pass "false is not recognised"
fi
if printf '      app-token-pipeline: true\n' | agent_yml_sets_workflows_write; then
  fail "an unrelated input is not recognised"
else
  pass "an unrelated input is not recognised"
fi

# The opt-in belongs to one job. A second job setting it does not opt the
# implement job in.
printf '%s\n' 'jobs:' \
  '  claude:' \
  '    uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2' \
  '    with:' \
  '      issue-number: 1' \
  '  other:' \
  '    uses: freaxnx01/agent-workflow/.github/workflows/chain-dispatch.yml@v2' \
  '    with:' \
  '      app-token-workflows-write: true' > "$WORK/stub-other-job.yml"
if agent_yml_sets_workflows_write < "$WORK/stub-other-job.yml"; then
  fail "another job's opt-in does not count for the implement job"
else
  pass "another job's opt-in does not count for the implement job"
fi

printf '%s\n' 'jobs:' \
  '  claude:   # trigger' \
  '    uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2' \
  '    with:' \
  '      app-token-workflows-write: true' \
  '  other:' \
  '    uses: freaxnx01/agent-workflow/.github/workflows/chain-dispatch.yml@v2' > "$WORK/stub-implement-job.yml"
if agent_yml_sets_workflows_write < "$WORK/stub-implement-job.yml"; then
  pass "the implement job's own opt-in counts"
else
  fail "the implement job's own opt-in counts"
fi

# The legacy stub name is still the implement job.
printf '%s\n' 'jobs:' \
  '  claude:' \
  '    uses: freaxnx01/agent-workflow/.github/workflows/claude-implement.yml@v1' \
  '    with:' \
  '      app-token-workflows-write: true' > "$WORK/stub-legacy.yml"
if agent_yml_sets_workflows_write < "$WORK/stub-legacy.yml"; then
  pass "the legacy claude-implement.yml job's opt-in counts"
else
  fail "the legacy claude-implement.yml job's opt-in counts"
fi

section "warning texts name both options"

for fn in workflow_warning_enrich workflow_stop_implement; do
  out="$("$fn" .github/workflows/check-a.yml)"
  assert_has "$fn lists the path" '`.github/workflows/check-a.yml`' "$out"
  assert_has "$fn names the opt-in input" 'app-token-workflows-write: true' "$out"
  assert_has "$fn names the manual post-merge option" 'manual post-merge step' "$out"
  assert_has "$fn links PIPELINE-APP-SETUP" 'docs/PIPELINE-APP-SETUP.md' "$out"
  assert_has "$fn mentions the App's Workflows permission" 'Workflows permission' "$out"
done
assert_has "the stop text says it does not label" 'not labelling `ai-implement`' "$(workflow_stop_implement x)"
assert_lacks "the enrich text does not stop enrichment" 'STOP' "$(workflow_warning_enrich x)"

# --- the /enrich fence ------------------------------------------------------

section "/enrich Step 5.5 (command text)"

enrich_fence="$(fences "$ENRICH" "Step 5.5")"
if [[ -n "$enrich_fence" ]]; then
  pass "the step has a bash fence"
else
  fail "the step has a bash fence"
fi

run_enrich() {
  local plan="$1" dir="$WORK/enrich-run"
  rm -rf "$dir"; mkdir -p "$dir"
  ( cd "$dir" \
    && HOME="$WORK/home" bash -c "$(printf '%s\n' "$enrich_fence" | sed "s#<plan-file>#$plan#g")" 2>&1 )
}
mkdir -p "$WORK/home/.claude/scripts/lib"
cp "$LIB" "$WORK/home/.claude/scripts/lib/plan-workflows.sh"

out="$(run_enrich "$WORK/plan-workflow.md")"
assert_has "a workflow plan prints the warning" 'This plan creates or edits files under' "$out"
assert_has "the warning lists check-a.yml" '.github/workflows/check-a.yml' "$out"
assert_has "the warning is written to workflow-warning.md" 'app-token-workflows-write: true' "$(cat "$WORK/enrich-run/workflow-warning.md")"

printf '**Files:** `.github/workflows/files-line.yml`, `tests/x.sh`\n' > "$WORK/plan-files-line.md"
out="$(run_enrich "$WORK/plan-files-line.md")"
assert_has "a workflow file named only on a Files line is warned about (#1106)" '.github/workflows/files-line.yml' "$out"

out="$(run_enrich "$WORK/plan-clean.md")"
assert_eq "a clean plan prints nothing" "" "$out"
if [[ -e "$WORK/enrich-run/workflow-warning.md" ]]; then
  fail "a clean plan leaves no workflow-warning.md"
else
  pass "a clean plan leaves no workflow-warning.md"
fi

# A stale warning from an earlier run must not survive a clean re-run.
mkdir -p "$WORK/enrich-run"; echo stale > "$WORK/enrich-run/workflow-warning.md"
( cd "$WORK/enrich-run" && HOME="$WORK/home" bash -c "$(printf '%s\n' "$enrich_fence" | sed "s#<plan-file>#$WORK/plan-clean.md#g")" ) >/dev/null 2>&1
if [[ -e "$WORK/enrich-run/workflow-warning.md" ]]; then
  fail "a clean re-run removes a stale workflow-warning.md"
else
  pass "a clean re-run removes a stale workflow-warning.md"
fi

# The warning section must not make the composed body look like a workflow plan.
body="$(printf '## Dispatch warning: workflow files\n\n'; workflow_warning_enrich .github/workflows/check-a.yml; printf '\n## Implementation Plan\n\n'; cat "$WORK/plan-clean.md")"
assert_eq "the warning section itself is not re-detected as a plan write" "" "$(printf '%s\n' "$body" | plan_workflow_paths)"

section "/enrich keeps the warning in the body and the headless contract"

assert_has "Step 6 places the warning section in the body" '`## Dispatch warning: workflow files`' "$(cat "$ENRICH")"
headless="$(awk '/^## Headless mode$/{on=1; print; next} on && /^## /{exit} on{print}' "$ENRICH")"
assert_lacks "headless mode does not escalate on workflow files" 'workflow' "$headless"

# --- the /gh:implement fence ------------------------------------------------

section "/gh:implement Workflow-file guard (command text)"

implement_fence="$(fences "$IMPLEMENT" "Workflow-file guard")"
if [[ -n "$implement_fence" ]]; then
  pass "the guard has a bash fence"
else
  fail "the guard has a bash fence"
fi

# gh stub: `gh issue view` serves $GH_BODY; `gh api ...contents/...agent.yml`
# serves $GH_STUB base64-encoded. Every call is logged. When $GH_VIEW_FAIL_FILE
# holds a positive count, `gh issue view` fails transiently that many times
# first — the i/o-timeout the guard has to retry.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$*" in
  *"issue view"*)
    fails=0
    [[ -f "${GH_VIEW_FAIL_FILE:-/nonexistent}" ]] && fails=$(cat "$GH_VIEW_FAIL_FILE")
    if (( fails > 0 )); then
      printf '%s' "$(( fails - 1 ))" > "$GH_VIEW_FAIL_FILE"
      echo "dial tcp 140.82.121.5:443: i/o timeout" >&2
      exit 1
    fi
    cat "$GH_BODY" ;;
  *"contents/.github/workflows/agent.yml"*) base64 < "$GH_STUB" ;;
  *"issue edit"*) echo "label applied" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$WORK/bin/gh"

# run_guard <issue-body> <api-stub> [local-stub] [cwd-repo]
# With <local-stub> the run dir carries its own `.github/workflows/agent.yml`,
# and with <cwd-repo> it is a checkout of that repo — the two inputs to the
# guard's "only read the local stub when the cwd is the target repo" check.
# $VIEW_FAILS (default 0) is how many times `gh issue view` fails first.
run_guard() {
  local body="$1" stub="$2" local_stub="${3:-}" cwd_repo="${4:-}" dir="$WORK/guard-run"
  rm -rf "$dir"; mkdir -p "$dir"; : > "$WORK/gh.log"
  printf '%s' "${VIEW_FAILS:-0}" > "$WORK/view-fails"
  if [[ -n "$local_stub" ]]; then
    mkdir -p "$dir/.github/workflows"
    cp "$local_stub" "$dir/.github/workflows/agent.yml"
  fi
  if [[ -n "$cwd_repo" ]]; then
    git -C "$dir" init -q >/dev/null 2>&1
    git -C "$dir" remote add origin "https://github.com/$cwd_repo.git"
    # An insteadOf rewrite must not hide the repo's identity: `git remote
    # get-url` would report the rewritten URL and the cwd would stop matching.
    [[ -z "${CWD_INSTEAD_OF:-}" ]] \
      || git -C "$dir" config "url.$CWD_INSTEAD_OF.insteadOf" "https://github.com/"
  fi
  ( cd "$dir" \
    && PATH="$WORK/bin:$PATH" HOME="$WORK/home" GH_LOG="$WORK/gh.log" GH_BODY="$body" GH_STUB="$stub" \
       GH_VIEW_FAIL_FILE="$WORK/view-fails" \
       bash -c "$(printf '%s\n' "$implement_fence" | sed -e 's#<N>#664#g' -e 's#<owner/repo>#o/r#g')" 2>&1 )
}

# Issue bodies for the guard: a description, then the plan under its heading.
for kind in workflow clean; do
  { printf 'Original description.\n\n## Implementation Plan\n\n'; cat "$WORK/plan-$kind.md"; } > "$WORK/body-$kind.md"
done

for kind in default opted-in; do
  printf '%s\n' 'name: Claude' 'jobs:' '  claude:' \
    '    uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2' \
    '    with:' '      issue-number: 664' > "$WORK/stub-$kind.yml"
done
printf '      app-token-workflows-write: true\n' >> "$WORK/stub-opted-in.yml"

out="$(run_guard "$WORK/body-workflow.md" "$WORK/stub-default.yml")"
assert_has "a workflow plan with the default stub stops" 'STOP: not labelling' "$out"
assert_has "the stop lists the workflow file" '.github/workflows/check-a.yml' "$out"
assert_has "the stop names the opt-in input" 'app-token-workflows-write: true' "$out"
assert_has "the stop names the re-plan option" 'manual post-merge step' "$out"
assert_has "the stop links PIPELINE-APP-SETUP" 'docs/PIPELINE-APP-SETUP.md' "$out"
assert_lacks "the guard itself never labels" 'issue edit' "$(cat "$WORK/gh.log")"

out="$(run_guard "$WORK/body-workflow.md" "$WORK/stub-opted-in.yml")"
assert_lacks "a stub that opted in does not stop" 'STOP' "$out"
assert_has "the opted-in pass still reminds about the App permission" 'Workflows permission' "$out"

{ printf 'Original description.\n\n## Implementation Plan\n\n'; cat "$WORK/plan-files-line.md"; } > "$WORK/body-files-line.md"
out="$(run_guard "$WORK/body-files-line.md" "$WORK/stub-default.yml")"
assert_has "the guard stops on a workflow file named only on a Files line (#1106)" 'STOP: not labelling' "$out"
assert_has "that stop lists the file" '.github/workflows/files-line.yml' "$out"

out="$(run_guard "$WORK/body-clean.md" "$WORK/stub-default.yml")"
assert_eq "a clean plan passes silently" "" "$out"

# End to end: the guard reads the tasks of a writing-plans-shaped plan (#839).
out="$(run_guard "$WORK/body-plan-headings.md" "$WORK/stub-default.yml")"
assert_has "the guard stops on a plan with its own ## sections" 'STOP: not labelling' "$out"
assert_has "the stop lists the task's workflow file" '.github/workflows/in-task.yml' "$out"
assert_lacks "the stop does not list a path after ## Spec" 'after-plan.yml' "$out"

# The local checkout is the preferred stub read — but only when it is the repo
# being dispatched.
out="$(run_guard "$WORK/body-workflow.md" "$WORK/stub-default.yml" "$WORK/stub-opted-in.yml" "o/r")"
assert_lacks "the cwd's stub is read when the cwd is the target repo" 'STOP' "$out"
assert_has "the opted-in cwd stub still reminds about the App permission" 'Workflows permission' "$out"
assert_lacks "reading the cwd's stub skips the contents API" 'contents/.github/workflows/agent.yml' "$(cat "$WORK/gh.log")"

CWD_INSTEAD_OF='git@example.com:'
out="$(run_guard "$WORK/body-workflow.md" "$WORK/stub-default.yml" "$WORK/stub-opted-in.yml" "o/r")"
assert_lacks "an insteadOf rewrite does not hide that the cwd is the target repo" 'STOP' "$out"
CWD_INSTEAD_OF=''

out="$(run_guard "$WORK/body-workflow.md" "$WORK/stub-default.yml" "$WORK/stub-opted-in.yml" "other/repo")"
assert_has "an opted-in stub in a foreign checkout does not silence the stop" 'STOP: not labelling' "$out"
assert_has "the target repo's stub is read through the contents API instead" 'contents/.github/workflows/agent.yml' "$(cat "$WORK/gh.log")"

# A transient body read must fail closed: zero paths found is indistinguishable
# from a clean plan, and the command would go on to label.
VIEW_FAILS=9
rc=0; out="$(run_guard "$WORK/body-workflow.md" "$WORK/stub-default.yml")" || rc=$?
assert_has "a body read that keeps failing stops the command" 'STOP: could not read issue' "$out"
assert_eq "that stop exits non-zero, so the command cannot fall through to the label" "1" "$rc"
assert_lacks "it does not label after a failed body read" 'issue edit' "$(cat "$WORK/gh.log")"

VIEW_FAILS=2
out="$(run_guard "$WORK/body-workflow.md" "$WORK/stub-default.yml")"
assert_has "two transient failures are retried, not treated as a clean plan" 'STOP: not labelling' "$out"
VIEW_FAILS=0

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
