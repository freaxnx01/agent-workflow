# Windows Bootstrap Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `setup/bootstrap.sh` installs the whole operator console (commands, hooks, skills, partials) when run from Git Bash on Windows (#406).

**Architecture:** Three small, Linux-testable fixes for the three things that stop the bootstrap under Git for Windows: a `.gitattributes` that pins `*.sh` to LF, a guard in `bootstrap.sh` against an existing non-git directory at the clone path, and a non-fatal "no jq" path in `link-hooks.sh`. Plus a README note. One new test file drives all of it against a scratch `HOME`.

**Tech Stack:** bash 5, git, jq (optional at runtime after this change).

**Spec:** `docs/superpowers/specs/2026-12-18-windows-bootstrap-design.md`

### Global Constraints

- Never delete, move or rename a user directory automatically — the guard only reports and exits 1.
- `link-hooks.sh` without jq still copies the hook scripts but must not create or touch `~/.claude/settings.json`, and exits 0.
- Behaviour with jq present is unchanged: the existing `setup/bootstrap.sh` tests in `tests/run-script-tests.sh:5096-5156` must keep passing untouched.
- Test seam: `JQ` env var (default `jq`) in `link-hooks.sh`, like the `REPO_DIR` seam in `setup/link-commands.sh:32`. Every `jq` call in `link-hooks.sh` uses `"$JQ"`.
- New test file prelude: `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`; named `tests/run-*-tests.sh` so `tests/run-all.sh` discovers it; must pass `shellcheck -x -e SC1091`. No network: the guard test relies on the guard running before any `git clone`.
- Out of scope: a PowerShell bootstrap or hook (#145), shared WSL2/Windows checkout, the clone blocks inside the four `link-*.sh` scripts.

### Review Focus

- The guard firing on an **empty** existing directory (git clone accepts an empty dir — the guard must allow it) or on a real checkout.
- The guard running after the clone attempt instead of before it.
- A `jq` call in `link-hooks.sh` left on the bare `jq` name, so the seam does not cover it.
- The no-jq path still writing `settings.json` (e.g. the `printf '{}'` seed at `link-hooks.sh:82-84` running before the jq check).

---

### Task 1: Shell scripts are checked out with LF everywhere

**Files:** `.gitattributes`, `tests/run-windows-bootstrap-tests.sh`

- Create: `.gitattributes`
- Create: `tests/run-windows-bootstrap-tests.sh`

**Interfaces:**
- Consumes: nothing.
- Produces: `tests/run-windows-bootstrap-tests.sh` with helpers `assert_equals`, `assert_contains`, `assert_not_contains` and a final pass/fail summary (exit 0 all pass, 1 any failure); later tasks append sections to it.

- [ ] **Step 1: Write the failing test**

```bash
#!/usr/bin/env bash
# Layer-1 tests for running setup/bootstrap.sh from Git Bash on Windows (#406).
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PASS=0
FAIL=0

assert_equals() {
  if [[ "$1" == "$2" ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL: %s\n  expected: %s\n  actual:   %s\n' "$3" "$2" "$1"; fi
}
assert_contains() {
  if [[ "$1" == *"$2"* ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL: %s\n  missing: %s\n' "$3" "$2"; fi
}
assert_not_contains() {
  if [[ "$1" != *"$2"* ]]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); printf 'FAIL: %s\n  unexpected: %s\n' "$3" "$2"; fi
}

# --- .gitattributes: *.sh is LF regardless of core.autocrlf -----------------
for f in setup/bootstrap.sh setup/link-hooks.sh scripts/lib/detect-forge.sh hooks/handoff-resume.sh; do
  eol="$(git -C "$ROOT" check-attr eol -- "$f" | awk -F': ' '{print $3}')"
  assert_equals "$eol" "lf" "$f has eol=lf"
done

# (later tasks append sections above this line)

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[[ "$FAIL" -eq 0 ]]
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-windows-bootstrap-tests.sh`
Expected: FAIL — `eol` is `unspecified` for every file.

- [ ] **Step 3: Add `.gitattributes`**

```gitattributes
# Shell scripts must stay LF on every platform. Git for Windows defaults to
# core.autocrlf=true, and a CRLF checkout makes bash fail with $'\r' errors (#406).
*.sh text eol=lf
```

- [ ] **Step 4: Run the test again**

Run: `bash tests/run-windows-bootstrap-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add .gitattributes tests/run-windows-bootstrap-tests.sh
git commit -m "fix(setup): check out shell scripts with LF on every platform (#406)"
```

### Task 2: bootstrap.sh refuses a non-git directory at the clone path

**Files:** `setup/bootstrap.sh`, `tests/run-windows-bootstrap-tests.sh`

- Modify: `setup/bootstrap.sh:40-51` (the sync block)
- Modify: `tests/run-windows-bootstrap-tests.sh` (append a section)

**Interfaces:**
- Consumes: Task 1's helpers.
- Produces: `bootstrap.sh` exit 1 with a message containing `not a git checkout` and `mv` when `$REPO_DIR` exists, has no `.git`, and is non-empty.

- [ ] **Step 1: Write the failing test** (insert above the summary line)

```bash
# --- bootstrap.sh: non-git, non-empty REPO_DIR is refused, never touched -----
ng_home="$(mktemp -d)"
ng_repo="$ng_home/repos/github/freaxnx01/public/agent-workflow"
mkdir -p "$ng_repo/partials"
printf 'hand-copied\n' > "$ng_repo/partials/keep.md"
ng_ec=0
ng_out="$(env HOME="$ng_home" bash "$ROOT/setup/bootstrap.sh" 2>&1)" || ng_ec=$?
assert_equals "$ng_ec" "1" "non-git REPO_DIR -> bootstrap exits 1"
assert_contains "$ng_out" "not a git checkout" "non-git REPO_DIR -> explains why"
assert_contains "$ng_out" "$ng_repo" "non-git REPO_DIR -> names the directory"
assert_contains "$ng_out" "mv " "non-git REPO_DIR -> tells how to move it aside"
assert_not_contains "$ng_out" "cloning" "non-git REPO_DIR -> no clone attempted"
assert_equals "$(cat "$ng_repo/partials/keep.md")" "hand-copied" "non-git REPO_DIR -> contents untouched"
assert_equals "$([ -e "$ng_home/.claude/commands" ] && echo yes || echo no)" "no" "non-git REPO_DIR -> no link step ran"
rm -rf "$ng_home"
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-windows-bootstrap-tests.sh`
Expected: FAIL — bootstrap prints `cloning` and `git clone` errors with "already exists and is not an empty directory" (exit 128, not 1). If the box has no network the clone still fails the same way.

- [ ] **Step 3: Add the guard inside the `if [ "$sync" = 1 ]` block, before the clone/pull branch**

```bash
  if [ -d "$REPO_DIR" ] && [ ! -d "$REPO_DIR/.git" ] && [ -n "$(ls -A "$REPO_DIR")" ]; then
    echo "✗ $REPO_DIR exists but is not a git checkout (a hand-copied install?)." >&2
    echo "  Move it aside, then re-run the bootstrap:" >&2
    echo "    mv \"$REPO_DIR\" \"$REPO_DIR.bak-\$(date +%Y%m%d)\"" >&2
    exit 1
  fi
```

An empty existing directory passes (git clone accepts it). Keep the header comment accurate: add one line saying a non-git directory is refused, not overwritten.

- [ ] **Step 4: Run both suites**

Run: `bash tests/run-windows-bootstrap-tests.sh && bash tests/run-script-tests.sh`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add setup/bootstrap.sh tests/run-windows-bootstrap-tests.sh
git commit -m "fix(setup): refuse a non-git directory at the bootstrap clone path (#406)"
```

### Task 3: link-hooks.sh without jq installs the scripts and skips the wiring

**Files:** `setup/link-hooks.sh`, `tests/run-windows-bootstrap-tests.sh`

- Modify: `setup/link-hooks.sh:41-44` (jq check), `setup/link-hooks.sh:76-112` (settings.json wiring), header comment `:12-14`
- Modify: `tests/run-windows-bootstrap-tests.sh` (append a section)

**Interfaces:**
- Consumes: Task 1's helpers.
- Produces: `JQ` env seam (default `jq`); without it `link-hooks.sh` exits 0, prints a warning containing `jq not found`, copies hooks, leaves `settings.json` absent/unchanged.

- [ ] **Step 1: Write the failing test** (insert above the summary line)

```bash
# --- link-hooks.sh without jq: hooks copied, settings.json untouched ---------
nj_home="$(mktemp -d)"
nj_ec=0
nj_out="$(env HOME="$nj_home" JQ=jq-not-installed-406 bash "$ROOT/setup/link-hooks.sh" --no-sync 2>&1)" || nj_ec=$?
assert_equals "$nj_ec" "0" "no jq -> link-hooks exits 0"
assert_contains "$nj_out" "jq not found" "no jq -> warns"
assert_equals "$([ -x "$nj_home/.claude/hooks/handoff-resume.sh" ] && echo yes || echo no)" "yes" "no jq -> hook script still copied"
assert_equals "$([ -e "$nj_home/.claude/settings.json" ] && echo yes || echo no)" "no" "no jq -> settings.json not created"
rm -rf "$nj_home"

# Existing settings.json is left byte-identical.
nj2_home="$(mktemp -d)"
mkdir -p "$nj2_home/.claude"
printf '{"theme":"dark"}\n' > "$nj2_home/.claude/settings.json"
env HOME="$nj2_home" JQ=jq-not-installed-406 bash "$ROOT/setup/link-hooks.sh" --no-sync >/dev/null 2>&1
assert_equals "$(cat "$nj2_home/.claude/settings.json")" '{"theme":"dark"}' "no jq -> existing settings.json unchanged"
rm -rf "$nj2_home"

# Through bootstrap: the run completes, so skills and partials still land.
bj_home="$(mktemp -d)"
mkdir -p "$bj_home/repos/github/freaxnx01/public"
ln -s "$ROOT" "$bj_home/repos/github/freaxnx01/public/agent-workflow"
bj_ec=0
env HOME="$bj_home" JQ=jq-not-installed-406 bash "$ROOT/setup/bootstrap.sh" --no-sync >/dev/null 2>&1 || bj_ec=$?
assert_equals "$bj_ec" "0" "no jq -> bootstrap completes"
assert_equals "$([ -f "$bj_home/.claude/skills/.agent-workflow-skills" ] && echo yes || echo no)" "yes" "no jq -> skills installed"
assert_contains "$(cat "$bj_home/.claude/CLAUDE.md")" "agent-workflow/partials/" "no jq -> partials installed"
rm -rf "$bj_home"
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-windows-bootstrap-tests.sh`
Expected: FAIL — `JQ` is ignored, so the real `jq` is found and settings.json is created (on a box without jq: exit 1).

- [ ] **Step 3: Implement**

Replace the hard-fail check with a flag, keyed on the seam:

```bash
JQ="${JQ:-jq}"   # test seam: point at a missing name to simulate a machine without jq
have_jq=1
command -v "$JQ" >/dev/null 2>&1 || have_jq=0
```

Keep step 2 (copy hook scripts) as is. Before step 3 (the `CMD=` / `settings.json` block, which must not run at all without jq — including the `printf '{}\n'` seed), add:

```bash
if [ "$have_jq" = 0 ]; then
  echo "⚠ jq not found — hook scripts copied, but NOT wired into $SETTINGS." >&2
  echo "  The handoff-resume hook needs jq at runtime. Install it (Windows: winget install jqlang.jq)" >&2
  echo "  and re-run the bootstrap to wire it." >&2
  exit 0
fi
```

Change every remaining `jq` invocation in the script to `"$JQ"`. Update the header comment (`:12-14`) to say jq is needed for the wiring step and its absence skips that step with a warning.

- [ ] **Step 4: Run both suites**

Run: `bash tests/run-windows-bootstrap-tests.sh && bash tests/run-script-tests.sh && shellcheck -x -e SC1091 setup/*.sh tests/run-windows-bootstrap-tests.sh`
Expected: PASS, no shellcheck findings.

- [ ] **Step 5: Commit**

```bash
git add setup/link-hooks.sh tests/run-windows-bootstrap-tests.sh
git commit -m "fix(setup): skip hook wiring instead of aborting when jq is missing (#406)"
```

### Task 4: README documents the Windows bootstrap

**Files:** `README.md`

- Modify: `README.md:215-219` (after the "New machine, one line" block)

**Interfaces:**
- Consumes: Tasks 2 and 3 behaviour (the guard message, the jq warning).
- Produces: nothing.

- [ ] **Step 1: Add a short subsection right after the one-line bootstrap block**

```markdown
**Windows (Git Bash).** Install [Git for Windows](https://gitforwindows.org/) and run
the same one-liner from Git Bash. Notes:

- Use a separate clone per machine — the WSL2 and Windows installs do not share a
  checkout. Imports use a literal `~` path that each machine resolves to its own home.
- If `~/repos/github/freaxnx01/public/agent-workflow` already exists but is not a git
  checkout (a hand-copied install), the bootstrap stops and prints the `mv` command to
  move it aside.
- `jq` is optional: without it everything installs, but the handoff-resume hook is not
  wired. `winget install jqlang.jq`, then re-run, to wire it.
```

- [ ] **Step 2: Commit**

```bash
git add README.md
git commit -m "docs(setup): document the Windows (Git Bash) bootstrap (#406)"
```

### Task 5: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** `bash tests/run-all.sh` — all suites pass.
- [ ] **Step 2:** `shellcheck -x -e SC1091 setup/*.sh tests/run-windows-bootstrap-tests.sh` — clean.
- [ ] **Step 3:** `git ls-files --eol setup/bootstrap.sh` shows `attr/text eol=lf`.
