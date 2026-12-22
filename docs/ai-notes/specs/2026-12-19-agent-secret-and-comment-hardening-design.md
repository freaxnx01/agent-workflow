# Keep agent credentials out of subprocesses and untrusted comments out of the prompt (#835)

Status: **escalated to a human (headless enrich, 2026-12-19).** This spec records
the decided parts and the open decisions. No implementation plan was written: the
run stopped at the open decisions below, before planning. B1 was resolved on
2026-12-22 while shipping part B (#468); C1 is still open.

## Problem

Two hardening gaps in the implement pipeline matter on public consumer repos:

1. **Agent subprocesses inherit credentials.** Every Claude step allows `Bash`, and
   no step sets `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`. Every shell command the agent
   runs can therefore see the credential that step was given.
   - Base action: `CLAUDE_CODE_OAUTH_TOKEN`, or its `_TEAM` / `_PERSONAL` variant,
     at `.github/workflows/agent-implement.yml:911`.
   - SDK path: `ANTHROPIC_API_KEY` at `agent-implement.yml:974`.
   - Review and self-fix: `CLAUDE_CODE_OAUTH_TOKEN`, plus `OPENROUTER_API_KEY` for
     self-fix, at `agent-implement.yml:1949`, `:2026`, `:2507` and `:2577`, and
     `agent-review.yml:369`.

   The opencode path has the same exposure (owner comment, 2026-12-17). The
   `Run OpenCode` step sets `OPENROUTER_API_KEY` at `agent-implement.yml:1014`, and
   `scripts/lib/agent-cmd-opencode-fix.sh:47` runs opencode with that key in its
   env. That key is set on 72 public consumers.

2. **Comments reach the prompt regardless of who wrote them.**
   `scripts/build-agent-prompt.sh:92-100` drops pipeline chatter by pattern but
   keeps every other comment. On a public repo that includes people with no access
   to the repo.

## Design

### A. Claude env scrub (decided)

- Set `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: 1` in the `env:` of every step that runs a
  Claude agent:
  - `Run Claude Code`
  - `Run Claude Agent SDK`
  - both `Run agent review` steps and both self-fix steps in `agent-implement.yml`
  - `Run agent review` in `agent-review.yml`
- `GH_TOKEN` must still reach `gh`, and git must still push. Verify this on the
  sandbox. If the scrub also removes `GH_TOKEN`, that is a finding: the design
  must pass the token explicitly (e.g. a git credential helper written before the
  run). It must not be solved by dropping the scrub.
- A structural test (`tests/run-*-tests.sh`, using the same yq/grep style as the
  existing workflow-structure tests) does two things:
  - It enumerates steps that put `CLAUDE_CODE_OAUTH_TOKEN` or `ANTHROPIC_API_KEY`
    in `env:` or `with:`.
  - It fails when any of them lacks the scrub.

  The test covers both `agent-implement.yml` and `agent-review.yml`.

### B. Comment author filter (decided; B1 resolved 2026-12-22 as option (c))

- The filter lives in `build-agent-prompt.sh`. It keys on **`authorAssociation`**
  (camelCase): that is the field `gh issue view --json comments` emits, which was
  probed on #835. `issue-intake.sh` uses the REST spelling `author_association`,
  but that is a different payload. A filter keyed on the wrong name would fail
  closed on every comment and undo #393.
- Keep a comment only when its association is OWNER, MEMBER or COLLABORATOR.
  Drop it when the association is missing, empty, or anything else. There is no
  trusted-logins allowlist — see the B1 decision below.
- The implementation contract needs no bot carve-out. On five recent dispatches
  (#821, #807, #797, #758, #746) it was posted by `freaxnx01` as OWNER.
- On Azure DevOps (`PROMPT_FORGE=azdo`) the filter does not apply. The comments
  `scripts/lib/forge.sh:144-152` builds are bare bodies with no association, and
  failing closed would drop every comment. Access to Azure DevOps work items is
  already limited to org members.
- The pattern-based chatter drop stays, applied **before** the author filter.
  Either order yields the same prompt — the two are independent selects — but
  only this one lets the dropped-comment counter below mean "a human comment was
  withheld" rather than "the pipeline posted its usual chatter".
- Fixture tests cover:
  - outside contributor (`CONTRIBUTOR`)
  - first-time contributor (`FIRST_TIME_CONTRIBUTOR`)
  - `NONE`
  - a missing association
  - the OWNER-posted implementation contract
  - untrusted chatter that `DROP_RE` removes anyway (not counted as withheld)
  - the azdo pass-through

  Pipeline chatter in the fixtures carries the `OWNER` association, because that
  is what the forge records: the pipeline comments with the same PAT a person
  would use (`scripts/autopilot.sh:440`). Marking it untrusted instead would let
  the author filter satisfy the `DROP_RE` assertions and leave those regex
  alternatives uncovered.
- `PROMPT_FORGE=azdo`, not forge detection, is what exempts a call from the
  filter. A test asserts every `build-agent-prompt.sh` call site in
  `implement-azdo.sh` passes it, so a new azdo call path cannot silently fail
  closed on comments that carry no association.

### C. opencode secret isolation (open: ⛔ C1)

opencode reads `OPENROUTER_API_KEY` from its own environment, and its shell tool
inherits that environment. The repo has no evidence of an opencode equivalent of
`CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`. The alternatives each move the key somewhere
the shell tool can still read:

- `OPENCODE_CONFIG_CONTENT` provider `apiKey`: still an env var.
- `opencode auth` / `auth.json`: a file readable from the shell.

The alternative that holds up is to run opencode's tool subprocesses as a
different user or in a sandbox, the way `scripts/lib/agent-boundary.sh` does for
azdo (#591). That is a new runtime boundary on the GitHub path.

## Open decisions (⛔)

- **✅ B1 — source of trusted logins outside the association check.** *Decided
  2026-12-22 (#468): option (c), no code.* The owner's second account comments as
  `CONTRIBUTOR` on the public factory repos. The options were:
  - (a) A repo/org variable, e.g. `vars.TRUSTED_COMMENT_LOGINS`, forwarded as a
    new optional `workflow_call` input. This is a new public interface on `v2`.
  - (b) A hard-coded default list in the pipeline. Rejected by the CI overlay
    ("no hardcoded org/repo names").
  - (c) No code: add the second account as a collaborator on every consumer.

  (c) wins because it needs no new public interface and no new trust mechanism:
  collaborator access is the same signal the filter already reads, so the
  allowlist and the association check cannot disagree. (a) stays available if a
  future account genuinely cannot be given collaborator access, but it should not
  be built speculatively.

  **Consequence, and the grant must happen before this ships:** on any repo where
  the second account is not a collaborator, its comments are dropped from the
  prompt — silently, apart from the `dropped-untrusted=` count in the step log.
- **⛔ C1 — how opencode authenticates without exposing the key to its shell
  tool.** This touches credential delivery on 72 public consumers, with no
  verified mechanism. Possible directions:
  - an upstream opencode scrub option, if one exists
  - a user/sandbox boundary like `agent-boundary.sh`
  - accept the residual risk for opencode and ship only A and B

## Acceptance criteria (merged from the body and the 2026-12-17 comment)

- [ ] Every Claude step sets `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: 1`. A structural
      workflow test covering `agent-implement.yml` and `agent-review.yml` fails if
      one does not.
- [ ] A sandbox run shows the token is absent from the agent's subprocess env, and
      the run still pushes and opens its PR.
- [ ] `build-agent-prompt.sh` drops comments from authors other than
      OWNER/MEMBER/COLLABORATOR. No login allowlist (B1 → (c)); instead the
      owner's second account is granted collaborator access on the consumers.
      Fixture tests cover:
  - outside contributor
  - first-time contributor
  - missing association
  - the implementation-contract comment
- [ ] opencode's shell/tool subprocesses do not see `OPENROUTER_API_KEY` (or any
      other secret). This is verified on a sandbox run, and the opencode run itself
      still authenticates (mechanism: C1).
- [ ] CHANGELOG entry; release + move `v2`.

## Consequences

- The existing fixtures in `tests/run-build-agent-prompt-tests.sh` carry no
  `authorAssociation`, so under fail-closed they would all be dropped. Updating
  them to carry an association is a contract change, not editing tests to go
  green.
- Consumers with collaborators who comment without collaborator access (e.g. the
  owner's second account, until the B1 → (c) grant is made) lose those comments
  from the prompt silently. The step log prints a count of the dropped comments —
  which is why that count must not also tally pipeline chatter.
- The SDK path's scrub behaviour (whether `ANTHROPIC_API_KEY` is removed from the
  Bash tool env) depends on the SDK version in
  `scripts/sdk-runner/package-lock.json`. It is a sandbox verification item, not a
  decision.
- The work for A edits `.github/workflows/*.yml`, so dispatch will hit the
  workflow-file warning (#646) unless they are applied as a manual post-merge step.
