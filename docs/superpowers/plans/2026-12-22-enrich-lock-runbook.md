# Enrich lock verification runbook — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Write a runbook with which the operator can run all 12 enrichment-lock scenarios from #245 against scratch issues.

**Architecture:** One Markdown file. A setup section defines shell helpers that seed lock states with `gh`; each scenario then uses those helpers and states the expected labels, comments and state file. The pipeline writes the file, the operator runs it.

**Tech Stack:** Markdown, bash snippets, `gh`; `tea` in one optional section.

**Spec:** `docs/superpowers/specs/2026-12-18-enrich-lock-manual-verify-design.md`

## Global Constraints

- Docs-only: no test is added or changed, and no file under `commands/`, `scripts/` or `tests/` is modified.
- Do not run any scenario: do not create scratch issues or a sandbox repo, and do not invoke `/enrich` or `/enrich-phased`.
- This repo is public: use placeholders, never real private repo, host or organization names. The two exceptions already public here are `freaxnx01/agent-workflow` and `agent-action-sandbox`.
- Fenced `bash` blocks must pass `bash -n`: use variables such as `"$N"`, not `<N>`.
- Staleness threshold: 24 hours. Lock marker: `🔒 Enrichment lock acquired at <timestamp>`, takeover `🔒 Enrichment lock re-acquired at <timestamp> (previous lock stale, <Xh> old)`, stand-down `🔓 Enrichment lock released at <timestamp> (lost race to the lock acquired at <winner timestamp>)`.

## Review Focus

- The sandbox variable is unset or points at a real repo: the helpers must abort, not write to the current repo.
- The merge closed #245: the runbook must have the operator reopen it first.
- The installed commands are older than the repo: the results would describe the wrong version, so the preflight must compare them.
- An interrupted scenario leaves a label or state file behind: every scenario needs a cleanup step.
- The command stops at the readiness check: the scratch issue text must be incomplete on purpose.

---

### Task 1: Write the runbook

**Files:** `docs/ai-notes/enrich-lock-verification-runbook.md`

**Interfaces:**

- Consumes: `commands/enrich.md` (GitHub Steps 1.5, 2.5, 3, 6) and `commands/enrich-phased.md` (GitHub Phase `spec` steps 1-5, Phase `plan`, Phase `issue`). Read them first. If a command contradicts an expected result below, the command wins and the runbook notes the difference.
- Produces: the runbook, with scenario IDs `E1`-`E5` and `P1`-`P7` as `### E1 — …` style headings.

- [ ] **Step 1: Write the "Before you start" section**

Cover, in this order:

1. Merging the runbook PR closes #245, but its scenarios are still open: `gh issue reopen 245 --repo freaxnx01/agent-workflow`.
2. Preflight: from an up-to-date agent-workflow checkout, `diff commands/enrich.md ~/.claude/commands/enrich.md`, the same for `enrich-phased.md`, and note `git rev-parse --short HEAD` for the results. If they differ, run `/update-commands`.
3. The sandbox is a private throwaway repo with no agent-workflow stub and not listed in `autopilot.conf`. Do not use `agent-action-sandbox`: it has the pipeline wired up.
4. Run every command interactively, without `--quick` or `--headless`: both skip prompts that these scenarios test.
5. Never apply `ai-implement` in the sandbox.

- [ ] **Step 2: Write the "Setup" section with these exact helpers**

```bash
export SANDBOX="your-account/enrich-lock-sandbox"   # private throwaway repo

gh repo create "$SANDBOX" --private --add-readme
gh label create needs-enrichment --repo "$SANDBOX" --color FBCA04
gh label create enrichment-ongoing --repo "$SANDBOX" --color FBCA04
gh repo clone "$SANDBOX" ~/enrich-lock-a   # session A
gh repo clone "$SANDBOX" ~/enrich-lock-b   # session B, for concurrent scenarios
```

```bash
# Paste into the shell you seed from (not into Claude Code).
stamp() { date -u -d "${1:-now}" +%Y-%m-%dT%H:%M:%SZ; }

# Prints the new issue number. The text is incomplete on purpose.
new_issue() {
  local url
  url=$(gh issue create --repo "${SANDBOX:?set SANDBOX first}" --title "$1" \
    --label needs-enrichment \
    --body "Add a CONTRIBUTING.md. Open: which sections, and how long?") || return 1
  printf '%s\n' "${url##*/}"
}

# post_lock <issue> [age]   e.g. post_lock "$N" "25 hours ago"
post_lock() {
  gh issue comment "$1" --repo "${SANDBOX:?set SANDBOX first}" \
    --body "🔒 Enrichment lock acquired at $(stamp "${2:-now}")"
}

# seed_lock <issue> [age]   comment first, then the label, as the commands do
seed_lock() {
  post_lock "$1" "${2:-now}" &&
    gh issue edit "$1" --repo "$SANDBOX" --add-label enrichment-ongoing
}

unlock() {
  gh issue edit "$1" --repo "${SANDBOX:?set SANDBOX first}" --remove-label enrichment-ongoing
}

# Labels, then every lock comment
show() {
  gh issue view "$1" --repo "${SANDBOX:?set SANDBOX first}" --json labels,comments \
    --jq '([.labels[].name] | join(", ")), (.comments[].body | select(test("Enrichment lock")))'
}
```

State under the block that `date -d` is GNU date, and that the scenarios use a fresh issue each unless they say otherwise, so "the most recent lock comment" is unambiguous.

- [ ] **Step 3: Write the scenarios**

Each scenario gets a heading and four labelled parts: **Seed**, **Do**, **Expect**, **Clean up**. Session A runs in `~/enrich-lock-a`, session B in `~/enrich-lock-b`. "State file" is `.claude/enrich-phased.state` in the clone that ran the command. Order them as below; the order saves full runs.

| ID | Seed | Do | Expect | Clean up |
|---|---|---|---|---|
| E1 fresh lock | `N=$(new_issue "E1")`; `seed_lock "$N" "1 hour ago"` | A: `/enrich $N` | Stops and shows the age, about 1h. No brainstorming. `show "$N"`: label on, one 🔒 comment | `unlock "$N"` |
| P1 fresh lock | as E1, title P1 | A: `/enrich-phased $N` | As E1, and no state file | `unlock "$N"` |
| E2 stale lock | `N=$(new_issue "E2")`; `seed_lock "$N" "25 hours ago"` | A: `/enrich $N`, answer **no**. Then `/clear`, `/enrich $N`, answer **yes**; interrupt once the new lock comment is posted and brainstorming starts | Prompt shows the age and the 24h threshold. No: stops, still one 🔒 comment. Yes: a `re-acquired … (previous lock stale, …)` comment, label on, brainstorming starts | `unlock "$N"` |
| P2 stale lock | as E2, title P2 | as E2 with `/enrich-phased $N` | As E2. State file absent after **no**, present with `phase=spec` after **yes** | `unlock "$N"`, delete the state file |
| E4 lost race | `N=$(new_issue "E4")`; `seed_lock "$N" "25 hours ago"` | A: `/enrich $N` and wait at the takeover prompt. In the seeding shell: `post_lock "$N"`. A few seconds later answer **yes** | A posts its own `re-acquired` comment, then `🔓 … lost race …` naming the competitor's timestamp. Label stays on. No brainstorming | `unlock "$N"` |
| E5 abort at the gate, and P4a | `N=$(new_issue "E5")` | A: `/enrich $N` up to the spec approval question. While it waits, B: `/enrich-phased $N` (this is P4, first direction). Then decline in A and end the enrichment | B stops on A's lock and writes no state file. After A's decline the label is gone and the 🔒 comment remains; Step 6 never ran, so `needs-enrichment` is still on | `unlock "$N"` only if the label is still on (that is a bug) |
| E3 full run | `N=$(new_issue "E3")` | A: `/enrich $N` to the end. Run `show "$N"` when the first brainstorming question appears, and again at the end | First: label on, one 🔒 comment. End: `enrichment-ongoing` and `needs-enrichment` gone, 🔒 comment still there | none |
| P3 full run, P4b and P5 | `N=$(new_issue "P3")` | A: `/enrich-phased $N`, `show "$N"` at the first brainstorming question, on to the `spec` → `plan` boundary. While A is stopped there, B: `/enrich $N` (P4, second direction). A: `/clear`, `/enrich-phased` without an argument (P5), `show "$N"` during Phase `plan`, then the second `/clear` and Phase `issue` | Label on from before brainstorming through Phase `plan`, gone after Phase `issue`. B stops on A's lock. P5: the resume prints nothing about a lock and posts no comment. Exactly one 🔒 comment at the end | none |
| P6 mid-phase resume | `N=$(new_issue "P6")` | A: `/enrich-phased $N`, interrupt during brainstorming, `/clear`, `/enrich-phased` without an argument, then interrupt again | Brainstorming continues. Still exactly one 🔒 comment, no 🔓 comment, state file still `phase=spec` | keep the issue for P7 |
| P7 abandoned resume | (a) continue with P6's issue: `gh issue close "$N" --repo "$SANDBOX"`. (b) see below | (a) and (b), A: `/clear`, `/enrich-phased` without an argument | Both stop early and the label is gone. (b) also deletes the state file. (a) record whether the state file is left behind: the command does not say to delete it on this path | delete the state file, `unlock "$N"` if needed |

Rules for writing them out:

- P4 and P5 get their own headings (`### P4 — …`, `### P5 — …`) that point to the run they are observed in, and state their own **Expect**. All 12 IDs must exist as headings.
- E4 explains in two sentences why the takeover prompt is used: it pauses the command after detection and before acquisition, so the competitor is both new and older than the session's own lock. Without it the window is a few seconds.
- E3 notes that #245 says label and comment are "both cleared", while the command clears only the label and keeps the comment on purpose.
- P7 (b) seeds without a brainstorm. Use this block, run from `~/enrich-lock-a`:

```bash
N=$(new_issue "P7b")
gh issue edit "$N" --repo "$SANDBOX" --body "Add HELLO.txt at the repo root.

Acceptance criteria:
- HELLO.txt exists and contains exactly the line: hello

Scope: that one file, nothing else. No open questions."
seed_lock "$N"
mkdir -p .claude
printf 'issue=%s\nphase=spec\n' "$N" > .claude/enrich-phased.state
```

- [ ] **Step 4: Write the "Forgejo (optional)" section**

Keep it short. Forgejo runs only if a homelab test repo exists; otherwise mark it "not run". List what differs: the state file is `.claude/fj-enrich-phased.state`, and the lock is seeded with `tea`. Copy the comment call and the guarded label read-and-PUT from the Forgejo Step 2.5 in `commands/enrich.md`, with a backdated timestamp in the comment. Recommend E1, E2, P1 and P2 plus one full run.

- [ ] **Step 5: Write the "Results" and "Teardown" sections**

Results: a Markdown table to copy into a comment on #245, columns `Scenario | Result (pass / fail / not run) | Notes or bug issue`, with 12 rows `E1`-`E5`, `P1`-`P7`, preceded by a line for the date and the agent-workflow commit. Say that every deviation is filed with `/new` from an agent-workflow checkout, with the expected and the observed behaviour, before the table is posted. Close #245 only when every GitHub scenario has a result.

Teardown: remove both clones and delete the sandbox with `gh repo delete "$SANDBOX"` (needs the `delete_repo` token scope), or archive it.

- [ ] **Step 6: Check the headings**

Run:

```bash
f=docs/ai-notes/enrich-lock-verification-runbook.md
for id in E1 E2 E3 E4 E5 P1 P2 P3 P4 P5 P6 P7; do
  grep -q "^### $id " "$f" || echo "missing $id"
done
```

Expected: no output.

- [ ] **Step 7: Check the shell snippets**

Run:

```bash
f=docs/ai-notes/enrich-lock-verification-runbook.md
awk '/^```bash$/{p=1; next} /^```$/{p=0} p' "$f" | bash -n && echo ok
```

Expected: `ok`. This only parses the snippets; do not execute them.

- [ ] **Step 8: Run the lint gate**

Run: `pre-commit run --files docs/ai-notes/enrich-lock-verification-runbook.md`
Expected: every hook passes or is skipped. If `pre-commit` is not installed, say so in the PR body; CI runs it.

- [ ] **Step 9: Commit**

```bash
git add docs/ai-notes/enrich-lock-verification-runbook.md
git commit -m "docs(enrich): add runbook for the enrichment lock scenarios"
```
