---
description: Interactive batch enrichment — group, interview, fan out /enrich --headless, interview again
argument-hint: "[<issue>...] [--milestone <name>] [--repo <owner/name>]"
---

Enrich several issues in one session: pick and group them, ask the human the
real design questions up front, fan out one `/enrich <n> --headless` subagent
per issue, then relay the reports and ask again. `/enrich` itself stays a
one-issue command; this is the interactive counterpart to `/autopilot`, with a
human in the loop.

Detect the forge, then run the matching section below.

```bash
source "$HOME/.claude/scripts/lib/detect-forge.sh"
detect_forge
```

Each fenced bash block runs as a separate shell, so variables do not carry
over. Substitute resolved values (issue numbers, the milestone name, a worktree
path) into each block as literals.

## GitHub

`$ARGUMENTS` may carry issue numbers, `--milestone <name>`,
`--repo <owner/name>`, any mix, or nothing.

### Step 0 — Target repo and credentials

Skip this step when the session's cwd is a clone of the target repo and the
default `gh` login can write labels: nothing below changes then, and every
command runs as written. Otherwise the two blockers of #618 apply. `/enrich`
itself is unchanged.

**Target repo.** `--repo <owner/name>` names it. Without the flag it is the
cwd's repo (`gh repo view --json nameWithOwner -q .nameWithOwner`). When the
target is not the cwd's repo, add `--repo <owner/name>` to every `gh` call in
this command and use the literal name where Step 1 runs `gh repo view`.

**Target clone.** Needed only when cwd is not a clone of the target. Use the
clone the user named; otherwise a cache clone synced with the autopilot helper,
under a cache root this command owns:

```bash
export AUTOPILOT_CACHE_DIR="$HOME/.cache/agent-workflow/enrich-batch"
source "$HOME/.claude/scripts/lib/autopilot-clone.sh"
sync_autopilot_clone "<owner/name>"   # clone already there? run the worktree check below first
clone="$(autopilot_clone_dir "<owner/name>")"
git -C "$clone" remote get-url origin
git -C "$clone" symbolic-ref --short refs/remotes/origin/HEAD   # e.g. origin/main
```

Set that cache root in **every** block of this session that sources the helper:
`sync_autopilot_clone` does `checkout -B`, `reset --hard` and `clean -qfdx`, and
the unattended lane runs `/enrich` in the main worktree of its own cache clone
with no lock on either side. Sharing the default cache root would let this step
destroy an in-flight autopilot run's uncommitted spec and plan.

Two `/enrich-batch` sessions do share this cache root, so when the batch clone
already exists, check it before syncing — with `worktree list`, not
`status --porcelain`. A batch session's work lives in
`<clone>/.worktrees/enrich-<n>`, which the `info/exclude` line below hides from
`status`, so a clone with four subagents mid-run still reads as clean:

```bash
git -C "<clone>" worktree list --porcelain \
  | grep -E '^worktree .*/\.worktrees/enrich-[0-9]+$' || true
```

Any line printed means another session is working there: skip
`sync_autopilot_clone` — it resets and cleans a clone that session is using —
`git -C <clone> fetch origin` instead, leave its tree alone, and carry the
`enrich-<n>` numbers it listed into Step 4 as that session's, not this one's.

The `remote get-url` line must name the target repo; if it does not, stop. The
`symbolic-ref` line is the target's default branch: `--repo` can name a repo on
`master`, so where the blocks below write `origin/main`, substitute it when it
differs. (`sync_autopilot_clone` resolves it the same way; for a clone the user
named, run `git -C <clone> remote set-head origin --auto` first if the ref is
missing.) A clone the user named is only ever fetched
(`git -C <clone> fetch origin`), never reset. Make sure `.worktrees/` is ignored
there, without touching tracked files:

```bash
git -C "<clone>" check-ignore -q .worktrees/probe \
  || echo '.worktrees/' >> "$(git -C "<clone>" rev-parse --path-format=absolute --git-path info/exclude)"
```

**Pre-flight: can this login write labels?** A read-only check does not prove
it, so do a label write — but the human has not confirmed the batch yet, so it
must be a write that is safe to leave behind. Read the label first and write
back its own description; the label and description of the create branch are the
ones `/enrich` Step 2.5 creates:

```bash
repo="<owner/name>"
json="$(gh label list --repo "$repo" --search enrichment-ongoing --limit 100 --json name,description)"
if jq -e 'any(.name == "enrichment-ongoing")' <<< "$json" >/dev/null; then
  gh label edit enrichment-ongoing --repo "$repo" \
    --description "$(jq -r '.[] | select(.name == "enrichment-ongoing") | .description' <<< "$json")"
else
  gh label create enrichment-ongoing --repo "$repo" --color FBCA04 \
    --description "Another /enrich session is actively enriching this issue — do not start a second one"
fi
```

The edit branch rewrites the description the label already had, so an existing
label comes out byte-identical. The create branch is the one mutation the probe
can make: if this session then ends without dispatching anything, drop it again
with `gh label delete enrichment-ongoing --repo <owner/name> --yes`.

Exit 0 means the default login is enough; there is no wrapper. On a non-zero
exit, look for an allowed direnv `.envrc` above the target clone, as the
user-level auth rule says. Run `direnv status` inside the clone (or cwd): it
must show a `Found RC path` line, and its `Found RC allowed` value must be
`true` or `0` — direnv changed that field from a number to a boolean, so
accepting both keeps an older direnv from reading as "not allowed"; anything
else (`false`, `1`, `2`) means the `.envrc` is not allowed. The wrapper is then
`direnv exec <rc-dir>`, with `<rc-dir>` the directory of that `.envrc`. Run the
probe again as `direnv exec <rc-dir> bash -c '<the probe above>'`.

- It passes: from here on, run every `gh` call of this session as
  `<wrapper> gh ...` and every push as
  `<wrapper> bash -c 'GITHUB_TOKEN="${GH_TOKEN:-$GITHUB_TOKEN}" git -C <dir> push ...'`
  (git's credential helper reads `GITHUB_TOKEN`, not `GH_TOKEN`).
- No `.envrc` is found, or the wrapped probe fails too: do not dispatch. Print
  the exact error and stop. Do not suggest an interactive login first and do
  not try other credentials.

### Step 1 — Select

Candidates are what the unattended lane would take: open, `needs-enrichment`,
non-empty body, none of `parked`, `enrichment-ongoing`, `needs-human`,
`ai-implement`. With no arguments, that list is the batch:

```bash
source "$HOME/.claude/scripts/lib/autopilot-candidates.sh"
autopilot_candidates "$(gh repo view --json nameWithOwner -q .nameWithOwner)" 100
```

With `--milestone <name>`, keep only the candidates in that milestone:

```bash
source "$HOME/.claude/scripts/lib/autopilot-candidates.sh"
repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
autopilot_candidates "$repo" 100 \
  | grep -Fxf <(gh issue list --repo "$repo" --milestone "<name>" --state open \
                  --limit 200 --json number --jq '.[].number') || true
```

With explicit numbers, keep only those that are candidates. For each number
that is not, read why and say so in one line (closed, `parked`, lock held,
already `needs-human` or `ai-implement`, empty body):

```bash
gh issue view <n> --json state,labels,body \
  --jq '{state, labels: [.labels[].name], empty_body: (((.body // "") | gsub("\\s"; "") | length) == 0)}'
```

An empty batch ends the command here.

### Step 2 — Group

Read every issue (`gh issue view <n> --json title,body,labels,comments`) and
sort it into one of three groups:

- **quick and clear**: the issue pins the change down; no open design choice.
- **needs decisions**: a real design choice the repo cannot settle on its own.
- **bugs that need cause-finding**: the cause is not known yet.

Pick each issue's model per [Cost rules](enrich.md#cost-rules): Sonnet by
default (this includes "needs decisions", since Step 3 settles them), Opus only
for cause-finding bugs and clearly architectural issues (at most 2 at once).
Graphics and design work for new things goes to Fable, but only after asking the
user. Show one table and state which model
you picked for each issue and why:

| Issue | Group | Model | Why |
|---|---|---|---|

### Step 3 — Interview first

A headless run cannot ask (`AskUserQuestion` is forbidden there), and it sends
every `[low]` decision to `needs-human`. So ask now, before anything is
dispatched.

For each issue in **needs decisions** (and any other issue where you found a
real choice), ask with `AskUserQuestion`:

- Only real design questions: a choice the issue and the repo leave open, that
  changes what gets built. Do not ask what a subagent can read from the code.
- 2–4 options per question. Put your recommended option first, labelled
  "(Recommended)", and say in its description why you recommend it.
- Batch up to 4 questions per `AskUserQuestion` call.

Record the answers per issue. They go into that issue's subagent prompt, and
the spec records each one as a `[confirmed]` assumption, not as the subagent's
own guess.

### Step 4 — Dispatch

One `Agent` call per issue, each in its own worktree. Run **at most 4** at once
(see [Concurrency](enrich.md#concurrency)): send up to four calls in one
message, and start the next issue only when one finishes.

**Where the worktree comes from.** `isolation: "worktree"` cuts the worktree from
the repo the *session* runs in. Use it only when cwd is a clone of the target
repo. Otherwise omit `isolation` and create each worktree yourself, serially,
in the target clone from Step 0, before the `Agent` call:

```bash
git -C <clone> fetch origin
git -C <clone> worktree add <clone>/.worktrees/enrich-<n> -b enrich/<n> origin/main
```

The path and the branch are fixed per issue, so a re-dispatch of the same issue
(Step 5's answered `needs-human`, or Step 6 resuming a cut-off run) finds them
taken and `worktree add` fails. Check first: reuse an existing
`<clone>/.worktrees/enrich-<n>` on `enrich/<n>` as-is when the re-dispatch
continues that run's drafts, otherwise remove both
(`git -C <clone> worktree remove --force <clone>/.worktrees/enrich-<n>` and
`git -C <clone> branch -D enrich/<n>`) before the `worktree add`.

Reuse and removal are for a worktree this session dispatched, never for one
Step 0 listed as another `/enrich-batch` session's: that one holds its
session's uncommitted spec and plan. Leave it alone, drop issue `<n>` from this
batch, and say so in the Step 5 report.

The prompt names that path and branch, so a cut-off run's worktree is known to
Step 6.

Every subagent prompt carries that issue's confirmed answers verbatim. An
answer that stays in this session and not in the prompt is lost: the
subagent sees only its prompt.

```text
Agent(
  description: "Enrich #<n>",
  subagent_type: "general-purpose",
  isolation: "worktree",   # only when cwd is the target repo; otherwise omit
  model: "sonnet" | "opus" | "fable",   # from the Step 2 table
  prompt: """
    Enrich GitHub issue #<n> in <owner/repo>. Invoke the Skill tool with
    skill "enrich" and args "<n> --headless", and follow it to the end.

    [cwd is not the target] Your worktree: <clone>/.worktrees/enrich-<n> on
    branch enrich/<n>, already created from origin/main. Work only there:
    absolute paths, and `cd` into it inside every Bash call. Do not touch
    any other checkout.

    [wrapper resolved in Step 0] Run every gh call as `<wrapper> gh ...` and
    push with `<wrapper> bash -c 'GITHUB_TOKEN="${GH_TOKEN:-$GITHUB_TOKEN}"
    git -C <worktree> push ...'`. The default login cannot write labels; do
    not try to switch credentials any other way.

    Confirmed answers. Record each in the spec's Assumptions block as
    [confirmed], quoting the answer; do not re-decide them:
    - <question> → <answer>

    [bugs only] Before planning, reproduce the bug headless with the repo's
    own tooling (for example Playwright for a web UI, or the test runner for
    a library) and pin the cause with numbers: the measured value, the
    input that triggers it, the file:line. If you cannot reproduce it,
    escalate the way headless mode does (needs-human) instead of planning.

    Do not apply ai-implement and do not run /gh:implement.

    Report: outcome (ready / needs-human / stopped with error), spec and
    plan paths, every [med] and [low] assumption verbatim, any dependency
    on another issue's plan, your worktree path and branch.
  """
)
```

The prompt carries the wrapper command only, never a token value.

Bug reproduction stays mandatory (see [No dry runs](enrich.md#no-dry-runs)).
For the other groups, no dry runs.

### Step 5 — Interview after

Relay each subagent's report: issue, group, model, outcome, spec and plan
paths. Then ask the human, with `AskUserQuestion`, about the riskiest `[med]`
assumptions across the batch: those that change behaviour, a public interface
or the data, not wording. Lead with your recommended answer.

When an answer changes something, amend all three: the spec, the plan **and**
the issue body. The issue body is what the pipeline reads; a spec fixed
without the body ships the old decision. Mark the assumption `[confirmed]`,
push the files the way [enrich.md Step 5](enrich.md#step-5--push-to-remote)
does, and edit the body the way its Step 6 does.

An issue that came back `needs-human` and whose open decision is now answered
goes back to Step 4 with the answer as `[confirmed]`. Remove the label first:
`gh issue edit <n> --remove-label needs-human`.

### Step 6 — Housekeeping

**Locks of cut-off runs.** A subagent cut off mid-run (usage limit, crash, no
report) leaves its `enrichment-ongoing` lock behind for 24 hours. Release it
only for issues **this batch** dispatched; a lock on any other issue may be
another session's:

```bash
gh issue view <n> --json labels --jq '[.labels[].name] | index("enrichment-ongoing") != null'
gh issue edit <n> --remove-label enrichment-ongoing
```

**Drafts of cut-off runs.** Before removing a cut-off run's worktree, save its
draft spec and plan to the scratchpad, then resume: dispatch the issue again
(Step 4) and name the saved files in the prompt as the starting point.

```bash
wt="<worktree path from the Agent result>"
dest="<scratchpad>/enrich-batch/<n>"
mkdir -p "$dest"
git -C "$wt" status --porcelain
git -C "$wt" diff origin/main --name-only -- docs
# copy each draft spec/plan listed above into "$dest"
```

**Finished worktrees.** Remove one only when it is clean **and** has no commits
missing from main. `git log origin/main..HEAD` compares SHAs; after a
rebase-merge of the docs PR the landed commits have new SHAs, so for anything
it lists, `git cherry` decides (`+` = a patch not on main):

```bash
wt="<worktree path>"
branch="$(git -C "$wt" branch --show-current)"
clone="$(dirname "$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir)")"
git -C "$wt" fetch origin
dirty="$(git -C "$wt" status --porcelain)"
ahead="$(git -C "$wt" log --oneline origin/main..HEAD)"
missing=""
if [[ -n "$ahead" ]]; then
  missing="$(git -C "$wt" cherry origin/main HEAD | grep '^+' || true)"
fi
if [[ -z "$dirty" && -z "$missing" ]]; then
  git -C "$clone" worktree remove "$wt" && git -C "$clone" branch -D "$branch"
else
  printf 'keeping %s\ndirty:\n%s\nnot on main:\n%s\n' "$wt" "$dirty" "$missing"
fi
```

Removal runs against the clone that owns the worktree, not the cwd: outside the
target repo the cwd has neither the worktree nor the branch.

Report every worktree kept, and why.

**Landing order.** When two plans in the batch touch the same files or one
needs the other first, record the landing order in both specs
(`Lands after #<m>: <reason>`), and push it the same way as Step 5's amendments.

### Scope boundary

This session enriches. It never dispatches (`ai-implement`, `/gh:implement`),
never reviews and never merges code. The docs PR that `/enrich` merges for its
own spec and plan is allowed; nothing else is.

`/enrich`'s Step 7 ends with "run `/gh:implement`". Do not relay that as a
next step. Close with **Notes for the implement session**: the dispatch order
and the dependencies between issues, as plain notes, not as steps or offers.

## Forgejo

Not supported — `--headless` is GitHub-only (see
[enrich.md Headless mode](enrich.md#headless-mode)). Run `/enrich <n>` per
issue instead.

## Azure DevOps

Not supported, for the same reason. Run `/enrich <n>` per work item instead.

## Unknown host

Report the detected host and that it matched no authed GitHub or Forgejo login
and none of the Azure DevOps host forms; point at `gh auth login` /
`tea login add` / `az devops login`. Don't guess a forge.

---

If you run into blockers, find a solution and update this command for the future.
