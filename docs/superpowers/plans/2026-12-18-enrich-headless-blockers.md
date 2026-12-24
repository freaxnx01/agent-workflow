**`/enrich` headless blockers (#455) — Implementation Plan**

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fix the six still-open headless `/enrich` blockers from #455 in the GitHub and Headless sections of `commands/enrich.md`:

- read comments as JSON (D2);
- retry label edits and read them back (D3);
- always go through a PR in Step 5 (D1);
- resume a cut-off run from its pushed draft branch (D5);
- add a per-issue scratchpad rule (D4);
- let a refused compound snippet be split once (D6).

**Architecture:** Prompt edits to one Markdown command. Each change is pinned by an assertion in a new Layer-1 runner, `tests/run-enrich-robustness-doc-tests.sh`, which `tests/run-all.sh` finds by name. The assertion is written first.

**Tech Stack:** Bash 5, awk, Markdown.

**Spec:** [`docs/superpowers/specs/2026-12-18-enrich-headless-blockers-design.md`](../specs/2026-12-18-enrich-headless-blockers-design.md)

### Global constraints

- Edit only the `## Headless mode` and `## GitHub` sections of `commands/enrich.md`. Leave `## Forgejo`, `## Azure DevOps` and `commands/enrich-phased.md` unchanged.
- Do NOT edit any file under `.github/workflows/`.
- Keep every assertion of `tests/run-enrich-headless-doc-tests.sh`, `tests/run-enrich-reenrich-doc-tests.sh`, `tests/run-plan-size-tests.sh` and `tests/run-plan-workflows-tests.sh` passing, unchanged. The one allowed edit to an existing test is Task 2's fixture `cp` line.
- Never wrap `gh issue comment` in `with_backoff`. A retried comment can post a second lock comment, and Step 2.5's race check would read it as a competitor.
- No `producer | grep -q`, `grep -m`, or early-`exit` awk fed by a pipe in the new runner. Use here-strings (#660, #831; `tests/run-no-grep-q-pipe-tests.sh` enforces this).
- `shellcheck -x -e SC1091` must pass on every changed `.sh`, and `bash tests/run-all.sh` must pass in full.

### Review focus

- Every `gh issue edit $ISSUE --add-label/--remove-label` line in a `bash` fence of the two sections runs under `with_backoff`, and its fence sources `gh-retry.sh`.
- Step 5 contains no `:main` push. The unprotected path merges through `gh pr merge` only after checking the PR's file list.
- Step 2.6 routes all four draft states (merged PR / spec+plan / spec only / nothing) to the right step.

---

### Task 1: New runner; comments are read as JSON (D2)

**Files:** `tests/run-enrich-robustness-doc-tests.sh`, `commands/enrich.md`

- Create: `tests/run-enrich-robustness-doc-tests.sh`
- Modify: `commands/enrich.md` (GitHub Step 1, Step 2.5 re-check)

- [ ] **Step 1: Write the failing test**

Create `tests/run-enrich-robustness-doc-tests.sh` (mode `755`):

```bash
#!/usr/bin/env bash
#
# run-enrich-robustness-doc-tests.sh — Layer-1 checks on commands/enrich.md for
# the headless blockers of #455. The GitHub and Headless sections are prompts,
# not scripts, so these assert the shape each fix depends on:
#   D2  comments are read as JSON, never in flaky text mode;
#   D3  label edits run under with_backoff and are read back;
#   D1  Step 5 always goes through a PR on docs/enrich-<n>;
#   D5  a cut-off run resumes from its pushed draft branch;
#   D4  ad-hoc files go in a per-issue scratchpad subfolder;
#   D6  a refused compound snippet may be split once.
#
# Usage: tests/run-enrich-robustness-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/commands/enrich.md"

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

# slice <text> <start-regex> <stop-regex> — from the first line matching start
# up to, not including, the next line matching stop. Here-string input: an awk
# that exits early must never sit at the end of a pipe (#831).
slice() {
  awk -v a="$2" -v b="$3" '$0 ~ a {on=1; print; next} on && $0 ~ b {exit} on {print}' <<< "$1"
}

# fenced <text> — only the lines inside ```bash fences.
fenced() {
  awk '/^```bash$/{f=1; next} f && /^```$/{f=0; next} f' <<< "$1"
}

assert_has() { # <name> <text> <fixed-string>
  if grep -qF -- "$3" <<< "$2"; then pass "$1"; else fail "$1" "missing: $3"; fi
}
assert_lacks() { # <name> <text> <fixed-string>
  if grep -qF -- "$3" <<< "$2"; then fail "$1" "found: $3"; else pass "$1"; fi
}

doc="$(cat "$DOC")"
github="$(slice "$doc" '^## GitHub$' '^## ')"
headless="$(slice "$doc" '^## Headless mode$' '^## ')"
[[ -n "$github" && -n "$headless" ]] \
  || { printf 'could not slice the GitHub/Headless sections of %s\n' "$DOC" >&2; exit 1; }

# step <n> — the GitHub section's "### Step <n> — …", up to the next ##/### heading.
step() { slice "$github" "^### Step $1 " '^(## |### )'; }

# --- D2: comments as JSON ----------------------------------------------------

section "comments are read as JSON (D2)"

# shellcheck disable=SC2016  # literal doc text, not an expansion
assert_lacks "no text-mode comment read in the GitHub section" "$github" 'gh issue view $ISSUE --comments'
assert_has "Step 1 reads comments as JSON" "$(step 1)" '--json comments'
assert_has "Step 2.5's re-check reads comments as JSON" "$(step 2.5)" '--json comments'

# --- summary -----------------------------------------------------------------

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf '  failed: %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
```

Later tasks add their sections **above** the `# --- summary` line.

- [ ] **Step 2: Run it and watch it fail**

Run: `bash tests/run-enrich-robustness-doc-tests.sh`
Expected: exit 1, with these three failing:

- "no text-mode comment read in the GitHub section";
- "Step 1 reads comments as JSON";
- "Step 2.5's re-check reads comments as JSON".

- [ ] **Step 3: Change `commands/enrich.md`**

In GitHub `### Step 1 — Read the issue`, replace the fence body `gh issue view $ISSUE --comments` with:

```bash
gh issue view $ISSUE --json title,state,labels,body
gh issue view $ISSUE --json comments --jq '.comments[] | .createdAt + " " + .body'
```

Under the fence, add this paragraph:

> Read comments as JSON, never with text-mode `--comments`. Text mode intermittently prints nothing and exits 0 (#455). Step 1.5 would then see no lock comment and treat a held lock as stale.

In `### Step 2.5 — Acquire the enrichment lock`, replace the re-check fence body `gh issue view $ISSUE --comments` with the same `--json comments --jq …` line.

- [ ] **Step 4: Run it and watch it pass**

Run: `bash tests/run-enrich-robustness-doc-tests.sh`
Expected: exit 0, 3 passed.

- [ ] **Step 5: Commit**

```bash
git add tests/run-enrich-robustness-doc-tests.sh commands/enrich.md
git commit -m "fix(enrich): read issue comments as JSON, not flaky text mode (#455)"
```

---

### Task 2: Label edits are retried and read back (D3)

**Files:** `tests/run-enrich-robustness-doc-tests.sh`, `tests/run-plan-size-tests.sh`, `commands/enrich.md`

- Modify: `tests/run-enrich-robustness-doc-tests.sh` (new section)
- Modify: `tests/run-plan-size-tests.sh` (fixture: install `gh-retry.sh` into the fake `~/.claude/scripts/lib`)
- Modify: `commands/enrich.md` (headless escalation, Step 2.5 lock add, *Releasing early*, Step 6 size write, Step 6 label clear)

- [ ] **Step 1: Write the failing test**

Insert above `# --- summary` in `tests/run-enrich-robustness-doc-tests.sh`:

```bash
# --- D3: label edits retried and read back -----------------------------------

section "label edits are retried and read back (D3)"

both="$github"$'\n'"$headless"
edits="$(grep -E '^[[:space:]]*(with_backoff )?gh issue edit .*--(add|remove)-label' <<< "$(fenced "$both")" || true)"
bare="$(grep -Ev '^[[:space:]]*with_backoff gh issue edit' <<< "$edits" || true)"
if [[ -n "$edits" && -z "$bare" ]]; then
  pass "every label edit in a fence runs under with_backoff"
else
  fail "every label edit in a fence runs under with_backoff" "bare: $bare"
fi

# Each fence that calls with_backoff must source the helper itself: fences run
# as separate shells, so a function sourced in an earlier fence is gone.
unsourced="$(awk '
  /^```bash$/ { f = 1; wb = 0; src = 0; n++; next }
  f && /^```$/ { f = 0; if (wb && !src) print n; next }
  f && /with_backoff/ { wb = 1 }
  f && /gh-retry\.sh/ { src = 1 }
' <<< "$both")"
if [[ -z "$unsourced" ]]; then
  pass "every fence using with_backoff sources gh-retry.sh"
else
  fail "every fence using with_backoff sources gh-retry.sh" "fences: $unsourced"
fi

assert_lacks "comments are never retried" "$both" 'with_backoff gh issue comment'
assert_has "Step 2.5 reads the lock label back" "$(step 2.5)" 'index("enrichment-ongoing") != null'
assert_has "Step 6 reads the released lock back" "$(step 6)" 'index("enrichment-ongoing") == null'
```

- [ ] **Step 2: Run it and watch it fail**

Run: `bash tests/run-enrich-robustness-doc-tests.sh`
Expected: exit 1. These fail:

- "every label edit in a fence runs under with_backoff", listing the bare edits;
- "Step 2.5 reads the lock label back";
- "Step 6 reads the released lock back".

- [ ] **Step 3: Install the helper in the size-test fixture**

`tests/run-plan-size-tests.sh` runs the Step 6 "Write the size label" fence against a fake `$HOME`. That fence will source `gh-retry.sh`. Below the line `cp "$WORKFLOWS_LIB" "$WORK/home/.claude/scripts/lib/plan-workflows.sh"`, add:

```bash
cp "$ROOT/scripts/lib/gh-retry.sh" "$WORK/home/.claude/scripts/lib/gh-retry.sh"
```

Run: `bash tests/run-plan-size-tests.sh`
Expected: exit 0. Nothing has changed in the doc yet.

- [ ] **Step 4: Change `commands/enrich.md`**

In each fence below, put `source "$HOME/.claude/scripts/lib/gh-retry.sh"` on the first line. Then prefix every `gh issue edit … --add-label/--remove-label` line with `with_backoff `. Leave the `2>/dev/null || true` suffixes exactly as they are.

1. **Headless mode**, the escalation fence: `with_backoff gh issue edit $ISSUE --add-label needs-human --remove-label enrichment-ongoing`. Keep the `gh label create needs-human` line before it, and keep the read-back after it.
2. **Step 2.5**, the label-apply fence becomes:

   ```bash
   source "$HOME/.claude/scripts/lib/gh-retry.sh"
   with_backoff gh issue edit $ISSUE --add-label enrichment-ongoing
   gh issue view $ISSUE --json labels --jq '[.labels[].name] | index("enrichment-ongoing") != null'
   ```

   Below it, add: *"Anything but `true` means the lock did not land. Headless: follow [Never wait](#never-wait). Otherwise tell the user and stop."* <!-- markdownlint-disable-line MD051 -- verbatim quote of commands/enrich.md, where the anchor lives -->
3. ***Releasing early*** fence: `with_backoff gh issue edit $ISSUE --remove-label enrichment-ongoing`.
4. **Step 6 → Write the size label**: `with_backoff gh issue edit $ISSUE --add-label "size:$size" --remove-label "${others%,}"`. Put the `source` of `gh-retry.sh` after the existing `source … plan-size.sh` line.
5. **Step 6 → Clear the readiness labels**: wrap all three edits. Then append:

   ```bash
   gh issue view $ISSUE --json labels --jq '[.labels[].name] | index("enrichment-ongoing") == null'
   ```

   Anything but `true` means the lock is still held. That is the existing "tell the user the lock is still held" case.

Add one sentence after the Step 2.5 fence:

> `with_backoff` (`scripts/lib/gh-retry.sh`) retries transient failures such as `dial tcp … i/o timeout`. Label edits are idempotent and safe to retry. Comments are not: never wrap `gh issue comment`.

- [ ] **Step 5: Run the tests and watch them pass**

Run: `bash tests/run-enrich-robustness-doc-tests.sh && bash tests/run-enrich-headless-doc-tests.sh && bash tests/run-plan-size-tests.sh`
Expected: all three exit 0.

- [ ] **Step 6: Commit**

```bash
git add tests/run-enrich-robustness-doc-tests.sh tests/run-plan-size-tests.sh commands/enrich.md
git commit -m "fix(enrich): retry label edits on transient errors and read them back (#455)"
```

---

### Task 3: Step 5 always goes through a PR (D1)

**Files:** `tests/run-enrich-robustness-doc-tests.sh`, `commands/enrich.md`

- Modify: `tests/run-enrich-robustness-doc-tests.sh` (new section)
- Modify: `commands/enrich.md` (GitHub `### Step 5 — Push to remote`)

- [ ] **Step 1: Write the failing test**

Insert above `# --- summary`:

```bash
# --- D1: Step 5 always goes through a PR -------------------------------------

section "Step 5 always goes through a PR (D1)"

s5="$(step 5)"
assert_lacks "Step 5 never pushes at main" "$s5" ':main'
assert_lacks "the unprotected direct-push branch is gone" "$s5" 'push at main directly'
# shellcheck disable=SC2016  # literal doc text
assert_has "the draft branch is docs/enrich-\$ISSUE" "$s5" 'HEAD:docs/enrich-$ISSUE'
assert_has "Step 5 quotes the base rule" "$s5" 'All changes go through a PR, including docs-only ones'
assert_has "Step 5 names the classifier refusal" "$s5" 'Merge Without Review'
assert_has "the unprotected path checks the PR's files first" "$s5" '--name-only'
assert_has "Step 5 merges the PR" "$s5" 'gh pr merge'
```

- [ ] **Step 2: Run it and watch it fail**

Run: `bash tests/run-enrich-robustness-doc-tests.sh`
Expected: exit 1. Failing: "Step 5 never pushes at main", "the unprotected direct-push branch is gone", "the draft branch is docs/enrich-$ISSUE", "Step 5 quotes the base rule", "Step 5 names the classifier refusal", "the unprotected path checks the PR's files first".

- [ ] **Step 3: Rewrite GitHub Step 5**

Replace the body of `### Step 5 — Push to remote`, everything up to `### Step 5.5`, with the content below. Keep the "prove the files landed" fence and the "If a PR is required and you cannot merge it yet … Release the lock" paragraph word for word, at the end.

````markdown
The spec and plan reach `main`, which the implementing agent starts from, **always
through a PR**, whether `main` is protected or not. The base rule says: *"All changes
go through a PR, including docs-only ones. There is no trivial-edit exception."* A
direct push at an unprotected `main` breaks that rule. The auto-mode permission
classifier also refuses it as "Merge Without Review" (#455), so a headless run could
not take that path anyway.

Push the run's branch and open the PR. If Step 2.6 resumed an existing PR, skip the
`gh pr create`:

```bash
git fetch origin
git rebase origin/main
git push --force-with-lease -u origin HEAD:docs/enrich-$ISSUE
gh pr create --base main --head docs/enrich-$ISSUE --title "docs(<scope>): add spec and plan for #$ISSUE" --body "…"
```

`--force-with-lease` is safe here: `docs/enrich-$ISSUE` is this run's own branch,
and the rebase rewrote its checkpoint commits.

Then check whether `main` is protected:

```bash
gh api "repos/{owner}/{repo}/branches/main/protection" >/dev/null 2>&1 \
  && echo "protected" || echo "unprotected"
```

- **Protected:** wait for the required checks, then merge.
- **Unprotected:** merge right away. First confirm the PR touches only the spec and
  plan this run wrote:

```bash
gh pr diff docs/enrich-$ISSUE --name-only
gh pr merge docs/enrich-$ISSUE --rebase --delete-branch
```

If the file list shows anything else, do not merge. Say so, and stop as below.
````

- [ ] **Step 4: Run it and watch it pass**

Run: `bash tests/run-enrich-robustness-doc-tests.sh`
Expected: exit 0.

- [ ] **Step 5: Commit**

```bash
git add tests/run-enrich-robustness-doc-tests.sh commands/enrich.md
git commit -m "fix(enrich): always land spec and plan through a PR (#455)"
```

---

### Task 4: Resume a cut-off run from its pushed draft (D5)

**Files:** `tests/run-enrich-robustness-doc-tests.sh`, `commands/enrich.md`

- Modify: `tests/run-enrich-robustness-doc-tests.sh` (new section)
- Modify: `commands/enrich.md` (new GitHub `### Step 2.6`, Step 3 and Step 4 checkpoint pushes)

- [ ] **Step 1: Write the failing test**

Insert above `# --- summary`:

```bash
# --- D5: resume from the pushed draft ----------------------------------------

section "a cut-off run resumes from its pushed draft (D5)"

s26="$(step 2.6)"
# shellcheck disable=SC2016  # literal doc text
checkpoint='git push --force-with-lease -u origin HEAD:docs/enrich-$ISSUE'
# shellcheck disable=SC2016  # literal doc text
assert_has "Step 2.6 looks for the draft branch" "$s26" 'git ls-remote --heads origin docs/enrich-$ISSUE'
# shellcheck disable=SC2016  # literal doc text
assert_has "Step 2.6 looks for a PR in any state" "$s26" 'gh pr list --head docs/enrich-$ISSUE --state all'
assert_has "Step 2.6 cites why local drafts cannot survive" "$s26" 'autopilot-clone.sh'
assert_has "Step 2.6 routes a merged PR past Step 5" "$s26" 'Step 5.5'
assert_has "Step 3 checkpoints the spec" "$(step 3)" "$checkpoint"
assert_has "Step 4 checkpoints the plan" "$(step 4)" "$checkpoint"
assert_has "quick-mode specs carry their assumptions" "$(step 3)" '## Assumptions'
```

- [ ] **Step 2: Run it and watch it fail**

Run: `bash tests/run-enrich-robustness-doc-tests.sh`
Expected: exit 1. All seven D5 assertions fail.

- [ ] **Step 3: Add Step 2.6**

Insert this between the end of `### Step 2.5` and `### Step 3 — Brainstorm spec`:

````markdown
### Step 2.6 — Resume from a pushed draft

A run can be cut off mid-way (usage limit, crash, timeout). The next run picks up its
draft instead of starting over. Only **pushed** drafts count. The unattended lane
resets its checkout before every run (`checkout -B`, `reset --hard`, `clean -qfdx` in
`scripts/lib/autopilot-clone.sh`), so local files never survive. Steps 3 and 4 push
the branch `docs/enrich-$ISSUE` after each commit for this reason.

```bash
git fetch origin
git ls-remote --heads origin docs/enrich-$ISSUE
gh pr list --head docs/enrich-$ISSUE --state all --json number,state
```

- **A merged PR:** the spec and plan are already on `main`. Find them with
  `git log origin/main --name-only --grep "#$ISSUE" -- docs`, then go to Step 5.5.
- **The branch exists**, with or without an open PR:
  `git switch -C docs/enrich-$ISSUE origin/docs/enrich-$ISSUE`. Then list its drafts
  with `git diff --name-only origin/main...HEAD -- docs`.
  - **Spec and plan:** go to Step 5.
  - **Spec only:** go to Step 4.
  In quick mode, take the Assumptions and Consequences from the spec's own sections.
  Do not re-derive them.
- **Nothing:** `git switch -C docs/enrich-$ISSUE origin/main`, then continue with
  Step 3.

Reuse a draft only if its spec names this issue (`#$ISSUE`). If it doesn't, the branch
is someone else's. Stop and say so, following [Never wait](#never-wait) in headless
mode.
````

- [ ] **Step 4: Add the checkpoints**

At the end of `### Step 3 — Brainstorm spec`, append:

````markdown
**In quick mode the spec carries its own `## Assumptions` and `## Consequences`
sections**, in the format above. A resumed run (Step 2.6) reads them back from the
spec.

Commit the spec on `docs/enrich-$ISSUE` and push it as a checkpoint, so a cut-off
run leaves a draft Step 2.6 can resume:

```bash
git push --force-with-lease -u origin HEAD:docs/enrich-$ISSUE
```
````

At the end of `### Step 4 — Write implementation plan`, after the "Picking `<specs-dir>`" subsection, append the same checkpoint paragraph and fence, with "spec" replaced by "plan".

- [ ] **Step 5: Run it and watch it pass**

Run: `bash tests/run-enrich-robustness-doc-tests.sh`
Expected: exit 0.

- [ ] **Step 6: Commit**

```bash
git add tests/run-enrich-robustness-doc-tests.sh commands/enrich.md
git commit -m "feat(enrich): resume a cut-off run from its pushed draft branch (#455)"
```

---

### Task 5: Scratchpad rule and split compound snippets (D4, D6)

**Files:** `tests/run-enrich-robustness-doc-tests.sh`, `commands/enrich.md`

- Modify: `tests/run-enrich-robustness-doc-tests.sh` (new section)
- Modify: `commands/enrich.md` (new GitHub `### Scratch files`, Step 7, Headless `### Never wait`)

- [ ] **Step 1: Write the failing test**

Insert above `# --- summary`:

```bash
# --- D4 / D6: scratchpad and compound snippets -------------------------------

section "scratchpad subfolder and compound snippets (D4, D6)"

scratch="$(slice "$github" '^### Scratch files$' '^(## |### )')"
# shellcheck disable=SC2016  # literal doc text
assert_has "ad-hoc files go in a per-issue scratchpad subfolder" "$scratch" '<scratchpad>/enrich-$ISSUE/'
assert_has "no helper script named after a stdlib module" "$scratch" 'standard-library module'
assert_has "Python helpers run isolated" "$scratch" 'python3 -I'
assert_has "Step 7 removes the subfolder" "$(step 7)" '<scratchpad>/enrich-'

never="$(slice "$headless" '^### Never wait$' '^(## |### )')"
assert_has "a refused compound snippet may be split once" "$never" 'separate plain commands'
assert_has "a refused plain command still stops" "$never" 'single plain command'
```

- [ ] **Step 2: Run it and watch it fail**

Run: `bash tests/run-enrich-robustness-doc-tests.sh`
Expected: exit 1. The six D4/D6 assertions fail.

- [ ] **Step 3: Change `commands/enrich.md`**

Insert this directly before `### Step 1 — Read the issue` in the GitHub section:

```markdown
### Scratch files

Parallel enrich subagents share one session scratchpad. Each subagent has its own
checkout, and the snippets' own files (`plan-size.txt`, `orig-body.md`, …) stay in
it. Anything ad hoc goes in `<scratchpad>/enrich-$ISSUE/`, never in the scratchpad
root. Never name a helper script after a standard-library module: an `inspect.py` in
a shared directory broke `numpy` imports for other agents (#455). Run Python helpers
with `python3 -I`.
```

In `### Step 7 — Confirm`, add one bullet: *"Delete `<scratchpad>/enrich-$ISSUE/` if this run created it."*

In Headless `### Never wait`, after item 1 ("Do not retry it with variations…"), insert a paragraph. Leave the existing items and their numbering unchanged:

> **Exception: splitting a compound snippet.** The permission layer may refuse a **compound** snippet: one that runs `source`, a `&&` chain, or a `for` loop calling `gh`. If it does, run its parts once as separate plain commands. That is splitting, not retrying with variations. If a single plain command is refused, the rule above applies.

- [ ] **Step 4: Run the tests and watch them pass**

Run: `bash tests/run-enrich-robustness-doc-tests.sh && bash tests/run-enrich-headless-doc-tests.sh`
Expected: both exit 0.

- [ ] **Step 5: Commit**

```bash
git add tests/run-enrich-robustness-doc-tests.sh commands/enrich.md
git commit -m "fix(enrich): per-issue scratchpad rule; allow splitting refused compound snippets (#455)"
```

---

### Task 6: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Lint**

Run: `shellcheck -x -e SC1091 tests/run-enrich-robustness-doc-tests.sh tests/run-plan-size-tests.sh`
Expected: no output, exit 0.

- [ ] **Step 2: Full Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: exit 0. The output includes `run-enrich-robustness-doc-tests.sh`, which `tests/run-all.sh` discovered by name.

- [ ] **Step 3: Scope check**

Run: `git diff --stat origin/main -- commands tests`
Expected: only these three files appear:

- `commands/enrich.md`;
- `tests/run-enrich-robustness-doc-tests.sh`;
- `tests/run-plan-size-tests.sh`.

Run `git diff origin/main -- commands/enrich.md` and check that no hunk lies below the `## Forgejo` heading.
