#!/usr/bin/env bash
#
# check-adr-sequence.sh — Fail when the ADR entries in a decisions file are not
# numbered 1, 2, 3, … with no gap, no duplicate and no reordering.
#
# docs/DECISIONS.md jumped from ADR-019 to ADR-021 for seven weeks. ADR-020 was
# not unused in the meantime: ADR-023 cited "what ADR-020 already requires of
# the gate" and ADR-024 cited "ADR-020 (#535) established that an implement run
# must not be judged by the job that ran the agent". A reader following either
# reference found nothing, and the file reviewed clean every time, because a
# missing number is invisible unless someone counts (#697).
#
# The hole opened the ordinary way: #535 reserved ADR-020 while ADR-021 shipped
# first, and the reserved entry then took until #763 to land. So the rule here
# is deliberately stricter than "no gaps" — the first entry is ADR-001 and each
# next entry is the previous plus one. That rejects a reservation at the moment
# it is skipped past, rather than once the citations have piled up, and it also
# catches the two neighbouring mistakes: a second `## ADR-020` block (the way an
# amendment gets written when it should have been a paragraph — see
# docs/superpowers/specs/2026-12-19-adr-020-592-amendment-design.md) and an
# entry appended out of order.
#
# A file with no ADR headings fails rather than passing vacuously: a wrong path
# or an emptied file must not be able to look green.
#
# Only `## ADR-NNN` at the start of a line counts. A `### ADR-…` sub-heading and
# an `ADR-020` reference in prose are not entries.
#
# Usage: scripts/check-adr-sequence.sh <decisions-file>
#
# Exit codes:
#   0  contiguous — prints `ok: ADR-001..ADR-NNN (N entries)` to stdout
#   1  the sequence is broken, or the file holds no ADR headings; each break is
#      printed to stderr as
#      `<file>:<line>: ADR-<got> follows ADR-<prev> (expected ADR-<want>)`,
#      except a wrong first entry, which has no predecessor to name and so
#      prints `<file>:<line>: first entry is ADR-<got> (expected ADR-001)`
#   2  usage error — no argument, or the file is not readable
set -euo pipefail
IFS=$'\n\t'

if [[ $# -ne 1 || ! -r "$1" ]]; then
  printf 'usage: %s <decisions-file>\n' "${0##*/}" >&2
  exit 2
fi

# `+0` converts in decimal, so `ADR-008` and `ADR-009` are 8 and 9 rather than
# the octal errors a bash `$((...))` would raise on the same digits.
awk '
  /^## ADR-[0-9]+/ {
    match($0, /ADR-[0-9]+/)
    got = substr($0, RSTART + 4, RLENGTH - 4) + 0

    if (count == 0) {
      if (got != 1) {
        printf "%s:%d: first entry is ADR-%03d (expected ADR-001)\n", \
          FILENAME, FNR, got > "/dev/stderr"
        broken = 1
      }
      first = got
    } else if (got != prev + 1) {
      printf "%s:%d: ADR-%03d follows ADR-%03d (expected ADR-%03d)\n", \
        FILENAME, FNR, got, prev, prev + 1 > "/dev/stderr"
      broken = 1
    }

    prev = got
    count++
  }

  END {
    if (count == 0) {
      printf "%s: no '"'"'## ADR-NNN'"'"' headings found\n", FILENAME > "/dev/stderr"
      exit 1
    }
    if (broken) exit 1
    printf "ok: ADR-%03d..ADR-%03d (%d entries)\n", first, prev, count
  }
' "$1"
