#!/usr/bin/env bash
#
# setup-subprocess-isolation.sh — best-effort PID-namespace isolation for the
# Claude steps (#835). CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1 strips Anthropic
# credentials from the agent's subprocess env; with bubblewrap available on Linux
# the CLI also isolates subprocesses in a PID namespace, so they cannot read the
# token from the parent's /proc/<pid>/environ. Mirrors the "Install subprocess
# isolation dependencies" step of anthropics/claude-code-action.
#
# GitHub-hosted: installs bubblewrap + socat and lifts Ubuntu's AppArmor limit on
# unprivileged user namespaces. Self-hosted: installs nothing and changes no
# kernel setting (a shared, long-lived host); only warns when bwrap is missing.
# Never fails: without isolation the scrub still works, best-effort.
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
    || warn "could not lift the AppArmor user-namespace limit: agent subprocesses may run without PID isolation"
}

setup_hosted() {
  if ! command -v sudo >/dev/null || ! command -v apt-get >/dev/null; then
    warn "no sudo/apt-get on this runner: agent subprocesses run without PID isolation (env scrub only)"
    return 0
  fi
  if ! install_isolation_deps; then
    warn "bubblewrap install failed: agent subprocesses run without PID isolation (env scrub only)"
    return 0
  fi
  allow_user_namespaces
}

check_self_hosted() {
  if command -v bwrap >/dev/null; then
    notice "bubblewrap found: agent subprocesses get PID isolation"
    return 0
  fi
  warn "bubblewrap is not installed on this self-hosted runner: agent subprocesses run without PID isolation (env scrub only). See docs/RUNNER-REQUIREMENTS.md."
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
    check_self_hosted
  fi
}

main "$@"
