# Add-to-project token fix and workflow hardening — Implementation Plan (#355)

**Goal:** New issues land in project 5 again, with a green run. The workflow is
SHA-pinned, has a `permissions:` block and a job timeout, and records the token's
expiry.

**Architecture:** One workflow file is edited. The credential itself is replaced
by a human (Task 1); an agent cannot mint a token.

**Global constraints:**

- Full-SHA pin with a version comment. No floating tags.
- No new workflow files and no new secrets: the secret name stays
  `ADD_TO_PROJECT_PAT`.
- `actionlint` must pass on the edited file.

**Spec:** `docs/superpowers/specs/2026-12-18-add-to-project-token-design.md`

---

### Task 1: Replace the secret (human)

**Files:** none (manual: operator mints the PAT and sets the secret)

- [ ] **Step 1:** Mint a token that can write the user-owned project 5. One
  option is a classic PAT with the `project` scope (the repo is public, so
  `repo` is not needed). The other is a fine-grained PAT, if it can be granted
  project write on a user-owned board. Note its expiry date, or "none".
- [ ] **Step 2:** `echo "$TOKEN" | gh secret set ADD_TO_PROJECT_PAT --repo freaxnx01/agent-workflow`
- [ ] **Step 3:** Put the credential type and expiry date into the issue, so Task 2 can record them.

### Task 2: Harden the workflow

**Files:** `.github/workflows/add-to-project.yml`

- Modify: `.github/workflows/add-to-project.yml`

- [ ] **Step 1: Replace the file content** with the following. Substitute
  `<TYPE>` and `<EXPIRY>` with the values from Task 1 Step 3. If the issue does
  not give them, write `unknown — set by the operator` and say so in the PR
  body.

```yaml
# Adds every opened/reopened/transferred issue to the user-owned project
# https://github.com/users/freaxnx01/projects/5.
#
# Token: secrets.ADD_TO_PROJECT_PAT — <TYPE>, project write on project 5.
# Expires: <EXPIRY>. A user-owned Projects v2 board cannot be written with
# GITHUB_TOKEN, so this must stay a user-scoped token. To renew:
#   echo "$TOKEN" | gh secret set ADD_TO_PROJECT_PAT --repo freaxnx01/agent-workflow
# then update the expiry date above (#355).
name: Add issues to project
on:
  issues:
    types: [opened, reopened, transferred]

permissions: {}

jobs:
  add-to-project:
    runs-on: ubuntu-latest
    timeout-minutes: 5
    steps:
      - uses: actions/add-to-project@f2c1f1fa649a891be84948ea89b5dfba1526ef05  # v2.0.1
        with:
          project-url: https://github.com/users/freaxnx01/projects/5
          github-token: ${{ secrets.ADD_TO_PROJECT_PAT }}
```

- [ ] **Step 2: Lint.** Run `actionlint .github/workflows/add-to-project.yml`. Expected: no output, exit 0.
- [ ] **Step 3: Commit.** `ci(project): pin add-to-project by SHA, add permissions and timeout`, with `Closes #355` in the body.

### Task 3: Verify end to end

**Files:** none (verification only)

- [ ] **Step 1:** After merge and after Task 1: `gh issue create --title "probe: add-to-project (#355)" --body "throwaway"`.
- [ ] **Step 2:** `gh run list --workflow add-to-project.yml -L 1`. Expected: `success`.
- [ ] **Step 3:** Confirm the probe issue is listed in project 5 (`gh project item-list 5 --owner freaxnx01 --format json | jq '.items[].content.number'`), then close it with `gh issue close <n> --reason "not planned"`.
