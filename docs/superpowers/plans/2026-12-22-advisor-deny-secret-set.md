# Advisor deny-list: block `gh secret set` (#459) Implementation Plan

> **For agentic workers:** Implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The advisor's deny-list blocks `gh secret set`, and the test and docs agree with it.

**Architecture:** One rule in a Claude Code settings file, pinned by the existing Layer-1 contract test and described in two prompt documents. No runtime code.

**Tech Stack:** JSON, Markdown, Bash contract test with `jq`.

**Spec:** `docs/superpowers/specs/2026-12-22-advisor-deny-secret-set-design.md`

## Global Constraints

- Only the task below is open. Issue scope §§1, 2 and 4 are already on `main` (#461, #467). Do not create `commands/advisor.md`: the command is `/factory-advisor`, and a test forbids the old name.
- The Remote Control session in the acceptance criteria is an operator step. Do not attempt it or tick it.
- The rule string is exactly `Bash(gh secret set:*)`. Do not merge it with the `delete` rule: `gh secret list` must stay usable.
- Never run `gh secret set` or `gh secret delete`, not even to test the rule.
- Do not edit `CHANGELOG.md`; the release commit writes it. Leave older specs, plans and `docs/ai-notes/` alone, they are history.

## Review Focus

- A leftover sentence in either document that still says setting a secret is allowed.
- `gh secret delete` must stay denied.
- `gh secret list` must stay undenied.
- The settings file must stay valid JSON (comma placement).

---

### Task 1: Deny `gh secret set` for the advisor

**Files:** `tests/run-advisor-tests.sh`, `setup/advisor-settings.json`, `docs/ADVISOR-PROMPT.md`, `commands/factory-advisor.md`

- Modify: `setup/advisor-settings.json`
- Modify: `docs/ADVISOR-PROMPT.md`
- Modify: `commands/factory-advisor.md`
- Test: `tests/run-advisor-tests.sh`

- [ ] **Step 1: Change the contract test**

This is a requirement change, not a test bent to go green: the operator reversed #477 on 2026-12-22, so the assertion that `set` is allowed is now wrong.

In `tests/run-advisor-tests.sh`, replace the two comment lines starting `` # `gh secret set` is deliberately NOT here `` with:

```bash
# `gh secret set` is back since 2026-12-22 (operator decision on #459, reversing
# #477): the operator wires consumer secrets, not the advisor.
```

Add to `REQUIRED_DENY`, directly before the `delete` rule:

```bash
  'Bash(gh secret set:*)'
```

Replace the whole "allows gh secret set" check, including its two-line comment, with:

```bash
  # One broad `gh secret` rule would also block the read-only list.
  if jq -e '[.permissions.deny[] | select(test("gh secret( list|:|\\*| \\*)"))] | length == 0' "$SETTINGS" >/dev/null; then
    pass "leaves gh secret list usable"
  else
    fail "leaves gh secret list usable"
  fi
```

Add at the end of the `docs/ADVISOR-PROMPT.md` section:

```bash
# shellcheck disable=SC2016  # literal backticks, not a command substitution
assert_contains "documents the gh secret set deny" "$PROMPT" '| `gh secret set` / `gh secret delete` |'
assert_contains "the command says secrets are off limits" "$COMMAND" "sets or deletes secrets"
if grep -qE 'secret set` is \*\*allowed|Setting one is allowed' "$PROMPT" "$COMMAND"; then
  fail "no doc still allows gh secret set"
else
  pass "no doc still allows gh secret set"
fi
```

- [ ] **Step 2: Run it and see it fail**

Run: `tests/run-advisor-tests.sh`

Expected: four failures: `denies Bash(gh secret set:*)`, `documents the gh secret set deny`, `the command says secrets are off limits`, `no doc still allows gh secret set`. `leaves gh secret list usable` passes already.

- [ ] **Step 3: Add the rule**

In `setup/advisor-settings.json`, add directly before the `delete` rule:

```json
      "Bash(gh secret set:*)",
```

- [ ] **Step 4: Update `docs/ADVISOR-PROMPT.md`**

Replace the `gh secret delete` table row with:

```markdown
| `gh secret set` / `gh secret delete` | Overwriting or removing a secret can break every run that reads it; that is the operator's call. |
```

Replace the paragraph starting `` `gh secret set` is **allowed** `` with:

```markdown
`gh secret set` is **denied** (operator decision, 2026-12-22, reversing the one
of 2026-10-06): the operator wires consumer secrets, for instance the pipeline
App's `PIPELINE_APP_ID` / `PIPELINE_APP_PRIVATE_KEY`. When one is missing, hand
over the exact `gh secret set <NAME> --repo <owner/repo>` command without the
value, and do not reach for another way to write it. `gh secret list` still
works, so check afterwards that the name is there.
```

- [ ] **Step 5: Update the Guardrail section of `commands/factory-advisor.md`**

Replace its first paragraph with:

```markdown
The advisor never merges, approves, edits branch protection, or sets or deletes secrets.
A missing secret goes to the operator as the exact `gh secret set` command, without
the value. That is enforced only when the session was launched with
```

In the paragraph after the code block, change `` `gh secret delete`. Do not start `` to `` `gh secret set` / `delete`. Do not start ``.

- [ ] **Step 6: Run the tests and lint**

Run: `tests/run-advisor-tests.sh && shellcheck -x -e SC1091 tests/run-advisor-tests.sh && tests/run-all.sh`

Expected: 0 failures and no shellcheck output.

- [ ] **Step 7: Commit**

```bash
git add tests/run-advisor-tests.sh setup/advisor-settings.json docs/ADVISOR-PROMPT.md commands/factory-advisor.md
git commit -m "feat(advisor): deny gh secret set again (#459)"
```
