# Enrich lock verification runbook (#245)

Twelve scenarios that exercise the `enrichment-ongoing` concurrency lock in
`/enrich` (`commands/enrich.md`) and `/enrich-phased` (`commands/enrich-phased.md`),
against real scratch issues on a private sandbox repo. The lock is a Markdown
instruction, not code, so there is no automated test for it — this is the
manual verification plan from #245, turned into copy-paste steps.

This document is written by the pipeline. The operator runs it.

## Before you start

1. **Reopen #245 if it is closed.** Merging the PR that added this runbook
   does not resolve the issue; it stays open until every GitHub scenario below
   has a result. On an open issue the command changes nothing:

   ```bash
   gh issue reopen 245 --repo freaxnx01/agent-workflow
   ```

2. **Preflight — confirm the installed commands match this repo.** From an
   up-to-date `agent-workflow` checkout:

   ```bash
   diff commands/enrich.md ~/.claude/commands/enrich.md
   diff commands/enrich-phased.md ~/.claude/commands/enrich-phased.md
   git rev-parse --short HEAD
   ```

   If either `diff` prints anything, run `/update-commands` before starting —
   otherwise the results describe a version of the lock that isn't the one
   installed. Record the commit hash from the third command in the Results
   section below.

3. **The sandbox is a private throwaway repo**, created fresh for this
   campaign, with no `agent-workflow` consumer stub and not listed in
   `autopilot.conf`. Do **not** use `agent-action-sandbox` — it has the
   pipeline wired up and could dispatch a real implementation run against a
   scratch issue.

4. **Run every command interactively** — no `--quick`, no `--headless`. Both
   flags skip prompts these scenarios are testing (the stale-lock takeover
   question, the spec approval gate).

5. **Never apply `ai-implement`** to anything in the sandbox. Nothing here is
   meant to be implemented.

## Setup

Create the sandbox repo, its labels, and two clones — `/enrich-phased` keeps
its state file per checkout, so a second concurrent session needs its own
clone:

```bash
export SANDBOX="your-account/enrich-lock-sandbox"   # private throwaway repo

gh repo create "$SANDBOX" --private --add-readme
gh label create needs-enrichment --repo "$SANDBOX" --color FBCA04
gh label create enrichment-ongoing --repo "$SANDBOX" --color FBCA04
gh repo clone "$SANDBOX" ~/enrich-lock-a   # session A
gh repo clone "$SANDBOX" ~/enrich-lock-b   # session B, for concurrent scenarios
```

Paste these helpers into the shell you seed from — **not** into Claude Code:

```bash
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
    gh issue edit "$1" --repo "${SANDBOX:?set SANDBOX first}" --add-label enrichment-ongoing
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

`stamp` uses GNU `date -d`; on macOS install coreutils (`gdate`) or run the
seeding shell from a Linux box. Every scenario below uses a **fresh issue**
unless its Seed says otherwise, so "the most recent lock comment" is always
unambiguous — there is nothing to tell apart.

## Scenarios

Session A runs in `~/enrich-lock-a`, session B in `~/enrich-lock-b`. "State
file" means `.claude/enrich-phased.state` in the clone that ran the command.
Scenarios are ordered so the two full runs (E3, P3) come after the quicker
ones and absorb the cross-command and resume checks (P4, P5) as observations
inside them — that keeps the campaign to about two full brainstorm runs, per
the design doc's A5.

### E1 — fresh lock (hard stop)

**Seed:**

```bash
N=$(new_issue "E1 fresh lock")
seed_lock "$N" "1 hour ago"
```

**Do:** In `~/enrich-lock-a`, run `/enrich $N`.

**Expect:** The command stops at Step 1.5, showing the lock's age (about
1 hour) — no readiness assessment, no brainstorming. `show "$N"` reports
`enrichment-ongoing` still on and exactly one 🔒 comment.

**Clean up:**

```bash
unlock "$N"
```

### P1 — fresh lock (hard stop, phased)

**Seed:** same as E1, titled `P1 fresh lock`:

```bash
N=$(new_issue "P1 fresh lock")
seed_lock "$N" "1 hour ago"
```

**Do:** In `~/enrich-lock-a`, run `/enrich-phased $N` (a new run — the issue
number is the argument).

**Expect:** Phase `spec` step 2 hard-stops the same way E1 did, before
readiness assessment. `.claude/enrich-phased.state` is **not** created — the
"On invocation" rule only writes it once step 4 (acquisition) succeeds, and a
hard stop at step 2 never reaches step 4.

**Clean up:**

```bash
unlock "$N"
```

### E2 — stale lock takeover

**Seed:**

```bash
N=$(new_issue "E2 stale lock")
seed_lock "$N" "25 hours ago"
```

**Do:**

1. In `~/enrich-lock-a`, run `/enrich $N`. At the takeover prompt (age shown
   as ~25h, past the 24h threshold), answer **no**. Confirm it stops.
2. `/clear`, then `/enrich $N` again. At the same prompt, answer **yes**.
   Interrupt the run as soon as the new lock comment is posted and
   brainstorming starts — no need to go further.

**Expect:** The prompt names the age and the 24h threshold both times. **No**
path: stops, `show "$N"` still reports one 🔒 comment and the label on — no
new comment, since Step 2.5 never runs on the "no" branch. **Yes** path: a
second comment reading `🔒 Enrichment lock re-acquired at … (previous lock
stale, …h old)`, label still on, brainstorming starts.

**Clean up:**

```bash
unlock "$N"
```

### P2 — stale lock takeover (phased)

**Seed:**

```bash
N=$(new_issue "P2 stale lock")
seed_lock "$N" "25 hours ago"
```

**Do:** Same shape as E2 but with `/enrich-phased $N`: first a **no** at the
takeover prompt (this is still a "new run" each time — no state file exists
yet to resume from), then `/clear`, `/enrich-phased $N` again, answer **yes**,
and interrupt once brainstorming starts.

**Expect:** Same prompt and comment behaviour as E2. `.claude/enrich-phased.state`
is **absent** after the **no** path (step 2's hard-stop/decline never reaches
step 4) and **present with `issue=$N` and `phase=spec`** after the **yes**
path — step 4 writes it only once the race re-check confirms the lock is
held, which happens before step 5's brainstorming call.

**Clean up:**

```bash
unlock "$N"
rm -f ~/enrich-lock-a/.claude/enrich-phased.state
```

### E4 — lost race (stand-down)

This is the scenario the design's A2 decision exists for: staging the race
through the stale-lock takeover prompt, rather than a fresh run, because the
window between a fresh acquisition's comment and its re-check is only a few
seconds — too short to reliably insert a competitor by hand. The takeover
prompt pauses the command between Step 1.5 (detection) and Step 2.5
(acquisition) for as long as the operator needs.

**Seed:**

```bash
N=$(new_issue "E4 lost race")
seed_lock "$N" "25 hours ago"
```

**Do:**

1. In `~/enrich-lock-a`, run `/enrich $N` and wait at the takeover prompt —
   do not answer yet.
2. In the seeding shell, post a competing fresh lock comment (the label is
   already on from the seed, so only the comment is needed):

   ```bash
   post_lock "$N"
   ```

3. A few seconds later, answer **yes** in session A.

**Expect:** A posts its own `🔒 Enrichment lock re-acquired at …` comment,
then immediately finds the competitor's comment (present neither at its
Step 1.5 scan nor as the one it just posted, and timestamped earlier — it
was posted mid-pause, before A answered). A stands down: it posts
`🔓 Enrichment lock released at … (lost race to the lock acquired at
<competitor timestamp>)`, leaves the label on, and does not brainstorm.
`show "$N"` reports the label still on and four 🔒/🔓 comments in total
(the original stale one, the competitor's, A's re-acquired one, A's
stand-down).

**Clean up:**

```bash
unlock "$N"
```

### E5 — abort at the spec approval gate

**Seed:**

```bash
N=$(new_issue "E5 abort at the gate")
```

**Do:**

1. In `~/enrich-lock-a`, run `/enrich $N` up to brainstorming's final spec
   approval question — answer any clarifying questions, but do not approve
   the spec yet.
2. While A is paused there (it has held the lock since its own Step 2.5, run
   before Step 3's brainstorming), in `~/enrich-lock-b` run `/enrich-phased $N`.
   This is **P4**'s first direction — see below.
3. Back in A, decline the approval question so the enrichment ends.

**Expect:** A releases the lock on its way out (Step 2.5's "Releasing
early"): `show "$N"` afterward reports `enrichment-ongoing` gone, the 🔒
comment still present, and — because Step 6 never ran — `needs-enrichment`
still on. B's half is covered under P4.

**Clean up:**

```bash
unlock "$N"   # only if enrichment-ongoing is still on — that would be a bug
```

### P4 — cross-command detection (both directions)

Observed inside two other runs, not seeded or cleaned up on its own:

- **Direction one** (`/enrich-phased` detects a lock held by `/enrich`):
  inside **E5** above, step 2. B's `/enrich-phased $N` hits Phase `spec`
  step 2 — the issue carries `enrichment-ongoing` with a comment only
  seconds old — and hard-stops the same way P1 did, before readiness
  assessment. `.claude/enrich-phased.state` is not created in
  `~/enrich-lock-b`.
- **Direction two** (`/enrich` detects a lock held by `/enrich-phased`):
  inside **P3** below, where B runs `/enrich $N` while A's `/enrich-phased`
  run holds the lock across its Phase `spec` → `plan` boundary. B hits
  Step 1.5 and hard-stops the same way E1 did.

**Expect:** both directions hard-stop before any brainstorming, with no
state file created by the command that hard-stops. (Direction one already
confirms this above — `.claude/enrich-phased.state` is not created in
`~/enrich-lock-b`. Direction two's hard-stop is on the `/enrich` side, which
never writes a state file regardless; this says nothing about session A's
own `.claude/enrich-phased.state` in **P3**, which legitimately exists
mid-run and should still be present.) If either command instead offers a
takeover prompt (i.e. treats a freshly-acquired lock as stale), that's a bug.

### E3 — full run, unlocked issue

**Seed:**

```bash
N=$(new_issue "E3 full run")
```

**Do:** In `~/enrich-lock-a`, run `/enrich $N` through to completion
(interactive — answer brainstorming's questions, approve the spec, approve
the plan). Run `show "$N"` when the first brainstorming question appears,
and again after the run finishes.

**Expect:** First `show`: `enrichment-ongoing` on, one 🔒 comment, before any
question is answered. Final `show`: `enrichment-ongoing` **and**
`needs-enrichment` both gone, the 🔒 comment still present. **#245 says
"both cleared" — the command clears only the label and keeps the comment as
an audit trail on purpose; record this as expected, not a deviation.**

**Clean up:** none — the issue is enriched and done; leave it as a record.

### P3 — full run, phased (+ P4 direction two, + P5)

**Seed:**

```bash
N=$(new_issue "P3 full run")
```

**Do:**

1. In `~/enrich-lock-a`, run `/enrich-phased $N` (new run). Run `show "$N"`
   when the first brainstorming question appears. Continue through the spec
   approval gate to the Phase `spec` → Phase `plan` boundary (the command
   hands off and asks you to `/clear`) — stop there, don't `/clear` yet.
2. While A is stopped at that boundary, in `~/enrich-lock-b` run `/enrich $N`
   — this is **P4**'s second direction (see above).
3. Back in A: `/clear`, then `/enrich-phased` **with no argument** — this is
   **P5** (see below). Run `show "$N"` again partway through Phase `plan`.
4. Let Phase `plan` finish and hand off to Phase `issue`. `/clear` again,
   `/enrich-phased` with no argument to run Phase `issue` to completion.

**Expect:** `enrichment-ongoing` is on from before brainstorming starts,
stays on unchanged through Phase `plan`, and is gone after Phase `issue`
completes. B's `/enrich $N` in step 2 hard-stops on A's lock. Exactly **one**
🔒 comment exists at the end — Phase `plan` and Phase `issue` never
re-acquire.

**Clean up:** none.

### P5 — resume at the Phase `spec` → `plan` boundary

Observed inside **P3** above, step 3: resuming with no argument at a normal
phase handoff.

**Expect:** The resumed run prints nothing about the lock — no detection
message, no acquisition message, no new comment — and goes straight into
Phase `plan` (re-opening the spec, invoking `superpowers:writing-plans`).
At this boundary the state file already reads `phase=plan`, so "On
invocation" rule 2 (`commands/enrich-phased.md`) dispatches straight to
Phase `plan` — Phase `spec`'s lock steps 2 and 4 are never reached at all,
not merely skipped by their "new runs only" gate. If a second 🔒 comment
appears here, that's a bug — it would mean acquisition re-ran and would
dead-end subsequent resumes against the run's own earlier lock.

### P6 — mid-phase resume (interrupt during brainstorming)

**Seed:**

```bash
N=$(new_issue "P6 mid-phase resume")
```

**Do:**

1. In `~/enrich-lock-a`, run `/enrich-phased $N` (new run). Let it pass
   Phase `spec` steps 1-4 (the lock comment posts, `.claude/enrich-phased.state`
   is written with `phase=spec`), then interrupt partway through
   brainstorming — after answering at least one clarifying question, before
   the spec approval gate.
2. `/clear`, then `/enrich-phased` with no argument. Interrupt again,
   partway through.

**Expect:** `show "$N"` still reports exactly **one** 🔒 comment and **no** 🔓
comment — resuming mid-`phase=spec` must not re-run step 2 or step 4.
`.claude/enrich-phased.state` still reads `issue=$N` and `phase=spec`.

The brainstorming interview starts over. That is expected, not a deviation: the
state file records only the phase, and `/clear` discards the conversation.

**Clean up:** keep the issue and the lock as they are — **P7(a)** continues
from here.

### P7 — abandoned-resume release

Two independent halves.

**(a) Resume after the issue was closed — continuing from P6:**

**Seed:** close P6's issue:

```bash
gh issue close "$N" --repo "${SANDBOX:?set SANDBOX first}"
```

**Do:** In `~/enrich-lock-a` (still holding P6's lock and state file),
`/clear`, then `/enrich-phased` with no argument.

**Expect:** Phase `spec` step 1 sees the issue is closed and stops. Because
this is a resume, it releases the lock first (no `2>/dev/null || true` — a
failure here is real): `show "$N"` should report `enrichment-ongoing` gone.
**Record whether `.claude/enrich-phased.state` is still present afterward** —
the command's resume path for step 1 says to release the label but, unlike
step 3's resume path, never says to delete the state file. A file left
behind here is the discrepancy the design doc already expects, not a new
bug — but confirm it and note it in the Results table regardless.

**(b) Resume on an issue seeded complete, with no brainstorm at all:**

**Seed:** from `~/enrich-lock-a`, run:

```bash
N=$(new_issue "P7b complete issue")
gh issue edit "$N" --repo "${SANDBOX:?set SANDBOX first}" --body "Add HELLO.txt at the repo root.

Acceptance criteria:
- HELLO.txt exists and contains exactly the line: hello

Scope: that one file, nothing else. No open questions."
seed_lock "$N"
mkdir -p .claude
printf 'issue=%s\nphase=spec\n' "$N" > .claude/enrich-phased.state
```

**Do:** In `~/enrich-lock-a`, `/clear`, then `/enrich-phased` with no
argument.

**Expect:** Phase `spec` step 1 passes (issue open, not `ai-implement`, not
`parked`). Step 2 is skipped (resume). Step 3's readiness assessment judges
the seeded body already complete — acceptance criteria, scope, no open
questions — and takes its resume early-exit: release the lock, **delete**
`.claude/enrich-phased.state`, suggest `/gh:implement $N`, stop. Confirm both
the label is gone and the state file is gone this time — step 3's resume
path explicitly says to delete the file, unlike step 1's.

**Clean up:**

```bash
rm -f ~/enrich-lock-a/.claude/enrich-phased.state
unlock "$N"   # only if the label is still on
```

## Forgejo (optional)

Run this section only if a homelab Forgejo test repo is available; otherwise
mark it "not run" in the Results table. Everything above targets GitHub —
the Forgejo paths in `commands/enrich.md` and `commands/enrich-phased.md`
mirror the GitHub ones with two differences:

- The state file is `.claude/fj-enrich-phased.state`, not
  `.claude/enrich-phased.state`.
- Seed the lock with `tea` instead of `gh`. Post the comment with the same
  call the Forgejo Step 2.5 in `commands/enrich.md` uses, with a backdated
  timestamp for the stale scenarios (`$repo` is the Forgejo equivalent of
  `$SANDBOX` above, e.g. `your-org/enrich-lock-sandbox` — set it before
  running this):

  ```bash
  export repo="your-org/enrich-lock-sandbox"   # Forgejo owner/repo
  tea api --login git-home -X POST "repos/$repo/issues/$N/comments" \
    -f body="🔒 Enrichment lock acquired at $(stamp "25 hours ago")"
  ```

  then apply the label via the same guarded read-and-PUT `commands/enrich.md`
  uses for Forgejo (read the current labels, confirm the read is non-empty,
  add `enrichment-ongoing`, PUT the whole set back) — never a bare "add
  label" call, since `tea` has no per-issue label add/remove subcommand and
  an unguarded PUT against a failed read wipes every label on the issue.

Recommended subset: **E1, E2, P1, P2**, plus one full run (either `/enrich`
or `/enrich-phased`) to confirm the lock clears at the end. The remaining
cross-command and resume scenarios (E4-E5, P4-P7) are lower priority here
since their GitHub runs already exercise the shared lock logic end-to-end.

## Results

Copy this table into a comment on #245 once every GitHub scenario has a
result. Before posting it, file a `/new` issue (from an `agent-workflow`
checkout) for every scenario that deviated from its Expect — name the
expected and the observed behaviour — and link the issue number in the
Notes column. Close #245 only once every GitHub scenario (E1-E5, P1-P7) has
a result; the Forgejo section may stay "not run".

Date: \_\_\_\_\_\_\_\_\_\_. `agent-workflow` commit: \_\_\_\_\_\_\_\_\_\_ (from
*Before you start*, step 2).

| Scenario | Result (pass / fail / not run) | Notes or bug issue |
|---|---|---|
| E1 | | |
| E2 | | |
| E3 | | |
| E4 | | |
| E5 | | |
| P1 | | |
| P2 | | |
| P3 | | |
| P4 | | |
| P5 | | |
| P6 | | |
| P7 | | |

## Teardown

Remove both clones and delete the sandbox repo (needs the `delete_repo`
token scope), or archive it instead if you'd rather keep the audit trail:

```bash
rm -rf ~/enrich-lock-a ~/enrich-lock-b
gh repo delete "${SANDBOX:?set SANDBOX first}"
```
