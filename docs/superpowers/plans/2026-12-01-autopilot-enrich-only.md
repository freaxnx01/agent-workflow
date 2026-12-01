# Autopilot enrich-only mode — Implementation Plan (#737)

**Goal:** `autopilot.conf` accepts `enrich=<owner/name>`. Such a repo gets unattended
headless enrichment without the merge gates (agent.yml `ai-review-ai-merge`, test
gate) and without dispatch labels. Dispatching stays with `bridge dispatch`.

**Architecture:** An enrich= repo joins `AUTOPILOT_REPOS` (so file order, the
global cap and the accept_low allowlist check work unchanged) and is flagged in a
new `AUTOPILOT_ENRICH_ONLY` assoc array. The driver branches on that flag in two
places: before eligibility (skip `repo_eligible` — and never expand
`AUTOPILOT_GATES[$repo]`, which aborts under `set -u`), and in `process_issue`
after all three label re-reads, just before the dispatch write.

## Global Constraints

- Use Test-Driven Development for every task: write a failing test first, watch it fail, implement minimally to pass, verify green.
- Bash conventions of the CI stack overlay (`set -euo pipefail`, quoted expansions, shellcheck clean).
- Escalation paths (`needs-human`, timeout, crash, incomplete enrich) stay shared code — no enrich-only copy.
- Duplicate `repo=`/`enrich=` lines are pre-existing behaviour and out of scope.
- `/enrich --headless` never applies `ai-implement` itself (commands/enrich.md, Headless mode step 5; Step 6 only clears readiness labels), so the driver's no-dispatch branch is the only dispatch decision.

### Task 1: Config parser accepts `enrich=`

**Files:** `scripts/lib/autopilot-config.sh`, `tests/run-autopilot-config-tests.sh`

Tests first (in `run-autopilot-config-tests.sh`, new section "enrich-only repos (#737)"):

- `repo=o/a:ci.yml` + `enrich=o/b` loads rc 0; `AUTOPILOT_REPOS` = `o/a o/b` in file order;
  `AUTOPILOT_ENRICH_ONLY[o/b]` = 1; `o/a` not in `AUTOPILOT_ENRICH_ONLY`; no gate for `o/b`.
- A config with only `enrich=` lines loads rc 0 (the empty-allowlist check counts both keys).
- `enrich=not-a-repo` → rc 1, stderr contains `<file>:<line>:` and `enrich must be owner/name`.
- `repo=o/r:ci.yml` then `enrich=o/r` → rc 1, stderr names `<file>:2:` and `both repo= and enrich=`.
- Same in reverse order (`enrich=` first) → rc 1, names line 2.
- `enrich=o/b` + `accept_low=o/b` → rc 0, `AUTOPILOT_ACCEPT_LOW[o/b]` = 1.
- A reload of a repo=-only config leaves `AUTOPILOT_ENRICH_ONLY` empty.

Implementation: `declare -gA AUTOPILOT_ENRICH_ONLY=()` at source time, reset in the
loader; per-key line maps (`repo_line`, `enrich_line`) to report the second
occurrence of a cross-listed repo; empty-allowlist message names both keys. Update
the header comment.

Verify: `bash tests/run-autopilot-config-tests.sh` green; `shellcheck -x scripts/lib/autopilot-config.sh`.

### Task 2: Driver skips the merge gates and the dispatch labels

**Files:** `scripts/autopilot.sh`, `tests/run-autopilot-driver-tests.sh`

Tests first (new section "enrich-only repos (#737)"), config `max_per_run=1\nenrich=o/r\n`:

- Eligibility skip: gh map serves `agent-yml-no-merge.yml` and no protection. A real run
  still calls the enrich stub with `41`, and the gh mock log has **no** call matching
  `agent.yml`, `actions/workflows` or `protection` (proves skipped, not passed).
- Clean enrich (`gh-clean.map`): zero `issue edit` lines in the mock log; output contains
  `o/r#41 enriched (enrich-only, not dispatched)`.
- Dry run: output contains `would: enrich headless (enrich-only)` and not `then dispatch`.
- Parity: `ENRICH_RC=7` → one `issue edit` with `--add-label needs-human`.
- Driver exits 4 on a config listing `o/r` as both `repo=` and `enrich=`.
- `--help` still reaches the last exit code and leaks no code (existing tests; bump
  `usage()`'s `sed` range if the header grows).

Implementation: `check_repo_eligible <repo>` — enrich-only prints
`eligible (enrich-only: merge gates not checked)` and returns 0, else delegates to
`repo_eligible "$repo" "${AUTOPILOT_GATES[$repo]}"`. In `process_issue`, an
`enrich_only` suffix for the dry-run line (`would: enrich $mode (enrich-only) (clone …)`)
and, after the parked re-read, `log_issue … "enriched (enrich-only, not dispatched)"; return 0`
before `AUTOPILOT_WROTE=1`. Update the header comment.

Verify: `bash tests/run-autopilot-driver-tests.sh` green; `shellcheck -x scripts/autopilot.sh`.

### Task 3: Docs and example config

**Files:** `docs/AUTOPILOT.md`, `setup/autopilot.conf.example`, `commands/autopilot.md`

- `AUTOPILOT.md`: new section "Enrich-only repos" (what it is, which gates apply —
  allowlist only, why — nothing merged, hand-off to `bridge dispatch`, accept_low allowed,
  both-listed is exit 4); "What it takes for a repo to be touched" marks gates 2 and 3
  as `repo=`-only; "Reading the log" gains `enriched (enrich-only, not dispatched)`.
- `conf.example`: commented `#enrich=freaxnx01/bridge` block; qualify the
  "needs ai-review-ai-merge" comment as repo=-only.
- `commands/autopilot.md`: mention that enrich= repos are enriched but not dispatched.

Verify: `bash tests/run-all.sh` green; `just lint` (or actionlint+shellcheck) green.
