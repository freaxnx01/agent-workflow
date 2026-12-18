# ensure-issue-labels: report label failures truthfully (#383)

## Problem

`create()` in `scripts/ensure-issue-labels.sh` prints `present: <name>` whenever
`forge_label_ensure` fails. It does that whether the label already existed (the
intended idempotent case), the token lacked `issues: write`, the repo was missing, or
the API was down. The script then exits 0. So the `/autopilot` lane's pre-dispatch
guard (`ensure_repo_labels`, `scripts/autopilot.sh:206-224`, used at `:520-523`) only
fires when the whole call breaks. It never fires on a real per-label failure, which is
the #380 failure it was added to prevent.

## Design

### 1. Detect presence by reading, not by parsing an error message

`create()` stops classifying failures itself:

- `forge_label_ensure` succeeds → print `created: <name>`.
- It fails → record the name and the first line of its stderr, and return 0. Under
  `set -e` a non-zero return would end the script at the first bad label.

After the last `create` line, if any create failed, the script reads the repo's labels
**once** through a new forge verb, `forge_label_names`, and checks each failed name
against that list:

- The name is in the list → `present: <name>`. This covers both "already exists" and a
  create that failed although the label is there.
- The name is not in the list → `failed: <name>: <reason>`.
- The read itself fails → every failed-create name is `failed: <name>: <reason>
  (label list unreadable)`. This fails closed. "Could not read" must never collapse
  into "present", which is the #377 pattern.

`forge_label_names` (in `scripts/lib/forge.sh`):

- github: `gh label list --repo "$REPO" --limit 1000 --json name --jq '.[].name'`.
  Without `--limit`, `gh label list` stops at 30 labels and every label after that
  reads as missing.
- azdo: succeeds with empty output. `forge_label_ensure` is a no-op that returns 0
  there, so this verb is never reached on azdo.
- anything else: returns 2 with the same "no label adapter" message as
  `forge_label_ensure`.

### 2. Strict exit status is opt-in

- `ENSURE_LABELS_STRICT=1`: exit **64** when any label ends up `failed:`. 64 is the
  first task-specific code under the stack's exit-code convention, and 2 (REPO unset)
  is unchanged.
- Unset (the default): exit 0 as today, but the output is now accurate.

`scripts/autopilot.sh`'s `ensure_repo_labels` sets `ENSURE_LABELS_STRICT=1`. The lane's
existing skip path (`skipped (label ensure failed)`) then fires on a genuine per-label
failure, with no other driver change.

The in-pipeline step (`.github/workflows/agent-implement.yml`, "Ensure issue labels
exist") and `scripts/onboard-consumer.sh` keep the default:

- The implement job continues on a label failure, which the issue says it may
  reasonably want.
- `pipeline-ref` defaults to `main` (`agent-implement.yml:130-141`). A tag-pinned
  consumer can therefore run a new script under old workflow YAML. A new non-zero
  default would fail its implement job, and no edit to the workflow file could guard
  that consumer.
- No workflow file is edited.

### 3. Comments and docs

- Update the script header (output vocabulary, `ENSURE_LABELS_STRICT`, exit 64, the
  migration note).
- Replace the now-false comment in `autopilot.sh` ("per-label failures are swallowed…
  can only ever fail for…").
- Update the stale rationale on driver test 3 in `tests/run-autopilot-driver-tests.sh`.
- Add a CHANGELOG `[Unreleased]` → `Fixed` entry.

## Testing

Layer 1, using the existing `tests/mocks/gh` seams `GH_MOCK_FAIL_MAP` (with stderr) and
`GH_MOCK_STDOUT_MAP`:

- **Forge adapter:** check the argv of `forge_label_names` on github, and that an
  unimplemented forge returns 2.
- **Script, all creates succeed:** every label is `created:`, `label list` is never
  called, and the strict run exits 0.
- **Script, creates fail with "already exists" and the list shows those labels:**
  `present:`, strict exit 0.
- **Script, one create fails with HTTP 403 and the label is not listed:** `failed:`
  with the reason, default exit 0, strict exit 64, and a label late in the registry is
  still attempted.
- **Script, `label list` fails:** the failed-create labels report `failed:` and the
  strict run exits 64.
- **Autopilot driver, the real script rather than a stubbed `ensure_repo_labels`:**
  inject a 403 on `label create needs-human`, then assert that `o/r skipped (label
  ensure failed)` is logged, that the enrich stub never ran, and that no `issue edit`
  happened.

The existing suites keep passing unchanged, because the mock defaults to exit 0 with
empty stdout. That covers plan-size, pipeline-alarm, enrich-headless-doc and the
`#380` wiring tests.
