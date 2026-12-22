# Default-branch push guard for implement runs — design (#743)

## Problem

A re-dispatched `ai-implement` run in a consumer (freaxnx01/game-rhyflitzer, issue
#1284, run 46857722347) pushed five commits `089ccca0..76c64104` straight to `main`.
There was no PR, no CI and no review. Draft PR#1297 for the same issue was still open
from the previous attempt. The run then reported **success**.

## Root cause (measured)

- **The agent starts on the default branch.** `actions/checkout` runs
  `git checkout --progress --force -B main refs/remotes/origin/main` (run log, implement
  job, 10:06:27). Nothing in `agent-implement.yml` moves HEAD off it before the agent
  steps.
- **The only branch instruction is one closing line of prompt.**
  `build-agent-prompt.sh:141` says "Implement the change on a new branch". The
  implementation contract comment, which the prompt frames as governing, says
  **"Commit and push after every task"** and never names a branch (consumer #1284,
  contract comment, line 21). Haiku (`claude-haiku-4-5`, 77 turns) committed where it
  stood and ran `git push`.
- **The agent pushed, not the pipeline.** Both commits are dated 10:08:03 and 10:09:26,
  inside the agent step (10:06:46–10:10:37). No pipeline script pushes `HEAD`. The only
  pushes in `scripts/` go to a named salvage branch (`verify-or-recover-pr.sh:157`) or
  to a PR's head ref from a separate clone (`self-fix-pr.sh:177`). The agent transcript
  artifact has expired, so the exact command is not recoverable.
- **Nothing refuses or detects the push.** The consumer's `main` is unprotected, and
  the runner token can write it. `verify-or-recover-pr.sh` then found the *old* PR#1297
  (`found=true pr-present=true pr-number=1297`). The judge counted that as the run's PR,
  so the run ended `success`.

## Goal

An implement run never moves the consumer's default branch. A re-dispatch with an open
pipeline draft PR continues on that PR's branch. If the guard is bypassed anyway, the
run fails loudly instead of reporting success.

## Design — three layers

### 1. Put HEAD on the right branch before any agent runs

There is a new script, `scripts/prepare-agent-branch.sh`. It runs as a step right after
"Configure git identity" and before "Fetch issue context", so it covers the Claude, SDK
and OpenCode paths alike.

- It calls `find-pipeline-pr.sh` in issue mode, with the same `AUTHOR_ALLOWLIST` the
  verify step passes.
- **Open pipeline draft PR found** → fetch its `head-ref` and check it out as a local
  tracking branch (`git checkout -B <ref> origin/<ref>`).
- **None found, or the fetch fails** → create `ai/issue-<N>-<run-id>` from the current
  HEAD. The run id makes the name unique, so a stale remote branch from an earlier
  closed attempt cannot cause a non-fast-forward push.
- It records the remote default-branch SHA (`git ls-remote origin refs/heads/<default>`).
- Outputs: `branch`, `pr-number` (empty for a fresh branch), `default-sha`.

### 2. Make the default branch unpushable from the runner

`prepare-agent-branch.sh` also writes an untracked `.git/hooks/pre-push`. The hook
refuses any push whose remote ref is `refs/heads/<default>` and prints why. This follows
the `.git/info/exclude` pattern at `agent-implement.yml:603-613`: it is local to the
runner checkout and never appears in a diff.

If the consumer sets `core.hooksPath`, `.git/hooks` is ignored. The script then skips the
hook and prints a notice rather than overwriting the consumer's own hooks. Layers 1 and 3
still apply.

### 3. Tell the agent which branch it is on

`build-agent-prompt.sh` reads two new optional variables, `AGENT_BRANCH` and
`AGENT_PR_NUMBER`. They only change the GitHub closing text.

- **Branch belongs to an open PR**: "You are on branch `X`, the head of open draft PR
  #N for this issue. Commit and push to this branch (`git push origin HEAD`). Do NOT
  open a new pull request. Update PR #N's description instead. Never push to `<default>`."
- **Fresh branch**: "You are on branch `X`, created for this run. Commit there, push with
  `git push -u origin HEAD`, and open a DRAFT pull request … `Closes #N` …. Never push
  to `<default>`."
- **`AGENT_BRANCH` unset** (Azure DevOps, older callers, tests): the existing text,
  byte for byte. The Azure DevOps texts are not touched.

### 4. Tripwire: fail the run if the default branch moved because of it

There is a new script, `scripts/check-default-branch-untouched.sh`. It runs as an
`always()` step after the last agent step and before "Verify or recover PR". It reads
the remote default SHA again with `ls-remote`, which does not fetch.

- **Unchanged** → exit 0.
- **Changed, and the new SHA exists in the local object store** → only this run can
  have created it, because nothing has fetched since checkout. Emit `::error::` and a
  step-summary block naming the before and after SHAs, then exit 1. The implement job
  fails, so the run cannot report `success`.
- **Changed, but the new SHA is unknown locally** → a human or another workflow pushed
  concurrently. Emit `::notice::` and exit 0.

## Non-goals

- Reverting commits already on `main`. Rewriting a shared branch is a one-way door and
  stays a human call.
- Requiring branch protection in consumers. That is consumer configuration;
  `docs/CONSUMER-SETUP.md:418` already points at branch protection for required checks.
- Whether `size:S` → Haiku for `agent:claude` is intended. The issue lists it as not
  investigated, and it is unrelated to the push target.
- The Azure DevOps path (`implement-azdo.sh`), which pushes from its own driver.

## Testing

All tests are Layer 1 and use only local bare git repos as `origin`, with no network.

- `tests/run-prepare-agent-branch-tests.sh` covers:
  - a fresh branch;
  - an existing PR branch (seeded via `PIPELINE_PRS_JSON`);
  - a fetch failure that falls back to a fresh branch;
  - a hook that refuses a push to the default branch but allows one to the work branch;
  - `core.hooksPath` set, so no hook is written;
  - the workflow wiring order.
- `tests/run-check-default-branch-untouched-tests.sh` covers:
  - no change;
  - a run-created push, which must fail;
  - a foreign concurrent push, which must pass.
- `tests/run-build-agent-prompt-tests.sh` gains cases for both new GitHub texts, plus
  an unset `AGENT_BRANCH` returning the existing text byte for byte.
