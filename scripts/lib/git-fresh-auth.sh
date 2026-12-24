#!/usr/bin/env bash
#
# git-fresh-auth.sh — sourced lib: point this process's git at a freshly minted
# App token without writing .git/config (#1026).
#
# The App token minted at job start lives one hour, and actions/checkout
# persisted it into .git/config as `http.<server>/.extraheader`. A post-agent
# step that runs past that hour needs a fresh token for `git push` and
# `git ls-remote`. Swapping GH_TOKEN does not reach git: git sends the persisted
# header. Rewriting .git/config is unsafe: the sandboxed agent can leave a
# `.git/config.lock` placeholder (#835), and the agent can read the file.
#
# So the override is per process, through GIT_CONFIG_COUNT / GIT_CONFIG_KEY_n /
# GIT_CONFIG_VALUE_n (git >= 2.31). `http.extraheader` is a multi-valued key;
# `git help config` documents that an empty value resets the list, so the
# first pair drops the persisted header and the second adds the fresh one.
# Exactly one Authorization header is sent. The third pair sets core.hooksPath
# to /dev/null, which only stops the repo's hook scripts. It is NOT a sandbox:
# git still runs every program the repo's own config or attributes name
# (core.sshCommand, an ext:: or insteadOf URL, credential helpers, filters,
# core.fsmonitor ...), and those inherit the token from the environment. So the
# post-agent scripts never give the token to git inside the agent's checkout;
# they push from a repo the pipeline configured itself (lib/post-agent-git.sh).
#
# Function:
#   git_fresh_auth_export <token>
#     Empty token -> returns 0 and exports nothing (callers fall back to the
#     persisted header). Otherwise appends three pairs after any existing
#     GIT_CONFIG_* pairs and exports GIT_CONFIG_COUNT=n+3.
#     Env read: GITHUB_SERVER_URL (default https://github.com), GIT_CONFIG_COUNT.
#     Stdout: one `::add-mask::<base64 header value>` line, never the token.
#     Must not be called inside $(...): the exports would die with the subshell.
#     lib/post-agent-git.sh calls it in a subshell and copies the three pairs
#     onto one `env -i` command line, so only that git process gets them.
#
# Exit codes: 0 always.

git_fresh_auth_export() {
  local token="${1:-}"
  [[ -n "$token" ]] || return 0
  set +x
  local n="${GIT_CONFIG_COUNT:-0}"
  local key="http.${GITHUB_SERVER_URL:-https://github.com}/.extraheader"
  local encoded
  encoded="$(printf 'x-access-token:%s' "$token" | base64 -w0)"
  printf '::add-mask::%s\n' "$encoded"
  export "GIT_CONFIG_KEY_${n}=${key}"
  export "GIT_CONFIG_VALUE_${n}="
  export "GIT_CONFIG_KEY_$((n + 1))=${key}"
  export "GIT_CONFIG_VALUE_$((n + 1))=AUTHORIZATION: basic ${encoded}"
  export "GIT_CONFIG_KEY_$((n + 2))=core.hooksPath"
  export "GIT_CONFIG_VALUE_$((n + 2))=/dev/null"
  export GIT_CONFIG_COUNT="$((n + 3))"
}
