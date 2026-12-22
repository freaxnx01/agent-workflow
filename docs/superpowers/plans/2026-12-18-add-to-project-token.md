# Add-to-project token fix and workflow hardening — Implementation Plan (#355)

**Goal:** New issues land in project 5 again, with a green run. The workflow is
SHA-pinned, has a `permissions:` block and a job timeout, and records the token's
expiry. A reminder issue comes due 7 days before the token lapses.

**Architecture:** One workflow file is edited. The credential itself is replaced
by a human (Task 1); an agent cannot mint a token. The human also files the
reminder (Task 2), because its due date comes from the expiry chosen in Task 1.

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
- [ ] **Step 3:** Put the credential type and expiry date into the issue, so Task 3 can record them.

### Task 2: File the expiry reminder (human, same sitting as Task 1)

**Files:** none (manual: GitHub milestone and issue)

Skip this task if the token has no expiry, and say so in the issue.

- [ ] **Step 1: Create the milestone**, due 7 days before the expiry. Send the
  date at midday UTC: a midnight write has read back one day early
  (`commands/milestone.md`).

```bash
expiry=YYYY-MM-DD   # the date from Task 1
repo=freaxnx01/agent-workflow
due=$(date -u -d "$expiry - 7 days" +%F)
title="Renew ADD_TO_PROJECT_PAT (expires $expiry)"
gh api "repos/$repo/milestones" -f title="$title" -f due_on="${due}T12:00:00Z" --jq '.due_on[:10]'
```

  Expected: the value of `$due`.

- [ ] **Step 2: File the reminder issue** in that milestone, in the same shell.
  Do not label it `needs-enrichment`: the unattended enrich lane would pick it up.

```bash
gh issue create --repo "$repo" --title "$title" --milestone "$title" --label needs-human --body "ADD_TO_PROJECT_PAT expires on $expiry. After that, new issues stop reaching project 5 (#355).

- [ ] Mint a new token of the type named in the header of .github/workflows/add-to-project.yml
- [ ] gh secret set ADD_TO_PROJECT_PAT --repo $repo
- [ ] Update the expiry date in that header
- [ ] File the next reminder: a milestone due 7 days before the new expiry, with an issue like this one"
```

- [ ] **Step 3: Read back.** `gh issue view <reminder> --repo "$repo" --json milestone --jq '.milestone | [.title, .dueOn[:10]] | @tsv'`.
  Expected: the milestone title and `$due`.

### Task 3: Harden the workflow

**Files:** `.github/workflows/add-to-project.yml`

- Modify: `.github/workflows/add-to-project.yml`

- [ ] **Step 1: Replace the file content** with the following. Substitute
  `<TYPE>` and `<EXPIRY>` with the values from Task 1 Step 3. `<EXPIRY>` is a
  date or `none`. If the issue does not give both values, stop and report that
  Task 1 is not done; do not write a placeholder.

```yaml
# Adds every opened/reopened/transferred issue to the user-owned project
# https://github.com/users/freaxnx01/projects/5.
#
# Token: secrets.ADD_TO_PROJECT_PAT — <TYPE>, project write on project 5.
# Expires: <EXPIRY>. A user-owned Projects v2 board cannot be written with
# GITHUB_TOKEN, so this must stay a user-scoped token. To renew:
#   echo "$TOKEN" | gh secret set ADD_TO_PROJECT_PAT --repo freaxnx01/agent-workflow
# then update the expiry date above and file the next reminder issue, in a
# milestone due 7 days before the new expiry (#355).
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

### Task 4: Verify end to end

**Files:** none (verification only)

- [ ] **Step 1:** After merge and after Task 1: `gh issue create --title "probe: add-to-project (#355)" --body "throwaway"`.
- [ ] **Step 2:** `gh run list --workflow add-to-project.yml -L 1`. Expected: `success`.
- [ ] **Step 3:** Confirm the probe issue is listed in project 5 (`gh project item-list 5 --owner freaxnx01 --format json | jq '.items[].content.number'`), then close it with `gh issue close <n> --reason "not planned"`.
