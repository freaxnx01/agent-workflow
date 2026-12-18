# Self-hosted runners end to end — Implementation Plan (#248)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make persistent self-hosted runners a supported, documented `runner-labels` target: a git fail-fast check, one consumer-facing section, and one ADR recording the contract.

**Architecture:** Most of #248 has already landed (native CLI installer, `ensure-toolchain.sh`, gate isolation). What remains is scripts + docs + Layer-1 tests. **No `.github/workflows/*` file is edited**, so the implement run's App token can push the PR (#469, #646).

**Tech Stack:** Bash 5 (`set -euo pipefail`, `IFS=$'\n\t'`), Layer-1 bash tests, Markdown.

**Spec:** `docs/superpowers/specs/2026-12-18-self-hosted-runners-design.md`

## Global Constraints

- Do not edit anything under `.github/workflows/`.
- `ensure-toolchain.sh` must never try to install `git`. A missing git is a hard stop, with exit code **3**.
- The git check runs even when `TOOLS` overrides the tool list.
- Docs state: **self-hosted runners are for private repos only**.
- The ADR takes the next free `## ADR-0NN` number in `docs/DECISIONS.md` at implementation time (expected ADR-027). Re-check before writing.
- Every new test runner is named `tests/run-*-tests.sh`, so `tests/run-all.sh` discovers it.

## Review Focus

- `TOOLS="jq gh"` override (as at `agent-implement.yml:1308`) with git absent → must still exit 3 (Task 1 test).
- `DRY_RUN=1` with git absent → still exit 3, never 0 (Task 1 test).
- git present, every tool present → output and exit 0 unchanged (Task 1 test).
- A future workflow edit adding `clean: false` to a checkout → the doc test must fail (Task 2 test).
- The egress list must name `claude.ai`, not `registry.npmjs.org` alone. The npm registry applies only on the API-key path (Task 2 test).

---

### Task 1: git fail-fast in ensure-toolchain.sh

**Files:** `scripts/ensure-toolchain.sh`, `tests/run-script-tests.sh`

**Interfaces:**
- Produces: `ensure-toolchain.sh` exit code `3` = git not on `PATH`. The stderr line contains `error: git not found on PATH` and `docs/RUNNER-REQUIREMENTS.md`.

- [ ] **Step 1: Write the failing tests** in the `ensure-toolchain` section of `tests/run-script-tests.sh` (around line 4107). Build a `PATH` with no git: a `mktemp -d` dir holding symlinks to `bash` and the coreutils the script uses, but not `git`. Use `trap`/`rm -rf` for cleanup, matching the existing `FAKE594` style.

```bash
NOGIT="$(mktemp -d)"
for t in bash sh; do ln -s "$(command -v "$t")" "$NOGIT/$t"; done
ec="$(run_capture_ec env PATH="$NOGIT" TOOLS="bash" "$(command -v bash)" "$ENSURE")"
assert_equals "$ec" "3" "git absent → exit 3 (#248)"
out="$(PATH="$NOGIT" TOOLS="bash" "$(command -v bash)" "$ENSURE" 2>&1 || true)"
assert_contains "$out" 'error: git not found on PATH' "git absent → names git"
assert_contains "$out" 'docs/RUNNER-REQUIREMENTS.md' "git absent → points at the doc"
ec="$(run_capture_ec env PATH="$NOGIT" TOOLS="jq gh" "$(command -v bash)" "$ENSURE")"
assert_equals "$ec" "3" "TOOLS override does not skip the git check"
ec="$(run_capture_ec env PATH="$NOGIT" DRY_RUN=1 TOOLS="bash" "$(command -v bash)" "$ENSURE")"
assert_equals "$ec" "3" "DRY_RUN does not downgrade a missing git"
rm -rf "$NOGIT"
```

If the script needs more binaries on that `PATH` to get as far as the check, add symlinks for them (never `git`). The existing all-present test (`TOOLS="bash sh"` → `all required tools present`) already covers the git-present path and must keep passing.

- [ ] **Step 2: Run and see it fail.** Run `bash tests/run-script-tests.sh`. Expected: the new assertions fail, and nothing else does.

- [ ] **Step 3: Implement.** In `scripts/ensure-toolchain.sh`, add `require_git()` and call it before the `MISSING=()` loop. It checks `command -v git`. If git is absent, it prints to stderr: `error: git not found on PATH — actions/checkout needs git >= 2.18 before it runs, or it downloads the repo without .git; install git on the runner (see docs/RUNNER-REQUIREMENTS.md)` and exits `3`. Add `#   3   git not on PATH (never auto-installed: checkout already ran without it)` to the header's exit-code list. Remove the duplicate `MISSING=()` line only if it is adjacent to your edit; otherwise leave it.

- [ ] **Step 4: Run the suite.** `bash tests/run-script-tests.sh` → all pass. `shellcheck -x scripts/ensure-toolchain.sh` → clean.

- [ ] **Step 5: Commit.** `fix(toolchain): fail fast when git is missing on the runner (#248)`

### Task 2: Consumer docs, runner requirements, and the enforced contract test

**Files:** `docs/CONSUMER-SETUP.md`, `docs/RUNNER-REQUIREMENTS.md`, `tests/run-self-hosted-doc-tests.sh`

**Interfaces:**
- Consumes: exit code 3 and the message from Task 1, both referenced in the docs.
- Produces: heading `## Self-hosted runners` in `docs/CONSUMER-SETUP.md`, which Task 3's ADR links to as `CONSUMER-SETUP.md#self-hosted-runners`.

- [ ] **Step 1: Write the failing test** `tests/run-self-hosted-doc-tests.sh`. Copy the `pass`/`fail`/`has` skeleton and the exit handling from `tests/run-autopilot-doc-tests.sh`. Assertions (fixed strings):

```bash
CS="$ROOT/docs/CONSUMER-SETUP.md"; RR="$ROOT/docs/RUNNER-REQUIREMENTS.md"
has "CONSUMER-SETUP has the section"            "$CS" '## Self-hosted runners'
has "private repos only is stated"              "$CS" 'private repos only'
has "names gate-runner-labels in the stub"      "$CS" "gate-runner-labels: '[\"ubuntu-latest\"]'"
has "stub uses self-hosted labels"              "$CS" "runner-labels: '[\"self-hosted\",\"Linux\",\"X64\"]'"
has "egress: api.anthropic.com"                 "$CS" 'api.anthropic.com'
has "egress: claude.ai installer"               "$CS" 'claude.ai'
has "egress: github.com"                        "$CS" 'api.github.com'
has "names git as a prerequisite"               "$CS" '`git` ≥ 2.18'
has "chain-dispatch stays hosted is explained"  "$CS" 'chain-dispatch.yml'
has "RUNNER-REQUIREMENTS lists git"             "$RR" '| `git` |'
lacks "stale If/when wording removed"           "$RR" 'If/when self-hosted runners are added'
```

Add a `lacks` helper (the inverse of `has`). Add a structural check: no `actions/checkout` step under `.github/workflows/*.yml` sets `clean: false`. Parse with `python3` + `yaml` the way `tests/run-agent-isolation-tests.sh` loads workflows: walk every job's `steps`, and for each step whose `uses` starts with `actions/checkout@`, fail if `with.clean` is falsy-but-present. Name the offending file and step.

- [ ] **Step 2: Run and see it fail.** Run `bash tests/run-self-hosted-doc-tests.sh`. Expected: the section and git-row assertions fail, and the `clean: false` check passes (nothing sets it today).

- [ ] **Step 3: Write `## Self-hosted runners` in `docs/CONSUMER-SETUP.md`.** Place it after `## 1. Minimum stub`'s subsections (before `## 2. Auto-review + auto-merge`), and add a pointer line in Onboarding §0's self-hosted bullet. Content, per the spec's Design §4:
  - *When*: **private repos only**. Never on a public repo: fork PRs run code on a machine that outlives the job and holds `CLAUDE_CODE_OAUTH_TOKEN` in its environment.
  - *Prerequisites*: Linux X64, bash, `git` ≥ 2.18 (the job stops with exit 3 if it is missing), `curl`, `sha256sum`, and either passwordless `sudo apt-get` or pre-installed `rg jq gh`. Link `RUNNER-REQUIREMENTS.md`.
  - *Network egress*:
    - `github.com` / `api.github.com`
    - `api.anthropic.com`
    - `claude.ai` and the hosts its `install.sh` downloads from (verify once by running `scripts/install-claude-cli.sh` on the runner)
    - the apt mirror
    - API-key path only: `registry.npmjs.org` and the Node.js download source
    - `AGENT=opencode`: `opencode.ai`, `openrouter.ai`
  - *Gate placement*: one paragraph linking `### Isolation inputs (#592)`. Do not copy its text.
  - *Workspace hygiene*: every checkout relies on the default `clean: true`, enforced by `tests/run-self-hosted-doc-tests.sh`. `$HOME` state is why the gates run elsewhere (ADR-020).
  - *Chain dispatch*: `chain-dispatch.yml` stays on `ubuntu-latest` on purpose. It holds `actions: write` and decides the next dispatch, the same trust profile as the gate jobs. Link the new ADR.
  - *Stub*: a yaml block with `runner-labels: '["self-hosted","Linux","X64"]'` and `gate-runner-labels: '["ubuntu-latest"]'`.
  - *Verify*: a trivial smoke issue, as in Onboarding §3.

- [ ] **Step 4: Update `docs/RUNNER-REQUIREMENTS.md`.** Add a `git` row to "Always required" (source: pre-installed / apt `git`; why: `actions/checkout` needs it before any script runs, and `ensure-toolchain.sh` exits 3 without installing it). Replace the "If/when self-hosted runners are added …" sentence with present-tense wording that links `CONSUMER-SETUP.md#self-hosted-runners`.

- [ ] **Step 5: Run.** `bash tests/run-self-hosted-doc-tests.sh` → all pass. `shellcheck -x tests/run-self-hosted-doc-tests.sh` → clean.

- [ ] **Step 6: Commit.** `docs(consumer): document self-hosted runners as a supported option (#248)`

### Task 3: ADR — self-hosted runner contract

**Files:** `docs/DECISIONS.md`, `tests/run-self-hosted-doc-tests.sh`

**Interfaces:**
- Consumes: the `CONSUMER-SETUP.md#self-hosted-runners` anchor from Task 2.

- [ ] **Step 1: Write the failing test.** Append to `tests/run-self-hosted-doc-tests.sh`: `has "ADR records the self-hosted contract" "$ROOT/docs/DECISIONS.md" 'Self-hosted runner contract'`.

- [ ] **Step 2: Run and see it fail.** `bash tests/run-self-hosted-doc-tests.sh` → that one assertion fails.

- [ ] **Step 3: Append the ADR.** Use `## ADR-0NN — Self-hosted runner contract (<today>)` with the next free number. Add `**Status:** accepted`, then one short paragraph per decision, each citing its evidence:
  1. Private repos only (DESIGN.md, `CONSUMER-SETUP.md`).
  2. The Claude CLI uses a checksum-pinned native installer into the per-user home dir, not `npm install -g`. A global prefix is shared mutable state on a persistent runner (EACCES #302, missing-npm #384, #395). This is the choice #248 asked to have recorded.
  3. A missing git fails fast (exit 3) and is never auto-installed, because checkout has already run without it.
  4. The pipeline relies on `actions/checkout`'s default `clean: true` instead of writing it ~14 times (each workflow edit is a dispatch block, #646). `tests/run-self-hosted-doc-tests.sh` enforces it. No `always()` cleanup step.
  5. `chain-dispatch.yml` stays hosted (an `actions: write` decision job, ADR-020). Following `gate-runner-labels` is the rejected alternative and can be revisited.
  6. The end-to-end proof on a real self-hosted runner is an operator step, not part of the PR.

- [ ] **Step 4: Run everything.** `bash tests/run-all.sh` → all pass.

- [ ] **Step 5: Commit.** `docs(decisions): record the self-hosted runner contract (#248)`

### Task 4: Post-merge operator verification (not for the implementing agent)

**Files:** none (verification only)

- [ ] **Step 1:** After merge and release, an operator points a private consumer's stub at `runner-labels: '["self-hosted","Linux","X64"]'` + `gate-runner-labels: '["ubuntu-latest"]'` on `srvdmsbuild01`, dispatches one trivial `ai-implement` issue, and links the green run from #248. The implementing agent skips this task. The PR must not claim it.
