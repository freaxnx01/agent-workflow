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

section "agent_yml_sets_workflows_write"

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
# serves $GH_STUB base64-encoded. Every call is logged.
mkdir -p "$WORK/bin"
cat > "$WORK/bin/gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$*" in
  *"issue view"*) cat "$GH_BODY" ;;
  *"contents/.github/workflows/agent.yml"*) base64 < "$GH_STUB" ;;
  *"issue edit"*) echo "label applied" ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
STUB
chmod +x "$WORK/bin/gh"

run_guard() {
  local body="$1" stub="$2" dir="$WORK/guard-run"
  rm -rf "$dir"; mkdir -p "$dir"; : > "$WORK/gh.log"
  ( cd "$dir" \
    && PATH="$WORK/bin:$PATH" HOME="$WORK/home" GH_LOG="$WORK/gh.log" GH_BODY="$body" GH_STUB="$stub" \
       bash -c "$(printf '%s\n' "$implement_fence" | sed -e 's#<N>#664#g' -e 's#<owner/repo>#o/r#g')" 2>&1 )
}

# Issue bodies for the guard: a description, then the plan under its heading.
for kind in workflow clean; do
  { printf 'Original description.\n\n## Implementation Plan\n\n'; cat "$WORK/plan-$kind.md"; } > "$WORK/body-$kind.md"
done

printf 'name: agent\njobs:\n  implement:\n    with:\n      model: x\n' > "$WORK/stub-default.yml"
printf 'name: agent\njobs:\n  implement:\n    with:\n      app-token-workflows-write: true\n' > "$WORK/stub-optin.yml"

out="$(run_guard "$WORK/body-workflow.md" "$WORK/stub-default.yml")"
assert_has "a workflow plan with the default stub stops" 'STOP: not labelling' "$out"
assert_has "the stop lists the workflow file" '.github/workflows/check-a.yml' "$out"
assert_has "the stop names the opt-in input" 'app-token-workflows-write: true' "$out"
assert_has "the stop names the re-plan option" 'manual post-merge step' "$out"
assert_has "the stop links PIPELINE-APP-SETUP" 'docs/PIPELINE-APP-SETUP.md' "$out"
assert_lacks "the guard itself never labels" 'issue edit' "$(cat "$WORK/gh.log")"

out="$(run_guard "$WORK/body-workflow.md" "$WORK/stub-optin.yml")"
assert_lacks "a stub that opted in does not stop" 'STOP' "$out"
assert_has "the opted-in pass still reminds about the App permission" 'Workflows permission' "$out"

out="$(run_guard "$WORK/body-clean.md" "$WORK/stub-default.yml")"
assert_eq "a clean plan passes silently" "" "$out"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
