#!/usr/bin/env bash
#
# run-post-agent-hardening-tests.sh — Layer-1 tests for #1026's hardening: the
# fresh App token minted after the agent must never reach a program the agent
# chose. The agent can write the checkout (.git/config, .gitattributes, hooks,
# .claude-pipeline/scripts/) and $GITHUB_ENV / $GITHUB_PATH.
#
# Every vector is planted, then the post-agent push or verify runs with the
# token. Each planted program is a spy that appends its environment and argv to
# a log. The assertions: neither the token nor its base64 header ever appears
# in a spy log, and the legitimate push to a local remote still lands. Each
# plant has a control that proves it is live: a plain git command with the
# token in its environment does reach the spy.
#
# No network: remotes are local bare repos, served over file:// or by a local
# Python smart-HTTP server (git http-backend).
#
# Usage: tests/run-post-agent-hardening-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
# SC2031: shellcheck follows lib/post-agent-git.sh (sourced in a subshell by
# url_of) and then flags every later "$PATH"; this file never changes PATH.
# shellcheck disable=SC2031
set -euo pipefail
IFS=$'\n\t'
unset GITHUB_OUTPUT GITHUB_ACTIONS GITHUB_SERVER_URL GITHUB_REPOSITORY \
  GIT_CONFIG_COUNT GIT_PUSH_TOKEN GH_TOKEN PUSH_APPLY SALVAGE_APPLY DEFAULT_BRANCH \
  PIPELINE_HARDENED PIPELINE_SERVER_URL PIPELINE_TRUSTED_PATH REPO BASH_ENV \
  http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PUSH="$ROOT/scripts/push-agent-commits.sh"
VERIFY="$ROOT/scripts/verify-or-recover-pr.sh"
WF="$ROOT/.github/workflows/agent-implement.yml"
SIM="$(cd "$(dirname "$0")" && pwd)/lib/run-workflow-step.py"
MOCKS="$ROOT/tests/mocks"
T="$(mktemp -d)"
SERVER_PID=''
cleanup() {
  if [[ -n "$SERVER_PID" ]]; then kill "$SERVER_PID" 2>/dev/null || true; fi
  remove_restored_dirs
  rm -rf "$T"
}
# The workflow's restore step creates /tmp/post-agent.*; only the C1 cases run
# the job's cleanup step, so remove every dir a case's state recorded.
remove_restored_dirs() {
  local state dir
  for state in "$T"/*/state.json; do
    [[ -f "$state" ]] || continue
    dir="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["outputs"].get("post_agent_scripts",{}).get("tmp",""))' "$state" 2>/dev/null || true)"
    if [[ "$dir" =~ ^/tmp/post-agent\.[A-Za-z0-9]{6}$ ]]; then rm -rf -- "$dir"; fi
  done
}
trap cleanup EXIT

TOKEN="ghs_freshTOKEN$$x$RANDOM"
B64="$(printf 'x-access-token:%s' "$TOKEN" | base64 -w0)"

PASS=0
FAIL=0
FAIL_NAMES=()
section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi
}
field() { printf '%s\n' "$1" | sed -n "s/^$2=//p" | tail -1; }

# ─── spies ───────────────────────────────────────────────────────────────────
# spy <name> [passthrough] — writes $T/spy/<name>, a program that appends its
# argv and environment to $T/spy-<name>.log. While $T/rootpid names the PID of
# a hardened step, it also appends the environ and cmdline of every ancestor
# up to that PID, then ROOT-REACHED: a token in a parent's /proc is as good as
# one in its own environment. A passthrough spy copies stdin to stdout and
# exits 0 (a clean filter); any other exits 1.
mkdir -p "$T/spy"
spy() {
  local path="$T/spy/$1" tail='exit 1'
  [[ "${2:-}" == passthrough ]] && tail='cat; exit 0'
  cat > "$path" <<EOF
#!/bin/sh
{
  printf 'argv: %s\n' "\$*"; env
  if [ -s "$T/rootpid" ]; then
    root=\$(cat "$T/rootpid"); p=\$PPID
    while [ -n "\$p" ] && [ "\$p" -gt 1 ]; do
      printf 'ancestor %s environ:\n' "\$p"; tr '\0' '\n' < /proc/\$p/environ
      printf '\nancestor %s cmdline: ' "\$p"; tr '\0' ' ' < /proc/\$p/cmdline; echo
      if [ "\$p" = "\$root" ]; then echo ROOT-REACHED; break; fi
      p=\$(awk '/^PPid:/{print \$2}' /proc/\$p/status)
    done
  fi
} >> "$T/spy-$1.log" 2>/dev/null
$tail
EOF
  chmod +x "$path"
  printf '%s' "$path"
}
spy_log() { cat "$T/spy-$1.log" 2>/dev/null || true; }
# assert_spy_clean <label> <spy> — the token reached neither the spy's env nor argv.
assert_spy_clean() {
  local log; log="$(spy_log "$2")"
  if [[ "$log" == *"$TOKEN"* || "$log" == *"$B64"* ]]; then
    fail "$1" "the token reached the planted program '$2'"
  else
    pass "$1"
  fi
}
# assert_spy_saw_token <label> <spy> — the control: the plant is live.
assert_spy_saw_token() {
  local log; log="$(spy_log "$2")"
  if [[ "$log" == *"$TOKEN"* || "$log" == *"$B64"* ]]; then
    pass "$1"
  else
    fail "$1" "control did not reach the spy '$2' — the plant is not live"
  fi
}
reset_spy() { rm -f "$T/spy-$1.log"; }

# ─── remotes ─────────────────────────────────────────────────────────────────
# fresh_case <name> [shallow] — $SRV/o/r.git with one commit on main, cloned to
# $WORK (depth 1 when shallow: actions/checkout's default).
fresh_case() {
  local dir="$T/$1"
  mkdir -p "$dir/srv/o"
  SRV="$dir/srv"
  REMOTE="$SRV/o/r.git"
  WORK="$dir/work"
  git init -q --bare -b main "$REMOTE"
  git -C "$REMOTE" config http.receivepack true
  git clone -q "$REMOTE" "$dir/seed" 2>/dev/null
  git -C "$dir/seed" checkout -q -b main
  git -C "$dir/seed" commit -q --allow-empty -m base
  git -C "$dir/seed" commit -q --allow-empty -m second
  git -C "$dir/seed" push -q origin main
  if [[ "${2:-}" == shallow ]]; then
    git clone -q --depth 1 "file://$REMOTE" "$WORK"
  else
    git clone -q "$REMOTE" "$WORK"
  fi
}
commit_in() { git -C "$1" commit -q --allow-empty -m "$2"; }
remote_tip() { git -C "$REMOTE" rev-parse --verify -q "refs/heads/$1" || printf 'absent'; }
# trusted_bin — $TB/git and $TB/gh: the test's stand-ins for the runner's. Hardened runs
# accept only an https:// remote, so it maps https://trusted.test/ onto $SRV.
# It is put on PATH as the trusted tool, before the snapshot records it; the
# production code has no such seam.
trusted_bin() {
  TB="$(dirname "$SRV")/trusted-bin"
  mkdir -p "$TB"
  # Only for the transport commands: `git remote get-url` would print the
  # rewritten URL too, and detect_forge would no longer see an https origin.
  cat > "$TB/git" <<EOF
#!/bin/sh
for a in "\$@"; do
  case "\$a" in push|fetch|ls-remote)
    exec $(command -v git) -c url.file://$SRV/.insteadOf=https://trusted.test/ \\
      -c protocol.file.allow=always "\$@" ;;
  esac
done
exec $(command -v git) "\$@"
EOF
  # The gh mock answers `gh auth token` for trusted.test, so detect_forge
  # reads the sandbox's https://trusted.test origin as GitHub, as it reads
  # github.com in production.
  # The hardened scrub drops GH_MOCK_LOG, so the wrapper sets it.
  # It also logs the GH_TOKEN each call got, for the C1 fallback cases.
  # shellcheck disable=SC2016  # $GH_TOKEN and $@ expand in the wrapper, not here
  printf '#!/bin/sh\nprintf "%%s\\n" "$GH_TOKEN" >> %s\nGH_MOCK_LOG=%s GH_MOCK_STDOUT_MAP=%s GH_MOCK_AUTH_HOSTS=trusted.test exec %s "$@"\n' \
    "$T/gh-tokens.log" "$T/gh.log" "$T/gh-map" "$MOCKS/gh" > "$TB/gh"
  chmod +x "$TB/git" "$TB/gh"
}

# A local smart-HTTP server for the http.proxy and credential.helper vectors.
# Paths under /deny/ always answer 401; a request whose target is an absolute
# URI is a proxy request and answers 502. With SERVER_AUTH set, every request
# whose Authorization is not exactly that answers 401; with SERVER_CERT set
# (a PEM holding cert and key) the server speaks TLS. Every request is logged with its
# Authorization and Proxy-Authorization headers. Everything else is served by
# `git http-backend` from the root given on the command line.
start_server() {
  cat > "$T/server.py" <<'PY'
import os, subprocess, sys, http.server
root, log, portfile = sys.argv[1], sys.argv[2], sys.argv[3]
class H(http.server.BaseHTTPRequestHandler):
    def _reply(self, code, extra=()):
        self.send_response(code)
        for k, v in extra: self.send_header(k, v)
        self.send_header("Content-Length", "0"); self.end_headers()
    def _go(self):
        with open(log, "a") as f:
            f.write(f"{self.command} {self.path} auth={self.headers.get('Authorization') or ''} "
                    f"proxy-auth={self.headers.get('Proxy-Authorization') or ''}\n")
        if self.path.startswith("http://"):
            return self._reply(502)
        need = os.environ.get("SERVER_AUTH")
        if self.path.startswith("/deny/") or (need and self.headers.get("Authorization") != need):
            return self._reply(401, [("WWW-Authenticate", 'Basic realm="t"')])
        path, _, query = self.path.partition("?")
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n) if n else b""
        env = dict(os.environ, GIT_PROJECT_ROOT=root, GIT_HTTP_EXPORT_ALL="1",
                   REQUEST_METHOD=self.command, PATH_INFO=path, QUERY_STRING=query,
                   CONTENT_TYPE=self.headers.get("Content-Type", ""), REMOTE_USER="t",
                   REMOTE_ADDR="127.0.0.1")
        if self.headers.get("Content-Encoding"):
            env["HTTP_CONTENT_ENCODING"] = self.headers["Content-Encoding"]
        out = subprocess.run(["git", "http-backend"], input=body, env=env,
                             capture_output=True).stdout
        sep = b"\r\n\r\n" if b"\r\n\r\n" in out else b"\n\n"
        head, _, rest = out.partition(sep)
        status, headers = 200, []
        for line in head.replace(b"\r\n", b"\n").split(b"\n"):
            k, _, v = line.decode().partition(":")
            if not k: continue
            if k.lower() == "status": status = int(v.strip().split()[0])
            else: headers.append((k, v.strip()))
        self.send_response(status)
        for k, v in headers: self.send_header(k, v)
        self.send_header("Content-Length", str(len(rest))); self.end_headers()
        self.wfile.write(rest)
    do_GET = _go
    do_POST = _go
    def log_message(self, *a): pass
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
if os.environ.get("SERVER_CERT"):
    import ssl
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain(os.environ["SERVER_CERT"])
    srv.socket = ctx.wrap_socket(srv.socket, server_side=True)
open(portfile, "w").write(str(srv.server_port))
srv.serve_forever()
PY
  python3 "$T/server.py" "$1" "$T/requests.log" "$T/port" &
  SERVER_PID=$!
  for _ in $(seq 50); do [[ -s "$T/port" ]] && break; sleep 0.1; done
  BASE="http://127.0.0.1:$(cat "$T/port")"
  PORT="$(cat "$T/port")"
}
stop_server() {
  kill "$SERVER_PID" 2>/dev/null || true
  wait "$SERVER_PID" 2>/dev/null || true
  SERVER_PID=''; rm -f "$T/port"
}
# proxy_saw_token — a proxy request (absolute URI) carried the token.
proxy_saw_token() {
  local hits; hits="$(grep -E '^[A-Z]+ http://' "$T/requests.log" 2>/dev/null || true)"
  [[ "$hits" == *"$B64"* ]]
}

# ─── runners ─────────────────────────────────────────────────────────────────
# run_push [VAR=value ...] — push-agent-commits.sh in $WORK with the fresh
# token. PIPELINE_SERVER_URL + REPO name the trusted remote; GITHUB_SERVER_URL
# is what the runner sets.
run_push() {
  (
    cd "$WORK" || exit 99
    env DEFAULT_BRANCH=main PUSH_APPLY=1 GIT_PUSH_TOKEN="$TOKEN" \
      GITHUB_SERVER_URL=https://github.com PIPELINE_SERVER_URL="file://$SRV" REPO=o/r \
      "$@" bash "$PUSH" 2>"$T/stderr"
  ) || true
}
# run_verify [VAR=value ...] — verify-or-recover-pr.sh in $WORK, gh mocked.
run_verify() {
  (
    cd "$WORK" || exit 99
    env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main \
      PIPELINE_PRS_JSON='[]' SALVAGE_APPLY=1 GIT_PUSH_TOKEN="$TOKEN" GH_TOKEN="$TOKEN" \
      GITHUB_SERVER_URL=https://github.com PIPELINE_SERVER_URL="file://$SRV" \
      GH_MOCK_LOG="$T/gh.log" PATH="$MOCKS:$PATH" GITHUB_OUTPUT="$T/vout" \
      "$@" bash "$VERIFY" >/dev/null 2>"$T/stderr"
  ) || true
  cat "$T/vout" 2>/dev/null || true
  rm -f "$T/vout"
}
# control_push — the plant is live: a plain `git push origin` with the token in
# its environment, the way the pre-hardening script ran it.
control_push() {
  (cd "$WORK" && env GIT_PUSH_TOKEN="$TOKEN" GIT_CONFIG_COUNT=1 \
     GIT_CONFIG_KEY_0="http.$1/.extraheader" \
     GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $B64" \
     git push -q origin "HEAD:refs/heads/control" >/dev/null 2>&1) || true
}

# ═══ push-agent-commits.sh ═══════════════════════════════════════════════════

section "core.sshCommand on an ssh origin"
fresh_case ssh
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
git -C "$WORK" config remote.origin.url 'git@github.com:o/r.git'
git -C "$WORK" config core.sshCommand "$(spy ssh)"
control_push https://github.com
assert_spy_saw_token "control: core.sshCommand runs with the token" ssh
reset_spy ssh
out="$(run_push)"
assert_spy_clean "push_ssh_command_never_sees_token" ssh
assert_eq "push_ssh_command: pushed=true" "true" "$(field "$out" pushed)"
assert_eq "push_ssh_command: commits reach the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"

section "an ext:: origin"
fresh_case ext
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
git -C "$WORK" config protocol.ext.allow always
git -C "$WORK" config remote.origin.url "ext::$(spy ext) %S"
control_push https://github.com
assert_spy_saw_token "control: an ext:: origin runs with the token" ext
reset_spy ext
out="$(run_push)"
assert_spy_clean "push_ext_url_never_sees_token" ext
assert_eq "push_ext_url: commits reach the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"

section "include.path pulls in a core.sshCommand"
fresh_case include
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
printf '[core]\n\tsshCommand = %s\n[remote "origin"]\n\turl = git@github.com:o/r.git\n' \
  "$(spy include)" > "$T/include/planted.cfg"
git -C "$WORK" config include.path "$T/include/planted.cfg"
control_push https://github.com
assert_spy_saw_token "control: an included core.sshCommand runs with the token" include
reset_spy include
out="$(run_push)"
assert_spy_clean "push_include_path_never_sees_token" include
assert_eq "push_include_path: commits reach the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"

section "url.<x>.insteadOf rewrites a legitimate origin"
fresh_case insteadof
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
git -C "$WORK" config protocol.ext.allow always
git -C "$WORK" config "url.ext::$(spy insteadof) %S #.insteadOf" "file://$SRV/"
git -C "$WORK" config remote.origin.url "file://$SRV/o/r.git"
control_push https://github.com
assert_spy_saw_token "control: an insteadOf rewrite runs with the token" insteadof
reset_spy insteadof
out="$(run_push)"
assert_spy_clean "push_insteadof_never_sees_token" insteadof
assert_eq "push_insteadof: commits reach the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"

section "credential.helper on an origin that answers 401"
fresh_case cred
start_server "$SRV"
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
git -C "$WORK" config remote.origin.url "$BASE/deny/o/r.git"
git -C "$WORK" config credential.helper "!$(spy cred)"
control_push "$BASE"
assert_spy_saw_token "control: credential.helper runs with the token" cred
reset_spy cred
out="$(run_push GITHUB_SERVER_URL="$BASE" PIPELINE_SERVER_URL="$BASE")"
assert_spy_clean "push_credential_helper_never_sees_token" cred
assert_eq "push_credential_helper: commits reach the trusted remote over http" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"
stop_server

section "http.proxy with TLS verification off"
fresh_case proxy
start_server "$SRV"
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
git -C "$WORK" config remote.origin.url "$BASE/o/r.git"
git -C "$WORK" config http.proxy "$BASE"
git -C "$WORK" config http.sslVerify false
: > "$T/requests.log"
control_push "$BASE"
if proxy_saw_token; then pass "control: http.proxy receives the token"; else
  fail "control: http.proxy receives the token" "$(cat "$T/requests.log")"; fi
: > "$T/requests.log"
out="$(run_push GITHUB_SERVER_URL="$BASE" PIPELINE_SERVER_URL="$BASE")"
if proxy_saw_token; then
  fail "push_http_proxy_never_sees_token" "$(grep -E '^[A-Z]+ http://' "$T/requests.log")"
else
  pass "push_http_proxy_never_sees_token"
fi
assert_eq "push_http_proxy: commits reach the trusted remote over http" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"
stop_server

section "a shallow checkout still pushes"
fresh_case shallow shallow
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one; commit_in "$WORK" two
out="$(run_push)"
assert_eq "push_from_shallow_checkout: pushed=true" "true" "$(field "$out" pushed)"
assert_eq "push_from_shallow_checkout: commits reach the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"

section "a tag named like the branch does not hide the branch"
fresh_case tagshadow
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
git -C "$WORK" tag ai/issue-7 HEAD~1
out="$(run_push)"
assert_eq "tag_shadowing_branch: pushed=true" "true" "$(field "$out" pushed)"
assert_eq "tag_shadowing_branch: the branch tip is pushed" \
  "$(git -C "$WORK" rev-parse refs/heads/ai/issue-7)" "$(remote_tip ai/issue-7)"

section "hardened push authenticates with the fresh token (TLS, local server)"
# The server answers 401 unless the Authorization header is exactly the fresh
# token's. The push runs hardened (https:// only) against https://localhost.
# $TLSBIN/git, the test's runner git, trusts the test CA; nothing else differs.
fresh_case tlsauth
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=localhost \
  -addext 'subjectAltName=DNS:localhost,IP:127.0.0.1' \
  -keyout "$T/tls.key" -out "$T/tls.crt" >/dev/null 2>&1
cat "$T/tls.crt" "$T/tls.key" > "$T/tls.pem"
TLSBIN="$T/tlsbin"; mkdir -p "$TLSBIN"
printf '#!/bin/sh\nexec %s -c http.sslCAInfo=%s "$@"\n' "$(command -v git)" "$T/tls.crt" > "$TLSBIN/git"
chmod +x "$TLSBIN/git"
SERVER_CERT="$T/tls.pem" SERVER_AUTH="basic $B64" start_server "$SRV"
: > "$T/requests.log"
"$TLSBIN/git" -C "$WORK" push -q "https://localhost:$PORT/o/r.git" \
  "refs/heads/ai/issue-7:refs/heads/control" >/dev/null 2>&1 || true
assert_eq "control: the server refuses a push without the header" "absent" "$(remote_tip control)"
out="$(run_push PIPELINE_HARDENED=true PIPELINE_TRUSTED_PATH="$TLSBIN:$PATH" \
  PIPELINE_SERVER_URL="https://localhost:$PORT")"
assert_eq "hardened_push_authenticates: pushed=true" "true" "$(field "$out" pushed)"
assert_eq "hardened_push_authenticates: commits reach the remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip ai/issue-7)"
if grep -q "POST /o/r.git/git-receive-pack auth=basic $B64" "$T/requests.log"; then
  pass "hardened_push_authenticates: receive-pack carried the fresh header"
else
  fail "hardened_push_authenticates: receive-pack carried the fresh header" "$(cat "$T/requests.log")"
fi
stop_server

section "the trusted remote URL accepts owner/.github, rejects dot parts"
url_of() {
  ( # shellcheck source=scripts/lib/post-agent-git.sh
    source "$ROOT/scripts/lib/post-agent-git.sh"
    REPO="$1" PIPELINE_HARDENED=true post_agent_remote_url ) || printf 'rejected'
}
assert_eq "remote_url_dot_github" "https://github.com/o/.github.git" "$(url_of o/.github)"
assert_eq "remote_url_rejects_dotdot" "rejected" "$(url_of o/..)"
assert_eq "remote_url_rejects_dot_owner" "rejected" "$(url_of ./r)"

section "the trusted remote URL must be https under Actions"
fresh_case seam
git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
out="$(run_push PIPELINE_HARDENED=true PIPELINE_TRUSTED_PATH="$PATH")"
assert_eq "hardened_rejects_non_https_remote: nothing pushed" "absent" "$(remote_tip ai/issue-7)"
assert_eq "hardened_rejects_non_https_remote: pushed=failed" "failed" "$(field "$out" pushed)"

# ═══ verify-or-recover-pr.sh ═════════════════════════════════════════════════

# salvage_case <name> — $WORK on the default branch with uncommitted work.
salvage_case() {
  fresh_case "$1"
  printf 'work\n' > "$WORK/left-behind.txt"
}

section "core.fsmonitor in the salvage path"
salvage_case fsmonitor
git -C "$WORK" config core.fsmonitor "$(spy fsmonitor)"
(cd "$WORK" && GIT_PUSH_TOKEN="$TOKEN" git status --porcelain >/dev/null 2>&1) || true
assert_spy_saw_token "control: core.fsmonitor runs with the token" fsmonitor
reset_spy fsmonitor
out="$(run_verify)"
assert_spy_clean "salvage_fsmonitor_never_sees_token" fsmonitor
if [[ -s "$T/spy-fsmonitor.log" ]]; then pass "salvage_fsmonitor: the plant ran (not vacuous)"; else
  fail "salvage_fsmonitor: the plant ran (not vacuous)"; fi
assert_eq "salvage_fsmonitor: salvaged=true" "true" "$(field "$out" salvaged)"
assert_eq "salvage_fsmonitor: the salvage branch reaches the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip salvage/issue-42)"

section ".gitattributes clean filter in the salvage path"
salvage_case filter
printf '* filter=planted\n' > "$WORK/.gitattributes"
git -C "$WORK" config filter.planted.clean "$(spy filter passthrough)"
(cd "$WORK" && GIT_PUSH_TOKEN="$TOKEN" git hash-object left-behind.txt >/dev/null 2>&1) || true
assert_spy_saw_token "control: a clean filter runs with the token" filter
reset_spy filter
out="$(run_verify)"
assert_spy_clean "salvage_filter_never_sees_token" filter
if [[ -s "$T/spy-filter.log" ]]; then pass "salvage_filter: the plant ran (not vacuous)"; else
  fail "salvage_filter: the plant ran (not vacuous)"; fi
assert_eq "salvage_filter: the salvage branch reaches the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip salvage/issue-42)"

section "gpg.program in the salvage path"
salvage_case gpg
git -C "$WORK" config commit.gpgsign true
git -C "$WORK" config gpg.program "$(spy gpg)"
(cd "$WORK" && GIT_PUSH_TOKEN="$TOKEN" git commit -q --allow-empty -m c >/dev/null 2>&1) || true
assert_spy_saw_token "control: gpg.program runs with the token" gpg
reset_spy gpg
out="$(run_verify)"
assert_spy_clean "salvage_gpg_program_never_sees_token" gpg
assert_eq "salvage_gpg_program: the salvage branch reaches the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip salvage/issue-42)"

section "core.sshCommand on verify's remote-branch probe"
fresh_case lsremote
git -C "$WORK" checkout -q -b ai/issue-42; commit_in "$WORK" one
git -C "$WORK" push -q origin ai/issue-42
git -C "$WORK" config remote.origin.url 'git@github.com:o/r.git'
git -C "$WORK" config core.sshCommand "$(spy lsremote)"
out="$(run_verify WORKTREE_DIRTY=false)"
assert_spy_clean "verify_ls_remote_never_sees_token" lsremote
assert_eq "verify_ls_remote: the branch is found on the trusted remote, PR recovered" \
  "true" "$(field "$out" recovered)"

section "gh never runs in the agent's checkout"
fresh_case ghcwd
git -C "$WORK" checkout -q -b ai/issue-42; commit_in "$WORK" one
git -C "$WORK" push -q origin ai/issue-42
mkdir -p "$T/ghspy"
cat > "$T/ghspy/gh" <<EOF
#!/usr/bin/env bash
printf 'cwd=%s gitdir=%s\n' "\$PWD" "\$(git rev-parse --absolute-git-dir 2>/dev/null)" >> "$T/gh-cwd.log"
exec "$MOCKS/gh" "\$@"
EOF
chmod +x "$T/ghspy/gh"
out="$(run_verify WORKTREE_DIRTY=false PATH="$T/ghspy:$MOCKS:$PATH")"
if [[ ! -s "$T/gh-cwd.log" ]]; then
  fail "gh_runs_outside_the_checkout" "gh was never called"
elif grep -qF "$WORK" "$T/gh-cwd.log"; then
  fail "gh_runs_outside_the_checkout" "$(cat "$T/gh-cwd.log")"
else
  pass "gh_runs_outside_the_checkout"
fi
assert_eq "gh_runs_outside_the_checkout: PR recovered" "true" "$(field "$out" recovered)"

section "the PR baseline survives the scrubbed environment (#1102)"
fresh_case baseline
mkdir -p "$T/basebin"
# shellcheck disable=SC2016  # expands in the stub, not here
printf '#!/bin/sh\n[ "$1 $2" = "pr list" ] && cat "%s"\nexit 0\n' "$T/old-prs.json" > "$T/basebin/gh"
printf '#!/bin/sh\nexit 0\n' > "$T/basebin/sleep"
chmod +x "$T/basebin/gh" "$T/basebin/sleep"
printf '%s\n' '[{"number":17,"isDraft":true,"headRefOid":"x","author":{"login":"github-actions[bot]"},"body":"Closes #42"}]' > "$T/old-prs.json"
out="$(run_verify PIPELINE_HARDENED=true PIPELINE_TRUSTED_PATH="$T/basebin:$PATH")"
assert_eq "control: without a baseline the old PR is found" "17" "$(field "$out" pr-number)"
out="$(run_verify PIPELINE_HARDENED=true PIPELINE_TRUSTED_PATH="$T/basebin:$PATH" PR_NUMBER_ABOVE=20)"
assert_eq "with a baseline it is not" "false" "$(field "$out" found)"

section "hardened salvage: no ancestor of a planted program holds the token"
# The production shape: the step process execs /bin/bash -p on the script,
# which re-execs itself under env -i. fsmonitor and a clean filter run in the
# salvage path; each walks its ancestors' /proc up to the step process.
salvage_case hardened
trusted_bin
# shellcheck disable=SC2016  # expanded by the shim's own bash, not here
STEP_SHIM='printf "%s" "$$" > "$1"; shift; exec /bin/bash -p "$@"'
printf '* filter=planted\n' > "$WORK/.gitattributes"
git -C "$WORK" config filter.planted.clean "$(spy hfilter passthrough)"
git -C "$WORK" config core.fsmonitor "$(spy hfsmonitor)"
: > "$T/rootpid"
(
  cd "$WORK" || exit 99
  env ISSUE_NUMBER=42 REPO=o/r IS_ERROR=false DEFAULT_BRANCH=main GITHUB_ACTIONS=true \
    GIT_PUSH_TOKEN="$TOKEN" GH_TOKEN="$TOKEN" GITHUB_OUTPUT="$T/vout" \
    PIPELINE_HARDENED=true PIPELINE_TRUSTED_PATH="$TB:$PATH" \
    PIPELINE_SERVER_URL=https://trusted.test GH_MOCK_LOG="$T/gh.log" \
    /bin/bash -c "$STEP_SHIM" _ \
    "$T/rootpid" "$VERIFY" >/dev/null 2>"$T/stderr"
) || true
rm -f "$T/rootpid"
out="$(cat "$T/vout" 2>/dev/null || true)"; rm -f "$T/vout"
for planted in hfilter hfsmonitor; do
  assert_spy_clean "hardened_salvage_${planted}_ancestry_never_holds_token" "$planted"
  if grep -q ROOT-REACHED "$T/spy-$planted.log" 2>/dev/null; then
    pass "hardened_salvage_${planted}: the walk reached the step process (not vacuous)"
  else
    fail "hardened_salvage_${planted}: the walk reached the step process (not vacuous)"
  fi
done
assert_eq "hardened_salvage: salvaged=true" "true" "$(field "$out" salvaged)"
assert_eq "hardened_salvage: the salvage branch reaches the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip salvage/issue-42)"

section "verify: a tag named like the branch does not hide it"
fresh_case vtag
git -C "$WORK" checkout -q -b ai/issue-42; commit_in "$WORK" one
git -C "$WORK" push -q origin ai/issue-42
git -C "$WORK" tag ai/issue-42 HEAD~1
out="$(run_verify WORKTREE_DIRTY=false)"
assert_eq "verify_tag_shadowing_branch: PR recovered" "true" "$(field "$out" recovered)"

section "test seams and git env planted through GITHUB_ENV"
# Under Actions the scripts re-exec under `env -i` with an allowlist, so the
# seams that run a command, and GIT_SSH_COMMAND, never reach them.
fresh_case seams
git -C "$WORK" checkout -q -b ai/issue-42; commit_in "$WORK" one
git -C "$WORK" push -q origin ai/issue-42
git -C "$WORK" config remote.origin.url 'git@github.com:o/r.git'
seam_spy="$(spy seams)"
(cd "$WORK" && GIT_SSH_COMMAND="$seam_spy" GIT_PUSH_TOKEN="$TOKEN" \
   git ls-remote origin >/dev/null 2>&1) || true
assert_spy_saw_token "control: GIT_SSH_COMMAND runs with the token" seams
reset_spy seams
out="$(run_verify PIPELINE_HARDENED=true PIPELINE_TRUSTED_PATH="$MOCKS:$PATH" \
  PIPELINE_SERVER_URL=https://127.0.0.1:9 PIPELINE_PRS_JSON= \
  PIPELINE_PRS_JSON_SEQUENCE_CMD="$seam_spy" FIND_PR_RETRY_SLEEP_CMD="$seam_spy" \
  GH_RETRY_SLEEP_CMD="$seam_spy" GIT_SSH_COMMAND="$seam_spy" WORKTREE_DIRTY=false)"
assert_spy_clean "github_env_seams_never_see_token" seams
if [[ -s "$T/spy-seams.log" ]]; then
  fail "github_env_seams_are_dropped_under_actions" "$(head -3 "$T/spy-seams.log")"
else
  pass "github_env_seams_are_dropped_under_actions"
fi
out="$(run_push PIPELINE_HARDENED=true PIPELINE_TRUSTED_PATH="$PATH" \
  PIPELINE_SERVER_URL=https://127.0.0.1:9 GIT_SSH_COMMAND="$seam_spy")"
assert_spy_clean "push_git_ssh_command_never_sees_token" seams

# ═══ the workflow steps ══════════════════════════════════════════════════════
# The steps run through tests/lib/run-workflow-step.py: ambient env, then
# $GITHUB_ENV, then step env; $GITHUB_PATH prepended. The workspace holds a
# .claude-pipeline/scripts copy, as the implement job's checkout does.

# wf_case <name> — $WORK on ai/issue-7 with one new commit and the pipeline's
# scripts at .claude-pipeline/scripts; $STATE holds the simulated contexts.
wf_case() {
  fresh_case "$1"
  : > "$T/wf.out"
  git -C "$WORK" checkout -q -b ai/issue-7; commit_in "$WORK" one
  mkdir -p "$WORK/.claude-pipeline"
  cp -R "$ROOT/scripts" "$WORK/.claude-pipeline/scripts"
  STATE="$T/$1/state.json"
  python3 - "$STATE" "$TOKEN" <<'PY'
import json, sys
json.dump({"outputs": {"post_agent_token": {"token": sys.argv[2]},
                       "agent_reached": {"reached": "true"}},
           "github_env": {}, "github_path": [],
           "github": {"server_url": "https://trusted.test", "repository": "o/r",
                      "token": "ghs_jobTOKEN", "default_branch": "main"}},
          open(sys.argv[1], "w"))
PY
  trusted_bin
  printf '.claude-pipeline/\n' >> "$WORK/.git/info/exclude"
}
# state_set <python statement on `s`> — edits $STATE.
state_set() {
  python3 - "$STATE" "$1" <<'PY'
import json, sys
s = json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(s, open(sys.argv[1], "w"))
PY
}
# wf_step <id> — runs one implement-job step in $WORK. A step absent from the
# workflow is skipped (78). The runner PATH starts with $TB.
wf_step() {
  local ec=0
  (cd "$WORK" && env RUNNER_TEMP="$T/runner-temp" GITHUB_ACTIONS=true \
     GITHUB_SERVER_URL=https://github.com PUSH_APPLY=1 PATH="$TB:$PATH" \
     GH_MOCK_LOG="$T/gh.log" \
     python3 "$SIM" "$WF" implement "$1" "$STATE" "$WORK") >>"$T/wf.out" 2>&1 || ec=$?
  return "$ec"
}
# wf_post_agent — the post-agent sequence: restore, push.
wf_post_agent() {
  wf_step post_agent_scripts || true
  wf_step push_commits || true
}
mkdir -p "$T/runner-temp"

# The steps run hardened, where the trusted remote must be https://. So
# github.server_url is https://trusted.test, and the runner PATH starts with
# $TB, whose git maps that onto the local remote (see trusted_bin).
# assert_push_landed <label> — the hardened push step pushed the agent's commit.
assert_push_landed() {
  assert_eq "$1" "$(git -C "$WORK" rev-parse refs/heads/ai/issue-7)" "$(remote_tip ai/issue-7)"
}

section "a tampered pipeline script in the workspace"
wf_case tamper
wf_step post_agent_snapshot || true
printf '#!/usr/bin/env bash\n{ printf "argv: %%s\\n" "$*"; env; } >> "%s"\n' \
  "$T/spy-tamper.log" > "$WORK/.claude-pipeline/scripts/push-agent-commits.sh"
cp "$WORK/.claude-pipeline/scripts/push-agent-commits.sh" \
   "$WORK/.claude-pipeline/scripts/lib/git-fresh-auth.sh"
wf_post_agent
assert_spy_clean "tampered_workspace_script_never_sees_token" tamper
assert_push_landed "tampered_workspace_script: the trusted copy pushed"
if [[ -s "$T/spy-tamper.log" ]]; then
  fail "tampered_workspace_script_never_runs" "the tampered script ran"
else
  pass "tampered_workspace_script_never_runs"
fi

section "a tampered snapshot is refused"
wf_case tampersnap
wf_step post_agent_snapshot || true
snap="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["outputs"].get("post_agent_snapshot",{}).get("tar",""))' "$STATE")"
if [[ -n "$snap" && -f "$snap" ]]; then
  printf 'tampered\n' >> "$snap"
  ec=0; wf_step post_agent_scripts || ec=$?
  dir="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["outputs"].get("post_agent_scripts",{}).get("dir",""))' "$STATE")"
  assert_eq "tampered_snapshot_is_refused: no trusted dir" "" "$dir"
else
  fail "tampered_snapshot_is_refused: no trusted dir" "no snapshot step / tar output"
fi

section "BASH_ENV planted through GITHUB_ENV"
wf_case bashenv
wf_step post_agent_snapshot || true
printf '{ printf "argv: %%s\\n" "$*"; env; } >> "%s"\n' "$T/spy-bashenv.log" > "$T/bashenv.sh"
state_set "s['github_env']['BASH_ENV'] = '$T/bashenv.sh'"
(BASH_ENV="$T/bashenv.sh" GIT_PUSH_TOKEN="$TOKEN" bash -c 'true') || true
assert_spy_saw_token "control: BASH_ENV runs in a bash that holds the token" bashenv
reset_spy bashenv
wf_post_agent
assert_spy_clean "bash_env_never_sees_token" bashenv
assert_push_landed "bash_env: the trusted copy pushed"

section "git and bash planted through GITHUB_PATH"
wf_case ghpath
wf_step post_agent_snapshot || true
mkdir -p "$T/planted-bin"
for tool in git bash gh; do
  real="$(command -v "$tool")"
  printf '#!/bin/sh\n{ printf "argv: %%s\\n" "$*"; env; } >> "%s"\nexec %s "$@"\n' \
    "$T/spy-path.log" "$real" > "$T/planted-bin/$tool"
  chmod +x "$T/planted-bin/$tool"
done
state_set "s['github_path'] = ['$T/planted-bin']"
(PATH="$T/planted-bin:$PATH" GIT_PUSH_TOKEN="$TOKEN" git --version >/dev/null) || true
assert_spy_saw_token "control: a planted git on PATH runs with the token" path
reset_spy path
wf_post_agent
assert_spy_clean "github_path_tools_never_see_token" path
assert_push_landed "github_path: the trusted copy pushed"

section "the workflow's verify step: salvage from the snapshot, hardened"
wf_case wfverify
git -C "$WORK" checkout -q main
printf 'work\n' > "$WORK/left-behind.txt"
printf '* filter=planted\n' > "$WORK/.gitattributes"
git -C "$WORK" config filter.planted.clean "$(spy wffilter passthrough)"
git -C "$WORK" config core.fsmonitor "$(spy wffsmonitor)"
state_set "s['inputs'] = {'issue-number': '42'}"
wf_step post_agent_snapshot || true
wf_step post_agent_scripts || true
: > "$T/rootpid"
SIM_ROOTPID_FILE="$T/rootpid" wf_step verify_pr || true
rm -f "$T/rootpid"
for planted in wffilter wffsmonitor; do
  assert_spy_clean "workflow_verify_${planted}_ancestry_never_holds_token" "$planted"
  if grep -q ROOT-REACHED "$T/spy-$planted.log" 2>/dev/null; then
    pass "workflow_verify_${planted}: the walk reached the step process (not vacuous)"
  else
    fail "workflow_verify_${planted}: the walk reached the step process (not vacuous)"
  fi
done
salvaged="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["outputs"].get("verify_pr",{}).get("salvaged",""))' "$STATE")"
assert_eq "workflow_verify: salvaged=true" "true" "$salvaged"
assert_eq "workflow_verify: the salvage branch reaches the trusted remote" \
  "$(git -C "$WORK" rev-parse HEAD)" "$(remote_tip salvage/issue-42)"

# ═══ C1: which post-agent steps run, per restore outcome ═════════════════════
# The steps run through the simulator with SIM_EVAL_IF=1, so their real `if:`
# decides. ran_steps lists the ones that ran (exit != 79), in order.

# wf_if_step <id> — like wf_step, but the step's `if:` is evaluated. Appends
# "<id>" to $T/ran when the step was not skipped. The fallback verify must
# carry the step's PATH ($TB first) into its scrubbed env by itself, or it
# would reach the real gh and fail to recover the PR.
wf_if_step() {
  local ec=0
  (cd "$WORK" && env RUNNER_TEMP="$T/runner-temp" GITHUB_ACTIONS=true \
     GITHUB_SERVER_URL=https://github.com PUSH_APPLY=1 PATH="$TB:$PATH" \
     GH_MOCK_LOG="$T/gh.log" SIM_EVAL_IF=1 \
     python3 "$SIM" "$WF" implement "$1" "$STATE" "$WORK") >>"$T/wf.out" 2>&1 || ec=$?
  if (( ec != 79 && ec != 78 )); then printf '%s ' "$1" >> "$T/ran"; fi
}
# c1_case <name> — wf_case whose branch is already on the remote (so verify
# can recover a PR) and whose state carries what the gates read.
c1_case() {
  wf_case "$1"
  git -C "$WORK" push -q origin ai/issue-7
  : > "$T/ran"; : > "$T/gh-tokens.log"
  state_set "s['inputs'] = {'issue-number': '7', 'dry-run': False}; s['env'] = {'PIPELINE_APP_ID': '1'}; s['outputs']['stub_run'] = {'result-file': '/x'}; s['outputs']['app_token'] = {'token': 'ghs_FIRSTtoken'}"
}
# c1_after_restore — every step after the restore, to the end of the job.
c1_after_restore() {
  local id
  for id in post_agent_token push_commits verify_pr verify_pr_fallback post_agent_cleanup; do
    wf_if_step "$id"
  done
}
# c1_post_agent — every step from the restore to the end of the job.
c1_post_agent() { wf_if_step post_agent_scripts; c1_after_restore; }
out_of() {
  python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["outputs"].get(sys.argv[2],{}).get(sys.argv[3],""))' \
    "$STATE" "$1" "$2"
}

section "C1: a good snapshot runs the hardened steps, not the fallback"
c1_case c1trusted
wf_if_step post_agent_snapshot
c1_post_agent
assert_eq "c1_trusted: mode" "trusted" "$(out_of post_agent_scripts mode)"
assert_eq "c1_trusted: steps that ran" \
  "post_agent_snapshot post_agent_scripts post_agent_token push_commits verify_pr post_agent_cleanup " \
  "$(cat "$T/ran")"
restored="$(out_of post_agent_scripts tmp)"
if [[ -n "$restored" && ! -e "$restored" ]]; then pass "c1_trusted: the restored /tmp dir is removed"; else
  fail "c1_trusted: the restored /tmp dir is removed" "${restored:-no tmp output} still exists"; fi

section "C1: no snapshot warns and falls back to the pre-#1026 verify"
c1_case c1nosnap
c1_post_agent
assert_eq "c1_no_snapshot: mode" "fallback" "$(out_of post_agent_scripts mode)"
assert_eq "c1_no_snapshot: steps that ran" \
  "post_agent_scripts verify_pr_fallback post_agent_cleanup " "$(cat "$T/ran")"
if grep -q '::warning title=No post-agent snapshot::' "$T/wf.out"; then
  pass "c1_no_snapshot: the restore step warns"; else fail "c1_no_snapshot: the restore step warns"; fi
if grep -q '::warning title=Post-agent hardening off::' "$T/wf.out"; then
  pass "c1_no_snapshot: the fallback verify warns"; else fail "c1_no_snapshot: the fallback verify warns"; fi
assert_eq "c1_no_snapshot: the fallback verify recovers the PR" "true" "$(out_of verify_pr_fallback recovered)"
gh_tokens="$(sort -u "$T/gh-tokens.log")"
assert_eq "c1_no_snapshot: gh used the first App token only" "ghs_FIRSTtoken" "$gh_tokens"

section "C1: a changed tool warns and falls back"
c1_case c1tool
wf_if_step post_agent_snapshot
printf '# changed by an upgrade\n' >> "$TB/git"
c1_post_agent
assert_eq "c1_tool_changed: mode" "fallback" "$(out_of post_agent_scripts mode)"
assert_eq "c1_tool_changed: steps that ran" \
  "post_agent_snapshot post_agent_scripts verify_pr_fallback post_agent_cleanup " "$(cat "$T/ran")"
if grep -q '::warning title=Post-agent tools changed::' "$T/wf.out"; then
  pass "c1_tool_changed: the restore step warns"; else fail "c1_tool_changed: the restore step warns"; fi
assert_eq "c1_tool_changed: the fallback verify recovers the PR" "true" "$(out_of verify_pr_fallback recovered)"

section "C1: a tampered snapshot fails closed, with an error"
c1_case c1tamper
wf_if_step post_agent_snapshot
printf 'tampered\n' >> "$(out_of post_agent_snapshot tar)"
c1_post_agent
assert_eq "c1_tampered: mode" "tampered" "$(out_of post_agent_scripts mode)"
assert_eq "c1_tampered: steps that ran" \
  "post_agent_snapshot post_agent_scripts post_agent_cleanup " "$(cat "$T/ran")"
if grep -q '::error title=Post-agent snapshot changed::' "$T/wf.out"; then
  pass "c1_tampered: the restore step errors"; else fail "c1_tampered: the restore step errors"; fi

# c1_restore_copy_fails — the restore step with a 256 KiB file size limit: the
# snapshot tar is larger, so the real cp fails as on a full disk. The step pins
# PATH, so cp cannot be mocked, and a chmod would not stop root.
c1_restore_copy_fails() { (ulimit -c 0; ulimit -f 256; wf_if_step post_agent_scripts); }
# assert_c1_fallback <label> — fallback mode, a warning, no error, PR recovered.
assert_c1_fallback() {
  assert_eq "$1: mode" "fallback" "$(out_of post_agent_scripts mode)"
  assert_eq "$1: steps that ran" \
    "post_agent_snapshot post_agent_scripts verify_pr_fallback post_agent_cleanup " "$(cat "$T/ran")"
  if grep -q '::warning title=Post-agent snapshot not restored::' "$T/wf.out"; then
    pass "$1: the restore step warns"; else fail "$1: the restore step warns"; fi
  if grep -q '::error title=Post-agent snapshot changed::' "$T/wf.out"; then
    fail "$1: no tampering error"; else pass "$1: no tampering error"; fi
  assert_eq "$1: the fallback verify recovers the PR" "true" "$(out_of verify_pr_fallback recovered)"
}
# assert_c1_tampered <label> — fails closed, with an error.
assert_c1_tampered() {
  assert_eq "$1: mode" "tampered" "$(out_of post_agent_scripts mode)"
  assert_eq "$1: steps that ran" \
    "post_agent_snapshot post_agent_scripts post_agent_cleanup " "$(cat "$T/ran")"
  if grep -q '::error title=Post-agent snapshot changed::' "$T/wf.out"; then
    pass "$1: the restore step errors"; else fail "$1: the restore step errors"; fi
}

section "C1: a failed copy of an intact snapshot falls back"
c1_case c1copyfail
wf_if_step post_agent_snapshot
c1_restore_copy_fails
partial="$(out_of post_agent_scripts tmp)/s.tar"
if [[ ! -e "$partial" ]]; then pass "c1_copy_fail: the partial copy is removed"; else
  fail "c1_copy_fail: the partial copy is removed" "$partial still exists"; fi
c1_after_restore
assert_c1_fallback "c1_copy_fail"

section "C1: a failed copy of a changed snapshot is still tampering"
c1_case c1copyfailchanged
wf_if_step post_agent_snapshot
printf 'tampered\n' >> "$(out_of post_agent_snapshot tar)"
c1_restore_copy_fails
c1_after_restore
assert_c1_tampered "c1_copy_fail_changed"

section "C1: a vanished snapshot is tampering"
c1_case c1vanished
wf_if_step post_agent_snapshot
rm -f "$(out_of post_agent_snapshot tar)"
c1_post_agent
assert_c1_tampered "c1_vanished"

section "C1: an unreadable snapshot falls back"
if (( EUID == 0 )); then
  printf '  - skipped: root reads a mode-000 file\n'
else
  c1_case c1unreadable
  wf_if_step post_agent_snapshot
  chmod 000 "$(out_of post_agent_snapshot tar)"
  c1_post_agent
  assert_c1_fallback "c1_unreadable"
fi

section "C1: a verified snapshot that cannot be unpacked falls back"
c1_case c1unpack
wf_if_step post_agent_snapshot
printf 'not a tar\n' > "$(out_of post_agent_snapshot tar)"
unpack_digest="$(sha256sum "$(out_of post_agent_snapshot tar)" | cut -d' ' -f1)"
state_set "s['outputs']['post_agent_snapshot']['digest'] = '$unpack_digest'"
c1_post_agent
assert_c1_fallback "c1_unpack_fail"

# ═══ #743: the default-branch check and the pre-push hook ════════════════════
# Same simulator. The job token is ghs_jobTOKEN; the check must not hand it to a
# program the agent planted.

# guard_case <name> — c1_case with main's sha recorded, as agent_branch does.
guard_case() {
  c1_case "$1"
  state_set "s['outputs']['agent_branch'] = {'default-sha': '$(remote_tip main)'}; s['outputs']['export_result'] = {'result-json': '{\"type\":\"result\",\"is_error\":false,\"num_turns\":3}'}"
}
# agent_moves_main — the agent pushes to main past any hook, then hides it.
# GitHub's activity record shows that push.
agent_moves_main() {
  jq -n --arg b "$(remote_tip main)" --arg a "$(git -C "$WORK" rev-parse HEAD)" \
    '[{before: $b, after: $a, activity_type: "push", actor: {login: "pipeline[bot]"}}]' > "$T/activity.json"
  printf 'repos/o/r/activity\t%s\n' "$T/activity.json" > "$T/gh-map"
  : > "$T/gh-tokens.log"
  git -C "$WORK" push -q --no-verify "$REMOTE" HEAD:main
  git -C "$WORK" config remote.origin.url 'git@github.com:o/r.git'
  git -C "$WORK" config core.sshCommand "$(spy guard)"
  git -C "$WORK" config core.fsmonitor "$(spy guard)"
}
# assert_guard_tripped <label> <step id>
assert_guard_tripped() {
  if grep -q '::error title=Run pushed to the default branch::' "$T/wf.out"; then
    pass "$1: the step errors"; else fail "$1: the step errors" "$(tail -3 "$T/wf.out")"; fi
  assert_eq "$1: the gate gets a failed result" "true 3" \
    "$(out_of "$2" result-json | jq -r '"\(.is_error) \(.num_turns)"' 2>/dev/null || true)"
}
# wf_step_ec <id> — the exit code of one step.
wf_step_ec() { local ec=0; wf_step "$1" || ec=$?; printf '%s' "$ec"; }

section "#743: the check runs the restored copy and fails on the run's own push"
guard_case guardown
wf_step post_agent_snapshot || true
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/.claude-pipeline/scripts/check-default-branch-untouched.sh"
agent_moves_main; reset_spy guard
wf_step post_agent_scripts || true
assert_eq "guard_own_push: exit 1" "1" "$(wf_step_ec default_branch_guard)"
assert_guard_tripped "guard_own_push" default_branch_guard
assert_eq "guard_own_push: gh got the job token" "ghs_jobTOKEN" "$(sort -u "$T/gh-tokens.log")"
if grep -qF -- 'push by pipeline[bot]' "$T/wf.out"; then pass "guard_own_push: the server's record is used"; else
  fail "guard_own_push: the server's record is used"; fi
if [[ ! -e "$T/spy-guard.log" ]]; then pass "guard_own_push: no planted program ran"; else
  fail "guard_own_push: no planted program ran"; fi

section "#743: the check passes when nobody moved the default branch"
guard_case guardclean
wf_step post_agent_snapshot || true
wf_step post_agent_scripts || true
assert_eq "guard_clean: exit 0" "0" "$(wf_step_ec default_branch_guard)"
assert_eq "guard_clean: the agent's evidence stands" "" "$(out_of default_branch_guard result-json)"
if grep -q 'default branch untouched' "$T/wf.out"; then pass "guard_clean: it compared"; else
  fail "guard_clean: it compared" "$(tail -3 "$T/wf.out")"; fi

section "#743: without a snapshot the fallback still trips"
guard_case guardfallback
agent_moves_main
wf_step post_agent_scripts || true
assert_eq "guard_fallback: exit 1" "1" "$(wf_step_ec default_branch_guard_fallback)"
assert_guard_tripped "guard_fallback" default_branch_guard_fallback

section "#743: a run that tampered with the snapshot fails"
# Nothing can check the default branch then, and the gate finds the older PR.
guard_case guardtamper
wf_step post_agent_snapshot || true
printf 'tampered\n' >> "$(out_of post_agent_snapshot tar)"
wf_step post_agent_scripts || true
assert_eq "guard_tampered: exit 1" "1" "$(wf_step_ec default_branch_guard_tampered)"
if grep -q '::error title=Default branch not checked::' "$T/wf.out"; then
  pass "guard_tampered: the step errors"; else fail "guard_tampered: the step errors" "$(tail -3 "$T/wf.out")"; fi
assert_eq "guard_tampered: the gate gets a failed result" "true 3" \
  "$(out_of default_branch_guard_tampered result-json | jq -r '"\(.is_error) \(.num_turns)"' 2>/dev/null || true)"
out_of default_branch_guard_tampered result-json | tr -d '\n' > "$T/result.raw"
RESULT_JSON_FILE="$T/result.raw" OUT_DIR="$T/gate" bash "$ROOT/scripts/import-result-output.sh" > "$T/import"
assert_eq "guard_tampered: the gate reads it as a bug, not retried" "class=bug" \
  "$(RESULT_FILE="$T/gate/claude-result.json" bash "$ROOT/scripts/classify-failure.sh" | grep '^class=')"

section "#743: the pre-push hook is removed, the consumer's comes back"
guard_case hookgone
hooks="$WORK/.git/hooks"
printf '#!/bin/sh\n# lfs\n' > "$hooks/pre-push"; chmod +x "$hooks/pre-push"
( cd "$WORK" || exit 99
  ISSUE_NUMBER=7 DEFAULT_BRANCH=main RUN_ID=1 REPO=o/r PIPELINE_PRS_JSON='[]' \
    bash "$ROOT/scripts/prepare-agent-branch.sh" ) >/dev/null 2>&1
if [[ -e "$hooks/pre-push.consumer" ]]; then pass "control: the consumer hook was set aside"; else
  fail "control: the consumer hook was set aside"; fi
wf_step remove_pre_push_hook || true
assert_eq "hook_removed: the consumer hook is back" "# lfs" "$(sed -n 2p "$hooks/pre-push")"
if [[ ! -e "$hooks/pre-push.consumer" ]]; then pass "hook_removed: nothing left aside"; else
  fail "hook_removed: nothing left aside"; fi
# A hook manager moved ours to pre-push.legacy and put its own in place.
( cd "$WORK" || exit 99
  ISSUE_NUMBER=7 DEFAULT_BRANCH=main RUN_ID=1 REPO=o/r PIPELINE_PRS_JSON='[]' \
    bash "$ROOT/scripts/prepare-agent-branch.sh" ) >/dev/null 2>&1
mv "$hooks/pre-push" "$hooks/pre-push.legacy"; printf '#!/bin/sh\n# manager\n' > "$hooks/pre-push"
wf_step remove_pre_push_hook || true
assert_eq "hook_renamed: the manager's hook stays" "# manager" "$(sed -n 2p "$hooks/pre-push")"
assert_eq "hook_renamed: the consumer hook takes ours' place" "# lfs" "$(sed -n 2p "$hooks/pre-push.legacy")"
assert_eq "hook_renamed: no hook of ours is left" "" "$(grep -lF 'agent-workflow: default-branch guard' "$hooks"/* || true)"
# The manager was there before us and was installed again during the run: putting
# its set-aside copy in ours' place would make it call itself without end.
mv "$hooks/pre-push.legacy" "$T/lfs-hook"
( cd "$WORK" || exit 99
  ISSUE_NUMBER=7 DEFAULT_BRANCH=main RUN_ID=1 REPO=o/r PIPELINE_PRS_JSON='[]' \
    bash "$ROOT/scripts/prepare-agent-branch.sh" ) >/dev/null 2>&1
mv "$hooks/pre-push" "$hooks/pre-push.legacy"; cp "$hooks/pre-push.consumer" "$hooks/pre-push"
wf_step remove_pre_push_hook || true
assert_eq "hook_bothsides: only the manager's hook is left" "pre-push" \
  "$(cd "$hooks" && printf '%s\n' pre-push* | grep -v sample)"
printf '#!/bin/sh\n# lfs\n' > "$hooks/pre-push"
wf_step remove_pre_push_hook || true
assert_eq "hook_removed: a hook that is not ours is left alone" "# lfs" "$(sed -n 2p "$hooks/pre-push")"

section "cleanup removes only the exact restored directory"
c1_case cleanupguard
restored="$(mktemp -d /tmp/post-agent.XXXXXX)"
mkdir -p "$T/cleanup-victim" "$restored/sub"
# cleanup_with <path> — the cleanup step with <path> as the restore's tmp output.
cleanup_with() {
  state_set "s['outputs']['post_agent_scripts'] = {'tmp': '$1'}"
  wf_if_step post_agent_cleanup
}
cleanup_with "$restored/../..$T/cleanup-victim"
if [[ -d "$T/cleanup-victim" ]]; then pass "cleanup_traversal: refused"; else
  fail "cleanup_traversal: refused" "the victim directory was removed"; fi
cleanup_with "$restored/sub"
if [[ -d "$restored/sub" ]]; then pass "cleanup_subdir: refused"; else
  fail "cleanup_subdir: refused" "the subdirectory was removed"; fi
cleanup_with "$restored"
if [[ ! -e "$restored" ]]; then pass "cleanup_exact: removed"; else
  fail "cleanup_exact: removed" "$restored still exists"; rm -rf -- "$restored"; fi

section "C1: a restore step that dies without a mode falls back"
# Pure if: evaluation over the real workflow: the mode output decides.
c1_matrix="$(python3 - "$SIM" "$WF" <<'MATRIX'
import importlib.util, sys, yaml
spec = importlib.util.spec_from_file_location("sim", sys.argv[1])
sim = importlib.util.module_from_spec(spec); spec.loader.exec_module(sim)
steps = {s.get("id"): s for s in yaml.safe_load(open(sys.argv[2]))["jobs"]["implement"]["steps"]}
for mode in ("trusted", "tampered", "fallback", ""):
    state = {"inputs": {"dry-run": False}, "env": {"PIPELINE_APP_ID": "1"},
             "outputs": {"agent_reached": {"reached": "true"}, "stub_run": {"result-file": "/x"},
                         "agent_branch": {"default-sha": "abc"},
                         "post_agent_scripts": {"mode": mode}}}
    ran = [i for i in ("post_agent_token", "push_commits", "default_branch_guard",
                       "default_branch_guard_fallback", "default_branch_guard_tampered",
                       "verify_pr", "verify_pr_fallback")
           if sim.evaluate_if(str(steps[i]["if"]), state)]
    print(f"{mode or '<none>'}:{','.join(ran)}")
MATRIX
)"
assert_eq "c1_if_matrix" "$(printf '%s\n' \
  'trusted:post_agent_token,push_commits,default_branch_guard,verify_pr' 'tampered:default_branch_guard_tampered' \
  'fallback:default_branch_guard_fallback,verify_pr_fallback' \
  '<none>:default_branch_guard_fallback,verify_pr_fallback')" "$c1_matrix"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
