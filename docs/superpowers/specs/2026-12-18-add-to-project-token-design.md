# Add-to-project workflow: replace the dead PAT and harden the file (#355)

## Problem

`.github/workflows/add-to-project.yml` has failed on every issue opened since at
least 2026-07-12 with `Bad credentials`. The secret `ADD_TO_PROJECT_PAT` exists
(last set 2026-06-04) but the stored token is rejected, consistent with an
expired PAT. Last observed failures: 2026-12-17.

The same file also breaks three CI-overlay rules: a mutable action tag
(`actions/add-to-project@v1.0.2`), no `permissions:` block, and no
`timeout-minutes:` on the job. v1.0.2 also targets Node 20 and triggers a
deprecation warning.

## Decisions

### Token: a PAT stays, `GITHUB_TOKEN` cannot replace it

Project 5 (`https://github.com/users/freaxnx01/projects/5`) is a **user-owned**
Projects v2 board. `GITHUB_TOKEN` is scoped to the repository. Its
`repository-projects` permission covers classic repo projects only, which this
action does not support (its README, line 4). The action's README documents
`github-token` as "a personal access token with `repo` and `project` scopes" and
gives no `GITHUB_TOKEN` path. So the token stays a PAT (or another user-scoped
credential), and a human has to mint it.

Which credential to mint is the human's call. It is recorded as a blocked
decision in the issue:

- **Classic PAT** with `project` scope. The repo is public, so `repo` is not
  needed. This is known to work for user-owned projects. Its expiry is chosen at
  creation, and "no expiration" is allowed.
- **Fine-grained PAT.** The README's recipe names *Organization permissions →
  projects*. Whether a fine-grained token can write a *user-owned* project has to
  be checked when minting it.

### Action version: pin v2.0.1 by SHA

Pin `actions/add-to-project@f2c1f1fa649a891be84948ea89b5dfba1526ef05 # v2.0.1`
(latest release, 2026-11-06). Its inputs (`project-url`, `github-token`,
`labeled`, `label-operator`) are identical to v1.0.2 (`244f685…`), so the `with:`
block is unchanged. v2.0.1 runs on `node24`, which clears the Node 20 warning.

### Workflow shape

- Workflow-level `permissions: {}`. The job uses only the PAT and no
  `GITHUB_TOKEN` scope, and the action does not check out code.
  `contents: read` would also satisfy the overlay. Empty is the stricter form of
  "least privilege".
- `timeout-minutes: 5` on the job. It is a single API call.
- A header comment in the workflow recording the secret's name, the credential
  type, and its **expiry date**. The date is filled in by the human who mints
  the token, and doubles as the renewal how-to.

### Expiry visibility

The last AC item asks for the expiry to be "recorded somewhere it will be
noticed before it lapses". A comment in the workflow file records it but nobody
will read it in time. This spec records the date in the workflow header and
leaves the reminder mechanism to the human. The options are a no-expiry token, a
calendar entry, or a dated follow-up issue. It does **not** add a scheduled
token-check workflow: that is a second workflow file and scope growth beyond
this issue.

## Out of scope

- Back-filling the issues opened since July into project 5.
- A generic secret-expiry monitor.

## Verification

- `actionlint .github/workflows/add-to-project.yml` passes.
- After the secret is replaced and the PR merged: open a throwaway issue. The
  run is green and the issue appears in project 5. Then close the throwaway
  issue.
