#!/usr/bin/env bash
#
# game-release.sh — pure functions behind scripts/game-release.sh (#813).
#
# Sourced, never executed. Each function reads its inputs from arguments, stdin
# or the git repo in the current directory and prints its result; nothing here
# tags, pushes or calls GitHub except gr_notes_json, and that one only when the
# GR_RELEASES_JSON test seam is unset.
#
# Contract (schemas, bump table, release membership): freaxnx01/ai-instructions
# .ai/references/browser-game/release.md and changelog.md.

# The one shape of a changelog entry's main line: "- `YYYY-MM-DD HH:MM` text".
# shellcheck disable=SC2016  # literal backticks, not a command substitution
GR_ENTRY_RE='^- `[0-9-]+ [0-9:]+`'
# GitHub caps a Release body at 125,000 characters; stay well clear of it.
GR_BODY_LIMIT=100000

gr_die() {
  printf 'game-release: %s\n' "$*" >&2
  return 1
}

# gr_regex_prefix PREFIX — PREFIX with its regex metacharacters escaped. The
# config check allows only [A-Za-z0-9._/-], so "." is the only one that occurs.
gr_regex_prefix() {
  printf '%s' "${1//./\\.}"
}

# gr_read_config DIR — validate DIR/release.json and print
#   line 1: "<channel> <tagPrefix> <notes>"
#   line 2: "--"
#   line 3+: one git pathspec per line (default: DIR)
gr_read_config() {
  local dir="$1" file="$1/release.json" out
  [[ -f "$file" ]] || { gr_die "$file not found"; return 1; }
  out="$(jq -r --arg dir "$dir" '
    if type != "object" then error("must be a JSON object") else . end
    | if (.channel | IN("beta", "stable")) then . else
        error("channel must be \"beta\" or \"stable\", got \(.channel | tojson)") end
    | (.tagPrefix // "v") as $prefix
    | if ($prefix | type) == "string" and ($prefix | test("^[A-Za-z0-9._/-]+$")) then . else
        error("tagPrefix must match [A-Za-z0-9._/-]+") end
    | (.notes // 10) as $notes
    | if ($notes | type) == "number" and $notes >= 1 and ($notes | floor) == $notes then . else
        error("notes must be a positive integer") end
    | (.paths // [$dir]) as $paths
    | if ($paths | type) == "array" and ($paths | length) > 0
         and all($paths[]; type == "string" and length > 0) then . else
        error("paths must be a non-empty array of strings") end
    | "\(.channel) \($prefix) \($notes)", "--", $paths[]
  ' "$file" 2>&1)" || { gr_die "$file: $out"; return 1; }
  printf '%s\n' "$out"
}

# gr_latest_tag PREFIX — the highest <PREFIX>X.Y.Z tag by version sort, or
# nothing. Pre-release tags (<PREFIX>X.Y.Z-rc.1) never count.
gr_latest_tag() {
  local re
  re="^$(gr_regex_prefix "$1")[0-9]+\.[0-9]+\.[0-9]+$"
  git tag -l | { grep -E "$re" || true; } | sort -V | tail -n 1
}

# gr_commit_messages PREV PATHSPEC... — full messages of the commits since PREV
# (all of history when PREV is empty) that touch PATHSPEC, NUL-terminated.
gr_commit_messages() {
  local prev="$1" range=HEAD
  shift
  [[ -n "$prev" ]] && range="$prev..HEAD"
  git log --format='%B%x00' "$range" -- "$@"
}

# gr_bump_level — read NUL-separated commit messages on stdin, print the
# highest Conventional Commits bump among them: major | minor | patch | none.
gr_bump_level() {
  local level=0 msg subject
  local breaking_re='^[a-z]+(\([^)]*\))?!: '
  local feat_re='^feat(\([^)]*\))?: '
  local fix_re='^(fix|perf)(\([^)]*\))?: '
  while IFS= read -r -d '' msg || [[ -n "$msg" ]]; do
    msg="${msg#"${msg%%[!$'\n']*}"}"
    subject="${msg%%$'\n'*}"
    if [[ "$subject" =~ $breaking_re ]] || grep -qE '^BREAKING[ -]CHANGE: ' <<< "$msg"; then
      level=3
    elif [[ "$subject" =~ $feat_re ]] && (( level < 2 )); then
      level=2
    elif [[ "$subject" =~ $fix_re ]] && (( level < 1 )); then
      level=1
    fi
  done
  case "$level" in
    3) echo major ;;
    2) echo minor ;;
    1) echo patch ;;
    *) echo none ;;
  esac
}

# gr_next_version CHANNEL PREV_VERSION LEVEL — the next X.Y.Z by the contract's
# bump table; nothing when LEVEL is none. An empty PREV_VERSION means no tag yet.
gr_next_version() {
  local channel="$1" prev="$2" level="$3" major minor patch
  case "$level" in
    none) return 0 ;;
    major | minor | patch) ;;
    *) gr_die "unknown bump level: $level"; return 1 ;;
  esac
  case "$channel" in
    beta | stable) ;;
    *) gr_die "unknown channel: $channel"; return 1 ;;
  esac
  if [[ -z "$prev" ]]; then
    [[ "$channel" == beta ]] && echo 0.1.0 || echo 1.0.0
    return 0
  fi
  IFS=. read -r major minor patch <<< "$prev"
  if [[ "$channel" == stable ]]; then
    if (( major == 0 )); then echo 1.0.0; return 0; fi
    case "$level" in
      major) echo "$((major + 1)).0.0" ;;
      minor) echo "$major.$((minor + 1)).0" ;;
      patch) echo "$major.$minor.$((patch + 1))" ;;
    esac
    return 0
  fi
  case "$level" in
    major | minor) echo "$major.$((minor + 1)).0" ;;
    patch) echo "$major.$minor.$((patch + 1))" ;;
  esac
}

# gr_release_body HEAD_CHANGELOG [PREV_CHANGELOG] [CHANGELOG_URL] — the GitHub
# Release body: every entry under [Unreleased] in HEAD_CHANGELOG whose main
# line occurs nowhere in PREV_CHANGELOG (empty: no previous tag, so all of
# them), grouped by their ### heading, continuation lines (the "- en:" line)
# kept. Capped at GR_BODY_LIMIT on an entry boundary with an "… and N more
# entries" line that links CHANGELOG_URL when given.
gr_release_body() {
  local head="$1" prev="${2:-}" url="${3:-}"
  [[ -n "$prev" ]] || prev=/dev/null
  awk -v pf="$prev" -v limit="$GR_BODY_LIMIT" -v url="$url" -v entry_re="$GR_ENTRY_RE" '
    function rtrim(s) { sub(/[ \t\r]+$/, "", s); return s }
    function flush() {
      if (cur != "" && !(main in seen)) { n++; ent[n] = cur; grp[n] = group }
      cur = ""
    }
    FILENAME == pf { if ($0 ~ entry_re) seen[rtrim($0)] = 1; next }
    /^## / { flush(); insec = ($0 ~ /^## \[Unreleased\]/); group = ""; next }
    !insec { next }
    /^### / { flush(); group = rtrim($0); next }
    $0 ~ entry_re { flush(); cur = rtrim($0); main = cur; next }
    cur != "" && /^[ \t]+[^ \t]/ { cur = cur "\n" rtrim($0); next }
    { flush() }
    END {
      flush()
      if (n == 0) { print "No player-visible changes."; exit }
      more = "see " (url == "" ? "CHANGELOG.md" : "[CHANGELOG.md](" url ")")
      reserve = length("\n… and 000000 more entries: ") + length(more)
      out = ""; last = "\001"
      for (i = 1; i <= n; i++) {
        piece = ""
        if (grp[i] != last) {
          if (out != "") piece = "\n"
          if (grp[i] != "") piece = piece grp[i] "\n\n"
          last = grp[i]
        }
        piece = piece ent[i] "\n"
        if (length(out) + length(piece) + reserve > limit) {
          out = out "\n… and " (n - i + 1) " more entries: " more "\n"
          break
        }
        out = out piece
      }
      printf "%s", out
    }
  ' "$prev" "$head"
}

# gr_fetch_releases — every release of $GITHUB_REPOSITORY as one JSON array.
gr_fetch_releases() {
  gh api "repos/$GITHUB_REPOSITORY/releases" --paginate --jq '.[]' | jq -s .
}

# gr_releases_with [TAG] — gr_fetch_releases, polled until TAG is in the list
# (see gr_notes_json); without TAG a single fetch.
gr_releases_with() {
  local tag="${1:-}" tries="${GR_NOTES_TRIES:-10}" wait="${GR_NOTES_WAIT:-3}" releases i
  for ((i = 1; i <= tries; i++)); do
    releases="$(gr_fetch_releases)"
    if [[ -z "$tag" ]] || jq -e --arg t "$tag" 'any(.[]; .tag_name == $t)' <<< "$releases" > /dev/null; then
      printf '%s\n' "$releases"
      return 0
    fi
    ((i < tries)) && sleep "$wait"
  done
  printf 'Release %s not in the releases list after %s tries; writing the notes without it.\n' "$tag" "$tries" >&2
  printf '%s\n' "$releases"
}

# gr_notes_json PREFIX NOTES [CURRENT] — release-notes.json for one game: the
# newest NOTES non-draft GitHub Releases tagged <PREFIX>X.Y.Z, parsed back into
# entries. Reads GR_RELEASES_JSON (a file holding the releases array) when set,
# otherwise the GitHub API for $GITHUB_REPOSITORY. The API's releases list lags a
# release created a moment ago, so with CURRENT set it polls (GR_NOTES_TRIES,
# default 10, GR_NOTES_WAIT seconds apart, default 3) until <PREFIX>CURRENT shows,
# then writes what it has.
gr_notes_json() {
  local prefix="$1" notes="$2" current="${3:-}" releases
  if [[ -n "${GR_RELEASES_JSON:-}" ]]; then
    releases="$(cat "$GR_RELEASES_JSON")"
  else
    [[ -n "${GITHUB_REPOSITORY:-}" ]] || { gr_die "GITHUB_REPOSITORY is not set"; return 1; }
    releases="$(gr_releases_with "${current:+$prefix$current}")"
  fi
  TZ=Europe/Zurich jq \
    --arg re "^$(gr_regex_prefix "$prefix")[0-9]+\\.[0-9]+\\.[0-9]+$" \
    --arg prefix "$prefix" --argjson n "$notes" --arg current "$current" '
    def entries:
      (.body // "") | gsub("\r"; "") | split("\n")
      | reduce .[] as $line ([];
          if ($line | test("^- `[0-9-]+ [0-9:]+` ")) then
            . + [$line | capture("^- `(?<time>[0-9-]+ [0-9:]+)` (?<de>.*)$")]
          elif length > 0 and ($line | test("^\\s+- en: ")) then
            .[length - 1].en = ($line | sub("^\\s+- en: "; ""))
          else . end)
      | map(.en //= .de);
    {
      current: (if $current == "" then null else $current end),
      releases: (
        map(select((.draft | not) and (.tag_name | test($re))))
        | map(. + {version: .tag_name[($prefix | length):]})
        | sort_by(.version | split(".") | map(tonumber)) | reverse
        | .[:$n]
        | map({
            version,
            date: (if .published_at then
                     .published_at | fromdateiso8601 | strflocaltime("%Y-%m-%d")
                   else null end),
            entries: entries
          })
      )
    }' <<< "$releases"
}

# gr_write_version FILE VERSION — replace the first version string literal
# ("<digit>…") in FILE with VERSION; the rest of the file stays as it is.
gr_write_version() {
  local file="$1" version="$2" tmp
  tmp="$(mktemp)"
  awk -v v="$version" '
    !done && match($0, /"[0-9][^"]*"/) {
      $0 = substr($0, 1, RSTART - 1) "\"" v "\"" substr($0, RSTART + RLENGTH)
      done = 1
    }
    { print }
  ' "$file" > "$tmp"
  cat "$tmp" > "$file"
  rm -f "$tmp"
}
