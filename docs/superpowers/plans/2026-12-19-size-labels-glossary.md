# Size labels glossary entry (#578) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `docs/glossary.md` defines the `size:s` / `size:m` / `size:l` labels: what they mean, who sets and reads them, why there is no `xl`, and that they do not feed the turn budget. A Layer-1 doc test pins the entry.

**Architecture:** This is a docs-only change plus one new doc test. The labels themselves, `scripts/lib/plan-size.sh`, `scripts/ensure-issue-labels.sh` and `/enrich` Step 5.6 already exist (#694) and are not touched.

**Tech Stack:** Markdown, Bash 5 doc tests (`tests/run-all.sh` discovers `run-*-tests.sh` automatically).

**Spec:** `docs/superpowers/specs/2026-12-19-size-labels-glossary-design.md`

## Global Constraints

- Do not edit `scripts/lib/plan-size.sh`, `scripts/ensure-issue-labels.sh`, `scripts/classify-turns.sh` or `commands/enrich.md`.
- Do not copy the size thresholds into the glossary. Reference `scripts/lib/plan-size.sh` instead.
- Do not touch any other repository. The game-rhyflitzer label tidy is a human decision.
- The script prelude stays `set -euo pipefail` / `IFS=$'\n\t'`, and the script must be shellcheck-clean (`shellcheck -x -e SC1091`).
- Never modify a test assertion to make it pass.

---

### Task 1: Glossary entry, test first

**Files:** `tests/run-glossary-size-doc-tests.sh`, `docs/glossary.md`

- [ ] **Step 1: Write the failing test.** Create `tests/run-glossary-size-doc-tests.sh` and run `chmod +x` on it:

```bash
#!/usr/bin/env bash
#
# run-glossary-size-doc-tests.sh — Layer-1 checks on docs/glossary.md's
# "## Size label" entry (#578). The entry is the one human-readable definition
# of the size:s|m|l labels; these assert it names all three, points at the
# single source of the thresholds, and records the two decisions (#694 folded
# xl into l; size does not feed classify-turns.sh).
#
# Usage: tests/run-glossary-size-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOC="$ROOT/docs/glossary.md"

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  return 0
}

section="$(awk '/^## Size label$/{on=1; print; next} on && /^## /{exit} on{print}' "$DOC")"
[[ -n "$section" ]] || { printf 'no "## Size label" section in %s\n' "$DOC" >&2; exit 1; }

check() {
  local name="$1" needle="$2"
  if grep -qF -- "$needle" <<<"$section"; then pass "$name"; else fail "$name"; fi
}

check "names size:s"                       '`size:s`'
check "names size:m"                       '`size:m`'
check "names size:l"                       '`size:l`'
check "points at the threshold source"     'scripts/lib/plan-size.sh'
check "size:l means split before dispatch" 'split before dispatch'
check "names who sets it"                  '/enrich'
check "says why there is no xl"            'no `size:xl`'
check "records the turn-budget decision"   'classify-turns.sh'

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed: %s\n' "${FAIL_NAMES[*]}"
  exit 1
fi
```

- [ ] **Step 2: Run it and confirm it fails.** Run `tests/run-glossary-size-doc-tests.sh`. Expected: exit 1, with `no "## Size label" section in .../docs/glossary.md`.

- [ ] **Step 3: Add the glossary entry.** Append the following to the end of `docs/glossary.md`, after the `## SDLC` entry, with one blank line between them:

```markdown
## Size label

`size:s`, `size:m`, `size:l` — how big an enriched issue's plan is.
`/enrich` sets exactly one of them (Step 5.6), measured from the committed
plan's task and file counts. A human may set or override one by hand.
Thresholds, colours and descriptions live in
[`scripts/lib/plan-size.sh`](../scripts/lib/plan-size.sh), the single source
`scripts/ensure-issue-labels.sh` and `/enrich` both read.

- `size:s` — a small plan, a quick win.
- `size:m` — everything between the other two. An unlabelled issue counts as `m`.
- `size:l` — split before dispatch. Interactive `/enrich` offers a split into
  sub-issues; headless `/enrich` escalates to `needs-human`.

Bridge's dispatch ladder is the reader: `sizeRank` sorts `s` before `m`
before `l` and compares names case-insensitively. There is no `size:xl`:
`sizeRank` would rank it as `m`, ahead of `size:l`, so the old "epic-sized"
meaning was folded into `size:l` (#694).

The size is informational for the turn budget. `classify-turns.sh` counts the
plan's task headings itself and takes an explicit `turns:<N>` override, so
feeding the size in as well would count the same signal twice.
```

- [ ] **Step 4: Run the test and confirm it passes.** Run `tests/run-glossary-size-doc-tests.sh`. Expected: `8 passed, 0 failed`, exit 0.

- [ ] **Step 5: Commit.**

```bash
git add tests/run-glossary-size-doc-tests.sh docs/glossary.md
git commit -m "docs(glossary): define size:s/m/l labels" -m "Closes #578"
```

### Task 2: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Lint the new script.** Run `shellcheck -x -e SC1091 tests/run-glossary-size-doc-tests.sh`. Expected: no output.

- [ ] **Step 2: Lint the Markdown.** Run `npx --yes markdownlint-cli2 docs/glossary.md` (the repo's config is `.markdownlint-cli2.yaml`). Expected: 0 errors. If `npx` is unavailable on the runner, skip this step and say so in the PR.

- [ ] **Step 3: Run the full suite.** Run `tests/run-all.sh`. Expected: every suite passes, including `run-glossary-size-doc-tests.sh`.
