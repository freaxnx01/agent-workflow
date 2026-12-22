# check-json on tests/fixtures — design

Issue: #496

## Problem

`.pre-commit-config.yaml` gives the `check-json` hook `exclude: ^tests/fixtures/`.
Every one of the 158 `*.json` files under `tests/fixtures/` is skipped, so a
fixture with a syntax error passes the hook. The error then shows up later as a
parse error inside a Layer-1 test, not as a lint failure at the point of edit.

The exclude is there for a reason. Its comment says: "tests/fixtures/ holds
deliberately-malformed JSON/JSONL used to test the pipeline's parse-salvage
paths". As of 2026-12-18, **12 of the 158** fixture `.json` files do not parse as
a single JSON document, and this is on purpose:

| File | Why it is not one JSON document |
|---|---|
| `tests/fixtures/ai-funnel-graphql.json` | two concatenated GraphQL pages (`gh api --paginate` output) |
| `tests/fixtures/backlog-milestone/milestones-two-pages.json` | two concatenated pages |
| `tests/fixtures/backlog-milestone/unmilestoned-two-pages.json` | two concatenated pages |
| `tests/fixtures/migrate-guard/milestones-open-and-closed.json` | concatenated pages |
| `tests/fixtures/migrate-guard/unmilestoned-two-pages.json` | two concatenated pages |
| `tests/fixtures/opencode-cut-after-tool-calls.json` | JSONL event stream |
| `tests/fixtures/opencode-model-not-found.json` | JSONL event stream |
| `tests/fixtures/opencode-rate-limit.json` | JSONL event stream |
| `tests/fixtures/opencode-success.json` | JSONL event stream |
| `tests/fixtures/review-fenced-approve.json` | JSON wrapped in a Markdown fence (salvage path) |
| `tests/fixtures/review-malformed.json` | deliberately malformed review output |
| `tests/fixtures/review-prose-approve.json` | JSON wrapped in prose (salvage path) |

Scanning only `tests/fixtures/**/*.json` as the issue asks would therefore fail
`pre-commit run --all-files` on those 12 files immediately.

## Design

Replace the blanket directory exclude with an **explicit per-file exclude list**
of exactly those 12 files. Use pre-commit's verbose-regex form (`(?x)` with one
path per line), so each opt-out shows up as its own line in review. The hook then
checks every other fixture `.json`, which is 146 today, plus every one added later.

A future fixture that is malformed on purpose has to be added to the list
explicitly. That is the point: an opt-out becomes a visible decision instead of
the default.

The comment above the hook is rewritten to say this. Nothing else in the config
changes.

## Rejected alternatives

- **Rename the 12 files** to `.jsonl` / `.txt` so they fall out of the `.json`
  type filter. That is cleaner by extension, but it touches every test script
  and test case that names them, which is far more churn than a lint-scoping fix
  needs, and it risks breaking Layer-1 tests.
- **A separate `check-json` instance** limited to `^tests/fixtures/`, with its
  own exclude list. It does the same job as one hook with a narrower exclude,
  but adds a second hook entry.

## Verification

- `pre-commit run check-json --all-files` passes with the new config.
- Break one valid fixture (for example, add a trailing `,` in
  `tests/fixtures/ai-stats-records.json`), run the hook on it, and see it fail.
  Then revert the change. The break is not committed.
- `pre-commit run --all-files` (`just lint`) stays green.

## Acceptance criteria

- `check-json` in `.pre-commit-config.yaml` no longer excludes all of
  `^tests/fixtures/`.
- The only fixtures it excludes are the 12 files listed above, each named
  individually.
- `pre-commit run check-json --all-files` passes.
- A deliberately broken valid fixture makes `check-json` fail (checked by hand,
  not committed).
- The comment on the hook explains the per-file opt-out rule.
