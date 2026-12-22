---
description: Validate issue readiness, then label it ai-implement so the agent-workflow picks it up and opens a draft PR
argument-hint: <issue number>
---

Hand issue #$ARGUMENTS to the **agent-workflow** by applying the `ai-implement` label.
Strip any leading `#` from the argument.

The pipeline trigger: `issues: labeled` → `agent.yml` in the current repo fires →
Claude Code implements the issue on a new branch and opens a draft PR.

## Preconditions — check before labeling

1. **Issue is open and not parked** — `gh issue view <N> --json state,labels`; stop if
   closed or carrying `parked`.
2. **Not already queued** — if `ai-implement` is already on the issue, say so and stop
   (avoid double-triggering).
3. **Pipeline is wired up** — `.github/workflows/agent.yml` must exist in the repo;
   if it doesn't, tell the user to wire up the consumer stub first (see
   `docs/CONSUMER-SETUP.md` §1 in `agent-workflow`), then stop. Note
   `/sync-ai-instructions` does **not** create this file — it syncs instruction
   files only, and carries no workflow template.
   A legacy `claude.yml` stub also counts as wired up, but warn that it should be
   renamed: retry-on-rate-limit and chain-dispatch redispatch `agent.yml` by
   default and the retry target is not consumer-overridable, so the initial run
   works while retries silently 404.
4. **Issue is ready for an agent** — read the full issue body and comments with
   `gh issue view <N> --comments`, then judge whether an AI agent has enough to
   implement it without guessing. A ready issue has **all three**:
   - **Acceptance criteria** — concrete, testable conditions ("given X, when Y, then Z";
     or a checklist of behaviours). Vague goals ("make it better") don't count.
   - **Scope / spec** — what to build: endpoints, data model, UI behaviour, or a
     concise implementation plan. The agent must be able to start without asking
     clarifying questions.
   - **No blocking unknowns** — no open design questions, unresolved dependencies, or
     "TBD" placeholders that the agent cannot resolve from the codebase alone.

   If any of the three is missing, **stop** — do not label. Tell the user specifically
   what's missing and suggest they add it to the issue body before re-running.
   If it carries `needs-enrichment` or `❓ to-be-defined`, treat that as a hard stop
   (don't just warn — the label signals the issue is not ready).

5. **Issue body has an `## Implementation Plan` section** — a mechanical check, not a
   judgment call:

   ```bash
   gh issue view <N> --repo <owner/repo> --json body --jq .body \
     | grep -qi '^## Implementation Plan' && echo ready || echo "NO PLAN"
   ```

   If it prints `NO PLAN`, **stop** — do not label. Tell the user the issue was never
   enriched and to run `/enrich <N>` first.

   Then count the plan's task headings, with the same regex `classify-turns.sh` uses:

   ```bash
   gh issue view <N> --repo <owner/repo> --json body --jq .body \
     | grep -cE '^#{2,3} Task [0-9]+' || true
   ```

   If it prints `0`, **stop** — do not label. The plan section exists but holds no
   `## Task N` / `### Task N` headings (usually a heading-level slip, e.g. `# Task N`
   or `#### Task N`). Tell the user to fix the heading levels or re-run
   `/enrich <N>`. Dispatching anyway buys a run sized blind at
   `UNPLANNED_MAX_TURNS`, and — since there is no task to carry a `**Files:**` line —
   a plan `check-plan-coverage.sh` calls `unverifiable`, so the AI-merge job never
   runs and the PR sits unmerged.

   This is a hard stop even when precondition 4 passed, because a readable proposal
   plus acceptance criteria is *not* the same thing as a plan, and the pipeline reads
   that exact heading twice:
   - `classify-turns.sh` sizes the turn budget from the `## Task N` / `### Task N`
     headings under it. No section — or a section with no countable headings — means
     no size estimate, and the run falls back to `UNPLANNED_MAX_TURNS`: a blind
     guess, not a measurement.
   - The agent gets no task decomposition, so it spends its budget rediscovering the
     decomposition `/enrich` would have written down.

   #260 and #262 both cleared precondition 4 on the strength of an `## Acceptance
   criteria` section, were labeled with no plan, and each burned its full turn budget
   without opening a PR — $4.62 of compute for nothing. If you deliberately want to
   dispatch a genuinely trivial issue without enriching it, say so explicitly and
   apply a `turns:50` label alongside `ai-implement` to keep the budget honest.

6. **Plan does not write workflow files** — see *Workflow-file guard* below. A hard
   stop unless the stub already sets `app-token-workflows-write: true`.

## Workflow-file guard — check before labeling (#664)

A plan that creates or edits `.github/workflows/` files cannot be pushed by the
implement run with the default App token: it carries no `workflows` permission
unless the consumer set `app-token-workflows-write: true` (by design, #469 — this
command never widens it). The run does the work, the push is rejected, and the PR
lands incomplete (#646). So this is a **stop**, not a warning: do not apply
`ai-implement`, and name both ways forward.

Scan the file lists of the issue's `## Implementation Plan` section (plan prose, `Test:` lines and example code
blocks do not count), then look at the repo's `agent.yml` stub. `<N>` and `<owner/repo>` are the issue and repo; the stub is read
from the local checkout only when that checkout *is* `<owner/repo>`, otherwise through the contents API:

```bash
source "$HOME/.claude/scripts/lib/plan-workflows.sh"

for attempt in 1 2 3; do
  gh issue view <N> --repo <owner/repo> --json body --jq .body > issue-body.md 2>err.txt \
    && [[ -s issue-body.md ]] && break
  echo "attempt $attempt failed: $(cat err.txt)"
done
[[ -s issue-body.md ]] || { echo "STOP: could not read issue #<N> — not labelling"; exit 1; }

mapfile -t workflow_paths < <(plan_section < issue-body.md | plan_workflow_paths)
if (( ${#workflow_paths[@]} > 0 )); then
  origin=$(git config --get remote.origin.url 2>/dev/null || true)
  origin=${origin%.git}; origin=${origin#*github.com}; origin=${origin#[:/]}
  stub=""
  [[ "$origin" == "<owner/repo>" ]] && stub=$(cat .github/workflows/agent.yml 2>/dev/null || true)
  [[ -n "$stub" ]] || stub=$(gh api repos/<owner/repo>/contents/.github/workflows/agent.yml --jq .content | base64 -d 2>/dev/null || true)
  if printf '%s\n' "$stub" | agent_yml_sets_workflows_write; then
    echo "note: plan edits workflow files and agent.yml sets app-token-workflows-write: true — the pipeline App must also hold the Workflows permission (docs/PIPELINE-APP-SETUP.md)"
  else
    workflow_stop_implement "${workflow_paths[@]}"
  fi
fi
```

Two reads this guard must not get wrong, because both fail towards dispatching:

- **The body read fails closed.** `gh issue view` can fail on a transient network
  error (`dial tcp ...: i/o timeout`) while the redirection still exits `0` and
  leaves an **empty** file. Unretried and unasserted, the guard then finds zero
  paths on every plan, prints nothing, and the command goes on to post the
  contract and label — the wasted dispatch the guard exists to prevent. Hence the
  retry and the `-s` assertion (the same trap `/enrich` Step 6 documents).
- **The local checkout is only trusted when it is the right repo.** This command
  takes any `<owner/repo>`, so a `cat` of the cwd's `agent.yml` can read a
  *different* repo's stub — and a cwd that opted in would silence the stop for a
  target repo that did not. Hence the `origin` check before the `cat`, with the
  contents API as the fallback; if neither read works the stub counts as not
  opted in (A6). Read the remote with `git config --get remote.origin.url`, not
  `git remote get-url`: the latter applies `url.*.insteadOf`, so a rewritten
  remote would stop matching `<owner/repo>` and the local stub would never be
  read on a machine that configures one.

If the output starts with `STOP:`, print it as the final output and **end the
command** — no contract comment, no label. Once the option is taken (the input set
in the stub, or the plan re-edited and the body updated), re-run `/gh:implement`.
If the output is the `note:` line, pass it on in the report and continue.

## Post the implementation contract

Read `~/.claude/commands/gh/implementation-contract.md` and follow it: apply its
ordered detection rule to this issue, pick **one** variant, and post that variant
as an issue comment with `<N>` replaced by the actual issue number.

That file is the single source of truth for both the rule and the two contract
bodies — do not restate either here.

Before posting, print one line naming the variant chosen and the rule that selected
it, e.g. `contract: docs-only (rule 1 — AC says "no test is added or changed")`, so
the operator can correct it before the agent picks the issue up.

**On a re-dispatch, check the contract is not stale before relying on it.** The
contract is a comment, and re-applying `ai-implement` does not re-post it — the
agent reads whatever comment is already there, however old. When
`implementation-contract.md` has changed since it was posted, the run silently
follows superseded instructions.

So before labelling, look for an existing contract comment on the issue:

- **None** → post the chosen variant, as above.
- **One that matches the variant you would post now** → leave it; say so and move on.
- **One that differs** → post the current variant as a new comment, opening it with
  one line naming what it supersedes and why, e.g.
  `> **Superseding the contract posted at <timestamp>.** It told you to commit but
  never to push, so a truncated run lost everything.` Do not edit or delete the old
  comment — the issue's history is how an operator reconstructs which instructions a
  given run actually followed.

This is not hypothetical. `flowhub#20` was dispatched three times against a contract
posted before the push-per-task fix landed. The third run implemented six of seven
tasks, committed each one exactly as that stale contract asked, pushed none of them,
and produced nothing — the fix had been merged hours earlier and the issue never saw it.

## Apply the label(s)

Ensure the `ai-implement` label exists in the repo (create it if absent — color `#0075ca`,
description "Trigger: agent-workflow Claude implementation"):

```bash
gh label create ai-implement --color "0075ca" --description "Trigger: agent-workflow Claude implementation" --force
```

**Check whether the repo's `agent.yml` wires the AI-review / human-merge flow**
(`grep -qE "(ai-review-human-merge|pre-preview): true" .github/workflows/agent.yml`
if checked out locally, or
`gh api repos/<owner>/<repo>/contents/.github/workflows/agent.yml --jq '.content' | base64 -d`
otherwise — match either spelling, since `pre-preview` is deprecated but still
honoured until v3). If it does, also apply `ai-review-human-merge` so the pipeline's
own agent review (ADR-004, named by ADR-009) runs automatically after the draft PR
opens.

**Apply the trigger label in its own call, never combined with the review label.**
`gh issue edit` is atomic across `--add-label` flags: if any named label does not exist
in the repo, the whole call fails and **neither** label is applied — so a missing review
label silently prevents the run from ever starting:

```text
$ gh issue edit 307 --add-label ai-implement --add-label ai-review-human-merge
failed to update 1 issue
$ gh issue view 307 --json labels --jq '[.labels[].name]'
[]
```

That is a **bootstrap deadlock**, because `ai-review-human-merge` is created by
`ensure-issue-labels.sh`, which the pipeline runs *inside* the implement job. On a
consumer onboarded before ADR-009 the label only comes into existence once a run has
started — and the run cannot start, because applying the label is what fails. Note the
error names neither the label nor the reason.

**Apply the host's billing label before the trigger (#824).** A host that sets
`billing=team` or `billing=personal` in `~/.config/agent-workflow/host.conf` bills its
dispatches to that Claude subscription: the pipeline picks the OAuth secret from the
issue's `billing:team` / `billing:personal` label when the run starts, so the label has
to be on the issue **before** `ai-implement` lands. Resolve it in a subshell — the
helper sets strict mode, which must not leak into this shell:

```bash
lib="$HOME/.claude/scripts/lib/host-billing.sh"
conf="${AGENT_WORKFLOW_HOST_CONF:-$HOME/.config/agent-workflow/host.conf}"
if [ ! -f "$lib" ]; then
  [ -f "$conf" ] && echo "lib-missing" || echo "no-host-config"
else
  billing=$(bash -c 'source "$1" && host_billing_label' _ "$lib"); rc=$?
  other=$(bash -c 'source "$1" && host_billing_other_label' _ "$lib")
  echo "rc=$rc billing=$billing other=$other"
fi
```

- **`no-host-config`** (helper not installed and no host.conf) → skip this step, no label;
  the run uses the repo's default token.
- **`lib-missing`** (host.conf exists but the helper is not installed) → **stop** and tell
  the user to re-run `setup/link-commands.sh`; dispatching would silently drop the label.
- **`rc` non-zero** (an invalid value such as `billing=Team`, or an unreadable file) →
  **stop and report the error.** Do not dispatch: a silent fallback would bill the run
  to the wrong subscription.
- **Empty `billing`** (no host.conf, or no `billing` key) → skip this step; the run uses
  the repo's default token.
- **Otherwise** → make sure both labels exist, then apply this host's label and remove
  the opposite one in one call, so an issue re-dispatched from the other host does not
  carry both:

```bash
gh label create billing:team --color "C5DEF5" \
  --description "Bill this run to the team Claude subscription" --force
gh label create billing:personal --color "C5DEF5" \
  --description "Bill this run to the personal Claude subscription" --force

gh issue edit <N> --add-label "$billing" --remove-label "$other"
```

This is its own call, before the trigger, for the same reason the trigger is not
combined with the review label below: a failure here must not take `ai-implement` down
with it, and the label must already be on the issue when the run reads it.

**Post the source marker (#843).** On **every** dispatch, including a redispatch of an
issue already implemented once, post a marker comment immediately before the trigger
label — the runnable form is the first command of the sequence below, posted once.

`/ai-stats` pairs the hidden marker with the `ai-implement` label event it precedes, which
is how it splits manual from autopilot and bridge dispatches — the label event's actor
cannot, since autopilot runs with the same PAT as the user. The implementation-contract
comment cannot carry it, because that comment is not re-posted on a redispatch. A failed
marker comment does **not** stop the dispatch: say so in the report and carry on, since a
missing statistic is cheaper than a dispatch that never happened.

`scripts/retry-dispatch.sh` redispatches through `gh workflow run`, which creates no label
event, so those retries are not dispatches to `/ai-stats` and need no marker.

So: marker first, trigger second, review label third, tolerating both the new and the
deprecated spelling:

```bash
gh issue comment <N> --body $'🚀 Dispatched to `ai-implement` by /gh:implement (manual).\n\n<!-- dispatched-by: manual -->'

gh issue edit <N> --add-label ai-implement

gh issue edit <N> --add-label ai-review-human-merge \
  || gh issue edit <N> --add-label ai-pre-preview \
  || echo "note: neither review label exists in this repo — the PR will stay draft;
run 'REPO=<owner/repo> bash scripts/ensure-issue-labels.sh' to create them"
```

If the repo does **not** wire that flow, apply just `ai-implement`
(the extra label would be an inert no-op, but don't apply labels a repo's pipeline
doesn't act on) — the marker still goes first, since every dispatch carries one:

```bash
gh issue comment <N> --body $'🚀 Dispatched to `ai-implement` by /gh:implement (manual).\n\n<!-- dispatched-by: manual -->'

gh issue edit <N> --add-label ai-implement
```

**Upgrading a consumer across ADR-009.** A repo onboarded before the rename carries the
old `ai-auto-review` / `ai-pre-preview` labels and not the new ones. Re-running the
label script is idempotent (existing labels are preserved unchanged, colors included),
so it is the right first step when a consumer's dispatch behaves oddly:

```bash
REPO=<owner/repo> bash scripts/ensure-issue-labels.sh
```

## Report

Print:

- Issue number, title, and URL
- The billing label applied (`billing:team` / `billing:personal`), or "no billing label
  (host has no billing setting — repo default token)"
- "agent-workflow triggered — Claude will open a draft PR shortly"
- If the human-merge flow is wired: "the pipeline will review its own PR automatically and
  promote it from draft to ready on approve — no `/gh:review` needed unless it
  gets blocked (`ai:review-blocked` label) or you want a second opinion"
- If not: remind the user to watch for a new PR and review it with `/gh:review`
  when it appears

Then, before reporting back: **start enriching the next wave.** The run is unattended
for roughly 10–25 minutes, and enrichment — not the pipeline — is what limits
throughput. Arm a monitor so the outcome arrives as a notification, pick the next
candidates avoiding any file the running wave is editing, and batch their specs and
plans into a single docs PR. See *While the pipeline runs, enrich the next wave* in
`partials/subagent-driven-default.md`. Do not sit and watch the run.
