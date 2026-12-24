# Session-Continuity Consolidation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Fold `/loose-ends` into `/wrap-up` as a read-only `--dry-run` mode, and leave a one-release redirect stub (#200).

**Architecture:** The commands are Markdown prompts, so the change is prompt text plus a Layer-1 doc test that pins the contract. `commands/wrap-up.md` owns the scan and both modes. `commands/loose-ends.md` becomes a redirect. The `reclaim-memory` skill and the command listings move to the new form in the same PR.

**Tech Stack:** Markdown commands, Bash 5 doc tests.

**Spec:** `docs/superpowers/specs/2026-12-18-session-continuity-consolidation-design.md`

## Global Constraints

- `--dry-run` writes, stages, commits and pushes nothing.
- The reply when nothing is open is exactly `Nothing outstanding.`
- `/wrap-up` without arguments behaves as before.
- `/handoff`, `/pickup` and `/todo` keep their names and files. Do not edit them.
- Do not edit `skills/context-usage/scripts/reset.py`: it sends only `/handoff`, `/clear` and `/pickup`, which all stay.
- Do not edit `docs/generated/`, `docs/DECISIONS.md` or older specs and plans.
- Tests feed `grep` from a file or a here-string, never `... | grep -q` (`tests/run-no-grep-q-pipe-tests.sh`).

## Review Focus

- A mistyped flag (`/wrap-up --dryrun`) must stop, not run the mode that pushes. Pinned in Task 1.
- `/loose-ends` typed out of habit must stay read-only, even if the model drops the argument. Pinned in Task 1.
- A probe sent to an old session that still holds the previous `/wrap-up` must not commit `TODO.md`. Pinned in Task 2.
- `/wrap-up <free text>` must still work as extra context. Pinned in Task 1.
- A later rename of `/handoff` or `/pickup` must not silently break `reset.py`. Pinned in Task 2.

---

### Task 1: `/wrap-up --dry-run` and the `/loose-ends` stub

**Files:** `commands/wrap-up.md`, `commands/loose-ends.md`, `tests/run-wrap-up-dry-run-doc-tests.sh`

- Modify: `commands/wrap-up.md`
- Modify: `commands/loose-ends.md`
- Test: `tests/run-wrap-up-dry-run-doc-tests.sh`

**Interfaces:**

- Produces: the invocation `/wrap-up --dry-run`, and the test helper `check NAME FILE PATTERN` used by Tasks 2 and 3.

- [ ] **Step 1: Write the failing test.** Create the executable file `tests/run-wrap-up-dry-run-doc-tests.sh` with the prelude, `PASS`/`FAIL` counters, `pass`/`fail` and closing summary of `tests/run-enrich-cost-rules-doc-tests.sh`, and these assertions:

```bash
WRAP="$ROOT/commands/wrap-up.md"
STUB="$ROOT/commands/loose-ends.md"

# check NAME FILE PATTERN — FILE contains the fixed string PATTERN, line wraps ignored.
check() {
  local name="$1" file="$2" pattern="$3" text
  text="$(tr -s '[:space:]' ' ' < "$file")"
  if grep -qF -- "$pattern" <<< "$text"; then pass "$name"; else fail "$name" "no match for: $pattern"; fi
}

check "wrap-up hints the flag"          "$WRAP" 'argument-hint: "[--dry-run]"'
check "wrap-up reads its arguments"     "$WRAP" '$ARGUMENTS'
check "wrap-up has a dry-run section"   "$WRAP" '## Dry run'
check "dry run is read-only"            "$WRAP" 'Do not write, stage, commit or push anything.'
check "dry run keeps the empty reply"   "$WRAP" '"Nothing outstanding."'
check "an unknown flag stops"           "$WRAP" 'Any other argument starting with `--`'
check "free text is extra context"      "$WRAP" 'extra context'
check "stub redirects"                  "$STUB" '/wrap-up --dry-run'
check "stub is read-only by itself"     "$STUB" 'Do not write, stage, commit or push anything.'
check "stub stays out of the context"   "$STUB" 'disable-model-invocation: true'
check "stub says it is deprecated"      "$STUB" 'description: Deprecated'
```

Put `# shellcheck disable=SC2016  # literal $ARGUMENTS and backticks` above the first `check` call that needs it.

- [ ] **Step 2: Run it.** `bash tests/run-wrap-up-dry-run-doc-tests.sh` → exit 1, with `wrap-up hints the flag` among the failures.

- [ ] **Step 3: Edit `commands/wrap-up.md`.** Replace everything from the top of the file through step 1 (`1. **Identify loose ends** …`) with the text below. Steps 2 to 4 and the closing *Related* note stay as they are.

```markdown
---
description: End the session — write loose ends to TODO.md and push, or only list them with --dry-run
argument-hint: "[--dry-run]"
---

Review what has happened in this session and write any unfinished work to `TODO.md`
in the repo root. With `--dry-run`, only list it.

Arguments: `$ARGUMENTS`

- Contains `--dry-run`: follow **Dry run** below and nothing else.
- Any other argument starting with `--`: say the flag is unknown and stop. The default
  mode pushes, so a mistyped flag must not reach it.
- Other text: treat it as extra context for the scan.

## The scan

A loose end is anything started but not finished: edits not saved or committed, tests
not run or failing, commands queued, follow-ups I asked for, TODOs left open, agent PRs
still in flight.

## Dry run

Do the scan and list the loose ends, one line each. Do not write, stage, commit or push
anything. If nothing is open, just say "Nothing outstanding." Be terse. No preamble.

## Steps

1. **Identify loose ends**: do the scan above.
```

- [ ] **Step 4: Replace `commands/loose-ends.md`** with:

```markdown
---
description: Deprecated — use /wrap-up --dry-run
disable-model-invocation: true
---

`/loose-ends` is now `/wrap-up --dry-run`. This redirect stays for one release.

Run the `wrap-up` command with the argument `--dry-run`. If you cannot invoke it, read
`~/.claude/commands/wrap-up.md` and follow only its **Dry run** section.

Do not write, stage, commit or push anything.

End with this line: "`/loose-ends` is deprecated, use `/wrap-up --dry-run`."
```

- [ ] **Step 5: Run it again.** `bash tests/run-wrap-up-dry-run-doc-tests.sh` → exit 0, `failed: 0`.

- [ ] **Step 6: Commit.**

```bash
git add commands/wrap-up.md commands/loose-ends.md tests/run-wrap-up-dry-run-doc-tests.sh
git commit -m "feat(commands): fold /loose-ends into /wrap-up --dry-run"
```

### Task 2: Move the `reclaim-memory` probe and pin `reset.py`

**Files:** `skills/reclaim-memory/SKILL.md`, `tests/run-wrap-up-dry-run-doc-tests.sh`

- Modify: `skills/reclaim-memory/SKILL.md`
- Test: `tests/run-wrap-up-dry-run-doc-tests.sh`

**Interfaces:**

- Consumes: `/wrap-up --dry-run` and `check NAME FILE PATTERN` from Task 1.

- [ ] **Step 1: Write the failing test.** Add before the summary:

```bash
RECLAIM="$ROOT/skills/reclaim-memory/SKILL.md"
RESET="$ROOT/skills/context-usage/scripts/reset.py"

check "reclaim-memory probes with a self-contained read-only prompt" "$RECLAIM" \
  '"/wrap-up --dry-run (read-only: list loose ends, do not write, commit or push)"'

# Every custom command reset.py sends must exist. /clear is a Claude Code built-in.
mapfile -t sent < <(sed -nE 's/.*"prompt", pane, "\/([a-z-]+)".*/\1/p' "$RESET" | sort -u)
if (( ${#sent[@]} > 0 )); then pass "found the commands reset.py sends"; else fail "found the commands reset.py sends"; fi
for cmd in "${sent[@]}"; do
  [[ "$cmd" == clear ]] && continue
  if [[ -f "$ROOT/commands/$cmd.md" ]]; then pass "reset.py sends an existing /$cmd"; else fail "reset.py sends an existing /$cmd"; fi
done
```

- [ ] **Step 2: Run it.** `bash tests/run-wrap-up-dry-run-doc-tests.sh` → exit 1. Only the `reclaim-memory probes …` check fails; the `/handoff` and `/pickup` checks already pass.

- [ ] **Step 3: Edit `skills/reclaim-memory/SKILL.md`.**
  - Frontmatter `description`: `running /loose-ends and /handoff in them` becomes `running /wrap-up --dry-run and /handoff in them`.
  - Heading `## 4. /loose-ends, then /handoff` becomes `## 4. /wrap-up --dry-run, then /handoff`.
  - The `Send …` paragraph becomes:

```markdown
Send the read-only probe to the eligible idle or done panes in parallel, then read the
replies:

`herdr agent prompt <pane> "/wrap-up --dry-run (read-only: list loose ends, do not write, commit or push)" --wait --timeout 400000`

Keep the text in parentheses. An old session may still hold the previous `/wrap-up`,
which has no dry-run mode and commits and pushes `TODO.md`. Never send a bare
`/wrap-up` as a probe.
```

  - In the paragraph starting `` `--wait` can return ``, `the read showed` `` `/loose-ends` `` `still in the input line` becomes `the read showed the slash command still in the input line`.

- [ ] **Step 4: Run it again.** `bash tests/run-wrap-up-dry-run-doc-tests.sh` → exit 0. `bash tests/run-link-skills-tests.sh` → exit 0.

- [ ] **Step 5: Commit.**

```bash
git add skills/reclaim-memory/SKILL.md tests/run-wrap-up-dry-run-doc-tests.sh
git commit -m "refactor(skills): probe panes with /wrap-up --dry-run"
```

### Task 3: Update the command listings and the changelog

**Files:** `README.md`, `commands/README.md`, `commands/commands.md`, `partials/README.md`, `CHANGELOG.md`, `tests/run-wrap-up-dry-run-doc-tests.sh`

- Modify: `README.md`
- Modify: `commands/README.md`
- Modify: `commands/commands.md`
- Modify: `partials/README.md`
- Modify: `CHANGELOG.md`
- Test: `tests/run-wrap-up-dry-run-doc-tests.sh`

**Interfaces:**

- Consumes: `/wrap-up --dry-run` from Task 1.

- [ ] **Step 1: Write the failing test.** Add before the summary:

```bash
# Only the stub itself may still name the old command.
stale="$(cd "$ROOT" && grep -rlF -- '/loose-ends' README.md commands skills partials hooks setup | grep -vxF 'commands/loose-ends.md' || true)"
if [[ -z "$stale" ]]; then pass "no living file names /loose-ends"; else fail "no living file names /loose-ends" "$stale"; fi
check "commands/README.md lists the dry run"   "$ROOT/commands/README.md"   '/wrap-up` (`--dry-run`'
check "commands/commands.md chains the dry run" "$ROOT/commands/commands.md" '`/wrap-up --dry-run` → `/clear-check`'
```

- [ ] **Step 2: Run it.** `bash tests/run-wrap-up-dry-run-doc-tests.sh` → exit 1. The stale check lists `README.md`, `commands/README.md`, `commands/commands.md` and `partials/README.md`.

- [ ] **Step 3: Edit the listings.**
  - `README.md`: in the `commands/` tree, drop `/loose-ends` from the `*.md` line.
  - `commands/README.md`: the session line becomes ``**Session hygiene**: `/clear-check` · `/todo` · `/wrap-up` (`--dry-run` only lists the loose ends)``.
  - `commands/commands.md`: in the *Session continuity (clear & resume)* chain, `` `/loose-ends` `` becomes `` `/wrap-up --dry-run` ``.
  - `partials/README.md`: in the *Looking for slash commands* note, `` `/loose-ends` `` becomes `` `/wrap-up` ``.

- [ ] **Step 4: Add the changelog entries** under `## [Unreleased]` in `CHANGELOG.md`, `Added` and `Deprecated` above the existing `### Fixed`. Reuse a heading if it already exists:

```markdown
### Added

- **commands:** `/wrap-up --dry-run` lists the session's loose ends without writing,
  committing or pushing anything (#200).

### Deprecated

- **commands:** `/loose-ends` is a redirect to `/wrap-up --dry-run` and goes away one
  release after this one (#200).
```

- [ ] **Step 5: Run the full suite.** `bash tests/run-wrap-up-dry-run-doc-tests.sh` → exit 0. `just test` → exit 0, including `run-handoff-resume-tests.sh` and `run-handoff-index-tests.sh`. `just lint` → clean.

- [ ] **Step 6: Commit.**

```bash
git add README.md commands/README.md commands/commands.md partials/README.md CHANGELOG.md tests/run-wrap-up-dry-run-doc-tests.sh
git commit -m "docs(commands): list /wrap-up --dry-run instead of /loose-ends"
```
