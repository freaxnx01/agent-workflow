# Headless implement runs that stop early to wait — design (#775)

## Intent

A headless implement run (`claude --print`) has no next turn. When the agent
backgrounds a long command and ends its turn "to wait" for it, the session
ends, everything after that point is dropped, and the gate still grades the
run `success`. Seen on #746 (run 47140222910, PR #749): the final message was

> 41/71 runners green so far. I'll resume when the background waiter reports the suite summary.

`subtype: success`, 78 of 80 turns, $4.75, Task 2 of 2 never started. The run
report recorded `plan_coverage: complete` (Task 2's files overlapped Task 1's),
so no existing check could see it; only the AI review caught it.

Two halves:

1. **Prevent** — tell the agent it runs unattended: no backgrounding, no
   ending a turn to wait.
2. **Detect** — a run whose final message announces resuming/waiting, or whose
   PR body lists remaining plan tasks, is graded not done.

## Goals

- The implement prompt and every "Turn budget discipline" section of the
  implementation contract carry the unattended-run rule.
- The gate rewrites a success result whose final text announces a deferred
  wait into `error_agent_stopped_early`, mirroring the #567 timeout rewrite.
- Plan coverage downgrades `complete` → `partial` when the PR body declares
  plan tasks as remaining.
- Layer-1 fixtures: the #746 message is incomplete; ordinary success summaries
  are not.

## Non-goals

- The Azure DevOps driver (`scripts/implement-azdo.sh`). It shares the retry
  table, so the new class is known there, but nothing on that path emits it.
- Blocking `run_in_background` with a hook or settings deny-rule. Prompt text
  plus detection is what the issue asks for.
- Retrying a stopped-early run.

## Anti-goals

- Flagging a genuine success. Patterns are first-person and forward-looking
  ("I'll resume", "waiting for the background …"); past tense ("waited for
  the suite in the foreground") and "Remaining: none" must stay success.
- Letting agent text upgrade anything. Both checks only downgrade.

## Approaches

1. **Gate rewrite step (chosen).** New `scripts/detect-stopped-early.sh` runs
   in `implement_gate` between `agent_timeout` and `classify_failure`. On a
   match it rewrites RESULT_FILE: `is_error: true`,
   `subtype: error_agent_stopped_early`, `original_subtype`, real turns/cost
   kept. Everything downstream then sees a failure: `outcome=failed`, the job
   goes red, AI review/merge are skipped, the classifier buckets it. This is
   the #567 precedent (`scripts/detect-agent-timeout.sh`).
2. **New class in `classify-failure.sh`'s success branch only.** Smaller diff,
   but `outcome` is derived from `.is_error` alone
   (`.github/workflows/agent-implement.yml:1587`), so the run still reads
   `success`, reaches `ai_review_ai_merge`, and every consumer of `outcome`
   needs a new carve-out. Rejected.
3. **Plan coverage only.** Fails on the very case that motivated the issue:
   #746 graded `complete`. Kept as the second signal, not the only one.

## Design

### Prevention (AC1)

`scripts/build-agent-prompt.sh` footer, for every forge, after "Read CLAUDE.md
…": a short "You run unattended" paragraph — no `run_in_background`, `&`,
`nohup`; never end a turn to wait; run long suites in the foreground with an
adequate timeout (`timeout` on the Bash call); the session ends when you stop
replying, and anything unfinished is lost. The footer is the channel that
always reaches the agent (#393); the contract comment does not on every path.
Both "Turn budget discipline" sections in
`commands/gh/implementation-contract.md` (lines 90, 186) gain the same bullet.

### Detection — result text (AC2a, AC3)

`scripts/detect-stopped-early.sh`, env `RESULT_FILE`, output
`stopped-early=true|false`. Acts only when `is_error` is not true and
`subtype == "success"`. Case-insensitive ERE on `.result`:

- `\bI('|’)?ll (resume|continue|proceed|check back|follow up|pick (it|this) up)\b`
  and the same with `I will`
- `\b(waiting|wait) (for|on|until)\b[^.]{0,80}\b(background|waiter|suite|tests?|runners?|job|command|process)\b`

On match: rewrite, `::warning title=Agent stopped early::`, emit true.
Exit codes: 0 decided, 2 RESULT_FILE unset, 64 unreadable, 65 not JSON (as
`classify-failure.sh`).

Wiring in `implement_gate`: step `id: stopped_early` after `agent_timeout`;
`find_pr`'s `if:` also accepts `steps.stopped_early.outputs.stopped-early ==
'true'` so coverage grades the pushed work.

`classify-failure.sh`: `subtype == error_agent_stopped_early` →
`class=agent_stopped_early`, keyed on the structural subtype next to the
`error_agent_timeout` branch. `retry-policy.sh`: `stop` (same row as
`agent_timeout`). Not a pause class. The workflow output description lists it.

`post-run-report.sh`: a branch after the timeout one. PR present →
`:warning:` + `ai:partial`, text "stopped early: the agent ended its turn to
wait for a command" plus the coverage detail; no PR → `:x:` + `ai:failed`.

### Detection — PR body (AC2b)

`scripts/check-pr-remaining-tasks.sh`, env `PR_BODY_FILE`, prints the
comma-separated plan task numbers the body declares remaining (empty when
none). A task counts as remaining when it appears as:

- an unchecked box naming it: `- [ ] … Task N`
- a list item naming `Task N` under a heading (`#`… or bold line) matching
  `remaining|not (yet )?(done|started)|outstanding|todo|pending`, until the
  next heading
- a line `Task N` followed within the line by `not (yet )?(started|done|implemented)|remaining|pending|todo`

`scripts/plan-coverage-step.sh` fetches the PR body (`gh pr view --json
body`; a fetch failure grades `unverifiable` / `fetch-failed` as today) and,
when the grade is `complete` and the list is non-empty, rewrites it to
`coverage=partial`, `missing-tasks=<list>`, `reason=pr-body-remaining`. Any
other grade is left alone. The report's existing partial branch and the merge
gate's `plan-coverage != complete` refusal then apply unchanged.

## Constraints

- Stack rules: `set -euo pipefail`, no inline bash >5 lines in YAML, actionlint
  + shellcheck green, a fixture per branch.
- `.github/workflows/agent-implement.yml` changes — the implement App token
  may not be able to push workflow files (#469); see the issue's dispatch
  warning.

## Left to the builder

Exact prompt wording within the stated content; fixture file names; where the
new tests live (`tests/run-agent-timeout-tests.sh` is the template; a new
`tests/run-stopped-early-tests.sh` registered like it is fine).
