# Architecture Decisions

This file records architecturally-significant decisions for `agent-pipeline`.
Each entry is dated and immutable — supersession is captured by a follow-on
entry, never by editing prior history.

Format: lightweight ADR (Context / Decision / Consequences) per Michael
Nygard's pattern, kept terse.

---

## ADR-001 — Agent abstraction layer (2026-05-23)

**Status:** Accepted
**Tracking:** [#5](https://github.com/freaxnx01/agent-pipeline/issues/5) under epic [#2](https://github.com/freaxnx01/agent-pipeline/issues/2)

### Context

The reusable workflow `agent-implement.yml` is hard-coded to invoke
`anthropics/claude-code-base-action` and to address Claude model IDs
(`claude-opus-5`, `claude-sonnet-5`, `claude-haiku-4-5`). Epic
[#2](https://github.com/freaxnx01/agent-pipeline/issues/2) adds OpenCode

+ OpenRouter (Mistral first) as a second executor without forcing a
redesign on every downstream script (`classify-failure.sh`,
`post-run-report.sh`, `retry-dispatch.sh`).

The pre-existing classify/report/retry pipeline already operates on a
single JSON file: `${RUNNER_TEMP}/claude-result.json`. That file is the
natural isolation seam between "agent runs the task" and "pipeline acts
on the result." If both agents emit the same JSON shape, every downstream
script keeps working.

### Decision

Introduce an **agent abstraction layer** with five elements:

#### 1. Selector surface — input + label

+ New `agent` workflow input (string, default `claude`, validated to one
  of `claude | opencode`).
+ Per-issue override via `agent:claude` / `agent:opencode` label, parallel
  to the existing `model:*` override convention.
+ **Three-tier precedence: label > workflow input > script default.** This
  *extends* the two-tier pattern in `classify-task.sh` (label > default),
  which has no workflow-input tier today.
+ A new script `scripts/classify-agent.sh` performs the decision and
  emits `agent=...` and `reason=...` to `$GITHUB_OUTPUT`.
  Since #516 it also exports `AGENT_ESCALATED=true|false` to `$GITHUB_ENV`: `true`
  after a retry escalation or the credential guard, and `classify-task.sh` then uses
  `ESCALATE_MODEL` without its keyword heuristic.

#### 2. Result-shape contract

Every agent step normalizes its output to the existing
`${RUNNER_TEMP}/claude-result.json` shape consumed by
`classify-failure.sh` and `post-run-report.sh`.

**Required keys (read by downstream scripts):**

| Key                                  | Type    | Notes                                                                                                |
|--------------------------------------|---------|------------------------------------------------------------------------------------------------------|
| `subtype`                            | string  | `"success"` or an error tag (`"error_during_execution"`, `"error_max_turns"`, ...). Read by `classify-failure.sh`. |
| `is_error`                           | bool    | `false` on success. Read by `classify-failure.sh` and `post-run-report.sh`.                          |
| `duration_ms`                        | number  | wall time of the agent run. Read by `post-run-report.sh`.                                            |
| `num_turns`                          | number  | conversation turns. Read by `post-run-report.sh`.                                                    |
| `total_cost_usd`                     | number  | best-effort; `0` if the agent doesn't surface cost (document per-agent). Read by `post-run-report.sh`. |
| `result`                             | string  | **Load-bearing on failure**: `classify-failure.sh` pattern-matches this to bucket the failure (`rate_limit` / `api_auth` / `transient` / `task_failure` / `bug`). An empty / missing `result` on `is_error: true` falls through to `bug`. On success, surfaced in the run-report comment. New-agent adapters MUST populate this on errors so the regex hits its OpenRouter-flavored cases (added in #10) or its existing Claude-flavored ones. Load-bearing on success too, but only its FIRST line: `detect-token-expiry.sh` (#974) reads the `PIPELINE-TOKEN-EXPIRED` marker there, so an adapter must carry the agent's closing message through verbatim rather than summarizing or re-wrapping it. |
| `usage.input_tokens`                 | number  | totals across the run. Read by `post-run-report.sh`.                                                 |
| `usage.output_tokens`                | number  | totals across the run.                                                                               |
| `usage.cache_creation_input_tokens`  | number  | `0` for agents without prompt caching.                                                               |
| `usage.cache_read_input_tokens`      | number  | `0` for agents without prompt caching.                                                               |

**Informational keys (written by current adapters but not read by any pipeline script):**

| Key          | Type   | Notes |
|--------------|--------|-------|
| `type`       | string | Only meaningful in event-stream output filtered by the standard `Adapt execution_file -> result.json` step (it filters on `select(.type == "result")` to pick the final SDK message from a stream). Adapters that write `claude-result.json` directly (like the workflow's `Stub Claude run` step) may omit it. |
| `session_id` | string | Agent's own session id (or a synthesized placeholder). Useful for traceability when reading the workflow log; not consumed by any script. New adapters MAY emit it. |

New agents add an adapter step (e.g. `scripts/adapt-opencode-result.sh`)
that translates their native output into this shape. The pipeline does
not branch on agent identity past the adapter.

#### 3. Mutex execution

Exactly one agent step runs per job. Steps are gated via
`if: steps.classify_agent.outputs.agent == '<name>'`. There is no parallel
agent execution and no fallback chain.

#### 4. Auth model

Each agent declares its own secret at the `workflow_call.secrets`
boundary:

+ `CLAUDE_CODE_OAUTH_TOKEN` — currently `required: true`; becomes
  `required: false` after the OpenCode path lands so consumers can pick
  one.
+ `OPENROUTER_API_KEY` — added as `required: false`.

Consumers that want both agents available declare both secrets;
consumers that want only one declare only one. The workflow does **not**
validate that the correct secret is set for the chosen agent — the agent
step will fail loudly, and `classify-failure.sh` already buckets that as
`api_auth`.

#### 5. Why this does not create lock-in

The contract is small: one selector script, one result-shape JSON, one
secret per agent. Adding a third agent later (Aider, Goose, a future
first-party Anthropic non-CLI runner) is:

+ Add `agent: <name>` to the input enum and `agent:<name>` to the label
  vocabulary.
+ Add one runner step and one adapter script.
+ Add fixtures for the new agent's success / rate-limit / task-failure
  shapes.

No downstream script changes. The Phase-4 retry/classify infrastructure
(`classify-failure.sh`, `retry-dispatch.sh`) already pattern-matches on
the normalized JSON, not on agent identity.

### Consequences

+ The Claude path becomes one branch of an `if:` ladder rather than the
  unconditional path. Defaults stay the same so existing consumers see
  no behavior change.
+ `classify-failure.sh`'s error-string regex must learn OpenRouter-
  flavored rate-limit / auth / 5xx messages alongside the Claude-flavored
  ones. Tracked in
  [#10](https://github.com/freaxnx01/agent-pipeline/issues/10).
+ Agents that do not surface per-run cost (current OpenCode behavior)
  report `total_cost_usd: 0`. Documented in `CONSUMER-SETUP.md` so the
  run-report comment is not mistaken for "free."
+ The result-shape table above is now load-bearing. Any change to it is a
  breaking change to consumers' assumptions about the run-report. Such
  changes require a new ADR and a major-version bump.

---

## ADR-002 — Auto-review and auto-merge safety envelope (2026-05-23)

**Superseded in part (2026-09-03):** the names `auto-review` /
`ai-auto-review` / `auto_review` are replaced by `ai-review-ai-merge` per
ADR-009. The decision itself — the review and the merge safety envelope —
is unchanged.

**Status:** Accepted — supersedes constraint #4 ("Draft PRs only") in
`docs/DESIGN.md`.
**Tracking:** [#12](https://github.com/freaxnx01/agent-pipeline/issues/12) under epic [#3](https://github.com/freaxnx01/agent-pipeline/issues/3)

### Context

`docs/DESIGN.md` "Critical constraints — non-negotiable" item 4
(April 2026) made it a non-negotiable rule that
the pipeline only opens **draft** PRs and never promotes them. That rule
was the right default when there was no review step between
"agent finished" and "PR exists" — every diff needed human eyes before
merge.

Epic [#3](https://github.com/freaxnx01/agent-pipeline/issues/3) introduces
an agent-driven review step that runs on the just-opened draft PR
([#14](https://github.com/freaxnx01/agent-pipeline/issues/14)). With a
review verdict in hand, there is a defensible path to promoting the draft
to ready and enabling auto-merge — but only if a tight safety envelope is
enforced. This ADR defines that envelope.

### Decision

#### 1. What the policy reversal allows

When all hard-gates in §2 are satisfied, the pipeline may:

+ `gh pr ready <PR>` — promote the draft to ready-for-review.
+ `gh pr merge --auto --squash <PR>` — enable GitHub's native auto-merge,
  which fires once all required status checks pass.

Without all gates satisfied, the PR stays draft and a human is expected
to take over. There is no partial-promotion (e.g. "ready but not
auto-merge") because the only reason to promote in this flow is to enable
auto-merge.

#### 2. Hard-gates — ALL must be true

Auto-merge is enabled iff every one of these holds at the moment the
auto-review job runs:

1. **Pipeline-authored PR.** `pr.user.login` must be in the configured
   allowlist. Default: the single-element list `["github-actions[bot]"]`
   — the identity GitHub assigns to PRs opened via `GITHUB_TOKEN` (which
   is how the workflow opens PRs in consumer repos today). Consumers
   using a GitHub App or PAT have a different `pr.user.login` and MUST
   either (a) pass the additional identity via a new
   `pipeline-author-allowlist` workflow input (added in
   [#15](https://github.com/freaxnx01/agent-pipeline/issues/15)), or
   (b) leave `auto-review: false` until the allowlist is wired. Refuse
   to promote a human-authored or third-party-bot PR even if the gating
   labels are present.

   *Why this is independent of gates 2 + 3:* defense in depth against
   label injection. A human could open a PR by hand and then apply the
   `ai-auto-review` label to its originating issue; gate 1 prevents the
   auto-merge step from acting on any PR the pipeline itself did not
   open.

   *Interim behavior before #15 lands the allowlist input:* the gate
   check MUST hard-fail (not silently default to "allowed") with a
   clear error message naming this ADR and #15. Silent default to the
   pinned `github-actions[bot]` value is acceptable; silent default to
   "any author allowed" is not.
2. **Per-issue opt-in.** The originating issue carries the
   `ai-auto-review` label.
3. **Per-repo opt-in.** The reusable workflow was called with
   `auto-review: true`.
4. **Review verdict = approve.** `scripts/review-pr.sh`
   ([#14](https://github.com/freaxnx01/agent-pipeline/issues/14)) emits
   `verdict=approve`. `request_changes` and `block` both leave the PR
   draft.

   The review prompt
   ([#14](https://github.com/freaxnx01/agent-pipeline/issues/14)) MUST
   flag the following as automatic `block` regardless of other findings:
   + **Any net deletion of test files** — i.e. test-file lines removed
     strictly exceeds test-file lines added (N=0; any net deletion
     blocks). Same rule for whole-file deletions in `tests/**`.
   + Test files renamed-to-skip or marked `@Ignore` / `xit(` /
     `@pytest.mark.skip` / `[Fact(Skip = …)]` / `t.Skip(…)` and
     equivalents.
   + Changes to test fixtures that align expected outputs with newly-
     broken implementation behavior (heuristic; the reviewer flags
     suspect, human resolves).

   These are explicitly called out because gates 1, 2, 3, 5, 6, 7 do
   not catch them and gate 5 ("all required checks green") can be
   satisfied by deleting the failing checks.
5. **All required status checks green.** Auto-merge will defer until
   they are; if any required check is failing at the time of decision,
   refuse to promote (don't bet on a flaky check turning green after the
   fact).
6. **Diff is inside the safety envelope.** The PR must not touch:
   + Anything under `.github/` (workflows, actions, CODEOWNERS, branch
     protection config). Touching CI from within an auto-merged change
     is a self-modifying-pipeline footgun.
   + Encrypted-secret naming conventions: `*.sops.yaml`, `*.enc.*`,
     `*.age`, `*.gpg`, `*.pem`, `*.key`, `*.kbx`, `*.p12`, `*.pfx`,
     `secrets.*`. **Non-exhaustive.** Repos with their own conventions
     extend coverage via the `.claude-auto-merge-blocklist` file below.
   + Paths listed in a repo-local `.claude-auto-merge-blocklist` file
     (one glob per line, comments with `#`). Optional; absent file =
     empty blocklist. Consumers customize per-repo without needing a
     workflow change.

   **Supply-chain risk** (PRs that add malicious dependencies via
   `package.json`, `requirements.txt`, `pyproject.toml`, `Dockerfile`,
   `Cargo.toml`, `*.csproj`, `pubspec.yaml`, `go.mod`, etc.) is NOT
   handled by an in-envelope blocklist on manifest files — blocking
   every dependency change would make auto-merge useless. Instead it is
   delegated to gate 5: consumers MUST wire a dependency-vulnerability-
   scanning check (e.g. `npm audit`, `pip-audit`, `dotnet list package
   --vulnerable`, Dependabot's review action) as a **required status
   check** on the target branch. Without one, supply-chain attacks pass.
   `docs/CONSUMER-SETUP.md` MUST document this requirement before
   `auto-review: true` is recommended.
7. **Branch protection compatibility.** The target branch must have
   squash-merge enabled. CODEOWNERS, if defined, must be satisfied by
   the diff (we don't bypass review requirements — `gh pr merge --auto`
   honors them, but we check first so we can post a clear reason in the
   PR comment when we don't promote).

**Amendment (2026-12-30, [#385](https://github.com/freaxnx01/agent-workflow/issues/385)):
gate 8, the PR closes its issue.** `closingIssuesReferences` must contain the originating
issue in this repository; the same number in another repository does not count. Without
the reference a merge may leave the issue open with `ai:done`, outside every candidate
query, so nothing picks it up again. The reference can be missing although the body says
`Closes #N`; what was measured is in ADR-014's amendment. If the list cannot be read
after three attempts, the gate fails with its own reason. The human-merge lane keeps its
warning only (`check-issue-link.sh`). Where this ADR counts seven gates or lists "gates 1,
2, 3, 5, 6, 7", gate 8 now belongs to them.

If any gate fails, the auto-review job:

+ Posts a single PR review comment naming the failed gate(s).
+ Leaves the PR draft.
+ Applies the `ai:review-blocked` label to the originating issue (label
  itself is out of scope for this ADR; created when needed).
+ Exits the job successfully — gate failure is a *decision*, not an
  error.

#### 3. Merge strategy

**Squash only.** Rationale:

+ The pipeline produces multiple commits per branch (implementation,
  test, fixup-from-review). The commit-by-commit history is uninteresting
  to consumers; the PR-title-as-commit-subject squash gives a clean
  `main` history.
+ Squash-merge plays well with Conventional Commits — the PR title is
  already conventional (the pipeline enforces this when creating the PR),
  so the squash commit is too.
+ Rebase-merge fans out N agent commits into `main`; merge-commit
  pollutes `main` with merge bubbles. Both lose the "one decision per
  merge" story that auto-merge needs to make sense in `git log`.

#### 4. Failure modes & rollback

+ **Required check fails after promotion.** GitHub's auto-merge cancels
  itself and notifies via PR. The pipeline does not retry. A human
  takes over.
+ **Squash-merge succeeds, then a follow-up CI run (e.g. nightly) finds
  a regression.** Revert is a normal `git revert` — no pipeline-specific
  rollback. Worth a future ADR if reverts ever become common, but
  out-of-scope today.
+ **Review verdict was wrong (approved a bad change).** Same as above —
  revert in `main`, and post-mortem the review prompt
  ([#14](https://github.com/freaxnx01/agent-pipeline/issues/14)) before
  re-enabling `auto-review: true` for the issue category that produced
  it.
+ **Gate-envelope bug** (e.g. a `.github/` file slipped through).
  Disable feature via either kill switch:
  + **Per-repo:** flip `auto-review: false` at the call site. No code
    change to `agent-pipeline` needed.
  + **Per-issue:** remove the `ai-auto-review` label from the
    originating issue. Symmetric with the two-tier opt-in in §2 (gates
    2 + 3).

  Then add a fixture covering the missed path, then re-enable.

  **Propagation latency.** Both kill switches only take effect on the
  NEXT workflow run. In-flight runs that have already passed gate 6 and
  called `gh pr merge --auto` will still land their PRs once required
  checks pass — there is no mechanism to revoke an armed auto-merge
  short of `gh pr merge --disable-auto`. If the gate-envelope bug is
  active enough to require immediate stopping, do that manually on
  affected PRs.

+ **Indefinite auto-merge.** GitHub's `gh pr merge --auto` waits
  forever for required checks to go green. A flaky or hung required
  check leaves the PR in armed-but-not-merged state indefinitely. This
  is acceptable today (the PR remains visible, draft-promoted, and a
  human can take over by running `gh pr merge --disable-auto` or by
  fixing the check). A future janitor job that cancels armed
  auto-merges older than N hours is **out of scope** for this ADR and
  should be revisited if it becomes a real operational problem.

#### 5. Update to `docs/DESIGN.md`

Constraint #4 in the "Critical constraints — non-negotiable" section is
**amended in this PR**, not deleted. The amendment preserves the
default-draft posture and adds the conditions under which promotion is
allowed:

> 4. **Draft PRs by default; promotion allowed only inside ADR-002's
>    safety envelope.** The pipeline opens drafts. Promotion to ready +
>    auto-merge requires every gate in ADR-002 to be true; otherwise the
>    PR stays draft.

`CLAUDE.md` is not amended — the project's `CLAUDE.md` is the AI base
instructions + CI-automation stack overlay and does not carry this
specific rule. (The original issue
[#12](https://github.com/freaxnx01/agent-pipeline/issues/12) body cited
`CLAUDE.md`; the rule is actually in `docs/DESIGN.md` under the
"Critical constraints — non-negotiable" section, item 4. Corrected
here.)

### Consequences

+ The `auto-review-enabled` workflow output added in
  [#13](https://github.com/freaxnx01/agent-pipeline/issues/13) becomes
  the first gate consulted by
  [#15](https://github.com/freaxnx01/agent-pipeline/issues/15). It is
  necessary but not sufficient — gates 1, 4, 5, 6, 7 above are all
  evaluated after it.
+ The safety envelope is the **single source of truth** for "is this PR
  auto-mergeable."
  [#15](https://github.com/freaxnx01/agent-pipeline/issues/15)'s
  `scripts/check-merge-envelope.sh` (to be written there) implements
  exactly these checks — no extra, no fewer. Any divergence is a bug in
  one place or the other, not a policy disagreement.
+ Issue [#17](https://github.com/freaxnx01/agent-pipeline/issues/17)
  (chaining ADR) inherits the assumption that auto-merge is the only
  trigger for chain-dispatch. If a human merges a chained issue's PR
  manually, the chain does NOT auto-advance — this is intentional
  (manual merge implies the human is steering).
+ **`ai:review-blocked` label provenance.** §2 names this label as a
  side effect of a failed gate, but the in-tree `ensure-issue-labels.sh`
  does not create it today. **Whichever of #14 or #15 lands first MUST
  extend `scripts/ensure-issue-labels.sh`** with `ai:review-blocked`
  (red, description: "Auto-review left the PR draft; human action
  required") AND add a `tests/run-script-tests.sh` assertion that the
  label appears in the mock log — so the missing-label state fails CI
  and the obligation cannot be silently dropped. The other issue
  rebases over the change.
+ **Posture asymmetry with ADR-001 is principled, not accidental.**
  ADR-001 trusts the agent step to fail loudly on bad auth and lets
  `classify-failure.sh` bucket the error — blast radius is low (one
  failed run, retriable). ADR-002 validates seven gates pre-merge
  because the blast radius of a bad auto-merge is a bad commit on
  `main` — much more expensive to recover from. Different consequence
  asymmetry justifies different posture. Future ADR readers should not
  try to "harmonize" the two; the asymmetry is the point.
+ **Gate 6 trade-off cost.** The blanket `.github/` exclusion blocks
  routine docs-only PRs to `.github/ISSUE_TEMPLATE/`,
  `.github/PULL_REQUEST_TEMPLATE/`, `CODEOWNERS`, `dependabot.yml`,
  etc. This is accepted as a conservative default. If it becomes
  painful, a future ADR can carve out a `.github/` allowlist (purely-
  declarative subpaths that cannot affect workflow execution) without
  needing to revisit ADR-002's core decision.
+ **Self-modification / dogfooding.** `agent-pipeline` itself MUST NOT
  enable `auto-review: true` until a follow-up ADR addresses the
  self-modification risk surface that other consumer repos don't have:
  the pipeline's own `scripts/`, `tests/`, `docs/DECISIONS.md`, and
  `.github/` ARE the pipeline. A PR in this repo that changes any of
  them could change the gates applied to itself.

  To prevent accidental violation, #15 MUST implement a workflow-level
  guard: refuse to promote (post a clear comment naming this ADR, leave
  PR draft) when `github.repository == 'freaxnx01/agent-pipeline'`
  regardless of input or label state. Hardcoding the repo string in the
  guard is acceptable for this single-known-instance carve-out; if the
  pipeline ever forks, the fork's first task is to update the guard.
  Prose alone is insufficient — the guard MUST exist in code.

### Addendum — find-pipeline-pr.sh search-index race (2026-08-12)

**Tracking:** [#249](https://github.com/freaxnx01/agent-workflow/issues/249)

`find-pipeline-pr.sh` locates the pipeline-opened draft PR via `gh pr list
--search "closes #N in:body"` — GitHub's full-text search index, which is
eventually consistent. On a fast `implement` run, the `auto_review`/
`pre_preview` job's `find_pr` step can query before the index catches up,
get zero results, and report `found=false` for a PR that genuinely exists
and matches every criterion (open, draft, correct `Closes #N`, allowlisted
author).

Observed on `game-geography-quiz#13` (2026-08-11): a 39s/18-turn `implement`
run — the fastest of four issues dispatched in the same batch — opened a
correct draft PR, but `find_pr` reported `found=false` immediately after.
`post-auto-review-block.sh` stamped the issue `ai:review-blocked`, which
reads identically to "an agent reviewed this and found real problems" even
though no review ever ran. The other three issues in the same batch (1m/2m/
11m durations) all found their PR correctly — the correlation with the
*shortest* run pointed at index-propagation lag rather than a logic bug.

**Fix:** `find-pipeline-pr.sh` now retries the search on an empty result
(default 3 attempts, ~2s/4s backoff across 2 sleeps) before reporting `found=false`. This
is a distinct retry condition from `scripts/lib/gh-retry.sh`'s
`with_backoff`, which retries a *failed* `gh` call (non-zero exit matching a
transient-error signature) — here the call *succeeds* with a *stale-empty*
result, so a separate loop was added rather than reusing `with_backoff`
directly. Both known call sites (`verify-or-recover-pr.sh`'s recovery check,
and the `auto_review`/`pre_preview` jobs) share this script, so the fix
covers both without workflow YAML changes.

**Consequences:**

+ A genuinely nonexistent PR still reports `found=false`, just after the
  retry budget (~6s worst case, 2 sleeps of 2s + 4s across 3 attempts) instead of immediately — negligible given
  the multi-minute scale of the surrounding job.
+ `verify-or-recover-pr.sh`'s "already exists" fallback comment (`# PR
  already existed — the search index lagged`) documents the same underlying
  race from the recovery-attempt angle; the retry reduces how often that
  fallback path is needed, though it remains as a second line of defense.

### Addendum — Self-fix + pending-checks interaction (2026-08-04)

**Tracking:** [#193](https://github.com/freaxnx01/agent-workflow/issues/193)

Issue #193's Phase 2 generalizes the self-fix pass (see ADR-004's addendum)
to `auto_review`, not just pre-preview. That surfaces an interaction with
gate 5 above: when a self-fix iteration pushes a fresh commit and the
re-review approves it, the "Check merge envelope" step runs right after —
almost certainly before CI on that new commit has finished. §2.5 treats a
pending required check the same as a failing one, so a self-fix-approved
PR commonly still lands in `ai:review-blocked` today rather than merging,
even though the underlying fix was good.

This is a known, accepted limitation for now — not a regression, and not
blocking Phase 2's merge. A fix (e.g. a brief poll/wait for required-check
completion before the envelope check, scoped to the self-fix-approved
path specifically) is tracked as a follow-up: [#238](https://github.com/freaxnx01/agent-workflow/issues/238).

**Resolved (2026-08-04):** A bounded wait — `gh pr checks --required --watch`, capped at 3 minutes via `continue-on-error: true` + the step's own `timeout-minutes` — now runs after a self-fix approve and before this envelope re-check, giving required checks on the fresh commit a real chance to finish. Gate 5's semantics are unchanged (pending still fails); the wait just buys the pending state more time to resolve before the decision is made. On timeout, execution falls through to the same envelope re-check and block path described above, unchanged. Scoped to the post-self-fix approve path only — the plain (non-self-fix) approve path is untouched.

**Widened (2026-12-08):** The plain approve path raced too. On game-rhyflitzer the required `tests` check takes ~20 min while review finishes ~7 min after the PR opens, so every approve reached gate 5 with `tests` pending and the envelope never merged a PR. The wait now runs on every approve that reaches the envelope, via `scripts/wait-required-checks.sh`: it reads the required context names from the base branch (classic protection and rulesets) and waits until each is present and completed on the PR head, because a required job that `needs:` others has no check run yet and `gh pr checks --required --watch` returned at once. It waits up to 50 min on a GitHub-hosted gate runner (gate job cap raised to 65 min) and keeps the 3-min window on a self-hosted one, which may be the runner a required check needs. Gate 5's semantics are unchanged: the script never decides, a failed check ends the wait early, and on timeout the envelope fails gate 5 as before.

---

## ADR-003 — Issue-chain dispatch on auto-merge (2026-05-24)

**Status:** Accepted
**Tracking:** [#17](https://github.com/freaxnx01/agent-pipeline/issues/17) under epic [#4](https://github.com/freaxnx01/agent-pipeline/issues/4)

### Context

ADR-002 lands a draft → ready → auto-merge flow for individual issues.
The natural compounding move: when an auto-merge fires and closes its
originating issue, look for an opted-in issue whose `Blocked by:` list
just emptied, and dispatch the pipeline on it automatically. A
maintainer files a small dependency-graph of issues once and the
pipeline walks it.

This ADR defines the conventions and safeguards; implementation
follows in [#18](https://github.com/freaxnx01/agent-pipeline/issues/18)
(workflow wiring) and [#19](https://github.com/freaxnx01/agent-pipeline/issues/19)
(chain-depth cap, cooldown, kill switch).

Manual merges are intentionally NOT triggers. ADR-002 already
established that auto-merge is the only "machine decided this is
ready" signal in the system; manual merges mean a human is steering
and should pick the next issue themselves.

### Decision

#### 1. Body markers

Issues declare dependencies using GitHub's native convention in the
issue **body** (not comments, not titles):

+ `Blocks: #N, #M`     — this issue's completion unblocks #N and #M.
+ `Blocked by: #N, #M` — this issue cannot start until #N and #M close.

Rules:

+ Case-sensitive (matches GitHub's own rendering: `Blocks` / `Blocked by`).
+ Comma-separated lists allowed: `Blocks: #42, #43`.
+ Multiple lines OK: a `Blocks:` line and a `Blocked by:` line, or
  even multiple `Blocks:` lines — the parser unions them into a set.
+ Cross-references to other repos (`Blocks: org/repo#42`) are
  **explicitly out of scope** (see §6); the parser ignores them
  rather than erroring.

The `Blocked by` semantic IS the dependency edge — a successor with
no `Blocked by` entries pointing at unresolved issues becomes eligible
the moment its last blocker closes. The `Blocks` direction is
optional and informational; the parser uses `Blocked by` as the
load-bearing relation.

#### 2. Parser

`scripts/parse-chain.sh` (added in [#18](https://github.com/freaxnx01/agent-pipeline/issues/18)):

+ Reads the issue body via `gh issue view <N> --json body`.
+ Applies a single-line regex per marker
  (`^Blocks:\s*(.+)$` and `^Blocked by:\s*(.+)$`, multi-line mode).
+ Extracts `#N` references, ignores `org/repo#N`.
+ Returns two sets: `blocks=[...]` and `blocked_by=[...]`.

Comments, titles, and PR bodies are NOT parsed. A human can
reorganize the chain by editing the issue body and any change takes
effect on the next auto-merge tick. Editing comments is a no-op.

#### 3. `ai-chain` opt-in label

The chain-dispatch flow is **per-issue opt-in** via the `ai-chain`
label. An issue WITHOUT `ai-chain` is never auto-dispatched even if
all its blockers close. Rationale: the dependency markers are general-
purpose GitHub conventions; consumers may use them for human-tracked
work too. The `ai-chain` label is the explicit "this is meant for the
pipeline" signal.

`ai-implement` and `ai-chain` are independent labels with different
semantics:

| Label combo on a successor issue | What happens when the blocker closes |
|---|---|
| `ai-implement` + `ai-chain` | Successor auto-dispatched on the pipeline. |
| `ai-implement` only | Nothing; maintainer dispatches manually. |
| `ai-chain` only | Successor labeled `ai-implement` and dispatched. (See note.) |
| neither | Ignored. |

**Note on `ai-chain` without `ai-implement`:** the chain dispatcher
adds `ai-implement` itself before triggering. This lets a maintainer
file an entire chain up front with just `ai-chain` and let the
pipeline label-and-dispatch each issue as its turn arrives. The
maintainer never has to touch follow-on issues.

#### 4. Repo kill switch

Two layers, both checked at chain-dispatch time:

1. **Per-issue:** the original `ai-chain` label can be removed from a
   successor at any time; the pipeline checks it before dispatch.
2. **Repo-wide:** an open issue **titled exactly `ai:chain-paused`**
   halts ALL chain dispatch on the repo until closed.

The "open issue titled X" mechanism is chosen over a repo topic
because:

+ It is greppable from any pipeline run via `gh issue list --state
  open --search "ai:chain-paused in:title"`.
+ It needs no special permission (`gh repo edit --add-topic` requires
  admin; opening an issue requires write).
+ The issue body is the natural place to record *why* the kill switch
  is on, who set it, and the lift-off criterion.
+ Closing the issue is the lift-off action — atomic and obvious.

A maintainer opens an issue with the exact title `ai:chain-paused`
when chain-dispatch needs to stop. Re-opens or close-and-reopens are
unambiguous. **Title must match exactly** — the matcher is `==`, not
`contains`, to avoid an issue titled `Add ai:chain-paused to docs`
accidentally tripping the switch.

Propagation latency is the same as ADR-002's kill switches: takes
effect on the next chain-dispatch tick. A chain step that has already
started its CI run will complete; the NEXT step won't fire.

#### 5. Cycle handling

The dispatcher must not get stuck in a cycle (`#A` blocks `#B` blocks
`#A`) or a runaway (`#A` → #B → #C → … → #∞).

Two complementary defenses:

1. **`MAX_CHAIN_DEPTH`** — a workflow input (default `10` per ADR-002-
   adjacent precedent of conservative defaults). The dispatcher
   tracks the chain via the `Closes #N` reference from each merged
   PR; if the depth from the original maintainer-initiated dispatch
   exceeds `MAX_CHAIN_DEPTH`, refuse and post a comment on the new
   successor naming the cap.
2. **Visited-set** — within a single chain (one originating
   maintainer dispatch), the dispatcher remembers issues it has
   already dispatched. If a successor lookup would target an
   already-visited issue, refuse and post a comment.

The visited-set lives in a chain-state issue body, also titled
`ai:chain-state:<originating-issue-N>`, opened and updated by the
dispatcher itself. The body holds a checkbox list:

```text
- [x] #42 (originating)
- [x] #43
- [ ] #44 (dispatched, in-progress)
```

This is observable to the maintainer and survives across workflow
runs without a separate datastore. The dispatcher closes the chain-
state issue when there are no more eligible successors. Both #18 and #19
reference this format.

#### 6. Cross-repo dependencies

Out of scope for this ADR. `Blocks: org/other-repo#42` references are
parsed but ignored when computing successor eligibility. A future ADR
may add cross-repo chain support; until then, every chain edge is
intra-repo.

Rationale: cross-repo dispatch requires either a GitHub App with
access to all involved repos (operational complexity beyond personal-
use scope) or a PAT (auth-surface concentration that ADR-001 / ADR-002
have studiously avoided). Single-repo is enough to walk a typical
"refactor in N steps" chain.

### Worked example

Maintainer files three issues with both `ai-implement` and `ai-chain`
labels:

+ **#100** — "Refactor auth middleware: extract token validator"
  body: `Blocks: #101`
+ **#101** — "Refactor auth middleware: extract session loader"
  body: `Blocked by: #100`, `Blocks: #102`
+ **#102** — "Refactor auth middleware: wire validator + loader into handler"
  body: `Blocked by: #101`

Maintainer dispatches `#100` (label `ai-implement`). The pipeline:

1. Implements #100, opens a draft PR with `Closes #100` in the body.
2. Auto-review + envelope pass → ready → squash-merge.
3. Squash-merge closes #100 and triggers the chain dispatcher.
4. Dispatcher walks `Blocks: #101` from #100's body. Checks #101:
   + `ai-chain` present? ✓
   + All `Blocked by:` entries closed? ✓ (only #100, now closed)
   + `ai:chain-paused` issue open? ✗
   + Depth from origin? 1 < `MAX_CHAIN_DEPTH=10`. ✓
   + Already visited in this chain? ✗
   + **Eligible** → adds `ai-implement` if missing, dispatches.
5. #101 implements + auto-merges → chain dispatcher fires again →
   #102 eligible (its only blocker #101 just closed) → dispatched.
6. #102 implements + auto-merges → dispatcher walks #102's `Blocks:`
   markers (none) → no further dispatch → chain ends.
7. The chain-state issue `ai:chain-state:#100` is closed by the
   dispatcher.

If at step 5 the maintainer had opened an issue titled
`ai:chain-paused`, the dispatcher would have refused at step 5 with a
comment on #102 naming ADR-003 §4 and pointing at the
`ai:chain-paused` issue. The maintainer closes the kill-switch issue
when ready to resume; the dispatcher does NOT auto-retry — the
maintainer must manually re-dispatch the next issue in the chain.

### Consequences

+ **Single source of truth for the dependency graph.** The issue
  body. Editing the body changes the chain on the next tick. No
  separate config file, no project board to keep in sync.
+ **The chain only walks `ai-chain`-opted issues.** A maintainer
  who tags only the first issue with `ai-chain` gets a single-step
  chain that stops after that issue. Useful for partial automation.
+ **Manual merges break the chain by design.** ADR-002 already
  established auto-merge as the only "machine ready" signal;
  inheriting that here means a maintainer who steps in to fix
  something mid-chain naturally takes over the rest.
+ **The chain-state issue is observable, not magical.** A
  maintainer who wants to know "where is the pipeline in my chain"
  reads the chain-state issue. No special tool needed.
+ **Cycle and depth defenses are belt-and-suspenders.** The visited
  set covers true cycles; `MAX_CHAIN_DEPTH` covers chains-too-deep-
  for-comfort and serves as a final brake. Both fail closed — the
  dispatcher refuses on either trigger.
+ **The kill switch is operationally cheap.** Opening an issue is a
  one-keystroke action; no admin permissions, no workflow edit, no
  re-deploy. Lift-off is closing the issue.

---

## ADR-004 — Pre-preview mode (agent self-review → human merge) (2026-06-04)

**Superseded in part (2026-09-03):** the names `pre-preview` /
`ai-pre-preview` / `pre_preview` are replaced by `ai-review-human-merge`
per ADR-009. The decision itself — agent review, human merge, no envelope —
is unchanged.

**Status:** Accepted
**Tracking:** [#77](https://github.com/freaxnx01/agent-pipeline/issues/77)

### Context

The pipeline has two end-states after it opens a draft PR: flow #1 leaves a
*raw* draft for a human (no agent review), and flow #2 (ADR-002) runs an agent
review and, inside a safety envelope, **auto-merges**. There is no middle
ground for a repo that wants the agent's review rigor but keeps the merge
decision with a human.

### Decision

Add a third flow, **pre-preview**, as a `pre_preview` job parallel to
`auto_review`:

+ **Opt-in:** per-repo input `pre-preview: true` AND per-issue label
  `ai-pre-preview` (sibling of `auto-review` / `ai-auto-review`), computed by
  `scripts/check-preview-gate.sh`.
+ **Behavior:** reuse `find-pipeline-pr.sh` + `review-pr.sh`. On `approve`,
  `gh pr ready` only — **no merge envelope, no `gh pr merge`**; a human merges.
  Non-approve / missing PR leaves the PR draft and stamps `ai:review-blocked`
  via `post-auto-review-block.sh` (with `MODE=pre-preview` wording).
+ **No self-modification guard.** Promote-to-ready performs no merge, so
  (unlike auto_review) it is safe on `freaxnx01/agent-pipeline` itself — this
  repo can dogfood pre-preview.
+ **Precedence:** if an issue carries both gating labels, **pre-preview wins**
  — the `auto_review` job gate gains `&& pre-preview-enabled != 'true'`. This
  fail-safes toward human control: ambiguous intent must not auto-merge.
+ **Self-fix deferred.** The agent fixing its own findings is out of scope;
  tracked as a follow-up.

### Consequences

+ Two near-duplicate jobs (`auto_review`, `pre_preview`) share scaffolding by
  copy, not abstraction. Accepted for isolation — the ADR-002 auto-merge job's
  internals stay byte-for-byte. If a fourth flow appears, extract the shared
  "checkout + find PR + review" into a composite action (brainstorming
  approach C).
+ The reusable workflow gains `pre-preview` / `stub-pre-preview-enabled` inputs
  and `pre-preview-{merge,ready}-attempted` outputs.

### Addendum — Self-fix pass delivered (2026-07-31)

**Tracking:** [#81](https://github.com/freaxnx01/agent-workflow/issues/81)

The self-fix pass deferred above is delivered. On a `request_changes`
verdict, opt-in `self-fix: true` runs up to `self-fix-max-iterations`
(default 2) fix → re-review cycles via `scripts/self-fix-loop.sh` /
`scripts/self-fix-pr.sh` before falling back to the block path. `block` and
missing-PR verdicts are unaffected — self-fix only ever runs after
`request_changes`. Still no merge envelope and no auto-merge; self-fix
only changes what the human reviewer eventually sees. Cap-exhausted blocks
get distinct wording in `post-auto-review-block.sh` ("self-fix exhausted
after N/M iterations") via new `SELF_FIX_ITERATIONS` / `SELF_FIX_MAX` env,
byte-identical to the original wording when self-fix didn't run.

### Addendum — Self-fix generalized to auto_review + agent routing (2026-08-04)

**Tracking:** [#193](https://github.com/freaxnx01/agent-workflow/issues/193)

The self-fix pass above generalizes further, closing two gaps: it only ran
inside `pre_preview`, and it always dispatched a hardcoded Claude fix
wrapper regardless of which agent actually implemented the issue.

+ `auto_review` (ADR-002) gains the identical embedded self-fix step
  `pre_preview` already had — same shape, not a shared job. On `approve`
  (first-pass or post-self-fix), the merge envelope is evaluated
  against the final HEAD before auto-merge, same as any other approve path.
  See ADR-002's own addendum (2026-08-04) for a known limitation on this
  path: a self-fix-approved PR commonly still lands in `ai:review-blocked`
  today, because the envelope's required-checks gate runs before CI on the
  freshly-pushed fix commit has finished.
+ The fix call now routes to `needs.implement.outputs.agent` (`claude` |
  `opencode`) and `needs.implement.outputs.model` — the agent that actually
  implemented the issue — instead of a hardcoded Claude wrapper and the
  *review* model. The review step's own agent identity (`AGENT: claude`,
  `review-model`) is unchanged; only the fix call's agent/model became
  dynamic. `scripts/self-fix-pr.sh` resolves the wrapper via a new `AGENT`
  env; `scripts/lib/agent-cmd-opencode-fix.sh` mirrors the existing Claude
  wrapper for the OpenCode case.

### Addendum — The re-review is stamped with the pushed SHA (2026-12-07)

**Tracking:** [#738](https://github.com/freaxnx01/agent-workflow/issues/738)

The SHA a self-fix re-review is stamped with is the one the fix pushed. The
fix command reports it through `SELF_FIX_SHA_FILE` — a file, so nothing has
to parse the fix agent's stdout — and `scripts/self-fix-loop.sh` hands that
value to `review-pr.sh` as `HEAD_SHA`. It is never an API read-back.

`forge_pr_head_sha` survives only as a bounded confirmation that the forge
shows that head (`SELF_FIX_HEAD_WAIT_SECONDS`, default 30;
`SELF_FIX_HEAD_POLL_SECONDS`, default 3), because GitHub updates a PR's head
and diff asynchronously after a push. Measured on #635: a read taken right
after the push returned the previous head, so the approving verdict was
stamped `b6c797c` while the PR's head was already `4b9849f`, and the merge
gate kept the PR blocked as "review on older commit". The wait exists
because `review-pr.sh` reads the diff through the same lagging API, so
reviewing an unconfirmed head would pair the new SHA with the old diff.

A missing or malformed SHA, or a PR that never shows the pushed commit,
aborts the iteration through the existing `abort_iteration` path — nothing
is reviewed, the last real verdict (`request_changes`) stands, and the
loop's `head-sha` output names the pushed commit rather than a stale one.

Source: `docs/superpowers/specs/2026-12-07-self-fix-stale-head-sha-design.md`.

### Addendum — The self-fix loop has its own deadline (2026-12-30)

**Tracking:** [#1109](https://github.com/freaxnx01/agent-workflow/issues/1109)

`scripts/self-fix-loop.sh` ends itself before the self-fix step's 30-minute
cap. Being killed by that cap had cost 9 of 16 self-fix steps since 2026-12-20
their verdict: the loop writes its outputs at the end, so the PR stayed draft
with nothing said about its last state.

| Variable | Default | Where it comes from |
|---|---|---|
| `SELF_FIX_DEADLINE_SECONDS` | 1680 | the step cap minus 2 minutes, for the 30 s kill grace and for posting; a test ties it to the workflow's `timeout-minutes` |
| `SELF_FIX_REVIEW_RESERVE_SECONDS` | 480 | the longest completed re-review measured (8:00, #1096) |
| `SELF_FIX_MIN_FIX_SECONDS` | 480 | the shortest completed fix measured (8:00, #1094) |

+ The fix agent gets an absolute deadline: the loop's own, minus the reserve.
  Only the agent call is bounded. Commit and push run outside the timeout, so a
  push is never cut off before its SHA is reported.
+ A fix that runs out of time is dropped, not pushed half-done: there would be
  no time left to correct a broken branch.
+ A pass starts only with reserve plus minimum fix (960 s) left. The re-review
  gets the smaller of its inherited budget (1200 s, #707) and the time left.
+ A time stop writes the outputs first and posts the reason as a PR comment
  afterwards, so a hanging or failing comment cannot cost the verdict.
+ `post-auto-review-block.sh` says "self-fix stopped after N/M iteration(s)" when
  fewer passes ran than allowed. "Exhausted" is left for a used-up cap.

The default lives in the script, not in the workflow's `env:`, so the pipeline
could implement it: its token cannot push changes under `.github/workflows/`.

Azure DevOps has no deadline (0). `scripts/azdo-self-fix.sh` already caps one fix
at 20 minutes, and that job's budget covers two full passes.

Source: `docs/superpowers/specs/2026-12-30-self-fix-deadline-design.md`.

## ADR-005 — Operator console lives here; user-level vs project-scoped commands (2026-07-12)

### Context

The issue-workflow slash commands (forge routers, `gh:*`, `fj:*`, `enrich`,
`route`, `work`, `capture-idea`) previously lived in `freaxnx01/config`, a repo
scoped to "Claude Code configuration." In practice they are the human-facing
front-end of *this* pipeline — they feed and drive it — so their home was wrong.
`agent-pipeline` is also intended to become forge-agnostic (GitHub Actions now,
Forgejo Actions later), which makes the `fj:*` half native to this repo, not
foreign.

### Decision

1. **`agent-pipeline` = the pipeline end-to-end** — the CI side **plus** the
   operator console. The console lives in a **new top-level `commands/`** directory.
2. **Two command surfaces, deliberately distinct:**
   + `commands/` — **user-level**. Symlinked into `~/.claude/commands/` by
     `setup/link-commands.sh`; active from **any** repo. This is the console.
   + `.claude/commands/` — **project-scoped** (`commit`, `push`, `ui-*`); active
     only inside agent-pipeline. Unchanged.
   Do not conflate them. A command that should work everywhere goes in `commands/`;
   one that only makes sense inside this repo goes in `.claude/commands/`.
3. **`config` stays the single one-URL bootstrap.** Its `setup/01-claude-commands.sh`
   links the retained generic commands, then clones this repo (if absent) and calls
   `setup/link-commands.sh`. This repo exposes the link step but does **not** grow a
   competing machine bootstrap.
4. Files were **copied** here and `git rm`'d from config (per-file history remains
   in config's log); no cross-repo history graft.

### Consequences

+ `agent-pipeline` now has a user-level surface it didn't before — documented in
  `commands/README.md` and here so contributors don't confuse the two dirs.
+ The "one curl sets up a machine" promise survives, now spanning two repos; config's
  bootstrap clones this repo idempotently and surfaces (not swallows) clone failure.
+ Building the Forgejo Actions CI side later has a natural home; the `fj:*` console
  is already here waiting.
+ **Hazard — the console is coupled to this repo's checked-out branch.** The symlinks
  point into the *working tree* (`commands/…`), not at a fixed revision, so the
  user-level console silently becomes whatever the agent-pipeline checkout currently
  has: editing a command on a feature branch changes it globally, and checking out any
  branch that predates this ADR makes all 34 commands **dangling symlinks in every
  repo**. Observed on 2026-07-20: a checkout parked on a pre-move feature branch left
  33 broken links until `main` was restored and the link step re-run. **Resolved the
  same day: `setup/link-commands.sh` now defaults to `--copy`**, so the console is
  pinned at install time and survives any checkout; `--link` opts back into symlinks
  while actively editing commands. Trade-off accepted: `git pull` here no longer
  updates the installed commands — re-run the link step. `config`'s command surface
  was never exposed to this — that repo is effectively always on `main`.

---

## ADR-006 — Rename `agent-pipeline` to `agent-workflow` (2026-07-20)

### Context

ADR-005 reframed this repo as "CI + operator console" but kept the name
`agent-pipeline`. `docs/superpowers/specs/2026-07-20-consolidate-command-surface-design.md`
proposes moving the remaining 11 commands here from `freaxnx01/config` —
`/wt:status`, `/wt:finish`, `/handoff`, `/pickup`, `/wrap-up`, `/loose-ends`
and friends, which are session-hygiene and git-worktree helpers, in no sense
a "pipeline." Landing them here would make `agent-pipeline` describe a
shrinking fraction of its own contents — the same naming failure that spec
diagnoses in `config` ("Claude Code configuration plus other personal
config"). This ADR answers that spec's open decision §1 and supersedes
ADR-005's naming consequence.

### Decision

Rename `freaxnx01/agent-pipeline` to `freaxnx01/agent-workflow`.
`agent-workflow` covers both halves without strain: the CI that implements
labeled issues, and the operator console that feeds it.

### Consequences

+ GitHub's rename redirect keeps consumer CI working, but it is
  **transitional only** — it dies silently the moment any repo claims the
  name `freaxnx01/agent-pipeline`. Every consumer must still be updated
  explicitly; the redirect buys time, not correctness.
+ Six consumer repos depend on this one across 10 workflow files: flowhub,
  FlowHub-CAS-AISE, quotes, quicktask-vikunja, bridge,
  agent-action-sandbox.
+ `.github/actions/dotnet-quality` is a **second public entry point** — a
  composite action consumed by flowhub and FlowHub-CAS-AISE — that
  `docs/CONSUMER-SETUP.md` has never documented. The rename must cover it
  too, not just the reusable workflows.
+ Three consumers pin `@main` (flowhub, FlowHub-CAS-AISE,
  agent-action-sandbox), contrary to this repo's own CI stack overlay; they
  follow whatever lands on the branch and are the most exposed to the
  rename.
+ Per-file git history is unaffected by a GitHub rename — unlike the
  copy + `git rm` approach ADR-005 §4 used for the console move, no history
  graft is needed here.
+ Renaming the repo moves the local clone directory, which invalidates the
  gitdir pointer of any worktree under it — the mechanism that orphaned
  `.worktrees/misc`, removed under this exact failure on 2026-07-20.

---

## ADR-007 — agent-workflow owns Claude content and its provisioning (2026-07-21)

### Context

ADR-005 moved the operator console here but left `config` as the bootstrap
orchestrator; #128 moved the remaining commands and the `handoff-resume` hook.
What stayed behind was the awkward part: `config` held the three CLAUDE.md
partials and all five setup scripts, so it owned the provisioning contract for a
surface that lives entirely here. Three of its five scripts existed only to clone
this repo and call its link steps.

Moving `setup/` alone would not remove that cross-repo clone — it would
**invert** it: `00-claude-partials.sh` `@`-imports config's own `claude/*.md`, so
a relocated bootstrap would have to clone `config` to find them. Only moving the
partials and the bootstrap together eliminates the dependency.

### Decision

1. **`partials/` is a new top-level surface here**, alongside `commands/` and
   `hooks/`. `setup/link-partials.sh` installs it.
2. **`setup/bootstrap.sh` moves here** and becomes the one-URL machine entry
   point. It clones nothing but this repo, and chains four link steps —
   partials, commands, hooks, skills. The skills content already lived here
   (`setup/link-skills.sh`, shipped earlier under #132); config's
   `03-claude-skills.sh` shim merely cloned this repo to run it, so folding it
   into the unified bootstrap removes the last cross-repo skills clone.
3. **`config/setup/01-claude-commands.sh`, `02-claude-hooks.sh` and
   `03-claude-skills.sh` are deleted** — pure shims once `bootstrap.sh` sits
   beside the link steps they delegated to.
4. **The old bootstrap URL keeps working** via a deprecation stub in `config` that
   forwards arguments and prints the new URL. Old notes and muscle memory do not
   break.
5. **Files are copied, not history-grafted** — per-file history stays in `config`'s
   log, as in ADR-005 §4.

### Consequences

+ `config` becomes an honest machine-setup repo: shell, prompt, Windows tooling.
  Its README no longer has to describe two unrelated jobs.
+ **Sequencing is load-bearing.** The `agent-workflow` PR must land before the
  `config` PR; reversing it leaves a window where no bootstrap works.
+ **Migration is silent if botched.** `link-partials.sh` sweeps the legacy marker
  block and stray `config/claude` `@`-lines, because the installer only strips
  markers it matches exactly — and the `config` clone stays on disk, so a
  surviving old block loads a second, duplicate set of instructions with no error
  and no missing file. Covered by a migration test; the sweep can be removed once
  every machine has run the new installer at least once.
+ `setup/` gains its **first test coverage** (24 assertions in
  `tests/run-script-tests.sh`). It was entirely untested before.
+ **`BASH_SOURCE` is unset under `curl … | bash`.** `link-partials.sh` therefore
  resolves its source dir relative to `BASH_SOURCE` *with a fallback* to the
  canonical path. `link-hooks.sh` uses the relative form alone and advertises a
  `curl` usage in its header — a latent bug, left unfixed here to keep this change
  scoped; worth a follow-up.
+ **`link-commands.sh` still derives its source dir from `$HOME`**, so it cannot
  run against a scratch `$HOME`; the bootstrap test symlinks the real checkout in.
  Also left for a follow-up.

## ADR-008 — Advisor Tool not yet wired into ai-implement (2026-07-24)

### Context

Issue #160 asked whether the "advisor strategy"
(<https://claude.com/blog/the-advisor-strategy>) can be used with the `ai-implement`
pipeline's headless Claude runs. The pattern lets a cheap executor model
(Sonnet/Haiku) call a stronger "advisor" model (Opus) mid-task, within the same
request, only at decision points it can't resolve on its own — near-Opus judgement
at near-Sonnet cost. The `implement` job in `agent-implement.yml` runs Claude Code
headlessly via `anthropics/claude-code-base-action` with a fixed `allowed_tools`
allowlist (`Edit,Write,Read,Glob,Grep,MultiEdit,TodoWrite,Bash`) and one model per
run picked up front by `classify-task.sh`. If the advisor tool is reachable from
that headless run, it's a natural fit for hard mid-implementation calls.

### Decision

**Do not wire the advisor tool into `agent-implement.yml` in this pass.** Static
research (this session's local `claude --help` on CLI v2.1.218 — the exact version
`claude-code-base-action`'s `action.yml` pins at SHA
`2d6abe4aa8adacaa322e24a040787cf155cf1d09` — the public `anthropics/claude-code`
`CHANGELOG.md`, and the blog post) found:

+ **Confirmed:** the advisor tool is a real, shipped Anthropic feature. At the API
  level it's a beta tool (`anthropic-beta: advisor-tool-2026-03-01` header, `"type":
  "advisor_20260301"` tool block, per the blog post). The Claude Code CLI has its
  own integration, first appearing in the public changelog at v2.1.117 ("Advisor
  Tool (experimental)..."), still labeled experimental through v2.1.214+ — present
  in the v2.1.218 binary the pipeline installs. The action exposes a `claude_args`
  passthrough input, not currently used by `agent-implement.yml`, that in principle
  could carry flags beyond `allowed_tools`.
+ **Not confirmed:** no changelog entry, `--help` output, or reachable docs page
  describes a headless (`-p`/`--print`) or `settings.json` path to enable/configure
  the advisor tool. Every changelog mention describes interactive-session UI
  ("`/advisor` dialog", "advisor picker", "startup notification when enabled") — a
  human picking an advisor model. The blog post documents the raw Messages API
  usage only and does not mention the Claude Code CLI, headless execution, or
  GitHub Actions.

Headless reachability is therefore an open question that only a live test can
answer; a live pipeline run was out of scope for this evaluation (issue #160).

### Consequences

+ The existing `auto-review` / `pre-preview` jobs (`review-pr.sh`) remain the
  pipeline's only second-opinion mechanism — a separate Claude invocation
  reviewing the *finished* PR diff after the fact. If the advisor tool ever lands
  headlessly, it would be complementary rather than a replacement: fine-grained,
  mid-task, same-context consultation vs. a post-hoc whole-PR gate.
+ Revisit trigger: the next `anthropics/claude-code` `CHANGELOG.md` entry that
  mentions non-interactive/headless advisor support, or `claude-code-base-action`
  documenting how to pass advisor-enabling flags through `claude_args`.
+ Follow-up: [#171](https://github.com/freaxnx01/agent-workflow/issues/171)
  — a scoped sandbox-repo spike to test headless reachability directly, filed
  rather than executed here.

---

## ADR-009 — Actor-pair naming for the review flows (2026-09-03)

**Status:** Accepted
**Tracking:** [#280](https://github.com/freaxnx01/agent-workflow/issues/280)
**Supersedes naming in:** ADR-002, ADR-004

### Context

The pipeline has three end-states after it opens a draft PR: a raw draft, an
agent review that auto-merges (ADR-002), and an agent review that promotes
the draft to ready for a human to merge (ADR-004).

Neither of the two review flows was named for what distinguishes it.
`pre-preview` names a *stage* — and a doubled one, a thing before a preview
— when the actual differentiator is **who merges**. `auto-review` has the
mirror problem: it names the review half and stays silent on the automatic
merge, the half that carries all the risk. Reading a list of issue labels,
nothing told a maintainer which flow ends with a machine pushing to `main`.

### Decision

Name each flow by its actor pair — who reviews, who merges. Both flows are
AI-reviewed, so the names differ in the second half, which is the axis that
matters.

| Surface | was | is |
|---|---|---|
| Input / label | `auto-review` / `ai-auto-review` | `ai-review-ai-merge` |
| Input / label | `pre-preview` / `ai-pre-preview` | `ai-review-human-merge` |
| Job id | `auto_review` / `pre_preview` | `ai_review_ai_merge` / `ai_review_human_merge` |
| Gate script | `check-auto-review-gate.sh` / `check-preview-gate.sh` | `check-ai-merge-gate.sh` / `check-human-merge-gate.sh` |
| Gate env var | `INPUT_AUTO_REVIEW` / `INPUT_PRE_PREVIEW` | `INPUT_AI_REVIEW_AI_MERGE` / `INPUT_AI_REVIEW_HUMAN_MERGE` |
| `post-auto-review-block.sh` `MODE=` | `auto-review` / `pre-preview` | `ai-merge` / `human-merge` |
| `onboard-consumer.sh` flag | `--auto-review` / `--pre-preview` | `--ai-review-ai-merge` / `--ai-review-human-merge` |

Precedence is unchanged: an issue enabling both runs `ai_review_human_merge`
and suppresses `ai_review_ai_merge`. Under the new names that reads as a
sentence rather than needing the comment that used to explain it.

### Consequences

+ **Deprecated, removed in v3:** the inputs `auto-review` / `pre-preview`,
  the labels `ai-auto-review` / `ai-pre-preview`, and the output
  `auto-review-enabled`. Each gate script honours the old spelling and emits
  a `::warning::` annotation naming the replacement. Test-only stub inputs
  and assertion outputs were renamed outright — their only consumer is this
  repo's own act suite.
+ `ensure-issue-labels.sh` creates only the new labels. Old labels already
  present are never deleted (the gates still honour them) and the pipeline
  never mutates labels on an issue — `docs/CONSUMER-SETUP.md` documents the
  bulk relabel for a maintainer to run.
+ Design history under `docs/superpowers/`, released `CHANGELOG.md` entries,
  and the bodies of ADR-002 and ADR-004 keep the old names. Supersession is
  a follow-on entry, never an edit. **A grep for `pre-preview` still returns
  hits after this lands, by design.**
+ ADR-006 lists six consumer repos; flowhub, FlowHub-CAS-AISE and
  agent-action-sandbox pin `@main` and pick this up on merge with no action
  from them. That is why the inputs and labels are aliased rather than cut.
+ `claude-implement.yml`, the v1 compatibility shim, keeps its public input
  and output **keys** v1-spelled — that is its purpose — and only moves its
  values to the renamed downstream outputs.

> **Amended 2026-12-24 (#379):** the shim now forwards every
> `agent-implement.yml` input and secret, so it also declares the newer
> inputs, including the v2-spelled `ai-review-ai-merge` and
> `ai-review-human-merge`. A
> `workflow_call` caller that passes an input the shim does not declare fails
> hard, and current docs tell consumers to pass them. Its output keys stay
> v1-spelled. The removal horizon moves from v2 to v3, together with the
> `.claude-auto-merge-blocklist` rename (`docs/FACTORY-MAP.md`).

---

## ADR-010 — Milestone selection in `/new`; roadmap/parked carry no milestone (2026-09-09)

**Status:** Accepted
**Tracking:** none — direct change, no issue

> **Amended 2026-11-19:** the `none` option and the zero-milestone
> `general-<month>-<year>` offer no longer hold (#645, ai-instructions#61). `backlog`
> is the default milestone: it replaces `none`, it is what a silent or declined
> answer and zero active milestones resolve to, and it is not counted as an active
> milestone. A missing `backlog` is reported, never created. The proposal ordering,
> the sort rule and the silent single assignment stand.
>
> **Amended 2026-10-04:** "midday UTC" below no longer holds. GitHub keeps only the
> date of a milestone's `due_on` and stores any time as `T00:00:00Z` — a midday write
> to `agent-workflow` milestone #5 read back as midnight. `/new` and `/milestone`
> now send `T00:00:00Z`, so the read-back matches the request.
>
> **Amended 2026-11-19 (#644):** "roadmap/parked carry no milestone" no longer
> holds. Every open issue now has a milestone, and unscheduled, parked and
> roadmap work lives in a standing `backlog` milestone
> (freaxnx01/ai-instructions#61). `/parked repark` and `/roadmap defer` **move**
> the issue to `backlog` instead of stripping its milestone, and stop with a
> pointer to `/milestone new backlog` when it is missing. `repark` still records
> `milestone-was:`, except when the issue was already in `backlog`. `unpark`
> offers that record back and otherwise leaves the milestone untouched, reporting
> where the issue sits from its own read-back rather than assuming `backlog` (a
> hand-parked issue keeps the milestone it had, a legacy one may have none).
> `/milestone triage` walks `backlog` minus
> `parked`/`roadmap`, plus every issue with no milestone. On Azure DevOps,
> `backlog` is the root iteration, and `repark`/`unpark` carry the same round
> trip under the name `iteration-was:` — written as its own comment, because
> `azdo_comments` strips the HTML a multi-line body arrives in and would glue a
> second line onto the reason. The "Consequences" bullets about stripping
> describe the old behaviour.

### Context

`/new` set a milestone only when the notes named one, and otherwise neither set
one nor asked. Every issue therefore arrived un-milestoned and had to be picked up
later by `/milestone triage`. The ask was for a *proposed* milestone at filing
time, pre-selected but overridable.

Two ways to derive a default were considered and rejected. Inferring
`general-<month>-<year>` from today's date hardcodes this org's milestone naming
into a public, general-purpose command set, where it silently never matches. A
per-repo config file (`defaultMilestone`) is portable and explicit but introduces
a config mechanism agent-workflow does not have, an onboarding step to write it,
and a monthly edit to roll it forward.

Sorting by nearest due date was also considered and is **provably wrong**: in
August 2026 the open milestones were `customer-a-august-2026` (due 08-10),
`baloise-august-2026` (08-23) and `general-august-2026` (08-30), so it would have
proposed a customer milestone for general work for three weeks.

### Decision

+ **No stored and no inferred default. The ordering *is* the proposal.** `/new`
  lists the open milestones sorted soonest-due-first, plus `none`, and the first
  entry is pre-selected. Nothing to configure, nothing to go stale next month, and
  identical on both forges.
+ **`none` is always offered and is a legitimate answer.** `roadmap` and
  `🧊 parked` issues are *defined* by having no milestone, so the option to
  decline a milestone can never be removed.
+ **Pre-selecting does not violate `/milestone triage`'s "No default milestone, no
  inferring".** That rule forbids assigning *without an explicit answer*. `/new`
  still requires one — silence is never an assignment — so triage's rule needed no
  edit. This is written into `/new` so a future reader does not "fix" the apparent
  contradiction.
+ **Sort milestones locally, never with the API's `sort=due_on`.** GitHub's
  `sort=due_on&direction=asc` returns **undated** milestones **first**, which would
  put an undated milestone in the pre-selected slot ahead of a dated one. Use
  `sort_by(.due_on // "9999")` — the sentinel idiom the Forgejo sections already
  used. Folded into **every GitHub call site**: `/milestone list`,
  `/milestone triage` Phase 2, `/roadmap promote`'s failure list, `/issues pick` and
  `/triage pick`. All five are lists a human reads to choose a milestone, so one
  milestone set is never displayed in two different orders. The Forgejo sides of all
  five already used the sentinel — the GitHub calls were the outliers.
+ **Zero open milestones → offer to create `general-<month>-<year>`**, due the
  **30th clamped to the month length** (matching `general-july-2026` /
  `-august-2026` / `-september-2026`, two of which are deliberately not month-end),
  midday UTC. **Confirm first** — this keeps the existing "never create a milestone
  silently" rule intact instead of carving an exception into it. Declining files the
  issue with no milestone and never aborts issue creation. The month name is
  locale-pinned (`LC_ALL=C date +%B | tr 'A-Z' 'a-z'`); bare `date +%B` returns
  `September` capitalized even on an English-ish setup and a translated name
  elsewhere, either of which forks the naming permanently on first use. Note this
  makes the convention a **creation template only, never a matcher** — the thing
  rejected above.
+ **Exactly one open milestone → assign it silently**, but the read-back must report
  it. A silent assignment is always visible, never implicit.
+ **A roadmap or parked issue carries no milestone**, enforced *downstream* rather
  than guessed at filing time: `/roadmap defer` and `/parked repark` strip it. `/new`
  does not attempt to detect that intent from raw notes.
+ **`/parked repark` records what it stripped**, as a `milestone-was: <name>` second
  line in its own reason comment, and `/parked unpark` reads it and **offers** the
  milestone back — asking first, never restoring silently, and never recreating a
  milestone that has since been closed or deleted. The second line is deliberate:
  every reason read-back in `/parked` takes `split("\n")[0]`, so the bookkeeping
  line stays invisible to `/parked list`. `/roadmap defer` does **not** record
  anything, because `/roadmap promote` already requires the target milestone to be
  named explicitly — nothing is lost there.

### Consequences

+ **The roadmap/parked invariant is only partially enforced.** Nothing in the
  command set *adds* those labels — they are applied by hand in the web UI, so
  there is no chokepoint. `defer` and `repark` are the only hooks; an issue labelled
  by hand keeps its milestone. A reporting check in `/roadmap list` and
  `/parked list` would close the gap and is deliberately not part of this change.
+ **`/milestone triage` structurally cannot surface a violation** — it filters
  `roadmap` and `🧊 parked` out of the un-milestoned gap before looking, so an
  issue that wrongly *has* a milestone is invisible to it.
+ Picker UIs cap at four options, so above three open milestones `/new` falls back
  to a numbered plain-text list naming the first entry as the proposal.
+ `gh issue edit --remove-milestone` on an issue with no milestone is a no-op that
  exits 0 (verified 2026-09-09), so `defer`/`repark` run it unconditionally.
+ **`/parked unpark` is only a partial inverse of `repark`.** It offers the recorded
  milestone back, but a park → unpark round trip across a milestone's closure ends
  un-milestoned by design: the recorded name is reported and skipped rather than
  recreated.
+ A closed `general-<month>-<year>` makes "zero open milestones" true while the
  create returns `422 already_exists`. `/milestone new`'s rule applies verbatim —
  report the existing milestone and stop, no variant name, no reopen path.
+ The `tea` milestone-removal form is taken from tea's source, not a live run —
  the same epistemic status every other `tea` flag in these commands carries.
+ A milestone stripped by hand in the web UI, or by `/roadmap defer`, is not
  recoverable through `unpark` — only `repark` writes the `milestone-was:` line.

---

## ADR-011 — The handoff overview is a derived index, in two places (2026-09-09)

**Status:** Accepted
**Tracking:** none — direct change, no issue

### Context

`/handoff` writes one committed `.claude/handoff-<branch-slug>.md` per branch. That
scales to a board of parallel sessions — several worktrees of one repo, plus several
repos, each with its own agent — but it gives no way to *see* the board: you have to
know a branch's name before you can find its handoff, and nothing tells you which
other branches are parked. The ask was a central overview carrying the worktree /
branch name and the resume prompt, plus a way to hand off and pick up every open
session at once when the sessions are Herdr panes.

A live check of the Herdr session at the time showed agents in four different
repositories, so "all open sessions" is not a per-repo concept.

### Decision

+ **The overview is derived, never authored.** Every `/handoff` and `/pickup`
  regenerates it from the per-branch files on disk via
  `scripts/lib/handoff-index.sh`. The committed per-branch files remain the source
  of truth; the index is a view. An append-a-row index cannot survive the Herdr
  fan-out — N sessions writing at the same moment would lose each other's rows —
  whereas regeneration is idempotent by construction.
+ **Two locations, both generated by the same run.** `.claude/handoffs.md` covers
  one repo across all its worktrees; `~/.claude/handoffs.md` covers the machine,
  one marker-delimited section per repo. Only the calling repo's section is
  rewritten, so a repo regenerating its own section cannot corrupt another's.
  Sections are ordered by repo path so the file is byte-stable regardless of which
  repo regenerated last.
+ **Neither index is committed.** `.claude/handoffs.md` is gitignored. A tracked
  central file would reintroduce exactly the fixed-shared-path failure the
  branch-slugged naming exists to avoid: N worktrees, N divergent copies, and
  cross-contamination on every rebase.
+ **Rows are keyed by branch**, with the worktree as a convenience column — the
  branch travels with a clone, `.worktrees/<name>` does not. A handoff whose branch
  is checked out nowhere still gets a row, marked *not checked out*.
+ **Herdr fan-out acts only on `idle`/`done` agents.** `working` is mid-turn and a
  handoff would freeze a half-finished phase; `blocked` is parked on a dialog only
  the user can answer; `unknown` is not evidence of anything. All three are skipped
  and reported, and the fan-out never waits for one to settle.
+ **`/pickup all` reuses live panes only.** It never splits a pane or starts an
  agent; orphaned handoffs are printed with a copy-paste resume line. A pane the
  session did not open belongs to the user.
+ **A handoff is never committed to `main`.** Step 5 of `/handoff` commits and
  pushes without asking, which across a fan-out could put a child on the default
  branch — so on `main` the file stays uncommitted and the report says so, rather
  than pushing past branch protection.

### Consequences

+ The index makes stale handoffs visible for the first time — the first real run
  surfaced two committed handoff files for branches merged weeks earlier, plus the
  pre-slug legacy `.claude/handoff.md`. Listing them is the intended behaviour;
  cleaning them up is a separate pass.
+ `hooks/handoff-resume.sh` still reads the legacy unslugged `.claude/handoff.md`,
  so the `SessionStart(clear)` injection is already blind to branch-slugged
  handoffs. This change does not fix it — deliberately parked, tracked in `TODO.md`.
+ The machine-wide file is machine-local by nature: it names absolute paths and is
  never committed, so it does not travel to another clone. The per-branch handoffs
  still do.
+ Row content is lifted out of the handoff's `## Resume:` heading and its
  `**Next step:**` paragraph. A handoff written without them still gets a row —
  title falls back to the first non-empty line, next step to "read the file" — but
  the index is only as useful as those two lines.
+ Layer-1 coverage is `tests/run-handoff-index-tests.sh` (34 assertions over
  throwaway git repos: dedup across worktrees, orphan branches, the legacy name,
  section upsert, idempotency, empty-repo removal, and the lock on the
  machine-wide file — held-lock timeout, stale-lock reclaim, release on exit).
  The lock's retry count and sleep are env-tunable
  (`HANDOFF_INDEX_LOCK_ATTEMPTS` / `HANDOFF_INDEX_LOCK_SLEEP`) for the sole
  reason that testing the timeout otherwise costs ten seconds of sleeps, which
  would blow the suite's sub-five-second budget. No `herdr` mock is needed —
  the script touches only git and the filesystem; the fan-out itself is prompt-level
  policy in the two command docs.

---

## ADR-012 — Azure DevOps as a third forge: work items, iterations, PRs (2026-09-09)

**Status:** Accepted
**Tracking:** none — direct change, no issue

### Context

The issue commands were consolidated out of `gh:`/`fj:` namespaces into
forge-agnostic files with one section per forge (#198/#199). Supporting Azure
DevOps is therefore a third `## Azure DevOps` section in the 12 issue-related
commands, not an `ado:` namespace — the question is only what the ADO objects
*map to*, since three of them have no clean counterpart.

**Work items are project-scoped.** A repo does not own them, so "the current
repo's issues" — which both existing forges read straight off the git remote —
has no direct translation and must be *chosen*.

**Milestones have three candidate mappings**, and two are on the wrong axis.
`docs/glossary.md` defines a milestone as the *when does this ship* axis carrying
a due date, distinct from an epic (*what work, what scope*) and a label (*a filter
tag*). Area Path is a what-component axis, i.e. label/epic territory; a parent
Feature or Epic work item is the epic axis the glossary explicitly excludes.

**State and type names are not fixed.** They come from the project's process
template: Basic uses `To Do / Doing / Done`, Agile `New / Active / Resolved /
Closed`, Scrum `New / Approved / Committed / Done / Removed`. Any hardcoded
"closed states" list is therefore wrong on some templates, and
`az boards work-item create --type` is a required argument with no portable default.

### Decision

+ **Detect ADO from the hostname alone, before any auth probe.** `dev.azure.com`,
  `ssh.dev.azure.com` and `*.visualstudio.com` collide with nothing, so there is no
  ambiguity for a login check to resolve, and an unauthenticated machine still
  routes to the ADO section — which is where a missing PAT gets reported, instead
  of falling through to "unknown host" and naming the wrong CLI. Precedent: the
  existing `github.com` fallback already detects without auth.
+ **`detect_forge` keeps its two-field `"<forge> <host>"` contract** and gains only
  `azdo <host>`. Org/project/repo come from a separate `resolve_azdo_context`,
  because widening the return value would break the 12 commands that parse it.
+ **`resolve_azdo_context` returns variables (`AZDO_ORG`/`AZDO_PROJECT`/`AZDO_REPO`),
  not a line to split.** An ADO project name may contain spaces, arriving as `%20`
  in the remote URL; the space-separated echo idiom would split such a name in half
  at every call site.
+ **Scope by Area Path matching the repo name**, with an explicit guard and no
  automatic fallback. When the query returns nothing, the command checks whether a
  matching area exists and says so, then *asks* before widening. Silently widening
  to project-wide would present other repos' work as this repo's, which in a
  multi-repo project — the common ADO layout — is worse than an empty list.
+ **Milestone maps to Iteration Path.** It is the only candidate on the right axis,
  it carries dates, and a work item has exactly one — preserving "at most one
  milestone per issue".
+ **Derive closed states and valid types from project metadata**, via
  `az devops invoke --area wit --resource workitemtypes`, using each state's
  `category` (`Completed`/`Removed` mean not-open). Categories are
  template-independent where state names are not, and the same single call also
  answers the work-item-type question `/new` faces.
+ **PRs map to Azure Repos PRs, keyed on `active`.** The status vocabulary is
  `active`/`completed`/`abandoned` with no `open`, and WIP means an **active**
  linked PR.
+ **Derive PR↔work-item links from the first-class link API**
  (`az repos pr work-item list`), iterating active PRs rather than work items.
  This *replaces* Forgejo's `closes|fixes|resolves #N` regex scrape with an exact
  lookup — the one place ADO is better than both existing forges.
+ **Out of scope, deliberately: the hybrid host case** — boards in ADO, code on
  GitHub. `detect_forge` keys off the remote, so such a repo detects as `github`
  and never reaches the ADO path. Supporting it means splitting "code host" from
  "work-item backend" as orthogonal axes, reshaping dispatch in all 12 commands.
  Recorded here so the limitation is known rather than rediscovered.

### Consequences

+ `/issues` is the only command carrying an ADO section for now — a deliberate
  seam, taken so a wrong scoping model would surface on one file instead of twelve.
+ **The seam is explicit, not implicit: all 11 other commands carry a stop-guard.**
  Left unguarded, their sections would be `## GitHub` / `## Forgejo` /
  `## Unknown host` with *nothing matching* `azdo` and nothing instructing the
  reader — so the closest section would get picked and `gh` would run against an
  Azure DevOps remote, failing confusingly on a read and aiming at the wrong forge
  entirely on a write. Each therefore has a `## Azure DevOps` section that names the
  forge, refuses the GitHub/Forgejo fallback explicitly, and stops. Unsupported and
  *safe*, rather than unsupported and silently wrong.
+ All 12 `## Unknown host` sections now name `az devops login` alongside
  `gh auth login` / `tea login add`, so an unmatched host no longer points at only
  two of the three forges.
+ **The other 11 commands' "Unknown host" sections still name only
  `gh auth login` / `tea login add`**, so an ADO user is pointed at the wrong CLI.
  `/issues` is updated; the rest are 11 one-line edits, not yet made.
+ **Flags and command names were verified by running `--help` against `az` 2.87.0
  with azure-devops 1.0.4; JSON field names, the `workitemtypes` response shape and
  the WIQL clauses were not, for want of a reachable organization.** That is the
  same epistemic status the `tea` sections carry, and this repo has been bitten by
  it once already (`tea issues create` takes `--description`, not `--body`). The
  ADO section says so inline and carries a self-improving footer.
+ **`/milestone new` will be a two-step operation on this forge.**
  `az boards iteration project create` makes the node, but
  `az boards iteration team add` is what makes it assignable — step one alone
  yields an iteration nothing can be put in, so a naive port would report success
  and leave assignment broken.
+ **`/milestone list` changes shape on this forge: iterations nest, GitHub
  milestones are flat.** Compounding it, `--depth` defaults to **1** on both
  `az boards iteration project list` and `az boards area project list`, so a naive
  listing silently hides every nested sprint and area.
+ Iterations are **project-scoped**, so `/milestone new` mutates a tree shared by
  every repo in the project and likely needs project-admin rights, where the
  GitHub equivalent creates a repo-local object.
+ Iterations carry **two dates** (`--start-date`, `--finish-date`) against
  GitHub's single `due_on`.
+ **Tag writes have no `--tags` flag.** `az boards work-item create` takes tags only
  via `--fields "System.Tags=a;b"`, semicolon-delimited — relevant to `/new` when
  it sets `needs-enrichment`.
+ **Tag filters match the bare word `parked`, not `🧊 parked`**, to keep a
  non-ASCII literal out of a query string crossing `az`, REST and WIQL. A tag
  merely containing "parked" would also be dropped; acceptable under a
  one-parked-tag convention.
+ `/triage`'s "bugs first" ordering keys off a label today. On ADO the natural
  signal is the work item **type** (`Bug` vs `User Story` vs `Task`) and a `bug`
  tag may not exist at all — a semantic decision left for whoever ports `/triage`.
+ A third section makes these command files roughly 1.5× longer, and `/issues` is
  now ~410 lines. Noted as a structural cost of the one-file-per-command,
  one-section-per-forge shape; no restructuring proposed here.

---

## ADR-013 — Moving major tag updated by `release.yml`, forward-only (2026-09-10)

**Status:** Accepted
**Tracking:** [#261](https://github.com/freaxnx01/agent-workflow/issues/261)

### Context

Consumer repos pin the reusable workflow by major tag (`agent-implement.yml@v1`),
the convention `actions/checkout` and friends use — a moving tag that is meant to
track the newest `v1.*.*` release. Nothing moved it. It was updated once by hand
(#261, 2026-08-18: `v1` → `v1.11.1`) and the drift came straight back within a
week: `v1.12.0` and `v1.13.0` both shipped and `v1` followed neither, leaving it
159 commits behind `main`. Staleness is silent by construction — runs stay green,
consumers just execute old code — and it has already cost one consumer real
money: `classify-turns.sh` does not exist at `v1`, so a `@v1` consumer silently
got `max_turns: 30` and burned five dispatches (~$3.50) chasing what looked like
a model/plan problem before anyone suspected the pinned ref.

Two places could own the move: the `justfile`'s `push-release` recipe (the
obvious place), or `release.yml` (the workflow the tag push already triggers).

### Decision

**Extend `release.yml`, not the `justfile`.** A new `update-moving-tag` job runs
`scripts/update-moving-tag.sh` after the `release` job succeeds, force-updating
`refs/tags/v<major>` to the pushed commit.

`push-release` was rejected because it runs `git push origin main "v$v"` —
it assumes the release is cut from `main`. `v1.12.0` and `v1.13.0` were both cut
on the `backport-v1.12.0-claude-timeout` branch, so whatever produced them was
not this recipe; a fix living there would have missed exactly the two releases
that caused the current gap. `release.yml` fires on the tag push itself, from
whatever branch the release was cut on, which is precisely the case the
`justfile` route misses. A local recipe is also opt-in — the failure mode is a
human not running a step, so the fix must not be another step a human has to
run. A scheduled reconciler was also considered and rejected: it repairs drift
after the fact rather than preventing it, leaving a window where consumers run
a stale pipeline, and adds a second source of truth for where `vX` should point.

**Forward-only, by design.** Releases are not always cut in ascending order — a
late hotfix can land on an older line after a newer release already shipped
(exactly what happened with the backport branch). The script therefore moves
`vX` to the pushed tag **only if** that tag is the highest non-prerelease
`vX.*.*` tag that exists, comparing with `sort -V` (semver, not lexical — an
earlier bug class this guards against: `v1.9.0` sorts after `v1.10.0`
lexically). Anything else is a **skip**, and a skip exits `0`: a non-zero exit
would fail the release workflow on a perfectly legitimate hotfix, which is worse
than the drift this ADR fixes. The moving tag may therefore end up pointing at a
commit that is not an ancestor of `main` — that is correct, not a bug: the tag
follows the newest *release*, and a backport release is still a release. "What
is released" is answered by the tags, never by `main`.

### Consequences

+ `@v1` consumers now pick up a new pipeline release on their next dispatch,
  automatically, with no review step and no human action.
+ `v1` and `main` can diverge indefinitely. A consumer (or maintainer) asking
  "what does `v1` run?" must read the tag, not assume it tracks `main`.
+ The one-time catch-up (`v1` `v1.11.1` → `v1.13.0`) is **not** performed by this
  change — it force-updates a tag every consumer follows and stays a deliberate,
  manual maintainer action, tracked on #261.
+ Logging the resolved pipeline ref in run output (so "which version am I
  running?" is answerable from a log) and offering consumers exact-pin +
  Dependabot are both out of scope here and filed separately from #261.

---

## ADR-014 — The PR search is a prefilter; the issue link is verified (2026-09-13)

**Status:** Accepted
**Tracking:** [#343](https://github.com/freaxnx01/agent-workflow/issues/343)

### Context

`find-pipeline-pr.sh` locates the PR a run opened by asking GitHub search for
`closes #N in:body`. That query does not mean what it reads like. Search has no
phrase semantics here: it tokenises the expression and drops the `#`, so `#11`
reduces to `11` and the result set contains **every** open PR whose body
mentions the bare number anywhere — a line number, a cell index, a viewport
width. `select_from_json` then filtered on draft status and author, but never on
whether the candidate had anything to do with the issue, so the first
false positive won.

This is not theoretical. On `game-wipfelkratzer#11` the run finished `success`
with `ai:done` and no branch and no PR — 59 turns and $2.76 of work that died
with the runner. `verify-or-recover-pr.sh` exists to salvage exactly that case
(“run completed but no PR was opened” is the largest measured failure class in
the fleet, 24 of 48), and it stood down because `find-pipeline-pr.sh` told it a
PR already existed. The PR it had found was #28, which closes #13; it matched on
the phrase “chairs at cells 5 and **11** next to the stair opening”.

The existing tiebreaker made this worse rather than better: “highest-numbered
draft wins” picks *among* the false positives instead of excluding them. And
[#249](https://github.com/freaxnx01/agent-workflow/issues/249)'s retry loop
guards only the opposite failure — an empty result from search-index lag — and
stops at the first selection, so a false positive is never reconsidered.

The cost is asymmetric, which decides the design. A false negative is cheap and
self-correcting: salvage runs, and at worst opens a PR that already existed. A
false positive silently discards a run's entire output and reports `success`,
indistinguishable from a real one in both the run report and `/ai-stats`.

### Decision

**The search result is a prefilter, not an answer.** Every candidate is verified
before it counts as “the PR for this issue”. Two signals, either sufficient:

1. `closingIssuesReferences` contains the issue, **scoped to this repository** —
   the same number in another repo does not count.
2. A closing keyword for the issue in the body:
   `\b(close[sd]?|fix(es|ed)?|resolve[sd]?)\s+#N\b`, case-insensitive. The `\b`
   is load-bearing: without it `Closes #420` satisfies issue 42.

Both fields ride along on the `gh pr list` request that was already being made,
so verification costs **no additional API calls**.

### Consequences

+ A candidate satisfying neither signal is discarded even though search returned
  it. For `verify-or-recover-pr.sh` that means salvage runs — the safe direction,
  per the asymmetry above.
+ **Signal 2 is not a mere fallback; on this pipeline it is the only signal that
  ever fires.** GitHub forms no closing-issue reference for a PR authored by the
  github-actions app ([#303](https://github.com/freaxnx01/agent-workflow/issues/303)),
  so a pipeline PR reaches this code with `closingIssuesReferences: []` and is
  matched on its body alone. Removing the body check as redundant would break
  every run. Signal 1 covers PRs opened under other identities and is kept
  because it is the stronger evidence when it is present.
+ The pipeline's PR body **must** contain `Closes #N`. That was already true —
  the search query depended on it — but it is now a correctness requirement
  rather than a search hint, and the agent instructions state it explicitly.
+ Fixtures for this script must carry `body` and `closingIssuesReferences`; one
  without them no longer resembles a real response. This reached beyond the test
  file: the canned `PIPELINE_PRS_JSON` that `agent-implement.yml` emits under
  `stub-review-verdict` had to gain a `Closes #<issue>` body, since the stub is
  now subject to the same predicate as a real response.

**Amendment (2026-12-18, [#303](https://github.com/freaxnx01/agent-workflow/issues/303)):**
the consequence "Signal 2 is the only signal that ever fires" rested on a premise that
measurement did not confirm. 192 of 199 `app/github-actions`-authored PRs with a closing
keyword carry the reference, so Signal 1 normally fires on pipeline PRs too. Signal 2
stays required, because the reference can be missing: one of the seven had a malformed
keyword, and the other six are all from one private sandbox repository, where
App-authored PRs are linked. Why is not established. Closing a PR is not the cause: a
second count on 2026-12-30 found 24 of 29 closed ones still linked. The decision itself
is unchanged.

## ADR-015 — The unattended lane drives `/enrich` through a nested `claude --print` session (2026-09-21)

**Context.** `/autopilot` (#373) runs from a systemd timer. A timer runs a
process, not a slash command, so the driver is `scripts/autopilot.sh`. The
per-issue enrichment still has to be `/enrich`, because that command is where
the whole spec/plan/issue-body contract lives — reimplementing it in bash would
fork it.

**Decision.** Each issue gets its own nested `claude --print` session, invoked
with the prompt `/enrich <n> --quick --headless` on stdin and the working
directory set to that repo's managed clone. One session per issue, not one per
run: a single long-lived session would share one context across N enrichments,
and a mid-run context exhaustion would lose the whole batch.

**Verified.** On 2026-09-21, `printf '/commands\n' | claude --print` expanded
the custom command and returned a full listing of the 37 user-level and 3
project-level slash commands, confirming this install resolves custom slash
commands rather than treating them as literal prose. `printf '/enrich\n' |
claude --print` also expanded the custom command: the response demonstrated
concrete knowledge of `commands/enrich.md`'s actual content — it named the
`/enrich <issue-number> [--quick]` usage format verbatim and acted on the
command's own instructions by inspecting real repository state (issue #373's
body length, its labels, and the unpushed local commit `3feeb13`) rather than
describing `/enrich` in the abstract. It did not, however, emit the literal
`Issue number is required.` stderr line from the command's argument-parsing
bash block verbatim; instead, given no issue number, it used agentic judgment
to treat #373 as the likely target and reported that issue's state, offering
the same usage string as one of several suggested next steps. The command body
was executed, just not down the exact hard-stop branch the raw bash snippet
specifies — Claude interprets command markdown as a playbook, not as a literal
script interpreter, so it substituted a more helpful path for the missing-argument
case instead of exiting.

**Consequences.** The nested session inherits the wrapper's `--allowedTools`
list rather than an interactive permission prompt, so the tool set the headless
enrich may use is fixed at the wrapper. The driver learns the outcome by
re-reading the issue's labels, not from the session's exit code — see the spec's
"Dispatch" section.

## ADR-016 — The parked label is plain ASCII `parked` (2026-09-24)

**Status:** accepted. Supersedes the tag-filter rationale in **ADR-012**.

**Context.** Azure DevOps rejects emoji in tag names:

```text
az boards work-item update --id 2 --fields "System.Tags=🧊 parked"
→ ERROR: TF401407: The tag name is invalid. It contains invalid characters.
```

Rejected with and without the space. This is not a Unicode restriction — `übung`
stores fine; ADO refuses emoji specifically. So the label as previously spelled
**cannot exist** on that forge, by any client, and the convention did not port.

ADR-012 anticipated the symptom but got the cause wrong. It recorded:

> **Tag filters match the bare word `parked`, not `🧊 parked`**, to keep a
> non-ASCII literal out of a query string that crosses `az`, the REST layer and
> WIQL's own parser.

Two things turned out false when that was finally run against a live
organization (see `docs/ai-notes/2026-09-22-ado-manual-test-run.md`):

+ There is no emoji literal to keep out of the query, because the tag cannot be
  created in that form at all.
+ The stated cost of bare-word matching — that a tag merely *containing*
  "parked" would also be dropped — does not exist. WIQL's `CONTAINS` on
  `System.Tags` matches **whole tags** despite the operator's name: a `parked`
  filter leaves `unparked`, `parkedx` and `parked-later` untouched.

**Decision.** The label is **`parked`** on all three forges. It was the only
emoji-bearing label in the scheme — every other label `ensure-issue-labels.sh`
creates is already ASCII — so one rename buys portability and removes the
inconsistency rather than encoding it.

**Rejected: a per-forge mapping** (`🧊 parked` on GitHub and Forgejo, `parked` on
ADO). It avoids a migration, and a partial seam already existed in
`check-attempt-cap.sh`'s `PARK_LABEL`. Rejected because it makes every
label-touching command consult a mapping forever, to preserve decoration on the
one label in the scheme that carried any.

**Consequences.**

+ Existing repos migrate with `gh label edit '🧊 parked' --name 'parked'`. It must
  be a rename **in place**: delete-and-create would silently unpark every parked
  issue, which is precisely what the label exists to prevent.
+ `PARK_LABEL` keeps its override seam, defaulting to `parked`, so a consumer
  that has not migrated can export the old value.
+ ADR-012's tag-filter bullet stays as written. It records what was believed
  then; this ADR records what a live run showed instead.

## ADR-017 — An enriched ADO work item carries criteria and pointers, not the plan (2026-10-08)

**Status:** accepted

**Context.** `/enrich`'s GitHub path inlines the whole implementation plan into
the issue body, because the pipeline agent reads *only* that body.
`System.Description` on Azure DevOps is an HTML field (`type=html`, read live
from `<personal-org>` on 2026-10-08); there is no Markdown-format field,
and neither `python-markdown` nor `pandoc` is available.

**Decision.** On Azure DevOps the work item gets the original description, the
acceptance criteria, and pointers to the committed spec and plan. The plan is
not inlined, in any form.

**Why this is not a regression.** The "body alone is enough" rule exists for the
pipeline agent. agent-workflow's pipeline is implemented as GitHub Actions
workflows under `.github/workflows/`, with no Azure DevOps equivalent, so there
is no pipeline agent on this forge. The reader here is a human or a local
`/work` session, both with the repository checked out. Inlining a 40 KB plan
into an HTML field would solve a problem Azure DevOps does not have, and render
as an unformatted wall.

**Rejected.** Wrapping the Markdown in `<pre>` — preserves the GitHub contract
but produces an unusable work item. Converting Markdown to HTML — needs a
dependency the guardrails forbid adding unasked, and makes the write lossy.

**Consequence.** `/enrich` reports the paths and stops; it never claims the item
is dispatchable, because nothing dispatches it.

**Amended by ADR-025 (2026-11-23):** the "no Markdown-format field" premise no
longer holds. A Markdown-format work item carries the plan inline; this ADR
stays in force for HTML items only.

**Amendment (2026-11-02, #573).** A pipeline now runs on this forge: tagging a
work item `ai-implement` dispatches `scripts/azdo-pipeline-run.sh` from an Azure
Pipeline. The "no pipeline agent here" reason above no longer holds, but the
decision stands. The pipeline agent runs inside a checkout of the target
repository and reads the spec and plan the work item points to, exactly as a
local `/work` session does; the PoC's test item was written in that shape and
the agent implemented it from the pointed-to files
(`docs/ai-notes/2026-10-30-azdo-pipeline-poc-run.md`). The plan stays out of
the HTML field. The consequence changes accordingly: an enriched item **is**
dispatchable where the pipeline is installed; `/enrich`'s own wording is not
changed by the PoC.

**Amendment (2026-11-20, #651).** The pipeline now sizes the agent's turn budget
from the pointed-to plan **file**, not from the description. `classify-turns.sh`
counts `## Task` headings under an `## Implementation Plan` section, and a
description that cannot hold the plan cannot hold those headings either — so
every ADO run scored as un-enriched and took the 120-turn discovery default:
far too much for a one-task item, too little for a large plan.
`implement-azdo.sh` now resolves the pointer (`scripts/lib/azdo-plan-pointer.sh`),
reads the file with `git show "HEAD:<path>"`, and injects it as the `ISSUE_BODY`
of that one classifier call; the work item's own body is what the agent prompt
and `classify-agent.sh` still see. A missing or traversing pointer keeps the
unplanned default and says so on the `turns :` line. The decision stands: the
plan stays out of the HTML field, and the reader — human, `/work` session or
pipeline agent — reads it from the checkout.

## ADR-018 — The pause state is an open labelled issue, not a repo variable (2026-10-12)

**Status:** accepted

**Context.** A failure class like `out_of_credits` is repo-wide: the key behind
the agent is empty, so every dispatch fails the same way within minutes (#517 —
five runs, five `bug` verdicts, one dry key, noticed 15 hours later). Stopping
the next dispatch needs state that every job in every consumer repo can both
read and write.

**Decision.** The pause state is an **open issue carrying the
`pipeline-paused` label**. `pipeline-pause.sh` opens it, `check-pipeline-pause.sh`
reads it before the attempt cap and before either agent step, and closing it
clears the pause.

**Rejected: an `AGENT_PAUSED` repo variable written by the job.** The implement
job grants `issues: write` and `actions: write`; `GITHUB_TOKEN` has no variables
write scope at all, in any configuration. The variable survives as a *manual*,
read-only switch an operator sets with `gh variable set` — the gate honours it,
nothing in the pipeline can set or clear it.

**Rejected: cross-repo dedup.** Several repos sharing one key each raise their
own alarm and push once. Deduplicating would need a store none of them share.

**Consequence.** A pause is visible where the work is — in the issue list,
assignable, commentable, with the error text and the resume steps in the body.
"One alarm per pause" has to be enforced in the script instead of by the
storage: an existing alarm is updated in place, and a creation that loses a
race closes itself as a duplicate of the lowest-numbered winner. Every racer
reaches the same verdict from the same data, which is the closest thing to a
lock available here. A stale alarm pauses the repo until someone closes it.

**Corollary — a paused run reports a different heading.** `post-run-report.sh`
heads a pause class's report `## ai-implement paused` and stamps no status
label. `check-attempt-cap.sh` counts by `startswith("## ai-implement run")`, so
the paused run drops out of both the attempt and the non-start counters by
construction rather than by a filter that could drift. `/ai-stats` likewise
stops counting paused runs as runs — correct, since they did no work.

## ADR-019 — Untrusted run text is displayed, never state and never a trigger (2026-10-12)

**Status:** accepted

**Context.** ADR-018 made an open alarm issue the pause state. The first
implementation also kept the list of paused issues inside that issue's body,
next to the agent's error text, and classified `out_of_credits` from the error
message. Both let text an issue author or a tool output can influence steer
shared infrastructure: rewrite which issues a resume dispatches, or pause a
whole repo (#521).

**Decision.**

1. **The paused list is a label.** Every issue a pause stops carries
   `ai:paused`; `pipeline-resume.sh` lists open issues by that label. The alarm
   body is display-only, and the error text sits in one fenced block at its
   end.
2. **A pause needs evidence and a confirmation.** The evidence is structural:
   opencode's `APIError` event, HTTP status 402 or 403, request host
   `openrouter.ai` (a constant, not derived from configuration). The
   confirmation is the budget's own state, `check-openrouter-budget.sh`: a 402
   is confirmed by `exhausted` or `warn` on the key limit or the account
   balance, a 403 only by `exhausted` (the key limit used up). Without it a
   402 is a `rate_limit` (retry) and a 403 is `api_auth` (no retry).

**Rejected: a bot-authored comment holding the list.** It is still text to
parse, and identifying "the bot" differs between a GitHub App token and the
ambient `GITHUB_TOKEN`.

**Rejected: stricter sanitising of the marker block.** A strip list is only
complete until the next encoding; removing the parser removes the question.

**Consequence.** The "two pauses at once drop an issue" race is gone, because
adding a label is not a read-modify-write. A repo whose budget already reads
`warn` pauses on any provider 402, so a forged 402 can only pause a repo whose
money is in fact nearly gone; a 403 there — a moderation 403 an issue author
provokes included — stays `api_auth`. Only the opencode path can raise
`out_of_credits`. A label write can fail (a token without triage rights); the
issue is then named in the step summary and, on a new alarm, in the alarm
body, and must be re-dispatched by hand.

**Known gap.** This boundary holds against text, not against the agent. The
agent runs as the same user as the post-run steps, so it can append a forged
`APIError` line to opencode's output file, or rewrite the pipeline's own
scripts in the checked-out workspace before they run. Isolating the pipeline
from the agent is tracked in #535. Closed by ADR-020 for the pipeline's own
decisions; the residuals are listed there.

## ADR-020 — Agents produce evidence; a fresh gate job decides (2026-10-19)

**Status:** accepted

**Context.** ADR-019's known gap: the implement agent and the self-fix agent ran
with a bash tool as the same user, in the same job, as the steps that judged
them. They could rewrite `.claude-pipeline/scripts/`, forge the result stream or
the verdict, and write `$GITHUB_ENV` to run code in every later step (#535).

**Decision.** A job that runs an agent only produces job outputs. Every decision
— failure class, pause, retry, outcome, labels, run report, plan coverage,
verdict, merge envelope, promotion, auto-merge — runs in a gate job
(`implement_gate`, `ai_review_ai_merge_gate`, `ai_review_human_merge_gate`) on
its own runner, with fresh checkouts of the consumer repo (no persisted token)
and of `.claude-pipeline` at `pipeline-ref`. Outputs of steps that finished
before the first agent step are trusted; everything later is evidence. The
gates re-derive the PR, recompute plan coverage from the PR diff, bind the
verdict to the PR head and merge with `--match-head-commit`.
`tests/run-agent-isolation-tests.sh` enforces the layout.

**Rejected: re-checkout inside the same job** — `$GITHUB_ENV`, `$GITHUB_PATH` and
detached processes survive it. **Rejected: the agent as a separate user** —
brittle on self-hosted runners. **Rejected: artifacts for the evidence** — they
fail on a full artifact quota (#404); job outputs carry the few KB needed.

**Residual risk.** The evidence is still forgeable: a forged 402 can only pause a
repo whose budget already reads low (ADR-019); a forged verdict after self-fix
still has to pass the envelope, plan coverage, head binding and the required
checks branch protection enforces, but its quality judgement is not re-checked.
On persistent self-hosted runners the review jobs' pre-agent outputs are
evidence too (an earlier agent on the same machine can leave tooling in
`$HOME`), so those bounds (envelope, plan coverage, head binding, required
checks) apply even when no self-fix ran; `gate-runner-labels` moves only the
gates, not the producer jobs.
The agents' own write tokens can push and enable auto-merge directly, bounded
only by branch protection. On persistent self-hosted runners an agent can leave
changes for a later job; `gate-runner-labels` moves the gates elsewhere. See the
spec `docs/superpowers/specs/2026-10-19-agent-isolation-gate-jobs-design.md`.

**Amendment (2026-11-19, #592).** Two residuals above are narrowed. Moving the
gates off the agent's machine is no longer the consumer's to remember: when
`runner-labels` is not a GitHub-hosted image and `gate-runner-labels` is empty,
the implement job refuses before the agent starts
(`scripts/check-gate-runner-isolation.sh`, a pre-agent step ADR-023 reports).
The check tests for hosted image labels rather than for `self-hosted`, because
custom labels alone reach a self-hosted runner. `allow-shared-gate-runner: true`
is the explicit opt-out for pools that start clean per job, and proceeds with a
warning. Two App-token mints also gained explicit `permission-*` scopes: the
`implement` job's pre-agent mint and `implement_gate`'s. The implement job's
token holds `contents`, `pull-requests` and `issues` write — plus `workflows`
only with `app-token-workflows-write` — and never `actions`, so the agent cannot
cancel its own run to skip the gate, which ignores cancelled runs.
`implement_gate`'s token is read-only except `issues: write`. The review jobs'
mints and `ai_review_ai_merge_gate`'s were out of #592's scope and still take
the full installation scope. Unchanged: the agents' write tokens can still push
and enable auto-merge, bounded only by branch protection.

**Amendment (2026-12-30, #638).** The review jobs' and both merge gates' mints in
`agent-implement.yml` are scoped too. None requests `actions: write`; `ai_review_ai_merge_gate`, which runs
no agent, requests `actions: read` because `gh pr checks` needs it. A failed mint
is a warning there as well; the gates' decision steps do not depend on it.
`agent-review.yml` still mints with the full installation scope.

## ADR-021 — The run report carries a machine-readable run marker (2026-11-10)

**Status:** accepted

**Context.** The run report `post-run-report.sh` leaves on the issue is the
pipeline's natural run record: it lives on the issue and survives the session.
It was human-readable only. `check-attempt-cap.sh` and `/ai-stats` recover what
they need by regexing the visible Markdown — D2 of
`docs/superpowers/specs/2026-09-23-attempt-cap-nonstarts-design.md` chose that
deliberately — and several facts a consumer needs were not in the comment at
all: the attempt number, the failure class as its own field, the retry
decision, the PR number, and whether the run counts as an attempt. The
consumers are bridge's issue-centric dispatcher (freaxnx01/bridge#368) and its
retry model, which takes the pipeline as the single source of truth
(freaxnx01/bridge#367).

**Decision.**

1. **One hidden line, at the end.** Every run report the GitHub pipeline posts
   ends with exactly one marker line, directly after the
   `[View workflow run](…)` line and separated from it by one newline. The
   prefix is the literal `<!-- ai-run:` plus one space, the suffix one space
   plus `-->`, and in between is a single compact JSON object:

   ```text
   <!-- ai-run: {"v":1,"attempt":2,"counts":true,"retry_attempt":1,"class":"task_failure","decision":"stop","status":"ai:failed","subtype":"error_max_turns","agent":"claude","model":"claude-sonnet-5","turns":60,"max_turns":60,"cost_usd":2.341,"duration_ms":612000,"pr":42,"run_url":"https://…","plan_coverage":"complete"} -->
   ```

2. **The fields of `v: 1`.**

   | Field | Type | Source | Present when |
   |---|---|---|---|
   | `v` | int | constant `1` | always |
   | `attempt` | int | `steps.attempt_cap.outputs.attempt` → `ATTEMPT` | the cap step ran **and** `counts` is `true` |
   | `counts` | bool | derived in the script | always |
   | `retry_attempt` | int | `inputs.attempt` → `RETRY_ATTEMPT` | always on GitHub (the input defaults to 1) |
   | `class` | string | `steps.classify_failure.outputs.class` → `FAILURE_CLASS` | the classifier ran |
   | `decision` | `retry`\|`stop` | `steps.retry.outputs.decision` → `RETRY_DECISION` | `Plan retry` ran (not on success) |
   | `status` | string | `$STATUS_LABEL` (`ai:done`/`ai:failed`/`ai:partial`) | non-empty; absent for a pause |
   | `subtype` | string | result JSON `.subtype` | always (`"unknown"` fallback, as the visible report) |
   | `agent` | string | `AGENT` | set |
   | `model` | string | `MODEL` | set |
   | `turns` | int | result JSON `.num_turns` | always |
   | `max_turns` | int | `MAX_TURNS` | set |
   | `cost_usd` | number | result JSON `.total_cost_usd` | always |
   | `duration_ms` | int | result JSON `.duration_ms` | always |
   | `pr` | int | `steps.verify_pr.outputs.pr-number` → `PR_NUMBER` | non-empty |
   | `run_url` | string | `WORKFLOW_RUN_URL` | always |
   | `plan_coverage` | string | `PLAN_COVERAGE` | non-empty |

3. **Omitted, never faked.** A field whose source is empty, or not the type the
   table names, is left out of the object. No `null`, no `0` stand-ins.
   Integers are emitted only for `^[0-9]+$`, `cost_usd` only for a value jq
   reads as a number.

4. **No free text.** No field carries `.result`, an error message, the issue
   title, or anything else an issue author or the agent writes. Every string is
   an enum the pipeline produces (`class`, `decision`, `status`, `subtype`,
   `agent`, `plan_coverage`), a model id from triage, or the run URL.
   `has_plan` is deliberately absent from v1 — it would inherit #532.

5. **The marker cannot break out of its comment.** It is built with `jq -nc`
   from `--arg` / `--argjson` values, then every `<` and `>` in the compact
   JSON is replaced with the JSON escapes `<` / `>`. Compact JSON has
   neither character outside string values, so the substitution is lossless and
   a parser decodes the original back exactly; the result can never contain a
   second `-->`. jq escapes quotes and control characters but not `<` / `>`,
   which is why this step exists (ADR-019: run text is never state).

6. **`attempt` vs `retry_attempt` vs `counts`.** `attempt` is the **cap's
   lifetime count** — the number counted from prior `## ai-implement run`
   reports, excluding non-starts and pauses, which is the one that parks the
   issue. `retry_attempt` is the position in the **automatic retry chain**
   started by one dispatch (`inputs.attempt`, restarted by a fresh label
   dispatch), which drives the retry-policy caps. They are different numbers
   and carry different names so neither can be mistaken for the other.
   `counts` answers the cap's own question, so consumers need not re-implement
   it: `false` for a pause class, `false` for a non-start (`turns == 0` **and**
   `cost_usd == 0`, or the rejected headless ask of #525, which does turns and
   spends money but is still not an attempt at the work, or a pipeline-token
   expiry of #974, `class` `token_expired`, which ends on the pipeline's own
   credential), `true` otherwise. `attempt` is omitted when `counts` is
   `false`, because the cap computes its number before the agent runs and a
   non-start or pause would otherwise carry the same number as the next real
   run — this way every attempt number appears on exactly one marker. It is
   also omitted when the cap step did not run (stub runs, `max-attempts: 0`, a
   pause gate); consumers then fall back to counting reports.

7. **Versioning.** Adding an optional field is not a bump — consumers ignore
   unknown fields, and that is how #559's context and cost fields will land.
   Renaming a field, removing one, or changing its type or meaning bumps `v`.
   A consumer that meets an unknown `v` treats the comment as having no marker
   and falls back to the visible report.

8. **Trust rule for consumers.** A marker is only as trustworthy as the comment
   it sits in, and on a public repo anyone can comment. Consumers MUST:
   (a) read markers only from comments authored by the pipeline's report
   identity — `Post run report` runs with `GH_TOKEN: ${{ github.token }}`, so
   that is `github-actions[bot]`; if the step ever switches to the App token the
   author becomes the App bot and this rule changes with it; (b) take the marker
   from the **last** line of the comment only, and at most one per comment;
   (c) treat an unknown `v` as no marker; (d) use the marker to display and to
   decide *not* to act, and treat any action it would trigger (a re-dispatch) as
   bounded by the same caps as a manual one.

9. **Azure DevOps emits no marker in v1.** PR #584 (merged 2026-11-10) gave the
   ADO path an in-job retry on the shared decision table and a
   `## ai-implement run (…, Azure DevOps) — attempt N` report after every
   attempt, which `check-attempt-cap.sh` counts via `forge.sh`'s HTML-to-text
   read path. The discussion field is HTML and Azure DevOps sanitizes stored
   HTML: whether an HTML comment survives the round trip is unverified, and
   #584's HTML-to-text read would have to preserve it. A consumer reading an
   ADO work item therefore finds no marker and falls back to "no run record".
   Attaching the same marker there is a separate issue, gated on a live
   round-trip check.

**Relation to D2 (attempt-cap non-starts).** D2 rejected a machine-readable
marker because it would change the record `/ai-stats` parses and break the
cap's promise to count "exactly what the statistics count". This decision
**amends D2, it does not reverse it**: the visible report is byte-identical —
golden files in `tests/run-run-report-golden-tests.sh` prove it, and the marker
is deleted before the comparison — and `check-attempt-cap.sh` and
`scripts/lib/ai-stats.sh` are unchanged and keep parsing it. The marker is
purely additive.

**Rejected: changing the cap and `/ai-stats` to read the marker.** That would
create a second attempt counter able to disagree with the one that parks
issues. They keep parsing the visible record; moving them is a later, separate
choice.

**Rejected: writing the marker as a second comment, or editing the report
afterwards.** Both multiply the comments a consumer and the cap must reconcile,
and an edit can fail independently of the post.

**Consequences.**

+ `Post run report` runs after `Plan retry` has already slept and dispatched
  the next run, so the next run's cap check can read the comments before this
  report is posted and undercount by one. That is today's behaviour, not
  introduced here; the marker inherits it.
+ `decision: "retry"` means the *policy* chose to retry. If the re-dispatch
  call itself failed (`gh workflow run` 403), `Plan retry` exits 1 after
  writing its output, so the marker still says `retry`. The job log carries the
  error.
+ A run that posts no report has no marker (#567, a timeout). Consumers must
  treat "no marker for this run" as normal.
+ The raw comment body grows by roughly 400 bytes per run. Nothing a human sees
  changes: an HTML comment does not render.
+ Known gap, inherited from ADR-019: the agent runs with a token that may be
  able to post as `github-actions[bot]`, so the author filter in the trust rule
  holds against third parties, not against the agent (#535).
+ Recorded, not fixed here: `check-attempt-cap.sh` counts any comment starting
  with `## ai-implement run` regardless of author. A forged one can only *raise*
  the count — park sooner — so it fails safe.

## ADR-022 — The AI review comment carries a machine-readable review marker (2026-11-13)

**Status:** accepted

**Context.** bridge's cockpit will offer **Merge** on agent PRs, gated on the AI
review verdict being `approve` *for the PR's current head SHA*
(freaxnx01/bridge#382). The verdict was prose only: `review-pr.sh` posts a
comment opening with `<!-- review-pr:<sha> -->` and the line
``## Automated review — verdict: `approve` ``, and `post-auto-review-block.sh`
posts a separate "Review held: self-fix exhausted after N/M iteration(s)" status
comment. A consumer would have to regex both, and the fields it actually needs —
the head SHA the verdict applies to, how many concerns block versus nit, whether
the self-fix loop had passes left — are either absent or only recoverable from
rendered Markdown.

**Decision.**

1. **One hidden line, at the end.** Every review comment `review-pr.sh` posts on
   GitHub ends with exactly one marker line, directly after the
   trailing ``_Agent: … · head: `…`_`` line and separated from it by one
   newline. The prefix
   is the literal `<!-- ai-review:` plus one space, the suffix one space plus
   `-->`, and in between is a single compact JSON object:

   ```text
   <!-- ai-review: {"v":1,"verdict":"approve","head_sha":"5b669f4e2a1c8d3b9f0e7a4c61d82b35af907e14","blocking":0,"nits":1,"self_fix":{"iterations":1,"max":2,"exhausted":false}} -->
   ```

2. **The fields of `v: 1`.**

   | Field | Type | Source | Present when |
   |---|---|---|---|
   | `v` | int | constant `1` | always |
   | `verdict` | string | the verdict passed to `finish` | always; one of `approve`, `request_changes`, `block`, `review_failed` |
   | `head_sha` | string | `HEAD_SHA` | it is a full-length object name — `^([0-9a-f]{40}\|[0-9a-f]{64})$`, sha1 or sha256 |
   | `blocking` | int | concerns whose `severity` is not `low` | the result JSON holds a `concerns` array |
   | `nits` | int | concerns whose `severity` is `low` | same |
   | `self_fix.iterations` | int | `ITERATION` — fix passes applied *before* this review, `0` on the first | `SELF_FIX_MAX` is an integer (the workflow passes it only when `self-fix` is on and the cap is above `0`) |
   | `self_fix.max` | int | `SELF_FIX_MAX` | same |
   | `self_fix.exhausted` | bool | `verdict == "request_changes"` and `max > 0` and `iterations >= max` | same |

   `blocking` counts anything that is not `low` rather than only `high` and
   `medium`, so an unknown severity is never mistaken for a nit — it fails
   closed. The split matches the review prompt: `request_changes` needs at least
   one `high` or `medium` concern, and an `approve` may still carry `low` nits.

3. **Omitted, never faked.** A field whose source is empty or not the type the
   table names is left out of the object — no `null`, no `0` stand-ins. A
   `HEAD_SHA` that is not a full-length object name drops `head_sha` entirely
   rather than publishing a value a consumer could match a head against: an
   abbreviation is not one under item 5's equality, so a consumer holding the
   full head would read the marker as belonging to some other commit.
   `self_fix` is omitted as a whole when `SELF_FIX_MAX` is unknown; a
   non-numeric `ITERATION` falls back to `0`.

   Both review jobs pass `SELF_FIX_MAX` only when `self-fix` is enabled, so in
   the default configuration (`self-fix: false`) a `request_changes` first
   review carries no `self_fix` object at all — the PR is held immediately and
   no fix pass can follow, so there is no cap in force to report. A `self-fix:
   true` with a cap of `0` drops it too: the loop no-ops, and `exhausted` is
   defined `false` at `max: 0`, which would read as "passes remaining".

4. **No free text, and no breaking out of the comment.** No field carries the
   summary, a concern message, the `reason`, or anything else the agent or the
   PR author writes. Every string is either an enum the pipeline produces
   (`verdict`) or a SHA. The object is built with `jq -nc` from `--arg` /
   `--argjson`, then every `<` and `>` in the compact JSON is replaced with the
   JSON escapes `<` / `>` (ADR-021 item 5). Compact JSON has neither
   character outside string values, so the substitution is lossless and a parser
   decodes the original back exactly; the line can never contain a second `-->`.

5. **One marker per review comment, keyed by head SHA.** `post_or_skip` skips
   when a comment already marks the head (`<!-- review-pr:<sha> -->`), so a head
   carries at most one review comment and a marker never changes after posting.
   A re-review after a self-fix pass posts a *new* comment for the *new* head.
   The verdict for a head is therefore the latest marker whose `head_sha`
   equals that head — a plain, case-sensitive string equality of two
   full-length object names, never a prefix match (item 3 keeps abbreviations
   out of the field, so there is nothing to prefix-match). A consumer offering
   Merge requires both `verdict == "approve"` and that match, and treats
   everything else — including `block` and `review_failed` — as not approved.

   > **Amended 2026-12-19 (#507):** "a head carries at most one review comment"
   > no longer holds. `post_or_skip` now dedupes on head **and** verdict: a
   > re-run at the same head that reaches a *different* verdict posts a second
   > comment instead of stranding findings nobody has seen, and only a re-run
   > reproducing that head's current verdict still posts nothing. So a head may
   > carry several review comments, each with its own marker — one marker per
   > comment, and a posted marker is still never edited.
   >
   > The rest of the item is unchanged and is now load-bearing: **the verdict
   > for a head is the *latest* marker whose `head_sha` equals that head**, not
   > the first and not "the only one". A consumer that reads the first matching
   > marker — which the superseded uniqueness claim made look safe — will serve
   > a superseded verdict; it must take the last match. Comment bodies arrive
   > from the forge in chronological order, so "latest" is the last matching
   > marker in that order.

6. **`exhausted` describes the final review on a head, not "the PR is held."**
   The "Review held: self-fix exhausted after N/M iteration(s)" comment is posted
   later, by `post-auto-review-block.sh`, and stays human-readable only: it bears
   no marker, and this ADR does not change it. The last review on a head already
   knows `iterations` and `max`, so `exhausted` needs no later write. A self-fix
   loop that *aborts* (a failed fix step, a crashed re-review) leaves the last
   marker saying `exhausted: false` even though the PR is held — consumers must
   not read `exhausted` as "held". `verdict != "approve"` is the merge gate;
   `exhausted` is context for why.

7. **Versioning.** Adding an optional field is not a bump — consumers ignore
   unknown fields. Renaming a field, removing one, or changing its type or
   meaning bumps `v`. A consumer that meets an unknown `v` treats the comment as
   having no marker and falls back to the visible text.

8. **Trust rule for consumers.** A marker is only as trustworthy as the comment
   it sits in, and on a public repo anyone can comment. Consumers MUST:
   (a) read markers only from comments authored by the pipeline's review
   identities — the first review runs with `GH_TOKEN: ${{ github.token }}`, so
   that is `github-actions[bot]`; re-reviews are posted from the self-fix step,
   which uses `steps.app_token.outputs.token || github.token`, so where the repo
   configures the pipeline GitHub App the author is that App's bot;
   (b) take the marker from the **last** line of the comment only, and at most
   one per comment; (c) treat an unknown `v` as no marker; (d) use the marker to
   display and to decide *not* to act, and — because a PR can be pushed to
   between reading and acting — re-check the PR's current head SHA at action
   time rather than trusting the read. Known gap inherited from ADR-019 and
   ADR-021: the agent runs with a token that may be able to post as the same
   bot, so the author filter holds against third parties, not against the agent
   (#535).

9. **Azure DevOps emits no review marker in v1.** Same unverified round trip as
   ADR-021 item 9: the discussion field is HTML and Azure DevOps sanitizes stored
   HTML, so whether an HTML comment survives is untested. `render_review_marker`
   returns early unless `FORGE == github`; a consumer reading an ADO PR finds no
   marker. Attaching one there is a separate issue, gated on a live round-trip
   check.

**Relation to ADR-021.** This **extends ADR-021's pattern to a second comment
type; it does not amend ADR-021**, whose contract remains the run report's
alone. The two markers have different prefixes, different fields and independent
`v` lines. As there, the addition is purely additive: every byte the visible
review comment printed before is still printed, in the same order, and the
`<!-- review-pr:<sha> -->` idempotency marker is untouched.

**Rejected: appending the marker in the workflow after `review-pr.sh` runs.**
`render_comment` is the only place that builds the body, and `finish` already
has the verdict. A post-processing step would need the result JSON and the
self-fix state passed back out, and could fail independently of the post.

**Rejected: `blocking` = `high` concerns only.** That would read a PR held on a
single `medium` concern as having nothing blocking it, contradicting the
verdict in the same object.

**Rejected: forcing `github.token` on re-reviews so one author covers both.**
That would change who the self-fix push is attributed to — a visible behaviour
change well outside this contract. The trust rule names both identities instead.

**Consequences.**

+ The raw comment body grows by roughly 150 bytes. Nothing a human sees changes:
  an HTML comment does not render.
+ The first review reports `self_fix.iterations: 0` whenever the workflow passes
  a cap, which is the honest reading of "fix passes applied before this review" —
  not a claim that the loop ran. With `self-fix: false` — the default — no cap
  is passed and the object is absent, so "no `self_fix`" is the common case a
  consumer must handle, not an edge one.
+ A review comment that was never posted (the idempotency skip, a dry run, a run
  that died before `finish`) has no marker. Consumers must treat "no marker for
  this head" as normal and fall back to "not reviewed".
+ `review_failed` and `block` travel in the marker unchanged rather than being
  flattened into "not approved", so a consumer can tell "the reviewer refused"
  from "the review could not run" when it explains why Merge is unavailable.

## ADR-023 — A failure before the agent starts is reported on the issue (2026-11-13)

**Status:** accepted

**Context.** Every reporting path in `agent-implement.yml` lives in
`implement_gate`, whose `if:` is
`!cancelled() && needs.implement.outputs.agent-eligible == 'true'`.
`agent-eligible` requires `steps.agent_reached.outputs.reached == 'true'`, and
that step is the last one before the agent. A failure at any earlier step of the
`implement` job — the token mint, either checkout, `Ensure toolchain`, the
classifiers, triage, or the job's own `timeout-minutes` — therefore skips the
gate by design and leaves **no** trace on the issue: no comment, no run marker,
no label change. The issue keeps `ai-implement` and reads as "still running".

Seen on 2026-11-11: freaxnx01/bridge#366, run 43042982652, where apt could not
resolve `azure.archive.ubuntu.com` while installing ripgrep (exit 100). The job
went red in about five minutes and the operator found out from the Actions list.
This is exactly the "nothing happened, without a reason" state that the
consumers of ADR-021's marker — bridge's issue inbox (freaxnx01/bridge#368) and
the overnight digest (freaxnx01/bridge#381) — are designed to rule out.

**Decision.**

1. **A new job, `implement_prefail`, reports it.** Not an `if: failure()` step
   inside `implement`: the failure is often the runner itself (no `gh`, no
   network, a bad checkout), and a step on that runner can fail the same way. It
   is also what ADR-020 already requires of the gate — own runner, own fresh
   checkouts, never an agent.

2. **Its condition is the exact complement of `implement_gate`'s.** The gate
   reports when `agent-eligible == 'true'`; `implement_prefail` reports when the
   job failed and it is not:

   ```yaml
   if: ${{ !cancelled() && !inputs.stub-claude
           && needs.implement.result == 'failure'
           && needs.implement.outputs.agent-eligible != 'true' }}
   ```

   A given failure is therefore reported by **exactly one** of the two, never
   both and never neither. `result == 'failure'`, not `!= 'success'`, is what
   keeps a parked (attempt cap) or paused (pause gate) run silent: those jobs
   finish green, did no work, and must not have a verdict stamped on them
   (ADR-021 / #517). `implement_gate` and its `if:` are unchanged.

3. **The report is a non-start.** `post-run-report.sh` is given a synthetic
   result — `{"is_error":true,"subtype":"pre_agent_failure","num_turns":0,
   "total_cost_usd":0,"duration_ms":0}` — and the new `PRE_AGENT_STEP` env. Zero
   turns and $0.00 are `check-attempt-cap.sh`'s own non-start rule, so the run
   costs the issue **no attempt**; it consumes one of `MAX_NON_STARTS`
   (default 5), which is what bounds a repeated outage. `counts` is `false` and
   `attempt` is therefore omitted from the marker, with no change to
   `run_counts`.

4. **Marker `class` is a new value, `pre_agent`, with `subtype`
   `pre_agent_failure`.** Deliberately not `transient`: a pre-agent failure is
   not always transient, and a consumer's retry model (freaxnx01/bridge#367)
   reads `transient` as "safe to retry". This is an **additive** enum value —
   ADR-021's field table is not amended, and its `class` row has always been
   "whatever the pipeline produces". Consumers MUST treat an unrecognised
   `class` as "failed, not retryable by class" rather than rejecting the marker;
   a consumer that enumerates classes exhaustively was already wrong under
   ADR-021 item 3.

5. **The failed step's name is visible-only.** It comes from
   `find-failed-step.sh`, which reads this run's jobs
   (`GET /repos/{repo}/actions/runs/{id}/attempts/{n}/jobs`, `actions: read`)
   and takes the first failed step of the first failed job whose name ends with
   the implement job's. It is rendered into the outcome line
   (`failed: before the agent started (step: Ensure toolchain)`) after being
   collapsed to one line, cut to `[A-Za-z0-9 ._:()#/-]` and 80 characters. It
   never reaches the marker — ADR-021 item 4 holds: no free text in the marker.

6. **Best effort, not a guarantee.** If the issue API or the token is itself
   what failed, this job fails too and nothing is posted; the job goes red. A
   cancelled run stays silent (`!cancelled()`, #571), as for the gate. Azure
   DevOps is out of scope — its pipeline has its own report path (ADR-021
   item 9), and the step lookup is a GitHub Actions API call.

7. **No new label and no new consumer permission.** `ai:failed` already means
   "the run failed" and is what `post-run-report.sh` stamps. `actions: read` is
   already covered by the `actions: write` the caller grants for the gate's
   retry dispatch.

**Rejected: a bespoke comment-and-label script.** It would re-implement the
forge adapter calls, the marker builder and the stale-label cleanup that
`post-run-report.sh` already owns, and the two would drift.

**Rejected: auto-redispatching a pre-agent failure.** The retry added in #597
lives inside `ensure-toolchain.sh`'s apt step, bounded. A failure that survives
it is not known to be transient; it waits for a human.

**Rejected: skipping a tool that will not install.** A silently missing `rg`
degrades the agent in ways that are much harder to see than a red job. The step
still fails when apt and the release-binary fallback both fail — what changed is
that the failure is now visible on the issue.

**Consequences.**

+ A run killed by `timeout-minutes` **before** the agent now gets a report; one
  killed during the agent still posts none (#567, unchanged).
+ One extra runner start (~30 s) per pre-agent failure, which is rare.
+ A consumer renaming its caller job does not break the report: the step name
  falls back to `unknown` and the run URL is still there.
+ Visible text on every existing report is unchanged — `PRE_AGENT_STEP` unset
  renders byte-identically, which `tests/run-run-report-golden-tests.sh` holds
  to unmodified.

## ADR-024 — The Azure DevOps agent runs as its own user, not in its own job (2026-11-16)

**Status:** accepted

**Context.** ADR-020 (#535) established that an implement run must not be judged
by the job that ran the agent. #571 did that for GitHub by moving every decision
into a separate `implement_gate` job.

The Azure DevOps path had the same weakness and a worse one.
`scripts/implement-azdo.sh` ran the agent and then judged it in the same bash
process, in the same job and container, as the same Linux user (`azp`, uid
1000). That user could:

+ **read the job's access token.** `AZURE_DEVOPS_EXT_PAT` was exported into the
  agent's environment (from `SYSTEM_ACCESSTOKEN`, `lib/ci-host.sh`), and even
  without it, `/proc/<pid>/environ` of the agent worker is readable by the same
  uid, and `/proc/<pid>/cmdline` by anyone — and the token was in the argv of
  every authenticated git call (`git -c http.extraheader=...`). With the token
  the agent can push branches, open PRs, and post or delete the run reports
  `check-attempt-cap.sh` counts.
+ **rewrite the judge.** The pipeline scripts, the run's temp dir and the
  consumer checkout were all writable by it, and bash reads a running script
  lazily.
+ **persist past the run.** `/azp/agent` is a persistent Docker volume owned by
  `azp`, holding the agent binaries and its registration credentials. An agent
  that rewrites them controls every later job on that registration, secrets
  included; one that copies them can impersonate the agent.

**Decision.** A **user boundary inside the same job**, not a job split.

1. **The agent runs as `awf-agent`**, a second unprivileged user in the image
   with its own uid and home, not in group `azp`. It holds no Azure DevOps
   credential: sudo's `env_reset` plus an `env_keep` of exactly
   `CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY MODEL MAX_TURNS` drops every other
   variable, and the entry point rebuilds the environment from the same
   allowlist, so a misconfigured rule cannot hand it the token either.
2. **Three fixed, root-owned entry points** are all `azp` may run as that user:
   `awf-agent-run` (the CLI in the agent's workspace), `awf-agent-git` (seed,
   commit, bundle) and `awf-agent-reap` (end every process of that uid and
   report survivors). One sudoers rule names exactly those three, as
   `awf-agent` only, never root. Each answers `--protocol` with a version the
   driver refuses if it does not know it.
3. **Everything that crosses back is hostile data.** The agent's commits return
   only as a git bundle, verified in the driver's checkout — which the agent
   cannot write — with `core.hooksPath=/dev/null` and `core.fsmonitor=false` on
   every call, with the bundle's branch name validated (`git check-ref-format`
   plus `^[A-Za-z0-9._/-]{1,100}$`) before it can reach a git command line, and
   with the commits required to descend from the attempt's base. The result JSON
   is capped at 64 KiB and rebuilt field by field by `import-result-output.sh`,
   as on GitHub.
4. **It fails closed, with no fallback.** A missing user, a missing or wrong
   sudo rule, a sudo that refuses, a checkout that carries a credential: the run
   exits 1 before any agent starts. A surviving agent process, a bundle that
   does not verify, an unusable branch name or a rejected result end the attempt
   as `failed: bug` with an `evidence:` line, and `bug` does not retry. There is
   no path on which the agent runs as `azp`.
5. **The token leaves argv.** Authenticated git calls pass `http.extraheader`
   through `GIT_CONFIG_COUNT` / `GIT_CONFIG_KEY_0` / `GIT_CONFIG_VALUE_0`.
6. **Local runs are unchanged.** `RUN_CONTEXT=local` is a human at a terminal in
   a repo they chose; the boundary is a pipeline-mode requirement only.

**Rejected: the GitHub job split.** A separate gate *job* on this pool runs on
the same persistent `/azp/agent` volume, so it is not a fresh judge, and it
shares the uid that can read the registration credentials — the token theft and
the volume access survive the split untouched. A genuinely fresh judge would
need a second agent registration and pool, plus retry and self-fix rebuilt as
unrolled stages. The user boundary addresses the actual reachability, in one
job, for the cost of one image change.

**Consequences.**

+ The image must be rebuilt before an `ai-implement` run will start; nothing in
  the pipeline YAML changes.
+ The container must not run with `no-new-privileges` (sudo is setuid). A broken
  sudo is detected and named.
+ A logged-in CLI session under `/home/azp` is not usable in pipeline mode; the
  token variable is.
+ `persistCredentials: false` is enforced by the driver, since nothing in this
  repo can enforce it on a consumer's pipeline YAML.
+ An agent can still write a plausible lie in its own result text, exactly as on
  GitHub; the draft PR, the AI review, PR build validation and the human merge
  are what catch that.
+ `tests/run-azdo-isolation-tests.sh` keeps the boundary from regressing, the
  counterpart of `run-agent-isolation-tests.sh` for this forge.

**Source:** `docs/superpowers/specs/2026-11-16-azdo-agent-user-boundary-design.md`

## ADR-025 — A Markdown work item carries the plan inline (2026-11-23)

**Status:** accepted; amends ADR-017 for Markdown items.

**Context.** ADR-017 kept the plan out of the work item because
`System.Description` was HTML-only. The work item API takes
`{"op":"add","path":"/multilineFieldsFormat/System.Description","value":"Markdown"}`
and stores Markdown verbatim (probed on a sandbox project on 2026-11-23). #642
creates Markdown-format items. `/enrich` writing HTML into one stores raw tags,
and the format cannot be patched back without a value.

**Decision.**

+ `/enrich` reads the item's format with `azdo_description_format`. A
  Markdown item gets the GitHub-shaped body: the original description, then
  `## Acceptance Criteria`, `## Implementation Plan` (the full plan) and
  `## Spec`, written with `azdo_set_markdown_description`.
+ An HTML item keeps ADR-017's criteria and pointers.
+ `/new` creates Markdown items through `azdo_create_markdown_item`.
+ `classify_issue` sizes the turn budget from an inlined plan when the body has
  no plan pointer, and prints no fallback suffix. A pointer still wins.
+ A failed format read stops the run and releases the lock; it never falls
  through to HTML.

**Rejected.** Forcing every item to Markdown on first enrich: an HTML
description written as Markdown renders as raw tags, and converting HTML needs a
converter the host does not have.

**Consequences.**

+ Parity with the GitHub body, so one reader contract serves both forges.
+ Mixed boards work: old HTML items and new Markdown items coexist.
+ #651's plan-file lookup is the fallback for HTML items.
+ No elision below 1,000,000 characters; above that the run stops.

**Amendment (2026-12-23, #1056).** "A pointer still wins" is reversed: when the
body has an inline `## Implementation Plan`, `classify_issue` sizes from it and
does not look for a pointer. `azdo_plan_pointer` takes the first plan path
anywhere in the description, so an item that merely mentioned an older plan was
sized from that one. The pointer now applies only to a body without an inline
plan, which is the HTML item of ADR-017.

**Source:** `docs/superpowers/specs/2026-11-23-azdo-markdown-work-items-design.md`

## ADR-026 — PR validation runs on its own agent pool (2026-11-27)

**Status:** accepted; completes ADR-024 for the job before the run.

**Context.** The Azure DevOps PR build validation (`docs/AZDO-PIPELINE-SETUP.md`
section 9) runs the PR's own `azure-pipelines-pr.yml`, and its build step runs
as the agent's user (`azp`). With the reference host setup each job gets a fresh
`--rm` container, but the volume at `/azp/agent` persists across jobs and is
owned by that user. It holds the agent binaries and the registration files
`.credentials` and `.credentials_rsaparams` — readable by `azp`, confirmed on a
sandbox agent on 2026-11-27.

ADR-024's third context bullet already names this: an agent that copies those
credentials can impersonate the agent, and one that rewrites the binaries
controls every later job on that registration, secrets included. Its boundary
answers the inverse case — it protects an implement run from the agent *it*
starts — and so does not cover a validation job that ran earlier on the same
registration and then hands the next `ai-implement` job, with its job token and
its Claude token, to an impersonator.

A `pool:` value in the PR's YAML is no boundary either: the PR controls that
file (9.4).

**Decision.** PR validation runs on **its own agent pool**, with its own
registration, its own volume and its own systemd unit — never the implement
agent's.

1. `templates/azdo/pr-validation.yml` says `pool: <validation-pool>`, and its
   header says why the implement pool is never a valid value there.
2. The implement pool's *Pipeline permissions* list only the `ai-implement`
   pipeline, with **Grant access permission to all pipelines** off. Authorizing
   `ai-implement` explicitly while open access stays on changes nothing.
3. The enforcement is Azure DevOps pool authorization, not YAML and not a
   script: a pipeline the pool does not admit gets no agent, whatever its YAML
   asks for.

**Rejected.**

+ **A `sudo`-to-`awf-agent` wrapper around the validation build step**, as in
  ADR-024. The PR controls the YAML that would call it, so it can simply not
  call it.
+ **Mounting `/azp/agent` read-only.** The agent writes `_diag/` while a job
  runs, so the mount breaks the agent; and reading the credentials — the theft
  this ADR is about — stays possible either way.
+ **Verifying the agent binaries' integrity at container start.** It covers
  tampering only. Credential theft leaves the volume byte-identical.

**Consequences.**

+ A second agent container per consumer, with its own registration and volume
  (9.7). The dotnet image is needed for it too when the repo's validation
  builds .NET.
+ The validation agent's own registration stays readable by the PR's code.
  Stolen, it yields validation jobs only, plus what those carry — with #699,
  the feed-read token of the restore step.
+ Operator setup, so nothing enforces it from inside the repo; 9.7 carries the
  `Check:` that an operator runs once.

**Source:** `docs/superpowers/specs/2026-11-27-azdo-validation-own-pool-design.md`

## ADR-027 — Human-merge promotion marks verification still owed (ADR-004 follow-up) (2026-12-22)

**Status:** accepted; follow-up to ADR-004 (pre-preview / human-merge lane).

**Context.** The human-merge lane promotes a draft PR to ready on an `approve`
verdict and comments `Reviewed ✓ — promoted to ready. Merge is yours.` In a repo
whose documented test gate is a **human action** — the `browser-game` stack's
manual in-browser playtest, a deliberate documented deviation from base's
TDD-first mandate — the reviewer can see the gate was never run, but the only
place it could say so was a `low` concern in prose.

Observed on `freaxnx01/game-geography-quiz` PR #19 (issue #18): both the
implementing agent and the reviewer named the unrun playtest, the verdict was
`approve`, and the PR was promoted. Nothing in the resulting PR *state*
distinguished "reviewed and verified" from "reviewed, verification still owed" —
and `isDraft` plus the labels, not a reviewer's prose, are what the human
merging looks at.

**Decision.** Option 1, **label-and-promote** (maintainer, 2026-08-18).
Promotion still happens; the owed work becomes visible in state.

1. The review reply gains an optional top-level `unverifiable` array of
   `{item, reason}` — not a severity, not a verdict. `scripts/lib/review-prompt.md`
   tells the reviewer to fill it only when the repo's documented gate is a human
   action it cannot perform, and that those items **do not prevent `approve`**.
2. `scripts/review-pr.sh` normalises the array (objects with a non-empty `item`
   only, one-line strings, 300 characters per field, 10 entries), renders a
   `### Verification owed` section in the review comment, and emits it as the
   one-line `$GITHUB_OUTPUT` key `unverifiable` (`[]` when none, including
   `review_failed`). `scripts/self-fix-loop.sh` forwards the *final*
   re-review's array, so the label follows the verdict the gate acts on.
   Both caps are **stated where they bite** — a clipped field ends in `…`, and
   a comment that dropped items counts them. A silently truncated advisory
   reads as the whole of what is owed, which is the one way this signal can
   mislead the human it is for.
3. `scripts/promote-human-merge.sh` replaces the inline promotion block in both
   human-merge gates (`ai_review_human_merge_gate` in `agent-implement.yml`,
   `gate_human_merge` in `agent-review.yml`), each passing the producing job's
   `unverifiable` output in through `env:`. With nothing owed it posts exactly
   the pre-#263 comment and makes no label call. With items owed it also
   creates and applies `needs-manual-verification` and names each owed item in
   the comment.
4. The array is the **shared mechanism for #260**: the AC items a reviewer
   cannot verify from the diff go into the same array with the same shape,
   rather than inventing a second channel for the same idea.

**Rejected.**

+ **Blocking promotion on an unrunnable gate** (issue option 2). The honest
  signal, but it reintroduces the manual un-drafting step pre-preview exists to
  remove.
+ **A `manual-gate: true` consumer input** selecting behaviour (option 3).
  Unnecessary while the reviewer can read the gate out of the repo's own
  `CLAUDE.md`, which it already consults.
+ **A `manual` severity inside `concerns`.** The issue's *Do NOT touch* forbids
  changing the verdict vocabulary, and a concern asks for a code change — no
  code change can run a manual gate.
+ **Auto-removing the label** when a later review reports nothing owed. A
  re-review cannot know whether a human ran the playtest.

**Not changed.** The verdict vocabulary (`approve` / `request_changes` /
`block` / `review_failed`); the ADR-022 `ai-review` marker, which is consumed
externally (bridge#382) — the signal travels through job outputs only; the
AI-merge lane and its merge envelope.

**Trust.** After a self-fix pass the `unverifiable` output is produced by a job
an agent ran in, so it is forgeable (#535, ADR-020). Forging it can only (a) add
a label and some comment text or (b) suppress them; (b) restores exactly the
pre-#263 behaviour, and a human still merges in this lane. The label is
therefore **advisory** — nothing reads it to decide whether to promote. An
`UNVERIFIABLE` value that is set but unparsable is treated as owed, because
failing towards the label is the conservative side of an advisory signal.

**Consequences.**

+ Every human-merge PR in a repo with a manual gate carries
  `needs-manual-verification` until a human removes it — one extra click there.
+ The review prompt grows one section, so review token cost rises slightly on
  every review, including repos whose gate is machine checks.
+ The AI-merge lane is unchanged, so an `ai-review-ai-merge` repo with a manual
  test gate can still auto-merge an approve with verification owed. #263 scopes
  this to pre-preview.

**Source:** `docs/superpowers/specs/2026-12-18-manual-verification-owed-design.md`

## ADR-028 — The AI review runs on one repo-wide strong model (2026-12-30)

**Status:** accepted
**Tracking:** [#191](https://github.com/freaxnx01/agent-workflow/issues/191)

**Context.** `/route` picks the implementation model by the shape of the work.
The AI review (ADR-002 gate 4, ADR-004) does not: it runs on the `review-model`
input, whatever implemented the issue. #191 asked whether the review model
should scale with complexity too, and whether a cheaper OpenRouter model could
do it.

**Scope: the GitHub reusable-workflow lanes**, which are the lanes that carry a
`review-model` input. The Azure DevOps lane (ADR-017, ADR-024) has none:
`scripts/implement-azdo.sh` reviews and re-reviews with the run's own
implementation model. Nothing below applies there.

**Decision.** In those lanes the review model does **not** scale with
complexity.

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
+ The Azure DevOps lane keeps reviewing on the run's implementation model, so
  its review *does* scale with complexity. Aligning it is separate work.

**Source:** `docs/superpowers/specs/2026-12-18-review-model-policy-design.md`

---

## ADR-029 — The agent commits; a separate job pushes (2026-12-30)

**Status:** accepted, **not yet implemented**.
**Tracking:** [#554](https://github.com/freaxnx01/agent-workflow/issues/554)

Until it ships, the agents still hold a write token.

**Context.** ADR-020 moved the pipeline's decisions into gate jobs and listed the
agents' own write tokens as residual risk. An agent reads issue text that others
can influence, so a prompt injection can use whatever token the agent can reach
(#469).

+ In `implement`, `actions/checkout` persists the token in `.git/config`, because
  the agent pushes with it (#430). That mint is scoped to contents, pull requests
  and issues, plus workflows by opt-in (#592 F8), which bounds the damage but does
  not remove the token.
+ In `ai_review_ai_merge` and `ai_review_human_merge` the mint is scoped the
  same way (contents, pull requests and issues, plus workflows by opt-in,
  #638), which bounds the damage but does not remove the write token.
  `scripts/self-fix-pr.sh` writes it into the remote URL of the clone the fix
  agent works in.
  (#638 landed after this ADR's design spec was drafted; the spec's "what is
  true today" section still describes these two mints as carrying no
  `permission-*` input, which #638 has since scoped.)

**Scope: the GitHub lanes.** The Azure DevOps lane keeps the agent holding and
pushing with a write credential (`scripts/implement-azdo.sh`,
`AZURE_DEVOPS_EXT_PAT` / `SYSTEM_ACCESSTOKEN`); item 4 below defers it.
The review-only rerun lane (`agent-review.yml`'s `review` job) keeps the same
shape: its App token mint takes no `permission-*` input, and the "Run agent
review" step receives that unscoped token as `GH_TOKEN`; item 5 below defers
it too.

**Decision.** In the GitHub lanes, no step that runs an agent gets a write
token: not in its environment, not in `.git/config`, not in a remote URL.

1. The agent's job is read-only and checks out with `persist-credentials: false`.
   The agent commits locally. It neither pushes nor opens the PR.
2. The job hands the commits over as a `git bundle`.
3. A separate push job, with no agent step and a fresh checkout, verifies the
   bundle, pushes it and opens the PR.
4. This covers the implement agent and the self-fix agents. The Azure DevOps path
   is deferred until the GitHub shape has settled.
5. The review-only rerun lane (`agent-review.yml`) is deferred the same way: it
   runs no commit-producing agent today, so it is out of scope for the bundle
   shape above, but its `review` job still mints an unscoped App token for its
   agent step.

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
