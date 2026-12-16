# Azure DevOps draft PR: a real title and description (#821)

Status: approved 2026-12-16 (short design, small change)

## Intent

On Azure DevOps the driver (`scripts/implement-azdo.sh`, `open_draft_pr()`) opens
the `ai-implement` draft PR itself, with the fixed title `Implement #N` and the
fixed description `Implements work item #N.`. A reviewer has to open the pipeline
log to learn what changed and how it was tested. On GitHub the agent writes the PR
itself, with summary, changes and testing. The Azure DevOps PR should carry the
same information.

## Goals

- A Conventional Commits PR title where one is available.
- A PR description built from the agent's closing message, shaped as
  `## Summary` / `## Changes` / `## Testing`.
- The `--work-items` link stays: it is the only association between PR and work
  item on this forge.
- The description stays within Azure DevOps' 4000-character limit for PR
  descriptions.

## Non-goals

- Draft PRs skipping build validation. That is intended (`docs/AZDO-PIPELINE-SETUP.md` §9.5).
- Capping the result or bundle files while they are written. That is #629.
- Any change to the GitHub path.

## Anti-goals

- No new channel across the #591 agent user boundary. The agent hands back only
  the capped, rebuilt result JSON and a verified git bundle, and this change must
  keep it that way.
- No PR-body file committed into the PR branch: it would pollute the diff under review.

## Constraints

- The only agent-authored text the driver may use is `.result` of the imported
  `RESULT_FILE`. `import-result-output.sh` has already capped it at 64 KiB and
  rebuilt it field by field.
- Azure DevOps rejects a PR description over 4000 characters and a title over
  400 characters. Counts are in characters, not bytes.
- Agent text is untrusted. Strip control characters (keep newline and tab)
  before passing it to `az`.

## Approaches

1. **Body from `.result`, title from the work item or commits (chosen).** Uses
   only evidence that already crosses the boundary. The prompt asks the agent to
   shape its closing message as the PR description.
2. **Agent writes a PR-body file.** Rejected: under the #591 boundary the file
   would need a new handoff channel (more attack surface), or it would have to be
   committed into the PR branch (pollutes the diff).
3. **Title from the first commit subject only.** Rejected as the primary source:
   TDD plans often make the first commit `test: …`. It is kept as the second
   fallback, skipping `test` commits.

## Design

### Prompt (`scripts/build-agent-prompt.sh`)

Both `PROMPT_FORGE=azdo` branches (push and no-push) gain a paragraph: end the
run with a closing message under the headings `## Summary`, `## Changes` and
`## Testing`, because that message becomes the PR description. Keep it under
3500 characters. The GitHub branch is unchanged.

### New pure helper (`scripts/lib/azdo-pr-text.sh`)

Two functions, with no forge calls, testable from Layer-1 tests:

- `azdo_pr_title <issue-number> <work-item-title>`, with commit subjects on stdin
  (oldest first). It returns the first match of:
  1. the work-item title, if it is in Conventional Commits form
     (`^(feat|fix|perf|refactor|docs|test|chore|ci|build|style|revert)(\([^)]+\))?!?: .+`);
  2. the first commit subject in that form whose type is not `test`;
  3. `Implement #<n>: <work-item-title>`, or `Implement #<n>` when the title is empty.

  Control characters are stripped and whitespace is collapsed to single spaces.
  The result is cut to 400 characters (ending with `…` when cut).
- `azdo_pr_body <issue-number> <result-file>` builds the description:
  - `.result` text, control characters stripped;
  - a blank line;
  - `Implements work item #<n>.`

  When the text would push the total over 4000 characters, it is cut and
  `\n\n_[truncated; the full agent summary is in the pipeline log]_` is
  appended, so the whole description is 4000 characters or less. With an empty,
  missing or unparsable result, the body is exactly today's
  `Implements work item #<n>.`.

### Wiring (`scripts/implement-azdo.sh`, `open_draft_pr()`)

`open_draft_pr()` sources the helper. It reads the work-item title from
`ISSUE_JSON` and the subjects from `git log --reverse --format=%s
origin/$DEFAULT_BRANCH..HEAD`, which run in the driver's own checkout after the
bundle was verified. It passes the computed title and body to
`forge_pr_create_draft`. The `--work-items` argument and the draft flag are
unchanged. `print_agent_summary` (pipeline log) is unchanged.

## Calls made by Claude (approved with the design)

- 4000 characters is the description cap. It is the Azure DevOps limit and the
  binding one, well below the 64 KiB result cap.
- The truncation marker points to the pipeline log, where `print_agent_summary`
  already prints the start of the summary.
- The CC type list matches the repo's Conventional Commits types plus `build`,
  `style` and `revert`.

## Left to the builder

- Exact function-internal structure, as long as both helpers stay pure and
  testable without `az`.
