# opencode external-directory rejections — regression guards on top of #525 (#566)

## Problem

A headless opencode run ends its session when an `ask` permission gets rejected. #566
records two runs that died on `external_directory`:

- game-rhyflitzer run 39326381307 (#353). The agent `read` a mistyped sibling checkout
  (`game-rhyflifter`) outside the workspace. The stream ended on a `tool-calls` step,
  and #558 now retries it as a cut-off.
- game-rhyflitzer#776, run 42604007109 (2026-11-09, opencode 1.15.13, `z-ai/glm-5.3`).
  The agent ran `cat /proc/version`. Its log says
  `permission requested: external_directory (/proc/*); auto-rejecting`. The run report
  says `**Outcome:** :x: failed: run completed but no PR was opened` (17 turns, $0.07).
  That means the adapter called the run **success**, and #558's cut-off check did not
  fire, because the stream did not end on `tool-calls`.

## Relation to #525

#525's merged spec (`docs/superpowers/specs/2026-12-19-opencode-headless-permissions-design.md`)
already fixes the cause and the classification:

- It injects `external_directory: "allow"` (spec, Design → Permission config). This
  overrides the measured 1.15.13 default `external_directory: {"*": "ask", …}`.
- It marks any stream as `error_permission_rejected` when a `tool_use` carries the
  rejection text. The check does not care how the stream ends.

So #566 adds no production code. It adds two regression guards for the shapes #525's
tests do not probe:

1. **Probe paths.** #525's effective-rule test only probes `/tmp/x` and
   `/home/runner/work/_temp/x`. #566 adds `/proc/version` (pseudo-filesystem) and
   `/home/runner/work/game-rhyflifter/index.html` (sibling of the checkout). Both must
   resolve to `allow`.
2. **Stream shape.** Every #525 adapter fixture either ends on a `tool-calls` step or
   carries an error event. None covers "rejected tool call, then the run goes on and
   finishes with `reason: "stop"`", which is how run 42604007109 got reported as
   success. #566 adds that fixture and asserts it gives `error_permission_rejected`, not
   success.

The stream of run 42604007109 is gone: artifact 13667007691 returns 404. The new fixture
is **derived** from the real rejection stream (`tests/fixtures/opencode-cut-after-tool-calls.json`
as of today, run 39326381307). Only the ending changes: a text part and a final
`step_finish` with `reason: "stop"`. It is not a reconstruction of the expired stream.

## Goals

- The effective-rule test proves that `external_directory` resolves `/proc/version` and
  a sibling-checkout path to `allow`.
- An adapter test proves that a rejection followed by a normal `stop` finish gives
  `subtype: error_permission_rejected`, `is_error: true`, which `classify-failure.sh`
  turns into `class=permission_rejected`.

Non-goals: any change to the permission block, the adapter, the classifier, the report
or the attempt cap. Those belong to #525. Also no `.github/workflows/` change.

## Approaches

- **A — Test-only follow-up to #525 (chosen).** Two probes and one fixture, in the test
  files #525 creates or extends.
- **B — Fold the guards into #525's plan.** Rejected, because it edits another issue's
  enriched plan from this issue's run.
- **C — An independent fix in #566.** Rejected, because it duplicates #525's design in
  the same files, and two concurrent PRs would conflict.

## Dependency

Dispatch #566 only after #525's implementation PR has merged. Both tasks extend
`tests/run-opencode-model-tests.sh` and `tests/run-script-tests.sh`, which #525's
Tasks 1 and 3 change, and they use #525's evaluator and subtype. Once #525 lands, both
guards are expected to **pass at once**. They guard against regressions, so a missing
red is not a defect here.

## Acceptance criteria

See the issue body. The criteria are mirrored there.
