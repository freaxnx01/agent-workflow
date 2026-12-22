# Scope the review jobs' App tokens (#638) — design

**Status:** approved (quick/headless `/enrich`, 2026-12-19)
**Issue:** #638 — follow-up to #592 (F8) and #553 / PR #763

## Intent

#592 scoped the pipeline App token minted by `implement` and `implement_gate`.
Three later jobs in `.github/workflows/agent-implement.yml` still mint it with no
`permission-*` inputs, so their token carries **every** permission the
installation holds — Actions included when the App has it:

| Job | Mint | Runs an agent? |
|---|---|---|
| `ai_review_ai_merge` | `:1772` | yes — reviewer + self-fix loop |
| `ai_review_human_merge` | `:2384` | yes — reviewer + self-fix loop |
| `ai_review_ai_merge_gate` | `:2077` | no — promotes and arms auto-merge (issue comment, #553) |

An agent holding Actions: write could `gh run cancel` its own run — the same
self-cancel dodge #592 F8 closed for `implement`. Goal: each of these mints
requests only what its job's App-token call sites use, and the #592 guard in
`tests/run-agent-isolation-tests.sh` pins it.

## Goals

- Scope all three mints explicitly; none requests `actions` or `administration`.
- Make all three mints `continue-on-error` with a warning step, like the #592 mints:
  a scoped mint can 422 where an unscoped one never did.
- Extend the mint-scope guard (`WANT_MINTS`) to the three jobs, plus a structural
  rule that **every** `create-github-app-token` step in the file is listed, so a
  future job cannot add an unscoped mint silently.
- Update `docs/PIPELINE-APP-SETUP.md`'s per-job table and the Actions row.

## Non-goals

- The mints in `.github/workflows/agent-review.yml` (`:181`, `:550`) and
  `knowledge-bundle.yml` (`:91`) — the issue names only the agent-implement jobs.
  Parked as follow-ups.
- Changing which token any step uses (`github.token` vs App token).
- Changing the envelope's required-checks logic.

## Call-site evidence → scope

**Review jobs** use the App token in exactly one step: the self-fix loop
(`agent-implement.yml:2013`, `:2564`). That step runs `self-fix-loop.sh`, which
calls `self-fix-pr.sh` and re-runs `review-pr.sh`:

- `gh repo clone`, `git push origin HEAD:<ref>` (`self-fix-pr.sh:120,127,177`) → contents: write
- `forge_pr_diff`, `forge_pr_head_sha`, `forge_pr_comments_json` (`scripts/lib/forge.sh:424,448,488`) → pull-requests: read
- `forge_pr_comment` → `gh pr comment` (`forge.sh:467`) → issues *or* pull-requests: write
- A self-fix commit on a PR that edits `.github/workflows/` needs workflows: write — today the
  unscoped token carries it when the App holds it.

Scope: `contents: write`, `pull-requests: write`, `issues: write`,
`workflows: ${{ inputs.app-token-workflows-write && 'write' || '' }}` — identical to `implement`.
The issue body's "the merge envelope's reads" is stale: #535 moved the envelope into
`ai_review_ai_merge_gate`.

**`ai_review_ai_merge_gate`** uses the App token in four steps (`:2196`, `:2241`, `:2253`, `:2275`):

- `plan-coverage-step.sh:49` `gh issue view --json body` → issues: read; `:53` `pulls/<n>/files` → pull-requests: read
- `wait-required-checks.sh:79,82` rules / branch endpoints (readable without admin, `:72-74`); `:90` `statusCheckRollup` → checks: read, statuses: read
- `check-merge-envelope.sh` PR author/files/reviews, `gh pr checks --required`, `repos/<r>` settings → pull-requests, checks, statuses: read (#482: `github.token` cannot see checks)
- `gh pr ready` + `gh pr merge --auto --squash --match-head-commit` (`:2280-2281`) → pull-requests: write, contents: write

Scope: `contents: write`, `pull-requests: write`, `issues: read`, `checks: read`, `statuses: read`.
The issue comment's "pull-requests + contents write is enough" would fail gate 5 on every approve.

**Administration: read is not requested.** `check-merge-envelope.sh:151` reads
`branches/<b>/protection/required_status_checks`, which needs it, but the App table in
`PIPELINE-APP-SETUP.md` does not list Administration, so requesting it would 422 the mint
on standard installs. The read already degrades safely: an unreadable count is UNKNOWN,
and gate 5 then trusts `gh pr checks --required` (`check-merge-envelope.sh:186-193`).

**"On the one repo":** `create-github-app-token` without `owner`/`repositories` already
scopes the token to the current repository — nothing to add.

## Approaches

1. **Per-job explicit `permission-*` inputs, guard extended** (chosen). Matches #592 exactly;
   the guard already parses mints by job.
2. One shared composite action for the mint. Rejected: the scopes differ per job, and #592's
   guard reads each job's `with:` block directly — a composite would hide it.
3. Drop the App token from the review jobs entirely. Rejected: self-fix pushes would come
   from `github-actions[bot]` and stall at `action_required` (#430).

## Constraints

- Keep the pinned `create-github-app-token@fee1f7d…` SHA (`VERIFIED_APP_TOKEN_SHA`): the
  conditional empty `permission-workflows` relies on it.
- Guard mutators must each break exactly one assertion; the global seds
  (`mutate_workflows_always`, `mutate_fatal_mint`) must still be caught.
- `actionlint` and `shellcheck` must stay green.

## Left to the builder

- Wording of the warning steps (follow the `implement_gate` one).
- Exact mutator names.
