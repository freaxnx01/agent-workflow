# Fleet Instructions Drift Classifier Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship a read-only script that sorts drifted instruction files into "behind upstream" and "locally edited", plus the runbook for acting on the result.

**Architecture:** `scripts/classify-instructions-drift.sh` reads an `integration-status.sh --json` dump and a local full clone of `ai-instructions`, and looks each local blob SHA up in the clone's history for that path. It prints TSV and makes no network call. The docs then point at it.

**Tech Stack:** Bash 5, git, jq, awk.

**Spec:** `docs/superpowers/specs/2026-12-18-fleet-instructions-drift-design.md`

## Global Constraints

- Work in this repository only. Do not sweep the fleet, open PRs elsewhere, or commit a bucket report: that is the operator's follow-up.
- This repo is public: no real private repo names in fixtures or docs. Tests use `owner/<bucket>` names.
- Script prelude: `set -euo pipefail` and `IFS=$'\n\t'`. No `producer | grep -q` pipes (`tests/run-no-grep-q-pipe-tests.sh` rejects them).
- Tests are hermetic: no network, no `gh`. They build a throwaway git repo under `mktemp -d`.
- Buckets, exactly: `current`, `behind`, `absent`, `edited`, `not-upstream`, `unreadable`.
- Actions, exactly: `none`, `sync`, `review`, `retry`. Per repo, strongest wins: `retry` > `review` > `sync` > `none`.
- Exit codes: `0` success, `2` usage error or invalid dump, `3` missing dependency, `64` unusable clone.

## Review Focus

- Shallow clone: refuse with exit 64, never report `edited` from missing history. (Task 1)
- Clone older than the dump, or of the wrong repo: refuse with exit 64. (Task 1)
- One file edited, the other behind: both rows say `review`. (Task 1)
- A path deleted and re-added upstream: the old blob is still found, no abort on the deleting commit. (Task 1)
- Empty `upstream` in the dump: columns must not shift, because `read` with a tab IFS collapses empty fields. (Task 1)

---

### Task 1: The classifier

**Files:**
- Create: `scripts/classify-instructions-drift.sh`
- Test: `tests/run-classify-instructions-drift-tests.sh`

**Interfaces:**
- Consumes: dump records `{repo, unreadable, instructions: {blobs: {"<path>": {local, upstream}}}}` as emitted by `scripts/lib/integration-status.sh --json`. `upstream` is `""` when the path is missing upstream; `blobs` is `{}` when the repo has no `.ai/`.
- Produces: `classify-instructions-drift.sh --from <dump.json> --upstream-clone <dir>`. Stdout is TSV with the header `repo path bucket upstream_commit upstream_date action`; `-` fills empty cells. Stderr is one `<bucket>: <n>` line per bucket present, then the caveat.

- [ ] **Step 1: Write the failing test**

Create `tests/run-classify-instructions-drift-tests.sh` (mode 755). `tests/run-all.sh` discovers it by name.

```bash
#!/usr/bin/env bash
#
# run-classify-instructions-drift-tests.sh — Layer-1 tests for
# scripts/classify-instructions-drift.sh (#464). No network: the upstream clone
# is a throwaway git repo.
#
# Usage: tests/run-classify-instructions-drift-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/classify-instructions-drift.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  ✗ %s\n      %s\n' "$1" "$2"; }
# assert_eq <got> <want> <name>
assert_eq() {
  if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3" "want [$2], got [$1]"; fi
}

UP="$T/upstream"
BASE='.ai/base-instructions.md'
CI='.ai/stacks/ci.md'
OLD='.ai/stacks/old.md'

git init -q -b main "$UP"
up() { git -C "$UP" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
commit() { up add -A; up commit -q -m "$1"; }
blob() { git -C "$UP" rev-parse "$1:$2"; }

mkdir -p "$UP/.ai/stacks"
printf 'base v1\n' > "$UP/$BASE"
printf 'ci v1\n' > "$UP/$CI"
printf 'old\n' > "$UP/$OLD"
commit one
C1="$(git -C "$UP" rev-parse --short HEAD)"
BASE1="$(blob HEAD "$BASE")"; CI1="$(blob HEAD "$CI")"; OLD1="$(blob HEAD "$OLD")"
# ci.md is deleted and re-added, so its history holds a commit without the path.
rm "$UP/$CI" "$UP/$OLD"
commit two
printf 'base v2\n' > "$UP/$BASE"
printf 'ci v2\n' > "$UP/$CI"
commit three
BASE2="$(blob HEAD "$BASE")"; CI2="$(blob HEAD "$CI")"
EDITED="$(printf 'base v1 plus a local rule\n' | git hash-object --stdin)"

jq -n --arg b "$BASE" --arg c "$CI" --arg o "$OLD" \
  --arg b1 "$BASE1" --arg b2 "$BASE2" --arg c1 "$CI1" --arg c2 "$CI2" \
  --arg o1 "$OLD1" --arg e "$EDITED" '
  def rec($n; $blobs): {repo: ("owner/" + $n), unreadable: false, instructions: {blobs: $blobs}};
  [ rec("current"; {($b): {local: $b2, upstream: $b2}}),
    rec("behind";  {($b): {local: $b1, upstream: $b2}, ($c): {local: $c1, upstream: $c2}}),
    rec("mixed";   {($b): {local: $e,  upstream: $b2}, ($c): {local: $c1, upstream: $c2}}),
    rec("renamed"; {($b): {local: $b2, upstream: $b2}, ($o): {local: $o1, upstream: ""}}),
    rec("absent";  {}),
    {repo: "owner/unreadable", unreadable: true, instructions: {blobs: {}}} ]' > "$T/dump.json"

out="$(bash "$SCRIPT" --from "$T/dump.json" --upstream-clone "$UP" 2> "$T/err")"
# cell <repo> <path> <column>
cell() { awk -F'\t' -v r="owner/$1" -v p="$2" -v c="$3" '$1 == r && $2 == p {print $c}' <<< "$out"; }

assert_eq "$(sed -n 1p <<< "$out")" \
  "$(printf 'repo\tpath\tbucket\tupstream_commit\tupstream_date\taction')" "header row"
assert_eq "$(wc -l <<< "$out" | tr -d ' ')" "10" "one row per file, plus absent and unreadable"
assert_eq "$(cell current "$BASE" 3)/$(cell current "$BASE" 6)" "current/none" "a file at upstream HEAD is current"
assert_eq "$(cell behind "$BASE" 3)/$(cell behind "$BASE" 6)" "behind/sync" "an old upstream blob is behind"
assert_eq "$(cell behind "$BASE" 4)" "$C1" "behind names the commit that introduced the blob"
assert_eq "$(cell behind "$CI" 3)" "behind" "a deleted and re-added path still finds its old blob"
assert_eq "$(cell mixed "$BASE" 3)/$(cell mixed "$BASE" 4)" "edited/-" "a blob upstream never had is edited"
assert_eq "$(cell mixed "$CI" 3)/$(cell mixed "$CI" 6)" "behind/review" "one edited file sends the whole repo to review"
assert_eq "$(cell renamed "$OLD" 3)/$(cell renamed "$OLD" 6)" "not-upstream/review" "a path gone from upstream goes to review"
assert_eq "$(cell renamed "$OLD" 4)" "$C1" "not-upstream still names a matching old commit"
assert_eq "$(cell absent "$BASE" 3)/$(cell absent "$BASE" 6)" "absent/sync" "a repo without .ai is absent"
assert_eq "$(cell unreadable - 3)/$(cell unreadable - 6)" "unreadable/retry" "an unreadable repo is reported, not dropped"
assert_eq "$(grep -c '^behind: 3$' "$T/err" || true)" "1" "stderr counts files per bucket"
assert_eq "$(grep -c 'CLAUDE.md' "$T/err" || true)" "1" "stderr warns about files the dump does not compare"

# exit_of <args...> → exit status
exit_of() { local ec=0; bash "$SCRIPT" "$@" > /dev/null 2>&1 || ec=$?; printf '%s' "$ec"; }

git clone -q --depth 1 "file://$UP" "$T/shallow"
assert_eq "$(exit_of --from "$T/dump.json" --upstream-clone "$T/shallow")" "64" "a shallow clone is refused"
git clone -q "$UP" "$T/stale"
git -C "$T/stale" reset -q --hard HEAD~1
jq --arg u "$EDITED" '.[0].instructions.blobs[].upstream = $u' "$T/dump.json" > "$T/newer.json"
assert_eq "$(exit_of --from "$T/newer.json" --upstream-clone "$UP")" "64" "a clone lacking the dump's upstream blob is refused"
assert_eq "$(exit_of --from "$T/dump.json" --upstream-clone "$T/stale")" "64" "a clone whose HEAD is behind the dump is refused"
mkdir "$T/plain"
assert_eq "$(exit_of --from "$T/dump.json" --upstream-clone "$T/plain")" "64" "a directory that is not a clone is refused"
printf '{"not": "an array"}\n' > "$T/bad.json"
assert_eq "$(exit_of --from "$T/bad.json" --upstream-clone "$UP")" "2" "a dump that is not an array is a usage error"
assert_eq "$(exit_of --from "$T/dump.json")" "2" "a missing --upstream-clone is a usage error"

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
```

- [ ] **Step 2: Run it to make sure it fails**

Run: `bash tests/run-classify-instructions-drift-tests.sh`
Expected: non-zero exit, `No such file or directory` for the script.

- [ ] **Step 3: Implement `scripts/classify-instructions-drift.sh`** (mode 755)

The header comment documents purpose, usage, buckets, actions and exit codes. `-h`/`--help` prints it. Functions:

- `parse_args`, `require_deps` (git, jq), `die <message> [code=2]`.
- `validate_dump`: `jq -e 'type == "array" and length > 0'`, otherwise exit 2.
- `validate_clone`: exit 64 unless `git -C "$CLONE" rev-parse --is-shallow-repository` succeeds and prints `false`. Then for every distinct pair of path and non-empty `upstream` in the dump, `introducing_commit` (below) must find that blob; otherwise exit 64 with "clone is older than the dump, or not ai-instructions: fetch it and rerun". The lookup walks `HEAD`'s history, so a blob that merely sits in the object store does not count.
- `dump_rows`: one jq call, captured in a variable so its failure aborts. Per record it emits TSV `repo, path, local, upstream`, with `-` for every empty value. An unreadable record emits `repo, -, unreadable, -`. A record without a `.ai/base-instructions.md` blob emits `repo, .ai/base-instructions.md, -, -` in addition to any other blobs it has.
- `introducing_commit <path> <blob>`: prints `<short-hash>\t<YYYY-MM-DD>` of the oldest commit holding that blob at that path, or nothing. Walk `git log --full-history --reverse --format='%H' -- "$path"` and compare `git rev-parse -q --verify "$commit:$path"`, tolerating its failure on commits that deleted the path. Print with `git show -s --format='%h%x09%cs'`.
- `classify_file <path> <local>`: prints `bucket\tcommit\tdate`, following the spec's bucket table. `not-upstream` still reports a matching old commit when there is one.
- `add_actions <rows-file>`: awk reads the file twice, first to find each repo's strongest action, then to append it to every row.
- `summarise <rows-file>`: bucket counts to stderr, then this exact caveat line:

```text
note: only .ai/base-instructions.md and the stack overlay are compared. Hand edits in CLAUDE.md, copilot-instructions.md or SKILL.md are not visible here; check each sync PR's diff.
```

Use one `mktemp` file for the rows, removed by an EXIT trap.

- [ ] **Step 4: Run the test and the lint**

Run: `bash tests/run-classify-instructions-drift-tests.sh && shellcheck -x -e SC1091 scripts/classify-instructions-drift.sh tests/run-classify-instructions-drift-tests.sh`
Expected: `failed: 0`, no shellcheck output.

- [ ] **Step 5: Commit**

```bash
git add scripts/classify-instructions-drift.sh tests/run-classify-instructions-drift-tests.sh
git commit -m "feat(integration): classify instructions drift as behind or edited (#464)"
```

### Task 2: Runbook and `/integration` wording

**Files:**
- Create: `docs/INSTRUCTIONS-RESYNC.md`
- Modify: `commands/integration.md`
- Modify: `scripts/lib/integration-status.sh`
- Test: `tests/run-integration-status-tests.sh`

**Interfaces:**
- Consumes: the command line, buckets and actions from Task 1.
- Produces: nothing later tasks use.

- [ ] **Step 1: Write the failing test**

In `tests/run-integration-status-tests.sh`, after the existing assertion that `$out_bridge` contains `drifted`:

```bash
assert_contains "$out_bridge" "classify-instructions-drift.sh" \
  "the drift caveat names the script that separates behind from edited"
```

- [ ] **Step 2: Run it to make sure it fails**

Run: `bash tests/run-integration-status-tests.sh`
Expected: exactly that assertion fails.

- [ ] **Step 3: Update the caveat in `render_caveats`**

Replace the second bullet with:

```text
- An instructions mismatch is **drifted**, not stale. This report compares
  against upstream HEAD only; `scripts/classify-instructions-drift.sh` checks
  upstream history and separates an old sync from a local edit.
```

Leave the file's header comment alone: `--help` prints it by fixed line numbers.

- [ ] **Step 4: Update `commands/integration.md`**

- In "An instructions mismatch is "drifted", not "stale"", replace the last two sentences (from "An old sync and a deliberate local edit are indistinguishable") with: this report alone cannot tell the two apart; `scripts/classify-instructions-drift.sh` can, by looking the blob up in upstream history.
- In "Acting on it", change the drifted-instructions bullet to: classify first, then sync or upstream, following `docs/INSTRUCTIONS-RESYNC.md`.

- [ ] **Step 5: Write `docs/INSTRUCTIONS-RESYNC.md`**

An operator runbook with these sections, in this order:

1. **Collect and classify**, run from an `agent-workflow` checkout:

   ```bash
   work="$(mktemp -d)"
   bash scripts/lib/integration-status.sh --all --json > "$work/dump.json"
   git clone https://github.com/freaxnx01/ai-instructions "$work/ai-instructions"
   bash scripts/classify-instructions-drift.sh \
     --from "$work/dump.json" --upstream-clone "$work/ai-instructions" > "$work/drift.tsv"
   ```

2. **Read the result**: the bucket and action table from the spec.
3. **Record it**: commit counts for the whole fleet, and rows for public repos only, under `docs/ai-notes/`. This repo is public, so names of private repos stay in the local TSV. Get the public names with `gh repo list <owner> --limit 500 --visibility public --json nameWithOwner --jq '.[].nameWithOwner'`.
4. **`review` repos**: compare the local file with upstream, open a PR to `ai-instructions` for edits worth sharing, merge it, then sync the repo. State that `/propose-ai-instructions` scans only `justfile` recipes today, so `.ai/*.md` edits go upstream by hand. For `not-upstream`, first pick the overlay that replaced the old one.
5. **`sync` repos**: run `/sync-ai-instructions` in the repo, one PR per repo, never a direct push. Check the diff of `CLAUDE.md`, `.github/copilot-instructions.md` and `SKILL.md` for hand edits the classifier cannot see. For `absent` repos: every active repo is synced; archived and dead repos are skipped (decision of 2026-12-22 on #464).
6. **Verify**: collect and classify again. The end state is that every active repo has action `none`.

- [ ] **Step 6: Run the full suite and the lint**

Run: `bash tests/run-all.sh && just lint`
Expected: `failed: 0`, all hooks pass. If Docker or pre-commit is missing, run shellcheck on the changed scripts and say in the PR which hooks did not run.

- [ ] **Step 7: Commit**

```bash
git add docs/INSTRUCTIONS-RESYNC.md commands/integration.md scripts/lib/integration-status.sh tests/run-integration-status-tests.sh
git commit -m "docs(integration): add the instructions resync runbook (#464)"
```
