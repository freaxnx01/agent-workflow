#!/usr/bin/env bash
#
# run-enrich-resume-tests.sh — Layer-1 tests for scripts/lib/enrich-resume.sh, the
# decision whether /enrich may resume an earlier run's draft (#455). Each scenario
# gets its own bare remote and clone; `gh` is a function that applies the real --jq
# filters to a JSON issue.
#
# Usage: tests/run-enrich-resume-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# shellcheck source=scripts/lib/enrich-resume.sh
source "$ROOT/scripts/lib/enrich-resume.sh"

assert_route() { # <name> <expected-prefix>
  local got
  got="$(route)"
  if [[ "$got" == "$2"* ]]; then
    PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"
  else
    FAIL=$((FAIL + 1)); printf '  ✗ %s\n      want %s…, got %s\n' "$1" "$2" "$got"
  fi
}

# gh — answers the three calls the library makes from issue.json, events.json and
# pr-files. A file named `broken` makes every call fail.
gh() {
  local filter='' prev='' arg
  [[ ! -e broken ]] || return 1
  for arg in "$@"; do [[ "$prev" == --jq ]] && filter="$arg"; prev="$arg"; done
  case "$1 $2" in
    'issue view') jq -r "$filter" ../issue.json ;;
    'pr diff') cat ../pr-files ;;
    'api repos/{owner}/{repo}/issues/7/events') jq -r "$filter" ../events.json ;;
    *) printf 'unexpected gh call: %s\n' "$*" >&2; return 1 ;;
  esac
}

# issue <jq-update> — change issue.json; event <name> <label> — append an event.
issue() { jq "$1" ../issue.json > ../i.tmp && mv ../i.tmp ../issue.json; }
event() {
  jq --arg e "$1" --arg l "$2" '. + [{id: (length + 1), event: $e, label: {name: $l}}]' \
    ../events.json > ../e.tmp && mv ../e.tmp ../events.json
}
comment() { jq --arg b "$1" '.comments += [{body: $b}]' ../issue.json > ../i.tmp && mv ../i.tmp ../issue.json; }

commit_push() { git add docs; git commit -qm "$1"; git push -q --force origin HEAD:refs/heads/docs/enrich-7; }

# scenario <name> — a fresh remote, clone and issue; cwd becomes the clone.
scenario() {
  printf '\n── %s ──\n' "$1"
  local dir
  dir="$(mktemp -d "$TMP/XXXXXX")"
  git init -q --bare -b main "$dir/remote.git"
  git clone -q "$dir/remote.git" "$dir/clone" 2>/dev/null
  cd "$dir/clone"
  git commit -q --allow-empty -m init
  git push -q origin HEAD:main
  mkdir -p docs
  printf '%s\n' '{"title":"T","body":"do X","comments":[]}' > ../issue.json
  printf '[]\n' > ../events.json
  printf '[]\n' > ../prs.json
  comment '🔒 Enrichment lock acquired at 2026-12-01T10:00:00Z'
  git switch -q -c docs/enrich-7
}
spec() { printf '# Spec\n\n<!-- enrich-basis: %s -->\n' "$(enrich_basis 7)" > docs/x-design.md; commit_push spec; }
plan() { printf '# Plan\n\n### Task 1\n\n<!-- %s -->\n' "$1" > docs/x.md; commit_push plan; }

# merge — land the draft on main with new SHAs, as a GitHub rebase merge does.
merge() {
  local head
  head="$(git rev-parse HEAD)"
  git diff --name-only origin/main...HEAD > ../pr-files
  git switch -q --detach origin/main
  git commit -q --allow-empty -m "unrelated"
  git cherry-pick "origin/main..$head" >/dev/null
  git push -q origin HEAD:main
  jq --arg h "$head" --arg t "$1" '. + [{number: (length + 90), state: "MERGED", mergedAt: $t, headRefOid: $h}]' \
    ../prs.json > ../p.tmp && mv ../p.tmp ../prs.json
}
delete_branch() { git push -q origin --delete docs/enrich-7; }

route() {
  git fetch -q --prune origin
  enrich_resume_route 7 "$(git ls-remote --heads origin docs/enrich-7 | cut -f1)" < ../prs.json 2>/dev/null
}

scenario "cut-off runs resume"
assert_route "nothing pushed yet" 'route=fresh reason=no earlier draft'
spec
assert_route "spec only" 'route=spec spec=docs/x-design.md'
plan a
assert_route "spec and plan" 'route=plan spec=docs/x-design.md plan=docs/x.md'
comment '🔒 Enrichment lock re-acquired at 2026-12-03T10:00:00Z (previous lock stale, 48h old)'
comment '🔓 Enrichment lock released at 2026-12-03T10:01:00Z (lost race to the lock acquired at 2026-12-03T10:00:30Z)'
assert_route "newer lock comments do not count" 'route=plan'
merge 2026-12-04T00:00:00Z
assert_route "merged, branch left behind" 'route=merged pr=90 spec=docs/x-design.md plan=docs/x.md'
delete_branch
assert_route "merged, branch deleted" 'route=merged pr=90'

scenario "a completed run does not resume"
spec; plan a; merge 2026-12-04T00:00:00Z; delete_branch
issue '.body += "\n\n## Implementation Plan"'
assert_route "Step 6 rewrote the body" 'route=fresh'
git switch -q -C docs/enrich-7 origin/main
printf 'more\n' >> docs/x.md
spec; plan b
assert_route "a cut-off re-enrichment resumes despite the older merged PR" 'route=plan'

scenario "an escalated run does not resume"
spec; plan a
issue '.body += "\n\n## Assumptions\n- **A1** [low] guess"'
assert_route "the escalation wrote its assumptions" 'route=fresh'
issue '.body = "do X"'
event labeled needs-human
event unlabeled needs-human
assert_route "needs-human was set and removed, body unchanged" 'route=fresh'

scenario "labels that are not an escalation do not count"
spec; plan a
event labeled enrichment-ongoing
event labeled needs-enrichment
assert_route "other labels" 'route=plan'

scenario "amendments start over"
spec
issue '.body = "do Y"'
assert_route "body edited after the spec" 'route=fresh'
plan a
assert_route "body edited between spec and plan" 'route=fresh'
merge 2026-12-04T00:00:00Z
assert_route "body edited before the merge" 'route=fresh'

scenario "comments count, edited and deleted ones too"
comment 'please use blue'
spec; plan a
assert_route "a comment the draft already knew" 'route=plan'
issue '.comments[1].body = "please use red"'
assert_route "an old comment was edited" 'route=fresh'
issue 'del(.comments[1])'
assert_route "an old comment was deleted" 'route=fresh'

scenario "a human note on a lock line counts"
spec; plan a
comment '🔒 Enrichment lock acquired at 2026-12-05T10:00:00Z
Also drop the old API.'
assert_route "text below the lock line" 'route=fresh'

scenario "anything unclear starts over"
printf '# Spec\n' > docs/x-design.md; commit_push spec; plan a
assert_route "a draft without a fingerprint" 'route=fresh'
spec
touch broken
assert_route "the issue cannot be read" 'route=fresh reason=the issue could not be read'
rm broken
assert_route "the same draft once it can" 'route=plan'
printf '' > ../prs.json
assert_route "the PR list came back empty" 'route=fresh reason=the PR list could not be read'
printf '[]\n' > ../prs.json
printf '### Task 1\n' > docs/other.md; commit_push other
assert_route "two plans" 'route=fresh reason=more than one plan'

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
