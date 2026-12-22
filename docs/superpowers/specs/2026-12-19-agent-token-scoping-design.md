# Agent token scoping — take the write token away from the agent step (#554, #535 R4)

Status: **draft — blocked on a human decision** (headless `/enrich`, 2026-12-19).
No implementation plan yet: the choice below touches credentials (a one-way door),
so the plan waits until it is made.

## Intent

#535 moved the pipeline's *decisions* (verdict, merge envelope, labels) into gate jobs
the agent cannot reach. The agent's own *capabilities* are unchanged: the implement and
self-fix agents run with a write token, so a prompt-injected issue can make the agent

- push to any branch the token can write,
- run `gh pr ready` / `gh pr merge --auto` on its own PR, bypassing the merge envelope
  (only branch protection remains),
- leak the token (commit, PR body, network); an App installation token is valid 1 h.

Goal: during any step where model-controlled code runs, **no token with write
permission on the repo exists in the environment, in git config, or on disk**.
Writes (push, PR create, PR state) happen only in a step or job that runs no agent.

Success: closes R4 for implement and self-fix, and unblocks `ai-review-ai-merge: true`
(game-rhyflitzer, #551).

### Non-goals

- R1–R3, R5, R6 of #535 (separate).
- Azure DevOps / Forgejo paths (`implement-azdo.sh`) — follow-up once the GitHub
  shape is settled.
- Read-token exfiltration on private repos (accepted residual, see below).

### Anti-goals

- A token that is narrower "on paper" but still lets the agent merge or push to `main`.
- A design that needs every consumer to hand-configure rulesets before it works safely.

## Where the token reaches the agent today

All in `.github/workflows/agent-implement.yml`:

- `implement` job is `contents: write` + `pull-requests: write` (`:472-473`); the App
  token is minted with `contents/pull-requests/issues: write` (`:526-538`).
- `Checkout consumer repo` persists that token into `.git/config`
  (`persist-credentials` default, `:566-575`) — the agent pushes with it (#430).
- Agent steps get it as `GH_TOKEN`: Claude Code (`:883`), Agent SDK (`:975`),
  OpenCode (`:1018`). The prompt has the agent run `gh pr create` itself
  (`scripts/find-pipeline-pr.sh:6`).
- Both review jobs that can self-fix, `ai_review_ai_merge` (`:1711`, write perms
  `:1748-1749`, App token `:1772`) and `ai_review_human_merge` (`:2327`, App token
  minted near `:2377`), mint an App token with no `permission-*` (= every installation
  permission). `scripts/self-fix-pr.sh:127` writes it into the clone's remote URL, and
  the fix agent then runs inside that clone (`:154`). The token is in `.git/config`
  while the agent runs.
- The gate jobs (`implement_gate`, `ai_review_*_gate`) also hold write tokens but run
  no agent step (#535), so they are not in scope here.

Existing post-agent machinery that already pushes and opens PRs without the agent:
`scripts/verify-or-recover-pr.sh` (salvage: commit + push + `gh pr create`).

## Platform constraint that shapes every option

A GitHub token cannot be scoped to one branch. `contents: write` on an installation
token or `GITHUB_TOKEN` writes every branch that branch protection / rulesets do not
stop. "A token that can push only to `ai/issue-<n>`" therefore does not exist as a
token; it can only be approximated by server-side rules, or by not giving the agent a
write token at all.

A second constraint from #535: steps that run *after* an agent step in the same job are
agent-reachable (the agent can plant `.git/hooks/*`, edit scripts, alter `$HOME`). A
push step in the same job would run the agent's `pre-push` hook with the token in
scope. Writes must happen in a **separate job** on a fresh checkout.

## Approaches

### A. Bundle hand-off to a push job (recommended)

The agent job runs with **read-only** credentials: job permissions `contents: read`,
`pull-requests: read`, `issues: read`; the App token (if any) minted with read
permissions only; `persist-credentials: false`. The agent commits locally and does
**not** push or create the PR (prompt change). After the agent, the job writes
`git bundle create` of `origin/<default>..HEAD` plus a small metadata file (branch
name, PR title/body draft) and uploads them as an artifact.

A new `push` job (no agent step, fresh checkout of the pipeline at `inputs.pipeline-ref`,
hooks disabled via `core.hooksPath=/dev/null`) downloads the bundle, verifies it
(only `refs/heads/ai/issue-<n>`, fast-forward from the default branch, size cap,
no `.github/workflows/` change unless `app-token-workflows-write`), pushes it with a
write token, and creates/updates the draft PR. Salvage (`verify-or-recover-pr.sh`)
moves here too. Self-fix gets the same split: self-fix agent job → bundle → push step
in a gate job.

- + Closes R4 for push, merge and write-token leak with no consumer setup.
- + Works identically for App and `GITHUB_TOKEN` consumers.
- − Largest change: implement job splits in two, result/PR outputs move through
  artifacts and `needs.*.outputs` (pattern already used by #535's gate jobs).
- − Agent can no longer self-correct after a failed `gh pr create`; salvage covers it.
- Residual: the read token (1 h App token, or job `GITHUB_TOKEN`) is still
  exfiltrable — leaks read access to a private repo.

### B. Second, narrower App for the agent step

Mint a separate token for agent steps from a second App ("pipeline-agent") whose
installation has `contents: write` only, plus a ruleset on the default branch with
the main App in the bypass list and the agent App not. Merges stay with the main App.

- + Smaller workflow change; agent still pushes and opens PRs itself (needs
  `pull-requests: write` for that → it can then also `gh pr ready`, and merge on any
  repo without a merge-restricting ruleset).
- − Every consumer must create/install a second App and add secrets and a ruleset —
  public interface change, manual setup, and unsafe by default on a consumer that
  skips the ruleset.
- − Token leak still yields a 1 h write token on all unprotected branches.

### C. Rulesets only (server-side guard)

Keep tokens as they are; require consumers to add rulesets that restrict pushes to
`ai/issue-*` for the pipeline identity and forbid it from merging.

- − GitHub rulesets cannot distinguish the agent from the gate job when both use the
  same App identity, so "only the gate's merge call may merge" is not expressible.
- − Consumer setup again; no protection for `GITHUB_TOKEN`-only consumers.
- Useful only as defence in depth on top of A.

## Decisions taken by this draft (unreviewed)

- Scope covers implement **and** self-fix; both inject a write token into an agent.
- OpenCode and Claude paths get the same treatment (same job).
- Azure DevOps deferred.

## Open decisions (⛔ need a human)

1. **Which approach** — A (recommended), B, or A + C as defence in depth.
2. **Read-token residual** — accept that the agent keeps a read token (needed for
   `gh issue view`, cloning submodules, etc.), or give the agent no token at all and
   pre-fetch everything it needs into the prompt/workspace.
3. **Interface impact** — A changes the agent prompt contract ("commit, don't push or
   open the PR") and the job graph consumers see in run UIs/required-check names;
   confirm no consumer requires the current `implement` job name as a status check.

## Testing (for whichever approach)

- Layer 1: bundle verification script with fixtures (foreign ref, non-FF, workflow
  path, oversize); extend `tests/run-agent-isolation-tests.sh` to assert no agent step
  has a write-scoped `GH_TOKEN`, every agent job has `persist-credentials: false` and
  read-only permissions, and every push happens in a job with no agent step.
- Layer 2: `agent-implement.test.yml` stub path through the new push job.
- `tests/run-caller-permissions-tests.sh` must still pass (permissions only narrow).
