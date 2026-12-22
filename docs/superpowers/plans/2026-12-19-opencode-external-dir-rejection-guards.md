# opencode external-directory rejection guards Implementation Plan (#566)

> **Precondition: dispatch only after #525's implementation PR has merged.** This plan
> extends test code #525 creates. Before writing anything, check that
> `scripts/lib/opencode-permissions.sh` exists and that `scripts/adapt-opencode-result.sh`
> contains `error_permission_rejected`. If either is missing, stop and report that #525
> has not landed. Do not implement #525's changes here.

**Goal:** Add regression guards proving that #525's headless permission config allows
`external_directory` for `/proc/*` and sibling-checkout paths. Also prove that a rejected
tool call followed by a normal `stop` finish is classified `permission_rejected`, not
success.

**Architecture:** Test-only. Two probe pairs go into #525's effective-rule test. One new
adapter fixture is derived from the real rejection stream.

**Tech Stack:** Bash 5, jq, Layer-1 fixture tests.

Spec: `docs/superpowers/specs/2026-12-19-opencode-external-dir-rejection-guards-design.md`

## Global Constraints

- No production code changes: nothing under `scripts/` and nothing under `.github/workflows/`.
- Both guards may pass on the first run once #525 is in. That is expected, so do not
  change production code to "make a red appear". If a guard **fails**, #525's
  implementation misses the case. Stop and report it. Do not change the assertion.
- Fixtures contain no secrets and no real tokens.

### Task 1: Probe `/proc` and a sibling checkout in the effective-rule test

**Files:** `tests/run-opencode-model-tests.sh`

- [ ] **Step 1: Write the probes.** Find #525's effective-rule test, named something
  like "injected permissions resolve no known ask". It evaluates
  `defaults + injected` with `findLast` over `(permission, pattern)` pairs. Add these
  two pairs to its "must not resolve to `ask`" list:
  - `external_directory` / `/proc/version`
  - `external_directory` / `/home/runner/work/game-rhyflifter/index.html`

  Also assert that each resolves to exactly `allow`.
- [ ] **Step 2: Add a baseline probe.** Assert that with opencode's defaults alone,
  `external_directory` / `/proc/version` resolves to `ask`. This keeps the guard honest:
  it shows the default config is what killed run 42604007109.
- [ ] **Step 3: Run** `bash tests/run-opencode-model-tests.sh`. Expected: all pass.

### Task 2: Rejection followed by a `stop` finish is not success

**Files:** `tests/fixtures/opencode-permission-rejected-then-stop.json`, `tests/run-script-tests.sh`

- [ ] **Step 1: Create the fixture.** Copy `tests/fixtures/opencode-permission-rejected-tool.json`
  (#525's copy of the real run-39326381307 rejection stream). Keep every existing
  event, including its `step_finish` with `reason: "tool-calls"`. Then append one
  more step: a `step_start`, a `text` part reading `I cannot read that path;
  continuing without it.`, and a `step_finish` with `reason: "stop"`. Reuse the
  `sessionID`, and give the new `step_finish` the same `tokens` shape as the existing
  one. The stream now ends on `stop`, so #558's cut-off check does not fire.

  The stream keeps the `tool_use` whose `state.error` equals
  `The user rejected permission to use this specific tool call.` It has no `error`
  event.
- [ ] **Step 2: Write the test.** In `tests/run-script-tests.sh`, next to #525's
  permission-rejected adapter assertions, run `scripts/adapt-opencode-result.sh` on the
  new fixture with `MODEL=z-ai/glm-5.3`. Assert:
  - `subtype` = `error_permission_rejected`
  - `is_error` = `true`
  - the result contains `Tool: read`

  Then pipe the adapter output through `scripts/classify-failure.sh` and assert
  `class=permission_rejected`. Name: "opencode rejection then stop finish → permission_rejected (#566)".
- [ ] **Step 3: Run** `bash tests/run-script-tests.sh`. Expected: all pass.

### Task 3: Full verification

**Files:** none (verification only)

- [ ] **Step 1:** `bash tests/run-all.sh`. Expected: all pass.
- [ ] **Step 2:** `shellcheck -x -e SC1091 tests/run-opencode-model-tests.sh tests/run-script-tests.sh`. Expected: clean.
- [ ] **Step 3:** `git diff --name-only origin/main` lists only the three files from Tasks 1–2.
