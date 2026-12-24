# Agent Push Separation ADR Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Record in `docs/DECISIONS.md` that the agent will commit only and a separate non-agent job will push.

**Architecture:** One new ADR appended to the end of the file. Documentation only; #554 implements the decision.

**Tech Stack:** Markdown, the repo's pre-commit lint gate.

**Spec:** `docs/superpowers/specs/2026-12-22-agent-push-separation-adr-design.md`

## Global Constraints

- Change `docs/DECISIONS.md` only. No workflow, script, prompt or test change.
- Append only. Entries in that file are immutable, so do not edit ADR-020.
- The ADR number is the next free one at implementation time; several queued plans also expect ADR-027. `ADR-0NN` and `<today>` below are placeholders, and neither may remain in the committed file.
- There is no failing test to write: this is a docs-only change. Do not add a test that greps the prose.

## Review Focus

- A reader takes the ADR for a shipped fix: the Status line must say it is not implemented and name #554.
- A reader assumes every mint is scoped: the Context must say the self-fix review jobs' mints are not.
- Two ADRs share a number after a parallel merge: re-check the number right before the push.

---

### Task 1: Add the ADR

**Files:** `docs/DECISIONS.md`

- [ ] **Step 1: Find the next free number**

Run: `git fetch origin main && git show origin/main:docs/DECISIONS.md | grep -E '^## ADR-[0-9]+' | tail -1`
Expected: the last ADR heading. Use its number plus one for `ADR-0NN`.

- [ ] **Step 2: Append this entry at the end of `docs/DECISIONS.md`**, after one blank line, with the number and today's date (`YYYY-MM-DD`) filled in:

```markdown
## ADR-0NN — The agent commits; a separate job pushes (<today>)

**Status:** accepted, **not yet implemented**. #554 tracks the implementation.
Until it ships, the agents still hold a write token.

**Context.** ADR-020 moved the pipeline's decisions into gate jobs and listed the
agents' own write tokens as residual risk. An agent reads issue text that others
can influence, so a prompt injection can use whatever token the agent can reach
(#469).

+ In `implement`, `actions/checkout` persists the token in `.git/config`, because
  the agent pushes with it (#430). That mint is scoped to contents, pull requests
  and issues, plus workflows by opt-in (#592 F8), which bounds the damage but does
  not remove the token.
+ In `ai_review_ai_merge` and `ai_review_human_merge` the mint passes no
  `permission-*` input, so the token carries every permission of the
  installation. `scripts/self-fix-pr.sh` writes it into the remote URL of the
  clone the fix agent works in.

**Decision.** No step that runs an agent gets a write token: not in its
environment, not in `.git/config`, not in a remote URL.

1. The agent's job is read-only and checks out with `persist-credentials: false`.
   The agent commits locally. It neither pushes nor opens the PR.
2. The job hands the commits over as a `git bundle`.
3. A separate push job, with no agent step and a fresh checkout, verifies the
   bundle, pushes it and opens the PR.
4. This covers the implement agent and the self-fix agents. The Azure DevOps path
   is deferred until the GitHub shape has settled.

**Rejected: keeping the scoped write token.** It can still write code, PRs and
issues in the repo, enable auto-merge on the agent's own PR, and be leaked while
it is valid.

**Rejected: a push step after the agent in the same job.** The agent can plant
git hooks, edit the scripts or write `$GITHUB_ENV`, and all of them reach later
steps of its job (ADR-020).

**Rejected: a second, narrower App for the agent.** `contents: write` cannot be
limited to one branch, and every consumer would have to install the App and add a
ruleset before the setup is safe.

**Rejected: rulesets only.** They cannot tell the agent from the gate job when
both act as the same App.

**Consequences.**

+ The agent's prompt contract changes from "push after every task" to "commit
  only", and the job graph gains a push job.
+ Work reaches the remote only after the agent's job has handed it over, so the
  salvage path (`scripts/verify-or-recover-pr.sh`) moves to the push job.
+ The push job can mint its token after the agent has ended. The same job
  therefore serves the token-lifetime problem (#974, continued in #1026).
+ Residual risk: the agent keeps a read-only token for issue and PR lookups. If it
  leaks, it gives read access to the repo for up to one hour.

**Source:** `docs/superpowers/specs/2026-12-22-agent-push-separation-adr-design.md`
and `docs/superpowers/specs/2026-12-19-agent-token-scoping-design.md` (#554)
```

- [ ] **Step 3: Check the edit**

Run: `git diff --numstat; grep -nE 'ADR-0NN|<today>' docs/DECISIONS.md; grep -oE '^## ADR-[0-9]+' docs/DECISIONS.md | sort | uniq -d`
Expected: one line, `docs/DECISIONS.md`, with 0 deletions; nothing from either `grep` command.

- [ ] **Step 4: Run the lint gate on the file**

Run: `pre-commit run --files docs/DECISIONS.md`
Expected: every hook is `Passed` or `Skipped`. If `pre-commit` is not installed on the runner, say so in the PR and rely on the lint workflow.

- [ ] **Step 5: Commit, then re-check the number**

```bash
git add docs/DECISIONS.md
git commit -m "docs(decisions): record that a separate job pushes, not the agent (#469)"
```

Repeat the command from Step 1. If the number has been taken since, renumber the entry and amend the commit. Then push and open the PR with `Closes #469`; the PR text says that #554 carries the implementation.
