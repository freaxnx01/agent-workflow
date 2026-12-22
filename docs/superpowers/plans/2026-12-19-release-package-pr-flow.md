# `/release-package` PR flow + optional `package` — Implementation Plan (#662)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Two changes to `/release-package`. Make `package` optional. When `main` is protected and the repo has the split recipes (`tag-release`, from #300), switch to a two-phase PR flow: Phase A ends with a release PR, and Phase B (a later run, after the merge) tags the merged commit and pushes only the tag.

**Architecture:** This is a documentation-only change to the operator command `commands/release-package.md`, plus a Layer-1 doc-contract test. The command keeps driving the repo's own justfile recipes. It never calls raw `git tag` or `git-cliff`, and `justfile` is **not** touched: the split recipes are #300's deliverable.

**Tech Stack:** Markdown (slash command), Bash 5 test runner (`has()` grep style).

**Spec:** `docs/superpowers/specs/2026-12-19-release-package-pr-flow-design.md`

## Global Constraints

- Do **not** edit `justfile`. #300 owns the recipe split, and its plan edits `justfile`.
- Do not edit `CLAUDE.md`, `SKILL.md`, `.ai/` or `.github/copilot-instructions.md`. They are regenerated.
- Keep the command's existing hard rules, the direct-flow steps and the recovery rows intact. Unprotected repos must behave exactly as today (AC 2).
- Protection check: `gh api "repos/{owner}/{repo}/branches/main" --jq .protected`. It needs only read access. Do **not** use `/branches/main/protection`, which needs admin rights.
- The test script starts with `#!/usr/bin/env bash`, `set -euo pipefail` and `IFS=$'\n\t'`, and must be `shellcheck -x` clean. `tests/run-all.sh` picks it up automatically.

## Review Focus

- **AC 2: the direct flow is unchanged** for an unprotected `main`. Steps 2–7 must read the same as before for that case. The only allowed differences are that `package` is optional and that the PR flow is a new, separate section.
- **The protected-without-`tag-release` case stops.** It must not fall through to the direct flow, because that would push at a protected `main` and tag off-`main`. Test: `stop row for protected main without tag-release`.
- **Phase A never merges and never tags.** Test: `states Never merge`.

---

### Task 1: Failing doc-contract test

**Files:** `tests/run-release-package-doc-tests.sh`

- [ ] **Step 1: Write the failing test**

Create `tests/run-release-package-doc-tests.sh` (and `chmod +x` it):

```bash
#!/usr/bin/env bash
#
# run-release-package-doc-tests.sh — Layer-1 contract checks on the
# /release-package operator command (#662). Asserts the optional `package`
# recipe, the protected-main PR flow (Phase A: release PR; Phase B: tag the
# merged commit, push the tag only) and its stop/resume rules are documented.
#
# Usage: tests/run-release-package-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CMD="$ROOT/commands/release-package.md"

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  return 0
}

# has NAME FIXED-STRING — assert the command file contains the string.
has() {
  if grep -qF -- "$2" "$CMD"; then pass "$1"; else fail "$1"; fi
}

# lacks_in_line NAME LINE-PREFIX FIXED-STRING — the first line starting with
# LINE-PREFIX must exist and must not contain FIXED-STRING.
lacks_in_line() {
  local line
  line="$(grep -m1 -F -- "$2" "$CMD" || true)"
  if [[ -n "$line" && "$line" != *"$3"* ]]; then pass "$1"; else fail "$1"; fi
}

has "package is documented as optional" 'Optional: `package`'
lacks_in_line "direct-flow required list omits package" 'Required (direct flow):' '`package`'
has "PR-flow required list names tag-release" 'Required (PR flow):'
has "protection check reads .protected" '--jq .protected'
has "protection check avoids the admin-only endpoint note" 'needs only read access'
has "skip note when package is absent" 'nothing to package, skipping'
has "PR flow section exists" '## PR flow (protected `main`)'
has "release branch naming" 'chore/release-v'
has "opens the PR with gh pr create" 'gh pr create --base main'
has "open release PR check" 'head:chore/release-v'
has "hand-off to a second run" 'run `/release-package` again on `main`'
has "Phase B resume case (no tag)" 'has no tag at all'
has "Phase B calls tag-release" 'just tag-release'
has "stop row for protected main without tag-release" 'protected but has no `tag-release`'
has "stop row points at #300" '#300'
has "states Never merge" 'Never merge the release PR'
has "recovery row for a pre-split release recipe" 'created a tag on the release branch'

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
```

- [ ] **Step 2: Run it and watch it fail**

Run: `bash tests/run-release-package-doc-tests.sh`
Expected: exit 1. Most assertions fail. `stop row points at #300` may also fail, because the current file does not mention #300.

- [ ] **Step 3: Lint**

Run: `shellcheck -x tests/run-release-package-doc-tests.sh`
Expected: no output.

- [ ] **Step 4: Commit**

```bash
git add tests/run-release-package-doc-tests.sh
git commit -m "test(release-package): doc contract for PR flow and optional package (#662)"
```

---

### Task 2: Optional `package` and flow selection (Steps 1, 6, 7, hard rules)

**Files:** `commands/release-package.md`

- [ ] **Step 1: Hard rules.** In `## Hard rules`, replace the first bullet with:

```markdown
- **Never push without asking.** Everything up to `package` runs unattended.
  `push-release`, and in the PR flow the release-branch push and `gh pr create`,
  only run after an explicit yes.
- **Never merge the release PR.** Merging belongs to the human or the repo's
  merge gate. The PR flow stops after opening the PR.
```

- [ ] **Step 2: Step 1 — recipe check and flow selection.** Replace the paragraph `Required: \`version\`, … Optional: \`release-scope\`.` (currently `commands/release-package.md:42-44`) with:

````markdown
Required (direct flow): `version`, `bump-auto`, `release`, `push-release`.
Required (PR flow): the same plus `tag-release`. Plus `bump-major` with
`--major` and `version-set` with `--version`. Optional: `package`,
`release-scope`.

Then pick the flow. Read whether `main` is protected:

```bash
gh api "repos/{owner}/{repo}/branches/main" --jq .protected
```

This endpoint needs only read access. Don't use `/branches/main/protection`:
it needs admin rights and answers `404` (looks unprotected) to everyone else.

| `main` protected | `tag-release` recipe | Flow |
| --- | --- | --- |
| `false` | any | **direct flow**: Steps 2–7 below, as always |
| `true` | present | **PR flow**: see [PR flow](#pr-flow-protected-main) |
| `true` | absent | **stop.** The repo is protected but has no `tag-release`: its `release` would tag off `main` and `push-release` would push at a protected `main`. Name the missing recipe and point at `/sync-ai-instructions` and agent-workflow #300 (split `release` / `tag-release` / tag-only `push-release`). Run nothing. |
| unknown (`gh` fails: not GitHub, no auth, offline) | any | ask with `AskUserQuestion` which flow to use. Recommend the PR flow if `tag-release` exists, otherwise the direct flow. Never guess silently. |
````

Keep the existing paragraph after it ("If `just` or the justfile is missing, or any required recipe is absent …"). Then reword the customer-parameter paragraph so it starts with "If `package` exists, check whether it takes a customer". After it, add:

```markdown
If neither `package` nor `release-scope` exists, a customer argument has no
effect. Say so in one line and continue.
```

- [ ] **Step 3: Step 6 — package optional.** Under the `just package [<customer>]` block, add:

```markdown
No `package` recipe → print "No `package` recipe — nothing to package, skipping."
and continue with Step 7.
```

- [ ] **Step 4: Step 7 — artifact check optional.** Change the artifact bullet to:
``- the artifact path from `package`'s output exists (`ls -l` it) — only when `package` ran``.
Change the summary wording so that it reads "artifact path (if packaged)".

- [ ] **Step 5: Step 3 — resume offer.** In the "Tag exists locally but not on origin" bullet, add: "Without a `package` recipe, offer only Step 7." Then add a pointer bullet:

```markdown
- PR flow only: see [Phase B](#phase-b--tag-a-later-run-on-main-after-the-merge)
  for the resume cases that apply there.
```

- [ ] **Step 6: Run the test.**

Run: `bash tests/run-release-package-doc-tests.sh`
Expected: still exit 1. Only the PR-flow assertions fail now (Task 3).

- [ ] **Step 7: Commit**

```bash
git add commands/release-package.md
git commit -m "fix(release-package): make package optional and pick the flow from branch protection (#662)"
```

---

### Task 3: PR flow section and recovery rows

**Files:** `commands/release-package.md`

- [ ] **Step 1: Insert the PR flow section** directly before `## Recovery table`:

````markdown
## PR flow (protected `main`)

Used when Step 1 finds `main` protected **and** a `tag-release` recipe
(the split recipes from agent-workflow #300: `release` commits on a branch and
does not tag, `tag-release` tags the merged commit on `main`, `push-release`
pushes the tag only). The merge belongs to the human, so the flow has two
phases, and the command ends after Phase A.

### Phase A — prepare the release PR (on `main`)

1. Step 2 preflight, unchanged.
2. A release already in flight? Run:

   ```bash
   gh pr list --state open --search "head:chore/release-v" --json number,headRefName,url
   ```

   If this finds any open PR, show it and stop. Merge or close it first. Do not
   bump a second time.
3. Resume check: if `just version` has no tag at all, go to **Phase B**.
4. Step 4 customer scope, then Step 5 bump, both unchanged. The bump only
   edits `VERSION`.
5. `git switch -c "chore/release-v<new>"`. The uncommitted bump moves along.
   Under #300, `release` refuses to run on `main`.
6. `just release`, with a long timeout. Then verify:
   - `git log -1 --format=%s` is `chore(release): v<new>`
   - `git rev-parse -q --verify refs/tags/v<new>` finds **nothing**

   A tag here means the repo's `release` predates the split. Stop and use
   the recovery table.
7. Ask with `AskUserQuestion` whether to push the branch and open the PR now
   (recommended) or leave it local.
8. On yes:

   ```bash
   git push -u origin "chore/release-v<new>"
   gh pr create --base main --title "chore(release): v<new>" --body "<body>"
   ```

   Body: version old → new, `git log --oneline <previous tag>..HEAD~1`, and
   "After merge: run `/release-package` again on `main` to tag the merge
   commit and push the tag."
9. End with the PR URL and: "After merge, run `/release-package` again on
   `main` to tag the merge commit and push the tag." Do not merge, and do not
   poll checks.

### Phase B — tag (a later run, on `main`, after the merge)

Entered from Phase A step 3 when, on a clean, up-to-date `main`, `just version`
**has no tag at all**, neither local nor on origin. The release PR has merged
and is waiting for its tag. In the direct flow this state cannot occur on a
clean tree, because `release` commits and tags together.

1. `just tag-release`. Its lineage check refuses a commit that is not on
   `origin/main` or whose `VERSION` does not match.
2. `just package [<customer>]`, only if the recipe exists (Step 6 rules).
3. Step 7 verify, then ask before `just push-release`. Under #300 it pushes
   the tag only. `release.yml` publishes the GitHub Release and moves the
   major tag.

If the tag exists locally but not on origin, Phase B resumes at step 2.
````

- [ ] **Step 2: Add the recovery rows** at the end of the `## Recovery table`:

```markdown
| PR flow: `just release` created a tag on the release branch | The repo's `release` predates the split (#300). Nothing is pushed. Show the stray tag and branch and let me decide: deleting a tag is a hard-rule action. Then sync the recipes (`/sync-ai-instructions`) |
| PR flow: `tag-release` lineage check fails | The release PR hasn't merged, or local `main` is stale. Pull `main` (tell me, don't pull yourself) and re-run. Never tag a branch commit |
| PR flow: an open `chore/release-v*` PR exists | A release is in flight. Merge or close it, then re-run |
```

- [ ] **Step 3: Update the frontmatter description** to `Cut a release and build its package via the repo's standard justfile recipes — bump → release → package (optional), then ask before push-release; release PR + tag-only push on a protected main`.

- [ ] **Step 4: Run the test**

Run: `bash tests/run-release-package-doc-tests.sh`
Expected: exit 0, all assertions pass.

- [ ] **Step 5: Commit**

```bash
git add commands/release-package.md
git commit -m "feat(release-package): release PR + tag-only push for protected main (#662)"
```

---

### Task 4: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** `bash tests/run-all.sh` → exit 0.
- [ ] **Step 2:** `shellcheck -x tests/run-release-package-doc-tests.sh` → no output.
- [ ] **Step 3:** `git diff origin/main --stat` → only `commands/release-package.md` and `tests/run-release-package-doc-tests.sh` changed. `justfile` must not appear.
