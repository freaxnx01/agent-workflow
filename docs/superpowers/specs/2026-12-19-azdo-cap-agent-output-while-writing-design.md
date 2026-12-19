# Cap the agent's result and bundle while they are written (#629)

Follow-up from the review of #626 (#591, agent user boundary).

## Problem

In an Azure Pipelines run the agent runs as `awf-agent`. Two of the things it
produces are streamed to disk **as `azp`** with no size limit:

- **Result JSON.** `scripts/lib/agent-cmd-claude-implement.sh` runs
  `boundary_exec_claude … > "$out"` (`agent-cmd-claude-implement.sh:58`). The
  64 KiB cap (`RESULT_MAX_BYTES`, `implement-azdo.sh:124`) is checked by
  `cap_file_bytes` only after the file has been written
  (`implement-azdo.sh:470`).
- **Git bundle.** `boundary_collect` runs
  `boundary_sudo awf-agent-git "$workspace" bundle "$base" > "$bundle"`
  (`scripts/lib/agent-boundary.sh:188`). The bundle has no size cap at all. It
  is verified only after it has been written.

A hostile agent can write gigabytes to either file. They land under the driver's
work directory on the agent volume, which is a denial of service against later
jobs on the same host.

## Design

Stop each write at its cap plus one byte, so the over-cap check has something to
see and the disk never takes more than the cap. Both caps apply only in pipeline
mode. A local run keeps the trust model of a human at a terminal and is not
changed.

### Result JSON

- The 64 KiB constant moves into `scripts/lib/agent-boundary.sh` as
  `AWF_RESULT_MAX_BYTES=65536`. It is a fixed constant, not an environment
  override: it matches the GitHub gate (#571). `implement-azdo.sh` already sources
  the library (`implement-azdo.sh:86`) and sets
  `RESULT_MAX_BYTES="$AWF_RESULT_MAX_BYTES"`, so there is one source of truth.
- In the `AGENT_WORKSPACE` branch, `agent-cmd-claude-implement.sh` pipes the
  agent's stdout through `head -c $((AWF_RESULT_MAX_BYTES + 1))` into `$out`.
- `head` exits 0, so with `set -o pipefail` the wrapper's exit status is still
  the agent's. `classify_attempt` sees the same `AGENT_RC` as today.
- When the output is too large, `head` closes the pipe and the agent may die of
  SIGPIPE (rc 141). That does not matter: the file has `cap + 1` bytes and fails
  `cap_file_bytes`. `import_agent_result` already empties the file in that case,
  `import-result-output.sh` writes its synthetic `error_invalid_evidence` result
  (`import-result-output.sh:106`), and the attempt reports
  `the agent handed over no valid result evidence` as `bug`. That is exactly the
  issue's requested outcome, so no new rejection path is added.

### Bundle

- `scripts/lib/agent-boundary.sh` gains
  `AWF_BUNDLE_MAX_BYTES="${AWF_BUNDLE_MAX_BYTES:-536870912}"` (512 MiB). This
  follows the env-overridable defaults already at the top of the file
  (`AWF_BOUNDARY_DIR`, `AWF_WS_ROOT`, `agent-boundary.sh:50-51`).
- `boundary_collect` pipes the entry point's stdout through
  `head -c $((AWF_BUNDLE_MAX_BYTES + 1))` into `$bundle`. It keeps the producer's
  status from `PIPESTATUS[0]`.
- It checks the bundle's size **before** it interprets that status. A bundle
  over the cap returns a new code, **5**, with the stderr line
  `agent boundary: the agent bundle is over <N> bytes`. The over-cap file is
  deleted before returning. The size check comes first because the producer of
  an over-cap bundle usually dies of SIGPIPE, and status 141 would otherwise
  read as "could not read the agent commits".
- Below the cap, status 3 still means "no commit beyond base", and any other
  non-zero status still returns 1.
- The header's return-code list documents code 5.
- In `implement-azdo.sh`, `collect_agent_commits` gets a `5)` case that records
  the evidence error `the agent bundle is over the size cap`. That makes the
  attempt `bug`, the same as every other untrusted-evidence outcome.
- `azdo-self-fix.sh`'s `collect_fix` already treats any non-zero status as
  `stop 4 "…did not come back as a verifiable commit"` (`azdo-self-fix.sh:132`).
  It needs no change.

### Tests (Layer 1)

- `tests/run-agent-boundary-lib-tests.sh`:
  - A seed → commit → collect round trip with `AWF_BUNDLE_MAX_BYTES=100`.
    Expect rc 5, the "over" message, nothing in `refs/awf/collected`, and no
    `out.bundle` left behind.
  - The existing round trip still passes under the default cap.
  - A `wrapper` case whose stub CLI prints 70 000 bytes through the boundary.
    `$WRAP_OUT` must be exactly 65 537 bytes.
  - The existing wrapper cases still pass, with unchanged rc.
- `tests/run-implement-azdo-tests.sh`:
  - `run_pipeline success AWF_BUNDLE_MAX_BYTES=100`. Expect `failed: bug`, the
    evidence line `the agent bundle is over the size cap`, no PR and nothing
    pushed.
  - The existing `success-oversized` case still passes unchanged.

## Out of scope

- **The self-fix log.** `agent-cmd-claude-fix.sh` writes the fix agent's stdout
  and stderr to `self-fix-agent-output.log` without a cap
  (`agent-cmd-claude-fix.sh:43`). See Consequences.
- **The agent's own workspace.** `/home/awf-agent/ws` is the agent's to fill.
  Bounding it needs a quota or a separate volume, which is host provisioning.

## Acceptance criteria

- [ ] In pipeline mode the result file the implement wrapper writes never
  exceeds `AWF_RESULT_MAX_BYTES + 1` bytes, whatever the agent prints. An
  over-cap result still ends as `error_invalid_evidence`, with evidence line
  `the agent handed over no valid result evidence` and outcome `failed: bug`.
- [ ] In pipeline mode the bundle `boundary_collect` writes never exceeds
  `AWF_BUNDLE_MAX_BYTES + 1` bytes. An over-cap bundle returns 5, is deleted,
  and is never verified or fetched.
- [ ] `implement-azdo.sh` reports an over-cap bundle as `failed: bug`, with
  evidence line `the agent bundle is over the size cap`. It opens no PR and
  pushes nothing.
- [ ] `AWF_BUNDLE_MAX_BYTES` defaults to 536870912 (512 MiB) and can be
  overridden from the environment. `RESULT_MAX_BYTES` in `implement-azdo.sh`
  comes from `AWF_RESULT_MAX_BYTES` in the library.
- [ ] Below the caps, behaviour does not change: the wrapper's exit status is
  the agent's, and `boundary_collect` still returns 0, 1, 3 or 4 as before.
- [ ] Local (non-pipeline) runs are unchanged.
- [ ] `tests/run-agent-boundary-lib-tests.sh`,
  `tests/run-implement-azdo-tests.sh`, `tests/run-azdo-isolation-tests.sh`,
  `actionlint` and `shellcheck` all pass.
