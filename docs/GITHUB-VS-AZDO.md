# GitHub vs. Azure DevOps — concepts and differences

The agent-workflow commands (`/issues`, `/new`, `/enrich`, `/milestone` and the
rest) behave the same on GitHub and Azure DevOps, but the concepts underneath
do not map one to one. Three differences shape everything else:

- **Work items belong to the project, not the repository.** A repository's
  work is scoped by **Area Path** (`<project>\<repo>`).
- **Milestones are iterations** — nested, dated nodes that every repository in
  the project can see.
- **Labels are tags, and a bug is a type.** On Azure DevOps `Bug` is a work item
  type, not a label.

## Concepts

| Topic | GitHub | Azure DevOps | Watch out for |
| --- | --- | --- | --- |
| Unit of work | Issue | Work item | The id is project-wide, not per repository |
| Ownership | An issue belongs to the repository | A work item belongs to the project; the repository is chosen via **Area Path** | A missing Area Path fails the query (`TF51011`) instead of returning nothing |
| Type | Label (`bug`, `enhancement`) | Work item **type** (Bug, User Story, Issue, Task, Epic …) | The available types depend on the process template — Basic has no `Bug` |
| State | open / closed | Template-specific states (Basic: To Do / Doing / Done; Agile: New / Active / Resolved / Closed) | Decide "open" by the state **category** (`Completed`, `Removed`), never by a fixed list |
| Milestone | Milestone (flat, with a due date) | **Iteration** (Iteration Path), nestable, with start and finish dates | Project-wide; must also be added to the team to be usable on boards |
| No milestone / backlog | No milestone, or a `backlog` milestone | The root iteration (= the project name) | The root always exists |
| Labels | Labels, emoji allowed (`🧊 parked`) | **Tags**, no emoji (`TF401407`) | Hence the plain `parked` and `roadmap` tags on Azure DevOps ([ADR-016](DECISIONS.md)) |
| Comment | Issue comment | Work item comment (Discussion) | — |
| Description | Issue body (Markdown) | `System.Description`, **Markdown or HTML** per work item | `/enrich` writes the full body only into Markdown items |
| Pull request | open / closed / merged | `active` / `completed` / `abandoned` | There is no `open`; "open" means `active` |
| Issue ↔ PR link | `Closes #N` in text, timeline events | A first-class **link** between PR and work item | More reliable than any text regex |
| Assignee | Assignees (several) | `Assigned To` (exactly one) | — |
| Queries | `gh issue list`, GraphQL | **WIQL** (SQL-like), then a `workitemsbatch` call for the fields | `az boards query` returns nothing; the commands use `az devops invoke` |
| CLI and auth | `gh` | `az` with the `azure-devops` extension | A PAT in `AZURE_DEVOPS_EXT_PAT` |

## Pipeline and automation

`ai-implement` triggers implementation on both forges — a label on GitHub, a
tag on Azure DevOps. Setup: [AZDO-PIPELINE-SETUP.md](AZDO-PIPELINE-SETUP.md);
moving an existing repository: [AZDO-CUTOVER.md](AZDO-CUTOVER.md).

| Topic | GitHub | Azure DevOps |
| --- | --- | --- |
| Trigger | Label `ai-implement`, applied by `/gh:implement` | Tag `ai-implement`, applied by hand; fallback `az pipelines run --parameters workItemId=N` |
| Route to the job | GitHub Actions workflow (`agent.yml`) | Service hook (work item updated) → Azure Pipeline → template from agent-workflow |
| Runs on | GitHub runner | Self-hosted agent, one container per job, pool supplied by the consumer |
| Guard against a stray trigger | Label permissions on the repository | Trust gate: tagger allowlist, later-editor check, tag removed before the run |
| Result | Draft PR | Draft PR linked to the work item |
| Retry, AI review, self-fix | Yes | Yes |
| PR validation | Required status checks | Branch policy "Build validation" |
| Auto-merge | Yes | Not yet ([#573](https://github.com/freaxnx01/agent-workflow/issues/573)) |
| Unattended enrichment | `/enrich --headless`, `/enrich-batch`, `/autopilot` | Not available — interactive `/enrich <id>` only |
| Dispatch statistics | `/ai-stats`, `/ai-funnel` | Not available |

## Pitfalls when using `az` by hand

The commands already handle these; they matter when you call `az` yourself.

- **Tags append instead of replace.** `az boards work-item update --fields
  System.Tags=…` appends, and an empty value is a no-op. Removing a tag needs a
  JSON-patch `replace` (`azdo_set_tags` in `scripts/lib/azdo.sh`).
- **Tag format.** Tags come back as `a; b; c` — semicolon **and** space. A
  missing `System.Tags` field means "no tags", not an error.
- **A tag needs a definition.** A write that names a tag can fail with
  `TagDefinitionNotFoundException` and apply nothing. `azdo_ensure_tag`
  (Tagging API) creates the definition; the library's tag writers do that and
  retry once on their own. `scripts/ensure-azdo-tags.sh` creates the workflow
  tags up front.
- **Iterations nest.** `--depth` defaults to 1 and hides child iterations; pass
  `--depth 3`.
- **Creating an iteration takes two steps:** create the node, then add it to
  the team.
- **Silent empty answers.** A wrong `--query` path yields nothing, without an
  error. Area and iteration listings are one object with `children[]`, not an
  array.
- **Concurrent edits.** The write helpers check the work item revision
  (`/rev`); on a conflict (exit 64) re-read and retry.
- **Scoping iterations.** Iterations are visible to every repository in the
  project; create a repository's iterations under a parent node named after it
  (`<repo>\<iteration>`).
