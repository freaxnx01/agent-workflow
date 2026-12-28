#!/usr/bin/env bash
#
# post-agent-git.sh — sourced lib: the post-agent steps' token-bearing git and
# gh calls, kept away from everything the agent could have configured (#1026).
#
# The agent can write the whole checkout: .git/config (core.sshCommand, an
# ext:: or insteadOf URL, include.path, credential helpers, http.proxy with
# sslVerify off), .gitattributes filters, core.fsmonitor, hooks. Any git
# command run in that checkout runs those programs, and they inherit the
# process environment. So the fresh App token never enters the environment of
# a git process that reads the checkout's config:
#
#   * the agent's commits are FETCHED from the checkout, with no token in the
#     environment, into a bare repo this lib creates (no template, no system or
#     global config, hooks off). Only the push FROM that bare repo carries the
#     token, to an explicit https://<server>/<owner>/<repo>.git URL built from
#     values the workflow sets, never from the checkout's `origin`;
#   * `ls-remote` runs with that same isolation, outside any repository;
#   * gh runs with its cwd and GIT_DIR in a sandbox whose bare repo the
#     pipeline configured (`gh pr create` runs `git remote -v`), and with an
#     empty GH_CONFIG_DIR (an agent-written gh config can set
#     http_unix_socket).
#
# Every git call here starts from an emptied environment plus a fixed
# allowlist, so neither the agent's $GITHUB_ENV (GIT_SSH_COMMAND,
# GIT_CONFIG_PARAMETERS, SSL_CERT_FILE, GIT_SSL_NO_VERIFY ...) nor the caller's
# GH_TOKEN reaches it. Proxies are kept: with TLS verified and no CA override a
# proxy sees only ciphertext. No secret is ever put on a command line
# (/proc/<pid>/cmdline is world-readable).
#
# What this defends: agent-written git config and attributes in the checkout,
# agent-written env files ($GITHUB_ENV, $GITHUB_PATH, BASH_ENV), a planted PATH,
# and rewritten pipeline scripts in the checkout (with the workflow's snapshot).
# What it does NOT defend:
#   * action or node code the agent modified on disk (_work/_actions, the
#     runner's node): the mint steps' processes hold INPUT_PRIVATE-KEY;
#   * processes the agent left running as the same user: they can read the
#     /proc/<pid>/environ of the git and gh processes below while those hold a
#     token, and race the restored scripts dir or $GITHUB_OUTPUT;
#   * an agent with sudo (hosted runners grant it);
#   * tools other than git/gh/jq on the restored PATH (base64, awk, sed, ...
#     under /usr/local/bin are not hashed).
#
# Functions:
#   post_agent_hardened
#     true under GitHub Actions, or when the workflow step sets
#     PIPELINE_HARDENED=true (the step env wins over $GITHUB_ENV, so the agent
#     cannot turn it off).
#   post_agent_remote_url
#     Echoes <server>/<repo>.git. Server: PIPELINE_SERVER_URL (default
#     https://github.com); repo: REPO, else GITHUB_REPOSITORY. Returns 1 when
#     either is malformed. Hardened: https:// only. Otherwise file:// and
#     http:// are accepted too, as the Layer-1 test seam.
#   post_agent_push <checkout> <branch> <token>
#     Pushes refs/heads/<branch> of <checkout> to the same branch of the remote
#     above, never forced. Returns git's status; git's messages go to stderr.
#   post_agent_ls_remote_has_branch <branch> <token>
#     0 when the remote has refs/heads/<branch>.
#   post_agent_ls_remote_branch_sha <branch> <token>
#     Echoes the sha of refs/heads/<branch> on the remote, nothing when the
#     remote has no such branch. Returns git's status.
#   post_agent_lacks_commit <checkout> <sha>
#     0 only when <checkout>'s object store was readable and does not hold the
#     commit. The checkout's config is not read, so a promisor remote the agent
#     configured cannot fetch the commit in, or run a program.
#   post_agent_gh <token> <command...>
#     Runs <command> (a program or a function that calls gh) with GH_TOKEN set
#     and cwd, GIT_DIR and GH_CONFIG_DIR inside the sandbox.
#   post_agent_scrub_env <script> <secret names, comma-separated> <var names...>
#     Hardened only: re-execs <script> as `/bin/bash -p <script>
#     --env-scrubbed` under `env -i`, keeping a fixed allowlist plus the var
#     names given. PATH becomes PIPELINE_TRUSTED_PATH (the tool dir the workflow
#     restored from the pre-agent snapshot), else the system dirs. The test
#     seams the scripts read are deliberately not in the allowlist. The secrets
#     travel on fd 3, NUL-separated, never in the new environment or argv: the
#     step shell, env and the script are one PID through exec, so the script's
#     own /proc/<pid>/environ no longer holds them. The children that need a
#     token (gh, the push and ls-remote git) do hold it in their environ while
#     they run.
#   post_agent_read_secrets <secret names, comma-separated>
#     After --env-scrubbed: reads the secrets back from fd 3 into unexported
#     shell variables of those names, then closes fd 3.
#   post_agent_init / post_agent_cleanup
#     Create / remove the lib's temp dir. Callers run init in their own shell
#     and install cleanup as their EXIT trap.
#
# Exit codes: functions return as documented; nothing here exits.

# shellcheck source=scripts/lib/git-fresh-auth.sh
source "$(dirname "${BASH_SOURCE[0]}")/git-fresh-auth.sh"

_PAG_TMP=''

# post_agent_init — creates the lib's temp dir, once. Call it in the script's
# own shell before any $(...) use, so post_agent_cleanup there removes it.
post_agent_init() {
  if [[ -z "$_PAG_TMP" ]]; then
    _PAG_TMP="$(mktemp -d)"
    mkdir -p "$_PAG_TMP/home" "$_PAG_TMP/empty"
  fi
}

post_agent_cleanup() {
  [[ -n "$_PAG_TMP" ]] && rm -rf "$_PAG_TMP"
  _PAG_TMP=''
}

post_agent_hardened() {
  [[ "${PIPELINE_HARDENED:-}" == "true" || "${GITHUB_ACTIONS:-}" == "true" ]]
}

post_agent_remote_url() {
  local server="${PIPELINE_SERVER_URL:-https://github.com}"
  local repo="${REPO:-${GITHUB_REPOSITORY:-}}"
  server="${server%/}"
  # owner/name; a name may start with a dot (owner/.github), but no part may
  # be `.` or `..`.
  [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || return 1
  [[ "$repo" != .*/* && "$repo" != */. && "$repo" != */.. ]] || return 1
  if [[ ! "$server" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]]; then
    post_agent_hardened && return 1
    [[ "$server" =~ ^(file:///|http://127\.0\.0\.1:[0-9]+$) ]] || return 1
  fi
  printf '%s/%s.git\n' "$server" "$repo"
}

# _pag_git <token|''> <git args...> — git started from an emptied environment,
# cwd an empty dir outside any repository, no system/global config, protocols
# limited to the remote URL's scheme (plus file for the local fetch), no hooks,
# no credential helper, TLS verified, no redirects. With a token, the three
# auth pairs of lib/git-fresh-auth.sh go into THIS git's environment only.
_pag_git() {
  local token="$1"; shift
  local url scheme server path="$PATH" v
  local -a proxies=()
  post_agent_init
  url="$(post_agent_remote_url)" || url='https://invalid.invalid/x/x.git'
  scheme="${url%%://*}"
  server="${url%/*/*}"
  for v in https_proxy HTTPS_PROXY no_proxy NO_PROXY ALL_PROXY all_proxy; do
    if [[ -n "${!v:-}" ]]; then proxies+=("$v=${!v}"); fi
  done
  (
    for v in $(compgen -e); do unset "$v" 2>/dev/null || true; done
    # shellcheck disable=SC2030  # deliberately local to this subshell
    export PATH="$path" HOME="$_PAG_TMP/home" LANG=C TMPDIR="$_PAG_TMP" \
      GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
      GIT_CEILING_DIRECTORIES="$_PAG_TMP"
    if (( ${#proxies[@]} > 0 )); then export "${proxies[@]}"; fi
    if [[ -n "$token" ]]; then
      GITHUB_SERVER_URL="$server"
      git_fresh_auth_export "$token" >/dev/null
      unset GITHUB_SERVER_URL
    fi
    cd "$_PAG_TMP/empty" || exit 1
    exec git -c protocol.allow=never -c "protocol.${scheme}.allow=always" \
      -c core.hooksPath=/dev/null -c credential.helper= -c core.askPass= \
      -c http.sslVerify=true -c http.followRedirects=false "$@"
  )
}

post_agent_push() {
  local checkout="$1" branch="$2" token="$3" url bare
  url="$(post_agent_remote_url)" || {
    printf 'no trusted remote: PIPELINE_SERVER_URL/REPO missing or not allowed\n' >&2
    return 1
  }
  post_agent_init
  bare="$_PAG_TMP/push.git"
  rm -rf "$bare"
  _pag_git '' init -q --bare --template= "$bare" || return 1
  # The fetch reads the checkout (upload-pack runs there) with no token in its
  # environment. --update-shallow: actions/checkout clones with depth 1.
  _pag_git '' -C "$bare" -c protocol.file.allow=always \
    -c "safe.directory=$checkout" -c "safe.directory=$checkout/.git" \
    fetch -q --no-tags --update-shallow "$checkout" \
    "refs/heads/${branch}:refs/heads/${branch}" || return 1
  _pag_git "$token" -C "$bare" push -q "$url" "refs/heads/${branch}:refs/heads/${branch}"
}

post_agent_ls_remote_has_branch() {
  local branch="$1" token="$2" url
  url="$(post_agent_remote_url)" || return 1
  _pag_git "$token" ls-remote --exit-code --heads "$url" "refs/heads/${branch}" >/dev/null
}

post_agent_ls_remote_branch_sha() {
  local branch="$1" token="$2" url line
  url="$(post_agent_remote_url)" || return 1
  line="$(_pag_git "$token" ls-remote "$url" "refs/heads/${branch}")" || return 1
  printf '%s' "${line%%$'\t'*}"
}

post_agent_lacks_commit() {
  local objects="$1/.git/objects" sha="$2" probe
  [[ -d "$objects" && -r "$objects" && -x "$objects" ]] || return 1
  post_agent_init
  probe="$_PAG_TMP/probe.git"
  rm -rf "$probe"
  _pag_git '' init -q --bare --template= "$probe" || return 1
  # Callers use this in a condition, where set -e is off.
  mkdir -p "$probe/objects/info" || return 1
  printf '%s\n' "$objects" > "$probe/objects/info/alternates" || return 1
  ! _pag_git '' -C "$probe" cat-file -e "${sha}^{commit}" 2>/dev/null
}

# _pag_gh_sandbox — a bare repo whose only config is origin = the trusted URL,
# so gh's `git remote -v` and detect_forge read the pipeline's remote.
_pag_gh_sandbox() {
  post_agent_init
  local box="$_PAG_TMP/gh" url
  [[ -d "$box/repo.git" ]] && return 0
  mkdir -p "$box/config"
  _pag_git '' init -q --bare --template= "$box/repo.git" >/dev/null 2>&1 || return 0
  url="$(post_agent_remote_url)" || return 0
  _pag_git '' -C "$box/repo.git" config remote.origin.url "$url" >/dev/null 2>&1 || true
}

post_agent_gh() {
  local token="$1"; shift
  _pag_gh_sandbox
  (
    cd "$_PAG_TMP/gh" || exit 1
    export GIT_DIR="$_PAG_TMP/gh/repo.git" GH_CONFIG_DIR="$_PAG_TMP/gh/config"
    # shellcheck disable=SC2031  # a fresh subshell; _pag_git's exports are not meant to reach it
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GH_TOKEN="$token"
    unset GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
    "$@"
  )
}

post_agent_scrub_env() {
  post_agent_hardened || return 0
  local script="$1" secrets="$2"; shift 2
  local v
  local -a names=()
  IFS=, read -r -a names <<<"$secrets"
  local -a keep=(HOME LANG LC_ALL RUNNER_TEMP GITHUB_ACTIONS GITHUB_OUTPUT
                 GITHUB_STEP_SUMMARY GITHUB_WORKSPACE PIPELINE_HARDENED PIPELINE_SERVER_URL
                 https_proxy HTTPS_PROXY no_proxy NO_PROXY ALL_PROXY all_proxy "$@")
  local -a envs=("PATH=${PIPELINE_TRUSTED_PATH:-/usr/local/bin:/usr/bin:/bin}")
  for v in "${keep[@]}"; do
    if [[ -n "${!v+x}" ]]; then envs+=("$v=${!v}"); fi
  done
  exec 3< <(for v in "${names[@]}"; do printf '%s\0' "${!v:-}"; done)
  exec /usr/bin/env -i "${envs[@]}" /bin/bash -p "$script" --env-scrubbed
}

post_agent_read_secrets() {
  local v value
  local -a names=()
  IFS=, read -r -a names <<<"$1"
  for v in "${names[@]}"; do
    value=''
    IFS= read -r -d '' value <&3 || true
    printf -v "$v" '%s' "$value"
  done
  exec 3<&-
}
