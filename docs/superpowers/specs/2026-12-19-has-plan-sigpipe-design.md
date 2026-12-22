# has-plan SIGPIPE race in build-agent-prompt.sh: design (#532)

## Problem

Run reports for #518 (run 38512975506) and #521 (run 38590972916) said
`**Plan:** none` although both issue bodies carried a full
`## Implementation Plan` section. #517's report on the same day said
`Plan: enriched`.

## Root cause (reproduced)

`post-run-report.sh:411-414` prints the Plan line from `HAS_PLAN`, which the
workflow takes from `needs.implement.outputs.has-plan`
(`agent-implement.yml:485`, `:1659`). That output is written by
`build-agent-prompt.sh:162-165`:

```bash
has_plan=false
if printf '%s' "$body" | grep -qi '^## Implementation Plan'; then
  has_plan=true
fi
```

The script runs under `set -euo pipefail`. `grep -q` exits on its first match
while `printf` is still writing. `printf` then dies of SIGPIPE (exit 141), and
`pipefail` turns a successful match into a false condition. This is the race
#280 already fixed in `classify-turns.sh:110-117` with a here-string.

Measured on 2026-12-19:

- The current bodies of #517 (27 KB), #518 (57 KB) and #521 (65 KB) all
  return 141 under `pipefail` and 0 without it.
- `build-agent-prompt.sh` fed `tests/fixtures/issue-body-large-plan.md`
  (57 KB) through the `ISSUE_JSON` seam prints `has-plan=false` on **25 of 25**
  runs.

Whether the race hits depends on body size and scheduling. That is why #517's
report could say `enriched` on the runner.

## Turn budget (the issue's second question)

It was not affected. `classify-turns.sh` runs its own detection, and that
detection already uses a here-string (`classify-turns.sh:117`,
`grep -qi '^## Implementation Plan' <<< "$ISSUE_BODY"`). It never reads
`has-plan`. #518's four-task plan got 120 turns through the task-count branch
(`classify-turns.sh:131`). Note that "114 of 120" does not prove this by
itself: an unplanned issue also gets 120 (`ai-funnel.sh:214`). The code path
is the evidence.

## Haiku routing on #521 (raised in the issue comment)

Out of scope here. The model pick comes from `classify-task.sh:222` and
`:225`, which have the same `printf | grep -q` race. An early keyword match for
Opus can be lost while a late match for Haiku survives. #516's committed plan
already replaces both greps with here-strings
(`docs/superpowers/plans/2026-12-19-classify-task-plan-aware.md`, Task 4).
Fixing them here as well would collide with that plan.

## Goals

- `has-plan` is `true` on every run whose body has the heading, at any body
  size.
- A regression test proves this over repeated runs on a large body.

## Non-goals

- Other `printf | grep -q` sites: `classify-failure.sh:176-197`,
  `verify-or-recover-pr.sh:89`, `integration-status.sh:280-314` and
  `classify-task.sh:222/225` (that last pair is owned by #516). These are
  discoveries and are not touched here.
- Backfilling the Plan line on past run reports, or correcting `/ai-stats`
  history.
- Changing the prompt text, the comment filter or the forge branches.

## Approaches

1. **Here-string (chosen).** `grep -qi '^## Implementation Plan' <<< "$body"`.
   It has no pipe, so there is no race. It matches the precedent in
   `classify-turns.sh` and the convention #516 adopts.
2. Bash regex on the whole body (`[[ $body =~ ... ]]`) with multiline
   anchoring. Rejected: bash ERE has no multiline `^`, so it needs a
   `(^|$'\n')` workaround and reads worse than approach 1.
3. `grep -qi … || true` around the pipe, or `set +o pipefail` locally.
   Rejected: this masks the exit code without removing the race's cause, and
   it differs from the repo's established fix.

## Design

- `scripts/build-agent-prompt.sh`: replace the pipe with the here-string, and
  add a short comment that points at `classify-turns.sh` and #280/#532.
- `tests/run-build-agent-prompt-tests.sh`: in the `has-plan output` section,
  feed `tests/fixtures/issue-body-large-plan.md` through `ISSUE_JSON` (built
  with `jq --rawfile`). Assert `has-plan=true` on all 25 runs, mirroring
  `run-script-tests.sh:700-727`.

## Left to the builder

Nothing material. The exact comment wording is the builder's call.
