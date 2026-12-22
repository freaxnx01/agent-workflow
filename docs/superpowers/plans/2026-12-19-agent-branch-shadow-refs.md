# Agent Branch Names Must Not Shadow Remote Refs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An agent-chosen branch name can never shadow `refs/remotes/origin/<default>` in the Azure DevOps driver's checkout, and the driver names its remote base unambiguously.

**Architecture:** Tighten `valid_branch_name` in `scripts/lib/agent-boundary.sh` (both callers inherit it), then replace the bare `origin/$DEFAULT_BRANCH` revision with `refs/remotes/origin/$DEFAULT_BRANCH` in `scripts/implement-azdo.sh` and `scripts/azdo-self-fix.sh` — except the `boundary_seed` call, whose ref string the root-owned entry point resolves only in short form.

**Tech Stack:** Bash 5, git, fixture-driven Layer-1 tests (`tests/run-*-tests.sh`), shellcheck.

**Spec:** [`docs/superpowers/specs/2026-12-19-agent-branch-shadow-refs-design.md`](../specs/2026-12-19-agent-branch-shadow-refs-design.md)

## Global Constraints

- Do not edit anything under `docker/azp-agent/boundary/` — the entry points speak `AWF_BOUNDARY_PROTOCOL=2`; changing them is an image rebuild.
- Every git call in `scripts/lib/agent-boundary.sh` goes through `bgit` (static guard in `tests/run-azdo-isolation-tests.sh`).
- The existing accept list in `tests/run-agent-boundary-lib-tests.sh` (`ai/591-boundary`, `feature/x_1.2`, `main`) stays unchanged and must keep passing.
- `HEAD` prefix is literal per the issue: `HEADER-x` is rejected too.
- Scripts keep `set -euo pipefail`; `shellcheck -x -e SC1091` must stay clean.

## Review Focus

- A clone with a real `origin` remote (the pipeline's case) vs. a checkout with only `refs/remotes/origin/*` refs and no configured remote (the lib tests' `new_driver_checkout`) — `origin/…` must be rejected in both; the static prefix covers the second. Pinned in Task 1 (`HOSTILE_NAMES` runs without a remote) and Task 3 (pipeline clone).
- A non-`origin` remote (`upstream/main`) — rejected via `bgit remote`. Pinned in Task 1.
- Legitimate names that merely *contain* `origin` or `refs` (`ai/fix-origin-check`, `feature/refs-cleanup`) must still pass. Pinned in Task 1.
- The seed still works with the short ref after Task 2 — the existing `boundary_seed … origin/main` lib tests and every pipeline-mode test in `run-implement-azdo-tests.sh` exercise it; Task 2's verification runs them.
- `reset_workspace` after a rejected attempt leaves local `main` equal to `refs/remotes/origin/main`. Pinned in Task 3.

---

### Task 1: Tighten `valid_branch_name`

**Files:** `scripts/lib/agent-boundary.sh`, `tests/run-agent-boundary-lib-tests.sh`

**Interfaces:**
- Consumes: `bgit <git-args...>` (same file).
- Produces: `valid_branch_name <name>` — unchanged signature; returns 1 additionally for the names below. Callers `bundle_branch` (`agent-boundary.sh:177`) and `collect_agent_commits` (`implement-azdo.sh:503`) are untouched.

- [ ] **Step 1: Write the failing tests** in the `section "hostile input"` block of `tests/run-agent-boundary-lib-tests.sh`:

```bash
HOSTILE_NAMES=('--upload-pack=x' '../x' 'a b' '-dashed' '' 'a/../../b' '~x' 'a..b' 'he@{ad}' \
  'origin/main' 'origin' 'refs/heads/x' 'HEAD' 'HEAD/x' 'HEADER-x')
# (existing loop unchanged)

# A remote other than origin: its short names shadow too.
UPSTREAM_REPO="$(new_driver_checkout upstream-remote)"
git -C "$UPSTREAM_REPO" remote add upstream https://example.invalid/u.git
lib 'cd "$REPO" && valid_branch_name "upstream/main"; printf "rc=%s\n" "$?"' REPO="$UPSTREAM_REPO"
assert_contains "valid_branch_name_RejectsConfiguredRemotePrefix: upstream/main" "rc=1" "$OUT"

# An existing remote-tracking short name, with no configured remote.
git -C "$UPSTREAM_REPO" update-ref refs/remotes/mirror/main HEAD
lib 'cd "$REPO" && valid_branch_name "mirror/main"; printf "rc=%s\n" "$?"' REPO="$UPSTREAM_REPO"
assert_contains "valid_branch_name_RejectsRemoteTrackingShortName: mirror/main" "rc=1" "$OUT"

for name in 'ai/fix-origin-check' 'feature/refs-cleanup'; do
  lib 'valid_branch_name "$NAME"; printf "rc=%s\n" "$?"' NAME="$name"
  assert_contains "valid_branch_name_Accepts: $name" "rc=0" "$OUT"
done
```

- [ ] **Step 2: Run to verify they fail**

Run: `bash tests/run-agent-boundary-lib-tests.sh`
Expected: FAIL on `origin/main`, `origin`, `refs/heads/x`, `HEAD/x`, `HEADER-x`, `upstream/main`, `mirror/main` (`HEAD` already passes — git rejects it).

- [ ] **Step 3: Implement** — extend `valid_branch_name` after the `check-ref-format` line (make that line a guarded `|| return 1` so further checks follow). Reject when:
  - `[[ "$name" == origin || "$name" == origin/* || "$name" == refs/* || "$name" == HEAD* ]]`
  - the first path segment (`${name%%/*}`) equals any line of `bgit remote 2>/dev/null`
  - `bgit show-ref --verify --quiet "refs/remotes/$name"` succeeds

  Update the function's header comment to say the name must not shadow a remote-tracking ref (#628), and the library header's one-line description if needed.

- [ ] **Step 4: Run to verify they pass**

Run: `bash tests/run-agent-boundary-lib-tests.sh && bash tests/run-azdo-isolation-tests.sh`
Expected: both end with `0 failed`.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/agent-boundary.sh tests/run-agent-boundary-lib-tests.sh
git commit -m "fix(azdo): reject agent branch names that shadow remote refs (#628)"
```

### Task 2: Resolve the remote base fully qualified

**Files:** `scripts/implement-azdo.sh`, `scripts/azdo-self-fix.sh`, `tests/run-implement-azdo-tests.sh`

**Interfaces:**
- Consumes: nothing from Task 1.
- Produces: no new functions; every revision use of the default-branch base in the two scripts reads `refs/remotes/origin/$DEFAULT_BRANCH`.

- [ ] **Step 1: Write the failing static test** in `tests/run-implement-azdo-tests.sh` (new `section "unambiguous remote base"` near the other static checks, or at the top of the file's sections):

```bash
section "unambiguous remote base"
# A local branch named origin/<x> takes precedence over refs/remotes/origin/<x>
# for a bare name (#628). The one bare use left is boundary_seed's: the
# root-owned entry point resolves only the short form.
BARE_BASE="$(grep -n 'origin/\$DEFAULT_BRANCH\|origin/\${DEFAULT_BRANCH' \
  "$ROOT/scripts/implement-azdo.sh" "$ROOT/scripts/azdo-self-fix.sh" \
  | grep -v 'refs/remotes/origin/' | grep -v 'boundary_seed ' || true)"
assert_eq "remoteBase_Scripts_FullyQualified" "" "$BARE_BASE"
```

- [ ] **Step 2: Run to verify it fails**

Run: `bash tests/run-implement-azdo-tests.sh`
Expected: FAIL `remoteBase_Scripts_FullyQualified`, listing `implement-azdo.sh:262,492,596,629,650,789` and `azdo-self-fix.sh:51`.

- [ ] **Step 3: Implement** — replace `origin/$DEFAULT_BRANCH` with `refs/remotes/origin/$DEFAULT_BRANCH` at `implement-azdo.sh` lines 262 (`feed_pre_restore`), 492 (`git rev-parse` in `collect_agent_commits`), 596 (`no_new_commits`), 629 (`pipeline_file_guard`), 650 (`git log` PR title range), 789 (`reset_workspace`) and `azdo-self-fix.sh:51` (`SF_BASE_REF`). Leave line 425 (`boundary_seed … "origin/$DEFAULT_BRANCH"`) and add a one-line comment above it: the entry point's `resolve_seed_ref` only resolves short refs, and `valid_branch_name` keeps a shadowing branch from existing (#628). Update any comment in the touched functions that names the base as `origin/main` only if it now misdescribes the code.

- [ ] **Step 4: Run the affected suites**

Run: `bash tests/run-implement-azdo-tests.sh && bash tests/run-private-feed-restore-tests.sh && bash tests/run-pipeline-file-guard-tests.sh && bash tests/run-agent-boundary-lib-tests.sh`
Expected: all end with `0 failed` (the seed paths are exercised by every pipeline-mode case).
If an azdo-self-fix suite exists (`ls tests/*self-fix*`), run it too; expected `0 failed`.

- [ ] **Step 5: Commit**

```bash
git add scripts/implement-azdo.sh scripts/azdo-self-fix.sh tests/run-implement-azdo-tests.sh
git commit -m "fix(azdo): name the default-branch base as refs/remotes/origin (#628)"
```

### Task 3: Pipeline regression — a shadowing branch name fails the attempt

**Files:** `tests/mocks/claude`, `tests/run-implement-azdo-tests.sh`

**Interfaces:**
- Consumes: Task 1's rule; the existing `run_pipeline <steps>` helper, `$WORK` (driver clone), `$BARE`, `$AZLOG`.
- Produces: mock step `success-shadowbranch`.

- [ ] **Step 1: Add the mock step** to `tests/mocks/claude` next to `success-longbranch` (and document it in the header list):

```bash
    success-shadowbranch)
      git checkout -q -b origin/main
      printf 'mock change\n' > HELLO.md; git add HELLO.md; git commit -q -m "mock agent change"
      cat "$fixtures/result-success-cheap.json" ;;
```

- [ ] **Step 2: Write the test** after `attempt_HostileBranchName_InvalidEvidence`:

```bash
# A branch named origin/main would shadow refs/remotes/origin/main, and
# reset_workspace would then reset main onto the agent's commits (#628).
run_pipeline success-shadowbranch
assert_eq "attempt_ShadowingBranchName_InvalidEvidence: rc" "1" "$RC"
assert_contains "attempt_ShadowingBranchName_InvalidEvidence: evidence line" \
  "- evidence: the agent named an unusable branch" "$AZLOG"
assert_not_contains "attempt_ShadowingBranchName_InvalidEvidence: no PR" "repos pr create" "$AZLOG"
assert_eq "attempt_ShadowingBranchName_InvalidEvidence: no local shadow" "" \
  "$(git -C "$WORK" for-each-ref --format='%(refname)' refs/heads/origin)"
assert_eq "attempt_ShadowingBranchName_InvalidEvidence: main untouched" \
  "$(git -C "$WORK" rev-parse refs/remotes/origin/main)" "$(git -C "$WORK" rev-parse refs/heads/main)"
```

- [ ] **Step 3: Run it**

Run: `bash tests/run-implement-azdo-tests.sh`
Expected: `0 failed`. (With Task 1 in place this passes directly; to confirm it is a real regression test, temporarily revert Task 1's rule locally, see it fail on the evidence line, then restore — do not commit the revert.)

- [ ] **Step 4: Commit**

```bash
git add tests/mocks/claude tests/run-implement-azdo-tests.sh
git commit -m "test(azdo): an agent branch named origin/main fails the attempt (#628)"
```

### Task 4: Full verification

**Files:** none (verification only)

`CHANGELOG.md` is generated by git-cliff at release (`chore(release): …` commits); do not edit it by hand — the Conventional Commit subjects above carry the entry.

- [ ] **Step 1: Run the full suite and lint**

Run: `just test && just lint`
Expected: both succeed; no new shellcheck findings.
