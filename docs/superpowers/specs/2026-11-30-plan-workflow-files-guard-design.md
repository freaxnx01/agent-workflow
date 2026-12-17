# Flag plans that create or edit workflow files before dispatch — Design

Issue: #664. Follows #646 (a plan created three workflow files; the implement run wrote
them, the push was rejected, the PR landed incomplete).

## Problem

The implement run's App token is minted without the `workflows` permission unless the
consumer sets `app-token-workflows-write: true` (by design, #469; see
`docs/PIPELINE-APP-SETUP.md`). A plan that writes a file under `.github/workflows/`
therefore fails at the push, after all the compute is spent. Nothing today tells the
operator before dispatch.

## Decision

Two touch points, one shared detector:

- **`/enrich` warns.** A new Step 5.5 scans the committed plan; when it writes workflow
  files, a `## Dispatch warning: workflow files` section goes into the issue body (right
  before `## Implementation Plan`) and the warning is repeated in Step 7's output.
  Enrichment still finishes. `--headless` does not escalate on it: no `needs-human`,
  no change to the six headless outcomes.
- **`/gh:implement` stops.** A new precondition scans the issue's `## Implementation Plan`
  section; when it writes workflow files and the repo's `agent.yml` stub does not already
  set `app-token-workflows-write: true`, the command prints a `STOP:` text naming both
  options and ends without posting the contract or applying `ai-implement`.

Both texts name the same two ways forward and link `docs/PIPELINE-APP-SETUP.md`:

1. A human commits the workflow files by hand (take them out of the plan, commit after
   the PR lands, as was done for #654 when the App token lacked `workflows` permission).
2. The consumer sets `app-token-workflows-write: true` so the App token may push workflow
   files (the App must also hold the Workflows permission).

The detector never changes the token's scope and the default stays as it is (#469).

## Detector

New `scripts/lib/plan-workflows.sh`, installed by `setup/link-commands.sh` like every
`scripts/lib/*.sh`:

- `plan_workflow_paths` (stdin text -> unique `.github/workflows/...` paths): reads
  file-list lines only (`- Create:`, `- Modify:`, `- Edit:`, `- Delete:`, `- Rename:`,
  also with bold markers), outside fenced code blocks. Prose mentions, `Test:` / `Read:`
  lines and example blocks are not writes. Fences follow CommonMark (same character,
  closing run at least as long as the opener), so a plan quoted inside a longer fence is
  not re-scanned.
- `plan_section` (stdin issue body -> its `## Implementation Plan` section).
- `agent_yml_sets_workflows_write` (stdin `agent.yml` -> exit 0 on an uncommented
  `app-token-workflows-write: true`).
- `workflow_warning_enrich` and `workflow_stop_implement`: the two texts.

## Assumptions

- **A1** [confirmed] How should a plan that creates or edits `.github/workflows/*` be
  handled? Answer: "Stoppen, mit beiden Optionen": `/gh:implement` STOPS before dispatch
  and names both options to the user (1. a human commits the workflow files by hand, as
  was done for #654 when the GitHub App token lacked `workflows` permission; 2. the
  consumer sets `app-token-workflows-write: true` so the App token may push workflow
  files). `/enrich` only WARNS (it flags the plan, it does not stop).
- **A2** [high] Detection is by file-list lines in the plan, not by grepping the path
  anywhere. Rejected: grep the whole body. `docs/PIPELINE-APP-SETUP.md:38-44` and the
  #646 history show the failure is a *write*; plans routinely mention workflow paths in
  prose (this issue's own text does) and that would stop every such dispatch.
- **A3** [high] The detector is a sourced library with Layer-1 tests, and the command
  text calls it. Rejected: inline bash in the command. The repo rule (stack overlay) is
  no inline bash over five lines without a fixture test; `scripts/lib/parse-enrich-args.sh`
  is the precedent for a lib used by `commands/enrich.md`.
- **A4** [med] When the repo's `agent.yml` stub already sets
  `app-token-workflows-write: true`, `/gh:implement` does not stop; it prints a note that
  the App must also hold the Workflows permission. Rejected: stop regardless. Option 2 is
  then already taken, so a stop would have no way forward except editing the issue.
  `.github/workflows/agent-implement.yml:513` shows the input is what mints the
  permission.
- **A5** [med] `/gh:implement` scans only the issue's `## Implementation Plan` section,
  `/enrich` scans the whole plan file. Rejected: scan the whole body at dispatch. The
  original description above the plan may quote workflow paths in list form without the
  plan writing them, and a false stop has no override. Precondition 5 of
  `commands/gh/implement.md` already guarantees the section exists.
- **A6** [med] The stub is read from the local checkout, else through the contents API.
  Rejected: only the local checkout, because `/gh:implement` accepts any `<owner/repo>`.
  If neither read works the stub counts as not opted in (the safe side: stop).
- **A7** [med] `--headless` does not escalate to `needs-human` on workflow files; the
  warning lands in the issue body and the run output only. Rejected: treat as a
  headless one-way door. The issue and answer A1 say `/enrich` only warns, and the
  six headless outcomes in `commands/enrich.md:56-115` are pinned by
  `tests/run-enrich-headless-doc-tests.sh`.
- **A8** [med] The Azure DevOps and Forgejo sections of `/enrich` and `/fj:implement`
  are left alone. Rejected: extend them. The App-token mechanic is GitHub-specific
  (`ai-implement` / `agent.yml`); neither forge dispatches the same way.

## Consequences

- A plan whose workflow files are listed with a verb other than Create / Modify / Edit /
  Delete / Rename (for example `- Add:`) is not detected. The warning is advisory;
  the missed case degrades to today's behaviour.
- Re-enriching an issue after the plan dropped its workflow files removes the
  `## Dispatch warning` section (Step 6 composes the body fresh each time); `/gh:implement`
  re-scans on every dispatch, so a stale warning cannot block it.
- This repo's own plans that list workflow files (for example any `agent-implement.yml`
  change) will now stop at `/gh:implement` until the stub opts in or the files become a
  manual step.
