# Unique stub issue numbers in the Layer-2 test callers (#531)

## Intent

`agent-implement.yml` keys its concurrency group on the caller's issue number
with `cancel-in-progress: true`
(`.github/workflows/agent-implement.yml:462-464`). Every `call-*` job in
`.github/workflows/agent-implement.test.yml` passes a stub `issue-number`
(9001, 9002, …). Two callers with the same number share one group, so one
cancels the other at startup. PR #527 (#518) added
`call-opencode-model-not-found` with `issue-number: 9014`, a number another
caller already used; the job was cancelled on every run until commit a344d27
renumbered it to 9015. Nothing detected it. A Layer-1 assertion must.

## Goals

- `tests/run-all.sh` (CI `test` job and `just test`) fails when two jobs in
  `agent-implement.test.yml` that call `agent-implement.yml` pass the same
  `issue-number`. The failure names the number and both job ids.
- The same check covers `agent-review.test.yml`'s `pr-number`. Its callee keys
  the concurrency group on `pr-number`
  (`.github/workflows/agent-review.yml:146-148`) and the test file's header
  already documents that each caller needs its own number
  (`.github/workflows/agent-review.test.yml:8-10`). Same bug class, two extra
  lines.
- A negative control: the check is run against a fixture that contains a
  duplicate and must report it, so a parser that silently finds nothing cannot
  pass.

## Non-goals

- Making a cancelled scenario turn the run red (that is #530).
- Collisions between *concurrent runs* of the same test workflow (documented
  as accepted in `agent-review.test.yml:12-15`).
- Changing any stub number. The current numbers are unique (9001–9017,
  9020–9022 for implement; 9101–9106 for review).

## Approaches

1. **A section in `tests/run-script-tests.sh`, parsing the YAML with
   `python3` + PyYAML** — chosen. The same file already asserts structural
   facts about exactly these two test workflows with the same tooling (the
   permission-union sections, `tests/run-script-tests.sh:5436-5500`). Parsing
   the YAML lets the check look only at jobs whose `uses:` is the callee and
   read `with.<key>`, so a comment or another workflow's input cannot
   confuse it.
2. A `grep 'issue-number:' | sort | uniq -d` in `lint.yml` — rejected: inline
   bash in a workflow step is against the stack rules, and a text grep cannot
   scope to the callee's callers.
3. A new standalone `tests/run-*-tests.sh` runner — rejected: more
   boilerplate for three assertions, and #530 is adding its own runner that
   reads the same workflow; keeping this in the existing section avoids a
   file collision with it.

## Design

- Helper `stub_numbers FILE CALLEE KEY` (python3 + yaml) prints one
  `<job-id> <value>` line per job in `FILE` whose `uses:` ends with `CALLEE`
  and whose `with:` has `KEY`.
- Helper `stub_number_dupes` reads those lines on stdin and prints one
  `<value>: <job-id> <job-id>…` line per value used more than once, sorted.
- Fixture `tests/fixtures/test-workflow-duplicate-stub-numbers.yml`: three
  callers of `./.github/workflows/agent-implement.yml` (two share 9014), plus
  one caller of another workflow also using 9014 (must be ignored).
- Assertions: fixture → exactly `9014: call-a call-b`; real implement file and
  real review file → no duplicates, and at least one caller found in each.

## Left to the builder

Nothing material. Section placement: directly after the `agent-review.test.yml
— caller permissions` section.
