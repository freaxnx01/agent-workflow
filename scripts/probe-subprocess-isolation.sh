#!/usr/bin/env bash
#
# probe-subprocess-isolation.sh — decides CLAUDE_CODE_SUBPROCESS_ENV_SCRUB for
# the Claude steps of its job (#835).
#
# With the scrub on, the Claude CLI runs every agent subprocess inside
# bubblewrap, in its own user + PID namespace, so the subprocess can neither see
# the Claude token in its env nor read it from the parent's /proc/<pid>/environ.
# There is no env-only fallback: CLI 2.1.270 aborts at startup when `bwrap` does
# not resolve on PATH ("bubblewrap is required for subprocess env scrubbing…").
# A bwrap that resolves but cannot create the namespaces (unprivileged user
# namespaces blocked, e.g. Ubuntu 24.04's AppArmor limit) passes that startup
# check and then fails every Bash call the agent makes.
#
# And with bwrap but no socat the CLI starts, then refuses every Bash call:
# "Sandbox is required but failed to initialize: Sandbox dependencies not
# available: socat not installed" (verified against 2.1.270 with a stub API).
#
# So the scrub is turned on only when the sandbox is *usable*: `socat` and
# `bwrap` resolve AND a sandbox with the CLI's own namespace flags
# (--unshare-user --unshare-pid --cap-drop ALL --proc /proc) runs `true`.
# Otherwise the scrub is off, as before #835, and a ::warning:: says the token is
# exposed to agent subprocesses on this runner and how to fix it.
#
# Writes CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1|0 to $GITHUB_ENV and scrub=1|0 to
# $GITHUB_OUTPUT. "0" is written first, so a probe that dies midway (killed by
# the step timeout, an unexpected error) still leaves the safe value.
#
# Environment:
#   CLAUDE_CODE_SUBPROCESS_ENV_SCRUB  "0" → opted out, decide 0.
#   RUNNER_ENVIRONMENT                set by Actions: github-hosted | self-hosted
#   GITHUB_ENV, GITHUB_OUTPUT         set by Actions; skipped when unset.
#
# Exit codes: 0 for every decision. Non-zero only when writing $GITHUB_ENV or
# $GITHUB_OUTPUT fails; that is safe, because the step has continue-on-error and
# the Claude steps fall back to '0' when the scrub output is missing.
set -euo pipefail
IFS=$'\n\t'

notice() { printf '::notice::%s\n' "$1"; }
warn()   { printf '::warning::%s\n' "$1"; }

# decide <0|1> — later lines in $GITHUB_ENV / $GITHUB_OUTPUT win.
decide() {
  if [[ -n "${GITHUB_ENV:-}" ]]; then
    printf 'CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=%s\n' "$1" >> "$GITHUB_ENV"
  fi
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'scrub=%s\n' "$1" >> "$GITHUB_OUTPUT"
  fi
}

# probe_bwrap — runs `true` with the namespace flags the CLI uses; prints
# bwrap's error output on failure.
probe_bwrap() {
  local err
  if err="$(bwrap --ro-bind / / --dev /dev --unshare-user --unshare-pid \
              --cap-drop ALL --proc /proc -- true 2>&1)"; then
    return 0
  fi
  printf 'bwrap probe failed: %s\n' "${err:-<no output>}"
  return 1
}

fix_hint() {
  if [[ "${RUNNER_ENVIRONMENT:-}" == "github-hosted" ]]; then
    printf 'The "Set up subprocess isolation" step above did not leave a working bubblewrap; see its log.'
  else
    printf 'Fix on the runner: install bubblewrap and socat, and allow unprivileged user namespaces (Ubuntu 24.04: kernel.apparmor_restrict_unprivileged_userns=0 or an AppArmor profile for bwrap). See docs/RUNNER-REQUIREMENTS.md.'
  fi
}

scrub_off() {
  warn "subprocess env scrub OFF: $1. The Claude token is exposed to the agent's subprocesses (Bash, hooks) on this runner, as before #835. $(fix_hint)"
}

main() {
  decide 0
  if [[ "${CLAUDE_CODE_SUBPROCESS_ENV_SCRUB:-}" == "0" ]]; then
    notice "subprocess env scrub opted out (CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=0)"
    return 0
  fi
  if [[ "$(uname -s)" != "Linux" ]]; then
    scrub_off "not a Linux runner, so no bubblewrap"
    return 0
  fi
  if ! command -v bwrap >/dev/null; then
    scrub_off "bubblewrap (bwrap) is not installed"
    return 0
  fi
  if ! command -v socat >/dev/null; then
    scrub_off "socat is not installed (the CLI's sandbox needs it next to bubblewrap)"
    return 0
  fi
  if ! probe_bwrap; then
    scrub_off "bubblewrap is installed but cannot create a sandbox (user namespaces restricted?)"
    return 0
  fi
  decide 1
  notice "bubblewrap works and socat is installed: subprocess env scrub ON"
}

main "$@"
