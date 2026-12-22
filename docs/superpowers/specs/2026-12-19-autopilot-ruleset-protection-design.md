# Autopilot eligibility: read ruleset-required checks when classic protection is absent (#512)

## Intent

`repo_eligible` (`scripts/lib/autopilot-eligible.sh:158`) reads only the classic
endpoint `repos/<repo>/branches/<branch>/protection`. A repo that protects its
default branch with a **ruleset** and has no classic rule gets a 404 there. The
autopilot skips it as `no branch protection`, even though GitHub enforces its
required checks. The #381 condition ("the default branch requires at least one
status check") must recognise ruleset-required checks too.

## Reproduction

The cause is the single endpoint at `scripts/lib/autopilot-eligible.sh:158-167`:
a 404 there returns 1 at line 163 with no other source consulted. No repo under
the account uses rulesets today (`gh api repos/<r>/rulesets` returned an empty
list for every non-archived repo, 2026-12-19), and the #373 sandbox
(`agent-action-sandbox`) now has classic protection. A live reproduction would
mean creating a ruleset, which is a write to a repo, so the reproduction is the
code path plus the fixture test in the plan. The test fails against today's code.

## API facts (GitHub OpenAPI description, `repos/get-branch-rules`)

- `GET /repos/{owner}/{repo}/rules/branches/{branch}`: "Returns all active rules
  that apply to the specified branch … Rules in rulesets with "evaluate" or
  "disabled" enforcement statuses are not returned." The only documented
  response is `200`. With no rules the body is `[]`; that was observed live on
  `freaxnx01/agent-workflow` and `agent-action-sandbox`.
- Each item is `{type, ruleset_source_type, ruleset_source, ruleset_id, parameters}`.
  For `type == "required_status_checks"`, `parameters.required_status_checks` is
  an array of `{context, integration_id}`, and
  `parameters.strict_required_status_checks_policy` is a boolean.

## Goals

- Classic 404 → consult the rules endpoint. One or more `required_status_checks`
  contexts there → the condition holds.
- Keep the absent-vs-unreadable split that #381 established for every `gh` call
  in this function.
- Fixture tests cover four cases: classic-only, ruleset-only, both, and neither.
  A fifth covers a failed rules call.

## Non-goals

- Do not check that the named gate is one of the required contexts. That is
  still NOT checked, for the reasons given at `scripts/lib/autopilot-eligible.sh:36-40`.
- Do not union classic and ruleset contexts when classic protection is readable.
- Do not evaluate ruleset bypass actors, or classic `enforce_admins`.

## Approaches

1. **Fall back to rules only when the classic read 404s** (chosen). This is the
   direction the issue states. It is one extra `gh` call, made only on the path
   that refuses today. Classic-protected repos behave exactly as before.
2. Fall back on a 404 **or** on zero classic contexts. This also covers a repo
   with classic protection but no checks, plus a ruleset that requires checks.
   It was rejected because the issue scopes the fallback to the 404, and the
   repo that prompted the issue has no classic rule at all.
3. Always query both and count the union. It costs one call per repo on every
   run, and the count changes meaning on repos that use both. It was rejected
   as wider than the bug.

## Design

In `repo_eligible`, replace the classic 404 branch:

- Classic call fails, stderr is not a 404 → `eligibility check failed (protection)`.
  Unchanged.
- Classic call fails with a 404 → call `gh api "repos/$repo/rules/branches/$default_branch"`,
  capturing stderr in its own `mktemp` file and adding that file to the `RETURN` trap.
  - The rules call fails (any stderr) → `eligibility check failed (rulesets)`.
    The endpoint documents no 404 for an absent ruleset, so a 404 here is not
    an absence.
  - Count = `[.[]? | select(.type == "required_status_checks") | .parameters.required_status_checks[]?.context] | unique | length`.
    Empty, `null` or 0 → `no branch protection or ruleset requiring status checks on <branch> (or the token cannot read classic protection)`.
    The wording keeps the substring `no branch protection`.
  - Count ≥ 1 → eligible, with reason
    `eligible (gate <gate> ran on a pull request; <branch> requires <n> check(s) via ruleset)`.
- Classic call succeeds → the existing contexts logic is unchanged, including
  `<branch> has no required status checks` when the list is empty.
- Extract a helper `ruleset_required_check_count <repo> <branch>` that echoes
  the count or returns non-zero on a failed call. It keeps `repo_eligible` from
  growing another 20-line inline block.

Comments: update the header at `scripts/lib/autopilot-eligible.sh:13-17`, and
the block at `:148-153`, to say that protection may come from a classic rule or
from an active ruleset.

Docs: `docs/AUTOPILOT.md:54` and the reason table at `:282`. Both must mention
rulesets and the new `(rulesets)` failure reason. Do not edit `CHANGELOG.md`;
git-cliff generates it at release.

## Tests (`tests/run-autopilot-eligible-tests.sh`)

- `write_map` gains a 6th parameter: the rules fixture, default
  `$FIX/rules-none.json`. Its `rules/branches/main` line must sit **before**
  `repos/o/r`. The `repos/o/r` line is a catch-all substring and the mock
  returns the first match, so a rules line placed after it would never be reached.
- New fixtures in `tests/fixtures/autopilot/`:
  - `rules-none.json` (`[]`)
  - `rules-required.json`: one `required_status_checks` rule with context `ci`,
    in the documented shape.
  - `rules-other-only.json`: a `pull_request` rule only.
- Cases:
  - **classic-only:** covered by the existing "eligible" test. Additionally
    assert that the gh log has no `rules/branches` call.
  - **ruleset-only:** classic 404 plus `rules-required.json` → rc 0, and the
    reason mentions `ruleset`.
  - **both:** classic readable plus `rules-required.json` → rc 0, the reason
    does not say `via ruleset`, and there is no rules call.
  - **neither:** classic 404 plus `rules-none.json` → rc 1, and the reason
    contains `no branch protection`. Do the same with `rules-other-only.json`.
  - **rules outage:** classic 404 and an opaque failure on `rules/branches` →
    rc 1, `check failed (rulesets)`, and not `no branch protection`.

## Left to the builder

The helper's name and placement, and the exact comment wording.
