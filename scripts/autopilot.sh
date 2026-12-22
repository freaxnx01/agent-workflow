#!/usr/bin/env bash
#
# autopilot.sh — the unattended enrich lane (#373).
#
# Selects needs-enrichment issues in allowlisted repos, quick-enriches each in
# its own nested headless Claude session, and dispatches the ones that came out
# clean with ai-implement + ai-review-ai-merge. Anything it cannot decide gets
# needs-human and a human.
#
# An enrich= repo (#737) is enriched the same way but never dispatched: no
# merge gates are checked and no dispatch labels are written — a human merges
# its PRs, and dispatching stays with `bridge dispatch`.
#
# A systemd timer runs a process, not a slash command, which is why the driver
# is a shell script and /autopilot is only a thin wrapper over its --dry-run.
#
# This script owns every write. Config parsing, eligibility and candidate
# selection are query-only libs so they stay fixture-testable with no network.
#
# Usage:
#   autopilot.sh                     # a real run
#   autopilot.sh --dry-run           # print what a real run would do
#   autopilot.sh --config path.conf  # an explicit config file
#   autopilot.sh --max 1             # override max_per_run
#
# Env:
#   AUTOPILOT_CONFIG        config path. Default ~/.config/agent-workflow/autopilot.conf
#   AUTOPILOT_CACHE_DIR     clone cache + run lock. Default ~/.cache/agent-workflow/autopilot
#   AUTOPILOT_DISABLE_FLAG  kill switch. Default ~/.config/agent-workflow/autopilot.disabled
#   AUTOPILOT_LOG_DIR       nested session logs. Default $AUTOPILOT_CACHE_DIR/logs
#   ENRICH_CMD              per-issue enrich command. Default by enrich_runtime:
#                           scripts/lib/agent-cmd-enrich.sh (cli) or
#                           agent-cmd-enrich-sdk.sh (sdk, #758)
#                           ENRICH_CMD runs with ENRICH_ACCEPT_LOW=1 for repos
#                           listed as accept_low= in the config, 0 otherwise (#550)
#   MODEL                   passed through to the nested session
#   AUTOPILOT_ANTHROPIC_API_KEY  the API key for enrich_runtime=sdk (autopilot.env)
#   AUTOPILOT_SDK_RUNNER_DIR     the SDK runner dir. Default scripts/sdk-runner
#   GH_TOKEN                required. The direnv-exported PAT — run the driver
#                           under `direnv exec <dir with the .envrc>`; it is
#                           never read from a file or a stored gh login (#509)
#
# Exit codes:
#   0  ran (including "disabled" and "already running" — neither is an error)
#   1  a closed stdout after at least one write — a truncated run that
#      already mutated something. Two routes land here: the process gets
#      SIGPIPE (the PIPE trap), or a `printf` log write hits EPIPE directly
#      and returns non-zero without the process ever taking the signal (a
#      clean, no-write closed stdout still exits 0 either way)
#   2  usage error
#   3  missing dependency (enrich_runtime=cli also claude; sdk also node or the runner's node_modules)
#   4  config invalid or unreadable, enrich_runtime=sdk without AUTOPILOT_ANTHROPIC_API_KEY,
#      or an invalid host.conf billing value (#824)
#   5  GH_TOKEN is not set (or empty) — launched without direnv, the .envrc is
#      not allowed, or Passbolt was unreachable (#509)
set -euo pipefail
IFS=$'\n\t'

# A caller piping our stdout through something like `head -1` closes the pipe
# early on purpose — that's not an error, so exit clean instead of dying by
# signal (128+13) when a later log write hits the closed pipe. But that is
# only honest while nothing has been mutated yet: once a run has written to an
# issue, a signal-killed process is a truncated-but-mutating run, not a clean
# no-op, and reporting it as exit 0 would hide a partial run behind a success
# code. AUTOPILOT_WROTE is set immediately before the FIRST mutating `gh` call
# in a run (before the call, not after — if the process dies mid-call the
# write may still have landed), so the trap can tell the two cases apart.
AUTOPILOT_WROTE=0

handle_sigpipe() {
  if (( AUTOPILOT_WROTE )); then
    exit 1
  fi
  exit 0
}
trap handle_sigpipe PIPE

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# shellcheck source=scripts/lib/autopilot-config.sh disable=SC1091
source "$ROOT/scripts/lib/autopilot-config.sh"
# shellcheck source=scripts/lib/autopilot-eligible.sh disable=SC1091
source "$ROOT/scripts/lib/autopilot-eligible.sh"
# shellcheck source=scripts/lib/autopilot-candidates.sh disable=SC1091
source "$ROOT/scripts/lib/autopilot-candidates.sh"
# shellcheck source=scripts/lib/autopilot-clone.sh disable=SC1091
source "$ROOT/scripts/lib/autopilot-clone.sh"
# shellcheck source=scripts/lib/gh-retry.sh disable=SC1091
source "$ROOT/scripts/lib/gh-retry.sh"
# shellcheck source=scripts/lib/host-billing.sh disable=SC1091
source "$ROOT/scripts/lib/host-billing.sh"

DRY_RUN=0
CONFIG_FILE=''
MAX_OVERRIDE=''

CACHE_DIR="${AUTOPILOT_CACHE_DIR:-$HOME/.cache/agent-workflow/autopilot}"
DISABLE_FLAG="${AUTOPILOT_DISABLE_FLAG:-$HOME/.config/agent-workflow/autopilot.disabled}"
ENRICH_CMD="${ENRICH_CMD:-}"
SDK_RUNNER_DIR="${AUTOPILOT_SDK_RUNNER_DIR:-$ROOT/scripts/sdk-runner}"
SDK_ENRICH_CMD="$ROOT/scripts/lib/agent-cmd-enrich-sdk.sh"
CLI_ENRICH_CMD="$ROOT/scripts/lib/agent-cmd-enrich.sh"
AUTOPILOT_STOP=0
AUTOPILOT_STOP_REASON=''

die() { printf 'error: %s\n' "$1" >&2; exit "${2:-2}"; }

usage() { sed -n '3,55p' "$0" | sed 's/^# \{0,1\}//'; }

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run)   DRY_RUN=1; shift ;;
      --config)    [[ $# -ge 2 ]] || die "--config needs a value"; CONFIG_FILE="$2"; shift 2 ;;
      --max)       [[ $# -ge 2 ]] || die "--max needs a value"; MAX_OVERRIDE="$2"; shift 2 ;;
      -h|--help)   usage; exit 0 ;;
      *)           die "unknown option: $1" ;;
    esac
  done
  if [[ -n "$MAX_OVERRIDE" ]] && ! [[ "$MAX_OVERRIDE" =~ ^[1-9][0-9]*$ ]]; then
    die "--max must be a positive integer (got: $MAX_OVERRIDE)"
  fi
}

require_tools() {
  local tool
  for tool in gh jq git flock timeout; do
    command -v "$tool" >/dev/null 2>&1 || die "missing dependency: $tool" 3
  done
}

# GitHub auth for the lane is the direnv-exported PAT and nothing else (#509).
# Checks the variable only: a stored `gh` login must not stand in for it, which
# is the silent fallback that once hid an expired PAT for days. Presence only —
# the first gh call finds out whether the token is valid.
require_gh_token() {
  [[ -n "${GH_TOKEN:-}" ]] && return 0
  die 'GH_TOKEN is not set — start the driver under direnv: direnv exec <dir with the .envrc> scripts/autopilot.sh (see docs/AUTOPILOT.md, "Credentials")' 5
}

# The per-issue enrich command (#758): an explicit ENRICH_CMD wins, else the
# config's enrich_runtime picks the CLI or the Agent SDK wrapper.
resolve_enrich_cmd() {
  [[ -n "$ENRICH_CMD" ]] && return 0
  if [[ "${AUTOPILOT_ENRICH_RUNTIME:-cli}" == sdk ]]; then
    ENRICH_CMD="$SDK_ENRICH_CMD"
  else
    ENRICH_CMD="$CLI_ENRICH_CMD"
  fi
}

# A refusal that is not the issue's fault (billing, usage limit, a host that
# cannot run the enrich command): log it, do
# not escalate, and stop the run — every further issue would hit the same
# wall. /enrich takes the enrichment-ongoing lock at Step 2.5, before this
# process ever sees a result — a refusal arriving after that leaves the lock on
# the issue with no escalation to release it. Name that in the log line itself
# so it is visible without reading the spec.
stop_run_on_refusal() {
  local repo="$1" n="$2" reason="$3" lock_state=0
  issue_label_state "$repo" "$n" enrichment-ongoing || lock_state=$?
  case "$lock_state" in
    0) log_issue "$repo" "$n" "skipped ($reason; not escalated; enrichment-ongoing still set)" ;;
    1) log_issue "$repo" "$n" "skipped ($reason; not escalated)" ;;
    # 2 = could not read the labels: never report it as "no lock" (see
    # issue_label_state's contract) — a wedged issue must stay visible.
    *) log_issue "$repo" "$n" "skipped ($reason; not escalated; enrichment-ongoing state unknown)" ;;
  esac
  AUTOPILOT_STOP=1
  AUTOPILOT_STOP_REASON="$reason"
}

# The skip/stop reason for an enrich exit of 126 or 127 (#825).
host_setup_reason() {
  local what='command not found'
  [[ "$1" == 126 ]] && what='command not executable'
  printf 'host setup error — enrich exited %s, %s' "$1" "$what"
}

# With the SDK wrapper, a missing key or runner would fail every issue and
# escalate each one to needs-human. Refuse the run before any write instead.
require_sdk_runtime() {
  [[ "$ENRICH_CMD" == "$SDK_ENRICH_CMD" ]] || return 0
  [[ -n "${AUTOPILOT_ANTHROPIC_API_KEY:-}" ]] \
    || die 'enrich_runtime=sdk needs AUTOPILOT_ANTHROPIC_API_KEY in autopilot.env (see docs/AUTOPILOT.md)' 4
  command -v node >/dev/null 2>&1 || die 'missing dependency: node (enrich_runtime=sdk)' 3
  [[ -d "$SDK_RUNNER_DIR/node_modules/@anthropic-ai/claude-agent-sdk" ]] \
    || die "missing dependency: run 'npm ci' in $SDK_RUNNER_DIR (enrich_runtime=sdk)" 3
}

# With the CLI wrapper, a `claude` the unit's PATH cannot see fails every
# issue with exit 127 (#825). Refuse the run before any write instead.
require_cli_runtime() {
  [[ "$ENRICH_CMD" == "$CLI_ENRICH_CMD" ]] || return 0
  command -v claude >/dev/null 2>&1 \
    || die 'missing dependency: claude (enrich_runtime=cli) — a systemd --user unit needs ~/.local/bin on PATH (see docs/AUTOPILOT.md, "Setup")' 3
}

# The host's billing label and its opposite (#824), resolved once at startup
# so an invalid host.conf refuses the run before any write — a silent
# fallback would bill every dispatch of this run to the wrong subscription.
# Both stay empty on a host without a billing setting.
BILLING_LABEL=''
BILLING_OTHER_LABEL=''
resolve_billing_labels() {
  BILLING_LABEL="$(host_billing_label)" || die 'invalid host.conf billing setting (see the error above)' 4
  BILLING_OTHER_LABEL="$(host_billing_other_label)" || die 'invalid host.conf billing setting (see the error above)' 4
}

now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# The `printf` builtin can fail on a closed stdout (EPIPE) without the
# process ever taking a SIGPIPE signal — bash still delivers the signal, but
# the write() call underneath printf can return the error synchronously
# first, and printf reports "write error: Broken pipe" and returns non-zero.
# That would otherwise hit `set -e` and die with an unhandled status instead
# of the documented 0/1 contract, so every log write routes a failed printf
# into the same handler the PIPE trap uses.
log() { printf '%s %s\n' "$(now)" "$1" || handle_sigpipe; }
log_repo() { printf '%s %s %s\n' "$(now)" "$1" "$2" || handle_sigpipe; }
log_issue() { printf '%s %s#%s %s\n' "$(now)" "$1" "$2" "$3" || handle_sigpipe; }

# Ensures the labels dispatch and escalation depend on — ai-implement,
# ai-review-ai-merge, needs-human, and the rest of ensure-issue-labels.sh's
# registry — exist on $1 before this repo's first dispatch this run. That
# script's own create() already treats "label exists" as success (a
# per-label `gh label create` failure is swallowed by design, so a
# consumer's customized color survives unchanged), so calling it once per
# eligible repo with candidates is safe and cheap next to the nested session
# it gates.
#
# Because per-label failures are swallowed inside ensure-issue-labels.sh,
# this can only ever fail for something that breaks the whole call — REPO
# unset, the script missing or unreadable, the shell dying unexpectedly.
# That is exactly what must stop THIS repo cold: proceeding to enrich an
# issue we then cannot label is the live #380 failure — a paid nested
# session spent on an issue that comes back enriched with zero labels and no
# human flagged.
ensure_repo_labels() {
  local repo="$1"
  REPO="$repo" bash "$ROOT/scripts/ensure-issue-labels.sh" >/dev/null 2>&1
}

# Holds the lock for the life of the process via fd 9. In the driver rather
# than the unit on purpose: this protects a manual shell run as well as a timer
# run, and systemd knows nothing about the former.
acquire_run_lock() {
  mkdir -p "$CACHE_DIR"
  exec 9>"$CACHE_DIR/run.lock"
  flock -n 9
}

# Three-way read of whether the issue currently carries $3: 0 = present,
# 1 = absent, 2 = could not determine (gh failed, or the JSON was unreadable).
# The enrich session labels the issue itself, so the issue — not this script's
# memory, and not the session's exit code — is the source of truth. That also
# means a driver killed mid-run leaves the state where the next run can read
# it. Callers MUST treat 2 as "do not dispatch" — a transient `gh` blip here
# must never be read as "label absent", or an issue the enrich session flagged
# needs-human could fall through into unattended auto-merge.
issue_label_state() {
  local repo="$1" n="$2" want="$3" out has
  out="$(gh issue view "$n" --repo "$repo" --json labels 2>/dev/null)" || return 2
  has="$(printf '%s' "$out" | jq -r --arg want "$want" '[.labels[].name] | index($want) != null' 2>/dev/null)" || return 2
  case "$has" in
    true)  return 0 ;;
    false) return 1 ;;
    *)     return 2 ;;
  esac
}

# Hands issue $2 in repo $1 to a human: needs-human added and the
# enrichment-ongoing lock released in ONE call, so a failure cannot release
# the lock while leaving the issue unlabelled (#365). Retried via gh-retry.sh
# because a transient blip on this exact call is the one failure mode that
# defeats the whole anti-poison-issue design: needs-human never lands,
# enrichment-ongoing stays set, and autopilot-candidates.sh excludes issues
# carrying enrichment-ongoing — so the issue silently drops out of the lane
# for good. $3 is the log reason; on success it is logged alone, which
# docs/AUTOPILOT.md documents as "escalated".
escalate_issue() {
  local repo="$1" n="$2" reason="$3" rc=0
  AUTOPILOT_WROTE=1
  with_backoff gh issue edit "$n" --repo "$repo" \
    --add-label needs-human --remove-label enrichment-ongoing >/dev/null 2>&1 || rc=$?
  if (( rc != 0 )); then
    log_issue "$repo" "$n" \
      "$reason; ESCALATION FAILED: needs-human not applied, enrichment-ongoing may still be set"
    return 0
  fi
  log_issue "$repo" "$n" "$reason"
}

# Prints the eligibility verdict for $1 and returns repo_eligible's status.
# An enrich-only repo skips repo_eligible outright: its gates (agent.yml's
# ai-review-ai-merge, the test gate) only protect an unattended merge, which
# never happens there. Branching before the expansion also matters: an
# enrich= repo has no AUTOPILOT_GATES entry, and expanding it under `set -u`
# aborts the run.
check_repo_eligible() {
  local repo="$1"
  if [[ -n "${AUTOPILOT_ENRICH_ONLY[$repo]:-}" ]]; then
    printf 'eligible (enrich-only: merge gates not checked)\n'
    return 0
  fi
  repo_eligible "$repo" "${AUTOPILOT_GATES[$repo]}"
}

process_issue() {
  local repo="$1" n="$2" dir rc accept_low=0 mode='headless' enrich_only=''
  dir="$(autopilot_clone_dir "$repo")"
  # The operator's per-repo [low] policy (#550), from the host config only.
  if [[ -n "${AUTOPILOT_ACCEPT_LOW[$repo]:-}" ]]; then
    accept_low=1
    mode='headless --accept-low'
  fi
  # An enrich= repo (#737): enriched, never dispatched.
  if [[ -n "${AUTOPILOT_ENRICH_ONLY[$repo]:-}" ]]; then
    enrich_only=' (enrich-only)'
  fi
  # Derived from the resolved command, not the config key: an explicit
  # ENRICH_CMD override (tests, operator overrides) wins over
  # enrich_runtime=sdk. Only the dry-run lines carry it; a real run's runtime
  # is in the wrapper's own log under $AUTOPILOT_LOG_DIR (#758).
  if [[ "$ENRICH_CMD" == "$SDK_ENRICH_CMD" ]]; then
    mode+=' via sdk'
  fi

  if (( DRY_RUN )); then
    if [[ -n "$enrich_only" ]]; then
      log_issue "$repo" "$n" "would: enrich $mode$enrich_only (clone $dir)"
    else
      log_issue "$repo" "$n" "would: enrich $mode, then dispatch (clone $dir)"
    fi
    return 0
  fi

  if ! sync_autopilot_clone "$repo"; then
    log_issue "$repo" "$n" "failed (clone sync)"
    return 0
  fi

  rc=0
  ( cd "$dir" && ENRICH_ACCEPT_LOW="$accept_low" timeout "$AUTOPILOT_ENRICH_TIMEOUT" "$ENRICH_CMD" "$n" ) || rc=$?

  # 75: the API refused for billing — org spend limit or credit (#758). Not
  # the issue's fault, so no needs-human; every further issue would hit the
  # same wall, so the run stops. Only the resolved SDK wrapper can produce
  # this status — from the CLI path 75 is an undocumented `claude --print`
  # exit, not a billing signal, so it falls through to the generic crash
  # escalation below instead.
  if (( rc == 75 )) && [[ "$ENRICH_CMD" == "$SDK_ENRICH_CMD" ]]; then
    stop_run_on_refusal "$repo" "$n" "API unavailable — spend limit or credit"
    return 0
  fi
  # 76: the CLI wrapper saw the subscription usage limit (the 5-hour window).
  # Same reasoning as 75 above, and likewise only from the resolved wrapper.
  if (( rc == 76 )) && [[ "$ENRICH_CMD" == "$CLI_ENRICH_CMD" ]]; then
    stop_run_on_refusal "$repo" "$n" "usage limit — subscription window spent"
    return 0
  fi
  # 126/127: the host could not run the enrich command at all — `claude` not
  # on the unit's PATH, or not executable (#825). Shell and `timeout`
  # conventions, so they mean this from any ENRICH_CMD. Escalating would
  # mark every issue of every run needs-human for a host problem.
  if (( rc == 126 || rc == 127 )); then
    stop_run_on_refusal "$repo" "$n" "$(host_setup_reason "$rc")"
    return 0
  fi

  if (( rc != 0 )); then
    # A crash escalates to a human, not just to the log. Without this, an issue
    # that reliably kills the enrich session re-spawns a paid nested session on
    # every run, forever.
    local reason
    if (( rc == 124 )); then
      reason="failed (enrich timed out after ${AUTOPILOT_ENRICH_TIMEOUT}s)"
    else
      reason="failed (enrich exited $rc)"
    fi
    escalate_issue "$repo" "$n" "$reason"
    return 0
  fi

  # Re-read every gating label after the nested session returns. rc == 0 from
  # `claude --print` only means the model produced text — it is NOT evidence
  # the issue was enriched (a prose-only reply, a denied tool call, or a
  # graceful no-op all exit 0 too). So dispatch requires POSITIVE evidence:
  # needs-enrichment must be gone (that removal happens only on a genuine
  # `/enrich` success — see commands/enrich.md), needs-human must be absent
  # (the session may have escalated instead of enriching), and parked must
  # be absent (a human may have parked the issue during the up-to-30-minute
  # nested session). Every arm below is explicit — state 1 (absent) is the
  # ONLY state that proceeds, and every other state, including one the case
  # statement doesn't expect, refuses via the catch-all. The most
  # safety-critical branch in this script must be default-closed.

  local human_state=0
  issue_label_state "$repo" "$n" needs-human || human_state=$?
  case "$human_state" in
    1) : ;; # absent — proceed
    0) log_issue "$repo" "$n" "needs-human"; return 0 ;;
    *) log_issue "$repo" "$n" "skipped (could not read labels — not dispatching)"; return 0 ;;
  esac

  local enrich_state=0
  issue_label_state "$repo" "$n" needs-enrichment || enrich_state=$?
  case "$enrich_state" in
    1) : ;; # absent — /enrich completed and cleared it, proceed
    0) # The session returned without enriching OR escalating. Escalate —
       # unless enrichment-ongoing is still set: a session that stood down
       # because ANOTHER session holds the lock (/enrich Step 1.5, or a lost
       # race at 2.5) leaves exactly this state, and the driver cannot tell
       # that lock from its own session's leftover. Releasing it would unlock
       # an issue someone is actively enriching (#458, PR #471 review).
       local lock_state=0
       issue_label_state "$repo" "$n" enrichment-ongoing || lock_state=$?
       case "$lock_state" in
         1) escalate_issue "$repo" "$n" "failed (enrich did not complete)" ;;
         0) log_issue "$repo" "$n" \
              "skipped (enrichment-ongoing still set — may be another session's lock)" ;;
         *) log_issue "$repo" "$n" "skipped (could not read labels — not dispatching)" ;;
       esac
       return 0 ;;
    *) log_issue "$repo" "$n" "skipped (could not read labels — not dispatching)"; return 0 ;;
  esac

  local parked_state=0
  issue_label_state "$repo" "$n" 'parked' || parked_state=$?
  case "$parked_state" in
    1) : ;; # absent — proceed
    0) log_issue "$repo" "$n" "skipped (parked during enrich — not dispatching)"; return 0 ;;
    *) log_issue "$repo" "$n" "skipped (could not read labels — not dispatching)"; return 0 ;;
  esac

  # Past every re-read, so an enrich-only issue gets the same needs-human,
  # incomplete-enrich and parked handling as any other — only the dispatch
  # write below is withheld. `bridge dispatch` picks it up from here (#737).
  if [[ -n "$enrich_only" ]]; then
    log_issue "$repo" "$n" "enriched (enrich-only, not dispatched)"
    return 0
  fi

  # Both labels in ONE call. Two calls spawn two workflow runs that race and can
  # cancel each other's review job (#365). Retried via gh-retry.sh for the same
  # reason as the crash escalation above: a transient blip on this exact call
  # would otherwise leave the issue fully enriched (needs-enrichment already
  # gone) with no needs-human and no dispatch labels — invisible to both the
  # lane (autopilot_candidates requires needs-enrichment) and a human.
  #
  # The host's billing label rides on the same call (#824), and the opposite one
  # is removed there too: an issue re-dispatched from the other host must not
  # end up with both. `--remove-label` of a label the issue does not carry is
  # accepted by gh (documented as "Remove labels by name" in `gh issue edit
  # --help`; gh resolves the name against the REPO's labels and errors only on
  # a name the repo lacks, removing an unattached label is a no-op). Not
  # verified against the live API here; it holds because ensure_repo_labels ran
  # ensure-issue-labels.sh before this, which creates both billing labels.
  local dispatch_labels='ai-implement,ai-review-ai-merge' billing_args=()
  if [[ -n "$BILLING_LABEL" ]]; then
    dispatch_labels+=",$BILLING_LABEL"
    billing_args=(--remove-label "$BILLING_OTHER_LABEL")
  fi
  AUTOPILOT_WROTE=1

  # Source marker for /ai-stats (#843): the label event's actor is the same PAT
  # a person would use, so the dispatcher has to say so itself. Posted BEFORE
  # the label, which is how the collector pairs it with this dispatch.
  # Best-effort — a missing statistic is cheaper than a stalled lane, so a
  # failure is logged and the dispatch goes ahead. The escalation semantics
  # belong to the dispatch-label call below, not to this one.
  local marker_body
  marker_body=$'🚀 Dispatched to `ai-implement` by autopilot.\n\n<!-- dispatched-by: autopilot -->'
  if ! with_backoff gh issue comment "$n" --repo "$repo" --body "$marker_body" >/dev/null 2>&1; then
    log_issue "$repo" "$n" \
      "marker comment failed (dispatching anyway; /ai-stats will read source: unknown)"
  fi

  if ! with_backoff gh issue edit "$n" --repo "$repo" \
        --add-label "$dispatch_labels" "${billing_args[@]}" >/dev/null 2>&1; then
    local dispatch_escalate_rc=0
    with_backoff gh issue edit "$n" --repo "$repo" \
      --add-label needs-human >/dev/null 2>&1 || dispatch_escalate_rc=$?
    if (( dispatch_escalate_rc != 0 )); then
      log_issue "$repo" "$n" \
        "failed (dispatch labels not applied); ESCALATION FAILED: needs-human not applied"
    else
      log_issue "$repo" "$n" \
        "failed (dispatch labels not applied); escalated to needs-human"
    fi
    return 0
  fi

  log_issue "$repo" "$n" "enriched"
}

main() {
  parse_args "$@"
  require_tools

  if ! acquire_run_lock; then
    log "already running — exiting"
    exit 0
  fi

  if [[ -e "$DISABLE_FLAG" ]]; then
    log "disabled: $DISABLE_FLAG present"
    exit 0
  fi

  require_gh_token

  if [[ -n "$CONFIG_FILE" ]]; then
    load_autopilot_config "$CONFIG_FILE" || exit 4
  else
    load_autopilot_config || exit 4
  fi
  [[ -n "$MAX_OVERRIDE" ]] && AUTOPILOT_MAX_PER_RUN="$MAX_OVERRIDE"

  resolve_enrich_cmd
  (( DRY_RUN )) || require_sdk_runtime
  (( DRY_RUN )) || require_cli_runtime
  resolve_billing_labels
  (( DRY_RUN )) && log "billing label: ${BILLING_LABEL:-none}"

  export AUTOPILOT_LOG_DIR="${AUTOPILOT_LOG_DIR:-$CACHE_DIR/logs}"

  local remaining="$AUTOPILOT_MAX_PER_RUN"
  local repo reason issues n

  for repo in "${AUTOPILOT_REPOS[@]}"; do
    (( remaining > 0 )) || break

    reason=''
    if ! reason="$(check_repo_eligible "$repo")"; then
      log_repo "$repo" "skipped ($reason)"
      continue
    fi

    local candidates_out candidates_rc=0
    candidates_out="$(autopilot_candidates "$repo" "$remaining")" || candidates_rc=$?
    if (( candidates_rc != 0 )); then
      log_repo "$repo" "skipped (candidate query failed)"
      continue
    fi

    issues=()
    if [[ -n "$candidates_out" ]]; then
      mapfile -t issues <<< "$candidates_out"
    fi
    if (( ${#issues[@]} == 0 )); then
      log_repo "$repo" "no candidates"
      continue
    fi

    # Bootstrap the pipeline's own labels before the first dispatch write of
    # this repo this run (#380) — never in --dry-run, which must make no
    # `gh label create` call at all, only say what it would ensure.
    if (( DRY_RUN )); then
      log_repo "$repo" "dry-run: would ensure pipeline labels exist, no gh calls made"
    elif ! ensure_repo_labels "$repo"; then
      log_repo "$repo" "skipped (label ensure failed)"
      continue
    fi

    for n in "${issues[@]}"; do
      [[ -n "$n" ]] || continue
      process_issue "$repo" "$n"
      # Decremented once per attempt regardless of outcome, including one that
      # never reached a nested session (a clone-sync failure). It's not "every
      # attempt costs a session" — it's that a broken repo or a poison issue
      # must not be retried indefinitely within one run; capping attempts is
      # what keeps that deterministic, whether or not a session ever spawned.
      remaining=$((remaining - 1))
      if (( AUTOPILOT_STOP )); then
        log "stopping: $AUTOPILOT_STOP_REASON"
        break 2
      fi
    done
  done
}

# Guarded so tests/run-autopilot-driver-tests.sh can `source` this file to
# call process_issue directly (Fix 5's catch-all coverage needs a stubbed
# issue_label_state, which only works against the sourced function) without
# a real run firing.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
