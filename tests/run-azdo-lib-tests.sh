#!/usr/bin/env bash
#
# run-azdo-lib-tests.sh — Layer-1 fixture tests for scripts/lib/azdo.sh.
# `az` is mocked via tests/mocks/az; no network, no live organization.
#
# Usage: tests/run-azdo-lib-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/azdo.sh"
MOCKS="$ROOT/tests/mocks"
FIXTURES="$ROOT/tests/fixtures"

PASS=0
FAIL=0
FAIL_NAMES=()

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
  [ $# -gt 1 ] && printf '      %s\n' "$2"
  return 0
}
assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$actual" == "$expected" ]]; then
    pass "$name"
  else
    fail "$name" "expected: $expected | actual: $actual"
  fi
}

# run_lib <fixture> <function> [args...] — sources the library with `az` mocked
# and the AZDO_* context pre-set, then calls one function.
# SC2030/SC2031: the exports below are deliberately local to the subshell -- that
# isolation is what keeps each case independent. shellcheck flags every one.
# shellcheck disable=SC2030,SC2031
run_lib() {
  local fixture="$1"; shift
  (
    export PATH="$MOCKS:$PATH"
    export AZ_MOCK_FIXTURE="$FIXTURES/$fixture"
    [[ -n "${AZ_MOCK_MAP:-}" ]] && export AZ_MOCK_MAP
    export AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo
    # shellcheck disable=SC1090
    source "$LIB"
    "$@"
  )
}

# --- cases -------------------------------------------------------------

section "azdo_org_url"

assert_eq "builds the org url from AZDO_ORG" "https://dev.azure.com/contoso" \
  "$(run_lib azdo-wiql-rows.json azdo_org_url)"

section "azdo_closed_states — derived from metadata, never hardcoded"

# The two fixtures are real responses from two live projects on different
# process templates. Basic has a Done state; the Agile-derived one does not.
# That difference is the whole reason this is derived rather than written out:
# no fixed list is correct on both.
assert_eq "basic template includes Done" "'Closed','Completed','Done','Inactive','Removed'" \
  "$(run_lib azdo-workitemtypes-basic.json azdo_closed_states)"

assert_eq "agile-derived template omits Done" "'Closed','Completed','Inactive','Removed'" \
  "$(run_lib azdo-workitemtypes-agile.json azdo_closed_states)"

section "azdo_wiql — rows, empty and TF51011 are three outcomes"

assert_eq "returns ids one per line" "$(printf '1\n2\n4')" \
  "$(run_lib azdo-wiql-rows.json azdo_wiql 'SELECT [System.Id] FROM WorkItems')"

# A missing Area Path ERRORS rather than returning no rows, so it gets its own
# exit code: a caller must be able to tell "this repo has no area" from
# "nothing is open". Conflating them is how the wrong answer gets reported.
set +e
run_lib azdo-wiql-tf51011.txt azdo_wiql 'SELECT [System.Id] FROM WorkItems' >/dev/null 2>&1
rc=$?
set -e
assert_eq "TF51011 exits 2, distinct from empty" "2" "$rc"

# The query travels by stdin as a JSON body, crossing bash, python3, az, REST
# and the WIQL parser, and it carries BOTH single quotes and a backslash. That
# is the combination that breaks when the body is hand-quoted instead of encoded,
# so assert it arrives intact rather than mangled.
AZ_MOCK_STDIN_LOG="$(mktemp)"
export AZ_MOCK_STDIN_LOG
run_lib azdo-wiql-rows.json azdo_wiql \
  "SELECT [System.Id] FROM WorkItems WHERE [System.AreaPath] UNDER 'MyProject\\my-repo'" >/dev/null

# Decode the body the way the REST layer would, and compare to the query as written.
got="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["query"])' "$AZ_MOCK_STDIN_LOG" 2>/dev/null || echo PARSE-FAILED)"
assert_eq "the body is valid JSON and the query survives intact" \
  "SELECT [System.Id] FROM WorkItems WHERE [System.AreaPath] UNDER 'MyProject\\my-repo'" "$got"

rm -f "$AZ_MOCK_STDIN_LOG"
unset AZ_MOCK_STDIN_LOG

section "azdo_work_item_types — what /new offers and /triage orders by"

# ADO has no `bug` label, it has a Bug TYPE, so /triage's bugs-first ordering
# keys off this rather than a tag.
assert_eq "lists the project's types" "$(printf 'Issue\nEpic\nTask')" \
  "$(run_lib azdo-workitemtypes-basic.json azdo_work_item_types | sed -n '1,3p')"

section "azdo_fields — System.Tags is ABSENT, not empty, when unset"

# Work item 1 genuinely carries no tags, and the API omits the key entirely
# rather than returning null or "". Indexing it directly is the bug this guards.
assert_eq "absent tags default to empty string" "1||A linked to an active PR (section 7)" \
  "$(run_lib azdo-batch-fields.json azdo_fields 1,4 | sed -n 1p \
     | python3 -c 'import sys,json; d=json.loads(sys.stdin.readline()); print("%s|%s|%s" % (d["id"], d["tags"], d["title"]))')"

assert_eq "present tags come through" "alpha; beta; unparked" \
  "$(run_lib azdo-batch-fields.json azdo_fields 1,4 | tail -1 \
     | python3 -c 'import sys,json; print(json.loads(sys.stdin.readline())["tags"])')"

assert_eq "azdo_fields emits the item's rev" "7" \
  "$(run_lib azdo-batch-fields.json azdo_fields 1,4 | tail -1 \
     | python3 -c 'import sys,json; print(json.loads(sys.stdin.read())["rev"])')"

# rev is NOT defaulted: item 1 carries no `rev` in the batch response, and the
# contract (see azdo_fields's own comment) is that this comes through as JSON
# null -- distinguishable from "no revision" spelled as "" or 0 -- so a caller
# guarding a write can tell the two apart.
assert_eq "azdo_fields leaves rev null (not \"\" or 0) when the batch omits it" "None" \
  "$(run_lib azdo-batch-fields.json azdo_fields 1,4 | sed -n 1p \
     | python3 -c 'import sys,json; print(json.loads(sys.stdin.readline())["rev"])')"

section "azdo_areas / azdo_iterations — children[] and the null case"

# The response is a SINGLE OBJECT, so a top-level [] query silently returns
# nothing. And `children` is null on a childless project, which makes
# length(children) error rather than return 0 -- so a childless project must
# yield nothing quietly, not blow up.
assert_eq "childless project yields nothing, does not error" "" \
  "$(run_lib azdo-areas-childless.json azdo_areas)"

assert_eq "nested project lists its children" "$(printf 'MyProject\nempty-area')" \
  "$(run_lib azdo-areas-nested.json azdo_areas)"

section "azdo_iteration_dates / azdo_iteration_clause"

# azdo_iterations returns first-level NAMES only, which cannot resolve a nested
# sprint and cannot be fed to WIQL: a node's `path` is `\MyProject\Iteration\
# Sprint 1`, while System.IterationPath stores `MyProject\Sprint 1`. The second
# segment is dropped BY POSITION because it is localized -- a German-language
# organization spells it `Iteration` too, but neither that nor `Area` is
# guaranteed, and matching on the word is what breaks there.
assert_eq "iteration dates cover the root and nested nodes" \
  "$(printf 'MyProject\t9999-12-31\nMyProject\\Sprint 1\t2026-12-31\nMyProject\\Sprint 1\\Week A\t9999-12-31')" \
  "$(run_lib azdo-iterations-dated.json azdo_iteration_dates)"
assert_eq "a childless project yields only the root" "$(printf 'MyProject\t9999-12-31')" \
  "$(run_lib azdo-areas-childless.json azdo_iteration_dates)"
assert_eq "clause: an empty path adds nothing" "" \
  "$(run_lib azdo-wiql-rows.json azdo_iteration_clause '')"
# The project root needs `=`: UNDER the root matches every work item in the
# project, which is the opposite of scoping to this forge's `backlog`.
assert_eq "clause: root uses =" "$(printf "\n  AND [System.IterationPath] = 'MyProject'")" \
  "$(run_lib azdo-wiql-rows.json azdo_iteration_clause 'MyProject')"
assert_eq "clause: a sprint uses UNDER" "$(printf "\n  AND [System.IterationPath] UNDER 'MyProject\\\\Sprint 1'")" \
  "$(run_lib azdo-wiql-rows.json azdo_iteration_clause 'MyProject\Sprint 1')"
assert_eq "clause: doubles single quotes" "$(printf "\n  AND [System.IterationPath] UNDER 'MyProject\\\\Bob''s'")" \
  "$(run_lib azdo-wiql-rows.json azdo_iteration_clause "MyProject\\Bob's")"

section "azdo_active_pr_work_items — WIP is an ACTIVE pr, nothing else"

# These two calls run with `--output tsv --query ...`, so the fixture is what az
# PRINTS after that processing, not the raw JSON body. The .json siblings are
# kept alongside as documentation of the underlying shape -- both are top-level
# arrays, which is why their --query paths were the two that turned out correct.
az_map="$(mktemp)"
printf 'repos pr list\t%s/azdo-pr-list-active.tsv\n' "$FIXTURES" > "$az_map"
printf 'repos pr work-item list\t%s/azdo-pr-workitems.tsv\n' "$FIXTURES" >> "$az_map"
assert_eq "collects work items linked to active PRs" "1" \
  "$(AZ_MOCK_MAP="$az_map" run_lib azdo-pr-list-active.tsv azdo_active_pr_work_items)"

# No active PRs is a legitimate answer meaning "nothing is WIP", not a failure.
printf 'repos pr list\t%s/azdo-pr-list-empty.tsv\n' "$FIXTURES" > "$az_map"
assert_eq "no active PRs means nothing is WIP" "" \
  "$(AZ_MOCK_MAP="$az_map" run_lib azdo-pr-list-empty.tsv azdo_active_pr_work_items)"
rm -f "$az_map"

section "azdo_set_tags — REPLACES, which --fields cannot do"

# `az boards work-item update --fields "System.Tags=..."` appends and an empty
# value is a no-op, so an unpark verb cannot be built on it. These assert the
# behaviour that difference exists for: shrinking a list, and clearing it.
ct_dir="$(mktemp -d)"
# shellcheck disable=SC2030,SC2031
run_set_tags() {
  local fixture="$1"; shift
  (
    export PATH="$MOCKS:$PATH"
    export AZ_MOCK_FIXTURE="$FIXTURES/azdo-wiql-rows.json"
    export CURL_MOCK_FIXTURE="$FIXTURES/$fixture"
    export CURL_MOCK_BODY_LOG="$ct_dir/body.txt" CURL_MOCK_LOG="$ct_dir/argv.txt"
    export AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo
    export AZURE_DEVOPS_EXT_PAT=not-a-real-token
    # shellcheck disable=SC1090
    source "$LIB"
    azdo_set_tags "$@"
  )
}

assert_eq "replacing shrinks the list" "alpha" \
  "$(run_set_tags azdo-set-tags-replaced.json 4 'alpha')"

assert_eq "an empty value CLEARS rather than no-ops" "" \
  "$(run_set_tags azdo-set-tags-cleared.json 4 '')"

# A tags value that is not a string must fail, not be printed as a repr that a
# caller would then read as "the tag is gone".
rc=0; out=$(run_set_tags azdo-set-tags-not-text.json 7 'parked' 2>/dev/null) || rc=$?
assert_eq "set_tags_non_string_tags_in_response_exits_1" "1" "$rc"
assert_eq "set_tags_non_string_tags_in_response_prints_nothing" "" "$out"

# The request must be a json-patch `replace`, not an `add` -- `add` on this field
# is what appends, which is the behaviour being escaped.
assert_eq "sends a json-patch replace on System.Tags" "replace" \
  "$(python3 -c '
import json,sys
print(json.loads(open(sys.argv[1]).read().strip().splitlines()[0])[0]["op"])' "$ct_dir/body.txt")"

# The PAT travels by `curl -K -` on stdin, never argv, so it cannot leak into a
# process listing. Assert it is absent from the recorded command line.
if grep -q 'not-a-real-token' "$ct_dir/argv.txt"; then
  fail "the PAT never appears on curl's command line" "found it in argv"
else
  pass "the PAT never appears on curl's command line"
fi
# Revision guard (#573): with an expected revision the PATCH leads with a json-patch
# `test` on /rev, so the server rejects the write if the item moved since it was read.
body_op() { # <body-file> <index> <key>
  python3 -c '
import json,sys
b = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
print(b[int(sys.argv[2])][sys.argv[3]])' "$@"
}

: > "$ct_dir/body.txt"
run_set_tags azdo-set-tags-replaced.json 4 'alpha' 12 >/dev/null
assert_eq "set_tags_with_rev_sends_test_op_first" '{"op":"test","path":"/rev","value":12}' \
  "$(python3 -c '
import json,sys
b = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
print(json.dumps(b[0], separators=(",", ":")))' "$ct_dir/body.txt")"
assert_eq "set_tags_with_rev_then_replace" "replace" "$(body_op "$ct_dir/body.txt" 1 op)"

: > "$ct_dir/body.txt"
run_set_tags azdo-set-tags-replaced.json 4 'alpha' >/dev/null
assert_eq "set_tags_without_rev_body_unchanged" "1 replace" \
  "$(python3 -c '
import json,sys
b = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
print(len(b), b[0]["op"])' "$ct_dir/body.txt")"

rc=0; out=$(run_set_tags azdo-set-tags-rev-conflict.json 4 'alpha' 12 2>/dev/null) || rc=$?
assert_eq "set_tags_rev_conflict_exits_64" "64" "$rc"
assert_eq "set_tags_rev_conflict_prints_nothing" "" "$out"

rc=0; out=$(run_set_tags azdo-set-tags-bad-request.json 4 'alpha' 12 2>/dev/null) || rc=$?
assert_eq "set_tags_other_400_is_failure" "1" "$rc"

: > "$ct_dir/body.txt"
rc=0; run_set_tags azdo-set-tags-replaced.json 4 'alpha' abc >/dev/null 2>&1 || rc=$?
assert_eq "set_tags_rev_not_integer_exits_2" "2" "$rc"
assert_eq "set_tags_rev_not_integer_sends_no_request" "0" "$(wc -c < "$ct_dir/body.txt" | tr -d ' ')"

# remove_tag reads the item via az (fields fixture), then writes via curl.
: > "$ct_dir/body.txt"
# shellcheck disable=SC2030,SC2031
(
  export PATH="$MOCKS:$PATH"
  export AZ_MOCK_FIXTURE="$FIXTURES/azdo-fields-ai-implement.json"
  export CURL_MOCK_FIXTURE="$FIXTURES/azdo-set-tags-replaced.json"
  export CURL_MOCK_BODY_LOG="$ct_dir/body.txt"
  export AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo
  export AZURE_DEVOPS_EXT_PAT=not-a-real-token
  # shellcheck disable=SC1090
  source "$LIB"
  azdo_remove_tag 4 ai-implement 12 >/dev/null
)
assert_eq "remove_tag_passes_rev_through" "test 12" \
  "$(python3 -c '
import json,sys
b = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
print(b[0]["op"], b[0]["value"])' "$ct_dir/body.txt")"

assert_eq "latest_rev_echoes_highest" "3" \
  "$(run_lib azdo-revisions-tag-added.json azdo_latest_rev 5)"

# CURL_MOCK_SEQUENCE: each call pops the first fixture; the last one is reused.
seq_file="$ct_dir/seq.txt"
printf '%s\n%s\n' "$FIXTURES/azdo-set-tags-rev-conflict.json" "$FIXTURES/azdo-set-tags-replaced.json" > "$seq_file"
# shellcheck disable=SC2030,SC2031
seq_out=$(
  export PATH="$MOCKS:$PATH" CURL_MOCK_SEQUENCE="$seq_file"
  curl -s x | python3 -c 'import json,sys; print(json.load(sys.stdin)["typeKey"])'
  curl -s x | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'
  curl -s x | python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'
)
assert_eq "curl_mock_sequence_pops_in_order" "TestPatchOperationFailedException,4,4" "${seq_out//$'\n'/,}"

rm -rf "$ct_dir"

section "azdo_description / azdo_set_description — the HTML field"

sd_dir="$(mktemp -d)"
# shellcheck disable=SC2030,SC2031
run_desc() {
  local az_fixture="$1" curl_fixture="$2"; shift 2
  (
    export PATH="$MOCKS:$PATH"
    export AZ_MOCK_FIXTURE="$FIXTURES/$az_fixture"
    export CURL_MOCK_FIXTURE="$FIXTURES/$curl_fixture"
    export CURL_MOCK_BODY_LOG="$sd_dir/body.txt" CURL_MOCK_LOG="$sd_dir/argv.txt"
    export AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo
    export AZURE_DEVOPS_EXT_PAT=not-a-real-token
    # shellcheck disable=SC1090
    source "$LIB"
    "$@"
  )
}

assert_eq "reads an existing description" "<p>original</p>" \
  "$(run_desc azdo-workitem-with-description.json azdo-set-description-stored.json \
      azdo_description 5)"

assert_eq "an absent description reads as empty, exit 0" "" \
  "$(run_desc azdo-workitem-no-description.json azdo-set-description-stored.json \
      azdo_description 5)"

# #498 -- a response without a `fields` object is a read FAILURE, not an empty
# description. Read as empty it would make azdo_set_description pick `add`, which
# appends to the existing body instead of replacing it.
rc=0
err="$(run_desc azdo-workitem-no-fields.json azdo-set-description-stored.json \
        azdo_description 5 2>&1 >/dev/null)" || rc=$?
assert_eq "a response without fields exits 1" "1" "$rc"
case "$err" in
  *"unexpected response"*) pass "a response without fields explains itself" ;;
  *) fail "a response without fields explains itself" "stderr: $err" ;;
esac

# The append-instead-of-replace path: an unreadable item must not be written.
rm -f "$sd_dir/body.txt"
rc=0
run_desc azdo-workitem-no-fields.json azdo-set-description-stored.json \
  azdo_set_description 5 '<p>new</p>' >/dev/null 2>&1 || rc=$?
assert_eq "set_description refuses an unreadable item" "1" "$rc"
if [[ -s "$sd_dir/body.txt" ]]; then
  fail "set_description sends no PATCH for an unreadable item" "a request body was recorded"
else
  pass "set_description sends no PATCH for an unreadable item"
fi

# Review Focus 2 — the op is chosen from the read, never fixed. The test op on
# /rev now leads the body (#500), so the add/replace op is LAST.
rm -f "$sd_dir/body.txt"
run_desc azdo-workitem-with-description.json azdo-set-description-stored.json \
  azdo_set_description 5 '<p>new</p>' >/dev/null
assert_eq "an existing description is REPLACED" "replace" \
  "$(python3 -c '
import json,sys
print(json.loads(open(sys.argv[1]).read().strip().splitlines()[0])[-1]["op"])' "$sd_dir/body.txt")"

rm -f "$sd_dir/body.txt"
run_desc azdo-workitem-no-description.json azdo-set-description-stored.json \
  azdo_set_description 5 '<p>new</p>' >/dev/null
assert_eq "an absent description is ADDead" "add" \
  "$(python3 -c '
import json,sys
print(json.loads(open(sys.argv[1]).read().strip().splitlines()[0])[-1]["op"])' "$sd_dir/body.txt")"

# #500 -- the write leads with a json-patch `test` on /rev, taken from the same
# read that chose add vs replace.
rm -f "$sd_dir/body.txt"
run_desc azdo-workitem-with-description.json azdo-set-description-stored.json \
  azdo_set_description 5 '<p>new</p>' >/dev/null
assert_eq "set_description leads with a test on the rev it read" "test /rev 3" \
  "$(python3 -c '
import json,sys
b = json.loads(open(sys.argv[1]).read().strip().splitlines()[0])
print(b[0]["op"], b[0]["path"], b[0]["value"])' "$sd_dir/body.txt")"

rm -f "$sd_dir/body.txt"
run_desc azdo-workitem-with-description.json azdo-set-description-stored.json \
  azdo_set_description 5 '<p>new</p>' 99 >/dev/null
assert_eq "set_description: an explicit rev wins" "99" \
  "$(python3 -c '
import json,sys
print(json.loads(open(sys.argv[1]).read().strip().splitlines()[0])[0]["value"])' "$sd_dir/body.txt")"

rm -f "$sd_dir/argv.txt"
rc=0; out=$(run_desc azdo-workitem-with-description.json azdo-set-tags-rev-conflict.json \
  azdo_set_description 5 '<p>new</p>' 2>/dev/null) || rc=$?
assert_eq "set_description lost race exits 64" "64" "$rc"
assert_eq "set_description lost race prints nothing" "" "$out"
assert_eq "set_description lost race is not retried" "1" "$(wc -l < "$sd_dir/argv.txt" | tr -d ' ')"

# A read without an integer rev refuses the write (exit 1, no PATCH).
printf '{"id": 5, "fields": {"System.Id": 5}}' > "$sd_dir/no-rev.json"
rm -f "$sd_dir/body.txt"
rc=0
# shellcheck disable=SC2030,SC2031
(
  export PATH="$MOCKS:$PATH" AZ_MOCK_FIXTURE="$sd_dir/no-rev.json" \
         CURL_MOCK_FIXTURE="$FIXTURES/azdo-set-description-stored.json" \
         CURL_MOCK_BODY_LOG="$sd_dir/body.txt" \
         AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo \
         AZURE_DEVOPS_EXT_PAT=not-a-real-token
  # shellcheck disable=SC1090
  source "$LIB"; azdo_set_description 5 '<p>new</p>' >/dev/null 2>&1
) || rc=$?
assert_eq "set_description: a read without a rev refuses the write" "1" "$rc"
if [[ -s "$sd_dir/body.txt" ]]; then
  fail "set_description: no PATCH without a rev" "a request body was recorded"
else
  pass "set_description: no PATCH without a rev"
fi

# Review Focus 1 — a failed read must not become a write.
rm -f "$sd_dir/body.txt"
rc=0
run_desc azdo-wiql-tf51011.txt azdo-set-description-stored.json \
  azdo_set_description 5 '<p>new</p>' >/dev/null 2>&1 || rc=$?
assert_eq "a failed read refuses the write" "1" "$rc"
if [[ -s "$sd_dir/body.txt" ]]; then
  fail "a failed read sends no PATCH" "a request body was recorded"
else
  pass "a failed read sends no PATCH"
fi

# Review Focus 3 — interpolated text is escaped.
# Piped INTO run_desc, not run through `bash -c`: the subshell inherits stdin,
# whereas a nested `bash -c` would not have the sourced function at all.
assert_eq "escapes the HTML metacharacters" "a &lt;b&gt; &amp; &quot;c&quot;" \
  "$(printf '%s' 'a <b> & "c"' \
     | run_desc azdo-workitem-with-description.json azdo-set-description-stored.json \
         azdo_html_escape)"

assert_eq "usage error without an id" "2" \
  "$( rc=0; run_desc azdo-workitem-with-description.json azdo-set-description-stored.json \
       azdo_set_description >/dev/null 2>&1 || rc=$?; printf '%s' "$rc" )"

rm -rf "$sd_dir"

section "azdo_comment / azdo_comments — the lock's timestamp"

cm_dir="$(mktemp -d)"
# shellcheck disable=SC2030,SC2031
run_cm() {
  local fixture="$1"; shift
  (
    export PATH="$MOCKS:$PATH"
    export AZ_MOCK_FIXTURE="$FIXTURES/$fixture"
    export AZ_MOCK_LOG="$cm_dir/argv.txt"
    export AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo
    # shellcheck disable=SC1090
    source "$LIB"
    "$@"
  )
}

# Review Focus 4 — the API returns comment bodies as HTML, so the lock pattern
# only ever matches if the tags come off first.
assert_eq "strips the HTML the comments API returns" \
  "Enrichment lock acquired at 2026-10-08T09:05:27Z" \
  "$(run_cm azdo-comments-locked.json azdo_comments 5 | tail -1)"

assert_eq "posts through the discussion flag" "1" \
  "$( run_cm azdo-comments-locked.json azdo_comment 5 'hello' >/dev/null
     grep -c -- '--discussion hello' "$cm_dir/argv.txt" )"

assert_eq "usage error without text" "2" \
  "$( rc=0; run_cm azdo-comments-locked.json azdo_comment 5 >/dev/null 2>&1 || rc=$?
     printf '%s' "$rc" )"

assert_eq "unescapes HTML entities" "a note & update" \
  "$(run_cm azdo-comments-locked.json azdo_comments 5 | sed -n 1p)"

rm -rf "$cm_dir"

section "azdo_add_tag / azdo_remove_tag — read-modify-write, guarded"

tg_dir="$(mktemp -d)"
# shellcheck disable=SC2030,SC2031
run_tag() {
  local az_fixture="$1"; shift
  (
    export PATH="$MOCKS:$PATH"
    export AZ_MOCK_FIXTURE="$FIXTURES/$az_fixture"
    export CURL_MOCK_FIXTURE="$FIXTURES/azdo-set-tags-replaced.json"
    export CURL_MOCK_BODY_LOG="$tg_dir/body.txt"
    export AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo
    export AZURE_DEVOPS_EXT_PAT=not-a-real-token
    # shellcheck disable=SC1090
    source "$LIB"
    "$@"
  )
}

sent_value() {
  python3 -c '
import json,sys
print(json.loads(open(sys.argv[1]).read().strip().splitlines()[0])[-1]["value"])' "$tg_dir/body.txt"
}

sent_test_op() {
  python3 -c '
import json,sys
b = json.loads(open(sys.argv[1]).read().strip().splitlines()[0])
print(b[0]["op"], b[0]["path"], b[0]["value"])' "$tg_dir/body.txt"
}

rm -f "$tg_dir/body.txt"
run_tag azdo-fields-tagged.json azdo_add_tag 5 enrichment-ongoing >/dev/null
assert_eq "adding keeps the existing tags" "parked; roadmap; enrichment-ongoing" \
  "$(sent_value)"

# Review Focus 5 — releasing a lock must not take parked/roadmap with it.
rm -f "$tg_dir/body.txt"
run_tag azdo-fields-tagged.json azdo_remove_tag 5 roadmap >/dev/null
assert_eq "removing leaves the others intact" "parked" "$(sent_value)"

# Review Focus 1 — a failed read must not become a write.
rm -f "$tg_dir/body.txt"
rc=0
run_tag azdo-wiql-tf51011.txt azdo_remove_tag 5 roadmap >/dev/null 2>&1 || rc=$?
assert_eq "a failed read refuses the tag write" "1" "$rc"
if [[ -s "$tg_dir/body.txt" ]]; then
  fail "a failed tag read sends no PATCH" "a request body was recorded"
else
  pass "a failed tag read sends no PATCH"
fi

assert_eq "usage error without a tag" "2" \
  "$( rc=0; run_tag azdo-fields-tagged.json azdo_add_tag 5 >/dev/null 2>&1 || rc=$?
     printf '%s' "$rc" )"

# #498 -- a failed transform must not become a write. Callers use `|| rc=$?`,
# which suppresses errexit inside the function, so the guard must be explicit.
# azdo_fields is overridden to emit a row the transform cannot parse.
rm -f "$tg_dir/body.txt"
rc=0
# shellcheck disable=SC2030,SC2031
(
  export PATH="$MOCKS:$PATH"
  export CURL_MOCK_FIXTURE="$FIXTURES/azdo-set-tags-replaced.json"
  export CURL_MOCK_BODY_LOG="$tg_dir/body.txt"
  export AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo
  export AZURE_DEVOPS_EXT_PAT=not-a-real-token
  # shellcheck disable=SC1090
  source "$LIB"
  # SC2329: invoked indirectly -- _azdo_edit_tags calls it from the sourced lib.
  # shellcheck disable=SC2329
  azdo_fields() { printf 'not json\n'; }
  azdo_remove_tag 5 roadmap
) >/dev/null 2>&1 || rc=$?
assert_eq "a failed tag transform exits 1" "1" "$rc"
if [[ -s "$tg_dir/body.txt" ]]; then
  fail "a failed tag transform sends no PATCH" "a request body was recorded"
else
  pass "a failed tag transform sends no PATCH"
fi

# #500 -- the guard is DEFAULT-ON: without an explicit expected-rev the
# function uses the rev it just read, so a plain caller is covered too.
rm -f "$tg_dir/body.txt"
run_tag azdo-fields-tagged.json azdo_add_tag 5 enrichment-ongoing >/dev/null
assert_eq "add_tag leads with a test on the rev it read" "test /rev 12" "$(sent_test_op)"

rm -f "$tg_dir/body.txt"
run_tag azdo-fields-tagged.json azdo_remove_tag 5 roadmap >/dev/null
assert_eq "remove_tag leads with a test on the rev it read" "test /rev 12" "$(sent_test_op)"

rm -f "$tg_dir/body.txt"
run_tag azdo-fields-tagged.json azdo_add_tag 5 enrichment-ongoing 99 >/dev/null
assert_eq "an explicit expected rev wins over the read" "test /rev 99" "$(sent_test_op)"

rm -f "$tg_dir/body.txt"
rc=0
run_tag azdo-fields-no-rev.json azdo_add_tag 5 enrichment-ongoing >/dev/null 2>&1 || rc=$?
assert_eq "a read without a rev refuses the write" "1" "$rc"
if [[ -s "$tg_dir/body.txt" ]]; then
  fail "a read without a rev sends no PATCH" "a request body was recorded"
else
  pass "a read without a rev sends no PATCH"
fi

# A failing python3 extraction of the new tag set must refuse the write, not
# PATCH an empty set (which would clear every tag). The shim fails only the
# extraction of "tags" from the parsed JSON; every other python3 call is real.
py_dir="$(mktemp -d)"
real_py="$(command -v python3)"
cat > "$py_dir/python3" <<PYEOF
#!/usr/bin/env bash
if [[ "\${2-}" == *'json.load(sys.stdin)["tags"]'* ]]; then exit 1; fi
exec "$real_py" "\$@"
PYEOF
chmod +x "$py_dir/python3"
rm -f "$tg_dir/body.txt"
rc=0; (
  # shellcheck disable=SC2030,SC2031
  export PATH="$py_dir:$MOCKS:$PATH" AZ_MOCK_FIXTURE="$FIXTURES/azdo-fields-tagged.json" \
         CURL_MOCK_FIXTURE="$FIXTURES/azdo-set-tags-replaced.json" \
         CURL_MOCK_BODY_LOG="$tg_dir/body.txt" \
         AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo \
         AZURE_DEVOPS_EXT_PAT=not-a-real-token
  # shellcheck disable=SC1090
  source "$LIB"; azdo_remove_tag 5 enrichment-ongoing >/dev/null 2>&1
) || rc=$?
assert_eq "a failed tag-set extraction exits 1" "1" "$rc"
if [[ -s "$tg_dir/body.txt" ]]; then
  fail "a failed tag-set extraction sends no PATCH" "a request body was recorded"
else
  pass "a failed tag-set extraction sends no PATCH"
fi
rm -rf "$py_dir"

# Lost race: the server answers with the conflict; the library reports 64, no retry.
rm -f "$tg_dir/body.txt" "$tg_dir/argv.txt"
rc=0; out=$(
  # shellcheck disable=SC2030,SC2031
  export PATH="$MOCKS:$PATH" AZ_MOCK_FIXTURE="$FIXTURES/azdo-fields-tagged.json" \
         CURL_MOCK_FIXTURE="$FIXTURES/azdo-set-tags-rev-conflict.json" \
         CURL_MOCK_BODY_LOG="$tg_dir/body.txt" CURL_MOCK_LOG="$tg_dir/argv.txt" \
         AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo \
         AZURE_DEVOPS_EXT_PAT=not-a-real-token
  # shellcheck disable=SC1090
  source "$LIB"; azdo_add_tag 5 enrichment-ongoing 2>/dev/null
) || rc=$?
assert_eq "add_tag lost race exits 64" "64" "$rc"
assert_eq "add_tag lost race prints nothing" "" "$out"
assert_eq "add_tag lost race is not retried" "1" "$(wc -l < "$tg_dir/argv.txt" | tr -d ' ')"

# Same lost-race path, but for the RELEASE call: azdo_remove_tag is what the
# enrichment lock release goes through, and it must behave identically to
# azdo_add_tag's default-on guard rather than falling back to an unguarded
# write.
rm -f "$tg_dir/body.txt" "$tg_dir/argv.txt"
rc=0; out=$(
  # shellcheck disable=SC2030,SC2031
  export PATH="$MOCKS:$PATH" AZ_MOCK_FIXTURE="$FIXTURES/azdo-fields-tagged.json" \
         CURL_MOCK_FIXTURE="$FIXTURES/azdo-set-tags-rev-conflict.json" \
         CURL_MOCK_BODY_LOG="$tg_dir/body.txt" CURL_MOCK_LOG="$tg_dir/argv.txt" \
         AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo \
         AZURE_DEVOPS_EXT_PAT=not-a-real-token
  # shellcheck disable=SC1090
  source "$LIB"; azdo_remove_tag 5 roadmap 2>/dev/null
) || rc=$?
assert_eq "remove_tag lost race exits 64" "64" "$rc"
assert_eq "remove_tag lost race prints nothing" "" "$out"
assert_eq "remove_tag lost race is not retried" "1" "$(wc -l < "$tg_dir/argv.txt" | tr -d ' ')"

# A tag value with a newline inside it (seen in the wild) must survive the
# read-modify-write whole: the transform used to hand back the new revision
# and the new tag set as two positional lines, split with `sed -n Np`, so a
# newline embedded in the tag value pushed part of the set onto a THIRD line
# and that line was silently dropped.
rm -f "$tg_dir/body.txt"
run_tag azdo-fields-tagged-multiline.json azdo_add_tag 5 enrichment-ongoing >/dev/null
assert_eq "a newline inside a tag value does not truncate the write" \
  "$(printf 'parked\nroadmap; enrichment-ongoing')" "$(sent_value)"

# The usage line names what a caller actually types, not the private helper.
usage_err="$(run_tag azdo-fields-tagged.json azdo_add_tag 5 2>&1 >/dev/null || true)"
case "$usage_err" in
  *"azdo_add_tag"*"azdo_remove_tag"*) pass "usage names the public functions" ;;
  *) fail "usage names the public functions" "stderr: $usage_err" ;;
esac
case "$usage_err" in
  *"_azdo_edit_tags"*) fail "usage does not name the private function" "stderr: $usage_err" ;;
  *) pass "usage does not name the private function" ;;
esac

# Idempotency: adding a tag that already exists must not duplicate it.
rm -f "$tg_dir/body.txt"
run_tag azdo-fields-tagged.json azdo_add_tag 5 parked >/dev/null
assert_eq "adding an existing tag does not duplicate" "parked; roadmap" \
  "$(sent_value)"

# Idempotency: removing a tag that does not exist is a harmless no-op.
rm -f "$tg_dir/body.txt"
run_tag azdo-fields-tagged.json azdo_remove_tag 5 enrichment-ongoing >/dev/null
assert_eq "removing a non-existent tag is a no-op" "parked; roadmap" \
  "$(sent_value)"

# Tag matching is case-insensitive everywhere; a case-sensitive remove left the
# trigger tag on the item.
rm -f "$tg_dir/body.txt"
run_tag azdo-fields-mixedcase-tagged.json azdo_remove_tag 5 ai-implement >/dev/null
assert_eq "removing is case-insensitive" "parked" "$(sent_value)"

rm -rf "$tg_dir"

section "azdo_tag_adder — who most recently added the tag"

assert_eq "returns the identity that added it, not a later editor" "owner@example.com" \
  "$(run_lib azdo-revisions-tag-added.json azdo_tag_adder 5 ai-implement)"

assert_eq "uses the latest addition after a removal" "mallory@example.com" \
  "$(run_lib azdo-revisions-tag-readded.json azdo_tag_adder 5 ai-implement)"

assert_eq "tag match is case-insensitive" "owner@example.com" \
  "$(run_lib azdo-revisions-tag-added.json azdo_tag_adder 5 AI-Implement)"

assert_eq "string ChangedBy: the LAST bracket is the identity" "mallory@example.com" \
  "$(run_lib azdo-revisions-string-changedby-nested.json azdo_tag_adder 5 ai-implement)"

rc=0; out=$(run_lib azdo-revisions-no-tag.json azdo_tag_adder 5 ai-implement 2>/dev/null) || rc=$?
assert_eq "absent tag exits 64" "64" "$rc"
assert_eq "absent tag prints nothing" "" "$out"

rc=0; out=$(run_lib azdo-wiql-tf51011.txt azdo_tag_adder 5 ai-implement 2>/dev/null) || rc=$?
assert_eq "a failed read exits 1" "1" "$rc"
assert_eq "a failed read prints nothing" "" "$out"

rc=0; run_lib azdo-revisions-tag-added.json azdo_tag_adder >/dev/null 2>&1 || rc=$?
assert_eq "usage error without arguments" "2" "$rc"

# String-form ChangedBy: "Name <mail>" yields the mail; no <mail> yields no identity.
tg3=$(mktemp -d)
printf '{"value":[{"rev":1,"fields":{"System.Tags":"ai-implement","System.ChangedBy":"Owner Person <owner@example.com>"}}]}' > "$tg3/with-mail.json"
printf '{"value":[{"rev":1,"fields":{"System.Tags":"ai-implement","System.ChangedBy":"Owner Person"}}]}' > "$tg3/no-mail.json"
printf 'revisions\t%s\n' "$tg3/with-mail.json" > "$tg3/map-mail.tsv"
printf 'revisions\t%s\n' "$tg3/no-mail.json" > "$tg3/map-nomail.tsv"
assert_eq "string ChangedBy yields the mail inside <...>" "owner@example.com" \
  "$(AZ_MOCK_MAP="$tg3/map-mail.tsv" run_lib azdo-revisions-no-tag.json azdo_tag_adder 5 ai-implement)"
rc=0; out=$(AZ_MOCK_MAP="$tg3/map-nomail.tsv" run_lib azdo-revisions-no-tag.json azdo_tag_adder 5 ai-implement 2>/dev/null) || rc=$?
assert_eq "string ChangedBy without <mail> exits 64" "64" "$rc"
assert_eq "string ChangedBy without <mail> prints nothing" "" "$out"

# Paging: page 1 is full (200 revisions, tag absent); the tag is added on page 2.
python3 - "$tg3" <<'PY'
import json, sys
d = sys.argv[1]
def rev(n, tags, who):
    f = {"System.ChangedBy": {"uniqueName": who}}
    if tags: f["System.Tags"] = tags
    return {"rev": n, "fields": f}
json.dump({"value": [rev(n, "", "alice@example.com") for n in range(1, 201)]}, open(d + "/p1.json", "w"))
json.dump({"value": [rev(201, "ai-implement", "late@example.com"),
                     rev(202, "ai-implement", "bob@example.com")]}, open(d + "/p2.json", "w"))
PY
printf 'skip=0\t%s\nskip=200\t%s\n' "$tg3/p1.json" "$tg3/p2.json" > "$tg3/map.tsv"
assert_eq "finds an addition on the second page" "late@example.com" \
  "$(AZ_MOCK_MAP="$tg3/map.tsv" run_lib azdo-revisions-no-tag.json azdo_tag_adder 5 ai-implement)"

printf 'skip=0\t%s\nskip=200\t%s\n' "$tg3/p1.json" "$FIXTURES/azdo-wiql-tf51011.txt" > "$tg3/map-fail.tsv"
rc=0; AZ_MOCK_MAP="$tg3/map-fail.tsv" run_lib azdo-revisions-no-tag.json azdo_tag_adder 5 ai-implement >/dev/null 2>&1 || rc=$?
assert_eq "a failing second page exits 1" "1" "$rc"

section "azdo_editors_since_tag — who changed the item after the tag was added"

assert_eq "editors_lists_a_later_editor" "bob@example.com" \
  "$(run_lib azdo-revisions-tag-added.json azdo_editors_since_tag 5 ai-implement)"

assert_eq "editors_lists_a_later_comment_author_once" "owner@example.com
mallory@example.com" \
  "$(run_lib azdo-revisions-later-stranger-comment.json azdo_editors_since_tag 5 ai-implement)"

assert_eq "editors_dedupes_case_insensitively" "Owner@Example.com" \
  "$(run_lib azdo-revisions-tag-added-clean.json azdo_editors_since_tag 5 ai-implement)"

rc=0; out=$(run_lib azdo-revisions-tag-readded.json azdo_editors_since_tag 5 AI-Implement) || rc=$?
assert_eq "editors_after_the_latest_addition_only: exit" "0" "$rc"
assert_eq "editors_after_the_latest_addition_only: none" "" "$out"

rc=0; out=$(run_lib azdo-revisions-no-tag.json azdo_editors_since_tag 5 ai-implement 2>/dev/null) || rc=$?
assert_eq "editors_absent_tag_exits_64" "64" "$rc"
assert_eq "editors_absent_tag_prints_nothing" "" "$out"

rc=0; out=$(run_lib azdo-wiql-tf51011.txt azdo_editors_since_tag 5 ai-implement 2>/dev/null) || rc=$?
assert_eq "editors_read_failure_exits_1" "1" "$rc"
assert_eq "editors_read_failure_prints_nothing" "" "$out"

rc=0; out=$(run_lib azdo-revisions-later-unidentified.json azdo_editors_since_tag 5 ai-implement 2>/dev/null) || rc=$?
assert_eq "editors_unidentified_later_editor_exits_1" "1" "$rc"
assert_eq "editors_unidentified_later_editor_prints_nothing" "" "$out"

rc=0; run_lib azdo-revisions-tag-added.json azdo_editors_since_tag 5 >/dev/null 2>&1 || rc=$?
assert_eq "editors_usage_error_exits_2" "2" "$rc"

assert_eq "editors_reads_every_page" "bob@example.com" \
  "$(AZ_MOCK_MAP="$tg3/map.tsv" run_lib azdo-revisions-no-tag.json azdo_editors_since_tag 5 ai-implement)"
rc=0; AZ_MOCK_MAP="$tg3/map-fail.tsv" run_lib azdo-revisions-no-tag.json azdo_editors_since_tag 5 ai-implement >/dev/null 2>&1 || rc=$?
assert_eq "editors_failing_second_page_exits_1" "1" "$rc"
rm -rf "$tg3"

section "azdo_create_markdown_item / azdo_comment_markdown — the Markdown item"

# #642 — the migration writes Markdown, not HTML, so the body of a GitHub issue
# survives verbatim. The project name deliberately carries a SPACE here: it has
# to be percent-encoded into the project-scoped URL, and `Contoso Project` is
# the shape that catches a raw interpolation.
md_dir="$(mktemp -d)"
# shellcheck disable=SC2030,SC2031
run_md() {
  local curl_fixture="$1"; shift
  (
    export PATH="$MOCKS:$PATH"
    export CURL_MOCK_FIXTURE="$FIXTURES/$curl_fixture"
    export CURL_MOCK_BODY_LOG="$md_dir/body.txt" CURL_MOCK_LOG="$md_dir/argv.txt"
    export AZDO_ORG=contoso AZDO_PROJECT='Contoso Project' AZDO_REPO=consumer-repo
    export AZURE_DEVOPS_EXT_PAT=s3cr3t
    # shellcheck disable=SC1090
    source "$LIB"
    "$@"
  )
}

# A body that has broken every hand-quoted JSON builder: a double quote, a
# backslash, a fenced code block and a task list.
desc_file="$md_dir/description.md"
# SC2016: the `$x` and `$User Story` below are literal issue-body and literal
# URL text, not expansions — expanding them is exactly what must not happen.
# shellcheck disable=SC2016
printf '%s\n' \
  'He said "hi" and C:\temp\x' \
  '' \
  '```bash' \
  'printf "%s\n" "$x"' \
  '```' \
  '' \
  '- [ ] a task' > "$desc_file"

assert_eq "azdo_project_url_path_percent_encodes_the_project" \
  "https://dev.azure.com/contoso/Contoso%20Project" \
  "$(run_md azdo-create-item.json azdo_project_url_path)"

: > "$md_dir/argv.txt"; : > "$md_dir/body.txt"
assert_eq "azdo_create_markdown_item_PrintsId" "42" \
  "$(run_md azdo-create-item.json azdo_create_markdown_item \
      'User Story' 'A migrated issue' 'Contoso Project\consumer-repo' 'enhancement; roadmap' "$desc_file")"

# shellcheck disable=SC2016
if grep -qF -- 'https://dev.azure.com/contoso/Contoso%20Project/_apis/wit/workitems/$User%20Story?api-version=7.1' "$md_dir/argv.txt"; then
  pass "azdo_create_markdown_item_PostsProjectScopedUrl"
else
  fail "azdo_create_markdown_item_PostsProjectScopedUrl" "argv: $(cat "$md_dir/argv.txt")"
fi

# json-patch op reader: <body-file> <path> -> the op's value, or MISSING.
md_op_value() {
  python3 -c '
import json, sys
ops = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
for op in ops:
    if op["path"] == sys.argv[2]:
        sys.stdout.write(op["value"]); break
else:
    sys.stdout.write("MISSING")' "$@"
}

assert_eq "azdo_create_markdown_item_SetsMarkdownFormat" "Markdown" \
  "$(md_op_value "$md_dir/body.txt" /multilineFieldsFormat/System.Description)"

assert_eq "azdo_create_markdown_item_DescriptionByteIdentical" "$(cat "$desc_file")" \
  "$(md_op_value "$md_dir/body.txt" /fields/System.Description)"

assert_eq "azdo_create_markdown_item_SetsTitleAndArea" "A migrated issue|Contoso Project\\consumer-repo" \
  "$(md_op_value "$md_dir/body.txt" /fields/System.Title)|$(md_op_value "$md_dir/body.txt" /fields/System.AreaPath)"

assert_eq "azdo_create_markdown_item_SetsTags" "enhancement; roadmap" \
  "$(md_op_value "$md_dir/body.txt" /fields/System.Tags)"

# No tags at all must not send an empty System.Tags op — an empty value is a
# write of nothing, and the field is better left untouched.
: > "$md_dir/body.txt"
run_md azdo-create-item.json azdo_create_markdown_item \
  'User Story' 'A migrated issue' 'Contoso Project\consumer-repo' '' "$desc_file" >/dev/null
assert_eq "azdo_create_markdown_item_OmitsEmptyTags" "MISSING" \
  "$(md_op_value "$md_dir/body.txt" /fields/System.Tags)"

rc=0
err="$(run_md azdo-create-item-error.json azdo_create_markdown_item \
        'Nope' 't' 'a' '' "$desc_file" 2>&1 >/dev/null)" || rc=$?
assert_eq "azdo_create_markdown_item_ApiErrorFails" "1" "$rc"
case "$err" in
  *"TF401232"*) pass "azdo_create_markdown_item_ApiErrorNamesIt" ;;
  *) fail "azdo_create_markdown_item_ApiErrorNamesIt" "stderr: $err" ;;
esac

: > "$md_dir/argv.txt"
comment_file="$md_dir/comment.md"
printf '**octocat** on GitHub, 2026-03-04:\n\nA comment with "quotes".\n' > "$comment_file"
rc=0; run_md azdo-comment-created.json azdo_comment_markdown 42 "$comment_file" >/dev/null || rc=$?
assert_eq "azdo_comment_markdown_Succeeds" "0" "$rc"
if grep -qF -- '/Contoso%20Project/_apis/wit/workItems/42/comments?format=markdown&api-version=7.1-preview.4' "$md_dir/argv.txt"; then
  pass "azdo_comment_markdown_UsesFormatMarkdown"
else
  fail "azdo_comment_markdown_UsesFormatMarkdown" "argv: $(cat "$md_dir/argv.txt")"
fi
assert_eq "azdo_comment_markdown_SendsTheTextVerbatim" "$(cat "$comment_file")" \
  "$(python3 -c '
import json, sys
sys.stdout.write(json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])["text"])' "$md_dir/body.txt")"

rc=0
err="$(CURL_MOCK_FAIL=1 run_md azdo-comment-created.json azdo_comment_markdown 42 "$comment_file" 2>&1 >/dev/null)" || rc=$?
assert_eq "azdo_comment_markdown_TransportFailureFails" "1" "$rc"

# The PAT rides in on `curl -K -` stdin. Both writers, one assertion: argv is
# what a process listing shows, so that is where it must never appear.
if grep -q 's3cr3t' "$md_dir/argv.txt"; then
  fail "azdo_writes_PatNotInArgv" "found the PAT in argv"
else
  pass "azdo_writes_PatNotInArgv"
fi

assert_eq "azdo_create_markdown_item_UsageWithoutArguments" "2" \
  "$( rc=0; run_md azdo-create-item.json azdo_create_markdown_item 'User Story' >/dev/null 2>&1 || rc=$?
     printf '%s' "$rc" )"
assert_eq "azdo_comment_markdown_UsageWithoutArguments" "2" \
  "$( rc=0; run_md azdo-comment-created.json azdo_comment_markdown 42 >/dev/null 2>&1 || rc=$?
     printf '%s' "$rc" )"

rm -rf "$md_dir"

section "azdo_description_format / azdo_set_markdown_description — the Markdown field"

# #683 — a board now holds HTML items beside Markdown ones, so /enrich has to
# ask each item which it is before composing a body. Reading it wrong writes
# HTML into a Markdown item, where it is stored as raw text.
df_dir="$(mktemp -d)"
# shellcheck disable=SC2030,SC2031
run_fmt() {
  local az_fixture="$1" curl_fixture="$2"; shift 2
  (
    export PATH="$MOCKS:$PATH"
    export AZ_MOCK_FIXTURE="$FIXTURES/$az_fixture"
    export CURL_MOCK_FIXTURE="$FIXTURES/$curl_fixture"
    export CURL_MOCK_BODY_LOG="$df_dir/body.txt" CURL_MOCK_LOG="$df_dir/argv.txt"
    export AZDO_ORG=contoso AZDO_PROJECT='Contoso Project' AZDO_REPO=consumer-repo
    export AZURE_DEVOPS_EXT_PAT=s3cr3t
    # shellcheck disable=SC1090
    source "$LIB"
    "$@"
  )
}

assert_eq "azdo_description_format_Markdown" "markdown" \
  "$(run_fmt azdo-workitem-with-description.json azdo-workitem-format-markdown.json \
      azdo_description_format 7)"

# The service has returned both spellings; a case-sensitive compare would read
# `Markdown` as "not markdown" and send HTML into a Markdown item.
assert_eq "azdo_description_format_CaseInsensitive" "markdown" \
  "$(run_fmt azdo-workitem-with-description.json azdo-workitem-format-markdown-capitalised.json \
      azdo_description_format 7)"

# An absent key is how the API spells "HTML" — every item created before the
# format op existed omits it.
assert_eq "azdo_description_format_AbsentIsHtml" "html" \
  "$(run_fmt azdo-workitem-with-description.json azdo-workitem-format-absent.json \
      azdo_description_format 7)"

rc=0
out="$(CURL_MOCK_FAIL=1 run_fmt azdo-workitem-with-description.json azdo-workitem-format-markdown.json \
        azdo_description_format 7 2>/dev/null)" || rc=$?
assert_eq "azdo_description_format_ReadFails" "1" "$rc"
assert_eq "azdo_description_format_ReadFailsPrintsNothing" "" "$out"

# A response without `fields` is the same read failure azdo_description treats
# it as: guessing `html` from a broken read is how HTML lands in a Markdown item.
rc=0
out="$(run_fmt azdo-workitem-with-description.json azdo-workitem-no-fields.json \
        azdo_description_format 7 2>/dev/null)" || rc=$?
assert_eq "azdo_description_format_NoFieldsFails" "1" "$rc"
assert_eq "azdo_description_format_NoFieldsPrintsNothing" "" "$out"

: > "$df_dir/argv.txt"
run_fmt azdo-workitem-with-description.json azdo-workitem-format-markdown.json \
  azdo_description_format 7 >/dev/null
if grep -qF -- 'https://dev.azure.com/contoso/Contoso%20Project/_apis/wit/workitems/7?api-version=7.1' "$df_dir/argv.txt"; then
  pass "azdo_description_format_ProjectScopedUrl"
else
  fail "azdo_description_format_ProjectScopedUrl" "argv: $(cat "$df_dir/argv.txt")"
fi

# The write. The body carries the characters that break a hand-quoted builder,
# and it must arrive byte-identical with the format op alongside it.
md_desc_file="$df_dir/description.md"
# SC2016: `$x` is literal issue-body text, not an expansion.
# shellcheck disable=SC2016
printf '%s\n' \
  'He said "hi" and C:\temp\x' \
  '' \
  '## Implementation Plan' \
  '' \
  '```bash' \
  'printf "%s\n" "$x"' \
  '```' > "$md_desc_file"

: > "$df_dir/body.txt"; : > "$df_dir/argv.txt"
rc=0
run_fmt azdo-workitem-with-description.json azdo-set-markdown-description-stored.json \
  azdo_set_markdown_description 7 "$md_desc_file" >/dev/null || rc=$?
assert_eq "azdo_set_markdown_description_Succeeds" "0" "$rc"

# json-patch op reader: <body-file> <path> -> the op's value, or MISSING.
df_op_value() {
  python3 -c '
import json, sys
ops = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
for op in ops:
    if op["path"] == sys.argv[2]:
        sys.stdout.write(op["value"]); break
else:
    sys.stdout.write("MISSING")' "$@"
}

assert_eq "azdo_set_markdown_description_FormatOp" "Markdown" \
  "$(df_op_value "$df_dir/body.txt" /multilineFieldsFormat/System.Description)"

assert_eq "azdo_set_markdown_description_BodyByteIdentical" "$(cat "$md_desc_file")" \
  "$(df_op_value "$df_dir/body.txt" /fields/System.Description)"

# An item that already has a description is REPLACED, never appended to.
assert_eq "azdo_set_markdown_description_ReplacesExisting" "replace" \
  "$(python3 -c '
import json, sys
ops = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
print(next(o["op"] for o in ops if o["path"] == "/fields/System.Description"))' "$df_dir/body.txt")"

: > "$df_dir/body.txt"
run_fmt azdo-workitem-no-description.json azdo-set-markdown-description-stored.json \
  azdo_set_markdown_description 7 "$md_desc_file" >/dev/null
assert_eq "azdo_set_markdown_description_AddsWhenAbsent" "add" \
  "$(python3 -c '
import json, sys
ops = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
print(next(o["op"] for o in ops if o["path"] == "/fields/System.Description"))' "$df_dir/body.txt")"

# A failed read must not become a write: composing from an empty read would
# pick `add` and append to the body it meant to replace.
rm -f "$df_dir/body.txt"
rc=0
run_fmt azdo-workitem-no-fields.json azdo-set-markdown-description-stored.json \
  azdo_set_markdown_description 7 "$md_desc_file" >/dev/null 2>&1 || rc=$?
assert_eq "azdo_set_markdown_description_UnreadableItemFails" "1" "$rc"
if [[ -s "$df_dir/body.txt" ]]; then
  fail "azdo_set_markdown_description_UnreadableItemSendsNoPatch" "a request body was recorded"
else
  pass "azdo_set_markdown_description_UnreadableItemSendsNoPatch"
fi

rc=0
run_fmt azdo-workitem-with-description.json azdo-workitem-no-fields.json \
  azdo_set_markdown_description 7 "$md_desc_file" >/dev/null 2>&1 || rc=$?
assert_eq "azdo_set_markdown_description_UnexpectedResponseFails" "1" "$rc"

assert_eq "azdo_set_markdown_description_UsageWithoutFile" "2" \
  "$( rc=0; run_fmt azdo-workitem-with-description.json azdo-set-markdown-description-stored.json \
       azdo_set_markdown_description 7 >/dev/null 2>&1 || rc=$?
     printf '%s' "$rc" )"
assert_eq "azdo_set_markdown_description_UsageUnreadableFile" "2" \
  "$( rc=0; run_fmt azdo-workitem-with-description.json azdo-set-markdown-description-stored.json \
       azdo_set_markdown_description 7 "$df_dir/nope.md" >/dev/null 2>&1 || rc=$?
     printf '%s' "$rc" )"

# #500 -- the Markdown write is guarded exactly like azdo_set_description.
first_op() {
  python3 -c '
import json, sys
b = json.loads(open(sys.argv[1]).read().strip().splitlines()[-1])
print(b[0]["op"], b[0]["path"], b[0]["value"])' "$df_dir/body.txt"
}
: > "$df_dir/body.txt"
run_fmt azdo-workitem-with-description.json azdo-set-markdown-description-stored.json \
  azdo_set_markdown_description 7 "$md_desc_file" >/dev/null
assert_eq "set_markdown leads with a test on the rev it read" "test /rev 3" "$(first_op)"

: > "$df_dir/body.txt"
run_fmt azdo-workitem-with-description.json azdo-set-markdown-description-stored.json \
  azdo_set_markdown_description 7 "$md_desc_file" 99 >/dev/null
assert_eq "set_markdown: an explicit rev wins" "test /rev 99" "$(first_op)"

: > "$df_dir/argv.txt"
rc=0; out="$(run_fmt azdo-workitem-with-description.json azdo-set-tags-rev-conflict.json \
  azdo_set_markdown_description 7 "$md_desc_file" 2>/dev/null)" || rc=$?
assert_eq "set_markdown lost race exits 64" "64" "$rc"
assert_eq "set_markdown lost race prints nothing" "" "$out"
assert_eq "set_markdown lost race is not retried" "1" \
  "$(wc -l < "$df_dir/argv.txt" | tr -d ' ')"

rc=0
run_fmt azdo-workitem-with-description.json azdo-set-markdown-description-stored.json \
  azdo_set_markdown_description 7 "$md_desc_file" abc >/dev/null 2>&1 || rc=$?
assert_eq "set_markdown rejects a non-integer expected rev" "2" "$rc"

# A read without an integer rev refuses the write.
printf '{"id": 7, "fields": {"System.Id": 7}}' > "$df_dir/no-rev.json"
: > "$df_dir/body.txt"
rc=0
# shellcheck disable=SC2030,SC2031
(
  export PATH="$MOCKS:$PATH" AZ_MOCK_FIXTURE="$df_dir/no-rev.json" \
         CURL_MOCK_FIXTURE="$FIXTURES/azdo-set-markdown-description-stored.json" \
         CURL_MOCK_BODY_LOG="$df_dir/body.txt" \
         AZDO_ORG=contoso AZDO_PROJECT=MyProject AZDO_REPO=my-repo \
         AZURE_DEVOPS_EXT_PAT=not-a-real-token
  # shellcheck disable=SC1090
  source "$LIB"; azdo_set_markdown_description 7 "$md_desc_file" >/dev/null 2>&1
) || rc=$?
assert_eq "set_markdown without a read rev refuses (exit 1)" "1" "$rc"
assert_eq "set_markdown without a read rev sends no PATCH" "0" \
  "$(wc -c < "$df_dir/body.txt" | tr -d ' ')"

# A non-JSON response (proxy interstitial) is a generic failure, no traceback.
rc=0; err="$(run_fmt azdo-workitem-with-description.json azdo-response-not-json.html \
  azdo_set_markdown_description 7 "$md_desc_file" 2>&1 >/dev/null)" || rc=$?
assert_eq "patch helper: non-JSON response exits 1" "1" "$rc"
case "$err" in
  *Traceback*) fail "patch helper: non-JSON response has no traceback" "$err" ;;
  *"unparseable response"*) pass "patch helper: non-JSON response reports unparseable" ;;
  *) fail "patch helper: non-JSON response names the problem" "$err" ;;
esac

if grep -q 's3cr3t' "$df_dir/argv.txt"; then
  fail "azdo_markdown_helpers_PatNotInArgv" "found the PAT in argv"
else
  pass "azdo_markdown_helpers_PatNotInArgv"
fi

rm -rf "$df_dir"

section "azdo_ensure_tag / tag self-heal — a missing tag definition is created, then the write retried once"

# A work-item write that names a tag the project has no usable definition for
# fails with TagDefinitionNotFoundException, and nothing is applied. The
# Tagging API creates the definition with the same PAT. Live evidence and the
# fixture's provenance: docs/ai-notes/2026-12-22-azdo-tag-definition-missing.md.
et_dir="$(mktemp -d)"
# shellcheck disable=SC2030,SC2031
run_tags_seq() { # <fixture>... -- <function> [args...]
  local fixtures=()
  while [[ "$1" != "--" ]]; do fixtures+=("$FIXTURES/$1"); shift; done; shift
  printf '%s\n' "${fixtures[@]}" > "$et_dir/seq.txt"
  : > "$et_dir/body.txt"; : > "$et_dir/argv.txt"
  (
    export PATH="$MOCKS:$PATH"
    export CURL_MOCK_SEQUENCE="$et_dir/seq.txt"
    export CURL_MOCK_BODY_LOG="$et_dir/body.txt" CURL_MOCK_LOG="$et_dir/argv.txt"
    export AZDO_ORG=contoso AZDO_PROJECT='Contoso Project' AZDO_REPO=my-repo
    export AZURE_DEVOPS_EXT_PAT=not-a-real-token
    # shellcheck disable=SC1090
    source "$LIB"
    "$@"
  )
}

rc=0; run_tags_seq azdo-project.json azdo-tag-created.json -- azdo_ensure_tag ai-implement >/dev/null 2>&1 || rc=$?
assert_eq "ensure_tag_created_exits_0" "0" "$rc"
assert_eq "ensure_tag_resolves_the_project_by_encoded_name" "1" \
  "$(grep -cF 'https://dev.azure.com/contoso/_apis/projects/Contoso%20Project?api-version=7.1' "$et_dir/argv.txt")"
assert_eq "ensure_tag_posts_to_the_project_guid_scope" "1" \
  "$(grep -cF -- '-X POST https://dev.azure.com/contoso/_apis/tagging/scopes/00000000-0000-4000-8000-0000000000aa/tags?api-version=7.1-preview.1' "$et_dir/argv.txt")"
assert_eq "ensure_tag_sends_the_name" '{"name": "ai-implement"}' "$(tail -n1 "$et_dir/body.txt")"

rc=0; run_tags_seq azdo-project.json azdo-tag-exists.json -- azdo_ensure_tag ai-implement >/dev/null 2>&1 || rc=$?
assert_eq "ensure_tag_already_exists_is_success" "0" "$rc"

rc=0; run_tags_seq azdo-project.json azdo-tag-create-denied.json -- azdo_ensure_tag ai-implement >/dev/null 2>&1 || rc=$?
assert_eq "ensure_tag_other_error_exits_1" "1" "$rc"

rc=0; run_tags_seq azdo-response-not-json.html -- azdo_ensure_tag ai-implement >/dev/null 2>&1 || rc=$?
assert_eq "ensure_tag_unreadable_project_exits_1" "1" "$rc"
assert_eq "ensure_tag_unreadable_project_sends_no_post" "0" "$(grep -c 'tagging' "$et_dir/argv.txt" || true)"

rc=0; run_tags_seq azdo-project.json -- azdo_ensure_tag '' >/dev/null 2>&1 || rc=$?
assert_eq "ensure_tag_empty_name_is_usage_error" "2" "$rc"

# Self-heal in azdo_set_tags: PATCH fails, every tag in the set is ensured
# (the error names only a GUID, not the tag), the IDENTICAL body is resent once.
out=""; rc=0
out=$(run_tags_seq azdo-tag-definition-missing.json azdo-project.json azdo-tag-created.json \
        azdo-tag-exists.json azdo-set-tags-replaced.json -- azdo_set_tags 4 'alpha; beta' 12 2>/dev/null) || rc=$?
assert_eq "set_tags_missing_definition_heals_exits_0" "0" "$rc"
assert_eq "set_tags_missing_definition_heals_echoes_tags" "alpha" "$out"
assert_eq "set_tags_heal_ensures_every_tag_in_the_set" '{"name": "alpha"},{"name": "beta"}' \
  "$(sed -n '2p;3p' "$et_dir/body.txt" | paste -sd,)"
if [[ "$(sed -n 1p "$et_dir/body.txt")" == "$(sed -n 4p "$et_dir/body.txt")" ]]; then
  pass "set_tags_heal_resends_the_identical_body"
else
  fail "set_tags_heal_resends_the_identical_body" "$(cat "$et_dir/body.txt")"
fi

rc=0; err=$(run_tags_seq azdo-tag-definition-missing.json azdo-project.json azdo-tag-created.json \
        azdo-tag-definition-missing.json -- azdo_set_tags 4 'alpha' 12 2>&1 >/dev/null) || rc=$?
assert_eq "set_tags_still_missing_after_heal_exits_1" "1" "$rc"
case "$err" in
  *"add the tag once by hand"*) pass "set_tags_still_missing_names_the_manual_fix" ;;
  *) fail "set_tags_still_missing_names_the_manual_fix" "$err" ;;
esac
assert_eq "set_tags_heals_at_most_once" "2" "$(grep -c 'wit/workitems' "$et_dir/argv.txt")"

rc=0; run_tags_seq azdo-tag-definition-missing.json azdo-project.json azdo-tag-create-denied.json \
  -- azdo_set_tags 4 'alpha' 12 >/dev/null 2>&1 || rc=$?
assert_eq "set_tags_heal_cannot_create_exits_1" "1" "$rc"
assert_eq "set_tags_heal_cannot_create_does_not_retry" "1" "$(grep -c 'wit/workitems' "$et_dir/argv.txt")"

rc=0; run_tags_seq azdo-set-tags-rev-conflict.json -- azdo_set_tags 4 'alpha' 12 >/dev/null 2>&1 || rc=$?
assert_eq "set_tags_rev_conflict_still_exits_64" "64" "$rc"
assert_eq "set_tags_rev_conflict_makes_no_tagging_call" "0" "$(grep -c 'tagging' "$et_dir/argv.txt" || true)"

# The same heal on create: a failed create creates nothing, so resending is safe.
desc="$et_dir/description.md"; printf 'body\n' > "$desc"
out=""; rc=0
out=$(run_tags_seq azdo-tag-definition-missing.json azdo-project.json azdo-tag-created.json \
        azdo-tag-created.json azdo-create-item.json -- azdo_create_markdown_item \
        'User Story' 'T' 'Contoso Project\my-repo' 'enhancement; roadmap' "$desc" 2>/dev/null) || rc=$?
assert_eq "create_item_missing_definition_heals_prints_id" "0 42" "$rc $out"
if [[ "$(sed -n 1p "$et_dir/body.txt")" == "$(sed -n 4p "$et_dir/body.txt")" ]]; then
  pass "create_item_heal_resends_the_identical_body"
else
  fail "create_item_heal_resends_the_identical_body" "$(cat "$et_dir/body.txt")"
fi

out=""; rc=0
out=$(run_tags_seq azdo-create-item-error.json -- azdo_create_markdown_item \
        'User Story' 'T' 'Contoso Project\my-repo' 'enhancement' "$desc" 2>/dev/null) || rc=$?
assert_eq "create_item_other_error_makes_no_tagging_call" "1 0" "$rc $(grep -c 'tagging' "$et_dir/argv.txt" || true)"

if grep -q 'not-a-real-token' "$et_dir/argv.txt"; then
  fail "tag_heal_pat_not_in_argv" "found the PAT in argv"
else
  pass "tag_heal_pat_not_in_argv"
fi

rm -rf "$et_dir"

# --- summary -------------------------------------------------------------

printf '\n%s─────%s\n' "$C_DIM" "$C_OFF"
printf '  %s%d passed%s' "$C_GREEN" "$PASS" "$C_OFF"
if [ "$FAIL" -gt 0 ]; then
  printf ', %s%d failed%s\n' "$C_RED" "$FAIL" "$C_OFF"
  printf '\nFailed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf '  - %s\n' "$n"; done
  exit 1
fi
printf '\n'
exit 0
