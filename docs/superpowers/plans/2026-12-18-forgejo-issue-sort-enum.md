# Forgejo issue fetches: `sort` enum, no `order` — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every Forgejo issues fetch in `commands/*.md` uses a valid `sort` enum value and no `order=`, guarded by a Layer-1 test.

**Architecture:** One new doc test scans `commands/*.md` for Forgejo issue-list fetches and checks their query string against the Forgejo enum; then a one-line edit per command makes it pass. No shared helper, no runtime code.

**Tech Stack:** Bash 5 (`set -euo pipefail`, `IFS=$'\n\t'`), grep/sed, Markdown.

**Spec:** [`docs/superpowers/specs/2026-12-18-forgejo-issue-sort-enum-design.md`](../specs/2026-12-18-forgejo-issue-sort-enum-design.md)

## Global Constraints

- Valid Forgejo issue `sort` values (verbatim): `relevance`, `latest`, `oldest`, `recentupdate`, `leastupdate`, `mostcomment`, `leastcomment`, `nearduedate`, `farduedate`. Default `latest`. There is **no** `order` parameter.
- Newest-first fetches use `sort=latest`; `/done` (recently updated closed issues) uses `sort=recentupdate`.
- Do not touch the GitHub (GraphQL `orderBy`) or Azure DevOps (WIQL) halves, the Forgejo `pulls?` calls, `docs/drafts/`, or `scripts/migrate-gh-issues-to-azdo.sh`.
- No CHANGELOG edit (git-cliff generates it from the commit).
- Test runner must be named `tests/run-*-tests.sh` so `tests/run-all.sh` discovers it, and must pass `shellcheck -x -e SC1091`.

## Review Focus

- A fetch line whose URL lacks `sort=` entirely is valid (server default `latest`) — the test must not flag it.
- `/queue`'s prose explaining that `sort=created&order=asc` is ignored is documentation, not a fetch — the test must scan only `tea api` lines, not prose.
- An empty scan (pattern drift, wrong path) must fail, not pass vacuously.
- `issues.md` has a prose sentence in its Azure DevOps section naming `sort=created&order=desc` — it must be reworded, or it re-teaches the bug.
- A fetch with two `sort=` occurrences (copy-paste) — every occurrence must be checked, not just the first.

---

### Task 1: Guard test for Forgejo issue sort parameters

**Files:** `tests/run-forgejo-issue-sort-tests.sh`

- Create: `tests/run-forgejo-issue-sort-tests.sh` (executable)

**Interfaces:**
- Produces: a Layer-1 runner, exit 0 all pass / 1 any failure, auto-discovered by `tests/run-all.sh`.

- [ ] **Step 1: Write the failing test**

Follow the shape of `tests/run-enrich-cost-rules-doc-tests.sh` (prelude, `pass`/`fail`, `FAIL_NAMES`, summary, `exit 1` on any failure). Assertions:

```bash
CMDS="$ROOT/commands"
ENUM='relevance|latest|oldest|recentupdate|leastupdate|mostcomment|leastcomment|nearduedate|farduedate'

# Every `tea api` line that fetches the Forgejo issue list.
mapfile -t fetches < <(grep -Hn 'tea api' "$CMDS"/*.md | grep -F 'repos/$repo/issues?')

# 1. scan is non-empty
[[ ${#fetches[@]} -gt 0 ]] && pass "found Forgejo issue fetches" \
  || fail "found Forgejo issue fetches" "no 'tea api … repos/\$repo/issues?' line in commands/*.md"

# 2. per line: no order=, and every sort= value is in the enum
for line in "${fetches[@]}"; do
  loc="${line%%:*}:$(cut -d: -f2 <<< "$line")"; loc="${loc#"$ROOT"/}"
  if grep -q '[?&]order=' <<< "$line"; then fail "$loc has no order=" "$line"; else pass "$loc has no order="; fi
  bad="$(grep -oE '[?&]sort=[^&" ]*' <<< "$line" | sed -E 's/^[?&]sort=//' | grep -vxE "$ENUM" || true)"
  if [[ -n "$bad" ]]; then fail "$loc sort is in the enum" "invalid: $bad"; else pass "$loc sort is in the enum"; fi
done

# 3. the intended values per command
expect() { grep -F 'repos/$repo/issues?' "$CMDS/$1" | grep -q "sort=$2\\b" \
  && pass "$1 uses sort=$2" || fail "$1 uses sort=$2"; }
for f in triage.md issues.md milestone.md parked.md roadmap.md; do expect "$f" latest; done
expect done.md recentupdate
expect queue.md oldest

# 4. issues.md prose no longer teaches the invalid pair
grep -q 'sort=created&order=desc' "$CMDS/issues.md" \
  && fail "issues.md prose names sort=latest" "still says sort=created&order=desc" \
  || pass "issues.md prose names sort=latest"
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-forgejo-issue-sort-tests.sh`
Expected: FAIL — `has no order=` and `sort is in the enum` fail for triage, issues, milestone, parked, roadmap, done; the five `sort=latest` / `done.md uses sort=recentupdate` expectations fail; `queue.md uses sort=oldest` passes.

- [ ] **Step 3: Lint**

Run: `shellcheck -x -e SC1091 tests/run-forgejo-issue-sort-tests.sh`
Expected: no output. (The single-quoted `'repos/$repo/issues?'` is a literal on purpose — add `# shellcheck disable=SC2016` with a reason comment if flagged.)

- [ ] **Step 4: Commit**

```bash
git add tests/run-forgejo-issue-sort-tests.sh
git commit -m "test(commands): guard Forgejo issue fetches against invalid sort/order (#331)"
```

### Task 2: Use the enum in every Forgejo issue fetch

**Files:** `commands/triage.md`, `commands/issues.md`, `commands/milestone.md`, `commands/parked.md`, `commands/roadmap.md`, `commands/done.md`

- Modify: `commands/triage.md:136`, `commands/issues.md:196`, `commands/milestone.md:377`, `commands/parked.md:254`, `commands/roadmap.md:200` — `&sort=created&order=desc` → `&sort=latest`
- Modify: `commands/done.md:41` — `&sort=updated&order=desc` → `&sort=recentupdate`
- Modify: `commands/issues.md:488` — prose "Forgejo orders with `sort=created&order=desc`" → "Forgejo orders with `sort=latest`"

**Interfaces:**
- Consumes: `tests/run-forgejo-issue-sort-tests.sh` from Task 1.

- [ ] **Step 1: Make the edits above** (line numbers as of `main` at enrichment; locate by the quoted strings if they have moved). Surrounding comments that say "newest first" stay — they are now true by intent, not by accident.

- [ ] **Step 2: Run the guard test**

Run: `bash tests/run-forgejo-issue-sort-tests.sh`
Expected: all ✓, exit 0.

- [ ] **Step 3: Confirm nothing else in `commands/` still carries the pair**

Run: `grep -rnE 'sort=(created|updated)|[?&]order=' commands/`
Expected: only `commands/queue.md`'s prose line explaining why `sort=created&order=asc` is ignored.

- [ ] **Step 4: Run the full suite**

Run: `bash tests/run-all.sh`
Expected: exit 0 (in particular `tests/run-backlog-milestone-tests.sh`, which executes the `/parked`, `/roadmap` and `/milestone` fences against stubs, still passes).

- [ ] **Step 5: Commit**

```bash
git add commands/triage.md commands/issues.md commands/milestone.md commands/parked.md commands/roadmap.md commands/done.md
git commit -m "fix(commands): use the Forgejo sort enum and drop order in issue fetches

Closes #331"
```
