# implement_gate can read checks on private repos, and says so when it cannot

<!-- enrich-basis: dacccbd5ac6a398299533989d895bdb8e5dc016cd3c121e5a7f6fa4840f683f6 -->

Issue: #1128. Related: #364, #482, #592, #638 (open PR #1129).

## Problem

`implement_gate` mints its App token without `actions: read`. The checks diagnostic
(`scripts/check-pr-checks-runnable.sh`) reads the PR's checks with that token. On a private
repository the read fails, because each check's workflow run needs `actions: read`. The script drops
the error (`2>/dev/null || printf '0'`), counts zero checks, and after 120 s reports "no checks".
The issue then gets `ai:checks-blocked` although CI is green.

The issue names `gh pr checks`. In this job the call is `gh pr view --json statusCheckRollup`. The
cause and the fix are the same.

Reproduced with the `gh` mock: a failing `pr view` and `APP_TOKEN_CONFIGURED=true` give
`checks-runnable=false`, `checks-blocked-reason=rollup-empty`, and no error text.

## Goal

The gate reads checks on private repositories. A failed read is reported as a failed read, with
gh's error in the log, never as "no checks".

Not goals: any other mint, `check-merge-envelope.sh`, `wait-required-checks.sh`, the caller stub's
`GITHUB_TOKEN` permissions.

## Design

### Token scope

The `implement_gate` mint adds `permission-actions: read`. Nothing else in the scope changes. The
two comments that say the token has no `actions`, and the mint-failure warning that lists the
permissions to check, are updated. The scope guard pins the new exact scope and must catch both
dropping it and raising it to `write`.

### Probe result

The **last** probe decides. A probe failed if `gh` exits non-zero or prints no whole number.

| Last probe | App token configured | `checks-runnable` | `checks-blocked-reason` |
|---|---|---|---|
| count > 0 | any | `true` | empty |
| count 0 | yes | `false` | `rollup-empty` |
| count 0 | no | `false` | `no-app-token` |
| failed | no | `false` | `no-app-token` |
| failed | yes | `unknown` | `read-failed` |

Without an App the PR is authored by `github-actions`, so its checks do stall: that reason stays
right even when the read fails. Whenever the last probe failed, the script also prints one
`::warning title=Could not read PR checks::` line with gh's error on a single line, at most 300
characters. The script still exits 0.

### Run report

`checks-runnable=unknown` adds a warning block saying the checks could not be read. It adds no
`ai:checks-blocked` label and does not change the outcome. Existing reports stay byte-identical.

## Approaches

1. **Third state `unknown` (chosen).** Honest, and the false label goes away.
2. **Only log the error, keep `false`.** Smaller, but a failed read would still label the issue
   "checks blocked", which is the reported symptom.
3. **Only add the permission.** Fixes today's case. The next missing permission is silent again.

## Assumptions

- **A1** [high] "`gh pr checks`" in the issue means the gate's `gh pr view --json statusCheckRollup`
  read (`scripts/check-pr-checks-runnable.sh:71-76`). The literal `gh pr checks` in
  `scripts/check-merge-envelope.sh:178` is left alone: it reads a failure as "not green", not as "no
  checks", and #638 covers that job's token.
  Rejected: changing the envelope too.
- **A2** [high] Adding `actions: read` is not a one-way door. The issue asks for exactly this, the
  job runs no agent, and read access cannot cancel a run. The dispatch warning's "must never change
  the App token's scope (#469)" guards the workflows write opt-in, which stays as it is.
- **A3** [med] A failed read becomes a new state `unknown`/`read-failed` without the label.
  Rejected: keeping the label with other wording. `post-run-report.sh:779` would then still mark an
  issue as blocked when nobody knows that it is.
- **A4** [high] Without an App, a failed read keeps `no-app-token`. The existing test
  "gh failing → treated as not runnable" pins this case and stays unchanged.
- **A5** [med] The last probe decides, not "any probe failed". A read that recovers gives a normal
  result, and a zero from before the checks started does not count as proof.
- **A6** [high] This lands after #638. PR #1129 edits the same guard, docs and ADR passages, and
  adds sentences this change makes false ("only `ai_review_ai_merge_gate` requests it").
  Rejected: landing first, which would leave the conflict to a PR that is already finished.

## Consequences

- An installation that never accepted Actions: read, but did accept Checks and Commit statuses, now
  fails this mint with a 422. The gate continues on `GITHUB_TOKEN`: verdict, report and retry
  stand, and the report says the checks could not be read.
- With a failed mint, the report no longer claims that an App-authored PR's checks cannot run.
- No test here proves GitHub's own permission behaviour. The evidence is the private sandbox run
  made for #638.
