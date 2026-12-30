#!/usr/bin/env bash
#
# run-promote-human-merge-tests.sh — Layer-1 tests for
# scripts/promote-human-merge.sh (#263).
#
# Drives the script against the shared `gh` mock (tests/mocks/gh), reading both
# its argv log and its GH_MOCK_BODY_LOG (the `--body-file` contents) — the
# promotion comment's wording is the behaviour under test, and the argv log
# only records the temp path. A wrapper in front of the mock records which token
# each call ran with (#788), and GH_MOCK_STDOUT_MAP serves the isDraft reads.
#
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
SCRIPT="$ROOT/scripts/promote-human-merge.sh"
MOCKS="$HERE/mocks"

# Hermetic by contract: a GitHub Actions runner exports these and the script
# would otherwise inherit the pipeline's own repo/token.
unset GITHUB_REPOSITORY GITHUB_OUTPUT GITHUB_ACTIONS GITHUB_TOKEN

PASS=0; FAIL=0; FAIL_NAMES=()

if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
  C_GREEN=$'\033[32m'; C_RED=$'\033[31m'; C_DIM=$'\033[2m'; C_OFF=$'\033[0m'
else
  C_GREEN=''; C_RED=''; C_DIM=''; C_OFF=''
fi

section() { printf '\n%s── %s ──%s\n' "$C_DIM" "$1" "$C_OFF"; }
pass() { PASS=$((PASS + 1)); printf '  %s✓%s %s\n' "$C_GREEN" "$C_OFF" "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  %s✗%s %s\n' "$C_RED" "$C_OFF" "$1"
  [[ -n "${2:-}" ]] && printf '    %s%s%s\n' "$C_DIM" "$2" "$C_OFF"
  return 0
}
assert_contains() {
  local hay="$1" needle="$2" name="$3"
  if [[ "$hay" == *"$needle"* ]]; then pass "$name"
  else fail "$name" "expected substring not found: $needle"; fi
}
assert_not_contains() {
  local hay="$1" needle="$2" name="$3"
  if [[ "$hay" != *"$needle"* ]]; then pass "$name"
  else fail "$name" "unexpected substring present: $needle"; fi
}
assert_equals() {
  if [[ "$1" == "$2" ]]; then pass "$3"
  else fail "$3" "expected '$2' got '$1'"; fi
}
# grep reads the file directly — no producer process to SIGPIPE (#660).
assert_file_matches() {
  local file="$1" pattern="$2" name="$3"
  if grep -qE -- "$pattern" "$file"; then pass "$name"
  else fail "$name" "no line matching: $pattern"; fi
}

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT

printf 'true\n'  > "$tmp/true.txt"
printf 'false\n' > "$tmp/false.txt"
printf '\n'      > "$tmp/empty.txt"

# The mock logs argv only, so token routing needs its own record.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<EOF
#!/usr/bin/env bash
printf '%s: %s\n' "\${GH_TOKEN:-<none>}" "\$*" >> "$tmp/token.log"
exec "$MOCKS/gh" "\$@"
EOF
chmod +x "$tmp/bin/gh"

# draft_map <before> <after> — prints the path of a fresh map answering the
# first isDraft read with <before>.txt and every later one with <after>.txt.
# Fresh each time: the mock keeps its first/later state next to the map.
draft_map() {
  rm -f "$tmp/draft.map.seen"
  printf -- '--json isDraft\t%s|%s\n' "$tmp/$1.txt" "$tmp/$2.txt" > "$tmp/draft.map"
  printf '%s' "$tmp/draft.map"
}

promote_run() {
  # args: <unverifiable-json> [env VAR=value ...]
  # Prints the script's output, its exit code, the gh argv log, then a
  # ---BODY--- separator, then every posted body. BEFORE/AFTER choose the two
  # isDraft answers (default: a draft that becomes ready).
  local owed="$1"; shift
  local log="$tmp/gh.log" body="$tmp/body.log" ec=0
  : > "$log"; : > "$body"; : > "$tmp/token.log"
  PATH="$tmp/bin:$PATH" GH_MOCK_LOG="$log" GH_MOCK_BODY_LOG="$body" \
  GH_MOCK_STDOUT_MAP="$(draft_map "${BEFORE:-true}" "${AFTER:-false}")" \
  GH_TOKEN=app-tok COMMENT_TOKEN=bot-tok \
  REPO=o/r PR_NUMBER=42 UNVERIFIABLE="$owed" "$@" \
    bash "$SCRIPT" 2>&1 || ec=$?
  printf 'exit=%s\n' "$ec"
  cat "$log"
  printf -- '---BODY---\n'
  cat "$body"
}

body_of() { sed -n '/^---BODY---$/,$p' <<<"$1" | sed 1d; }

section "nothing owed — repos with machine gates are unaffected"

for owed in '' '[]'; do
  out="$(promote_run "$owed")"
  assert_contains "$out" 'pr ready 42 --repo o/r' "UNVERIFIABLE='$owed' → promotes"
  assert_not_contains "$out" 'pr edit' "UNVERIFIABLE='$owed' → no label edit"
  assert_not_contains "$out" 'label create' "UNVERIFIABLE='$owed' → no label create"
  assert_equals "$(body_of "$out")" 'Reviewed ✓ — promoted to ready. Merge is yours.' \
    "UNVERIFIABLE='$owed' → exact pre-#263 wording"
done

section "verification owed — label and name what is owed"

out="$(promote_run '[{"item":"Manual playtest","reason":"manual gate"},{"item":"Console empty","reason":"needs a browser"}]')"
assert_contains "$out" 'pr ready 42 --repo o/r' "owed → still promotes"
assert_contains "$out" 'label create needs-manual-verification' "owed → ensures the label exists"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "owed → labels the PR"
assert_contains "$out" 'verification is still owed' "owed → comment says verification is owed"
assert_contains "$out" '- **Manual playtest** — manual gate' "owed → comment names item 1"
assert_contains "$out" '- **Console empty** — needs a browser' "owed → comment names item 2"
assert_not_contains "$out" 'Reviewed ✓ — promoted to ready. Merge is yours.' "owed → not the unqualified wording"

# A `%` in an item must reach the comment verbatim, not be read as a printf
# format directive.
out="$(promote_run '[{"item":"100% of the checklist","reason":"manual gate"}]')"
assert_contains "$out" '- **100% of the checklist** — manual gate' "a % in an item survives verbatim"

section "malformed UNVERIFIABLE — fail towards the label"

out="$(promote_run 'not json')"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "malformed → labels (fail towards the label)"
assert_contains "$out" 'its list could not be read' "malformed → fallback line"

out="$(promote_run '{"item":"x"}')"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "JSON but not an array → labels"
assert_contains "$out" 'its list could not be read' "JSON but not an array → fallback line"

# A non-empty array holding nothing readable is still "owed" — the list is the
# part that was lost, not the signal.
out="$(promote_run '["playtest"]')"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "array of non-objects → labels"
assert_contains "$out" 'its list could not be read' "array of non-objects → fallback line"

# A forged item cannot break the list into extra bullets.
out="$(promote_run '[{"item":"a\nb","reason":"c"}]')"
assert_contains "$out" '- **a b** — c' "a newline in an item is collapsed to a space"

section "a failing label edit never costs the comment"

printf 'pr edit\n' > "$tmp/fail-edit.txt"
out="$(promote_run '[{"item":"x","reason":"y"}]' env GH_MOCK_FAIL_MAP="$tmp/fail-edit.txt")"
assert_contains "$out" 'verification is still owed' "pr edit fails → comment still posted"
assert_contains "$out" '::warning title=Label not applied::' "pr edit fails → warns"

section "promotion is claimed only after isDraft reads back false (#788)"

OWED='[{"item":"Manual playtest","reason":"manual gate"}]'
# assert_not_promoted <out> <name> — exit 1, an ::error::, the by-hand comment,
# and neither promotion wording.
assert_not_promoted() {
  assert_contains "$1" 'exit=1' "$2 → exits 1"
  assert_contains "$1" '::error title=Promote to ready failed::' "$2 → ::error::"
  assert_contains "$(body_of "$1")" 'promoting this PR to ready failed' "$2 → failure comment"
  assert_contains "$(body_of "$1")" 'gh pr ready 42' "$2 → comment says how to do it by hand"
  assert_not_contains "$(body_of "$1")" 'promoted to ready' "$2 → never claims promotion"
}

out="$(promote_run '[]')"
assert_contains "$out" 'exit=0' "draft that becomes ready → exits 0"
assert_equals "$(grep -c -- '--json isDraft' "$tmp/gh.log")" "2" "draft that becomes ready → isDraft read before and after"

for owed in '[]' "$OWED"; do
  out="$(BEFORE=false promote_run "$owed")"
  assert_contains "$out" 'exit=0' "already ready, owed=$owed → exits 0"
  assert_not_contains "$out" 'pr ready 42' "already ready, owed=$owed → gh pr ready not called"
  assert_contains "$(body_of "$out")" 'Reviewed ✓ — promoted to ready' "already ready, owed=$owed → success comment"
done

# The real error from runs 47853468552 and 52260516323.
printf 'pr ready\tGraphQL: Resource not accessible by integration (markPullRequestReadyForReview)\n' > "$tmp/fail-ready.txt"
for owed in '[]' "$OWED"; do
  out="$(AFTER=true promote_run "$owed" env GH_MOCK_FAIL_MAP="$tmp/fail-ready.txt")"
  assert_not_promoted "$out" "gh pr ready fails, owed=$owed"
  assert_file_matches <(printf '%s\n' "$out") '^::error .*Resource not accessible by integration' \
    "gh pr ready fails, owed=$owed → ::error:: carries gh's text"
done
assert_contains "$(body_of "$out")" '- **Manual playtest** — manual gate' "gh pr ready fails → owed checks are still named"
assert_contains "$out" 'pr edit 42 --repo o/r --add-label needs-manual-verification' "gh pr ready fails → owed label still applied"

# A newline or a percent sign would corrupt an unescaped workflow command. The
# mock's fail map holds one line per message, so this needs its own gh in front.
mkdir -p "$tmp/multi"
cat > "$tmp/multi/gh" <<EOF
#!/usr/bin/env bash
[[ "\$1 \$2" == "pr ready" ]] && { printf '100%% broken\nsecond line\n' >&2; exit 1; }
exec "$tmp/bin/gh" "\$@"
EOF
chmod +x "$tmp/multi/gh"
out="$(AFTER=true promote_run '[]' env PATH="$tmp/multi:$tmp/bin:$PATH")"
assert_contains "$out" '100%25 broken second line' "a multi-line gh error stays one escaped annotation"

for after in true empty; do
  out="$(AFTER=$after promote_run "$OWED")"
  assert_not_promoted "$out" "read-back is $after"
done

out="$(BEFORE=empty promote_run '[]')"
assert_not_promoted "$out" "first isDraft read is empty"
assert_not_contains "$out" 'pr ready 42 --repo' "first isDraft read is empty → gh pr ready not called"

printf -- '--json isDraft\tHTTP 502\n' > "$tmp/fail-view.txt"
out="$(promote_run '[]' env GH_MOCK_FAIL_MAP="$tmp/fail-view.txt")"
assert_not_promoted "$out" "isDraft cannot be read"
assert_contains "$out" 'HTTP 502' "isDraft cannot be read → gh's text is shown"

printf 'pr ready\tboom\npr comment\tcomment boom\n' > "$tmp/fail-both.txt"
out="$(promote_run '[]' env GH_MOCK_FAIL_MAP="$tmp/fail-both.txt")"
assert_contains "$out" 'exit=1' "failure comment cannot be posted → still exits 1"
assert_contains "$out" '::error title=Promote to ready failed::' "failure comment cannot be posted → ::error:: still there"
assert_contains "$out" 'comment boom' "failure comment cannot be posted → says so"

printf 'pr comment\tcomment boom\n' > "$tmp/fail-comment.txt"
out="$(promote_run '[]' env GH_MOCK_FAIL_MAP="$tmp/fail-comment.txt")"
assert_contains "$out" 'exit=1' "success comment cannot be posted → exits 1"

section "only the promotion runs on GH_TOKEN; what readers see is the bot's (#788)"

promote_run "$OWED" >/dev/null
tokens="$(cat "$tmp/token.log")"
assert_contains "$tokens" 'app-tok: pr view 42' "isDraft is read with GH_TOKEN"
assert_contains "$tokens" 'app-tok: pr ready 42' "gh pr ready runs with GH_TOKEN"
assert_contains "$tokens" 'bot-tok: pr comment 42' "the comment runs with COMMENT_TOKEN"
assert_contains "$tokens" 'bot-tok: label create' "the label is created with COMMENT_TOKEN"
assert_contains "$tokens" 'bot-tok: pr edit 42' "the label is applied with COMMENT_TOKEN"
AFTER=true promote_run '[]' >/dev/null
assert_contains "$(cat "$tmp/token.log")" 'bot-tok: pr comment 42' "the failure comment runs with COMMENT_TOKEN"
promote_run '[]' env -u COMMENT_TOKEN >/dev/null
assert_contains "$(cat "$tmp/token.log")" 'app-tok: pr comment 42' "no COMMENT_TOKEN → the comment falls back to GH_TOKEN"

section "required env"

# `-u` has to precede the NAME=VALUE pairs: env stops reading options at the
# first assignment and would run `-u` as the command (exit 127).
ec=0
env -u REPO PATH="$MOCKS:$PATH" GH_MOCK_LOG="$tmp/gh.log" \
  GH_TOKEN=x PR_NUMBER=42 bash "$SCRIPT" >/dev/null 2>&1 || ec=$?
assert_equals "$ec" "2" "missing REPO → exit 2"

ec=0
env -u PR_NUMBER PATH="$MOCKS:$PATH" GH_MOCK_LOG="$tmp/gh.log" \
  GH_TOKEN=x REPO=o/r bash "$SCRIPT" >/dev/null 2>&1 || ec=$?
assert_equals "$ec" "2" "missing PR_NUMBER → exit 2"

# GH_TOKEN is not required: `just test-act` runs the gates with no
# GITHUB_TOKEN, so the step's `${{ github.token }}` is empty there and the gh
# mock carries the call. Requiring it would fail the whole Layer-2 gate job.
ec=0
: > "$tmp/gh.log"
env -u GH_TOKEN PATH="$MOCKS:$PATH" GH_MOCK_LOG="$tmp/gh.log" \
  GH_MOCK_STDOUT_MAP="$(draft_map true false)" \
  REPO=o/r PR_NUMBER=42 bash "$SCRIPT" >/dev/null 2>&1 || ec=$?
assert_equals "$ec" "0" "no GH_TOKEN (ambient gh auth) → still exits 0"
assert_contains "$(cat "$tmp/gh.log")" 'pr ready 42 --repo o/r' "no GH_TOKEN → still promotes"

section "truncation is named, never silent"

# review-pr.sh caps the array at 10 and each field at 300 characters, and this
# script caps again. A reader who is not told cannot act on owed check 11.
long_item="$(printf 'x%.0s' {1..320})"
out="$(promote_run "$(jq -nc --arg i "$long_item" '[{item: $i, reason: "manual gate"}]')")"
assert_contains "$out" '…** — manual gate' "an over-long item is clipped with an ellipsis"

out="$(promote_run "$(jq -nc '[range(10) | {item: "check \(.)", reason: "manual gate"}]')")"
assert_contains "$out" '- **check 9** — manual gate' "exactly at the cap → every item is listed"
assert_not_contains "$out" 'this list is capped' "exactly at the cap → no truncation line"

out="$(promote_run "$(jq -nc '[range(12) | {item: "check \(.)", reason: "manual gate"}]')")"
assert_contains "$out" '- **check 9** — manual gate' "over the cap → the 10th item is listed"
assert_not_contains "$out" '- **check 10** — manual gate' "over the cap → the 11th item is dropped"
assert_contains "$out" '… and 2 more owed — this list is capped at 10' \
  "over the cap → the comment counts what it dropped"

section "the label is defined where the pipeline creates labels"

# The script and ensure-issue-labels.sh must agree on name, colour and
# description — the header comment in both says "keep the two in step", and
# only this assertion makes that enforceable. The behavioural check that the
# label is actually created lives with the other labels, in
# tests/run-script-tests.sh's `ensure-issue-labels` section.
script_color="$(sed -n 's/^LABEL_COLOR=//p' "$SCRIPT")"
script_description="$(sed -n 's/^LABEL_DESCRIPTION="\(.*\)"$/\1/p' "$SCRIPT")"
labels_line="$(sed -n 's/^create needs-manual-verification *//p' "$ROOT/scripts/ensure-issue-labels.sh")"
assert_equals "$labels_line" "$script_color \"$script_description\"" \
  "ensure-issue-labels.sh defines needs-manual-verification with the same colour and description"

section "workflow wiring — both human-merge gates promote through the script"

# The step body of `Promote draft to ready`, up to the next step. awk reads the
# file directly, so its `exit` has no producer to SIGPIPE (#831).
promotion_step() {
  awk '/- name: Promote draft to ready \(human-merge/{on = 1; print; next}
       on && /^      - name: /{exit}
       on' "$1"
}

for wf in agent-implement.yml agent-review.yml; do
  step="$(promotion_step "$ROOT/.github/workflows/$wf")"
  assert_contains "$step" 'run: bash .claude-pipeline/scripts/promote-human-merge.sh' \
    "$wf promotes through promote-human-merge.sh"
  assert_contains "$step" 'UNVERIFIABLE:' "$wf passes the owed list to the script"
  assert_not_contains "$step" 'gh pr comment' "$wf keeps no inline promotion comment"
  # Agent-controlled text reaches the script through `env:` only: a `${{ }}`
  # inside `run:` is substituted into the script source before bash sees it.
  # shellcheck disable=SC2016  # GitHub Actions expression syntax, searched
  # for literally in the workflow — not a shell expansion.
  assert_not_contains "$(sed -n 's/^ *run: //p' <<<"$step")" '${{' \
    "$wf promotion run: interpolates no expression"
done

section "workflow wiring — both gates promote with the App token (#788)"

# gate_query <workflow> <python expression over `job`, `sibling` (the AI-merge
# gate) and `step(name prefix, job)`>
gate_query() {
  python3 - "$ROOT/.github/workflows/$1" "$2" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
job = jobs.get("ai_review_human_merge_gate") or jobs["gate_human_merge"]
sibling = jobs.get("ai_review_ai_merge_gate") or jobs["gate_ai_merge"]
def step(prefix, of=job): return next((s for s in of["steps"] if s["name"].startswith(prefix)), {})
def mint(of): return step("Mint pipeline App token", of)
def unscoped(m):
    return {**m, "with": {k: v for k, v in m.get("with", {}).items() if not k.startswith("permission-")}}
print(eval(sys.argv[2]))
PY
}

# shellcheck disable=SC2016  # the ${{ }} below are workflow expressions
# agent-implement.yml's gates ask for different scopes on purpose (#638);
# run-agent-isolation-tests.sh pins each one exactly. All else must be equal.
assert_equals "$(gate_query agent-implement.yml 'bool(mint(job)) and unscoped(mint(job)) == unscoped(mint(sibling))')" 'True' \
  "agent-implement.yml mints the App token as its AI-merge gate does, apart from the scope"
assert_equals "$(gate_query agent-review.yml 'bool(mint(job)) and mint(job) == mint(sibling)')" 'True' \
  "agent-review.yml mints the App token exactly as its AI-merge gate does"
# shellcheck disable=SC2016  # the ${{ }} below are workflow expressions
for wf in agent-implement.yml agent-review.yml; do
  assert_equals "$(gate_query "$wf" 'job.get("env") == sibling.get("env")')" 'True' \
    "$wf exposes PIPELINE_APP_ID to the mint's if:"
  assert_equals "$(gate_query "$wf" 'job["permissions"]')" \
    "{'contents': 'read', 'pull-requests': 'write', 'issues': 'write'}" "$wf gate permissions are not widened"
  assert_equals "$(gate_query "$wf" 'step("Promote draft")["env"]["GH_TOKEN"]')" \
    '${{ steps.app_token.outputs.token || github.token }}' "$wf promotes with the App token, else github.token"
  assert_equals "$(gate_query "$wf" 'step("Promote draft")["env"].get("COMMENT_TOKEN")')" \
    '${{ github.token }}' "$wf comments with github.token"
  assert_equals "$(gate_query "$wf" '[s["name"] for s in job["steps"] if "app_token" in str(s.get("env"))]')" \
    "['Promote draft to ready (human-merge — no auto-merge)']" "$wf hands the App token to the promote step only"

  # Replay the gate's own test-mode wiring: without an isDraft answer from the
  # mock, every Layer-2 approve scenario would fail to promote.
  replay="$tmp/replay-$wf"
  mkdir -p "$replay/ws/.claude-pipeline/tests" "$replay/temp"
  ln -s "$MOCKS" "$replay/ws/.claude-pipeline/tests/mocks"
  : > "$replay/env"
  gate_query "$wf" 'step("Wire gh mock")["run"]' > "$replay/wire.sh"
  env GITHUB_ENV="$replay/env" GITHUB_WORKSPACE="$replay/ws" WORKSPACE="$replay/ws" \
    RUNNER_TEMP="$replay/temp" RUNNER_TEMP_DIR="$replay/temp" STUB_ISSUE=7 STUB_REPO=o/r \
    bash -e "$replay/wire.sh"
  mapfile -t wired < "$replay/env"
  ec=0
  env "${wired[@]}" REPO=o/r PR_NUMBER=9999 bash "$SCRIPT" >/dev/null 2>&1 || ec=$?
  assert_equals "$ec" "0" "$wf test-mode wiring → the promote step succeeds"
  verdict="$(env "${wired[@]}" bash "$ROOT/scripts/verify-gh-mock-merge.sh")"
  assert_contains "$verdict" 'ready-attempted=true' "$wf test-mode wiring → ready-attempted=true"
  assert_contains "$verdict" 'merge-attempted=false' "$wf test-mode wiring → merge-attempted=false"
done

section "workflow wiring — every promotion clears the stale review-block label (#846)"

# follows(of): the step right after the promote step.
clear_query() {
  gate_query "$1" "(lambda of: (lambda s, i: $3)(of['steps'], next(n for n, x in enumerate(of['steps']) if x['name'].startswith('Promote draft'))))($2)"
}

# shellcheck disable=SC2016  # the ${{ }} below are workflow expressions
for wf in agent-implement.yml agent-review.yml; do
  issue='${{ inputs.issue-number }}'
  [[ "$wf" == agent-review.yml ]] && issue='${{ needs.review.outputs.issue-number }}'
  for gate in job sibling; do
    lane=human-merge; [[ "$gate" == sibling ]] && lane=ai-merge
    assert_equals "$(clear_query "$wf" "$gate" 's[i].get("id")')" 'promote' "$wf $lane: the promote step has id promote"
    assert_equals "$(clear_query "$wf" "$gate" 's[i+1]["name"]')" 'Clear stale review-block label' \
      "$wf $lane: the clear step follows the promotion"
    assert_equals "$(clear_query "$wf" "$gate" 's[i+1].get("if")')" "steps.promote.outcome == 'success'" \
      "$wf $lane: clears only after a promotion that succeeded"
    assert_equals "$(clear_query "$wf" "$gate" 's[i+1].get("env", {}).get("GH_TOKEN")')" '${{ github.token }}' \
      "$wf $lane: clears with github.token"
    assert_equals "$(clear_query "$wf" "$gate" 's[i+1].get("env", {}).get("ISSUE_NUMBER")')" "$issue" \
      "$wf $lane: clears the PR's issue"
    assert_equals "$(clear_query "$wf" "$gate" 's[i+1].get("run")')" \
      'bash .claude-pipeline/scripts/clear-review-blocked.sh' "$wf $lane: runs clear-review-blocked.sh"
  done
done

# Without the producer job's output the env above is always empty, and the
# label could never be applied in a real run.
assert_file_matches "$ROOT/.github/workflows/agent-implement.yml" \
  '^ +unverifiable: +\$\{\{ steps\.self_fix\.outputs\.unverifiable \|\| steps\.review\.outputs\.unverifiable \}\}$' \
  "ai_review_human_merge exports the final review's owed list (self-fix wins)"
assert_file_matches "$ROOT/.github/workflows/agent-implement.yml" \
  '^ +UNVERIFIABLE: +\$\{\{ needs\.ai_review_human_merge\.outputs\.unverifiable \}\}$' \
  "the implement gate reads the owed list from its producer job"
assert_file_matches "$ROOT/.github/workflows/agent-review.yml" \
  '^ +unverifiable: +\$\{\{ steps\.review\.outputs\.unverifiable \}\}$' \
  "the review job exports the review's owed list"
assert_file_matches "$ROOT/.github/workflows/agent-review.yml" \
  '^ +UNVERIFIABLE: +\$\{\{ needs\.review\.outputs\.unverifiable \}\}$' \
  "the review gate reads the owed list from its producer job"

# --- summary ---------------------------------------------------------------
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'; printf '  - %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
