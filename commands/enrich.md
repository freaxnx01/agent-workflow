---
description: Enrich an issue with a spec and implementation plan, then update the issue body so it's ready to implement
argument-hint: <issue number> [--quick] [--headless] [--accept-low]
---

Detect the forge, then run the matching section below.

```bash
source "$HOME/.claude/scripts/lib/detect-forge.sh"
detect_forge
```

## Argument parsing

`$ARGUMENTS` may carry `--quick`, `--headless`, `--accept-low` and/or
`--autopilot` alongside the issue number. `--headless` implies `--quick`. Parse
them in this block:

```bash
source "$HOME/.claude/scripts/lib/parse-enrich-args.sh"
parsed=$(parse_enrich_args "$ARGUMENTS") || { echo "Issue number is required. Usage: /enrich <issue-number> [--quick]" >&2; exit 1; }
ISSUE=$(echo "$parsed" | sed -n 's/^ISSUE=//p')
QUICK=$(echo "$parsed" | sed -n 's/^QUICK=//p')
HEADLESS=$(echo "$parsed" | sed -n 's/^HEADLESS=//p')
ACCEPT_LOW=$(echo "$parsed" | sed -n 's/^ACCEPT_LOW=//p')
ENRICHED_BY=$(echo "$parsed" | sed -n 's/^ENRICHED_BY=//p')
ENRICH_MODE=$(echo "$parsed" | sed -n 's/^ENRICH_MODE=//p')
```

`--autopilot` is passed only by the autopilot enrich wrappers
(`scripts/lib/agent-cmd-enrich.sh`, `scripts/lib/agent-cmd-enrich-sdk.sh`).
Like `--accept-low` it is read **only from `$ARGUMENTS`**, never inferred from
the issue or the repo. It changes nothing about how the issue is enriched — it
only resolves `$ENRICHED_BY`, the provenance line the **GitHub** Step 6 writes.
It parses on every forge, but only the GitHub path consumes it.

Since each fenced bash block runs as a separate shell invocation, the variables `$ISSUE`, `$QUICK`, `$HEADLESS`, `$ACCEPT_LOW`, `$ENRICHED_BY` and `$ENRICH_MODE` set above **will not persist** to the blocks below. After parsing, substitute the resolved issue number (a digit, not a variable) directly into each command below. For example, if you parsed `256 --quick`, you would write `gh issue view 256` not `gh issue view $ISSUE`.

## Quick mode

When `/enrich` runs with the `--quick` flag, brainstorming suppresses all clarifying questions and the user approval gate — treat the spec as approved the moment brainstorming's own self-review passes. Two exceptions still ask:

- **[One-way doors](#one-way-door)** (irreversible operations, anything touching credentials, anything that spends money, anything changing a public interface others depend on) — stop and ask the user instead of deciding alone.
- **A `size:l` plan** — [Step 5.6](#step-56--size-the-plan) asks one `AskUserQuestion` offering a split, because splitting the issue is the user's call and a `size:l` issue is not dispatchable as it stands.

The run produces two new sections in the issue body:

**Assumptions format** — one entry per unaided decision, with rejected alternative and evidence:

```markdown
- **A1** [high] Implemented as data additions to the existing SEAS array.
  Rejected: a new quiz mode. `index.html:941-949` shows the seas mode is already
  a generic "named water body → pin on map" mechanism.
```

Confidence is `[high]`/`[med]`/`[low]` — how likely the human is to disagree, not how sure the agent is that it works. `[low]` where the repo gave no signal. `file:line` required for any claim about existing behaviour (regardless of confidence marker).

**Consequences section** contains effects that were *not* decisions — shifted distributions, pacing, adjacent behaviour. Decisions go in Assumptions; consequences are what nobody chose but everybody inherits. Example:

```markdown
## Consequences

- Pacing: each entry adds ~50ms to page load in browser-parsing mode.
- Side effect: adding a sea also marks it as "recently modified" for recommendation sorting.
```

When `--headless` is also set, the one-way-door escalation cannot be a question.
See [Headless mode](#headless-mode) — the door gets recorded and handed to a
human via `needs-human` instead.

## Headless mode

**Headless mode is GitHub-only in v1.** Its escalation write (`gh issue edit`,
below) and its lock/label mechanics are the [GitHub](#github) section's; the
[Forgejo](#forgejo) path does not support `--headless` at all.

`--headless` is quick mode with nobody there to ask. It implies `--quick`, and
adds one absolute rule: **never prompt.** `AskUserQuestion` is forbidden. There
is no approval gate, no clarifying question, and no "tell me which you'd
prefer" — a blocked run must terminate with the block recorded, not wait.

Quick mode's escape hatch is to stop and ask on a
[one-way door](#one-way-door). Headless cannot. So on **any** of:

- a one-way door,
- a ⛔ Blocked entry in the Assumptions block,
- **any `[low]`-confidence assumption** — unless `$ACCEPT_LOW` is `yes`
  (see [Accept-low policy](#accept-low-policy)),
- **a `size:l` plan** (see [Step 5.6](#step-56--size-the-plan)): this one
  completes Step 6 first, then escalates,

the run does all of the following and then stops:

1. Writes the `## Assumptions` block into the issue body as usual, ⛔ items
   included — the whole point is that the human arrives to a stated open
   decision rather than a silent stall.
2. Pushes whatever spec exists. If brainstorming never got far enough to have a
   plan, there is no plan; say so in the issue body instead of inventing one.
3. Applies `needs-human`.
4. Releases the `enrichment-ongoing` lock.
5. Does **not** apply `ai-implement`.
6. Exits 0 — the caller is a loop over several issues, and one issue needing a
   human is a normal outcome, not a failure that should abort the batch.

These six outcomes hold however the run gets there — they are not a code path
to execute optimistically and abandon if judgment suggests otherwise: a
headless run has nobody watching to catch a reasoned-around exit, so it may
not infer its way past them.

`[low]` routing to a human follows #252: confidence is "how likely is the human
to disagree", so `[low]` is precisely the set of decisions worth a human's
attention, and until async review of an assumptions block is proven workable a
low-confidence guess gets a person.

Apply steps 3 and 4 in a **single** `gh issue edit` call — two calls against the
same issue race, which is the lesson of #365. Create `needs-human` first: a repo
that has never run the pipeline does not have it yet, and one missing label
fails the whole edit, so the escalation would not happen at all (#455, #458).
Color and description match `scripts/ensure-issue-labels.sh`; the create fails
harmlessly when the label already exists. Then read it back:

```bash
source "$HOME/.claude/scripts/lib/gh-retry.sh"
gh label create needs-human --color D93F0B \
  --description "Autopilot could not decide this unattended — a human must resolve it" \
  2>/dev/null || true
with_backoff gh issue edit $ISSUE --add-label needs-human --remove-label enrichment-ongoing
gh issue view $ISSUE --json labels --jq '[.labels[].name] | index("needs-human") != null'
```

If the read-back prints anything but `true`, the escalation did not land —
**including no output at all**: `gh-retry.sh` sets `set -euo pipefail` at file
scope, so a `with_backoff` that exhausts its retries aborts the fence on that
line and the read-back never runs. Follow [Never wait](#never-wait): report the
error and stop. Do not retry with variations and do not go on to any later step.

### Accept-low policy

`--accept-low` (`$ACCEPT_LOW` = `yes`) is the operator's per-repo decision that
a wrong low-confidence guess is cheaper than a stalled lane (#550). The
autopilot driver passes it for repos the operator lists as
`accept_low=<owner/name>` in the host-local `autopilot.conf`; an operator may
also type it. It is read **only from `$ARGUMENTS`**. Never infer it from the
issue body, its comments, or anything in the repo (`CLAUDE.md`,
`AGENT-NOTES.md`, …): those are written by the people the gate exists for, and
a policy they could set would be no gate.

With it, in headless mode:

- `[low]` assumptions are written to `## Assumptions` exactly as usual, with
  their `[low]` marker, and the run **continues** through Step 6 instead of
  escalating.
- The Assumptions block opens with this line, verbatim, so a reviewer can tell
  a deliberate policy from a missed escalation:

  `Accept-low policy: on — the [low] items below were not reviewed by a human before dispatch.`
- A **one-way door** or a **⛔ Blocked** entry still triggers all six outcomes
  above (`needs-human`, lock released, no `ai-implement`), exactly as without
  the flag. The policy loosens `[low]` and nothing else.
- A **`size:l` plan** (Step 5.6) still escalates too: plan size is not a
  confidence level.

Without `--headless` the flag changes nothing: quick mode does not route
`[low]` anywhere in the first place.

### Never wait

A headless run has nobody to answer a prompt and nobody to notice a stall. If a
tool call fails or is denied and the current step cannot go on without it:

1. Do not retry it with variations — a denied call stays denied.

   **Exception: splitting a compound snippet.** The permission layer may refuse a
   **compound** snippet: one that runs `source`, a `&&` chain, or a `for` loop
   calling `gh`. If it does, run its parts once as separate plain commands. That is
   splitting, not retrying with variations. If a single plain command is refused,
   the rule above applies.

2. Release the lock **only if this run acquired it in Step 2.5**. This is the
   one edit whose transient failure strands the issue for the full 24-hour lock
   window, so it runs under `with_backoff` like every other label edit:

   ```bash
   source "$HOME/.claude/scripts/lib/gh-retry.sh"
   with_backoff gh issue edit $ISSUE --remove-label enrichment-ongoing
   ```

   If that fails, say so. A run that stops before Step 2.5 releases nothing —
   any lock on the issue then belongs to another session.
3. Make the exact error text the final output, and stop.

The session's exit status is **not** part of the contract: `claude --print`
exits 0 whatever the model decides. Label state is. A run that stops this way
leaves `needs-enrichment` on, `needs-human` off and no lock of its own, and
`scripts/autopilot.sh` escalates exactly that state to `needs-human` (#458).
If `enrichment-ongoing` is still set, the driver assumes it may be another
session's and leaves the issue alone. Outside the lane — a
manual `/enrich --headless`, a batch of subagents — the error text is the only
signal, so it must be the last thing the run says.

Headless mode changes nothing else. Every other step of the [GitHub](#github)
section still runs: the lock, the spec, the plan, the push verification, the
issue body.

## Cost rules

Enrichment subagents and pipeline implement runs share one subscription
(`CLAUDE_CODE_OAUTH_TOKEN`), so enrichment spend starves dispatches. The 5-hour
limit was hit twice in one day (#456). Spend the least that gets the issue
ready.

### Model by issue size

| Issue kind | Model |
|---|---|
| Default: a clear fix, a small UI tweak, an amendment to an already-enriched issue, and issues with open design choices (the interview in `/enrich-batch` Step 3 settles those before dispatch) | **Sonnet** |
| Bugs whose cause is unknown, and clearly architectural or cross-cutting issues | **Opus** (at most 2 at once) |
| Graphics and design work for new things | **Fable**, only after asking the user |

When in doubt pick Sonnet. Opus is the exception, not the fallback.

A session cannot switch its own model. The **caller** picks it at launch: the
Agent tool's `model` parameter for a subagent, or `claude --model` for a nested
session. `/enrich --headless` runs on whatever it was launched with. A batch
caller (`/enrich-batch`, #453) picks per issue and states which model it picked
in its plan of work. The unattended lane is the exception: it takes one `MODEL`
per run, and Fable is refused there by `scripts/lib/blocked-models.sh`.

### No dry runs

- Where the issue already pins the problem down, do not trial-implement the
  plan's code, and do not run Playwright or pipeline scripts to confirm the fix.
- **Bugs keep the reproduction.** Reproduce headless and measure the cause
  before planning. That stays mandatory.
- Data probes (OSM, DSM, ...) stay allowed when a decision depends on a measured
  number.

### Concurrency

A caller that fans out enrich subagents runs **at most 4** at once (3-4). The
agent box has 12 GB and no swap, and hitting the cap thrashes rather than
OOM-killing.

## GitHub

Enrich GitHub issue #$ISSUE (strip any leading `#`) so it is ready for the
agent-workflow. The pipeline reads only the issue **body** — everything the agent
needs must end up there.

### Scratch files

Parallel enrich subagents share one session scratchpad. Each subagent has its own
checkout, and the snippets' own files (`plan-size.txt`, `orig-body.md`, …) stay in
it. Anything ad hoc goes in `<scratchpad>/enrich-$ISSUE/`, never in the scratchpad
root. Never name a helper script after a standard-library module: an `inspect.py` in
a shared directory broke `numpy` imports for other agents (#455). Run Python helpers
with `python3 -I`.

### Step 1 — Read the issue

First take a fingerprint of what the issue asks for. Note it as `<basis>`; Step 3
records it in the spec. Take it before the read, so that an edit in between can only
make a later run start over:

```bash
source "$HOME/.claude/scripts/lib/enrich-resume.sh"
enrich_basis $ISSUE
```

```bash
gh issue view $ISSUE --json title,state,labels,body
gh issue view $ISSUE --json comments --jq '.comments[] | .createdAt + " " + .body'
```

Read comments as JSON, never with text-mode `--comments`. Text mode intermittently
prints nothing and exits 0 (#455). Step 1.5 would then see no lock comment and treat
a held lock as stale.

If the issue is closed, already has `ai-implement` label, or is `parked`, stop and say so.

### Step 1.5 — Check for an existing enrichment lock

If the issue carries the `enrichment-ongoing` label, another session may already be
enriching it. Scan the comments already fetched in Step 1 for the most recent line
matching:

```text
🔒 Enrichment lock (re-)acquired at <timestamp>
```

Compute its age against the current UTC time:

```bash
date -u +%Y-%m-%dT%H:%M:%SZ
```

- No `enrichment-ongoing` label → continue to Step 2.
- Label present, a matching comment found, age < 24 hours → **stop**. Tell the user
  the issue is already being enriched (show the age) and end the command — do not
  run Step 2 or start brainstorming.
- Label present, age ≥ 24 hours, **or** no matching comment found (treat unknown age
  as stale) → tell the user the lock looks abandoned (show age and the 24h
  threshold) and ask whether to take over.
  - No → stop.
  - Yes → continue to Step 2; Step 2.5 will re-acquire the lock and note the
    takeover.

Remember which lock comments you saw here — Step 2.5's race re-check needs to tell
them apart from ones posted after this point.

### Step 2 — Assess readiness

Judge whether the issue already has all three:

- **Acceptance criteria** — concrete, testable conditions
- **Scope / spec** — what to build, enough to start without guessing
- **No blocking unknowns** — no open design questions or TBDs the agent can't resolve from the codebase

If the issue is already complete, tell the user and suggest running `/work <issue-number>` directly (where `<issue-number>` is the parsed issue number). Stop here.

### Step 2.5 — Acquire the enrichment lock

Before starting brainstorming — the expensive shared resource two sessions could
collide on — claim the lock so a second session can detect this one. Make sure the
label exists first:

```bash
gh label create enrichment-ongoing --color FBCA04 \
  --description "Another /enrich session is actively enriching this issue — do not start a second one" \
  2>/dev/null || true
```

**Post the timestamp comment before applying the label.** The label is what Step 1.5
keys on and the comment is what gives it an age, so a label without a matching
comment reads as "unknown age → stale" and invites a takeover — exactly the
detection this is meant to provide. Fresh acquisition (Step 1.5 found no lock):

```bash
gh issue comment $ISSUE --body "🔒 Enrichment lock acquired at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
```

Takeover of a stale lock (Step 1.5 found one and the user agreed to take over —
substitute the actual age you showed the user for `<Xh>`):

```bash
gh issue comment $ISSUE --body "🔒 Enrichment lock re-acquired at $(date -u +%Y-%m-%dT%H:%M:%SZ) (previous lock stale, <Xh> old)"
```

Note the exact timestamp you posted — the re-check below compares against it. Then
apply the label and read it back:

```bash
source "$HOME/.claude/scripts/lib/gh-retry.sh"
with_backoff gh issue edit $ISSUE --add-label enrichment-ongoing
gh issue view $ISSUE --json labels --jq '[.labels[].name] | index("enrichment-ongoing") != null'
```

Anything but `true` means the lock did not land, **including no output at all**:
`gh-retry.sh` sets `set -euo pipefail` at file scope, so a `with_backoff` that
exhausts its retries aborts the fence before the read-back runs. Headless: follow
[Never wait](#never-wait). Otherwise tell the user and stop.

`with_backoff` (`scripts/lib/gh-retry.sh`) retries transient failures such as
`dial tcp … i/o timeout`. Label edits are idempotent and safe to retry. Comments are
not: never wrap `gh issue comment`.

**Then re-check for a competitor.** Step 1.5 and this step are not atomic — Step 2's
readiness assessment (and, on the takeover path, a user prompt) sits between them,
so a second session can have passed Step 1.5 and acquired in that gap. Both sessions
would otherwise brainstorm the same issue. Re-fetch the comments:

```bash
gh issue view $ISSUE --json comments --jq '.comments[] | .createdAt + " " + .body'
```

Look for a `🔒 Enrichment lock (re-)acquired` comment that is **not** the one you
just posted and was **not** already present in Step 1.5. If one exists and its
timestamp is **earlier** than yours (same second → the one listed first wins), you
lost the race. Stand down:

```bash
gh issue comment $ISSUE --body "🔓 Enrichment lock released at $(date -u +%Y-%m-%dT%H:%M:%SZ) (lost race to the lock acquired at <winner timestamp>)"
```

Leave the `enrichment-ongoing` label in place — it's a single boolean the winning
session now depends on, so removing it would unlock an issue that is actively being
enriched. Tell the user another session won the race, and end the command without
brainstorming.

Otherwise the lock is yours — continue to Step 3.

**Releasing early.** From here the lock is held until Step 6 clears it. If the
command stops before reaching Step 6 for any reason the user drives — declining
brainstorming's approval gate in Step 3, or the push verification failing in
Step 5 — release the lock before ending:

```bash
source "$HOME/.claude/scripts/lib/gh-retry.sh"
with_backoff gh issue edit $ISSUE --remove-label enrichment-ongoing
```

No `2>/dev/null || true` on this one: this run applied that label itself, so a
non-zero exit is a real failure, not a missing repo convention. If it fails, tell
the user the lock is still held and has to be removed by hand — otherwise it
blocks the issue for the full 24 hours.

### Step 2.6 — Resume from a pushed draft

A run can be cut off mid-way (usage limit, crash, timeout). The next run picks up its
draft instead of starting over. Only **pushed** drafts count. The unattended lane
resets its checkout before every run (`checkout -B`, `reset --hard`, `clean -qfdx` in
`scripts/lib/autopilot-clone.sh`), so local files never survive. Steps 3 and 4 push
the branch `docs/enrich-$ISSUE` after each commit for this reason.

This step switches branches, and an interactive run does that in the user's own
checkout. Look before switching:

```bash
git status --porcelain --untracked-files=no
git symbolic-ref --short -q HEAD || git rev-parse HEAD
```

If the first command prints anything, the checkout has uncommitted changes. Do not
switch: name the files, release the lock (see *Releasing early*) and stop. Headless:
follow [Never wait](#never-wait). The second command prints the starting branch, or
the commit if `HEAD` is detached. Note it as `<start>`. However the run ends from
here on, early stops included, return to it as in Step 7.

Then look for earlier work. `--prune` matters: a leftover `origin/docs/enrich-$ISSUE`
from a merged and deleted branch makes Step 3's `--force-with-lease` push fail with
"stale info".

```bash
source "$HOME/.claude/scripts/lib/enrich-resume.sh"
git fetch --prune origin
branch_sha="$(git ls-remote --heads origin docs/enrich-$ISSUE | cut -f1)"
gh pr list --head docs/enrich-$ISSUE --state all --json number,state,mergedAt,headRefOid \
  | enrich_resume_route $ISSUE "$branch_sha"
```

**The rule:** a draft is resumed only if the issue still reads exactly as it did when
the draft's run read it, which the `<basis>` recorded in its spec proves. The
fingerprint covers the title, the body, every comment but the lock comments, and every
time `needs-human` was set. So an amendment, an escalated run and a completed run
(Step 6 rewrites the body) all start over. Follow the printed route:

- **`route=plan`:** `git switch -C docs/enrich-$ISSUE origin/docs/enrich-$ISSUE`, then
  go to Step 5.
- **`route=spec`:** the same switch, then go to Step 4.
- **`route=merged`:** a merged PR whose run was cut off before Step 6. Run
  `git switch -C docs/enrich-$ISSUE origin/main` so that Steps 5.5 and 5.6 find the
  plan file, then go to Step 5.5. The paths come from `gh pr diff <number> --name-only`,
  not from the log: Step 5 merges with `--rebase`, which appends no `(#N)`.
- **`route=fresh`, an error or no output:**
  `git switch -C docs/enrich-$ISSUE origin/main`, then continue with Step 3. Do not
  reuse the old draft. When in doubt, take this route: redoing work is safe, shipping
  a stale or unapproved plan is not.

Before following any route but `fresh`:

- **Answers given to this run** (the `[confirmed]` answers `/enrich-batch` puts in the
  prompt) must all be in the spec as `[confirmed]`. If one is missing, take
  `route=fresh`.
- **Without `--quick`:** show the user the spec with its Assumptions, say that an
  earlier run wrote it, and get Step 3's approval. If they want changes, take
  `route=fresh`.
- **With `--quick` or `--headless`:** take the Assumptions and Consequences from the
  spec's own sections, and apply this mode's stops to them (one-way door, ⛔, `[low]`)
  as if this run had written them.

If the switch fails because another worktree holds the branch (`git worktree list`
shows it), leave that worktree alone and use a local name of your own, for example
`docs/enrich-$ISSUE-<HHMMSS>`. Every push names the remote branch, so the local name
does not matter.

### Step 3 — Brainstorm spec

Invoke **superpowers:brainstorming** with the issue as context. The goal is a
validated spec saved to `<specs-dir>/YYYY-MM-DD-<topic>-design.md` and committed.
Follow the brainstorming skill end-to-end (clarifying questions, approaches,
design sections, spec self-review, user approval gate).

**If `$QUICK` is `yes`:** run brainstorming under the rules in
[Quick mode](#quick-mode) above. Suppress the clarifying questions and the user
approval gate — treat the spec as approved the moment brainstorming's own
self-review passes. Carry the assumptions and consequences forward to Step 6.

Follow [Cost rules](#cost-rules): no dry runs where the issue already pins the problem down.

**In quick mode the spec carries its own `## Assumptions` and `## Consequences`
sections**, in the format above. A resumed run (Step 2.6) reads them back from the
spec.

**In every mode the spec carries the fingerprint from Step 1**, on a line of its own
under the title, replacing any older one. Without `--quick`, add it only once the user
has approved the spec. If Step 1 printed none, leave the line out; a later run then
starts over:

```markdown
<!-- enrich-basis: <basis> -->
```

Commit the spec on `docs/enrich-$ISSUE` and push it as a checkpoint, so a cut-off
run leaves a draft Step 2.6 can resume:

```bash
git push --force-with-lease -u origin HEAD:docs/enrich-$ISSUE
```

### Step 4 — Write implementation plan

After brainstorming exits, invoke **superpowers:writing-plans** to produce the
full task-by-task plan at `<plans-dir>/YYYY-MM-DD-<topic>.md` and commit it.

**Every task carries a `**Files:**` line — the pipeline grades the PR against it.**
Directly under each `### Task N` heading, write one line naming the files the task
changes, as backticked paths: ``**Files:** `game.js`, `tests/test_x.py` ``. A task
that changes nothing (a verification, a render check, a hand-off) says so:
`**Files:** none (verification only)`. The merge gate's plan-coverage check
(`scripts/check-plan-coverage.sh`) reads only these lines: a task with no `**Files:**`
line, or one that names files only in its step prose, makes the whole plan
`unverifiable`, and the AI-merge job then never runs — the PR goes green and sits
unmerged (game-rhyflitzer, night run 2026-12-07: 11 of 55 ready plans). Tell
writing-plans this rule explicitly.

**The plan records the commit it was written against.** A plan can sit queued
for hours before a runner picks it up, and in that window code it targets can
change underneath it — the implementation contract tells the agent to trust
the plan's line numbers and diffs rather than re-read files, so a stale plan
is followed verbatim (#274). Resolve the baseline before invoking
writing-plans:

```bash
git fetch origin && git merge-base HEAD origin/main
```

Not `HEAD`: although Step 3 already pushed it to `docs/enrich-$ISSUE`, that SHA
never reaches `origin/main` — Step 5's PR is squash/rebase merged — so a later
`<sha>..origin/main` could not resolve it. Not the commit that will add the
plan file itself: a file cannot contain the SHA of the commit that creates it.
Open the plan's `## Global Constraints` section with this line, substituting
the resolved SHA for `<sha>` and the dirs resolved below for
`<specs-dir>`/`<plans-dir>`:

```markdown
- **Baseline is `origin/main` at `<sha>`.** Before implementing, check the plan
  still applies: `git fetch --unshallow 2>/dev/null; git log --oneline <sha>..origin/main -- . ':!<specs-dir>' ':!<plans-dir>'`
  — the implementing checkout is shallow (`fetch-depth: 1`), so unshallow first
  or `<sha>` is absent and `git log` fails with `fatal: bad object` instead of
  running; empty output after that means nothing outside the enrichment docs
  has changed since the plan was written, otherwise re-read the files the
  listed commits touch.
```

The specs/plans dirs are excluded because Step 5 always lands this run's own
spec/plan commit after the baseline, which would otherwise make the drift
check non-empty on every plan ever written. Tell writing-plans the baseline rule explicitly.

**Do not stop at writing-plans' own handoff prompt — don't even print it.**
That skill ends by asking "Subagent-Driven or Inline Execution?"; that is
writing-plans' generic ending, not the end of `/enrich`. `/enrich`'s own
execution model is neither of those — the plan goes into the issue body and
gets dispatched via the `ai-implement` label (Step 6), not run locally. So
suppress that question entirely: don't ask it, don't wait for an answer, don't
execute the plan. Treat the plan as written the moment writing-plans exits,
and continue straight to Step 5 — pushing the files and writing the plan into
the issue body is still required, always.

#### Picking `<specs-dir>` / `<plans-dir>` — check gitignore first

Both superpowers skills default to `docs/superpowers/{specs,plans}/`. **Many repos
gitignore `docs/superpowers/`**, so those defaults commit nothing and the paths you
then write into the issue body resolve to nothing for the implementing agent — a
silent failure. Resolve the directories before writing either file:

```bash
for d in docs/ai-notes/specs docs/superpowers/specs; do
  git check-ignore -q "$d/probe.md" && echo "$d IGNORED" || echo "$d ok"
done
```

Prefer whichever sibling convention the repo already uses — look for existing dated
`*-design.md` and plan files and follow them.

Tell the brainstorming and writing-plans skills the resolved path explicitly —
both honour "user preferences for spec/plan location override this default".

Commit the plan on `docs/enrich-$ISSUE` and push it as a checkpoint, so a cut-off
run leaves a draft Step 2.6 can resume:

```bash
git push --force-with-lease -u origin HEAD:docs/enrich-$ISSUE
```

### Step 5 — Push to remote

The spec and plan reach `main`, which the implementing agent starts from, **always
through a PR**, whether `main` is protected or not. The base rule says:
*"All changes go through a PR, including docs-only ones. There is no trivial-edit
exception."* A direct push at an unprotected `main` breaks that rule. The auto-mode
permission classifier also refuses it as "Merge Without Review" (#455), so a headless
run could not take that path anyway.

Push the run's branch and open the PR. If the branch already has an open PR, skip the
`gh pr create`:

```bash
git fetch origin
git rebase origin/main
git push --force-with-lease -u origin HEAD:docs/enrich-$ISSUE
gh pr create --base main --head docs/enrich-$ISSUE --title "docs(<scope>): add spec and plan for #$ISSUE" --body "…"
```

`--force-with-lease` is safe here: `docs/enrich-$ISSUE` is this run's own branch,
and the rebase rewrote its checkpoint commits.

Then check whether `main` is protected:

```bash
gh api "repos/{owner}/{repo}/branches/main/protection" >/dev/null 2>&1 \
  && echo "protected" || echo "unprotected"
```

- **Protected:** wait for the required checks, then merge.
- **Unprotected:** merge right away. First confirm the PR touches only the spec and
  plan this run wrote:

```bash
gh pr diff docs/enrich-$ISSUE --name-only
```

If the file list shows anything else, do not merge. Say so, and stop as below.
Otherwise:

```bash
gh pr merge docs/enrich-$ISSUE --rebase --delete-branch
```

Deleting the local branch can fail when another worktree holds it. The merge itself
still stands, so let the next check decide.

Prove the files landed before proceeding. The first command must print both paths, the
second nothing:

```bash
git fetch origin
git ls-tree -r --name-only origin/main -- <spec-file> <plan-file>
git diff --stat <head> origin/main -- <spec-file> <plan-file>
```

`<head>` is the commit pushed above (`git rev-parse HEAD` before the merge).

If a PR is required and you cannot merge it yet, say so and stop before Step 6 —
an issue body pointing at paths that are not on `main` is worse than no issue body,
because it reads as complete. Release the lock (see *Releasing early*) so the issue
is not left blocked.

### Step 5.5 — Flag plans that edit workflow files

The implement run's App token cannot push `.github/workflows/` changes unless the
consumer opted in with `app-token-workflows-write: true` (by design, #469 — do not
propose widening the default). A plan that writes a workflow file therefore ends in
a rejected push and an incomplete PR (#646). Catch it here, before anyone
dispatches. **This step only warns:** enrichment still finishes, and `--headless`
does not escalate on it. The stop belongs to `/gh:implement`.

Scan the committed plan file's file lists (`<plan-file>` is the plan path from
Step 4). Plan prose, `Test:` lines and example code blocks do not count:

```bash
source "$HOME/.claude/scripts/lib/plan-workflows.sh"
mapfile -t workflow_paths < <(plan_workflow_paths < "<plan-file>")
rm -f workflow-warning.md
if (( ${#workflow_paths[@]} > 0 )); then
  workflow_warning_enrich "${workflow_paths[@]}" | tee workflow-warning.md
fi
```

If `workflow-warning.md` exists, Step 6 puts it in the issue body, and Step 7
repeats it. The warning names both ways forward (the opt-in input plus the App's
Workflows permission, or re-planning the workflow files as a manual post-merge
step) and links `docs/PIPELINE-APP-SETUP.md`.

### Step 5.6 — Size the plan

Bridge's dispatch ladder sorts by `size:s` / `size:m` / `size:l` (unlabelled
counts as `m`), and `size:l` means "split before dispatch" (#694). Measure the
committed plan file (`<plan-file>` is the plan path from Step 4). Only lines
outside fenced blocks count:

- **tasks**: `## Task N` / `### Task N` headings, the `classify-turns.sh` contract
- **files**: distinct paths on the file-list lines (`Create:`, `Modify:`,
  `Edit:`, `Delete:`, `Rename:`, `Test:`), on a `**Files:**` line, and in the
  bullet list under it

| Size | Rule |
|---|---|
| `size:l` | 8 or more tasks, **or** 30 or more files |
| `size:s` | at most 2 tasks **and** at most 5 files |
| `size:m` | everything else |

The thresholds live in `scripts/lib/plan-size.sh`. Change them there and in this
table together.

The measurement must fail closed. A missing plan file or a wrong path
substitution leaves the counts empty, and an unmeasured plan that reaches
`plan-size.txt` is written as `size:s` — the cheapest rung of bridge's ladder,
and the one rung that never triggers the split below. So guard the read, and
treat a plan that measures 0 tasks as a broken measurement rather than as a very
small plan — every plan has at least one task heading, so a 0 means the headings
are in a format the counter does not read:

```bash
source "$HOME/.claude/scripts/lib/plan-size.sh"
[[ -r "<plan-file>" ]] || { echo "plan file <plan-file> is missing or unreadable — rerun Step 4" >&2; exit 1; }
tasks=$(plan_task_count < "<plan-file>")
files=$(plan_file_count < "<plan-file>")
[[ "$tasks" =~ ^[0-9]+$ ]] && (( tasks > 0 )) || { echo "<plan-file> measured no task headings (tasks='$tasks') — not a plan, aborting" >&2; exit 1; }
size=$(plan_size_for "$tasks" "$files") || exit 1
printf 'size=%s tasks=%s files=%s\n' "$size" "$tasks" "$files" | tee plan-size.txt
```

Step 6 writes the label from `plan-size.txt`. For `s` and `m` nothing else
happens here. For `l`, one of the two subsections below applies.

#### `size:l` with a human present: propose a split

Interactive and `--quick` runs (not `--headless`) ask one `AskUserQuestion`
before Step 6:

- **Split into sub-issues (Recommended)**: show the proposed parts, consecutive
  task ranges of the plan, each small enough to size `m` or below, never cutting
  a task's test from its implementation.
- **Keep as one issue**: Step 6 runs unchanged and writes `size:l`.

On **Split**, create one issue per part, in order, each labelled
`needs-enrichment` so it gets its own `/enrich`. `gh issue create` prints the
new issue's URL, so capture the number from it — part `k+1`'s body needs part
`k`'s number, and improvising that per run is how a chain ends up broken:

```bash
url=$(gh issue create --title "<parent title> — part <k>/<n>: <summary>" \
  --label needs-enrichment --body-file part-<k>.md)
part_number=${url##*/}
[[ "$part_number" =~ ^[0-9]+$ ]] || { echo "could not read the part issue number from '$url'" >&2; exit 1; }
```

`part-<k>.md` names the parent issue, the parent's spec and plan paths, and the
task range the part covers. A part that depends on the part before it gets an
ADR-003 marker on a line of its own, `Blocked by: #<number of part k-1>` — the
`$part_number` captured on the previous iteration — so chain-dispatch walks the
parts in order. Write `part-<k+1>.md` after part `k` is created, not before.

Then Step 6 on the parent puts a `## Split into` list of the part issues where
the `## Implementation Plan` section would go, still writes `size:l`, and clears
the readiness labels as usual. The parent is a tracking issue now, not a
dispatch target, so **also label it `needs-human`** in that same Step 6 edit:
without it the only thing stopping a dispatch is `/gh:implement`'s precondition
5 (no `## Implementation Plan` section), which costs a whole dispatch to
discover, and `scripts/autopilot.sh` does not pick up an issue carrying
`needs-human`. Step 7 lists the part URLs and says to run `/enrich` on each.

#### `size:l` under `--headless`: escalate, never split

`size:l` is a [headless escalation trigger](#headless-mode), and `--accept-low`
does not loosen it. The run still completes Step 6 in full (body with the inlined
plan, the `size:l` label, readiness labels cleared), so the human arrives at a
complete plan and only has to choose between splitting it and dispatching it as
is. At the end of Step 6, in place of the plain lock release, post the reason.

This comment is the only explanation the human gets for the escalation, so
guard the extraction the way the Step 6 label write does — an absent
`plan-size.txt` leaves all three variables empty, and a malformed one passes
the line through `sed` unchanged, giving a comment that reads `⚠️ size:size=l`:

```bash
read -r size tasks files < <(sed -E 's/^size=([sml]) tasks=([0-9]+) files=([0-9]+)$/\1 \2 \3/' plan-size.txt)
[[ "$size" =~ ^[sml]$ && "$tasks" =~ ^[0-9]+$ && "$files" =~ ^[0-9]+$ ]] \
  || { echo "plan-size.txt missing or malformed, run Step 5.6 first" >&2; exit 1; }
gh issue comment $ISSUE --body "⚠️ size:$size ($tasks tasks, $files files): split into sub-issues or dispatch by hand — headless /enrich does not split on its own."
```

Then run the escalation from [Headless mode](#headless-mode): `needs-human`
added and `enrichment-ongoing` removed in one `gh issue edit`, then the
read-back. `scripts/autopilot.sh` does not dispatch an issue that carries
`needs-human`.

### Step 6 — Update the issue body

The implementing agent should be able to work from the issue body alone — no
extra file reads to orient itself. Replace the issue body with:

1. The original description with any previous enrichment stripped — `kept-body.md`
   below (keep it — context for humans). When this is a bug issue and the
   investigation traced the defect to a merged PR, append
   `<!-- caused-by: owner/repo#N -->` on its own line to the end of `kept-body.md`, above where
   `## Acceptance Criteria` goes, so a re-run keeps it instead of stripping it —
   it is not one of the enrich-owned headings the strip cuts. Don't add a
   second line for the same cause: if `kept-body.md` already carries this
   issue's `caused-by` line, leave it as is. `/ai-stats` reads it for the
   change failure rate (#1099). **Never guess the cause**: without evidence
   leave the marker out, and don't ask for it.
2. An `## Acceptance Criteria` section with the approved AC as a `- [ ]` checklist
3. When `$QUICK` is `yes`, an `## Assumptions` section and a `## Consequences`
   section, before the implementation plan.
4. When Step 5.5 wrote `workflow-warning.md`, a `## Dispatch warning: workflow files`
   section containing its text verbatim, right before the plan — the dispatcher
   reads the body, so the warning has to live there. Keep the text as written: the
   body is inlined into the implementing agent's prompt, so the warning opens by
   addressing the operator and telling the agent to ignore it — otherwise option 1
   ("set `app-token-workflows-write: true`") reads to the agent as a task, and that
   is the one change it must never make (#469).
5. An `## Implementation Plan` section containing the **full plan content
   inlined verbatim** (not a link) — the task breakdown, file structure, TDD
   steps, and exact code to produce, exactly as written to the plan file in
   Step 4. Its **first line**, directly under the heading and before any
   elision note, is the hidden provenance marker, with the values parsed above
   substituted:

   ```markdown
   <!-- enriched-by: $ENRICHED_BY; mode: $ENRICH_MODE -->
   ```

   Write the **resolved values** (e.g. `interactive` and `full`), never the
   variable names: the shell variables do not persist to this block, so a
   copied `$ENRICHED_BY` expands to empty and leaves both values empty (`enriched-by: ; mode:`),
   which `/ai-stats` cannot read and reports as `unknown`.

   `/ai-stats` reads it to split ship rate by enrichment source (#843) — an
   autopilot plan from a hand-written one. It is overwritten on re-enrichment
   because the strip cuts the whole section. The marker is **GitHub-only**:
   `/ai-stats` reads GitHub issues, so the Forgejo and Azure DevOps Step 6
   blocks below write the plan section without it, and `--autopilot` there
   parses and resolves but is deliberately dropped.
6. A `## Spec` section with just the relative path to the spec file (linked as
   markdown) — for human/reviewer reference only; the implementing agent
   should not need it

**Never compose the new body from an unverified read.** This step prepends the
*original* description read back in Step 1, so re-fetch it explicitly right before
composing — `gh issue view $ISSUE --json body -q .body > file` can fail on a
transient network error (`dial tcp ...: i/o timeout`) while still creating an
**empty** file. Redirection exits `0`, so nothing looks wrong, and the composed body
silently loses the original description, screenshots, and notes. Editing then
destroys them: the previous body is only recoverable from the issue's edit history.

Fetch with a retry, then assert non-empty before composing:

```bash
for i in 1 2 3; do
  gh issue view $ISSUE --json body -q .body > orig-body.md 2>err.txt \
    && [ -s orig-body.md ] && break
  echo "attempt $i failed: $(cat err.txt)"
done
[ -s orig-body.md ] || { echo "could not read issue body — aborting"; exit 1; }
```

**Then strip any previous enrichment from what you just read.** On a re-run the
"original" description *is* the previous run's output — it already carries that
run's `## Acceptance Criteria`, `## Assumptions`, `## Consequences`,
`## Implementation Plan` and `## Spec`. Prepending it unfiltered is what gave
issues two AC blocks, two plans, and no way to tell which was current (#499).
The filter cuts from the first enrich-owned heading to the end of the body, so
those sections are **replaced** and everything above them is kept:

```bash
source "$HOME/.claude/scripts/lib/enrich-body.sh"
enrich_body_strip_markdown < orig-body.md > kept-body.md \
  || { echo "could not strip the previous enrichment — aborting"; exit 1; }
```

Compose from `kept-body.md`, not `orig-body.md`. **`kept-body.md` may legitimately
be empty** — an issue whose entire body was a previous enrichment has nothing of
its own above the first owned heading. That is not an error, and unlike the read
above it must not abort: the test is on the *read*, which is the step that can
fail silently.

Assert on the composed body before writing it: it starts with `kept-body.md`'s
first line, retains every `user-attachments` image reference **`kept-body.md`** had,
and contains the `## Acceptance Criteria` heading (plus `## Implementation Plan` /
`## Spec` as applicable). The assertion compares against the stripped prefix on
purpose — an image referenced only inside a previous run's sections is cut with
them, so demanding it survive would fail every re-run. Prefer `--body-file` over
`--body` — a 40 KB inlined plan does not belong on a command line.

Also assert that every plan task has its `**Files:**` line (see Step 4). This
prints the headings of tasks without one; it must print nothing:

```bash
awk '/^## Implementation Plan/{p=1} p && /^###? Task [0-9]+/{if (t && !f) print t; t=$0; f=0; next}
     p && t && /^\*\*Files:\*\*/{f=1} END{if (t && !f) print t}' <composed-body-file>
```

If it prints a task, add the line to the plan file and the composed body before
writing.

Also assert that the inlined plan carries the baseline line from Step 4. The
elision rules already keep Global Constraints verbatim (see *When the plan
does not fit* below), so an elided body passes this check too; it must print
nothing:

```bash
[[ $(sed -n '/^## Implementation Plan/,$p' <composed-body-file> \
     | grep -Ec '^- \*\*Baseline is `origin/main` at `[0-9a-f]{40}`\.\*\*') -ge 1 ]] \
  || echo "plan has no baseline line — add it (Step 4) to the plan file and the body"
```

```bash
gh issue edit $ISSUE --body-file <composed-body-file>
```

#### When the plan does not fit — GitHub caps a body at 65,536 characters

A thorough plan for a multi-task feature can exceed this on its own, before the
description and the AC are added. `gh` rejects the edit outright, so this is a hard
stop rather than a truncation you can ignore. **Check the size before composing:**

```bash
python3 -c "import io,sys;print(len(io.open(sys.argv[1],encoding='utf-8').read()))" <plan-file>
```

If the assembled body would exceed the cap, do **not** silently truncate, and do
**not** fall back to linking the whole plan — the point of Step 6 is an issue body
the implementing agent can work from alone. Instead, elide the *fewest, least
reconstructible* parts:

1. Keep, always: the goal, architecture, Global Constraints, and for every task its
   **Files**, **Interfaces**, and every step heading. This is the plan's structure
   and cannot be inferred.
2. Keep, always: **every code block under a "Write the failing test" step.** The
   plan is TDD-first, so the failing test is the specification of the task. Note
   that a naive largest-first heuristic removes exactly these, because test classes
   are usually the longest blocks in a TDD plan — this rule is what stops that.
3. Elide first, largest-first: long *mechanical* production listings — pure
   delegation, adapter boilerplate, a decorator forwarding a wide interface. These
   are reconstructible from the interface they implement.
4. Replace each elided block with a visible pointer, never a silent cut:

   ````markdown
   ```
   [ full listing in the committed plan file — see the note at the top ]
   ```
   ````

5. Put a note at the **top** of the `## Implementation Plan` section saying the body
   was elided, how large the plan is, what was kept verbatim, and linking the
   committed plan file as the source of truth.

The structural assertion above still applies to the elided body — check it before
writing, not after.

#### Write the size label

Write the size from Step 5.6 before the readiness labels go. Create the three
labels first: a repo that has never run `ensure-issue-labels.sh` lacks them, and
one missing label fails the whole edit (#455, #458). Then add this size and
remove the other two in one call, so a re-enriched issue never carries two sizes
(bridge's `sizeRank` takes the first match):

```bash
source "$HOME/.claude/scripts/lib/plan-size.sh"
source "$HOME/.claude/scripts/lib/gh-retry.sh"
size=$(sed -n 's/^size=\([sml]\) .*/\1/p' plan-size.txt)
[[ -n "$size" ]] || { echo "plan-size.txt missing or malformed, run Step 5.6 first" >&2; exit 1; }
for s in s m l; do
  gh label create "size:$s" --color "$(size_label_color "$s")" \
    --description "$(size_label_desc "$s")" 2>/dev/null || true
done
others=$(for s in s m l; do [[ "$s" == "$size" ]] || printf 'size:%s,' "$s"; done)
with_backoff gh issue edit $ISSUE --add-label "size:$size" --remove-label "${others%,}"
```

#### Clear the readiness labels and release the lock

**Also clear the readiness labels** — `needs-enrichment` and `❓ to-be-defined`
mean "not ready yet," and the issue now is. Leaving either on is a silent trap:
`/gh:implement` treats them as a hard stop regardless of what the body says.

```bash
source "$HOME/.claude/scripts/lib/gh-retry.sh"
with_backoff gh issue edit $ISSUE --remove-label needs-enrichment 2>/dev/null || true
with_backoff gh issue edit $ISSUE --remove-label "❓ to-be-defined" 2>/dev/null || true
with_backoff gh issue edit $ISSUE --remove-label enrichment-ongoing
gh issue view $ISSUE --json labels --jq '[.labels[].name] | index("enrichment-ongoing") == null'
```

Anything but `true` from the read-back means the lock is still held — that is the
"tell the user the lock is still held" case below. **No output counts as anything
but `true`**: `gh-retry.sh` sets `set -euo pipefail` at file scope, so an exhausted
`with_backoff` on the third line aborts the fence before the read-back runs. (The
first two lines end in `|| true`, so they never abort it.)

The third line releases the Step 2.5 lock — enrichment is done, so the issue is
free for another session. The lock *comment* stays as an audit trail; only the
label is removed. The readiness labels go first on purpose: the lock release can
then never be what leaves the issue in `/gh:implement`'s hard-stop state.

A headless `size:l` run (Step 5.6) does not run the third line on its own: it
posts the size reason and then releases the lock through the headless
escalation, `needs-human` and the lock removal in one edit.

`--remove-label` on a label the issue doesn't carry is a no-op, but on a label
that doesn't exist **anywhere in the repo** it errors — many repos only define
some of these conventions. So the first two run on their own lines with
`|| true`. The lock release doesn't: this run applied `enrichment-ongoing`
itself, so a non-zero exit is a real failure — tell the user the lock is still
held and has to be removed by hand, otherwise it blocks the issue for the full
24 hours.

### Step 7 — Confirm

Print:

- Issue URL
- Paths to spec and plan files
- Whether the plan had to be elided to fit the 65,536-character body cap — how many
  blocks of how many, and confirmation that no test code was cut
- If Step 5.5 flagged workflow files: the warning text, and in place of the line
  below: "Issue is enriched, but `/gh:implement $ISSUE` will stop until the
  workflow-file options above are resolved."
- The size from Step 5.6: `size:<s|m|l>` with its task and file counts
- After a split (Step 5.6): the part issue URLs, and in place of the line below:
  "Issue is split — run `/enrich` on each part."
- After a headless `size:l` escalation: in place of the line below: "Issue is
  enriched but `size:l` — escalated to `needs-human`."
- "Issue is ready — run `/gh:implement $ISSUE` to trigger the agent-workflow."

Before printing, clean up. Do not print these steps:

- Return to the `<start>` noted in Step 2.6: `git switch <start>`, or
  `git switch --detach <start>` if it was a commit. If `<start>` was
  `docs/enrich-$ISSUE` itself and the merge deleted it, stay where you are.
- Remove `<scratchpad>/enrich-$ISSUE/` if this run created it.

---

If you run into blockers (brainstorming skill not available, push fails, issue edit
rejected), find a solution and update this skill for the future.

## Forgejo

Enrich Forgejo issue #$ISSUE (strip any leading `#`) so it is ready to
implement. Everything the implementer needs must end up in the issue **body** (+ the
committed spec/plan it links to).

### Forgejo access

Target the homelab Forgejo (`git.home.freaxnx01.ch`) via **`tea`** (login
`git-home`):

```bash
url=$(git remote get-url origin); url=${url%.git}
repo=$(echo "$url" | sed -E 's#.*[:/]([^/]+/[^/]+)$#\1#')
```

### Step 1 — Read the issue

```bash
tea issues $ISSUE --login git-home
tea api --login git-home "repos/$repo/issues/$ISSUE/comments"
```

If the issue is closed or `parked`, stop and say so.

### Step 1.5 — Check for an existing enrichment lock

If the issue carries the `enrichment-ongoing` label, another session may already be
enriching it. Scan the comments already fetched in Step 1 for the most recent line
matching:

```text
🔒 Enrichment lock (re-)acquired at <timestamp>
```

Compute its age against the current UTC time:

```bash
date -u +%Y-%m-%dT%H:%M:%SZ
```

- No `enrichment-ongoing` label → continue to Step 2.
- Label present, a matching comment found, age < 24 hours → **stop**. Tell the user
  the issue is already being enriched (show the age) and end the command — do not
  run Step 2 or start brainstorming.
- Label present, age ≥ 24 hours, **or** no matching comment found (treat unknown age
  as stale) → tell the user the lock looks abandoned (show age and the 24h
  threshold) and ask whether to take over.
  - No → stop.
  - Yes → continue to Step 2; Step 2.5 will re-acquire the lock and note the
    takeover.

Remember which lock comments you saw here — Step 2.5's race re-check needs to tell
them apart from ones posted after this point.

### Step 2 — Assess readiness

Judge whether the issue already has all three:

- **Acceptance criteria** — concrete, testable conditions
- **Scope / spec** — what to build, enough to start without guessing
- **No blocking unknowns** — no open design questions or TBDs the implementer can't
  resolve from the codebase

If it's already complete, tell me and suggest running `/work <issue-number>` directly (where `<issue-number>` is the parsed issue number).
Stop here.

### Step 2.5 — Acquire the enrichment lock

Before starting brainstorming — the expensive shared resource two sessions could
collide on — claim the lock so a second session can detect this one. Make sure the
label exists first:

```bash
tea labels create --login git-home --name enrichment-ongoing --color "#fbca04" \
  --description "Another /enrich session is actively enriching this issue — do not start a second one" \
  2>/dev/null || true
```

**Post the timestamp comment before applying the label.** The label is what Step 1.5
keys on and the comment is what gives it an age, so a label without a matching
comment reads as "unknown age → stale" and invites a takeover — exactly the
detection this is meant to provide. Fresh acquisition (Step 1.5 found no lock):

```bash
tea api --login git-home -X POST "repos/$repo/issues/$ISSUE/comments" \
  -f body="🔒 Enrichment lock acquired at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
```

Takeover of a stale lock (Step 1.5 found one and the user agreed to take over —
substitute the actual age you showed the user for `<Xh>`):

```bash
tea api --login git-home -X POST "repos/$repo/issues/$ISSUE/comments" \
  -f body="🔒 Enrichment lock re-acquired at $(date -u +%Y-%m-%dT%H:%M:%SZ) (previous lock stale, <Xh> old)"
```

Note the exact timestamp you posted — the re-check below compares against it. Then
apply the label. `tea` has no per-issue label add/remove subcommand, so read the
current labels and PUT back the set with `enrichment-ongoing` added (the same
pattern Step 6 uses to remove labels) — guarding the read, because if it fails or
comes back empty, `locked` ends up empty and the `PUT` wipes **every** label on
the issue:

```bash
current=$(tea api --login git-home "repos/$repo/issues/$ISSUE" | jq -r '[.labels[].name]')
[[ -n "$current" && "$current" != "null" ]] || { echo "failed to read current labels, aborting" >&2; exit 1; }
locked=$(echo "$current" | jq -c '. + ["enrichment-ongoing"] | unique')
tea api --login git-home -X PUT "repos/$repo/issues/$ISSUE/labels" -f labels="$locked" >/dev/null
```

**Then re-check for a competitor.** Step 1.5 and this step are not atomic — Step 2's
readiness assessment (and, on the takeover path, a user prompt) sits between them,
so a second session can have passed Step 1.5 and acquired in that gap. Both sessions
would otherwise brainstorm the same issue. Re-fetch the comments:

```bash
tea api --login git-home "repos/$repo/issues/$ISSUE/comments"
```

Look for a `🔒 Enrichment lock (re-)acquired` comment that is **not** the one you
just posted and was **not** already present in Step 1.5. If one exists and its
timestamp is **earlier** than yours (same second → lowest comment `id` wins), you
lost the race. Stand down:

```bash
tea api --login git-home -X POST "repos/$repo/issues/$ISSUE/comments" \
  -f body="🔓 Enrichment lock released at $(date -u +%Y-%m-%dT%H:%M:%SZ) (lost race to the lock acquired at <winner timestamp>)"
```

Leave the `enrichment-ongoing` label in place — it's a single boolean the winning
session now depends on, so removing it would unlock an issue that is actively being
enriched. Tell me another session won the race, and end the command without
brainstorming.

Otherwise the lock is yours — continue to Step 3.

**Releasing early.** From here the lock is held until Step 6 clears it. If the
command stops before reaching Step 6 for any reason I drive — declining
brainstorming's approval gate in Step 3, or the push verification failing in
Step 5 — release the lock before ending:

```bash
current=$(tea api --login git-home "repos/$repo/issues/$ISSUE" | jq -r '[.labels[].name]')
[[ -n "$current" && "$current" != "null" ]] || { echo "failed to read current labels, aborting" >&2; exit 1; }
kept=$(echo "$current" | jq -c '[.[] | select(. != "enrichment-ongoing")]')
tea api --login git-home -X PUT "repos/$repo/issues/$ISSUE/labels" -f labels="$kept" >/dev/null
```

If either command fails, tell me the lock is still held and has to be removed by
hand — otherwise it blocks the issue for the full 24 hours.

### Step 3 — Brainstorm spec

Invoke **superpowers:brainstorming** with the issue as context. The goal is a
validated spec saved to a **tracked** specs dir (see *Choosing a tracked path*) and
committed. Follow the brainstorming skill end-to-end (clarifying questions,
approaches, design sections, spec self-review, user approval gate).

**If `$QUICK` is `yes`:** run brainstorming under the rules in
[Quick mode](#quick-mode) above. Suppress the clarifying questions and the user
approval gate — treat the spec as approved the moment brainstorming's own
self-review passes. Carry the assumptions and consequences forward to Step 6.

Follow [Cost rules](#cost-rules): no dry runs where the issue already pins the problem down.

### Step 4 — Write implementation plan

After brainstorming exits, invoke **superpowers:writing-plans** to produce the full
task-by-task plan in a tracked plans dir and commit it.

**Every task carries a `**Files:**` line — the pipeline grades the PR against it.**
Directly under each `### Task N` heading, write one line naming the files the task
changes, as backticked paths: ``**Files:** `game.js`, `tests/test_x.py` ``. A task
that changes nothing (a verification, a render check, a hand-off) says so:
`**Files:** none (verification only)`. The merge gate's plan-coverage check
(`scripts/check-plan-coverage.sh`) reads only these lines: a task with no `**Files:**`
line, or one that names files only in its step prose, makes the whole plan
`unverifiable`, and the AI-merge job then never runs — the PR goes green and sits
unmerged (game-rhyflitzer, night run 2026-12-07: 11 of 55 ready plans). Tell
writing-plans this rule explicitly.

**The plan records the commit it was written against.** A plan can sit queued
for hours before a runner picks it up, and in that window code it targets can
change underneath it — the implementation contract tells the agent to trust
the plan's line numbers and diffs rather than re-read files, so a stale plan
is followed verbatim (#274). Resolve the baseline before invoking
writing-plans:

```bash
git fetch origin && git merge-base HEAD origin/main
```

Not `HEAD`: it carries this run's own spec commit from Step 3, which has not
been pushed yet. Not the commit that will add the plan file itself: a file
cannot contain the SHA of the commit that creates it. Open the plan's
`## Global Constraints` section with this line, substituting the resolved SHA
for `<sha>` and, for `<specs-dir>`/`<plans-dir>`, the dirs resolved per
*Picking `<specs-dir>` / `<plans-dir>`* under GitHub Step 4 above:

```markdown
- **Baseline is `origin/main` at `<sha>`.** Before implementing, check the plan
  still applies: `git fetch --unshallow 2>/dev/null; git log --oneline <sha>..origin/main -- . ':!<specs-dir>' ':!<plans-dir>'`
  — the implementing checkout is shallow (`fetch-depth: 1`), so unshallow first
  or `<sha>` is absent and `git log` fails with `fatal: bad object` instead of
  running; empty output after that means nothing outside the enrichment docs
  has changed since the plan was written, otherwise re-read the files the
  listed commits touch.
```

The specs/plans dirs are excluded because Step 5 always lands this run's own
spec/plan commit after the baseline, which would otherwise make the drift
check non-empty on every plan ever written. Tell writing-plans the baseline rule explicitly.

**Do not stop at writing-plans' own handoff prompt — don't even print it.**
That skill ends by asking "Subagent-Driven or Inline Execution?"; that is
writing-plans' generic ending, not the end of `/enrich`. `/enrich`'s own
execution model is neither of those — the plan goes into the issue body and
gets dispatched via the `ai-implement` label (Step 6), not run locally. So
suppress that question entirely: don't ask it, don't wait for an answer, don't
execute the plan. Treat the plan as written the moment writing-plans exits,
and continue straight to Step 5 — pushing the files and writing the plan into
the issue body is still required, always.

### Step 5 — Push to remote

Commit and push both the spec and plan before touching the issue body — the body
references these files by path:

```bash
git push
```

Verify the push succeeded before proceeding.

### Step 6 — Update the issue body

**Never compose the new body from an unverified read.** `bodyfile.md` prepends the
*original* description read back in Step 1, so re-fetch it explicitly right before
composing — a transient network error can leave the fetch command exit non-zero
while a shell redirect still creates an **empty** file, silently losing the
original description, screenshots, and notes once the PATCH goes through. Recovery
afterward is only possible from the issue's edit history.

Fetch with a retry, then assert non-empty before composing:

```bash
for i in 1 2 3; do
  tea api --login git-home "repos/$repo/issues/$ISSUE" | jq -r '.body' > orig-body.md \
    && [ -s orig-body.md ] && break
  echo "attempt $i failed"
done
[ -s orig-body.md ] || { echo "could not read issue body — aborting"; exit 1; }
```

**Then strip any previous enrichment from what you just read**, exactly as in the
GitHub Step 6 above — on a re-run the "original" already holds that run's
`## Acceptance Criteria`, `## Assumptions`, `## Consequences` and
`## Spec & Implementation Plan`, and prepending it unfiltered appends a second
copy of each (#499):

```bash
source "$HOME/.claude/scripts/lib/enrich-body.sh"
enrich_body_strip_markdown < orig-body.md > kept-body.md \
  || { echo "could not strip the previous enrichment — aborting"; exit 1; }
```

Compose `bodyfile.md` from `kept-body.md`, not `orig-body.md`. An empty
`kept-body.md` is legitimate — the issue had no description of its own above the
first owned heading.

Assert on the composed `bodyfile.md` before writing it: it starts with
`kept-body.md`'s first line, retains every image/attachment reference
`kept-body.md` had, and contains the `## Acceptance Criteria` heading (plus
`## Spec & Implementation Plan` as applicable).

Replace the issue body via API PATCH — use the **typed** field `-F` so it reads the
file (`-f` would store the literal string `@bodyfile.md`; `tea issues edit` has no
body flag):

```bash
tea api -X PATCH "repos/$repo/issues/$ISSUE" -F body=@bodyfile.md
```

The new body has:

1. The original description with any previous enrichment stripped — `kept-body.md`
   above (keep it — context for humans)
2. An `## Acceptance Criteria` section with the approved AC as a `- [ ]` checklist
3. When `$QUICK` is `yes`, an `## Assumptions` section and a `## Consequences`
   section, before the plan references.
4. A `## Spec & Implementation Plan` section with relative paths to the spec and plan
   files (linked as markdown) plus: *"Read the plan before writing any code — it
   contains the full task breakdown, file structure, TDD steps, and exact code to
   produce."*

**Also clear the readiness labels** — `needs-enrichment` and `❓ to-be-defined` mean
"not ready yet," and the issue now is. `tea` has no per-issue label add/remove
subcommand (`tea labels` only manages repo-level label *definitions*), so read the
issue's current labels and PUT back the set with those names — plus the
`enrichment-ongoing` lock — filtered out:

```bash
current=$(tea api --login git-home "repos/$repo/issues/$ISSUE" | jq -r '[.labels[].name]')
[[ -n "$current" && "$current" != "null" ]] || { echo "failed to read current labels, aborting" >&2; exit 1; }
kept=$(echo "$current" | jq -c '[.[] | select(. != "needs-enrichment" and . != "❓ to-be-defined" and . != "enrichment-ongoing")]')
tea api --login git-home -X PUT "repos/$repo/issues/$ISSUE/labels" -f labels="$kept" >/dev/null
```

The guard on the read matters here too: an empty `current` would PUT an empty set
and wipe **every** label on the issue, `ai-implement` included.

`enrichment-ongoing` goes with them — enrichment is done, so the Step 2.5 lock is
released here. All three clear in one write, so a failure can't release the lock
while leaving a readiness label on. The lock comment posted in Step 2.5 is left
in place as an audit trail; only the label is removed. If the write fails, say so
— the lock is still held and has to be removed by hand.

(This is best-effort against Forgejo's labels API, which has had both name- and
ID-keyed variants across versions — if the `PUT` errors, check `tea api
--login git-home "repos/$repo/issues/$ISSUE/labels"` for the shape this
instance expects and fix this step for the future.)

### Step 7 — Confirm

Print the issue URL, the spec and plan paths, and: *"Issue is ready — run
`/work $ISSUE` to implement it locally."*

> When the self-hosted **Forgejo Actions** agent-workflow exists (future tier), this
> final pointer becomes "apply the `ai-implement` label / run `/fj:implement`" to
> trigger the runner instead — update this step then.

### Choosing a tracked path

A spec/plan is only useful if it's **committed and not git-ignored**. Pick an
existing tracked specs/plans dir; never write to a path that `git check-ignore -q
<path>` reports as ignored — fall back to `docs/ai-notes/{specs,plans}`. Confirm with
`git ls-files` that the committed file is tracked before the push step relies on it.

---

If you run into blockers (brainstorming/writing-plans unavailable, push auth fails,
the issue-body PATCH is rejected, ignored docs dir), find a solution and update this
command for the future.

## One-way door

In quick-mode, a [one-way door](../docs/glossary.md#one-way-door) is a design decision the agent refuses to make alone — irreversible operations (deleting data, running migrations), anything touching credentials or secrets, anything that spends money (rate limits, API calls with costs), or anything changing a public interface others depend on. When quick-mode hits a one-way door, it stops and asks the user to decide, even if the flag is `--quick`. Record the unanswered decision as a Blocked item in the Assumptions block (prefixed with ⛔ or similar) so the human review phase can resolve it before implementation.

In **headless** mode there is no user to ask: the door is recorded as a ⛔
Blocked item and the issue is handed over with `needs-human`. See
[Headless mode](#headless-mode).

## Azure DevOps

The write path works. A work item's `System.Description` is either a
**Markdown** field (items `/new` and the migration create) or an **HTML** field
(older items). A Markdown item gets `/enrich`'s GitHub-shaped body with the plan
inlined (ADR-025). An HTML item keeps criteria and pointers, not the plan
(ADR-017, which ADR-025 amends for Markdown items only).

```bash
source "$HOME/.claude/scripts/lib/detect-forge.sh"
source "$HOME/.claude/scripts/lib/azdo.sh"
resolve_azdo_context || { echo "not an Azure DevOps remote"; exit 1; }
```

**Detect an existing lock** before acquiring. The tag is the boolean to key on,
not the comment: release (below) clears the tag but keeps the lock comment as an
audit trail, so a detector keyed on the comment alone would find a "held" lock on
every previously-enriched item forever. Check the tag first:

```bash
azdo_fields "$ISSUE"
```

This emits one JSON object with a `tags` field, a semicolon-space-separated
string — match `enrichment-ongoing` as a whole tag, not a substring. **If the
command exits non-zero or prints nothing, stop** — an empty read is not "no tag" (the same
rule `_azdo_edit_tags` applies before writing), and proceeding risks acquiring
against a work item this project can't actually see.

- Tag absent → continue to **Acquire the lock** below.
- Tag present → only now scan `azdo_comments "$ISSUE"` (which strips the HTML the API
  returns) for the most recent line matching the same pattern the GitHub section
  keys on:

  ```text
  🔒 Enrichment lock (re-)acquired at <timestamp>
  ```

  Compute its age against `date -u +%Y-%m-%dT%H:%M:%SZ`. The 24-hour staleness
  rule is the GitHub section's, unchanged — the tie-break on a same-second
  acquisition does not apply here, since there is no race re-check below to
  need one:
  - A matching comment found, age < 24 hours → **stop**. Tell the user the item
    is already being enriched (show the age) and end the command.
  - Age ≥ 24 hours, or no matching comment found (treat unknown age as stale) →
    tell the user the lock looks abandoned and ask whether to take over.
    - No → stop.
    - Yes → continue to **Acquire the lock**, which will note the takeover.

The `🔒` marker round-trips faithfully through `azdo_comment` / `azdo_comments`
(verified live 2026-10-08), so no ASCII fallback is needed — but only through
that pair: the service stores the marker as the HTML entity `&#128274;` rather
than raw `U+1F512`, and `azdo_comments` unescapes it on the way back. A reader
that scans `azdo_comments` output matches the plain marker above; one that
greps the raw comments API matches nothing.

**Acquire the lock** before brainstorming, mirroring the GitHub steps: the
timestamped comment first, so the tag always has an age, then the tag. Fresh
acquisition:

```bash
azdo_comment "$ISSUE" "🔒 Enrichment lock acquired at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
azdo_add_tag "$ISSUE" enrichment-ongoing
```

Takeover of a stale lock (substitute the actual age for `<Xh>`):

```bash
azdo_comment "$ISSUE" "🔒 Enrichment lock re-acquired at $(date -u +%Y-%m-%dT%H:%M:%SZ) (previous lock stale, <Xh> old)"
azdo_add_tag "$ISSUE" enrichment-ongoing
```

**There is no race re-check here**, unlike the GitHub section's Step 2.5: two
sessions can both pass detection before either tags the item, and nothing in
this section re-verifies after acquiring — treat the window between detect and
acquire as unprotected.

`azdo_add_tag` and `azdo_remove_tag` guard their write with the revision they
just read, so exit 64 means someone edited the item between that read and this
call. The library never retries internally — what the caller does next
depends on which one it is:

- **Acquiring the lock** (`azdo_add_tag` above): stop and report it — re-run
  the detect step rather than retrying the same call. Two sessions racing to
  acquire is exactly the unprotected window called out above; only a fresh
  detect can tell whether the other session now holds the lock.
- **Releasing the lock** (`azdo_remove_tag`, both at the format-read failure
  below and at the end of the run): retry instead of stopping. Removing a tag
  is idempotent, so re-read the tags and remove again, bounded, the way
  `scripts/azdo-tag-guard.sh`'s own tag-removal loop does (read latest rev,
  attempt the guarded remove, retry on 64, give up after a few attempts).
  Treating a release's exit 64 as fatal leaves `enrichment-ongoing` on the
  item with no way to clear it short of a human, blocking every later
  enrichment run.

**Write the description** once the spec and plan are committed and pushed.
First read the item's description format. A failed read stops the run and
releases the lock — never fall through to the HTML path:

```bash
fmt="$(azdo_description_format "$ISSUE")" || {
  rc=64
  for _ in 1 2 3; do
    rc=0; azdo_remove_tag "$ISSUE" enrichment-ongoing >/dev/null || rc=$?
    [[ $rc -eq 64 ]] || break
  done
  [[ $rc -eq 0 ]] || echo "could not release the enrichment lock — it may still be held and has to be removed by hand"
  echo "format read failed — not writing"; exit 1
}
```

If the read fails, stop here: do not guess HTML, because writing HTML into a
Markdown item stores it as raw text and the format cannot be patched back.

**Markdown item** (`fmt` is `markdown`). Compose the body exactly as the GitHub
section's Step 6 does — the original description, then these headings, in this
order — and write it verbatim:

- `## Acceptance Criteria`
- `## Implementation Plan`, holding the full plan verbatim
- `## Spec`, a link to the committed spec

```bash
row="$(azdo_description_row "$ISSUE")" || { echo "read failed — not writing"; exit 1; }
orig="$(printf '%s' "$row" | python3 -c 'import sys,json; sys.stdout.write(json.load(sys.stdin)["description"])')"
rev="$(printf '%s' "$row" | python3 -c 'import sys,json; print(json.load(sys.stdin)["rev"])')"
# Build "$BODY_FILE" from "$orig" plus the three sections above, then:
azdo_set_markdown_description "$ISSUE" "$BODY_FILE" "$rev"
```

`$rev` is read together with `$orig`, before composing the body, and passed as
`azdo_set_markdown_description`'s expected-rev — covering the whole
read-compose-write window, not just the write itself, the same way the HTML
branch below does. Exit 64 means someone edited the item after that read.
Stop and report it — re-read and re-compose; never retry the same body. If you
stop, release the enrichment lock with the bounded release loop shown below.

`azdo_set_markdown_description` prints the stored description; assert that the
read-back contains all three headings. Azure DevOps long-text fields hold far
more than GitHub's 65,536 characters, so no elision is needed below 1,000,000
characters. Above that, stop and say so.

**HTML item.** The work item gets the original description, then the acceptance
criteria, then pointers — not the inlined plan:

```bash
row="$(azdo_description_row "$ISSUE")" || { echo "read failed — not writing"; exit 1; }
orig="$(printf '%s' "$row" | python3 -c 'import sys,json; sys.stdout.write(json.load(sys.stdin)["description"])')"
rev="$(printf '%s' "$row" | python3 -c 'import sys,json; print(json.load(sys.stdin)["rev"])')"
source "$HOME/.claude/scripts/lib/enrich-body.sh"
orig="$(printf '%s' "$orig" | enrich_body_strip_html)" || { echo "strip failed — not writing"; exit 1; }
ac=$(printf '%s\n' "$AC_TEXT" | python3 -c '
import html, re, sys
for line in sys.stdin:
    line = re.sub(r"^\s*(?:[-*]\s*)?(?:\[[ xX]\]\s*)?", "", line.strip())
    if line:
        print("<li>%s</li>" % html.escape(line))')
spec_path="$(printf '%s' "$SPEC_PATH" | azdo_html_escape)"
plan_path="$(printf '%s' "$PLAN_PATH" | azdo_html_escape)"
azdo_set_description "$ISSUE" "$orig<h2>Acceptance Criteria</h2><ul>$ac</ul>
<h2>Spec &amp; Plan</h2><ul><li><code>$spec_path</code></li>
<li><code>$plan_path</code></li></ul>
<p>Read the plan before writing any code.</p>" "$rev"
```

Every value this command adds is HTML-escaped before it lands in the markup —
the paths through `azdo_html_escape`, each acceptance criterion through
`html.escape` in the snippet above. `$orig` is not escaped, deliberately: it is
already-stored HTML, and escaping it again would corrupt it. An unescaped `<`
or `&` in a value this command adds still breaks the stored markup. Assert the
read-back contains the heading and both paths rather than comparing bytes:
Azure DevOps sanitizes stored HTML.

`$rev` is read together with `$orig`, before composing the body, and passed as
`azdo_set_description`'s expected-rev — covering the whole read-compose-write
window above, not just the write itself. Exit 64 means someone edited the item
after that read (even a comment counts: it bumps `rev`). Stop and report it —
re-read and re-compose; never retry the same body. If you stop, release the
enrichment lock with the bounded release loop shown below.

`enrich_body_strip_html` is what keeps a re-run from appending a second
`<h2>Acceptance Criteria</h2>` below the first — on a re-run `$orig` *is* the
previous run's output. It cuts at the first enrich-owned `<h2>`, matched on
normalised text (inner tags stripped, unescaped, whitespace collapsed,
case-insensitive) rather than literally, because the service rewrites stored
markup and the `<h2>` read back is not necessarily the one written. This is the
same replacement the GitHub and Forgejo Step 6 blocks do, as #499 requires.

**The read and the strip are deliberately separate statements.** Piping
`azdo_description_row` straight into the filter would make the result take the
*filter's* exit status, so a failed read would yield an empty `$orig` with
status 0 — and the write would then replace the stored description with nothing
but the new sections. The guard on the read exists for exactly that; keep the
read, its guard, and the guarded strip as separate statements rather than one
pipeline. The strip applies to `$orig` only: `$rev` stays the one from the same
`azdo_description_row` read, so the expected-rev still covers the content the
strip's output was composed from.

**Release the lock.** Retry on a revision conflict rather than giving up, per
the guidance above:

```bash
rc=64
for _ in 1 2 3; do
  rc=0; azdo_remove_tag "$ISSUE" enrichment-ongoing >/dev/null || rc=$?
  [[ $rc -eq 64 ]] || break
done
[[ $rc -eq 0 ]] || { echo "could not release the enrichment lock"; exit 1; }
```

The lock comment stays as an audit trail. There is no readiness tag to clear —
on this forge the dispatch trigger is the `ai-implement` tag and nothing reads a
readiness tag, so `/new` never applies one (ADR-017).

**Do not apply `ai-implement`, and do not claim the item was dispatched.**
Where the Azure Pipeline is installed an enriched item is dispatchable
(ADR-017, amended 2026-11-02): report the paths, say the user can tag it
`ai-implement` to dispatch it, and stop.

## Unknown host

Report the detected host and that it matched no authed GitHub or Forgejo login
and none of the Azure DevOps host forms; point at `gh auth login` /
`tea login add` / `az devops login`. Don't guess a forge.
