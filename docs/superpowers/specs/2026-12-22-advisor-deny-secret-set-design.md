# Advisor deny-list: block `gh secret set` (#459)

**Status:** approved (operator decision on #459, 2026-12-22)

## Why

#459 §3 asked for a deny-list that keeps the advisor away from secrets: both
`gh secret set` and `gh secret delete`. #461 shipped both rules. #477 removed
the `set` rule on 2026-10-06 so the advisor could wire consumers. On 2026-12-22
the operator decided to deny `gh secret set` too.

**This reverses #477.** The open question on #459 said the repo recorded no
reason for the missing rule. It does: `docs/ADVISOR-PROMPT.md` and the comment in
`tests/run-advisor-tests.sh` both explain it. The newer, explicit decision wins.

## Goals

- `setup/advisor-settings.json` denies `Bash(gh secret set:*)`.
- The contract test requires that rule instead of forbidding it.
- The two live advisor docs say the same thing as the settings file.

## Non-goals

- Everything else in #459. §§1, 2 and 4 are on `main` (#461, #467).
- The Remote Control session (last acceptance criterion). It is an operator step.
- Blocking other ways to write a secret (`gh api .../actions/secrets/...`,
  `scripts/onboard-consumer.sh`).

## Approaches

1. **Restore the exact rule from #461 (chosen).** It is the string the operator
   named, and its spelling matches the `delete` rule.
2. One broad `Bash(gh secret:*)` rule. Rejected: it also blocks
   `gh secret list`, which the advisor uses to check consumer wiring.
3. Keep `set` allowed and rely on the prompt. Rejected by the operator.

## Design

| File | Change |
|---|---|
| `tests/run-advisor-tests.sh` | Require the rule; drop the "allows gh secret set" assertion; pin the docs |
| `setup/advisor-settings.json` | Add `"Bash(gh secret set:*)"` before the `delete` rule |
| `docs/ADVISOR-PROMPT.md` | Table row covers both; the "allowed" paragraph becomes the new decision |
| `commands/factory-advisor.md` | Guardrail text says the advisor neither sets nor deletes secrets |

When a consumer needs a secret, the advisor hands the operator the exact
`gh secret set` command, without the value.

## Consequences

- The advisor can no longer wire consumer secrets itself; the operator does.
- A deny rule cannot be narrowed to one repo, because a deny beats any allow.
- A running advisor session keeps its old rules. The change applies at the next
  launch with `--settings`.
