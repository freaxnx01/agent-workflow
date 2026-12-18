# Agent prompt: drop issue comments from non-collaborators (#468)

## Problem

`scripts/build-agent-prompt.sh` copies every issue comment into the agent's
prompt (`:77`, `:95-102`). It puts them under "Issue comments — read these as
part of the task" and adds "Where one of them states how the work must be
carried out, it governs." (`:110-112`). The only filter is `DROP_RE` (`:93`),
which removes the pipeline's own status chatter. There is **no author check**.

`agent-workflow` is public, so anyone can comment on an `ai-implement` issue.
Such a comment then reaches a prompt that runs with a write-capable App token,
and the "it governs" sentence ranks it above the plan.

## Goal

On GitHub, a comment reaches the prompt only when its author is a repo
`OWNER`, `MEMBER` or `COLLABORATOR`. The implementation contract still arrives:
the operator posts it, so it carries `OWNER`. Probed live on #366 and #821,
where `## TDD Required` and `## Implementation contract — docs-only change`
are both `OWNER`.

## Design

One extra `select` in the existing jq pipeline, applied **before** `DROP_RE`:

```jq
(.comments // [])
| map(select(.authorAssociation as $a | $trusted | index($a)))   # github only
| map(.body // "") ...
```

- **Allowlist, not denylist.** The trusted set is `["OWNER","MEMBER","COLLABORATOR"]`.
  `CONTRIBUTOR`, `FIRST_TIME_CONTRIBUTOR`, `FIRST_TIMER`, `MANNEQUIN` and `NONE`
  are all dropped. `CONTRIBUTOR` only means "has a merged commit", which an
  outsider can earn with one typo fix.
- **Fail closed on GitHub.** A comment with no `authorAssociation` field gets a
  `null` `$a`, which does not match, so it is dropped. A gh schema change then
  costs comments, not security.
- **Forge-scoped.** The filter runs only when `PROMPT_FORGE` is `github`, which
  is the default. Azure DevOps comments are normalised to `{body}` with no
  association (`scripts/lib/forge.sh:128-150`). Both azdo callers pass
  `PROMPT_FORGE=azdo` (`scripts/implement-azdo.sh:413`, `:431`). Filtering
  there would drop every comment, the contract included, and bring #393 back
  on that forge.
- **Observable.** The script's stdout summary line gains
  `dropped-untrusted=<n>`, so a run log shows when a comment was withheld.
- **Wording unchanged.** "It governs" stays. Every remaining comment now comes
  from someone who could equally edit the issue body.
- The header comment (`:22-26`) currently says "everything a human wrote is
  kept". It is corrected.

## Acceptance Criteria

- A comment by a non-collaborator never reaches the agent prompt on GitHub.
- The implementation contract comment (author `OWNER`) still does.
- A comment with no `authorAssociation` is dropped on GitHub, and kept under
  `PROMPT_FORGE=azdo`.
- The Layer-1 fixture test (`tests/run-build-agent-prompt-tests.sh`) covers all
  of the above. The full suite (`tests/run-all.sh`) stays green.

## Out of scope

- Issue bodies opened by outsiders. Applying `ai-implement` already requires
  triage rights.
- Changes to `.github/workflows/`.
- Hand edits to `CHANGELOG.md`, which git-cliff generates (`cliff.toml`).
