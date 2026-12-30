#!/usr/bin/env bash
#
# usage-pressure.sh — turn a weekly Claude subscription usage reading into a
# pressure level for /route (#192).
#
# Thresholds, from the operator decision of 2026-12-22 (D2/D3 apply to /route
# output only — see issue #192):
#   high     used >= USAGE_HIGH_PCT and hours-to-reset > USAGE_HIGH_MIN_HOURS,
#            or used >= USAGE_CRITICAL_PCT with a valid or empty reset
#   ok       everything else with a valid percent
#   unknown  missing or malformed input, or a percent in [USAGE_HIGH_PCT,
#            USAGE_CRITICAL_PCT) with no reset time to judge it by
#
# Functions:
#   usage_pressure_for <used-percent> <hours-to-reset>   -> ok|high|unknown. Query.

USAGE_HIGH_PCT=80
USAGE_HIGH_MIN_HOURS=48
USAGE_CRITICAL_PCT=95

usage_pressure_for() {
  local pct="${1:-}" hours="${2:-}"

  [[ "$pct" =~ ^[0-9]{1,3}(\.[0-9]+)?%?$ ]] || { printf 'unknown\n'; return 0; }
  [[ -z "$hours" || "$hours" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { printf 'unknown\n'; return 0; }

  local pct_int hours_int
  pct_int="${pct%\%}"
  pct_int="${pct_int%%.*}"
  pct_int=$((10#$pct_int))
  (( pct_int <= 100 )) || { printf 'unknown\n'; return 0; }

  if (( pct_int >= USAGE_CRITICAL_PCT )); then
    printf 'high\n'
    return 0
  fi

  if (( pct_int < USAGE_HIGH_PCT )); then
    printf 'ok\n'
    return 0
  fi

  # pct_int is in [USAGE_HIGH_PCT, USAGE_CRITICAL_PCT) — the reset distance decides.
  if [[ -z "$hours" ]]; then
    printf 'unknown\n'
    return 0
  fi

  hours_int="${hours%%.*}"
  hours_int=$((10#$hours_int))
  if (( hours_int > USAGE_HIGH_MIN_HOURS )); then
    printf 'high\n'
  else
    printf 'ok\n'
  fi
}
