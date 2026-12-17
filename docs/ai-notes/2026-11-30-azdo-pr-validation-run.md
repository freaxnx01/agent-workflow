# Azure DevOps PR validation — Layer-3 run (2026-11-30)

The Layer-3 check for #699 (private feeds in PR validation, section 9.6 of
`docs/AZDO-PIPELINE-SETUP.md`) and #703 (validation on its own pool, section
9.7). Run in the personal sandbox project, on `<agent-host>`.
`AGENT_WORKFLOW_REF` of both pipelines was pinned to each fix's branch head
while it was under test. Both are now on `4484c6e`.

**Headline:** the validation build restores the private package from the
target branch, builds and tests the PR without a token, and empties the cache
afterwards. It runs only on the validation pool. A PR that points it at the
implement pool gets no agent. Three bugs only showed up on a real agent.
They were fixed as #719, #723 and #725.

## Setup

- The sandbox repo's `azure-pipelines-pr.yml` is the section 9 template with
  the two trusted steps from 9.6. It runs on `<validation-pool>` with the
  demand `AWF_TOOLCHAIN -equals dotnet`.
- `main` references `Awf.FeedProbe` 1.0.0 from the project-scoped feed used in
  the 2026-11-26 run. That run's PR needed a policy override because of #699.
- The validation agent is a second registration on the same host, in its own
  pool (9.7).

## Results — #699

- [x] **1. The restore runs against the target branch.** It restored the first
  parent of `refs/pull/<n>/merge`, the target branch's tip, and set
  `NUGET_FALLBACK_PACKAGES`.
- [x] **2. The build runs without a token.** "Build and test" read
  `Awf.FeedProbe` out of the fallback folder: 1 of 1 tests passed.
- [x] **3. The cache is cleared.** The `always()` step emptied
  `/var/cache/awf-nuget`.
- [x] **4. Green on final `main`.** Build 84 on `4484c6e` passed every step.
  The policy no longer needs an override.

## Results — #703

- [x] **5. The implement pool admits only the implement pipeline.** Open
  access is off, and the validation and probe pipelines were removed from its
  pipeline permissions.
- [x] **6. The negative check holds.** A throwaway PR set
  `pool: <pool>` (the implement pool). Its build stayed `notStarted`
  overnight. The timeline was on `Checkpoint.Authorization`, and the pool got
  no job request. The PR was abandoned, which cancelled the build.

## Bugs found and fixed

- **#719: the checkout trips the tamper guard.** The ADO checkout task runs
  `git sparse-checkout disable`. That sets `extensions.worktreeConfig=true`
  and writes `.git/config.worktree` with three `…=false` sparse keys.
  - The guard refused the checkout (build 78).
  - Fix: accept exactly those three keys and refuse anything else in
    `config.worktree`, including linked worktrees.
- **#723: an empty file as NuGet plugin path.** NuGet starts every file named
  in `NUGET_PLUGIN_PATHS`, so the empty `no-plugins` file broke the restore
  with "Problem starting the plugin" (build 79).
  - Fix: name a path that is never created. That disables the plugins.
- **#725: `NAME: ''` does not blank a pipeline variable.** ADO drops an `env:`
  entry whose value is empty, so an inherited variable still reaches the step.
  - With the test hooks set as pipeline variables, the restore step used them
    and exited 127 (build 81).
  - Fix: the scripts honour the hooks only behind a `--test-hooks` argument,
    which the pipeline never passes. With the same variables set, build 83 ran
    green.

## Findings

- **A green build-validation does not re-queue on an empty commit.** A probe
  needed the policy evaluation re-queued through the REST API
  (`PATCH _apis/policy/evaluations/{id}`) or the UI's "Queue" button.
- **Pool permissions need the UI.** Changing them is an admin step.
  Section 9.7 documents it.
- **No agent, so no early warning.** The negative build sits on
  `notStarted` and does not fail. An admin who clicks "Permit" on it admits
  the PR's pipeline to the implement pool. Section 9.7 says to abandon the
  PR, but it does not warn against "Permit".
