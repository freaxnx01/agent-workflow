# Review agent: no GitHub token in the agent process, only trusted review markers (#845)

Follow-up from the #739 whole-branch review (PR #844). Headless quick-mode enrich,
2026-12-19.

## Intent

Two hardening gaps in the review path:

1. **The review agent inherits a GitHub token.** `review-pr.sh` is called with
   `GH_TOKEN` in its environment, and it runs `$AGENT_CMD` (`claude --print`) as a
   child. Every command the agent runs therefore sees that token while it reads
   untrusted PR content.
   - In `agent-review.yml:360` the token is the full-installation App token.
   - In `agent-implement.yml:1934` and `:2492` it is `github.token`.

   To exploit this, a consumer's default branch has to allow Bash in
   `.claude/settings.json`.
2. **Anyone can suppress a re-review.** Two checks accept any comment that
   carries `<!-- review-pr:<head> -->`:
   - `check-review-exists.sh`
   - `review-pr.sh`'s `post_or_skip`, through `forge_pr_comments_json`

   On a public repo, a comment from an outsider makes the run skip. It fails safe:
   no other script reads these markers (the grep of `scripts/` for `review-pr:` /
   `ai-review:` matches only `review-pr.sh` and `lib/review-marker.sh`), so the
   comment can stop a review but can never cause a merge.

## Goals

- The agent child process launched by `review-pr.sh` has neither `GH_TOKEN` nor
  `GITHUB_TOKEN` in its environment. `review-pr.sh` keeps the token for its own
  `gh` calls (reading the diff, posting the comment).
- A review marker counts only when the comment's author is a pipeline identity.

## Non-goals

- `CLAUDE_CODE_OAUTH_TOKEN` / `OPENROUTER_API_KEY` scrubbing. That is #835.
- Narrowing the App-token mint scope. That is #638.
- Filtering comments that reach the implement prompt. That is #835, part B.
- Azure DevOps comment authorship (see Approaches).

## Approaches

### Token

- **(chosen)** Strip the token from the agent child only: run
  `env -u GH_TOKEN -u GITHUB_TOKEN` in front of `"$AGENT_CMD"` inside
  `run_review_attempt`.
  - One line, and it covers all three workflow call sites.
  - No workflow-file edit is needed.
  - The review prompt (`scripts/lib/review-prompt.md`) never asks the agent to
    call `gh`. The diff is fetched by `review-pr.sh` beforehand.
- **(rejected)** Narrow the `agent-review.yml` mint with `permission-*` inputs.
  - #638 owns mint scoping, and its plan explicitly leaves `agent-review.yml`
    alone.
  - Wrong scopes 422 on some installations.
  - It is a workflow-file edit, which blocks unattended dispatch (#646).
  - Even narrowed, the token would still reach the agent.
- **(rejected)** Unset `GH_TOKEN` in `review-pr.sh`'s own process.
  `post_or_skip` needs it after the agent returns.

### Who counts as a pipeline identity

- **(chosen)** The trusted set is the union of:
  - `github-actions[bot]`
  - the PR's own author
  - `AUTHOR_ALLOWLIST`, when it is set in the environment

  Logins are compared after the existing `norm_login` normalisation: strip a
  leading `app/` and a trailing `[bot]`.
  - Both workflows run `find-pipeline-pr.sh` before either check. That script
    refuses any PR whose author is outside `pipeline-author-allowlist`, so by the
    time a check runs, the PR author is a pipeline identity.
  - `agent-implement.yml`'s review jobs post as `github-actions`.
  - The read shape was probed on PR #832:
    - PR author: `app/freaxnx01-pipeline`
    - review comment author: `github-actions`, with association `CONTRIBUTOR`

    `norm_login` maps both forms correctly.
  - No workflow edit and no new input are needed.
- **(rejected)** Wire `AUTHOR_ALLOWLIST` into the `exists` step and the three
  `Run agent review` steps.
  - It is correct, but it needs four workflow-file edits, which blocks unattended
    dispatch and collides with #835/#638.
  - It is also redundant with the PR-author rule.
  - The scripts still honour `AUTHOR_ALLOWLIST` when a caller sets it.
- **(rejected)** Key on `authorAssociation`. Bot review comments come back as
  `CONTRIBUTOR` (probed), which is exactly the class an outsider has.

### Azure DevOps

`forge_pr_comments_json`'s azdo branch stays unfiltered. Access to the work items
is already limited to org members, and the azdo thread bodies are not
author-tagged in this code path. This follows the #835 spec's reasoning.

## Design

- **`scripts/lib/review-marker.sh`** gets `trusted_comment_bodies`.
  - Input: stdin is the JSON from `gh pr view <n> --json author,comments`.
  - Output: the `body` of each comment whose normalised `author.login` is in the
    trusted set.
  - The trusted set is built in jq from `github-actions`, the normalised
    `.author.login`, and newline-separated `AUTHOR_ALLOWLIST` entries.
- **`scripts/lib/forge.sh` `forge_pr_comments_json`**, GitHub branch: changes to
  `gh pr view "$pr" --repo "$REPO" --json author,comments | trusted_comment_bodies`.
  - Source `review-marker.sh` from `forge.sh`. Alternatively, `review-pr.sh`
    sources it already and the function is resolved at call time; this is the
    builder's call.
  - Update the header to say "bodies of comments by pipeline identities".
- **`scripts/check-review-exists.sh` `read_comments`** uses the same pipeline.
  The `EXISTING_COMMENTS` seam is unchanged: it is a `workflow_call` stub input
  that carries bodies that are already trusted.
- **`scripts/review-pr.sh` `run_review_attempt`** becomes
  `timeout -k 30s "${budget}s" env -u GH_TOKEN -u GITHUB_TOKEN "$AGENT_CMD" ...`.
  `env` execs the agent, so the timeout and kill semantics are unchanged.
- **Tests** go in `tests/run-script-tests.sh`:
  - `tests/mocks/agent-review` gains an `AGENT_ENV_COPY` seam that dumps `env`.
  - The child-env assertion runs with `GH_TOKEN` and `GITHUB_TOKEN` set.
  - The comment-filter cases use the gh mock (`GH_MOCK_STDOUT_MAP`) returning
    author-tagged JSON:
    - an outsider's marker is ignored
    - a `github-actions` marker counts
    - a marker by the PR author (`app/x` vs `x`) counts
    - an `AUTHOR_ALLOWLIST` entry counts
    - a `review_failed` marker from a trusted author still does not count

## Acceptance criteria

- [ ] The agent child launched by `review-pr.sh` has no `GH_TOKEN` or
      `GITHUB_TOKEN`. A fixture test with both set asserts this through the mock's
      env dump.
- [ ] `review-pr.sh` still posts its comment with the token (gh mock log shows
      `pr comment`).
- [ ] `check-review-exists.sh` reports `exists=false` when the only
      `<!-- review-pr:<head> -->` comment is from an author outside the trusted
      set.
- [ ] `review-pr.sh` posts, and does not `skip-post`, in the same situation.
- [ ] Comments by `github-actions`, by the PR author, or by an `AUTHOR_ALLOWLIST`
      login still count, with logins normalised (`app/` prefix, `[bot]` suffix).
- [ ] The azdo review tests (`tests/run-azdo-review-tests.sh`) stay green.
- [ ] `shellcheck`, `actionlint`, `bash tests/run-all.sh` green.

## Consequences

- A GitHub App consumer still works with no configuration change: its review
  comments are posted by the App, which is also the PR author.
- A third-party bot that is in neither set no longer suppresses re-reviews.
- `norm_login` makes a human user named `x` indistinguishable from the bot
  `x[bot]`. This is the same precedent as merge gate 1
  (`check-merge-envelope.sh:107`).
- Any workflow in the consumer repo that posts as `github-actions` stays trusted.
  A consumer workflow that echoes outsider text into a comment could still forge a
  marker. This is still fail-safe.
- A self-hosted runner with a persisted `gh auth login` (`~/.config/gh`) would
  still give the agent credentials. GitHub-hosted runners have none, and the
  pipeline never runs `gh auth login`.
- On azdo, the agent child keeps whatever azdo credential is in the environment.
  That is out of scope here.
- File overlap for dispatch ordering: #835 edits the same `review-pr.sh` area and
  the review workflow steps.
