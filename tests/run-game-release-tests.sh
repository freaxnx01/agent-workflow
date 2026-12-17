#!/usr/bin/env bash
#
# run-game-release-tests.sh — Layer-1 tests for scripts/lib/game-release.sh and
# scripts/game-release.sh (#813).
#
# Every case runs against a throwaway git repo built in a mktemp dir, and every
# GitHub read goes through the GR_RELEASES_JSON seam — no network, no gh.
#
# Usage: tests/run-game-release-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
# Changelog fixtures carry literal backticks in single quotes on purpose.
# shellcheck disable=SC2016
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LIB="$ROOT/scripts/lib/game-release.sh"
SCRIPT="$ROOT/scripts/game-release.sh"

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

assert_eq() {
  local got="$1" want="$2" name="$3"
  if [[ "$got" == "$want" ]]; then pass "$name"
  else fail "$name" "want [$want], got [$got]"; fi
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# Hermetic git: no user config, a fixed identity, no signing.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid

if [[ -f "$LIB" ]]; then
  # shellcheck source=../scripts/lib/game-release.sh disable=SC1091
  source "$LIB"
else
  printf 'missing %s\n' "$LIB" >&2
fi

# commit SUBJECT [BODY] — an empty commit touching FILE (default: root.txt).
commit() {
  local subject="$1" body="${2:-}" file="${3:-root.txt}"
  mkdir -p "$(dirname "$file")"
  printf '%s\n' "$subject" >> "$file"
  git add -A
  if [[ -n "$body" ]]; then git commit -qm "$subject" -m "$body"
  else git commit -qm "$subject"; fi
}

# mk_repo [with-sub] — a fresh repo with one root game, optionally a second
# game in sub/. Leaves the shell cd'd into it.
mk_repo() {
  local dir
  dir="$(mktemp -d "$WORK/repo.XXXXXX")"
  cd "$dir"
  git init -q -b main
  printf '%s\n' '{"channel":"beta"}' > release.json
  printf '%s\n' '// mirror' 'window.GAME_VERSION = "0.0.0";' > version.js
  printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '### Added' '' > CHANGELOG.md
  if [[ "${1:-}" == with-sub ]]; then
    mkdir -p sub
    printf '%s\n' '{"channel":"beta","tagPrefix":"sub-v","paths":["sub"]}' > sub/release.json
    printf '%s\n' 'export const VERSION = "0.0.0";' > sub/version.js
    cp CHANGELOG.md sub/CHANGELOG.md
  fi
  git add -A
  git commit -qm "chore: scaffold"
}

# bump MSG... — bump level of the given messages, fed NUL-separated.
bump() {
  local msg
  for msg in "$@"; do printf '%s\0' "$msg"; done | gr_bump_level
}

# --- gr_bump_level -----------------------------------------------------------

section "gr_bump_level"
assert_eq "$(bump 'feat: x')" minor "gr_bump_level_feat_minor"
assert_eq "$(bump 'fix: x')" patch "gr_bump_level_fix_patch"
assert_eq "$(bump 'perf(a): x')" patch "gr_bump_level_perfWithScope_patch"
assert_eq "$(bump 'feat!: x')" major "gr_bump_level_bang_major"
assert_eq "$(bump $'fix: x\n\nBREAKING CHANGE: y')" major "gr_bump_level_breakingFooter_major"
assert_eq "$(bump 'chore: x' 'docs: y')" none "gr_bump_level_choreAndDocs_none"
assert_eq "$(bump 'fix: a' 'feat(ui): b' 'chore: c')" minor "gr_bump_level_mixedFixFeat_minor"
assert_eq "$(bump 'Merge branch x' 'featx: y')" none "gr_bump_level_nonConventional_none"
assert_eq "$(printf '' | gr_bump_level)" none "gr_bump_level_noCommits_none"

# --- gr_next_version ---------------------------------------------------------

section "gr_next_version"
assert_eq "$(gr_next_version beta 0.2.0 minor)" 0.3.0 "gr_next_version_betaMinor_bumpsMinor"
assert_eq "$(gr_next_version beta 0.2.0 major)" 0.3.0 "gr_next_version_betaMajor_bumpsMinor"
assert_eq "$(gr_next_version beta 0.2.0 patch)" 0.2.1 "gr_next_version_betaPatch_bumpsPatch"
assert_eq "$(gr_next_version beta 0.2.0 none)" "" "gr_next_version_betaNone_empty"
assert_eq "$(gr_next_version beta '' minor)" 0.1.0 "gr_next_version_betaNoTag_0.1.0"
assert_eq "$(gr_next_version beta '' patch)" 0.1.0 "gr_next_version_betaNoTagPatch_0.1.0"
assert_eq "$(gr_next_version beta '' none)" "" "gr_next_version_betaNoTagNone_empty"
assert_eq "$(gr_next_version stable 1.2.3 major)" 2.0.0 "gr_next_version_stableMajor_bumpsMajor"
assert_eq "$(gr_next_version stable 1.2.3 minor)" 1.3.0 "gr_next_version_stableMinor_bumpsMinor"
assert_eq "$(gr_next_version stable 1.2.3 patch)" 1.2.4 "gr_next_version_stablePatch_bumpsPatch"
assert_eq "$(gr_next_version stable 0.9.0 patch)" 1.0.0 "gr_next_version_stableAfterBeta_1.0.0"
assert_eq "$(gr_next_version stable '' fix 2>/dev/null || true)" "" "gr_next_version_unknownLevel_empty"
assert_eq "$(gr_next_version stable '' minor)" 1.0.0 "gr_next_version_stableNoTag_1.0.0"

# --- gr_latest_tag -----------------------------------------------------------

section "gr_latest_tag"
mk_repo
git tag v0.2.0
git tag v0.10.0
git tag sub-v0.1.0
git tag v0.11.0-rc.1
git tag vfoo
assert_eq "$(gr_latest_tag v)" v0.10.0 "gr_latest_tag_versionSort_v0.10.0"
assert_eq "$(gr_latest_tag sub-v)" sub-v0.1.0 "gr_latest_tag_otherPrefix_sub-v0.1.0"
assert_eq "$(gr_latest_tag zuerich-v)" "" "gr_latest_tag_noTag_empty"

# --- gr_commit_messages ------------------------------------------------------

section "gr_commit_messages"
mk_repo with-sub
git tag v0.1.0
commit "feat(sub): only the sub game" "" sub/x.txt
assert_eq "$(gr_commit_messages v0.1.0 . ':(exclude)sub' | gr_bump_level)" none \
  "gr_commit_messages_subOnlyFeat_noneForRoot"
assert_eq "$(gr_commit_messages '' sub | gr_bump_level)" minor \
  "gr_commit_messages_subOnlyFeat_minorForSub"
commit "fix: root change"
assert_eq "$(gr_commit_messages v0.1.0 . ':(exclude)sub' | gr_bump_level)" patch \
  "gr_commit_messages_rootFix_patchForRoot"

# --- gr_read_config ----------------------------------------------------------

section "gr_read_config"
mk_repo with-sub
cfg="$(gr_read_config .)"
assert_eq "$(sed -n 1p <<< "$cfg")" "beta v 10" "gr_read_config_defaults_betaV10"
assert_eq "$(sed -n '3,$p' <<< "$cfg")" "." "gr_read_config_defaultPaths_dir"
cfg="$(gr_read_config sub)"
assert_eq "$(sed -n 1p <<< "$cfg")" "beta sub-v 10" "gr_read_config_prefix_subV"
assert_eq "$(sed -n '3,$p' <<< "$cfg")" "sub" "gr_read_config_paths_sub"
printf '%s\n' '{"tagPrefix":"v"}' > release.json
if gr_read_config . >/dev/null 2>&1; then fail "gr_read_config_missingChannel_fails"
else pass "gr_read_config_missingChannel_fails"; fi
printf '%s\n' '{"channel":"gamma"}' > release.json
if gr_read_config . >/dev/null 2>&1; then fail "gr_read_config_unknownChannel_fails"
else pass "gr_read_config_unknownChannel_fails"; fi
printf '%s\n' '{"channel":' > release.json
if gr_read_config . >/dev/null 2>&1; then fail "gr_read_config_invalidJson_fails"
else pass "gr_read_config_invalidJson_fails"; fi
if gr_read_config nowhere >/dev/null 2>&1; then fail "gr_read_config_missingFile_fails"
else pass "gr_read_config_missingFile_fails"; fi

# --- gr_release_body ---------------------------------------------------------

section "gr_release_body"
PREV="$WORK/prev.md"
HEAD_MD="$WORK/head.md"
cat > "$PREV" <<'EOF'
# Changelog

## [Unreleased]

### Added

- `2026-12-01 10:00` Eintrag A.
  - en: Entry A.
EOF
cat > "$HEAD_MD" <<'EOF'
# Changelog

## [Unreleased]

### Added

- `2026-12-12 12:30` Die **Niederdorfstrasse** leuchtet.
  - en: The **Niederdorfstrasse** is new.

- `2026-12-01 10:00` Eintrag A.
  - en: Entry A.

### Fixed

- `2026-12-11 09:00` Eintrag C ohne Englisch.

## [0.2.0] - 2026-09-30

- `2026-09-01 08:00` Alter Eintrag D.
EOF
body="$(gr_release_body "$HEAD_MD" "$PREV")"
assert_contains "$body" '- `2026-12-12 12:30` Die **Niederdorfstrasse** leuchtet.' "gr_release_body_newEntry_included"
assert_contains "$body" '  - en: The **Niederdorfstrasse** is new.' "gr_release_body_enLine_kept"
assert_contains "$body" '- `2026-12-11 09:00` Eintrag C ohne Englisch.' "gr_release_body_fixedEntry_included"
assert_contains "$body" '### Added' "gr_release_body_addedHeading_kept"
assert_contains "$body" '### Fixed' "gr_release_body_fixedHeading_kept"
assert_not_contains "$body" 'Eintrag A' "gr_release_body_shippedEntry_excluded"
assert_not_contains "$body" 'Alter Eintrag D' "gr_release_body_cutSection_excluded"
body="$(gr_release_body "$HEAD_MD" "")"
assert_contains "$body" 'Eintrag A.' "gr_release_body_noPrevious_allEntries"
assert_not_contains "$body" 'Alter Eintrag D' "gr_release_body_noPrevious_onlyUnreleased"
body="$(gr_release_body "$PREV" "$PREV")"
assert_eq "$body" "No player-visible changes." "gr_release_body_nothingNew_placeholder"

BIG="$WORK/big.md"
{
  printf '%s\n' '# Changelog' '' '## [Unreleased]' '' '### Added' ''
  for i in $(seq 1 3000); do
    printf -- '- `2026-12-12 12:30` Entry number %05d with padding text xx.\n' "$i"
  done
} > "$BIG"
body="$(gr_release_body "$BIG" "" "https://example.invalid/CHANGELOG.md")"
if (( $(printf '%s' "$body" | wc -c) <= 100000 )); then pass "gr_release_body_huge_cappedAt100k"
else fail "gr_release_body_huge_cappedAt100k" "$(printf '%s' "$body" | wc -c) bytes"; fi
last="$(tail -n 1 <<< "$body")"
assert_contains "$last" "… and " "gr_release_body_huge_endsWithMoreLine"
assert_contains "$last" "https://example.invalid/CHANGELOG.md" "gr_release_body_huge_linksChangelog"
shown="$(grep -c '^- `' <<< "$body")"
assert_eq "$last" "… and $((3000 - shown)) more entries: see [CHANGELOG.md](https://example.invalid/CHANGELOG.md)" \
  "gr_release_body_huge_countsTheRest"

# --- gr_notes_json -----------------------------------------------------------

section "gr_notes_json"
RELEASES="$WORK/releases.json"
cat > "$RELEASES" <<'EOF'
[
  {"tag_name":"v0.2.0","draft":false,"published_at":"2026-10-01T08:00:00Z",
   "body":"### Fixed\r\n\r\n- `2026-09-30 10:00` Alter Eintrag.\r\n"},
  {"tag_name":"sub-v0.9.0","draft":false,"published_at":"2026-12-10T08:00:00Z",
   "body":"- `2026-12-10 08:00` Andere Spiel."},
  {"tag_name":"v0.10.0","draft":false,"published_at":"2026-12-11T23:30:00Z",
   "body":"### Added\n\n- `2026-12-12 00:20` Die **Brücke** leuchtet.\n  - en: The **bridge** is new.\n\n… and 3 more entries: see [CHANGELOG.md](x)"},
  {"tag_name":"v0.11.0","draft":true,"published_at":null,"body":"- `2026-12-12 13:00` Entwurf."}
]
EOF
notes="$(GR_RELEASES_JSON="$RELEASES" gr_notes_json v 10 0.10.0)"
assert_eq "$(jq -r .current <<< "$notes")" 0.10.0 "gr_notes_json_current_latest"
assert_eq "$(jq -r '.releases | length' <<< "$notes")" 2 "gr_notes_json_prefixAndDraft_filtered"
assert_eq "$(jq -r '.releases[0].version' <<< "$notes")" 0.10.0 "gr_notes_json_versionSort_newestFirst"
assert_eq "$(jq -r '.releases[0].date' <<< "$notes")" 2026-12-12 "gr_notes_json_date_europeZurich"
assert_eq "$(jq -r '.releases[0].entries | length' <<< "$notes")" 1 "gr_notes_json_moreLine_ignored"
assert_eq "$(jq -r '.releases[0].entries[0].time' <<< "$notes")" "2026-12-12 00:20" "gr_notes_json_entry_time"
assert_eq "$(jq -r '.releases[0].entries[0].de' <<< "$notes")" "Die **Brücke** leuchtet." "gr_notes_json_entry_de"
assert_eq "$(jq -r '.releases[0].entries[0].en' <<< "$notes")" "The **bridge** is new." "gr_notes_json_entry_en"
assert_eq "$(jq -r '.releases[1].entries[0] | .de == .en' <<< "$notes")" true "gr_notes_json_legacyEntry_deEqualsEn"
assert_eq "$(jq -r '.releases[1].entries[0].de' <<< "$notes")" "Alter Eintrag." "gr_notes_json_crlf_stripped"
notes="$(GR_RELEASES_JSON="$RELEASES" gr_notes_json v 1 0.10.0)"
assert_eq "$(jq -r '.releases | length' <<< "$notes")" 1 "gr_notes_json_notes1_keepsOne"
notes="$(GR_RELEASES_JSON="$RELEASES" gr_notes_json zuerich-v 10 "")"
assert_eq "$(jq -c . <<< "$notes")" '{"current":null,"releases":[]}' "gr_notes_json_noReleases_empty"

# The releases list lags a just-created release (rhyflitzer v0.3.0, 2026-12-12: the
# first deploy shipped "releases": []): the API path polls until the current one shows.
CALLS="$WORK/fetch-calls"
: > "$CALLS"
# shellcheck disable=SC2329  # invoked by gr_notes_json, which the test overrides it for
gr_fetch_releases() {
  echo x >> "$CALLS"
  if [[ "$(wc -l < "$CALLS")" -lt 3 ]]; then echo '[]'; else cat "$RELEASES"; fi
}
notes="$(GR_NOTES_WAIT=0 GITHUB_REPOSITORY=o/r gr_notes_json v 10 0.10.0)"
assert_eq "$(jq -r '.releases[0].version' <<< "$notes")" 0.10.0 "gr_notes_json_listLag_pollsUntilCurrentShows"
assert_eq "$(wc -l < "$CALLS" | tr -d ' ')" 3 "gr_notes_json_listLag_stopsOnceFound"
: > "$CALLS"
# shellcheck disable=SC2329  # invoked by gr_notes_json
gr_fetch_releases() { echo x >> "$CALLS"; echo '[]'; }
notes="$(GR_NOTES_WAIT=0 GR_NOTES_TRIES=4 GITHUB_REPOSITORY=o/r gr_notes_json v 10 0.10.0 2>/dev/null)"
assert_eq "$(wc -l < "$CALLS" | tr -d ' ')" 4 "gr_notes_json_neverShows_givesUpAfterTries"
assert_eq "$(jq -c .releases <<< "$notes")" '[]' "gr_notes_json_neverShows_writesWhatItHas"
unset -f gr_fetch_releases
# shellcheck source=../scripts/lib/game-release.sh disable=SC1091
source "$LIB"

# --- gr_write_version --------------------------------------------------------

section "gr_write_version"
VJS="$WORK/version.js"
printf '%s\n' '// mirror of "the tag"' 'window.GAME_VERSION = "0.2.0";' '// "1.2.3" stays' > "$VJS"
gr_write_version "$VJS" 0.3.0
assert_eq "$(cat "$VJS")" $'// mirror of "the tag"\nwindow.GAME_VERSION = "0.3.0";\n// "1.2.3" stays' \
  "gr_write_version_classic_firstVersionLiteral"
printf '%s\n' 'export const VERSION = "1.0.0"; // tag' > "$VJS"
gr_write_version "$VJS" 0.3.0
assert_eq "$(cat "$VJS")" 'export const VERSION = "0.3.0"; // tag' "gr_write_version_module_replaced"

# --- scripts/game-release.sh (dry run) ---------------------------------------

section "game-release.sh (GR_DRY_RUN=1)"
run_release() {
  GR_DRY_RUN=1 GR_RELEASES_JSON="$RELEASES" bash "$SCRIPT" "$@" 2>&1
}

mk_repo
git tag v0.2.0
printf '%s\n' '- `2026-12-12 12:30` Neu.' '  - en: New.' >> CHANGELOG.md
commit "feat: something new"
out="$(run_release .)"
assert_contains "$out" "would release v0.3.0" "game-release_feat_wouldRelease0.3.0"
assert_contains "$out" "Neu." "game-release_feat_printsBody"
assert_contains "$(cat version.js)" '"0.3.0"' "game-release_feat_writesVersionJs"
assert_eq "$(jq -r .current release-notes.json)" 0.3.0 "game-release_feat_writesNotesJson"
assert_eq "$(git tag -l 'v0.3.0')" "" "game-release_dryRun_noTag"

mk_repo
git tag v0.2.0
commit "docs: readme"
out="$(run_release .)"
assert_contains "$out" "no release" "game-release_docsOnly_noRelease"
assert_contains "$(cat version.js)" '"0.2.0"' "game-release_docsOnly_writesLatestTag"
assert_eq "$(jq -r .current release-notes.json)" 0.2.0 "game-release_docsOnly_writesNotesJson"

mk_repo
commit "feat: x"
git tag v0.10.0
out="$(run_release .)"
assert_contains "$out" "already released v0.10.0" "game-release_tagAtHead_alreadyReleased"
assert_contains "$(cat version.js)" '"0.10.0"' "game-release_tagAtHead_writesVersionJs"
assert_eq "$(jq -r '.releases[0].version' release-notes.json)" 0.10.0 "game-release_tagAtHead_writesNotesJson"

mk_repo
commit "docs: only docs"
out="$(run_release .)"
assert_contains "$out" "no release" "game-release_noTagDocsOnly_noRelease"
assert_contains "$(cat version.js)" '"0.0.0"' "game-release_noTag_leavesVersionJs"

mk_repo with-sub
commit "fix(sub): sub only" "" sub/y.txt
out="$(run_release sub)"
assert_contains "$out" "would release sub-v0.1.0" "game-release_subFirstRelease_sub-v0.1.0"
assert_contains "$(cat sub/version.js)" '"0.1.0"' "game-release_sub_writesSubVersionJs"
assert_contains "$(cat version.js)" '"0.0.0"' "game-release_sub_leavesRootVersionJs"

mk_repo
printf '%s\n' '{"channel":"gamma"}' > release.json
if run_release . >/dev/null; then fail "game-release_invalidConfig_fails"
else pass "game-release_invalidConfig_fails"; fi

# --- summary -----------------------------------------------------------------

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for name in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$name"; done
  exit 1
fi
exit 0
