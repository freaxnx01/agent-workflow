# Getting Started: Other Forges Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a short `## Other forges` section to `docs/GETTING-STARTED.md` so an Azure DevOps operator learns it is supported, what it needs and how it differs, and move Azure DevOps out of the "Owner-specific — skip these" table.

**Architecture:** Docs-only, one file. A new section between `## First hour` and `## Owner-specific — skip these`, one new prerequisites row, two edits to the skip table. The runbooks (`docs/AZDO-PIPELINE-SETUP.md`, `docs/AZDO-CUTOVER.md`) are linked, not copied.

**Tech Stack:** Markdown; checked by `markdownlint-cli2` via pre-commit (`.markdownlint-cli2.yaml`).

**Spec:** `docs/superpowers/specs/2026-12-10-getting-started-other-forges-design.md`

## Global Constraints

- Docs-only: only `docs/GETTING-STARTED.md` changes. No edits under `commands/`, `scripts/`, `setup/`, `.github/`, or any other doc.
- Short section, not a second walkthrough: `## Other forges` stays under 45 lines in total.
- No owner-specific hostname, org, project or agent host. Placeholders (`<org>`) only. In particular the Forgejo host and the string `git-home` must not appear.
- No link to `docs/GITHUB-VS-AZDO.md` (PR #808 is not on `main`).
- Never claim an `/gh:implement` equivalent on Azure DevOps: dispatch is adding the `ai-implement` tag to the work item.
- Prerequisite wording: `az` CLI with the `azure-devops` extension **and** `AZURE_DEVOPS_EXT_PAT` exported; say that an interactive `az devops login` alone is not enough, because `scripts/lib/azdo.sh` sends some writes with `curl` using that variable (`azdo.sh:144`, `:208`, `:475`).
- Lint the file only after `git add` (pre-commit `--files` skips untracked files and passes falsely).

## Review Focus

1. A link to a file or anchor that does not exist on `main` — Task 1 Step 4 checks every relative link target in the changed file.
2. The skip table still listing Azure DevOps somewhere — Task 1 Step 4 asserts the table has no `Azure DevOps` and no `AZDO-` mention.
3. An owner-specific name leaking in — Task 1 Step 4 greps for `git-home`, `home.freaxnx01`, `srv`.
4. The ADO host forms drifting from `scripts/lib/detect-forge.sh` — Task 1 Step 2 copies them from line 68 of that file.
5. The new section growing into a walkthrough — Task 1 Step 4 counts its lines.

---

### Task 1: `## Other forges` section, prerequisites row, skip-table cleanup

**Files:** `docs/GETTING-STARTED.md`

**Interfaces:**

- Consumes: nothing from other tasks.
- Produces: heading `## Other forges` with subsections `### Azure DevOps` and `### Forgejo` (anchor `#other-forges`).

- [ ] **Step 1: Record the BEFORE state**

Run:

```bash
grep -n '^## \|Azure DevOps\|AZDO-' docs/GETTING-STARTED.md
```

Expected: no `## Other forges` heading; the skip table (under `## Owner-specific — skip these`) has a row naming "The **Forgejo** and **Azure DevOps** sections" and a row for `docs/AZDO-*.md`. Paste the output into the PR description.

- [ ] **Step 2: Add the `## Other forges` section**

Insert it directly before `## Owner-specific — skip these`. Content (wording is the builder's; these facts are fixed):

`### Azure DevOps`

- Applies when the repo's `origin` is on `dev.azure.com`, `ssh.dev.azure.com` or `*.visualstudio.com` (the host forms in `scripts/lib/detect-forge.sh:68`). The forge-agnostic commands (`/new`, `/enrich`, `/issues`, `/prs`, `/triage`, `/queue`, `/route`, `/roadmap`, `/parked`, `/milestone`, `/done`, `/work`) then run their Azure DevOps section.
- Prerequisites: the `az` CLI with the `azure-devops` extension (`az extension add --name azure-devops`), and a PAT exported as `AZURE_DEVOPS_EXT_PAT` with Work Items read & write and Code read. An interactive `az devops login` alone is not enough.
- Pipeline: runs as an Azure Pipeline on a self-hosted agent you operate; set it up with [`docs/AZDO-PIPELINE-SETUP.md`](AZDO-PIPELINE-SETUP.md). To move a repo that runs the GitHub pipeline today, follow [`docs/AZDO-CUTOVER.md`](AZDO-CUTOVER.md).
- Differences from the first hour above, as a short list:
  - No `/agent-workflow-init`, `/gh:implement` or `/gh:review`: onboarding is the setup runbook, dispatch is adding the tag `ai-implement` to the work item yourself.
  - `/new` creates a work item without a `needs-enrichment` tag; pick a work-item type the project's process template has.
  - `/enrich` inlines the plan into a Markdown-format work item; an older HTML-format item gets the acceptance criteria and pointers to the committed spec and plan instead ([ADR-017, ADR-025](DECISIONS.md)).
  - Milestones are iterations; tags are plain ASCII.

`### Forgejo`

One paragraph: the commands have Forgejo sections, but they are wired to the repo owner's own instance through `tea`, and there is no Forgejo pipeline — `/enrich` there ends with a local `/work`. Treat it as owner-specific (see the table below).

- [ ] **Step 3: Prerequisites row and skip table**

1. Prerequisites table (`## Prerequisites`): add a row directly after the `tea` row:
   `` | `az` + `azure-devops` extension | Optional — Azure DevOps only | The Azure DevOps sections of the commands call it; see [Other forges](#other-forges). | `az extension show --name azure-devops` | ``
2. Skip table: change the first row's item to "The **Forgejo** sections of `/new`, `/enrich`, …" (same command list) and its reason so it no longer mentions Azure DevOps; keep the "commands themselves are not owner-specific" sentence.
3. Skip table: delete the `docs/AZDO-*.md` row.

- [ ] **Step 4: Verify (AFTER)**

Run each; paste outputs into the PR description.

```bash
# section exists and sits between First hour and Owner-specific
grep -n '^## ' docs/GETTING-STARTED.md
# expected order: ... ## First hour, ## Other forges, ## Owner-specific — skip these

# section length (< 45)
awk '/^## Other forges/{p=1;next} /^## /{p=0} p' docs/GETTING-STARTED.md | wc -l

# skip table mentions neither Azure DevOps nor AZDO-
awk '/^## Owner-specific/{p=1} p' docs/GETTING-STARTED.md | grep -c 'Azure DevOps\|AZDO-'
# expected: 0

# no owner-specific names
grep -nE 'git-home|home\.freaxnx01|srv[a-z]' docs/GETTING-STARTED.md
# expected: no output

# every relative link target exists
grep -oE '\]\([^)#]+' docs/GETTING-STARTED.md | sed 's/](//' | grep -v '^http' | sort -u \
  | while read -r p; do [ -e "docs/$p" ] || echo "MISSING $p"; done
# expected: no output

# lint
git add docs/GETTING-STARTED.md && pre-commit run --files docs/GETTING-STARTED.md
# expected: all hooks Passed
```

- [ ] **Step 5: Commit and push**

```bash
git add docs/GETTING-STARTED.md
git commit -m "docs(getting-started): add an Other forges section for Azure DevOps and Forgejo"
git push
```
