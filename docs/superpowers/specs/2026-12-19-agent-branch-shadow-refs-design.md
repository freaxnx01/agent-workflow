# Agent branch names must not shadow remote refs — Design

**Issue:** #628 · **Status:** approved (quick mode, headless) · **Size:** small change

## Problem

The implement agent under the Azure DevOps user boundary (#591, ADR-024) names
its own branch, and the driver treats that name as hostile input
(`scripts/lib/agent-boundary.sh:275-281`, `valid_branch_name`). The rule checks a
conservative charset and `git check-ref-format --branch`, but both accept
`origin/main`, `origin` and `refs/heads/x`.

`collect_agent_commits` then runs `git checkout -B "$branch" refs/awf/collected`
(`scripts/implement-azdo.sh:507`). With `branch=origin/main` this creates
`refs/heads/origin/main`. Git resolves a bare name in the order `refs/<n>`,
`refs/tags/<n>`, `refs/heads/<n>`, `refs/remotes/<n>`, so the local branch wins
over `refs/remotes/origin/main`. Verified with git 2.47.3: after the checkout,
`git rev-parse origin/main` returned the agent's commit and
`git rev-parse refs/remotes/origin/main` returned the real base.

Effects in the driver, which resolves the base as `"origin/$DEFAULT_BRANCH"`:

- `no_new_commits` (`implement-azdo.sh:596`) counts `origin/main..HEAD` = 0, so
  the PR is stopped. This part is harmless.
- `reset_workspace` (`implement-azdo.sh:789`) runs
  `git reset --hard origin/main`, which moves the driver's local `main` onto
  the agent's commits. The branch is deleted at `:792`, but by then `main` has
  already moved.
- `pipeline_file_guard "origin/$DEFAULT_BRANCH"` (`implement-azdo.sh:629`) would
  diff against the agent's own tip, so the guard sees no change. That is one
  step from a guard bypass.

## Goals / non-goals

- Goal: an agent-chosen branch name can never take precedence over a
  remote-tracking ref the driver depends on.
- Goal: the driver names its remote base without ambiguity, so a future gap in
  the name rule cannot redirect it either. This is defence in depth.
- Non-goal: changing the root-owned boundary entry points under
  `docker/azp-agent/boundary/`. They speak `AWF_BOUNDARY_PROTOCOL=2`, and a
  change there means rebuilding the image and risks a version mismatch between
  driver and image.
- Non-goal: the GitHub-path scripts (`review-pr.sh`, `forge.sh`), which do not
  run agent-chosen branch names through `checkout -B` in the driver's checkout.

## Approaches

1. **Name rule plus fully qualified base refs (chosen).** Tighten
   `valid_branch_name`, and replace the bare `origin/$DEFAULT_BRANCH` with
   `refs/remotes/origin/$DEFAULT_BRANCH` wherever the driver uses it as a
   revision. This is the issue's Direction, and it closes both the input and
   the consumer side.
2. **Name rule only.** Smaller, but every future relaxation of the rule
   reopens the hole, because the consumers stay ambiguous.
3. **Have the driver name the branch itself** (ignore the agent's choice).
   This is the most robust option, but it changes the agent contract and the
   PR branch naming that reports and `push_for_pr`'s collision logic rely on.
   It is out of proportion for a follow-up fix.

## Design

### Name rule (`valid_branch_name`)

After the existing checks, reject when any of these holds:

- the name starts with `origin/` or `refs/`, or equals `origin`;
- the name starts with `HEAD`. This follows the issue's wording literally, so
  `HEADER-x` is rejected too. Plain `HEAD` is already rejected by git;
- the first path segment names a remote configured in the driver's checkout
  (`bgit remote`), or the name is the short name of an existing
  remote-tracking ref (`bgit show-ref --verify --quiet refs/remotes/<name>`).

All git calls go through `bgit`, so the static guard in
`tests/run-azdo-isolation-tests.sh` (every git call in `agent-boundary.sh`
disables hooks) keeps passing. The two callers inherit the rule unchanged:

- `bundle_branch` (`agent-boundary.sh:177`)
- `collect_agent_commits` (`implement-azdo.sh:503`)

### Fully qualified base

In `scripts/implement-azdo.sh`, use `refs/remotes/origin/$DEFAULT_BRANCH` at:

- `:262` feed restore. `bgit worktree add --detach` accepts a full ref.
- `:492` collect base
- `:596` `no_new_commits`
- `:629` pipeline-file guard. It diffs `<base>...HEAD`, and a full ref works.
- `:650` PR title range
- `:789` `reset_workspace`

In `scripts/azdo-self-fix.sh:51`, set `SF_BASE_REF`.

**Exception, `:425` `boundary_seed`:** this call keeps the short
`origin/$DEFAULT_BRANCH`. The same string goes to the root-owned
`awf-agent-git seed`, whose `resolve_seed_ref`
(`docker/azp-agent/boundary/awf-agent-git:70-79`) resolves only `<ref>`,
`refs/awf/seed/{heads,remotes,}/<ref>`. A full `refs/remotes/...` would be
mirrored to `refs/awf/seed/remotes/origin/main` and would match none of those
candidates. The seed runs before any agent branch exists in the attempt, and
`reset_workspace` deletes the previous agent branch. With the tightened name
rule, a shadowing branch cannot exist at all. A one-line comment at the call
records why the short form stays.

### Tests (Layer 1)

- `tests/run-agent-boundary-lib-tests.sh`: add each new rejected name to
  `HOSTILE_NAMES`:
  - `origin/main`
  - `origin`
  - `refs/heads/x`
  - `HEAD`
  - `HEAD/x`
  - `HEADER-x`

  Add a case for a non-`origin` remote: a checkout with a configured remote
  `upstream` rejects `upstream/main`. Add another for an existing
  remote-tracking ref. The accept list (`ai/591-boundary`, `feature/x_1.2`,
  `main`) stays as is.
- `tests/run-implement-azdo-tests.sh`: add a new mock scenario
  `success-shadowbranch` in `tests/mocks/claude`, where the agent commits on a
  branch named `origin/main`. Assert:
  - the attempt fails with `- evidence: the agent named an unusable branch`
  - nothing is pushed or opened as a PR
  - the driver's `refs/remotes/origin/main` and local `main` are unchanged
- A static check (in `tests/run-implement-azdo-tests.sh`): no bare
  `"origin/$DEFAULT_BRANCH"` remains in `implement-azdo.sh` or
  `azdo-self-fix.sh`, apart from the one documented `boundary_seed` line.

## Left to the builder

- The exact wording of the new rejection branches and comments.
- Whether the remote-lookup check is a small helper inside `agent-boundary.sh`
  (it must stay `bgit`-only).
