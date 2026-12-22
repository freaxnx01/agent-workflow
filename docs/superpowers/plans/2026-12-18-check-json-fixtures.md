# check-json on tests/fixtures Implementation Plan

> **For agentic workers:** Implement task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the `check-json` pre-commit hook check fixture JSON under `tests/fixtures/`, except for the 12 fixtures that are not valid JSON on purpose.

**Architecture:** One config edit. Replace `exclude: ^tests/fixtures/` on the `check-json` hook with a `(?x)` verbose-regex exclude that names each intentionally-invalid fixture.

**Tech Stack:** pre-commit, `pre-commit/pre-commit-hooks` v6.0.0 `check-json`.

Spec: `docs/superpowers/specs/2026-12-18-check-json-fixtures-design.md`

---

### Task 1: Scope check-json to everything but the intentionally-invalid fixtures

**Files:** `.pre-commit-config.yaml`

- [ ] **Step 1: Confirm the failing state (the gap)**

Run:

```bash
printf '{"broken": ,}\n' > tests/fixtures/zz-probe.json
pre-commit run check-json --files tests/fixtures/zz-probe.json
```

Expected: `check json...(no files to check)Skipped`. This is the bug.

- [ ] **Step 2: Replace the exclude**

In `.pre-commit-config.yaml`, replace this block:

```yaml
      - id: check-json
        # tests/fixtures/ holds deliberately-malformed JSON/JSONL used to test
        # the pipeline's parse-salvage paths — not config to validate.
        exclude: ^tests/fixtures/
```

with:

```yaml
      - id: check-json
        # Fixtures are checked too (#496): a malformed one should fail here,
        # not later as a confusing parse error inside a test. The files below
        # are deliberately NOT one JSON document — concatenated --paginate
        # pages, JSONL event streams, or review output the parse-salvage paths
        # must cope with. A new intentionally-invalid fixture is opted out by
        # adding its exact path here; never widen this back to a directory.
        exclude: |
          (?x)^tests/fixtures/(
            ai-funnel-graphql\.json|
            backlog-milestone/milestones-two-pages\.json|
            backlog-milestone/unmilestoned-two-pages\.json|
            migrate-guard/milestones-open-and-closed\.json|
            migrate-guard/unmilestoned-two-pages\.json|
            opencode-cut-after-tool-calls\.json|
            opencode-model-not-found\.json|
            opencode-rate-limit\.json|
            opencode-success\.json|
            review-fenced-approve\.json|
            review-malformed\.json|
            review-prose-approve\.json
          )$
```

- [ ] **Step 3: Verify the probe now fails**

Run:

```bash
pre-commit run check-json --files tests/fixtures/zz-probe.json; echo "exit=$?"
rm tests/fixtures/zz-probe.json
```

Expected: `check json...Failed` and `exit=1`. Then delete the probe file. Do not commit it.

- [ ] **Step 4: Verify the full tree passes**

Run: `pre-commit run check-json --all-files`
Expected: `check json...Passed`. If a fixture outside the 12 fails, look at it. If it is malformed by design (its test feeds it to a salvage or `--paginate` path), add its exact path to the list. If not, fix the fixture.

- [ ] **Step 5: Verify the excluded set is exactly the invalid set**

Run:

```bash
find tests/fixtures -name '*.json' -print0 | sort -z | while IFS= read -r -d '' f; do
  python3 -c 'import json,sys;json.load(open(sys.argv[1]))' "$f" 2>/dev/null || echo "$f"
done
```

Expected: exactly the 12 paths in the exclude list. No exclude entry should name a file that parses fine.

- [ ] **Step 6: Run the whole lint gate**

Run: `just lint`
Expected: all hooks pass (yamllint accepts the block scalar).

- [ ] **Step 7: Commit**

```bash
git add .pre-commit-config.yaml
git commit -m "ci(pre-commit): run check-json on tests/fixtures (#496)"
```
