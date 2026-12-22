# Claude token subprocess scrub (#835) Implementation Plan

> **LOCAL ONLY.** Tasks 3 and 4 edit `.github/workflows/agent-implement.yml` and
> `.github/workflows/agent-review.yml`. The pipeline's App token cannot push workflow
> files (#469, #646), so implement this plan in a local session and open the PR by
> hand. Do not dispatch it with `ai-implement`.

**Goal:** Agent subprocesses (the Bash tool, hooks) of every Claude step on the GitHub
path no longer see `CLAUDE_CODE_OAUTH_TOKEN` (or the `_TEAM` / `_PERSONAL` secret
behind it) or `ANTHROPIC_API_KEY`. `gh` and `git push` keep working.

**Architecture:** Set `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'` in the `env:` of the
seven Claude steps. Add a best-effort `Set up subprocess isolation` step (new script)
before them in each of the four jobs: it installs bubblewrap so the CLI can add
PID-namespace isolation on GitHub-hosted runners, and on self-hosted runners only
warns. A PyYAML structural test pins both.

**Tech Stack:** Bash, GitHub Actions YAML, Python 3 + PyYAML (already used by
`tests/run-api-key-billing-tests.sh`), `tests/run-all.sh` auto-discovery.

**Spec:** `docs/ai-notes/specs/2026-12-19-agent-secret-and-comment-hardening-design.md`

**Global Constraints:**
- Do not change the comment filter in `scripts/build-agent-prompt.sh` (shipped by #468).
- Do not touch the opencode / `OPENROUTER_API_KEY` delivery (#1007).
- Do not put the scrub into `scripts/lib/agent-cmd-*.sh`: the scrub forces permission
  mode `default`, and `agent-cmd-claude-implement.sh` (Azure DevOps) relies on
  `bypassPermissions`.
- Do not bump the Claude CLI (2.1.270) or the base-action SHA in this change.
- The setup script never fails the job, and never changes a kernel setting on a
  self-hosted runner.
- Every script: `set -euo pipefail` + `IFS=$'\n\t'`; `shellcheck -x` and
  `actionlint` clean.

---

### Task 1: `setup-subprocess-isolation.sh` with Layer-1 tests

**Files:** `scripts/setup-subprocess-isolation.sh`, `tests/run-setup-subprocess-isolation-tests.sh`

- Create: `scripts/setup-subprocess-isolation.sh`
- Test: `tests/run-setup-subprocess-isolation-tests.sh`

- [ ] **Step 1: Write the failing test.** Create `tests/run-setup-subprocess-isolation-tests.sh`:

```bash
#!/usr/bin/env bash
#
# run-setup-subprocess-isolation-tests.sh — Layer-1 tests for
# scripts/setup-subprocess-isolation.sh (#835). Every external command is a mock
# on a PATH that holds nothing else, so a missing mock reads as "not installed".
#
# Usage: tests/run-setup-subprocess-isolation-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/setup-subprocess-isolation.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }
assert_contains()     { [[ "$1" == *"$2"* ]] && pass "$3" || fail "$3" "missing: $2"$'\n'"got: $1"; }
assert_not_contains() { [[ "$1" != *"$2"* ]] && pass "$3" || fail "$3" "unexpected: $2"$'\n'"got: $1"; }

# make_bin <dir> <tool>... — mocks; each logs "<tool> <args>" to $CALLS.
make_bin() {
  local dir="$1"; shift
  mkdir -p "$dir"
  local tool
  for tool in "$@"; do
    case "$tool" in
      uname)   printf '#!%s\necho "${MOCK_UNAME:-Linux}"\n' "$BASH" > "$dir/uname" ;;
      sudo)    printf '#!%s\necho "sudo $*" >> "$CALLS"\nexec "$@"\n' "$BASH" > "$dir/sudo" ;;
      apt-get) printf '#!%s\necho "apt-get $*" >> "$CALLS"\nexit "${MOCK_APT_RC:-0}"\n' "$BASH" > "$dir/apt-get" ;;
      *)       printf '#!%s\necho "%s $*" >> "$CALLS"\n' "$BASH" "$tool" > "$dir/$tool" ;;
    esac
    chmod +x "$dir/$tool"
  done
}

# run_case <name> <runner-environment> <tools...> — prints stdout+stderr, then
# "rc=<n>", then the call log.
run_case() {
  local name="$1" runner_env="$2"; shift 2
  local bin="$T/$name/bin"; export CALLS="$T/$name/calls"
  make_bin "$bin" uname sleep "$@"
  : > "$CALLS"
  local out rc=0
  out="$(env -i PATH="$bin" CALLS="$CALLS" RUNNER_ENVIRONMENT="$runner_env" \
           USERNS_SYSCTL="${USERNS_SYSCTL:-$T/no-such-sysctl}" \
           MOCK_UNAME="${MOCK_UNAME:-Linux}" MOCK_APT_RC="${MOCK_APT_RC:-0}" \
           ${SCRUB+CLAUDE_CODE_SUBPROCESS_ENV_SCRUB="$SCRUB"} \
           "$BASH" "$SCRIPT" 2>&1)" || rc=$?
  printf '%s\nrc=%s\n%s\n' "$out" "$rc" "$(cat "$CALLS")"
}

touch "$T/sysctl-present"

printf 'opt-out\n'
out="$(SCRUB=0 run_case optout github-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                       "opt-out exits 0"
assert_contains     "$out" "opted out"                  "opt-out says so"
assert_not_contains "$out" "apt-get install"            "opt-out installs nothing"

printf 'non-Linux\n'
out="$(MOCK_UNAME=Darwin run_case darwin github-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                       "non-Linux exits 0"
assert_not_contains "$out" "apt-get"                    "non-Linux installs nothing"

printf 'hosted\n'
out="$(USERNS_SYSCTL="$T/sysctl-present" run_case hosted github-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                                                  "hosted exits 0"
assert_contains     "$out" "apt-get install -y --no-install-recommends bubblewrap socat" "hosted installs bubblewrap + socat"
assert_contains     "$out" "sysctl -w kernel.apparmor_restrict_unprivileged_userns=0"    "hosted lifts the AppArmor userns limit"

printf 'hosted, no AppArmor sysctl\n'
out="$(run_case hosted-nosysctl github-hosted sudo apt-get sysctl)"
assert_not_contains "$out" "sysctl -w"                  "no sysctl file → sysctl not called"

printf 'hosted, install fails\n'
out="$(MOCK_APT_RC=100 USERNS_SYSCTL="$T/sysctl-present" run_case hosted-fail github-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                       "failed install still exits 0"
assert_contains     "$out" "::warning::"                "failed install warns"
assert_not_contains "$out" "sysctl -w"                  "failed install skips the sysctl"

printf 'hosted, no sudo\n'
out="$(run_case hosted-nosudo github-hosted apt-get)"
assert_contains     "$out" "rc=0"                       "no sudo exits 0"
assert_contains     "$out" "::warning::"                "no sudo warns"

printf 'self-hosted, bwrap missing\n'
out="$(USERNS_SYSCTL="$T/sysctl-present" run_case self-nobwrap self-hosted sudo apt-get sysctl)"
assert_contains     "$out" "rc=0"                       "self-hosted exits 0"
assert_not_contains "$out" "apt-get"                    "self-hosted installs nothing"
assert_not_contains "$out" "sysctl"                     "self-hosted changes no kernel setting"
assert_contains     "$out" "::warning::"                "self-hosted without bwrap warns"
assert_contains     "$out" "RUNNER-REQUIREMENTS.md"     "warning points at the runner contract"

printf 'self-hosted, bwrap present\n'
out="$(run_case self-bwrap self-hosted bwrap)"
assert_contains     "$out" "rc=0"                       "self-hosted with bwrap exits 0"
assert_not_contains "$out" "::warning::"                "self-hosted with bwrap does not warn"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
```

- [ ] **Step 2: Run it — expect failure** (script missing):
  `bash tests/run-setup-subprocess-isolation-tests.sh` → non-zero, `✗` lines.

- [ ] **Step 3: Implement** `scripts/setup-subprocess-isolation.sh`:

```bash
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
    sleep "${RETRY_SLEEP:-5}"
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
```

- [ ] **Step 4: Run the test — expect pass**, then `shellcheck -x` both files.
- [ ] **Step 5: Commit** `feat(pipeline): add best-effort subprocess isolation setup (#835)`.

### Task 2: Structural guard (failing first)

**Files:** `tests/run-subprocess-env-scrub-tests.sh`

- Test: `tests/run-subprocess-env-scrub-tests.sh`

- [ ] **Step 1: Write the test.** Create `tests/run-subprocess-env-scrub-tests.sh`:

```bash
#!/usr/bin/env bash
#
# run-subprocess-env-scrub-tests.sh — structural guard for #835: every step that
# hands a Claude credential to an agent sets CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=1
# and runs after its job's "Set up subprocess isolation" step.
#
# A credential step is one whose env: carries CLAUDE_CODE_OAUTH_TOKEN or
# ANTHROPIC_API_KEY, or whose with: carries claude_code_oauth_token. "Detect API
# key" is exempt: it only tests whether the key is set and runs no agent.
#
# Each rule is also driven against a mutated copy, asserting the delta, so a
# guard that stops looking fails here instead of passing silently.
#
# Usage: tests/run-subprocess-env-scrub-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMPL="$ROOT/.github/workflows/agent-implement.yml"
REVIEW="$ROOT/.github/workflows/agent-review.yml"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }

# check <implement.yml> <review.yml> — one problem per line, empty when clean.
check() {
  python3 - "$1" "$2" <<'PY'
import sys, yaml
SETUP = "Set up subprocess isolation"
EXEMPT = {"Detect API key"}
EXPECTED = 7
problems, found = [], 0
for path in sys.argv[1:]:
    label = path.rsplit("/", 1)[-1]
    for job_name, job in (yaml.safe_load(open(path)).get("jobs") or {}).items():
        seen_setup = False
        for step in job.get("steps") or []:
            name = step.get("name", "")
            if name == SETUP:
                seen_setup = True
                continue
            env, with_ = step.get("env") or {}, step.get("with") or {}
            carries = ("CLAUDE_CODE_OAUTH_TOKEN" in env or "ANTHROPIC_API_KEY" in env
                       or "claude_code_oauth_token" in with_)
            if not carries or name in EXEMPT:
                continue
            found += 1
            where = f"{label}:{job_name}:{name}"
            if str(env.get("CLAUDE_CODE_SUBPROCESS_ENV_SCRUB")) != "1":
                problems.append(f"{where}: missing CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'")
            if not seen_setup:
                problems.append(f"{where}: no '{SETUP}' step before it in its job")
if found < EXPECTED:
    problems.append(f"found {found} Claude credential steps, expected {EXPECTED}")
print("\n".join(problems))
PY
}

printf 'current workflows\n'
base="$(check "$IMPL" "$REVIEW")"
[[ -z "$base" ]] && pass "every Claude step is scrubbed and isolated" || fail "every Claude step is scrubbed and isolated" "$base"

# mutate <file> <python-expr-on-text> → path of the mutated copy
mutate() {
  local src="$1" out="$T/$(basename "$1").$RANDOM"
  python3 -c 'import sys; t=open(sys.argv[1]).read(); exec(sys.argv[3]); open(sys.argv[2],"w").write(t)' "$src" "$out" "$2"
  printf '%s' "$out"
}
expect_delta() {  # <name> <mutated-report> <needle>
  if [[ "$base" != *"$3"* && "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "needle: $3"$'\n'"report: $2"; fi
}

printf 'mutations\n'
m="$(mutate "$REVIEW" "t=t.replace(\"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'\", \"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '0'\", 1)")"
expect_delta "scrub set to 0 on the review step is caught" "$(check "$IMPL" "$m")" "agent-review.yml:review:Run agent review: missing CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"

m="$(mutate "$IMPL" "t=t.replace('- name: Set up subprocess isolation', '- name: Something else', 1)")"
expect_delta "a missing setup step in implement is caught" "$(check "$m" "$REVIEW")" "implement:Run Claude Code: no 'Set up subprocess isolation'"

m="$(mutate "$IMPL" "import re; t=re.sub(r\"\\n\\s*CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'\", '', t)")"
expect_delta "scrub removed from every implement step is caught" "$(check "$m" "$REVIEW")" "Self-fix loop (human-merge optional self-fix pass): missing CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"

m="$(mutate "$IMPL" "t=t.replace('claude_code_oauth_token:', 'oauth_renamed:', 1).replace('CLAUDE_CODE_OAUTH_TOKEN: \${{', 'RENAMED_TOKEN: \${{')")"
expect_delta "a guard that finds too few steps fails" "$(check "$m" "$REVIEW")" "expected 7"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
```

- [ ] **Step 2: Run it — expect failure** on the current workflows: the baseline
  assertion lists seven `missing CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` and seven
  `no 'Set up subprocess isolation'` problems. (The mutation assertions may also fail
  until Tasks 3–4 land; that is expected.)
- [ ] **Step 3: Commit** `test(pipeline): guard the Claude subprocess env scrub (#835)`.

### Task 3: `agent-implement.yml` — scrub + setup step (LOCAL)

**Files:** `.github/workflows/agent-implement.yml`

- Modify: `.github/workflows/agent-implement.yml`

- [ ] **Step 1: implement job.** Directly after the `Detect API key` step, insert:

```yaml
      - name: Set up subprocess isolation
        # #835: lets CLAUDE_CODE_SUBPROCESS_ENV_SCRUB (set on the run steps below)
        # add PID-namespace isolation, so agent subprocesses cannot read the
        # token from the parent's /proc/<pid>/environ. Best-effort, never fails.
        if: ${{ !inputs.stub-claude && steps.classify_agent.outputs.agent == 'claude' && steps.attempt_cap.outputs.proceed != 'false' && steps.pause_gate.outputs.paused != 'true' }}
        timeout-minutes: 5
        run: bash .claude-pipeline/scripts/setup-subprocess-isolation.sh
```

- [ ] **Step 2:** In `Run Claude Code`'s `env:` (next to `GH_TOKEN`), add:

```yaml
          # #835: strip the OAuth token from the agent's Bash/hook subprocesses.
          # Reaches the CLI the same way GH_TOKEN does. GH_TOKEN itself is not
          # scrubbed, so gh and git push keep working.
          CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'
```

- [ ] **Step 3:** Add `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'` (with a one-line `# #835`
  comment) to the `env:` of `Run Claude Agent SDK`, both `Run agent review` steps and
  both `Self-fix loop (…)` steps.
- [ ] **Step 4: ai_review_ai_merge and ai_review_human_merge.** Directly after each
  job's `Install Claude Code CLI` step, insert a `Set up subprocess isolation` step
  with `run: bash .claude-pipeline/scripts/setup-subprocess-isolation.sh`,
  `timeout-minutes: 5`, and **the same `if:` as that job's `Install Claude Code CLI`
  step**, copied verbatim.
- [ ] **Step 5:** `actionlint .github/workflows/agent-implement.yml`; then
  `bash tests/run-api-key-billing-tests.sh` and `bash tests/run-billing-label-workflow-tests.sh`
  (both must stay green).
- [ ] **Step 6: Commit** `fix(pipeline): scrub the Claude token from implement subprocesses (#835)`.

### Task 4: `agent-review.yml` — scrub + setup step (LOCAL)

**Files:** `.github/workflows/agent-review.yml`

- Modify: `.github/workflows/agent-review.yml`

- [ ] **Step 1:** In the `review` job, directly after `Install Claude Code CLI`, insert
  the `Set up subprocess isolation` step (same body as Task 3 Step 4, `if:` copied from
  this job's `Install Claude Code CLI`).
- [ ] **Step 2:** Add `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'` (with a `# #835` comment)
  to `Run agent review`'s `env:`.
- [ ] **Step 3:** `actionlint .github/workflows/agent-review.yml`; then
  `bash tests/run-subprocess-env-scrub-tests.sh` — **all assertions pass now**,
  mutations included; then `bash tests/run-all.sh`.
- [ ] **Step 4: Commit** `fix(pipeline): scrub the Claude token from review subprocesses (#835)`.

### Task 5: Document the OpenRouter constraint and the runner contract

**Files:** `docs/CONSUMER-SETUP.md`, `docs/RUNNER-REQUIREMENTS.md`

- Modify: `docs/CONSUMER-SETUP.md`
- Modify: `docs/RUNNER-REQUIREMENTS.md`

- [ ] **Step 1:** In `docs/CONSUMER-SETUP.md`, under the OpenRouter `### Security notes`,
  add a bullet:

```markdown
- **Only on the owner's personal-account repos.** opencode's shell tool can read
  `OPENROUTER_API_KEY`: the Claude subprocess scrub (#835) does not cover it, and
  isolating it is tracked in #1007. The key is a personal key, so repos of any other
  account must never be given `OPENROUTER_API_KEY` and must run `agent: claude`.
```

- [ ] **Step 2:** In `docs/RUNNER-REQUIREMENTS.md`, add `bubblewrap` (and `socat`) to
  the self-hosted toolchain list with one line: needed for PID-namespace isolation of
  Claude agent subprocesses (#835); without it `Set up subprocess isolation` warns and
  the scrub is env-only. If the runner allows it, also note that Ubuntu 24.04 needs
  `kernel.apparmor_restrict_unprivileged_userns=0` or bubblewrap's AppArmor profile —
  set by the runner provisioning, never by the pipeline.
- [ ] **Step 3: Commit** `docs(pipeline): state the OpenRouter key constraint and bubblewrap requirement (#835)`.

### Task 6: Sandbox verification (gate before release)

**Files:** none (verification only)

- [ ] **Step 1:** Point the sandbox consumer's stub at the PR branch ref and dispatch
  one small issue on a **GitHub-hosted** runner. Add a line to that issue's body
  instructing the agent to run, and paste the output into its PR description:

```bash
for v in CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY GH_TOKEN; do
  [[ -n "${!v:-}" ]] && echo "env $v PRESENT" || echo "env $v ABSENT"
  tr '\0' '\n' < "/proc/$PPID/environ" 2>/dev/null | grep -q "^$v=" \
    && echo "parent $v PRESENT" || echo "parent $v ABSENT"
done
```

- [ ] **Step 2:** Pass when `CLAUDE_CODE_OAUTH_TOKEN` and `ANTHROPIC_API_KEY` are ABSENT
  on both lines, `env GH_TOKEN` is PRESENT, the branch was pushed and the PR opened, and
  the `Set up subprocess isolation` log shows bubblewrap installed.
- [ ] **Step 3:** If git commands were refused (the 2.1.323 CLI bug), stop: do not
  remove the scrub. Open a follow-up issue to bump the base-action SHA,
  `scripts/install-claude-cli.sh` and its tests together, and link it here.

### Task 7: Release and move `v2`

**Files:** none (release flow — CHANGELOG is generated by git-cliff in the release PR)

- [ ] **Step 1:** After the PR merges, cut the release with the repo's release PR +
  tag-only push, and move `v2`. Check self-hosted consumers first: they will start
  seeing the bubblewrap warning until their runners have it.
