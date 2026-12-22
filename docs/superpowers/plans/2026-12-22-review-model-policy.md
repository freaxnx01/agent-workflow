# Review-model policy (#191) Implementation Plan

> **For agentic workers:** Implement this plan task by task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Write down that the AI pre-review always runs on one repo-wide strong model, why it does not scale with complexity, and what it costs. The decision is made (option A, operator, 2026-12-22); the issue text's claim that review reuses the implementation model is outdated. Do not reopen either.

**Architecture:** Documentation only. A new ADR holds the decision, the cheat sheet holds the cost, and `/route` points at the ADR.

**Tech Stack:** Markdown, checked by `pre-commit` (markdownlint, typos) and the Layer-1 suite.

**Spec:** `docs/superpowers/specs/2026-12-18-review-model-policy-design.md`

## Global Constraints

- Change exactly three files: the ADR log, the cheat sheet and the route command. No workflow, script, input or label changes.
- ADR entries are immutable: append the new one at the end of the file, never edit an earlier one.
- The ADR number is the next free one at implementation time; other queued plans also expect ADR-027. Below, `ADR-0NN` means that number. No literal `0NN` may remain in a committed file.
- Do not state a price for GPT-5.4 or any other review model. The repo has no source for one.

## Review Focus

- A reader of the cheat sheet must not find two contradicting statements about the self-fix model: Task 2 fixes the existing table row too.
- The ADR link in `/route` must work from any repo, so it is an absolute URL.

### Task 1: Record the decision as an ADR

**Files:** `docs/DECISIONS.md`

**Interfaces:**
- Produces: the ADR number `ADR-0NN`, which Task 2 cites.

- [ ] **Step 1: Find the next free number**

Run: `grep '^## ADR-' docs/DECISIONS.md | tail -1`
Expected: the last ADR heading (ADR-026 on 2026-12-22). Use the next number.

- [ ] **Step 2: Append this entry at the end of the file**, after one blank line, with `0NN` and `<today>` (`YYYY-MM-DD`) replaced:

```markdown
## ADR-0NN — The AI review runs on one repo-wide strong model (<today>)

**Status:** accepted
**Tracking:** [#191](https://github.com/freaxnx01/agent-workflow/issues/191)

**Context.** `/route` picks the implementation model by the shape of the work.
The AI review (ADR-002 gate 4, ADR-004) does not: it runs on the `review-model`
input, whatever implemented the issue. #191 asked whether the review model
should scale with complexity too, and whether a cheaper OpenRouter model could
do it.

**Decision.** The review model does **not** scale with complexity.

1. `review-model` is one repo-wide input, default `claude-opus-5`, independent
   of the implementation model.
2. The review agent is always Claude. The review steps set `AGENT: claude`.
3. The re-review in the self-fix loop uses `review-model` as well. The fix call
   does not: it uses the agent and model that implemented the issue.

The review is the check that stands between a diff and an unattended merge, so
it should be at least as careful as the author. Small changes are also the ones
a human is least likely to read closely, so a weaker reviewer there would lower
the bar where nothing else catches a mistake.

**Rejected.**

+ **A per-issue `review-model:*` label picked by `/route`.** It saves quota on
  small PRs, but weakens the merge gate and adds to the public `@v1` interface.
+ **Review through OpenRouter.** It turns a flat-rate cost into per-token spend
  and needs new wiring and new handling for replies that are not a valid
  verdict.

**Consequences.**

+ Every review draws on the Claude subscription quota. See "Review cost" in
  `docs/DEFAULT-MODEL-CHEATSHEET.md`.
+ A repo that wants a cheaper reviewer sets `review-model` to another Claude
  model for all its PRs.

**Source:** `docs/superpowers/specs/2026-12-18-review-model-policy-design.md`
```

- [ ] **Step 3: Verify**

Run: `git diff --numstat docs/DECISIONS.md; grep -c 'ADR-0NN\|<today>' docs/DECISIONS.md`
Expected: 0 deleted lines, and a count of `0`.

- [ ] **Step 4: Commit**

```bash
git add docs/DECISIONS.md
git commit -m "docs(review): record that the review model does not scale (#191)"
```

### Task 2: Document the cost and point `/route` at the ADR

**Files:** `docs/DEFAULT-MODEL-CHEATSHEET.md`, `commands/route.md`

**Interfaces:**
- Consumes: the ADR number from Task 1.

- [ ] **Step 1: Correct the cost-guard table row** in `docs/DEFAULT-MODEL-CHEATSHEET.md`. Replace

```markdown
| `review-model` (drives review and the self-fix loop) | substituted + warned |
```

with

```markdown
| `review-model` (drives the review and the self-fix re-review) | substituted + warned |
```

- [ ] **Step 2: Add this section** to the same file, directly before `## Set it — one repo`, with `0NN` replaced:

```markdown
## Review cost

The AI review does not use `default-model`. It runs on the `review-model` input
(default `claude-opus-5`), for every PR and whatever the issue's complexity. See
ADR-0NN in [`DECISIONS.md`](DECISIONS.md) for why.

- **Billed as quota, not per token.** Review authenticates with the Claude
  subscription token (`CLAUDE_CODE_OAUTH_TOKEN`, or its `_TEAM` / `_PERSONAL`
  variant), so a review has no dollar price.
- **Shared quota.** It draws on the same 5-hour limit as everything else on that
  subscription: Claude implement runs and enrichment (#456). OpenCode implement
  runs are paid through OpenRouter and do not compete with it.
- **Self-fix.** Each self-fix iteration adds one re-review on `review-model`. The
  fix itself runs on the agent and model that implemented the issue.
- **Claude only.** An OpenRouter model id in `review-model` does not work: the
  review steps always run the `claude` CLI.
```

- [ ] **Step 3: Add this paragraph** to `commands/route.md`, in the GitHub section's Step 4b, directly after the paragraph that ends with "in agent-workflow `docs/`)." and before the "OpenCode needs tool-use models" quote. Keep a blank line on both sides and replace `0NN`:

```markdown
This step picks the **implementation** model only. The AI review of the resulting PR
always runs on the repo-wide `review-model`, whatever the complexity (ADR-0NN in
[DECISIONS.md](https://github.com/freaxnx01/agent-workflow/blob/main/docs/DECISIONS.md)).
```

- [ ] **Step 4: Verify the text**

Run: `grep -n 'ADR-0NN' docs/DEFAULT-MODEL-CHEATSHEET.md commands/route.md; grep -c '^## Review cost' docs/DEFAULT-MODEL-CHEATSHEET.md; grep -c 'review-model' commands/route.md`
Expected: no `ADR-0NN` lines, then `1`, then `1`.

- [ ] **Step 5: Run the gates**

Run: `just lint && just test`
Expected: both pass. If `just` or `pre-commit` is not installed, run `bash tests/run-all.sh` and say in the PR that lint was left to CI.

- [ ] **Step 6: Commit and check the scope**

```bash
git add docs/DEFAULT-MODEL-CHEATSHEET.md commands/route.md
git commit -m "docs(review): document review cost and link the ADR from /route (#191)"
git diff --name-only origin/main...HEAD
```

Expected: exactly `commands/route.md`, `docs/DECISIONS.md` and `docs/DEFAULT-MODEL-CHEATSHEET.md`.
