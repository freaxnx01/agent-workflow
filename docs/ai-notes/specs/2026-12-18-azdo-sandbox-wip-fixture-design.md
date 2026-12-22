# Restore the WIP-drop fixture in the Azure DevOps sandbox — design (#502)

Status: **blocked on a human** — written by `/enrich 502 --headless`; no plan yet.

## Intent

`/issues` and `/queue` on Azure DevOps drop work items linked to an **active**
pull request (`scripts/lib/azdo.sh:398-410`, `azdo_active_pr_work_items`). The
sandbox `agent-workflow-sandbox` used to prove that drop with work item **1**,
but every sandbox PR is now `abandoned`, so the helper returns empty on every
run. An empty result looks the same as a broken query, so the rig has lost the
only test case that can tell them apart.

## Goals

1. The sandbox again has exactly one work item linked to an **active** PR, so
   `azdo_active_pr_work_items` returns a non-empty set and `/issues` drops it.
2. Work item 1's title states what it now shows: a work item whose only links
   are abandoned PRs, which is the *not*-WIP case that `/issues` keeps.
3. `docs/ai-notes/2026-09-25-ado-forge-support-complete.md` ("The test rig — do
   not delete") lists the new fixture and item 1's new meaning.

## Non-goals / anti-goals

- Fixtures 2–4 (`parked`, `roadmap`, plain control) and 6 (write probe) are not
  touched. Changing their tags or links breaks what they prove.
- Nothing is written to the `work-org` org, which is production.
- No code change in `scripts/lib/azdo.sh` or the commands. The behaviour is
  correct and only the rig is missing.

## Constraints

- All three sandbox changes are live writes to an external Azure DevOps org:
  - a new work item
  - a branch push plus an active PR
  - a title edit on item 1
- They need the personal PAT, reached only through
  `direnv exec ~/repos/ado/personal …` on the operator's machine. The GitHub
  `ai-implement` pipeline does not have it and must not be given it.
- Work-item ids are org-scoped and not sequential (id 5 is missing, see the rig
  doc). Record the new id that is actually returned, never a guessed one.
- The PR must **stay** active. Anyone who completes or abandons it brings this
  gap back, so the rig doc has to say "do not complete or abandon".

## Approaches

1. **Operator runs the sandbox steps locally, and a docs PR records the result.
   (Recommended.)** A human or local session with the direnv credentials:
   - creates a work item titled e.g. *"Linked to an active PR — WIP fixture"*
   - pushes a throwaway branch (`fixture/active-pr`) with a trivial commit
   - opens a PR to the sandbox default branch, links it to the new item, and
     leaves it active
   - renames item 1 to e.g. *"Linked only to abandoned PRs — not-WIP fixture"*

   A docs-only PR then updates the rig doc with the real ids. This is the only
   approach that respects the rule that credentials stay off the pipeline.
2. **Pipeline does it.** The implement run would need an ADO PAT secret on
   `freaxnx01/agent-workflow`. That widens credential exposure for a one-off
   fixture, so it is rejected.
3. **Reuse item 1 with a new active PR** instead of adding an item. Fewer
   writes, but the issue explicitly asks to keep item 1 as the not-WIP case and
   to add a new item. Rejected.

## Blocked

The work is almost entirely an operational change to an external system using
local-only credentials. The `ai-implement` pipeline cannot do it, so a
dispatchable plan would be a plan that fails. A human must either:

- run approach 1's sandbox steps (a local `/work 502` session with direnv access
  is enough) and then let a docs-only change record the ids, or
- decide on another route.

## Left to the builder

- Exact titles, branch name and commit content of the throwaway PR.
- Verifying afterwards that `azdo_active_pr_work_items` returns exactly the new
  id, and that `/issues` lists item 1 but not the new item.
