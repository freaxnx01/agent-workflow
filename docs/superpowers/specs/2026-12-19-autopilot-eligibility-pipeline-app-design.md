# Autopilot eligibility requires the pipeline App — design (#508)

## Intent

`repo_eligible` (`scripts/lib/autopilot-eligible.sh`) admits a repo to the
unattended lane when the gate workflow ran, the default branch is protected, and
it requires checks. It does not check whether the required checks can **run** on
the pipeline's own PR. If the consumer's `agent.yml` does not forward the
pipeline App secrets, the agent opens the PR as `github-actions[bot]`. GitHub
then holds that PR's `pull_request` runs at `action_required`, so the AI-merge
envelope always stops at gate 5. The lane spends an enrich, an implement and a
review, then waits for a human. That breaks the lane's promise of unattended
runs (seen live: #373 run 1, sandbox PR #18,
`envelope=fail (required status checks not all green)`).

Reproduced on 2026-12-19 with the `gh` mock. The `agent.yml` forwarded only
`CLAUDE_CODE_OAUTH_TOKEN`, set `ai-review-ai-merge: true` and had no allowlist,
and the gate, run and protection fixtures were all good:

```text
eligible (gate ci.yml ran on a pull request; main requires 1 check(s))
rc=0
```

## Goals

- Refuse a repo whose `agent.yml` does not forward `PIPELINE_APP_ID` **and**
  `PIPELINE_APP_PRIVATE_KEY`.
- Refuse a repo whose `agent.yml` has no `pipeline-author-allowlist` naming a
  login other than the default `github-actions[bot]`. Without that entry the
  review job cannot find the App-authored PR (#478).
- Both refusals start with the reason the issue asks for,
  `no pipeline App — checks cannot run unattended`, followed by a parenthesised
  cause. The driver wraps the reason, so the log shows
  `skipped (no pipeline App — checks cannot run unattended (...))`.

## Non-goals

- Checking that the secrets are actually **set** on the repo.
  `repos/<r>/actions/secrets` needs admin scope and 403s on lesser tokens
  (`tests/run-integration-status-tests.sh:437`). The issue's direction is a
  check on `agent.yml`.
- Checking that the allowlisted login matches the App the secrets belong to.
  The App's name is not knowable from the repo.
- Changing `scripts/onboard-consumer.sh`'s stub (see Consequences).
- Enrich-only repos. `check_repo_eligible` skips `repo_eligible` for them
  (`scripts/autopilot.sh:282-289`), and that stays.

## Approaches

1. **Static check on `agent.yml` text (chosen).** The YAML has already been
   fetched for the `ai-review-ai-merge` check, so this adds no API call. It
   follows the cheapest-first order the function already uses.
2. **Read the repo's secret names via the API.** This proves the secret is set,
   but needs admin scope. It would turn a token-scope limit into an outage-shaped
   refusal on every repo.
3. **Look at the author of the last pipeline PR.** This is evidence-based, but a
   repo that has never shipped a PR has no evidence. It also costs a search call
   and breaks when the history is old.

## Design

`repo_eligible` gains a third `agent.yml` condition. It runs immediately after
the `ai-review-ai-merge` check and before `default_branch` is read. It works on
the `$yaml` already in hand, using two helpers in the same lib:

- `agent_yml_forwards_app_secrets <yaml>`: true when a non-comment line is
  `secrets: inherit`. This is the same rule as `integration-status.sh`'s
  `detect_forwarded_secrets`, `scripts/lib/integration-status.sh:310-320`.
  It is also true when both `PIPELINE_APP_ID:` and `PIPELINE_APP_PRIVATE_KEY:`
  appear as non-comment keys whose value is a `${{ secrets.<NAME> }}`
  expression. The repo-side secret name may differ.
- `agent_yml_allowlists_app_bot <yaml>`: reads the value of
  `pipeline-author-allowlist:`. The value can be inline, quoted or not, or a
  `|` / `>` block scalar made of the following more-indented lines. That block
  form is documented at `docs/CONSUMER-SETUP.md:442`. The helper splits the
  value on whitespace, drops `#` comments and surrounding quotes, and returns
  true when any entry is neither `github-actions[bot]` nor `app/github-actions`.

Reasons, checked in this order:

- `no pipeline App — checks cannot run unattended (agent.yml does not forward PIPELINE_APP_ID and PIPELINE_APP_PRIVATE_KEY)`
- `no pipeline App — checks cannot run unattended (agent.yml has no pipeline-author-allowlist naming the App bot)`

Update the header comment ("Two conditions") and the `skipped (<reason>)` row
in `docs/AUTOPILOT.md` to list the new gate.

## Testing

These are Layer-1 tests in `tests/run-autopilot-eligible-tests.sh` with new
fixtures under `tests/fixtures/autopilot/`:

- explicit secrets plus an inline allowlist → eligible
- `secrets: inherit` plus a block-scalar allowlist → eligible
- no App secrets forwarded → refused, with the secrets reason
- only one of the two secrets forwarded → refused, with the secrets reason
- the secrets present but commented out → refused, with the secrets reason
- no allowlist → refused, with the allowlist reason
- an allowlist holding only `github-actions[bot]` → refused, with the
  allowlist reason

`agent-yml-good.yml` is shared with the driver and integration-status suites.
It gains `pipeline-author-allowlist: freaxnx01-pipeline[bot]`, so those suites
keep their eligible baseline. All three suites run in verification.

## Left to the builder

The exact regexes and the awk for the block scalar, as long as the cases above
pass and `shellcheck -x` is clean.
