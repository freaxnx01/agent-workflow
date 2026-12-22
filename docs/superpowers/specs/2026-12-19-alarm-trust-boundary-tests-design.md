# Alarm trust-boundary tests: make them as strong as their names (#537)

## Problem

The independent review of PR #534 (#521) found two tests in
`tests/run-pipeline-alarm-tests.sh` that are weaker than their names.

1. **"forged stream + exhausted key -> no pause"** (lines 284-291). It forges an
   event named `UnknownError`. The adapter only lifts provider-call evidence from
   events named `APIError` (`scripts/adapt-opencode-result.sh:46`, `:133-139`).
   So this case only proves the event-name filter. A real forger would write
   `APIError`. The trust boundary the test is named for is the **request host**:
   `provider_refused_payment` requires `api_host == openrouter.ai`
   (`scripts/classify-failure.sh:84-87`). That boundary is not tested end to end.
2. **`resume-alarm-forged.json`** (lines 1027-1035). `pipeline-resume.sh` lists
   alarms with `--json number` only (`scripts/pipeline-resume.sh`, the
   `gh issue list ... --label "$ALARM_LABEL"` call), so the forged body in the
   fixture is never read. The dispatch assertions in that case pass whether the
   fixture is forged or not. The only real protection is
   `assert_not_contains "$gh_log" 'number,body'`, and it depends on field order.
   A regression that requested `--json body,number`, `--json number,title,body`,
   or `gh issue view 7 --json body` would pass it.

## Goal

Each of the two tests fails when the boundary it is named for regresses.

## Design

### Part 1: end-to-end forged `APIError` events

Add three end-to-end cases next to the real-refusal case at line 293-298. Each
copies that case exactly (`APIError`, status 403, message
`Key limit exceeded (monthly limit)`, `isRetryable:false`, `KEY_EXHAUSTED`) and
changes **only** the request URL:

| Trick | URL |
|---|---|
| lookalike host | `https://openrouter.ai.evil.example/api/v1/chat/completions` |
| userinfo | `https://openrouter.ai@evil.example/api/v1/chat/completions` |
| plain http | `http://openrouter.ai/api/v1/chat/completions` |

Because the real-refusal control pauses, the URL is the only thing that can
explain a non-pause.

Each case asserts on the classifier's `pause=` output
(`scripts/classify-failure.sh:209-212`), not only on `class`:

- `pause` is `false`. This covers every pause class (`out_of_credits`,
  `claude_billing`, ...), not just `out_of_credits`.
- `class` is non-empty. This stops a crashed classifier, which prints nothing,
  from passing as "no pause".

The existing `UnknownError` case stays: it still guards the event-name filter.
It is renamed to say so: `"non-APIError event + exhausted key -> no pause"`.

A small helper, `classify_stream <ndjson-line>...`, runs the adapter and the
classifier and prints the classifier's stdout (the `class=` and `pause=` lines).
It is defined in this section and used by the new cases only. Rewriting the
existing cases to use it is out of scope.

### Part 2: the resume never reads an alarm body

Rewrite the `(sec)` case at lines 1027-1035 in place, still using
`resume-alarm-forged.json`:

- Keep the dispatch assertions (666/667 not dispatched, exactly one
  `--add-label ai-implement`). They are defence in depth: if a regression both
  reads the body and parses its marker block, they fail.
- Replace the `'number,body'` assertion with order-independent checks on the gh
  argv log:
  - The alarm-list line (the logged call containing `--label pipeline-paused`)
    exists, and its `--json` field list contains no `body` field. The check
    splits the comma-separated field list, so field order does not matter.
  - No logged call reads the alarm on its own: no `issue view 7` and no
    `api ... issues/7` (with `7` as the whole number).
- Rename the case comment to say what it protects: the resume never requests
  an alarm body, whatever the body says.

### Proving the tests can fail

This change touches tests only, so it has no failing-test-first step. Instead,
each task carries a **temporary mutation** of production code. The implementer
applies it, watches the new assertions go red, and reverts it:

- Part 1: make the adapter's host capture also accept `http://` (in the
  `capture("^https://...")` at `scripts/adapt-opencode-result.sh:135`). The
  plain-http case must fail. Then delete the host check in
  `provider_refused_payment`. All three cases must fail.
- Part 2: change `--json number` to `--json body,number` in the alarm list call
  in `scripts/pipeline-resume.sh`. The rewritten case must fail. Then put the
  original back, add a stray `gh issue view "$alarm" --repo "$REPO" --json body`
  read, and check that it fails too.

No production file changes in the final diff.

## Out of scope

- `paused-gate-alarm-forged.json` (line 888-894): the gate really reads that
  body. It is a different test.
- Production behaviour in `classify-failure.sh`, `adapt-opencode-result.sh` and
  `pipeline-resume.sh`.
- Refactoring the other `adapt_events | classify-failure.sh` cases.

## Acceptance criteria

- Three new end-to-end cases (lookalike host, userinfo, plain http) feed an
  `APIError` event that differs from the pausing real-refusal case only in its
  URL. Each asserts `pause=false` and a non-empty `class`.
- The `UnknownError` case is renamed to describe the event-name filter it tests.
- The `resume-alarm-forged.json` case asserts, independent of field order, that
  the alarm-list call requests no `body` field and that no call reads alarm #7
  on its own.
- Each new assertion was seen to fail under the mutations above, and every
  mutation was reverted.
- `bash tests/run-pipeline-alarm-tests.sh` passes. `shellcheck -x` on the test
  file passes. The full Layer-1 suite passes.
- The final diff touches only `tests/run-pipeline-alarm-tests.sh`.
