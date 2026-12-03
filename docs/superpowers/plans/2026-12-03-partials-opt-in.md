# Partials: factory defaults vs. opt-in — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `setup/link-partials.sh` installs only the five factory-default partials, adds the opt-in partials a user lists in `~/.claude/agent-workflow-partials.conf`, and auto-seeds that file once on machines that already import opt-in partials.

**Architecture:** A new in-repo manifest `partials/defaults.txt` names the defaults; any other `partials/*.md` (except `README.md`) is opt-in. The installer resolves the selected set (defaults ∪ conf) **before** touching `CLAUDE.md`, and the rest of its normalize/append pipeline is unchanged. A one-time seed step reads the existing managed block and writes the conf file when the conf file is missing.

**Tech Stack:** Bash 5 (`set -euo pipefail`), awk, grep, sort. There are no new dependencies, and no `rg`, because the installer runs on fresh machines.

**Spec:** [`docs/superpowers/specs/2026-12-03-partials-opt-in-design.md`](../specs/2026-12-03-partials-opt-in-design.md)

## Global Constraints

- Defaults, exactly: `decision-interview`, `scope-boundary`, `skill-authoring`, `subagent-driven-default`, `temp-files`.
- Opt-in, exactly: `email-style`, `german-correspondence`, `response-formatting`, `task-checklist`, plus any partial added later that is not listed in `defaults.txt`.
- User list file path: `$HOME/.claude/agent-workflow-partials.conf`.
- List-file format, shared by `defaults.txt` and the conf: one name per line. The `.md` suffix is optional. `#` starts a comment, and blank lines and surrounding whitespace are ignored. **CR characters are stripped**, because the file may be edited on Windows.
- A missing conf means defaults only. An unknown name in the conf → exit 1, naming it on stderr, before `CLAUDE.md` is written.
- The installer never overwrites an existing conf.
- The block stays sorted by name and re-runs stay byte-idempotent.
- `@`-import paths are unchanged: `@~/repos/github/freaxnx01/public/agent-workflow/partials/<name>.md`.
- Keep the existing guarantees: the legacy-block sweep, the stray-`@`-line sweep, and unrelated user content preserved in order.
- No change to `setup/bootstrap.sh`. It already forwards to `link-partials.sh --no-sync`.

## Review Focus

- **A conf file saved with CRLF line endings** (edited on Win11) must behave exactly like LF. Covered by a test in Task 1.
- **A name listed twice, or a default listed in the conf,** must appear once in the block. Covered by a test in Task 1.
- **`README` listed in the conf** is rejected as unknown, not imported. Covered by a test in Task 1.
- **A conf that exists but holds only comments** means defaults only, and the seed step never rewrites it. Covered by a test in Task 2.
- **Opt-in `@`-lines outside the managed block** (stray lines) don't feed the seed; only the block counts. They are still swept, as today. Covered by a test in Task 2.

---

### Task 1: Defaults manifest + conf-driven selection

**Files:**
- Create: `partials/defaults.txt`
- Modify: `setup/link-partials.sh` (header comment; step 3 "Enumerate the partials", currently lines 70–83)
- Modify: `tests/run-script-tests.sh`, the `setup/link-partials.sh` section (currently ~4441–4527) and the bootstrap assertion (~4609)
- Modify: `partials/README.md`, `README.md` (partials table, ~171–183)

**Interfaces:**
- Produces (in `link-partials.sh`):
  - `CONF_FILE="$HOME/.claude/agent-workflow-partials.conf"`, a top-level constant.
  - `read_name_list <file>`: prints normalized names (comments, CR and whitespace stripped, trailing `.md` removed, blank lines dropped) to stdout, one per line. It prints nothing if the file has no entries.
  - `is_partial <name>`: exit 0 when `$SRC_DIR/<name>.md` exists and `<name>` ≠ `README`.
  - Array `DEFAULTS` (names), array `SELECTED` (names, `sort -u`), and `PARTIALS` (the `@` paths built from `SELECTED`, same as today).
- Error strings (stderr, exit 1), exact text for tests:
  - `✗ missing or empty $SRC_DIR/defaults.txt`
  - `✗ defaults.txt names a missing partial: <name>`
  - `✗ unknown partial in $CONF_FILE: <name>`

- [ ] **Step 1: Write the failing tests.** Replace the "Fresh machine" assertions and add new cases in the `setup/link-partials.sh` section:

```bash
LP_P="@~/repos/github/freaxnx01/public/agent-workflow/partials"

# Fresh machine: empty HOME -> the five defaults only, no conf written.
lp_home1="$(mktemp -d)"
env HOME="$lp_home1" bash "$LINK_PARTIALS" --no-sync >/dev/null 2>&1
lp_md1="$(cat "$lp_home1/.claude/CLAUDE.md")"
assert_contains "$lp_md1" \
  "<!-- BEGIN provisioned:claude-partials (managed by setup/link-partials.sh) -->" \
  "fresh HOME -> managed block created"
for d in decision-interview scope-boundary skill-authoring subagent-driven-default temp-files; do
  assert_contains "$lp_md1" "$LP_P/$d.md" "fresh HOME -> default $d imported"
done
for o in email-style german-correspondence response-formatting task-checklist; do
  assert_not_contains "$lp_md1" "$LP_P/$o.md" "fresh HOME -> opt-in $o NOT imported"
done
assert_not_contains "$lp_md1" "partials/README.md" "fresh HOME -> README.md is not imported"
assert_equals "$([ -e "$lp_home1/.claude/agent-workflow-partials.conf" ] && echo yes || echo no)" "no" \
  "fresh HOME -> no conf file written"

# Opt-in via conf: with/without .md, comment, blank line, CRLF, duplicate, a default listed.
lp_home4="$(mktemp -d)"; mkdir -p "$lp_home4/.claude"
printf '# my picks\r\n\r\ngerman-correspondence\r\n  email-style.md  \r\ngerman-correspondence\r\nscope-boundary\r\n' \
  > "$lp_home4/.claude/agent-workflow-partials.conf"
env HOME="$lp_home4" bash "$LINK_PARTIALS" --no-sync >/dev/null 2>&1
lp_md4="$(cat "$lp_home4/.claude/CLAUDE.md")"
assert_contains "$lp_md4" "$LP_P/german-correspondence.md" "conf -> opt-in added (CRLF tolerated)"
assert_contains "$lp_md4" "$LP_P/email-style.md" "conf -> name with .md + whitespace accepted"
assert_not_contains "$lp_md4" "$LP_P/task-checklist.md" "conf -> unlisted opt-in stays out"
assert_equals "$(grep -c 'partials/german-correspondence.md' "$lp_home4/.claude/CLAUDE.md")" "1" \
  "conf -> duplicate entry imported once"
assert_equals "$(grep -c 'partials/scope-boundary.md' "$lp_home4/.claude/CLAUDE.md")" "1" \
  "conf -> default listed in conf imported once"

# Unknown name (and README) -> hard fail, CLAUDE.md untouched.
for bad in no-such-partial README; do
  lp_home5="$(mktemp -d)"; mkdir -p "$lp_home5/.claude"
  printf 'keep me\n' > "$lp_home5/.claude/CLAUDE.md"
  printf '%s\n' "$bad" > "$lp_home5/.claude/agent-workflow-partials.conf"
  lp_err="$(env HOME="$lp_home5" bash "$LINK_PARTIALS" --no-sync 2>&1 >/dev/null || true)"
  lp_ec="$(run_capture_ec env HOME="$lp_home5" bash "$LINK_PARTIALS" --no-sync)"
  assert_equals "$lp_ec" "1" "conf names '$bad' -> exit 1"
  assert_contains "$lp_err" "unknown partial in" "conf names '$bad' -> error says unknown partial"
  assert_contains "$lp_err" "$bad" "conf names '$bad' -> error names it"
  assert_equals "$(cat "$lp_home5/.claude/CLAUDE.md")" "keep me" "conf names '$bad' -> CLAUDE.md untouched"
done

# Idempotency with a conf present.
cp "$lp_home4/.claude/CLAUDE.md" "$lp_home4/snapshot"
env HOME="$lp_home4" bash "$LINK_PARTIALS" --no-sync >/dev/null 2>&1
assert_equals "$(diff -q "$lp_home4/snapshot" "$lp_home4/.claude/CLAUDE.md" >/dev/null && echo same || echo diff)" "same" \
  "re-run with conf is byte-idempotent"

# Manifest guards (scratch repo copy): defaults.txt missing, and naming a missing file.
lp_s2="$(mktemp -d)"; mkdir -p "$lp_s2/setup" "$lp_s2/partials"
cp "$LINK_PARTIALS" "$lp_s2/setup/link-partials.sh"
printf 'x\n' > "$lp_s2/partials/scope-boundary.md"
assert_equals "$(run_capture_ec env HOME="$(mktemp -d)" bash "$lp_s2/setup/link-partials.sh" --no-sync)" "1" \
  "defaults.txt missing -> exit 1"
printf 'scope-boundary\nghost\n' > "$lp_s2/partials/defaults.txt"
lp_err2="$(env HOME="$(mktemp -d)" bash "$lp_s2/setup/link-partials.sh" --no-sync 2>&1 >/dev/null || true)"
assert_contains "$lp_err2" "defaults.txt names a missing partial: ghost" "defaults.txt names missing file -> named"
```

In the existing "Migration" case, keep the `task-checklist` "new paths present" assertion. It only stays green once Task 2 lands, so for Task 1 change it to assert `$LP_P/skill-authoring.md` instead (a default). In the bootstrap section, change the `task-checklist.md` assertion (~4609) to `subagent-driven-default.md`. Keep the existing "empty partials/ → exit 1" guard unchanged; it now fails on the missing `defaults.txt`.

- [ ] **Step 2: Run the tests and confirm they fail.**
Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '✗' | head -20`
Expected: the "opt-in … NOT imported", "no conf file", "unknown partial" and "defaults.txt" assertions fail.

- [ ] **Step 3: Create `partials/defaults.txt`.** Add a header comment explaining the rule ("partials not listed here are opt-in via ~/.claude/agent-workflow-partials.conf"), then the five default names, one per line.

- [ ] **Step 4: Implement the selection in `setup/link-partials.sh`.** Replace step 3's `find`-everything enumeration with these steps, all before step 4 ("Make sure ~/.claude/CLAUDE.md exists"):
  1. `DEFAULTS` = `read_name_list "$SRC_DIR/defaults.txt"`. If the file is missing or the list is empty, fail with the error above. Every name must pass `is_partial`, or fail.
  2. If `$CONF_FILE` exists, read it with `read_name_list`. Every name must pass `is_partial`, or fail with the unknown-partial error.
  3. `SELECTED` = defaults + conf names through `sort -u`. `PARTIALS` is built from `SELECTED` exactly as today (`$CANON/<name>.md`).

  Update the header comment: describe defaults vs. opt-in and the conf path. Delete the claim that every `*.md` is imported.

- [ ] **Step 5: Update the docs.**
  - `partials/README.md`: add a **Group** column (Default / Opt-in) to the table. Add an "Opting in" section with the conf path and format, plus an example:

    ```text
    # ~/.claude/agent-workflow-partials.conf
    german-correspondence
    email-style
    ```

    Replace "Any other `*.md` dropped into this directory **is** imported automatically" with: "a new `*.md` is opt-in until it is listed in `defaults.txt`."
  - `README.md`: in the partials table, mark each row Default or Opt-in, link `partials/README.md#opting-in`, and replace "New `*.md` files dropped into `partials/` are picked up automatically" with the same rule.

- [ ] **Step 6: Run the full suite and lint.**
Run: `bash tests/run-all.sh && shellcheck -x -e SC1091 setup/link-partials.sh tests/run-script-tests.sh`
Expected: all pass, shellcheck silent.

- [ ] **Step 7: Commit.**

```bash
git add partials/defaults.txt setup/link-partials.sh tests/run-script-tests.sh partials/README.md README.md
git commit -m "feat(setup): install default partials only, opt-in via conf file (#746)"
```

### Task 2: One-time auto-seed of the conf from the existing block

**Files:**
- Modify: `setup/link-partials.sh` (a new step between "resolve source dir" and the Task 1 selection)
- Modify: `tests/run-script-tests.sh`, the `setup/link-partials.sh` section
- Modify: `CHANGELOG.md` (`[Unreleased]` → `Changed`)

**Interfaces:**
- Consumes: `CONF_FILE`, `DEFAULTS` loading, `is_partial` and `read_name_list` from Task 1. The seed must run **after** `DEFAULTS` is loaded and **before** the conf is read.
- Produces: `seed_conf_from_block`. It reads `$CLAUDE_MD` and returns 0 whether or not it wrote anything.
  - It collects the basenames (without `.md`) of `@`-lines **inside** a managed block, matching either the `$BEGIN` or the `$LEGACY_BEGIN` marker up to `$END`.
  - It keeps the names that pass `is_partial` and are not in `DEFAULTS`.
  - If any remain, it writes them sorted to `$CONF_FILE` under the header `# auto-generated by setup/link-partials.sh from your previous install — edit freely`.
  - It then prints `→ seeded $CONF_FILE from your previous install: <names, comma-separated>`.
  - It does nothing when `$CONF_FILE` exists or `$CLAUDE_MD` is missing.

- [ ] **Step 1: Write the failing tests.**

```bash
# Auto-seed: an existing block with all nine -> conf created with the 4 opt-ins, block keeps all 9.
lp_home6="$(mktemp -d)"; mkdir -p "$lp_home6/.claude"
{
  echo "<!-- BEGIN provisioned:claude-partials (managed by setup/link-partials.sh) -->"
  for n in decision-interview email-style german-correspondence response-formatting \
           scope-boundary skill-authoring subagent-driven-default task-checklist temp-files; do
    echo "$LP_P/$n.md"
  done
  echo "<!-- END provisioned:claude-partials -->"
} > "$lp_home6/.claude/CLAUDE.md"
lp_out6="$(env HOME="$lp_home6" bash "$LINK_PARTIALS" --no-sync 2>&1)"
assert_equals "$(grep -v '^#' "$lp_home6/.claude/agent-workflow-partials.conf" | tr '\n' ' ')" \
  "email-style german-correspondence response-formatting task-checklist " \
  "seed -> conf lists exactly the 4 opt-ins, sorted"
assert_contains "$lp_out6" "seeded" "seed -> notice printed"
assert_equals "$(grep -c "^$LP_P/" "$lp_home6/.claude/CLAUDE.md")" "9" "seed -> block keeps all nine"

# Seed skipped when the conf exists (even comment-only): defaults only.
lp_home7="$(mktemp -d)"; cp -r "$lp_home6/.claude" "$lp_home7/"
printf '# nothing for me\n' > "$lp_home7/.claude/agent-workflow-partials.conf"
lp_out7="$(env HOME="$lp_home7" bash "$LINK_PARTIALS" --no-sync 2>&1)"
assert_not_contains "$lp_out7" "seeded" "existing conf -> no seed"
assert_equals "$(cat "$lp_home7/.claude/agent-workflow-partials.conf")" "# nothing for me" "existing conf -> never rewritten"
assert_not_contains "$(cat "$lp_home7/.claude/CLAUDE.md")" "$LP_P/task-checklist.md" "comment-only conf -> defaults only"

# Stray opt-in @-line OUTSIDE the block does not seed (and is still swept).
lp_home8="$(mktemp -d)"; mkdir -p "$lp_home8/.claude"
printf 'Notes\n%s/email-style.md\n' "$LP_P" > "$lp_home8/.claude/CLAUDE.md"
env HOME="$lp_home8" bash "$LINK_PARTIALS" --no-sync >/dev/null 2>&1
assert_equals "$([ -e "$lp_home8/.claude/agent-workflow-partials.conf" ] && echo yes || echo no)" "no" \
  "stray opt-in line outside block -> no seed"
assert_not_contains "$(cat "$lp_home8/.claude/CLAUDE.md")" "$LP_P/email-style.md" "stray opt-in line -> swept"
```

Restore the Migration case's `task-checklist` "new paths present" assertion. Its legacy block holds `config/claude/task-checklist.md`, so the seed has to carry that opt-in forward. Also add `assert_contains "$(cat "$lp_home2/.claude/agent-workflow-partials.conf")" "task-checklist" "legacy block -> seeded"`.

- [ ] **Step 2: Run the tests and confirm they fail.**
Run: `bash tests/run-script-tests.sh 2>&1 | grep -E '✗' | head`
Expected: the "seed ->" and "legacy block -> seeded" assertions fail.

- [ ] **Step 3: Implement `seed_conf_from_block` in `setup/link-partials.sh`.** Call it after `DEFAULTS` is loaded and before the conf is read. Extract the block's lines with one awk pass, using the same `beg`/`legacy`/`end` variables as the normalize step. Take `basename` and strip `.md`.

- [ ] **Step 4: Add the CHANGELOG entry** under `[Unreleased]` → `### Changed`: "`setup/link-partials.sh` installs only the factory-default partials; personal ones are opt-in via `~/.claude/agent-workflow-partials.conf`. Existing machines are migrated automatically: the conf is seeded once from the partials they already import (#746)."

- [ ] **Step 5: Run the full suite and lint.**
Run: `bash tests/run-all.sh && shellcheck -x -e SC1091 setup/link-partials.sh tests/run-script-tests.sh`
Expected: all pass.

- [ ] **Step 6: Commit.**

```bash
git add setup/link-partials.sh tests/run-script-tests.sh CHANGELOG.md
git commit -m "feat(setup): seed the partials conf once from the existing install (#746)"
```

**PR body operator note** (Global Constraint for whoever opens the PR): after merging, run `/update-commands` on each machine. Confirm that `~/.claude/agent-workflow-partials.conf` was seeded and that `/memory` still lists the same partials as before.
