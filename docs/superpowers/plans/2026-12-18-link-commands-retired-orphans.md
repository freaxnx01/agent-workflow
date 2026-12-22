# link-commands: Retire Pre-Manifest Orphans — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A re-run of `setup/link-commands.sh` removes copies and dangling links of commands agent-workflow shipped before the manifest existed (#220) and later removed, but only when the installed file is byte-identical to a revision this repo shipped at that path.

**Architecture:** A committed, frozen data file `setup/retired-commands.txt` lists `<blob-sha1> <rel-path>` for every blob each retired command path ever had. `link-commands.sh` gains step 3c, a function `retire_pre_manifest_orphans`, that hashes each installed file at a listed path with `git hash-object` and removes it on a match (or removes a dangling symlink into `$SRC_DIR`). Nothing else changes.

**Tech Stack:** Bash 5, `git hash-object`, Layer-1 tests in `tests/run-script-tests.sh`.

**Spec:** `docs/ai-notes/specs/2026-12-18-link-commands-retired-orphans-design.md`

## Global Constraints

- Data file: `setup/retired-commands.txt`; `#` lines are comments; data lines are `^[0-9a-f]{40} [^ ]+\.md$`; no `README.md` paths.
- List location env seam: `RETIRED_COMMANDS_LIST`, default `$REPO_DIR/setup/retired-commands.txt`. Missing file → pass skipped silently, exit 0.
- Output lines, exact text (two leading spaces, matching the script's existing `  removed …` lines):
  - `  removed <rel> (pre-manifest orphan, matches a shipped revision)`
  - `  removed <rel> (pre-manifest link orphan)`
  - `  kept    <rel> (once shipped by agent-workflow, but locally modified — delete by hand if unwanted)`
- Symlink removal only when `readlink` equals exactly `$SRC_DIR/<rel>` **and** the target does not exist.
- A path present in the current source set (`current_rels`) is never touched by step 3c.
- The pass never fails the install: hash errors or missing `git` count as "no match" (file kept).
- Keep the script's existing style: `set -euo pipefail`, no `IFS` change, `echo` output.
- The CI checkout is shallow: tests must not depend on git history; derive fixture shas with `git hash-object --stdin`.

## Review Focus

- File at a listed path whose content was edited → kept with the `kept` line, never deleted. Test in Task 2.
- Dangling symlink at a listed path whose target is outside `$SRC_DIR` (another tool's link) → left alone, no output. Test in Task 2.
- Listed path that is *also* in the current source (someone re-adds a command with an old name) → untouched. Guarded by the `current_rels` check and by Task 1's consistency test.
- Second run after cleanup → no `pre-manifest` line (idempotent). Test in Task 2.
- `RETIRED_COMMANDS_LIST` pointing at a missing file → install exits 0. Test in Task 2.

---

### Task 1: Retired-commands data file and its consistency test

**Files:** `setup/retired-commands.txt`, `tests/run-script-tests.sh`

- Create: `setup/retired-commands.txt`
- Modify: `tests/run-script-tests.sh` (the `setup/link-commands.sh` section, after the existing scope-guard test)

**Interfaces:**
- Produces: `setup/retired-commands.txt` in the format in Global Constraints; Task 2 reads it.

- [ ] **Step 1: Write the failing test** in `tests/run-script-tests.sh`, after the `re-install never prunes a file this installer didn't place` assertion:

```bash
RETIRED_LIST="$ROOT/setup/retired-commands.txt"
assert_equals "$([ -f "$RETIRED_LIST" ] && echo yes || echo no)" "yes" \
  "retired-commands.txt exists"
rc_bad="$(grep -v '^#' "$RETIRED_LIST" | grep -vcE '^[0-9a-f]{40} [^ ]+\.md$' || true)"
assert_equals "$rc_bad" "0" "retired-commands.txt: every data line is '<sha1> <rel>.md'"
rc_live=""
while read -r _sha rc_rel; do
  [ -e "$ROOT/commands/$rc_rel" ] && rc_live="$rc_live $rc_rel"
done < <(grep -v '^#' "$RETIRED_LIST")
assert_equals "$rc_live" "" "retired-commands.txt lists no path still in commands/"
assert_not_contains "$(grep -v '^#' "$RETIRED_LIST")" "README.md" \
  "retired-commands.txt lists no README.md"
```

- [ ] **Step 2: Run it to verify it fails**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -A1 'retired-commands'`
Expected: FAIL on `retired-commands.txt exists`.

- [ ] **Step 3: Create `setup/retired-commands.txt`** with exactly this content (computed from full history on 2026-12-18; the regeneration command in the header reproduces the data lines byte-for-byte):

```text
# setup/retired-commands.txt — commands agent-workflow once shipped and later
# removed, with every git blob each path ever had. Read by
# setup/link-commands.sh (step 3c) to retire copies installed before the
# manifest existed (#220, #315). An installed file is removed only when its
# `git hash-object` equals one of the blobs listed for its path.
#
# Frozen on purpose: removals after #220 are caught by the manifest prune.
# Format: <40-hex blob sha1> <path relative to commands/>
# Regenerate (needs full history, run from the repo root):
#   git ls-files commands | sed 's#^commands/##' | sort > /tmp/cur
#   git log --all --no-renames --format= --raw --no-abbrev -- commands \
#     | awk '{p=$NF; sub(/^commands\//,"",p); if($3!~/^0+$/)print $3, p; if($4!~/^0+$/)print $4, p}' \
#     | sort -u -k2,2 -k1,1 \
#     | awk 'NR==FNR{c[$1]=1;next} !($2 in c) && $2 !~ /(^|\/)README\.md$/' /tmp/cur -
5d611271de95d2241d4bd02a061e804ae7e8a289 advisor.md
e567bacf03e12f0991349b11b6dd7e72a585dd41 fj/done.md
545ab5ddfb69a88deb24d6716c219be7fda547b4 fj/enrich.md
56f89180c5bf98689311ac403177480a2e1c9076 fj/enrich.md
5afad17c9c20a7e5e17f6537946756d757ff0d84 fj/enrich.md
626367361721eea9dc63633d7266baccd1d41679 fj/enrich.md
93e4a42d6514f4f50dde1a132531b56586923748 fj/enrich.md
0bd845e153770bd48f357a44e96a35bf9b0ce255 fj/enrich-phased.md
6a588e5b3f294794fe56bba1a978f4f91e5be9af fj/enrich-phased.md
6f85d8ba71a5d073e181c4361f7b08bb940c2aa7 fj/enrich-phased.md
79b859ee2eb870318cdbd7cf47b87d85c9de68aa fj/enrich-phased.md
b26800ebac852a8d2bda8edda51385aaf2b959c9 fj/enrich-phased.md
d96d53e6f1f32079dd24fb33dd998e7ae6a99a1b fj/enrich-phased.md
6b63fcc67f3cce314fe6a0d6465ca83a2625346a fj/issues.md
777b07a0ef04242456747e0fa785ce1694abd815 fj/issues.md
e6a8c7be19e24c713cd9e9afe55ffe7f801dc39c fj/issues.md
09baab15c6e711de9f54429ecc411345f2d12a7f fj/milestone.md
2abe43530118bce731cee603c504649e94dc66e2 fj/milestone.md
4d7de1625fc27952f9279288b318f0cdfef5594a fj/new.md
fb2fbb2d4c0ab72d8ba113777af38cf2f9acae6c fj/new.md
2c971a69ead6a4026641d2effa2262e8ddd8c3be fj/parked.md
61740253f713dae8abbe4f5f882212ab585df3e7 fj/parked.md
da395137bc9a13271c19af601d8fbdc07006a6b6 fj/parked.md
cd766a98219ab636eafa142e85484072b10128d4 fj/prs.md
8faa7fc5680e60da01d1ae063c50d54be1bcd6a0 fj/roadmap.md
092321b692fe43d9103419d9dd2cb16b6960dfb5 fj/route.md
0fbbf0362ee0d2ae3b4cd3ea39ff5718ddcc6d3e fj/route.md
5ee2a1dc297b8d30f8fc72971ae958d1dbe4fd02 fj/route.md
d44c7ef555c45ad0b79d0e9d392532745ccdbd33 fj/triage.md
e1dd1a81a46fd5fae01e3d9124771c84dccee921 fj/work.md
42130a425a6ea22fc192add73a2a6e9963f41d8f gh/done.md
0622333ce80b1df0a8958c228709c9a7b8463dbd gh/enrich.md
24dfc3e1ece8a7599ba4bd3c5dee0dcbdc556ef0 gh/enrich.md
59071918bb69e4c5c063f91a613d3053aa19b9f4 gh/enrich.md
6847da609267ec77b900c4bbc903dcd5dbd1482f gh/enrich.md
a2380c830b81c87633375f3f4dc91497c25e077e gh/enrich.md
c9b2f41f6dfa89afea1ca816bc2d59d9dbd6beae gh/enrich.md
d845fbbb129fb6fb4d543d87a71aef4b80f5b9c0 gh/enrich.md
0e43e77e7a8274422484bd07795f8a6c6d4d414d gh/enrich-phased.md
2f649289a78a9bf36120c02c8fa5f0635096d207 gh/enrich-phased.md
3c8127fa3985ae571422afb8e38b1c1125ee0df7 gh/enrich-phased.md
5a8d961ee77c2cf690620d6166f2bd981ca5bfe5 gh/enrich-phased.md
6151aa31ea2074890fcdd513b0bea546b3408b9a gh/enrich-phased.md
80ccf02ba1173c36beff218c24aca29c9a2222be gh/enrich-phased.md
dab9e673b140353d24c32c55ffc0677e345d74f9 gh/enrich-phased.md
00025a51d33a5ee674f6219f62dccf3145ebf2d7 gh/issues.md
53b08a1978d770574ce8a7593d54cecbf0b1642d gh/issues.md
ad5e02c0d148a4ef9354d8a33d2573d1bb0b0ded gh/issues.md
85f162a4849a755349f82bea3aa4868384010bba gh/milestone.md
d7a49874dd8bc138c19576b7b2b44c6356373610 gh/milestone.md
37a66e5ec436ca4bb860841acc721468fbb85e3d gh/new.md
c36d27237b334e98519b561ad5e34c39b0edd148 gh/new.md
056b802352f8dcdc007eb93df68b86e00d746d42 gh/parked.md
0dd029945f11fde1eb3f6355cf12169003ab0103 gh/parked.md
bd8b84e3270ac154531bcbcc5cb44c1ff8bfd66e gh/parked.md
350a34345afdf9b5e6d496047ca172c7002129e2 gh/prs.md
a9dfae9f26450fa8ecfec88f02a23c35ac47013b gh/roadmap.md
439acd85e41be32456779cd9b94f98e098cccbe9 gh/route.md
8f59ed470a7539e9cd45a02e81c5f102bf2e9a6a gh/route.md
eab0ab544fa8b5c7fd5f89f9a82f3b4619b76ea8 gh/route.md
eb913cef0467c796370ce049c794002a1b18aeb8 gh/route.md
ef63e29f3432a81d519e642dc426b5abb0620f86 gh/route.md
8c43fbb4a53e118ada8433cd797c3cbc8f00f8c9 gh/triage.md
0a39509b9a6b59b85aca5e84e2fbb0fcd3b86cce gh/work.md
023b9af891a689e7a0b91a237e1760285a6f7625 process-feedback.md
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `bash tests/run-script-tests.sh`
Expected: the four `retired-commands.txt` assertions PASS; suite exits 0.

- [ ] **Step 5: Commit**

```bash
git add setup/retired-commands.txt tests/run-script-tests.sh
git commit -m "feat(link-commands): add the frozen list of retired command blobs (#315)"
```

### Task 2: Step 3c — `retire_pre_manifest_orphans` in `link-commands.sh`

**Files:** `setup/link-commands.sh`, `tests/run-script-tests.sh`

- Modify: `setup/link-commands.sh` (new variable near `MANIFEST`; new step 3c between the manifest prune loop and the `printf … > "$MANIFEST"` line; header comment gains one line on `RETIRED_COMMANDS_LIST`)
- Modify: `tests/run-script-tests.sh` (`setup/link-commands.sh` section, after Task 1's assertions)

**Interfaces:**
- Consumes: `setup/retired-commands.txt` (Task 1); the script's existing `current_rels` associative array, `SRC_DIR`, `DEST_DIR`, `REPO_DIR`.
- Produces: `RETIRED_COMMANDS_LIST="${RETIRED_COMMANDS_LIST:-$REPO_DIR/setup/retired-commands.txt}"` and function `retire_pre_manifest_orphans` (no args, reads globals, prints the Global Constraints lines, always returns 0).

- [ ] **Step 1: Write the failing tests** in `tests/run-script-tests.sh`:

```bash
# Pre-manifest orphans (#315): files installed before #220 that a scratch list
# names. Shas come from `git hash-object --stdin` — the CI checkout is shallow,
# so the real list's historical blobs are not available here.
ro_home="$(mktemp -d)"
mkdir -p "$ro_home/repos/github/freaxnx01/public"
ln -s "$ROOT" "$ro_home/repos/github/freaxnx01/public/agent-workflow"
ro_src="$ro_home/repos/github/freaxnx01/public/agent-workflow/commands"
ro_sha="$(printf 'shipped orphan\n' | git hash-object --stdin)"
ro_list="$(mktemp)"
printf '# test list\n%s gh/ro-match.md\n%s gh/ro-edited.md\n%s gh/ro-link.md\n%s gh/ro-foreign-link.md\n' \
  "$ro_sha" "$ro_sha" "$ro_sha" "$ro_sha" > "$ro_list"
mkdir -p "$ro_home/.claude/commands/gh"
printf 'shipped orphan\n' > "$ro_home/.claude/commands/gh/ro-match.md"
printf 'shipped orphan, edited by hand\n' > "$ro_home/.claude/commands/gh/ro-edited.md"
ln -s "$ro_src/gh/ro-link.md" "$ro_home/.claude/commands/gh/ro-link.md"
ln -s /nonexistent/ro-foreign-link.md "$ro_home/.claude/commands/gh/ro-foreign-link.md"
echo "mine" > "$ro_home/.claude/commands/ro-hand-authored.md"

ro_out="$(env HOME="$ro_home" RETIRED_COMMANDS_LIST="$ro_list" bash "$LINK_COMMANDS" --no-sync 2>&1)"
assert_equals "$([ -e "$ro_home/.claude/commands/gh/ro-match.md" ] && echo yes || echo no)" "no" \
  "pre-manifest orphan matching a shipped blob is removed"
assert_contains "$ro_out" "removed gh/ro-match.md (pre-manifest orphan, matches a shipped revision)" \
  "orphan removal is reported"
assert_equals "$([ -e "$ro_home/.claude/commands/gh/ro-edited.md" ] && echo yes || echo no)" "yes" \
  "locally edited orphan survives"
assert_contains "$ro_out" "kept    gh/ro-edited.md" "edited orphan is reported as kept"
assert_equals "$([ -L "$ro_home/.claude/commands/gh/ro-link.md" ] && echo yes || echo no)" "no" \
  "dangling link into SRC_DIR on a listed path is removed"
assert_contains "$ro_out" "removed gh/ro-link.md (pre-manifest link orphan)" "link removal is reported"
assert_equals "$([ -L "$ro_home/.claude/commands/gh/ro-foreign-link.md" ] && echo yes || echo no)" "yes" \
  "dangling link outside SRC_DIR survives"
assert_not_contains "$ro_out" "ro-foreign-link" "foreign link produces no output"
assert_equals "$([ -e "$ro_home/.claude/commands/ro-hand-authored.md" ] && echo yes || echo no)" "yes" \
  "unlisted hand-authored file survives"

ro_out2="$(env HOME="$ro_home" RETIRED_COMMANDS_LIST="$ro_list" bash "$LINK_COMMANDS" --no-sync 2>&1)"
assert_not_contains "$ro_out2" "pre-manifest" "second run removes nothing more"

ro_ec="$(run_capture_ec env HOME="$ro_home" RETIRED_COMMANDS_LIST=/nonexistent/list.txt bash "$LINK_COMMANDS" --no-sync)"
assert_equals "$ro_ec" "0" "missing retired list -> install still exits 0"
rm -rf "$ro_home" "$ro_list"
```

- [ ] **Step 2: Run them to verify they fail**

Run: `bash tests/run-script-tests.sh 2>&1 | grep -E 'orphan|retired list'`
Expected: FAIL on `pre-manifest orphan matching a shipped blob is removed` (and the other removal assertions).

- [ ] **Step 3: Implement `retire_pre_manifest_orphans`** in `setup/link-commands.sh` as step 3c, called once after the manifest prune loop and before the manifest is rewritten. Approach: return 0 if the list file is absent; build an associative array `rel -> " sha1 sha2 …"` from non-`#`, non-empty lines; for each key not in `current_rels`, classify the dest per the spec (symlink → exact-target + dangling check; regular file → `git hash-object` if `command -v git` succeeds, `|| true` on errors; absent → skip). Iterate keys in sorted order so output is stable. Keep each helper ≤20 lines (e.g. a `retire_one_orphan <rel> <shas>` helper).

- [ ] **Step 4: Run the full suite and lint**

Run: `bash tests/run-script-tests.sh && shellcheck -x -e SC1091 setup/link-commands.sh`
Expected: all assertions PASS, suite exits 0; shellcheck prints nothing.

- [ ] **Step 5: Commit**

```bash
git add setup/link-commands.sh tests/run-script-tests.sh
git commit -m "feat(link-commands): retire pre-manifest orphans that match a shipped blob (#315)"
```
