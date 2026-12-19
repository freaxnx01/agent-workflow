# Fold the stale changelog `[Unreleased]` block — Implementation Plan (#661)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Move the 100 entries of the `## [Unreleased]` block that sits below `## [2.0.0]` in `CHANGELOG.md` into the releases that shipped them, leave exactly one (top-level) `## [Unreleased]`, and make `just release` fold hand-written entries into each new release so the block cannot re-form.

**Architecture:** A small text library `scripts/lib/changelog.sh` (take / merge / seed) is used twice: by a new `scripts/changelog-release.sh` that `just release` calls around `git-cliff --prepend`, and by a throwaway one-time helper that routes each stale entry to its release via `git log -S` + the first strict semver tag containing it. The convention is documented in `AGENT-NOTES.md`.

**Tech Stack:** Bash 5 + awk, git, git-cliff (mocked in tests), just.

**Spec:** `docs/superpowers/specs/2026-12-19-changelog-stale-unreleased-design.md`

## Global Constraints

- Every script starts with `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`; `shellcheck -x` clean.
- Entry text is moved **byte-identical** — no rewording, merging, or de-duplication (`tests/run-migrate-guard-tests.sh:509` asserts on substrings of `CHANGELOG.md`).
- Group order when (re)rendering a section: `Added`, `Changed`, `Deprecated`, `Removed`, `Fixed`, `Security`, `Documentation`, then any other group in first-seen order.
- Release headings are matched by **literal prefix** `## [<version>]` (no regex — versions contain dots).
- Strict semver tag pattern `^v[0-9]+\.[0-9]+\.[0-9]+$` — the moving `v1`/`v2` tags must never match.
- Do not edit `CLAUDE.md` (regenerated). Do not add `2.10.x` / `2.11.1` sections.
- Layer-1 tests: no network, `git-cliff` mocked under `tests/mocks/`. Runners are `tests/run-*-tests.sh` (auto-discovered by `tests/run-all.sh`).

## Review Focus

- **Release section missing after git-cliff** (e.g. no conventional commits since the last tag): `changelog-release.sh` must exit 1 and leave `CHANGELOG.md` byte-identical to before the run — the hand entries must not be lost. Test: `release_noCliffSection_restoresChangelog` (Task 2).
- **Empty or absent `[Unreleased]`**: release still runs, no empty `###` groups are emitted, and an empty `## [Unreleased]` is seeded. Tests: `take_noUnreleased_emptyOutUnchangedFile` (Task 1), `release_noUnreleased_seedsHeading` (Task 2).
- **Multi-paragraph entries** (blank line followed by an indented continuation) stay one entry and keep their blank lines. Test: `merge_multiParagraphEntry_keptIntact` (Task 1).
- **Version prefix collisions**: merging into `2.1.0` must not touch `2.1.0x`-like or `2.10.0` sections. Test: `merge_versionPrefix_matchesExactHeadingOnly` (Task 1).
- **Running the release twice / seeding twice** does not produce two `## [Unreleased]` headings. Test: `seed_alreadyFirst_noOp` (Task 1).

---

### Task 1: Changelog text library

**Files:** `scripts/lib/changelog.sh`, `tests/run-changelog-lib-tests.sh`

**Interfaces:**
- Produces (all in `scripts/lib/changelog.sh`, meant to be `source`d):
  - `changelog_take_unreleased <changelog-file> <out-file>` — writes the body (heading excluded, up to the next `## ` line) of the **first** `## [Unreleased]` to `<out-file>` and removes heading + body from `<changelog-file>` in place. No `[Unreleased]` → `<out-file>` empty, changelog unchanged, exit 0.
  - `changelog_merge_into_release <version> <hand-block-file>` — filter stdin → stdout. Re-renders only the section whose heading starts with `## [<version>]`: heading, blank, section preamble (prose before first `###`) then hand preamble (each followed by a blank line if non-empty), then the groups in Global-Constraints order, each as `### <G>`, blank, the section's entries then the hand entries (in input order; a group repeated in the hand block is concatenated), blank. Everything outside the section is passed through unchanged. Exit 1 with `changelog: no section [<version>]` on stderr if the section is absent.
  - `changelog_seed_unreleased <changelog-file>` — in place: inserts `## [Unreleased]` + a blank line before the first `## ` line; no-op if that line already starts with `## [Unreleased]`; appends at the end if there is no `## ` line.
- Entry definition (used by merge): a line starting `- ` plus every following line that starts with whitespace, including blank lines that are followed by such an indented line before the next non-blank, non-indented line. Entries inside a group are emitted back to back (no blank line between); trailing blank lines of an entry are dropped.

- [ ] **Step 1: Write the failing tests** in `tests/run-changelog-lib-tests.sh` (copy the `pass`/`fail`/`assert_*` scaffolding of `tests/run-game-release-tests.sh`; each case writes fixtures into a `mktemp -d`). Cases and assertions:

```bash
# take_firstUnreleased_movedOutAndRemoved
#   in:  header, "## [Unreleased]", "", "### Added", "", "- a (#1)", "", "## [1.0.0] - x", "", "### Fixed", "", "- b"
#   out-file == $'### Added\n\n- a (#1)\n' (leading/trailing blank lines may be trimmed — assert with grep for "- a (#1)" and "### Added")
#   changelog no longer contains "## [Unreleased]" nor "- a (#1)"; still contains "## [1.0.0] - x" and "- b"
# take_noUnreleased_emptyOutUnchangedFile
#   out-file empty (! -s), changelog byte-identical (cmp)
# take_twoUnreleased_onlyFirstTaken
#   second "## [Unreleased]" further down remains, exactly once
# merge_existingGroup_handEntriesAppended
#   section "## [2.0.0](url) - d" with "### Added\n\n- cliff (#5)"; hand "### Added\n\n- hand (#6)"
#   -> lines "- cliff (#5)" then "- hand (#6)" consecutive under one "### Added"; grep -c '^### Added' == 1
# merge_newGroups_canonicalOrder
#   section has Added, Fixed, Documentation; hand has Removed, Deprecated, Custom
#   -> heading order: Added, Deprecated, Removed, Fixed, Documentation, Custom
# merge_repeatedHandGroup_concatenated
#   hand "### Fixed\n\n- x\n\n### Fixed\n\n- y" -> one "### Fixed" with "- x" then "- y"
# merge_preambles_sectionThenHand
#   section preamble "**Upgrading:** s" and hand preamble "Note h" -> "**Upgrading:** s" before "Note h", both before first "###"
# merge_multiParagraphEntry_keptIntact
#   hand entry "- long\n  more\n\n  para2" -> output contains exactly those 4 lines in order (blank line kept)
# merge_versionPrefix_matchesExactHeadingOnly
#   file has "## [2.10.0] - d" and "## [2.1.0] - d"; merge into 2.1.0 -> "## [2.10.0]" section byte-identical to input
# merge_missingSection_exit1
#   merge into 9.9.9 -> exit 1, stderr contains "no section [9.9.9]"
# merge_outsideSection_passthrough
#   other sections and header byte-identical (compare with the section cut out)
# seed_beforeFirstRelease_inserted
#   "## [Unreleased]" is the first "## " line, followed by a blank line, then "## [1.0.0]"
# seed_alreadyFirst_noOp
#   running seed twice -> grep -c '^## \[Unreleased\]' == 1, file byte-identical after the second run
```

- [ ] **Step 2: Run it — expect failures**

Run: `bash tests/run-changelog-lib-tests.sh`
Expected: FAIL (library file missing).

- [ ] **Step 3: Implement the three functions** in `scripts/lib/changelog.sh` per the Interfaces block. Use awk for parsing; write in-place results via a `mktemp` file then `mv` (keep the original's mode). Library file has no top-level side effects beyond function definitions.

- [ ] **Step 4: Run the tests and lint — expect pass**

Run: `bash tests/run-changelog-lib-tests.sh && shellcheck -x scripts/lib/changelog.sh tests/run-changelog-lib-tests.sh`
Expected: all cases ✓, exit 0, no shellcheck output.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/changelog.sh tests/run-changelog-lib-tests.sh
git commit -m "feat(release): add changelog take/merge/seed helpers (#661)"
```

### Task 2: Release script folds hand entries; `just release` uses it

**Files:** `scripts/changelog-release.sh`, `tests/mocks/git-cliff/git-cliff`, `tests/run-changelog-release-tests.sh`, `justfile`

**Interfaces:**
- Consumes: Task 1's three functions.
- Produces: `scripts/changelog-release.sh` — env `RELEASE_TAG` (required, `vX.Y.Z`), `CHANGELOG` (default `CHANGELOG.md`). Exit 0 ok; 1 failure (CHANGELOG restored byte-identical); 2 usage (`RELEASE_TAG` unset or not matching `^v[0-9]+\.[0-9]+\.[0-9]+$`).
- Flow: back up `$CHANGELOG` → `changelog_take_unreleased` → `git-cliff --tag "$RELEASE_TAG" --unreleased --prepend "$CHANGELOG"` → if the hand block has any non-blank line, `changelog_merge_into_release "${RELEASE_TAG#v}"` → `changelog_seed_unreleased`. Any failure after the backup restores it (trap) and exits 1.
- Mock `tests/mocks/git-cliff/git-cliff` (executable): appends its argv (one per line) to `$GIT_CLIFF_MOCK_ARGS` if set; finds the `--prepend <file>` argument; unless `GIT_CLIFF_MOCK_EMPTY=1`, inserts the contents of `$GIT_CLIFF_MOCK_SECTION` plus a blank line before the first `## ` line of that file (or at the end if none). Exit `${GIT_CLIFF_MOCK_EXIT:-0}`.

- [ ] **Step 1: Write the failing tests** in `tests/run-changelog-release-tests.sh` (PATH-prepend `tests/mocks/git-cliff`; fixtures in `mktemp -d`; mock section = `## [2.12.0](https://example.invalid/v2.12.0) - 2026-12-20` / blank / `### Added` / blank / `- **x:** Cliff line (#9)`):

```bash
# release_handEntries_foldedIntoNewRelease
#   CHANGELOG: header, "## [Unreleased]", "### Added", "- hand (#8)", "### Removed", "- gone (#7)", "## [2.11.0](u) - d", "### Fixed", "- old"
#   RELEASE_TAG=v2.12.0 -> exit 0
#   first "## " line is "## [Unreleased]", second starts "## [2.12.0]"
#   within the 2.12.0 section: "### Added" contains "- **x:** Cliff line (#9)" then "- hand (#8)"; "### Removed" contains "- gone (#7)"
#   grep -c '^## \[Unreleased\]' == 1; "## [2.11.0](u) - d" section unchanged
# release_passesTagAndPrepend_toGitCliff
#   GIT_CLIFF_MOCK_ARGS contains "--tag", "v2.12.0", "--unreleased", "--prepend", and the CHANGELOG path
# release_noUnreleased_seedsHeading
#   no "[Unreleased]" in input -> exit 0, "## [Unreleased]" first, 2.12.0 section equals the mock section
# release_noCliffSection_restoresChangelog
#   GIT_CLIFF_MOCK_EMPTY=1 with hand entries -> exit 1, cmp with original == identical
# release_gitCliffFails_restoresChangelog
#   GIT_CLIFF_MOCK_EXIT=3 -> exit 1, file identical
# release_missingTag_exit2  /  release_badTag_exit2 ("2.12.0" without v)
```

- [ ] **Step 2: Run — expect failures**

Run: `bash tests/run-changelog-release-tests.sh`
Expected: FAIL (script missing).

- [ ] **Step 3: Implement** `scripts/changelog-release.sh` and the mock per the Interfaces block. Header comment documents env and exit codes like the other `scripts/*.sh`.

- [ ] **Step 4: Wire the recipe.** In `justfile`'s `release` recipe replace the line `git-cliff --tag "v$v" --unreleased --prepend CHANGELOG.md` with `RELEASE_TAG="v$v" scripts/changelog-release.sh`, and extend the recipe's comment: `# Cut a release locally: fold [Unreleased] hand entries + git-cliff into the new section, commit, tag vX.Y.Z — does NOT push`.

- [ ] **Step 5: Run the tests and lint — expect pass**

Run: `bash tests/run-changelog-release-tests.sh && shellcheck -x scripts/changelog-release.sh tests/mocks/git-cliff/git-cliff tests/run-changelog-release-tests.sh && just --list >/dev/null`
Expected: all ✓, exit 0.

- [ ] **Step 6: Commit**

```bash
git add scripts/changelog-release.sh tests/mocks/git-cliff/git-cliff tests/run-changelog-release-tests.sh justfile
git commit -m "feat(release): fold hand-written [Unreleased] entries into each release (#661)"
```

### Task 3: One-time fold of the stale block

**Files:** `CHANGELOG.md`

**Interfaces:**
- Consumes: `changelog_take_unreleased`, `changelog_merge_into_release`, `changelog_seed_unreleased` (Task 1).
- The helper below is throwaway: save it **outside the repo** (`"$(mktemp -d)/fold.sh"`), run it from the repo root, do not commit it.

- [ ] **Step 1: Record the before-state**

```bash
git show HEAD:CHANGELOG.md | grep -v -e '^## ' -e '^### ' -e '^[[:space:]]*$' | sort > /tmp/cl-before.txt
grep -c '^## \[Unreleased\]' CHANGELOG.md   # expect 1, located below "## [2.0.0]"
```

- [ ] **Step 2: Run the fold helper**

```bash
#!/usr/bin/env bash
set -euo pipefail
IFS=$'\n\t'
ROOT="$(git rev-parse --show-toplevel)"
# shellcheck source=/dev/null
source "$ROOT/scripts/lib/changelog.sh"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
CL="$ROOT/CHANGELOG.md"

changelog_take_unreleased "$CL" "$W/stale.md"
mkdir "$W/e"
# Split the stale block into one file per entry, remembering each entry's group.
awk -v d="$W/e" '
  /^### / { g = substr($0, 5); cur = ""; next }
  /^- /   { n++; f = sprintf("%s/%03d", d, n); print g > (f ".group"); close(f ".group"); cur = f ".md" }
  cur != "" { print > cur }
' "$W/stale.md"

: > "$W/routes.tsv"
for f in "$W"/e/*.md; do
  first="$(head -n1 "$f")"
  c="$(git -C "$ROOT" log --reverse --format=%H -S"$first" -- CHANGELOG.md | head -n1)"
  [[ -n "$c" ]] || { printf 'no introducing commit for: %s\n' "$first" >&2; exit 1; }
  tag="$(git -C "$ROOT" tag --contains "$c" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | head -n1 || true)"
  ver="${tag#v}"; [[ -n "$ver" ]] || ver="Unreleased"
  if [[ "$ver" != "Unreleased" ]] && ! grep -qF "## [$ver]" "$CL"; then
    printf 'release %s has no section — stop, do not invent one: %s\n' "$ver" "$first" >&2; exit 1
  fi
  printf '%s\t%s\n' "$ver" "$f" >> "$W/routes.tsv"
done

changelog_seed_unreleased "$CL"
for ver in $(cut -f1 "$W/routes.tsv" | sort -u); do
  : > "$W/block.md"
  while IFS=$'\t' read -r v f; do
    [[ "$v" == "$ver" ]] || continue
    printf '### %s\n\n' "$(cat "${f%.md}.group")" >> "$W/block.md"
    awk '{ l[NR] = $0 } END { n = NR; while (n > 0 && l[n] == "") n--; for (i = 1; i <= n; i++) print l[i] }' "$f" >> "$W/block.md"
    printf '\n' >> "$W/block.md"
  done < "$W/routes.tsv"
  changelog_merge_into_release "$ver" "$W/block.md" < "$CL" > "$W/next.md"
  cat "$W/next.md" > "$CL"
done
cut -f1 "$W/routes.tsv" | sort -V | uniq -c   # routing summary — paste into the PR body
```

Expected: exit 0 and a routing summary over ~v2.0.0–v2.8.0 totalling 100 (an enrichment-time blame probe gave v2.0.0 46, v2.1.0 25, v2.5.0 16, v2.3.0 5, and one each for 2.0.1, 2.0.2, 2.0.4, 2.0.6, 2.2.0, 2.4.0, 2.6.0, 2.8.0; `-S` may shift a few earlier). If it stops on "has no section", stop the task and report — do not add a section.

- [ ] **Step 3: Verify**

```bash
grep -v -e '^## ' -e '^### ' -e '^[[:space:]]*$' CHANGELOG.md | sort > /tmp/cl-after.txt
diff /tmp/cl-before.txt /tmp/cl-after.txt && echo "entries identical"
grep -c '^## \[Unreleased\]' CHANGELOG.md                       # expect 1
grep -m1 '^## ' CHANGELOG.md                                     # expect "## [Unreleased]"
pre-commit run --files CHANGELOG.md   # markdownlint-cli2 + typos hooks
```

Expected: `entries identical`, `1`, `## [Unreleased]`, lint clean. Spot-check two entries: the `(#733)` pwsh entry sits under its release's `### Added`, and the `**commands:** Remove /gh:done …` entry under `## [2.0.0]`'s `### Removed`.

- [ ] **Step 4: Commit**

```bash
git add CHANGELOG.md
git commit -m "docs(changelog): fold the stale [Unreleased] block into its releases (#661)"
```

### Task 4: Document the convention and record the change

**Files:** `AGENT-NOTES.md`, `CHANGELOG.md`

**Interfaces:**
- Consumes: the script name and behaviour from Task 2.

- [ ] **Step 1: Add an `AGENT-NOTES.md` section** `## Changelog: hand-written entries go in the top [Unreleased]`, placed after the branch-protection section, stating:
  - Hand-written entries go under the **top-level** `## [Unreleased]` (the first `##` after the header), in Keep-a-Changelog groups (`Added`, `Changed`, `Deprecated`, `Removed`, `Fixed`, `Security`, `Documentation`). Never under a released version heading.
  - `just release` runs `scripts/changelog-release.sh`: it lifts that block out, lets git-cliff prepend the new release, merges the hand groups into it, and re-seeds an empty `## [Unreleased]`. Do not run `git-cliff --prepend` by hand.
  - A git-cliff one-liner and a hand entry for the same change in one release is expected; neither is deleted.
  - Why: until #661 the recipe prepended each release above `[Unreleased]`, stranding a ~600-line block below `2.0.0`.

- [ ] **Step 2: Add a changelog entry** under the top `## [Unreleased]`:

```markdown
### Changed

- **release:** `just release` folds the hand-written `[Unreleased]` entries into the new release section and re-seeds an empty `[Unreleased]`; the stale block below 2.0.0 was moved into the releases that shipped its entries (#661).
```

- [ ] **Step 3: Full verification**

Run: `tests/run-all.sh && pre-commit run --files AGENT-NOTES.md CHANGELOG.md`
Expected: exit 0; `grep -c '^## \[Unreleased\]' CHANGELOG.md` prints `1`.

- [ ] **Step 4: Commit**

```bash
git add AGENT-NOTES.md CHANGELOG.md
git commit -m "docs(agent-notes): document where hand-written changelog entries go (#661)"
```
