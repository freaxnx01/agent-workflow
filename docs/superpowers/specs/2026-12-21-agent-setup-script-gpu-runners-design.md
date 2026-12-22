# Pre-agent setup script for GPU runners (#984) — design

**Status:** spec written headless (`/enrich --quick --headless`); the isolation
decision below is open and routed to a human (`needs-human`).

## Intent

A GitHub-hosted runner has no GPU, so any browser test the implementing agent
runs renders WebGL in SwiftShader: about 10x slower and not what players see.
game-rhyflitzer now blocks SwiftShader outright, so the agent only *writes*
browser tests and never sees them RED or GREEN inside its own run. The goal is
to let a consumer run the agent (and the self-fix agent) on a GPU runner, with a
consumer-owned step that prepares the GPU browser before the agent starts.

## What exists today

- `runner-labels` already places the `implement` job and both review jobs
  (`ai_review_ai_merge`, `ai_review_human_merge` — where self-fix runs) on any
  pool, self-hosted included (`.github/workflows/agent-implement.yml:469`,
  `:1734`, `:2348`).
- `gate-runner-labels` / `allow-shared-gate-runner` keep the verdict jobs off
  the agent's machine, and `check-gate-runner-isolation.sh` refuses a
  self-hosted run without them (#592 F7, `agent-implement.yml:652-668`).
- Env reaches the agent only through the process env of its step
  (`agent-implement.yml:874-879`); anything written to `$GITHUB_ENV` by an
  earlier step is in that env.
- A failure before "Mark the agent step reached" is reported on the issue by
  `implement_prefail` (`agent-implement.yml:1234-1255`), with no agent cost.
- `self-fix-pr.sh` clones the PR head into its own `WORK_DIR`
  (`scripts/self-fix-pr.sh:121`); the job workspace stays at the consumer's
  default-branch checkout.

**Missing:** a hook to start the GPU Chromium and export `PW_CDP_ENDPOINT` /
`PW_CDP_RESTART` before the agent starts, as game-rhyflitzer's `tests.yml`
"Start Chromium on the GPU" step does.

## Goals

- New optional input `agent-setup-script`: a path, relative to the consumer
  repo root, run with `bash` before the agent starts. It runs in `implement` and
  before the self-fix loop in both review jobs.
- Variables the script exports via `$GITHUB_ENV` reach the Claude CLI, the Agent
  SDK and OpenCode subprocesses, and the self-fix agent.
- The deprecated `claude-implement.yml` shim declares and forwards the input.
- Docs: `CONSUMER-SETUP.md` (input, contract, example) and
  `RUNNER-REQUIREMENTS.md` (job-container toolchain requirement).

## Non-goals

- Changing game-rhyflitzer's `runner-labels`. That is a consumer-repo change,
  and it waits on the isolation decision below.
- Building or changing the `gh-runner-gpu:1` image. It is a homelab artifact.
  This repo documents what `ensure-toolchain.sh` needs from it.
- GPU capacity planning. That is the operator's call per consumer.

## Anti-goals

- A free-form command string run with `bash -c`/`eval`. The CI overlay forbids
  `eval`, and an expression-interpolated `run:` is an injection sink.
- Handing the setup script any secret or token.
- Running agent-authored code as setup. The script must come from the trusted
  default-branch checkout.

## Open decision (⛔, needs a human)

Running the agent job on homelab hardware puts its credentials on a machine
that can reach the LAN. Those credentials are the App installation token
(contents/PRs/issues write), the OAuth token, and the token persisted in
`.git/config`. game-rhyflitzer and agent-workflow are both **public** repos
(`gh api repos/…/game-rhyflitzer --jq .private` → `false`). The CI overlay says
"Never attach self-hosted runners to public repos", and
`docs/RUNNER-REQUIREMENTS.md:45` repeats that public repos stay on
`ubuntu-latest`. game-rhyflitzer already runs *test* jobs on these runners.
The agent job differs: it runs an LLM with write tokens and Bash
(`agent-implement.yml:940`).

The pipeline hook is generic and safe on its own: it adds nothing unless a
consumer points `runner-labels` at a self-hosted pool. But the only motivating
use is exactly that. Someone has to decide, before dispatch, whether the
pipeline should ship a feature whose intended use contradicts the overlay rule
for public repos. If yes, the docs need the security note that comes with it.

## Approaches

1. **Repo-relative script path, run by a pipeline wrapper script (chosen).**
   `scripts/run-agent-setup.sh` validates the path (relative, no `..`, regular
   file inside the workspace) and runs `bash "$path"`. No interpolation into
   `run:`. Fixture-testable.
2. **Free-form `setup-command` string** (the issue's example name). The most
   flexible, but it needs `bash -c` on an input value, which is an injection
   sink and against the overlay's no-`eval` rule. Rejected.
3. **Composite action reference** (`setup-action: ./.github/actions/gpu`).
   `uses:` cannot take an expression, so a reusable workflow cannot call a
   consumer-chosen action. Rejected.

## Design

### Input

`agent-setup-script` (string, default `''`) in `agent-implement.yml` and in the
shim, forwarded verbatim. Empty means no step runs.

### Wrapper `scripts/run-agent-setup.sh`

Env-driven, per the overlay: `AGENT_SETUP_SCRIPT` and `GITHUB_WORKSPACE`.

- An empty `AGENT_SETUP_SCRIPT` exits 0 and prints nothing to do.
- Usage errors exit `2` with a `::error title=Agent setup script::…`
  annotation. The cases are an absolute path, any `..` segment, a path that
  does not resolve to a regular file under `GITHUB_WORKSPACE` (checked after
  `realpath`, so a symlink out of the tree is refused too), and an unset
  `GITHUB_WORKSPACE`.
- Otherwise it runs `bash "$resolved"` from `GITHUB_WORKSPACE` and propagates
  the script's exit code. A non-zero exit also gets a `::error::` naming the
  script and the code.

### Placement in `implement`

One step, `id: agent_setup`, placed after "Check human-merge gate" / its stub
and **before "Mark the agent step reached"**. It has `timeout-minutes: 10`, and
its `if:` is:

```
inputs.agent-setup-script != '' && steps.attempt_cap.outputs.proceed != 'false'
  && steps.pause_gate.outputs.paused != 'true'
```

It is not gated on `stub-claude`, so Layer-2 act scenarios can exercise it.
Consequences:

- A paused or capped run never starts Chromium.
- A failing setup fails `implement` before `agent-eligible` is true, so
  `implement_prefail` reports it on the issue and no agent tokens are spent.
- The step runs from the default-branch checkout, before any agent step, so it
  is trusted code in the #535 sense.

### Placement in the review jobs

In both `ai_review_ai_merge` and `ai_review_human_merge` there is one step,
`id: agent_setup`, right before "Ensure OpenCode toolchain (self-fix)". Its
`if:` is that self-fix step's own condition plus
`&& inputs.agent-setup-script != ''`, so Chromium starts only when a self-fix
will actually run. It has `continue-on-error: true` (the #474 posture: the job
still reaches the verdict step), and the self-fix loop's `if:` gains
`&& steps.agent_setup.outcome != 'failure'`. A failed setup therefore skips
self-fix. The existing "skipped → trust the first verdict" path then keeps the
`request_changes` verdict, which leaves the PR blocked rather than fixed
without a GPU. The setup step emits a `::warning::` saying self-fix was skipped.

### Secrets

The setup step's `env:` holds only `AGENT_SETUP_SCRIPT` (from the input). It
holds no `GH_TOKEN`, no `secrets.*`, and no `steps.app_token.*`. A structural
test enforces this.

### Tests

- `tests/run-agent-setup-tests.sh` (Layer 1) covers the empty input, absolute
  path, `..`, a missing file, a directory, a symlink escaping the workspace,
  a script that exports to `$GITHUB_ENV` (the export lands), and exit-code
  propagation.
- `tests/run-agent-setup-workflow-tests.sh` (structural, in the
  `run-billing-label-workflow-tests.sh` style with mutation deltas) checks:
  - the input is declared in both files and forwarded by the shim;
  - in `implement`, the step sits after `gate_runner_isolation`, `pause_gate`
    and `attempt_cap`, and before `agent_reached`;
  - the `if:` clauses match the design;
  - in both review jobs, the step sits before `self_fix` and `self_fix` is
    gated on its outcome;
  - no setup step's env references `secrets.`, `GH_TOKEN` or `app_token`.
- `tests/run-agent-isolation-tests.sh` keeps its shim-parity check. The new
  input is added there only if that test enumerates the forwarded inputs
  explicitly.

## Left to the builder

- Wording of the annotations and docs.
- Whether the wrapper's `::warning::` for skipped self-fix lives in the wrapper
  or in a one-line follow-up step.
