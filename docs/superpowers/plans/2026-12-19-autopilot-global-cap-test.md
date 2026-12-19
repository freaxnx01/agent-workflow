# Autopilot global-cap test — Implementation Plan (#513)

**Goal:** Add a Layer-1 test proving `max_per_run` is one budget across all repos in a run, not one per repo.

**Architecture:** Test-only. A new section in `tests/run-autopilot-driver-tests.sh` runs `scripts/autopilot.sh --dry-run` with a two-repo config and a per-repo `gh` mock map; a new one-issue fixture feeds the first repo. No production code changes.

**Spec:** `docs/superpowers/specs/2026-12-19-autopilot-global-cap-test-design.md`

**Global constraints:** Bash prelude and quoting rules from `CLAUDE.md`; `shellcheck -x -e SC1091` must stay clean; do not edit `scripts/autopilot.sh` or the existing cap tests.

---

### Task 1: One-candidate issue fixture

**Files:** `tests/fixtures/autopilot/issues-one.json`

- [ ] **Step 1: Create the fixture**

```json
[
  {
    "number": 7,
    "body": "the only candidate in the first repo",
    "createdAt": "2026-09-01T00:00:00Z",
    "labels": [
      {
        "name": "needs-enrichment"
      }
    ]
  }
]
```

- [ ] **Step 2: Verify it is valid JSON**

Run: `jq -e 'length == 1' tests/fixtures/autopilot/issues-one.json`
Expected: `true`

### Task 2: Two-repo global-cap test section

**Files:** `tests/run-autopilot-driver-tests.sh`

- [ ] **Step 1: Write the test**

Insert this section directly after the `section "--max overrides the config"` block (after its `assert_eq "--max 1 yields one line" …` line) and before `section "an ineligible repo is skipped with its reason"`:

```bash
section "the cap is global across repos (#373, #513)"

# One remaining counter spans the repo loop, so the second repo only gets what
# the first left over. o/a holds one candidate, o/b three (issues-mixed.json:
# #41, #49, #50). Global cap 2 → o/a#7 + o/b#41. A per-repo cap would also
# yield o/b#49 — three lines. o/a must hold FEWER than the cap, or o/b is never
# queried and "gets what remains" is not observable.
printf 'max_per_run=2\nrepo=o/a:ci.yml\nrepo=o/b:ci.yml\n' > "$TMPDIR_T/ap-two.conf"
# Derived from the main map so any repo-agnostic eligibility key stays in its
# order; only the per-repo lines are replaced. The repos/o/<x> catch-all lines go
# last so they never shadow the protection/runs keys (#381).
{
  grep -v -e '^issue list' -e '^repos/o/r' "$TMPDIR_T/gh.map"
  printf 'issue list --repo o/a\t%s\n' "$FIX/issues-one.json"
  printf 'issue list --repo o/b\t%s\n' "$FIX/issues-mixed.json"
  printf 'repos/o/a\t%s\n' "$FIX/repo-meta.json"
  printf 'repos/o/b\t%s\n' "$FIX/repo-meta.json"
} > "$TMPDIR_T/gh-two.map"
out="$(GH_MOCK_STDOUT_MAP="$TMPDIR_T/gh-two.map" "$DRIVER" --config "$TMPDIR_T/ap-two.conf" --dry-run)"
assert_eq "two repos share one cap of 2" "2" "$(printf '%s\n' "$out" | grep -c 'would:')"
case "$out" in
  *"o/a#7"*) pass "the first repo's candidate is taken" ;;
  *) fail "the first repo's candidate is taken" "output was: $out" ;;
esac
case "$out" in
  *"o/b#41"*) pass "the second repo gets the remaining slot" ;;
  *) fail "the second repo gets the remaining slot" "output was: $out" ;;
esac
case "$out" in
  *"o/b#49"*) fail "the second repo gets no fresh cap of its own" "output was: $out" ;;
  *) pass "the second repo gets no fresh cap of its own" ;;
esac
```

- [ ] **Step 2: Run the suite — the new section passes**

Run: `tests/run-autopilot-driver-tests.sh`
Expected: exit 0, the four new checks marked ✓.

If `o/a#7` / `o/b#41` do not appear, check the log line format (`log_issue` in `scripts/autopilot.sh`) and the mock map — do not loosen the assertions.

- [ ] **Step 3: Prove the test discriminates (mutation check, not committed)**

Temporarily move `local remaining="$AUTOPILOT_MAX_PER_RUN"` in `main` (`scripts/autopilot.sh`) to the first line inside `for repo in "${AUTOPILOT_REPOS[@]}"; do`, run the suite, and confirm `two repos share one cap of 2` and `the second repo gets no fresh cap of its own` fail. Record which checks failed — the PR description must report them. Then restore the file:

Run: `git checkout -- scripts/autopilot.sh && git diff --quiet scripts/autopilot.sh && echo restored`
Expected: `restored`

- [ ] **Step 4: Lint**

Run: `shellcheck -x -e SC1091 tests/run-autopilot-driver-tests.sh`
Expected: no output, exit 0.

- [ ] **Step 5: Commit**

```bash
git add tests/fixtures/autopilot/issues-one.json tests/run-autopilot-driver-tests.sh
git commit -m "test(autopilot): cover the per-run cap across two repos

Closes #513"
```

### Task 3: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** Run every Layer-1 suite the repo has (`just test` if present, else each `tests/run-*-tests.sh`). Expected: all pass.
- [ ] **Step 2:** `git diff --stat origin/main` lists only the two files above.
