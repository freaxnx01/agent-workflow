# Recover the PR after an agent timeout; never wait on an unbootable check — design

**Issue:** #437 · **Status:** approved (quick mode, headless, 2026-12-18)
**Related:** #567 (timeout detection in the gate), #311 (wall-clock cap scales with turns),
#320 (out-of-harness contract variant, not yet merged), #362 (empty-run grading)

## Problem

In `freaxnx01/game-kit-racer`, runs 36350505301 (#14) and 36350949662 (#15) pushed
their plan tasks within about 10 minutes. They then spent the rest of the
90-minute agent cap in `Run Claude Code` and opened no PR.

Reproduced from the run data (`gh run view … --json jobs`):

- `Run Claude Code` (the base action, not the SDK) concluded `failure`, which
  was the step timeout.
- `Upload raw Claude output` and `Adapt execution_file -> result.json` were both
  skipped. The killed action never set `execution_file`.
- So `Verify or recover PR` was **skipped**. Its `if:` requires a result file
  (`.github/workflows/agent-implement.yml:1224`).

The plan of #14 ends with an in-game Playwright check under
`--use-gl=swiftshader` (issue body, plan lines ~1121-1194). The game never
finishes booting there.

### What current `main` already does

Those runs predate the `implement_gate` job. On today's `main`:

- The gate detects the timeout and grades it `error_agent_timeout`
  (`scripts/detect-agent-timeout.sh`, #567).
- The gate's `find_pr` runs on a timeout (`agent-implement.yml:1603`), but it
  only **looks up** an existing PR.
- `verify_pr` is still skipped on a base-action kill, for the same reason as
  above. Nothing opens the PR for the pushed branch.

The gap is still there: finished, pushed work ends with no PR. The report says
`ai:failed` without a PR instead of `ai:partial` with one.

## Goals

1. When the agent step is killed by its wall-clock cap, and the agent's branch is
   pushed and ahead of the default branch with no pipeline PR, open the draft PR
   from that branch in the implement job. The gate's existing `find_pr` then finds
   it and grades it `ai:partial` (#567 path, unchanged).
2. The implementation contract tells the agent never to wait on a verification
   that cannot complete in headless CI. Mark it as a manual check in the PR and
   move on.
3. `/enrich` tells writing-plans to leave out in-game browser steps when the repo
   or spec records that the app does not boot headless. Each one becomes a manual
   check listed for the PR.

## Non-goals

- **Watchdog.** Idea 1 in the issue (cancel the run after N idle minutes) is
  deferred. See A3.
- Salvaging *uncommitted* work on a timeout (see A2).
- Gate-side recovery (see A1).
- The `browser-game` overlay text. It lives in `freaxnx01/ai-instructions`, not in
  this repo.
- OpenCode. `Run OpenCode` has no step-level cap.

## Approaches

1. **Implement-job recovery via the existing script (chosen).** Add a
   `TIMEOUT_RECOVERY=true` mode to `scripts/verify-or-recover-pr.sh`. Run it from
   a new step right after `Verify or recover PR`, gated on an agent-step
   `failure`. The script confirms the cap was spent, using the same rule as
   `detect-agent-timeout.sh` (elapsed since the trusted `agent_reached` marker ≥
   cap). It then reuses the tested find / branch-ahead / open-draft path. The
   checkout is on the agent's branch, so branch discovery is free.
2. **Gate-side recovery.** After `find_pr` returns `found=false` and
   `timed-out=true`, discover `feature/<N>-*` branches through the API and open
   the PR. This survives a job-level kill of the implement job. The cost is new
   branch discovery and compare-via-API code in the trusted job, plus a
   naming-convention dependency. Rejected for now: the job cap is required to
   stay above the agent cap (`agent-implement.yml:896-899`), so post-steps get
   their time.
3. **Widen `verify_pr`'s `if:` only.** Rejected. Its `IS_ERROR` short-circuit
   would still swallow the SDK case, and a crash would be treated like a timeout.

## Design

### 1. Shared timeout rule — `scripts/lib/agent-timeout.sh`

Add `agent_cap_spent STARTED CAP_MINUTES NOW`. It returns 0 when `STARTED` is an
integer, `CAP_MINUTES` is a positive integer without a leading zero, and
`NOW - STARTED >= CAP*60`. Otherwise it returns 1. This is the check currently
inline in `detect-agent-timeout.sh:47-63`. That script sources the helper; its
behaviour and tests are unchanged.

### 2. `verify-or-recover-pr.sh` timeout mode

New optional env: `TIMEOUT_RECOVERY` (default `false`), `AGENT_STARTED_AT`,
`AGENT_TIMEOUT_MINUTES` and `NOW` (a test seam).

When `TIMEOUT_RECOVERY=true`:

- If `agent_cap_spent` is false, emit `false false false false` and exit 0. A
  crash stays owned by the existing handling.
- Otherwise, skip the `IS_ERROR` short-circuit and run steps 2-4 as today (find
  existing → branch usable → open draft).
- **No salvage.** If the branch is unusable, emit not-present and exit, even when
  the worktree is dirty.
- The recovery PR body is: `Recovered by pipeline after the agent step hit its
  wall-clock cap (<cap> min). Pushed tasks are below; remaining plan tasks were
  not done. Closes #<N>.`

Default mode (`TIMEOUT_RECOVERY` unset) is byte-for-byte today's behaviour.

### 3. Workflow step

This goes in `.github/workflows/agent-implement.yml`, directly after `Verify or
recover PR`:

```yaml
      - name: Recover PR after an agent timeout
        id: timeout_pr
        if: always() && !inputs.dry-run && (steps.claude_run.outcome == 'failure' || steps.claude_sdk_run.outcome == 'failure') && steps.verify_pr.outputs.pr-present != 'true'
        env:
          ISSUE_NUMBER, REPO, DEFAULT_BRANCH, GH_TOKEN, AUTHOR_ALLOWLIST — as verify_pr
          TIMEOUT_RECOVERY: 'true'
          AGENT_STARTED_AT: ${{ steps.agent_reached.outputs.started-at }}
          AGENT_TIMEOUT_MINUTES: ${{ inputs.claude-timeout-minutes }}
        run: bash .claude-pipeline/scripts/verify-or-recover-pr.sh
```

The gate's `find_pr` (`:1603`) already runs on `timed-out == 'true'` and grades the
recovered PR. Gate code does not change.

### 4. Contract bullet

Add one bullet to both "Turn budget discipline" lists in
`commands/gh/implementation-contract.md` (code variant `:96-113`, buildless
variant `:190-201`):

> - **Never wait on a check that cannot finish here.** If a verification cannot
>   complete in headless CI (the page never finishes booting, it needs a real GPU,
>   or it waits for a signal that cannot arrive), stop it. Do not sleep or poll
>   for it. List it in the PR description as a manual check still owed, and move
>   on to the next task.

### 5. `/enrich` Step 4 rule

Add a paragraph to both Step 4 sections of `commands/enrich.md` (GitHub and
Forgejo):

> **No in-game browser steps for an app that does not boot headless.** If the
> repo (`AGENT-NOTES.md`, the stack overlay) or the spec records that the app does
> not finish booting in headless CI, the plan must not contain a Playwright or
> browser step that loads the full app. Write it as a manual check for the PR
> description instead. Harness-level browser checks that do not need the full boot
> stay. Tell writing-plans this rule explicitly.

## Testing

- **Layer 1, `tests/run-script-tests.sh` (verify-or-recover section):**
  - timeout mode with cap spent opens the PR, with the new body text;
  - cap not spent is a no-op;
  - `IS_ERROR=true` with cap spent still recovers;
  - dirty worktree with an unusable branch does not salvage;
  - the workflow block wires the env.
- **Layer 1, new `tests/run-agent-timeout-lib-tests.sh`:** the boundary cases of
  `agent_cap_spent`. The existing `tests/run-agent-timeout-tests.sh` stays green
  unchanged.
- **Layer 1, doc tests:** the contract bullet appears in both variants. The
  enrich rule appears in both Step 4 sections.
- `actionlint` + `shellcheck`.

## Consequences

- A timed-out run with pushed work now ends `ai:partial` with a draft PR instead
  of `ai:failed` with none. `/ai-stats` ship and partial rates shift.
- Runner minutes are still burned up to the cap. Only the prompt guidance (parts 4
  and 5) reduces the burn.
- `commands/gh/implementation-contract.md` is also the target of #320's pending
  out-of-harness variant. Whichever lands second rebases onto the other.
- The plan edits `.github/workflows/agent-implement.yml`, so dispatch needs the
  workflows-write opt-in (see the issue's dispatch warning).
