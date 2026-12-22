#!/usr/bin/env bash
#
# check-dispatch-number-inputs.sh — Does a caller workflow forward a dispatched
# `type: number` input into a reusable workflow as a string?
#
# A `gh workflow run review.yml -f pr-number=850` dispatch delivers every input
# as a string, whatever the caller declared. Passing it on raw —
# `pr-number: ${{ inputs.pr-number }}` — into a called workflow whose input is
# `type: number` makes GitHub refuse the whole run while it evaluates the
# reusable workflow's inputs: `startup_failure`, zero jobs, no logs, and an
# annotation reading `Unexpected value '850'` (#851). Only the web UI shows it.
#
# `fromJSON(inputs.pr-number)` converts the string back to a number at the call
# site, which is what the called workflow's input type expects.
#
# Usage: check-dispatch-number-inputs.sh <caller.yml|->
#   '-' reads the caller from stdin.
#
# Scope: `workflow_dispatch` inputs declared `type: number`, referenced as
# `inputs.<name>` or `github.event.inputs.<name>` in a job-level `with:` value.
# String and boolean inputs are not affected, and a `with:` on a step (rather
# than on a job) feeds an action, whose inputs are strings anyway.
#
# Known gap — the `with:` value must be a scalar on the key's own line. A value
# written as a block or folded scalar (`pr-number: >` then the expression on the
# next line) reads as empty here and is never flagged. Nobody writes a PR number
# that way, but a clean exit is not proof for a caller that does.
#
# Output: one line per finding,
#   <key>: forwards number input '<name>' as a string — wrap it in fromJSON()
# Exit codes: 0 no finding; 1 at least one finding; 2 bad arguments / unreadable file.
set -euo pipefail
IFS=$'\n\t'

usage_error() { printf 'error: %s\n' "$1" >&2; exit 2; }

# findings <file> — one line per job-level `with:` value that forwards a number
# dispatch input without fromJSON().
#
# One awk pass, tracking the YAML path by indentation: a key line pops the
# stack down to its own indent and pushes itself, so `skey[1]/skey[2]/...` is
# the path of the current key. List items (`- uses: ...`) are not keys, so a
# step's `with:` keeps `steps` on the stack and never looks like a job's.
# A key may be quoted — repos write `"on":` to dodge YAML 1.1 truthiness — so
# surrounding quotes are stripped before the key joins the path.
# The number inputs are only known once `on:` has been read, so the `with:`
# values are collected and matched at END.
findings() {
  awk '
    function path(  i, p) { for (i = 1; i <= depth; i++) p = p "/" skey[i]; return p }
    /^[[:space:]]*(#|$)/ { next }
    {
      match($0, /^ */); ind = RLENGTH
      line = $0
      sub(/[[:space:]]+#.*$/, "", line)
      sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line)

      while (depth > 0 && sind[depth] >= ind) depth--
      if (line !~ /^["'\'']?[A-Za-z0-9_.-]+["'\'']?:([[:space:]]|$)/) next

      key = line; sub(/:.*/, "", key); gsub(/^["'\'']|["'\'']$/, "", key)
      val = line; sub(/^[^:]*:[[:space:]]*/, "", val)
      depth++; sind[depth] = ind; skey[depth] = key

      if (val == "number" && path() ~ /^\/on\/workflow_dispatch\/inputs\/[^\/]+\/type$/)
        isnumber[skey[depth - 1]] = 1

      if (depth == 4 && skey[1] == "jobs" && skey[3] == "with") {
        withkey[++seen] = key; withval[seen] = val
      }
    }
    END {
      for (i = 1; i <= seen; i++) {
        if (tolower(withval[i]) ~ /fromjson\(/) continue
        for (name in isnumber) {
          if (withval[i] ~ "(^|[^A-Za-z0-9_-])(github\\.event\\.)?inputs\\." name "([^A-Za-z0-9_-]|$)") {
            printf "%s: forwards number input '\''%s'\'' as a string — wrap it in fromJSON()\n", withkey[i], name
            break
          }
        }
      }
    }' "$1"
}

main() {
  [[ $# -eq 1 ]] || usage_error "usage: check-dispatch-number-inputs.sh <caller.yml|->"
  local caller="$1"
  if [[ "$caller" == - ]]; then
    STDIN_COPY="$(mktemp)"; trap 'rm -f "$STDIN_COPY"' EXIT
    cat > "$STDIN_COPY"; caller="$STDIN_COPY"
  fi
  [[ -r "$caller" ]] || usage_error "cannot read $caller"

  local reported
  reported="$(findings "$caller")"
  [[ -n "$reported" ]] || return 0
  printf '%s\n' "$reported"
  return 1
}

main "$@"
