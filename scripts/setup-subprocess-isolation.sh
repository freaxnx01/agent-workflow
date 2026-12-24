#!/usr/bin/env bash
#
# setup-subprocess-isolation.sh — installs bubblewrap for the Claude steps'
# subprocess env scrub (#835), where the runner lets the pipeline do so.
# Mirrors the "Install subprocess isolation dependencies" step of
# anthropics/claude-code-action.
#
# GitHub-hosted: installs bubblewrap + socat and lifts Ubuntu's AppArmor limit on
# unprivileged user namespaces. Self-hosted: installs nothing and changes no
# kernel setting (a shared, long-lived host).
#
# This step does not decide the scrub: scripts/probe-subprocess-isolation.sh,
# the next step, turns it on only if bubblewrap is usable, and warns otherwise.
# There is no env-only fallback: with the scrub on and no bwrap, the Claude CLI
# aborts at startup. So nothing here fails the job; a failed install shows up
# as the probe's warning.
#
# Environment:
#   CLAUDE_CODE_SUBPROCESS_ENV_SCRUB  "0" → opted out, do nothing.
#   RUNNER_ENVIRONMENT                set by Actions: github-hosted | self-hosted
#   USERNS_SYSCTL                     sysctl file to probe. Exists for tests.
#   RETRY_SLEEP                       seconds between apt-get tries (default 5)
#
# Exit codes: always 0.
set -euo pipefail
IFS=$'\n\t'

USERNS_SYSCTL="${USERNS_SYSCTL:-/proc/sys/kernel/apparmor_restrict_unprivileged_userns}"

notice() { printf '::notice::%s\n' "$1"; }
warn()   { printf '::warning::%s\n' "$1"; }

install_isolation_deps() {
  local attempt
  for attempt in 1 2 3; do
    if sudo apt-get update -qq && sudo apt-get install -y --no-install-recommends bubblewrap socat; then
      return 0
    fi
    printf 'apt-get attempt %s failed\n' "$attempt"
    if [[ "$attempt" -lt 3 ]]; then
      sleep "${RETRY_SLEEP:-5}"
    fi
  done
  return 1
}

allow_user_namespaces() {
  [[ -f "$USERNS_SYSCTL" ]] || return 0
  sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 \
    || warn "could not lift the AppArmor user-namespace limit: bubblewrap may be unusable"
}

setup_hosted() {
  if ! command -v sudo >/dev/null || ! command -v apt-get >/dev/null; then
    warn "no sudo/apt-get on this runner: bubblewrap not installed"
    return 0
  fi
  if ! install_isolation_deps; then
    warn "bubblewrap install failed"
    return 0
  fi
  allow_user_namespaces
}

main() {
  if [[ "${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB:-}" == "0" ]]; then
    notice "subprocess isolation opted out (CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=0)"
    return 0
  fi
  [[ "$(uname -s)" == "Linux" ]] || return 0
  if [[ "${RUNNER_ENVIRONMENT:-}" == "github-hosted" ]]; then
    setup_hosted
  else
    notice "self-hosted runner: nothing installed, the runner must provide bubblewrap (docs/RUNNER-REQUIREMENTS.md)"
  fi
}

main "$@"
