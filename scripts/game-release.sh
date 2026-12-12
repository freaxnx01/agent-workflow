#!/usr/bin/env bash
#
# game-release.sh — release one browser game and build its Pages files (#813).
#
# Usage: scripts/game-release.sh <game-dir>
#   Run from the root of the game repo's checkout (full history, tags fetched).
#   <game-dir> holds release.json, version.js and CHANGELOG.md ("." for a
#   single-game repo).
#
# Steps (spec: docs/superpowers/specs/2026-12-12-game-release-workflow-design.md):
#   1. read <game-dir>/release.json
#   2. find the game's latest <tagPrefix>X.Y.Z tag; at HEAD already -> step 6
#   3. bump level from the commits since that tag touching the game's paths
#   4. next version by channel; no bump -> no release
#   5. tag HEAD, push the tag, create the GitHub Release
#   6. write the version into <game-dir>/version.js and generate
#      <game-dir>/release-notes.json — into the working tree that the workflow
#      uploads as the Pages artifact. Nothing is ever committed.
#
# Env:
#   GR_DRY_RUN=1       print what would be tagged and released, push nothing;
#                      step 6 still runs, as if the release had been cut
#   GR_RELEASES_JSON   file with the releases array, instead of the GitHub API
#   GITHUB_REPOSITORY  owner/repo, for the API and the CHANGELOG link
#   GH_TOKEN           for `gh`
#
# Exit codes: 0 done (released or not); 1 invalid config or a failed git/gh step.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/game-release.sh
source "$HERE/lib/game-release.sh"

# changelog_path DIR — the repo-relative path of DIR's CHANGELOG.md.
changelog_path() {
  local dir="${1%/}"
  dir="${dir#./}"
  if [[ -z "$dir" || "$dir" == . ]]; then echo CHANGELOG.md
  else echo "$dir/CHANGELOG.md"; fi
}

# show_at REV PATH OUT — write PATH as of REV to OUT; print OUT, or nothing
# when the file did not exist at REV.
show_at() {
  if git show "$1:$2" > "$3" 2>/dev/null; then echo "$3"; fi
}

# write_body TAG PREV_TAG DIR OUT — the Release body for TAG into OUT.
write_body() {
  local tag="$1" prev_tag="$2" dir="$3" out="$4" path head="" prev="" url=""
  path="$(changelog_path "$dir")"
  head="$(show_at HEAD "$path" "$WORK/head.md")"
  [[ -n "$head" ]] || head=/dev/null
  [[ -n "$prev_tag" ]] && prev="$(show_at "$prev_tag" "$path" "$WORK/prev.md")"
  if [[ -n "${GITHUB_REPOSITORY:-}" ]]; then
    url="${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/blob/$tag/$path"
  fi
  gr_release_body "$head" "$prev" "$url" > "$out"
}

# publish TAG PREFIX BODY_FILE — tag HEAD, push the tag, create the Release.
publish() {
  local tag="$1" prefix="$2" body="$3" latest=--latest=false
  [[ "$prefix" == v ]] && latest=--latest
  echo "Tagging HEAD as $tag and pushing the tag."
  git tag "$tag" HEAD
  git push origin "refs/tags/$tag"
  echo "Creating the GitHub Release $tag."
  gh release create "$tag" --verify-tag --title "$tag" --notes-file "$body" "$latest"
  echo "Released $tag."
}

# build DIR PREFIX NOTES VERSION — the Pages files for one game.
build() {
  local dir="$1" prefix="$2" notes="$3" version="$4"
  if [[ -n "$version" && -f "$dir/version.js" ]]; then
    echo "Writing $version into $dir/version.js."
    gr_write_version "$dir/version.js" "$version"
  fi
  echo "Writing $dir/release-notes.json from the last $notes $prefix releases."
  gr_notes_json "$prefix" "$notes" "$version" > "$dir/release-notes.json"
  echo "Wrote $dir/release-notes.json."
}

main() {
  local dir="${1:?usage: game-release.sh <game-dir>}"
  local config channel prefix notes latest prev_version level next tag version
  local -a paths

  echo "Reading $dir/release.json."
  config="$(gr_read_config "$dir")"
  read -r channel prefix notes <<< "$(sed -n 1p <<< "$config")"
  mapfile -t paths < <(sed -n '3,$p' <<< "$config")

  latest="$(gr_latest_tag "$prefix")"
  prev_version="${latest#"$prefix"}"
  version="$prev_version"

  if [[ -n "$latest" && "$(git rev-list -n 1 "$latest")" == "$(git rev-parse HEAD)" ]]; then
    echo "$dir: already released $latest at HEAD; nothing to tag."
  else
    level="$(gr_commit_messages "$latest" "${paths[@]}" | gr_bump_level)"
    next="$(gr_next_version "$channel" "$prev_version" "$level")"
    if [[ -z "$next" ]]; then
      echo "$dir: no release (no feat/fix/perf/breaking commits for this game since ${latest:-the start})."
    else
      tag="$prefix$next"
      write_body "$tag" "$latest" "$dir" "$WORK/body.md"
      if [[ "${GR_DRY_RUN:-}" == 1 ]]; then
        echo "$dir: would release $tag ($level bump since ${latest:-the start}) with this body:"
        cat "$WORK/body.md"
        echo
      else
        publish "$tag" "$prefix" "$WORK/body.md"
      fi
      version="$next"
    fi
  fi

  build "$dir" "$prefix" "$notes" "$version"
}

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
main "$@"
