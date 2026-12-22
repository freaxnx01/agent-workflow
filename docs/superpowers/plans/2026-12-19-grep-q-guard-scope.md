# Extended grep -q SIGPIPE guard Implementation Plan (#728)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Extend `tests/run-no-grep-q-pipe-tests.sh` to cover `scripts/` and `tests/mocks/` plus two missed forms, convert the 22 `scripts/` sites it then finds, and fix the risky `| head -N` consumers in `tests/`.

**Architecture:** The guard stays a regex scan. Scan-only mode now takes a repo-like ROOT and selects shell files under `tests/run-*-tests.sh`, `scripts/**/*.sh` and `tests/{mocks,lib}/**` (by `*.sh` or shebang). An awk pre-pass strips comments and joins continuation lines before matching. Sites are converted to here-strings, never allowlisted.

**Tech Stack:** Bash 5, GNU grep/awk/sed, the repo's layer-1 runners (`tests/run-all.sh`), shellcheck.

**Spec:** `docs/superpowers/specs/2026-12-19-grep-q-guard-scope-design.md`

## Global Constraints

- Every script keeps `set -euo pipefail` + `IFS=$'\n\t'`.
- No allowlist / "safe" annotation syntax in the guard.
- Do not add `| head` to the guard regex (#831 decision stands).
- Do not touch `.github/workflows/`, `commands/*.md`, or the 19 `| head` sites in `scripts/`.
- Never scan `tests/fixtures/`, nor non-shell files under `scripts/` (`*.md`, `*.mjs`, `*.json`).
- Conversion form: `grep … <<< "$var"`; command or multi-stage producers capture first: `grep … <<< "$(cmd)"`.
- `shellcheck -x -e SC1091` must stay clean on every touched `.sh`.

## Review Focus

1. A trailing comment that itself contains `|` and `grep -q` (`foo  # was: x | grep -q y`) must not be flagged — fixture in Task 1.
2. A real `| grep -q` whose line has `#` inside a regex such as `(#|$)` must still be flagged (that `#` is not whitespace-preceded) — fixture in Task 1.
3. Extensionless mock scripts (`tests/mocks/gh`) must be scanned; a mock *directory* containing a non-shell data file must not error — fixtures in Task 1.
4. A missing `tests/lib/` must not make `find` fail the guard under `set -e` — covered by every fixture root (none has `tests/lib/`).
5. Converted `printf '%s' "$x" | grep` sites gain a trailing newline from the here-string; anchored patterns (`'^## Implementation Plan'` in `build-agent-prompt.sh`) must keep matching — covered by the existing `tests/run-build-agent-prompt-tests.sh` / classify runners in Task 2/3 verification.

---

### Task 1: Extend the guard and its self-test

**Files:**
- Modify: `tests/run-no-grep-q-pipe-tests.sh`

**Interfaces:**
- Produces: `tests/run-no-grep-q-pipe-tests.sh [ROOT]` — with ROOT, scans ROOT's layout and exits 0 (clean) / 1 (hits); without, scans the repo root (`$HERE/..`) then runs the self-test. Hit lines print as `<path relative to ROOT>:<line>:<text>`.

- [ ] **Step 1: Write the failing self-test fixtures**

Change `fixture` to `fixture REL-PATH BODY` writing into a fresh root dir (creating parent dirs) and echoing the root; the existing assertions put their body at `tests/run-x-tests.sh` (and `helper.sh` → `tests/helper.sh`, still expected 0: non-runner at `tests/` top level is not scanned). Add:

| Assertion name | REL-PATH | Body | Expect |
|---|---|---|---|
| fails on a scripts/ site | `scripts/x.sh` | `printf '%s\n' "$t" \| grep -q foo` | 1 |
| fails on a nested scripts/lib site | `scripts/lib/x.sh` | same | 1 |
| fails on an extensionless shebang mock | `tests/mocks/gh` | `#!/usr/bin/env bash` + newline + same | 1 |
| fails on a nested mock dir | `tests/mocks/sub/x.sh` | same | 1 |
| passes on a mock data file without shebang | `tests/mocks/sub/data.json` | `{"a": "x \| grep -q y"}` | 0 |
| passes on a non-shell file under scripts/ | `scripts/lib/prompt.md` | `printf x \| grep -q foo` | 0 |
| ignores tests/fixtures | `tests/fixtures/x.sh` | same as row 1 | 0 |
| fails on a pipe at line end, reader on next line | `tests/run-x-tests.sh` | `printf '%s\n' "$t" \|` + newline + `  grep -q foo` | 1 |
| fails on a backslash continuation into `\| grep -q` | `scripts/x.sh` | `printf '%s' "$t" \` + newline + `  \| grep -qiE 'a\|b'` | 1 |
| fails on an env-prefixed reader | `tests/run-x-tests.sh` | `printf '%s\n' "$t" \| LC_ALL=C grep -q foo` | 1 |
| passes on the shape in a trailing comment | `tests/run-x-tests.sh` | `grep -q foo <<< "$t"  # was: printf "$t" \| grep -q foo` | 0 |
| still fails when `#` sits inside a regex | `scripts/x.sh` | `printf '%s\n' "$t" \| grep -qE "^a:(#\|$)"` | 1 |

(`\|` above is a table escape for `|`.)

- [ ] **Step 2: Run it to verify the new rows fail**

Run: `bash tests/run-no-grep-q-pipe-tests.sh`
Expected: FAIL — the tree scan still passes (old scope), the new scripts/mocks/continuation/env/comment rows fail.

- [ ] **Step 3: Implement scope, pre-pass and regex**

- `ROOT="${1:-$(cd "$HERE/.." && pwd)}"`; file list = `find "$ROOT/tests" -maxdepth 1 -type f -name 'run-*-tests.sh'` (skip `$SELF`) + `find "$ROOT/scripts" -type f -name '*.sh'` + for each existing dir of `tests/mocks`, `tests/lib`: `find -type f` filtered to `*.sh` or first line matching `^#!.*\b(bash|sh)\b`. Guard every `find` root with `[[ -d … ]]`.
- `prepass FILE` (awk): skip full-line comments; cut from the first `#` preceded by whitespace to EOL; when a (cut) line ends in `|` or `\` (trailing whitespace allowed), append the next line and keep the first line's NR; print `NR:joined-text`. Match `SHAPE` against the text part.
- In all three `SHAPE` alternatives insert `([A-Za-z_][A-Za-z0-9_]*=[^[:space:]]*[[:space:]]+)*` between `\|[[:space:]]*` and `grep`/`awk`.
- Header: add the scope sentence (#728) and the `| head` paragraph from the spec ("writer writes again after head exits" criterion; argument-position substitutions don't reach `set -e`).
- Tree section label: `no pipe into an early-exiting reader in runners, scripts/ or mocks`.

- [ ] **Step 4: Run to verify self-test passes and the tree goes red**

Run: `bash tests/run-no-grep-q-pipe-tests.sh`
Expected: every `the guard itself` row ✓; the tree row ✗ listing the 22 `scripts/` sites from the spec. Tasks 2–3 turn it green.

- [ ] **Step 5: Commit**

```bash
git add tests/run-no-grep-q-pipe-tests.sh
git commit -m "test(guard): scan scripts/ and mocks for pipes into early-exit readers (#728)"
```

### Task 2: Convert the `scripts/lib/` sites

**Files:**
- Modify: `scripts/lib/integration-status.sh`, `scripts/lib/detect-forge.sh`, `scripts/lib/parse-enrich-args.sh`

| Site | After |
|---|---|
| `integration-status.sh:91` | `if grep -q -- '-n' <<< "$(help wait 2>/dev/null)"; then …` |
| `integration-status.sh:264` | `line="$(grep -m1 -E "^[[:space:]]*${key}:" <<< "$text" \|\| true)"` |
| `integration-status.sh:280,303` | `grep -qE "…" <<< "$text"` |
| `integration-status.sh:314` | `grep -qE '…' <<< "$1"` |
| `detect-forge.sh:76` | `elif grep -qiF -- "$host" <<< "$(tea logins list 2>/dev/null)"; then` |
| `parse-enrich-args.sh:21,24,28` | `quick=$(grep -q -- '--quick' <<< "$args" && echo yes \|\| echo no)` (same for headless, accept-low) |

- [ ] **Step 1: Apply the conversions in the table**
- [ ] **Step 2: Verify**

Run: `bash tests/run-integration-status-tests.sh && bash tests/run-all.sh 2>&1 | tail -5`
Expected: integration-status runner passes; guard's tree hit list no longer contains `scripts/lib/`.

- [ ] **Step 3: Commit** — `fix(scripts): feed lib greps a here-string instead of a pipe (#728)`

### Task 3: Convert the remaining `scripts/` sites

**Files:**
- Modify: `scripts/classify-failure.sh`, `scripts/classify-task.sh`, `scripts/migrate-gh-issues-to-azdo.sh`, `scripts/find-next-blocked-issue.sh`, `scripts/check-merge-envelope.sh`, `scripts/verify-or-recover-pr.sh`, `scripts/build-agent-prompt.sh`

| Site | After |
|---|---|
| `classify-failure.sh:123-124` | `grep -qiE '<same pattern>' <<< "$result_text"` (one statement, last in function) |
| `classify-failure.sh:176,189,191,197` | `… && grep -qiE '…' <<< "$result_text"` |
| `classify-task.sh:222,225` | `elif grep -qiE '…' <<< "$ISSUE_BODY"; then` |
| `migrate-gh-issues-to-azdo.sh:143` | `grep -qxF -- "$1" <<< "$project_types" && return 1` |
| `migrate-gh-issues-to-azdo.sh:168` | `if ! grep -qxF -- "$area_node" <<< "$project_areas"; then` |
| `find-next-blocked-issue.sh:162` | `if ! grep -qFx -- "$closed_ref" <<< "$(tr ' ' '\n' <<< "$blocked_by")"; then` |
| `check-merge-envelope.sh:412` | `if ! grep -qFx -- "$owner_id" <<< "$approvers"; then` |
| `verify-or-recover-pr.sh:89` | `elif grep -qi 'already exists' <<< "$out"; then` |
| `build-agent-prompt.sh:163` | `if grep -qi '^## Implementation Plan' <<< "$body"; then` |

- [ ] **Step 1: Apply the conversions in the table**
- [ ] **Step 2: Verify**

Run: `bash tests/run-no-grep-q-pipe-tests.sh && bash tests/run-build-agent-prompt-tests.sh && bash tests/run-script-tests.sh 2>&1 | tail -3`
Expected: guard fully green (tree row ✓); both runners pass.

- [ ] **Step 3: Commit** — `fix(scripts): feed greps a here-string instead of a pipe (#728)`

### Task 4: Fix the risky `| head -N` consumers in `tests/`

**Files:**
- Modify: `tests/run-azdo-cutover-doc-tests.sh`, `tests/run-azdo-lib-tests.sh`, `tests/run-migrate-gh-issues-tests.sh`, `tests/run-forge-adapter-tests.sh`

| Site | After |
|---|---|
| `run-azdo-cutover-doc-tests.sh:94` | `pull_line="$(grep -nF -m1 -- 'refs/pull' <<< "$step2" \| cut -d: -f1)"` |
| `run-azdo-cutover-doc-tests.sh:95` | same with `'git bundle create'` |
| `run-azdo-lib-tests.sh:116` | `… azdo_work_item_types \| sed -n '1,3p'` |
| `run-azdo-lib-tests.sh:123,139,469` | `\| head -1` → `\| sed -n 1p` |
| `run-migrate-gh-issues-tests.sh:309` | `"$(comment_texts \| sed -n 1p)"` |
| `run-forge-adapter-tests.sh:369,378` | `"$(cbody N \| sed -n 1p)"` |

(The writers here are shell functions — they write per `printf`, so `head` can exit before the last write. `sed -n` reads to EOF.)

- [ ] **Step 1: Apply the replacements**
- [ ] **Step 2: Verify** — Run each of the four runners. Expected: all pass, same assertion counts as before.
- [ ] **Step 3: Commit** — `fix(tests): stop head cutting short function writers under pipefail (#728)`

### Task 5: Full-suite verification

**Files:** none (verification only)

- [ ] **Step 1:** Run `bash tests/run-all.sh`. Expected: all runners pass, including `run-no-grep-q-pipe-tests.sh`.
- [ ] **Step 2:** Run `mapfile -t f < <(find scripts tests -type f -name '*.sh' | sort); shellcheck -x -e SC1091 "${f[@]}"`. Expected: no output, exit 0.
