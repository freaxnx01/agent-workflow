# Getting started: an "Other forges" section — design

Issue: #807. Size: a small change (one docs file).

## Intent

`docs/GETTING-STARTED.md` (#745) covers GitHub only and files the Azure DevOps
branches of the forge-agnostic commands, plus `docs/AZDO-*.md`, under
"Owner-specific — skip these". For Forgejo that is right: the `tea` branches are
wired to the owner's instance. For Azure DevOps it is misleading: the commands
have working Azure DevOps sections, a pipeline exists (`docs/AZDO-PIPELINE-SETUP.md`,
ADR-017 amendment of 2026-11-02), and `docs/AZDO-CUTOVER.md` moves a GitHub repo
over. A new operator on Azure DevOps should learn that it is supported, what it
needs, and how it differs — without a second full walkthrough.

## Goals

- A short `## Other forges` section between `## First hour` and
  `## Owner-specific — skip these`, with an `### Azure DevOps` and a
  `### Forgejo` subsection.
- Azure DevOps: when it applies (a remote on `dev.azure.com`,
  `ssh.dev.azure.com` or `*.visualstudio.com`), local prerequisites, how dispatch
  works, links to `AZDO-PIPELINE-SETUP.md` and `AZDO-CUTOVER.md`, and the
  differences from the GitHub first hour as a short list.
- Forgejo: one paragraph — the branches exist, they target the owner's instance,
  there is no Forgejo pipeline; `/enrich` there ends with local `/work`.
- Prerequisites table: one new row for `az`, "Optional — Azure DevOps only".
- Skip table: the first row names only Forgejo; the `docs/AZDO-*.md` row is
  removed.

## Non-goals

- No second Azure DevOps walkthrough (decided with the owner 2026-12-10).
- No link to `docs/GITHUB-VS-AZDO.md` (PR #808, still open) — decided with the
  owner 2026-12-10; can be added once #808 is on `main`.
- No change to any command, script or other doc.

## Anti-goals

- Any owner-specific hostname, org, project or host name in the public repo
  (Forgejo host, Azure DevOps org, agent host). Placeholders only.
- Claiming an `/gh:implement`-equivalent on Azure DevOps — there is none.

## Facts the text must state (verified in the repo)

- `scripts/lib/azdo.sh` calls `az devops invoke` / `az boards` / `az repos` and,
  for several writes, `curl` with `AZURE_DEVOPS_EXT_PAT`
  (`azdo.sh:144`, `:208`, `:475`). So the prerequisite is the `az` CLI with the
  `azure-devops` extension **and** `AZURE_DEVOPS_EXT_PAT` exported; an
  interactive `az devops login` alone is not enough.
- Host forms: `scripts/lib/detect-forge.sh:68` (`dev.azure.com`,
  `ssh.dev.azure.com`, `*.visualstudio.com`).
- Dispatch: tagging a work item `ai-implement` runs the Azure Pipeline on a
  self-hosted agent the operator runs (ADR-017 amendment 2026-11-02;
  `AZDO-PIPELINE-SETUP.md` §1–§8). No `/gh:implement`, `/gh:review` or
  `/agent-workflow-init` on this forge.
- `/new` creates a work item with no `needs-enrichment` tag
  (`commands/new.md`, Azure DevOps section).
- `/enrich` inlines the plan into a Markdown-format item (ADR-025) and writes
  criteria plus pointers into an HTML item (ADR-017).
- Milestones are iterations (ADR-012); tags are plain ASCII (ADR-016).

## Approaches

1. **Short section with a difference list (chosen).** Tells an Azure DevOps
   operator it is supported, what to install, and the traps (PAT not login,
   tag not command), then hands off to the runbooks.
2. Links only, no differences — rejected: hides exactly the traps a new
   operator hits.
3. A full second walkthrough — rejected by the owner as too much.

## Left to the builder

Wording, and whether the difference list is a bullet list or a two-column
table. Keep the section well under one screen.
