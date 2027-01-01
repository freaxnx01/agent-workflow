# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- **commands:** `/focus` keeps work to at most 3 active projects across repos: one-screen overview with a single next step, `idea` to park ideas, `switch` to swap projects, `review` once a week
- **envelope:** AI merge refuses a PR that GitHub does not link to its issue (ADR-002
  gate 8), because merging it may leave the issue open. The PR stays draft with
  `ai:review-blocked`. A link list that cannot be read also blocks. The human-merge
  lane keeps its warning (#385).
- **route:** `/route` asks for the weekly Claude usage, shows it, and prefers OpenCode and Sonnet over Claude direct-assign and Opus when usage is high (#192)
- `/ai-stats` reports lead time (dispatch → PR, PR → merge) and a change failure rate per review lane, based on `caused-by` markers in bug issues (#1099)
- Human-merge lane: when the reviewer reports a test gate it could not run (e.g. a manual playtest), the promoted PR is labelled `needs-manual-verification` and the promotion comment names what is owed (#263)

### Changed

- **pipeline:** `claude-timeout-minutes` now defaults to `0` (auto): the agent
  step's wall-clock cap follows the turn budget (50/80/120/160 turns →
  10/20/30/40 minutes), at most 5 minutes below the job's `timeout-minutes`. With
  the default job cap of 30, the top two tiers get 25 minutes. An explicit value is used
  unchanged. The run log shows both budgets (#311).

### Fixed

- **security:** the review jobs and merge gates of `agent-implement.yml` mint App
  tokens scoped to what each job uses, never `actions: write`, instead of the full
  installation scope. A failed mint (missing permission, invalid key) is now a
  warning, and the job continues on `GITHUB_TOKEN`. If the human-merge gate then
  cannot promote the PR, its issue gets `ai:review-blocked` (#638).
- **pipeline:** the warning about a PR without a closing-issue reference no longer
  blames the PR's author or points at `PIPELINE_APP_ID`. It says what to check: the
  `Closes #N` keyword, re-saving the body, or closing the issue by hand. Comments and
  docs that said GitHub never links a `github-actions` PR are corrected (#303).
- **pipeline:** a failed upload of the raw agent output, for example on a full artifact
  storage quota, no longer turns the implement job red (#404).
- **self-fix:** the self-fix loop ends itself after 28 minutes instead of being
  killed by the 30-minute step cap. It stops a fix that would leave no time for a
  re-review, starts no pass that cannot finish, limits the re-review to the time
  left, and says on the PR why it stopped. The "Review held" comment says "stopped
  after 1/2" when passes were left. Azure DevOps keeps no deadline (#1109).
- **review:** a review that promotes the PR now clears a stale `ai:review-blocked` or
  `ai:review-failed` label from its issue, in both merge lanes and in the review-only
  re-run (#846).
- **pipeline:** a review job that ends failed or cancelled (job cap, lost runner) now
  still reaches its gate, which leaves the PR draft and labels the issue
  `ai:review-blocked` instead of leaving no signal (#375).
- **pipeline:** a run that did not continue the issue's open PR no longer reports,
  reviews or merges that old PR. Its own branch gets a PR, or the run fails (#1102).
- **setup:** `link-commands.sh --link` no longer changes the mode of the checkout's own
  `scripts/autopilot.sh` through the symlink. In the implementing agent's sandbox that
  file is read-only, so `tests/run-script-tests.sh` died there without a summary and
  pipeline runs in this repo spent their turns on re-running it.

- **enrich:** the workflow-file guard also reads a plan's `**Files:**` line and the
  list under it. A workflow file named only there used to pass both the `/enrich`
  warning and the `/gh:implement` stop, and the run ended in a rejected push (#1106).

- **autopilot:** a repo whose `agent.yml` does not forward the pipeline App
  secrets, or has no `pipeline-author-allowlist` naming the App bot, is skipped
  with `no pipeline App — checks cannot run unattended` instead of spending a run
  that can never merge. `onboard-consumer.sh` now emits both secrets and the
  allowlist as one commented-out block to enable as a whole (#508).
- **review:** pipeline reviews get a 20-minute agent budget instead of 10. The
  first review, the self-fix re-reviews and the standalone `agent-review.yml` run
  set `AGENT_TIMEOUT_SECONDS: 1200`; the review job caps grow from 45 to 55 minutes
  and from 20 to 30 for the standalone review. The `review-pr.sh` default stays
  600 s, so Azure DevOps reviews are unchanged (#707).
- **enrich:** the headless blockers hit running `/enrich` unattended. Issue
  comments are read with `--json comments` instead of flaky text mode; every
  label edit runs under `with_backoff` — including the lock release on the
  headless failure path — and the lock is read back after it is
  taken and released; Step 5 always lands the spec and plan through a PR on
  `docs/enrich-<n>`, never a direct push at `main`; a new Step 2.6 resumes a
  cut-off run from its pushed draft branch, only while the issue still reads as it
  did when that draft was written (`scripts/lib/enrich-resume.sh`), and hands an
  interactive user's checkout back on its starting branch; ad-hoc
  files go in a per-issue scratchpad subfolder, with no stdlib-named helper
  scripts; and a refused compound snippet may be split once into plain commands
  (#455). GitHub only — the Forgejo and Azure DevOps sections are unchanged.
- **pipeline:** implement runs no longer push to the consumer's default branch.
  The agent starts on the open pipeline PR's branch or on a fresh
  `ai/issue-<N>-<run-id>` branch, a pre-push hook refuses the default branch, and
  a run that moved it anyway fails instead of reporting success. A pull request
  someone else merges during the run does not count, even when the agent fetched
  it. An open PR's branch is not continued when it comes from a fork, tracks
  `.claude-pipeline` or changes agent startup configuration; the run then starts
  on a fresh branch, with a warning. A run that tampers with the post-agent
  snapshot now fails, because its pushes cannot be checked (#743).
- **agent.yml:** this repo's own caller accepts the retry dispatch (`workflow_dispatch` with `issue-number` and `attempt`), so a failed run is retried instead of dying on HTTP 422 (#351)
- **human-merge lane:** a PR opened by the pipeline App is now really promoted to
  ready. The gate uses the App token when one is configured, claims the promotion
  only after reading the draft state back, and otherwise fails with a comment
  asking a human to mark the PR ready (#788).
- **model triage:** `classify-task.sh` no longer reads the inlined implementation
  plan. Keywords are graded on the description above `## Implementation Plan`
  only, a plan of 3 or more tasks vetoes the trivial-edit (Haiku) branch, and an
  agent that `classify-agent.sh` escalated — by retry or by the credential guard
  — runs `escalate-model` with the heuristic skipped. An explicit `model:*` label
  still wins. Fixes a Haiku run that shipped 3 of 8 planned tasks, and two retries
  that landed on Opus off `migrate()` in a plan (#516).
  Note the credential guard is permanent, not per-attempt: a repo left on the
  workflow's default `agent: opencode` with no `OPENROUTER_API_KEY` is escalated
  on every dispatch, so it now runs `escalate-model` for every issue and gets no
  keyword triage at all. Declare `agent: claude` to keep per-issue triage there.
- **enrich-batch:** a batch session can enrich a repo it is not checked out in.
  `--repo <owner/name>` names the target, a new Step 0 resolves a clone of it
  and the credentials that can write its labels, dispatch creates each
  subagent's worktree in that clone, and housekeeping removes worktrees and
  branches through the clone that owns them (#618).
- **implement-azdo:** a work item with an inline `## Implementation Plan` is sized
  from that plan, even when its description mentions another plan file (#1056).
- **self-fix:** a self-fix no longer reverts planned work to satisfy a review
  note. The fix agent and the re-review now get the plan's tasks and acceptance
  criteria, and a fix that removes all changes to a file named by a plan task is
  not pushed: the PR stays a draft and a comment names the task (#1064). GitHub
  only; on Azure DevOps the new prompt rules apply without the check.
- **labels:** `ensure-issue-labels.sh` no longer reports every failed label
  create as `present:`. It reads the label list once to tell "already exists"
  from a real failure, prints `failed: <name>: <reason>`, and exits 64 under
  `ENSURE_LABELS_STRICT=1`. The `/autopilot` lane sets that flag, so a repo
  whose labels cannot be created is skipped before a paid enrich session.
  The implement-job step and onboarding keep exiting 0 (#383).
- **ci:** Layer-2 test runs of different PRs no longer cancel each other. The
  called workflows' concurrency groups were keyed on fixed stub numbers; in stub
  runs they now also carry the ref. Real runs are unchanged (#1028).
- **pipeline:** an expired-token stop is now detected when the agent puts the
  `PIPELINE-TOKEN-EXPIRED` marker in a code fence or ends it with `.` or `,`.
  Before, such a run counted as a success and its unfinished draft went to
  review (#1023).
- **pipeline:** an agent run longer than the one-hour App token no longer loses
  work: after the agent, the pipeline mints a fresh token, pushes the agent's
  unpushed commits and opens or updates the draft PR with it (#1026). The
  fresh token never reaches git in the agent's checkout: the commits are pushed
  from a bare repo the pipeline configures, and the post-agent steps run a
  snapshot of the pipeline scripts taken before the agent started. If that
  snapshot is missing or a hashed tool changed, a `::warning::` says so and
  Verify or recover PR runs the pre-#1026 way with the first token; a snapshot
  changed during the agent run fails closed with an `::error::`.
- **pipeline:** a full disk or I/O error while restoring the post-agent snapshot
  no longer counts as tampering. The run warns and falls back to the pre-#1026
  PR recovery; only a changed or vanished snapshot still fails closed. The
  cleanup step now removes only the exact directory the restore created (#1073).

## [2.13.1](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.13.1) - 2026-12-22

### Security

- **pipeline:** Claude agent steps keep the Claude OAuth token out of their Bash and
  hook subprocesses via `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` (#835, #1015). The scrub
  is only switched on when `bwrap` and `socat` are usable on the runner; otherwise it
  stays off with a `::warning::` (see Fixed, #1024). GitHub-hosted runners get both
  installed automatically; self-hosted runners must install `bubblewrap` and `socat`
  to get the protection. Inside the sandbox `.git/config` is read-only to the agent,
  and bubblewrap's placeholder files are kept out of every `git add` via
  `.git/info/exclude`.

### Fixed

- **pipeline:** Claude steps no longer abort on a runner without a usable
  bubblewrap. The subprocess env scrub (#835) is now decided per job by
  `scripts/probe-subprocess-isolation.sh`: on when `bwrap` and `socat` resolve
  and a test sandbox with the CLI's namespace flags runs, otherwise off (as
  before #835) with a `::warning::` that the Claude token is exposed to agent
  subprocesses and how to fix the runner. The CLI has no env-only fallback: with
  the scrub on it exits at startup without `bwrap` and fails every agent Bash
  call without `socat`, which the docs wrongly denied (#1024).

- **pipeline:** an issue whose `## Implementation Plan` holds no countable
  `## Task N` / `### Task N` headings now gets `UNPLANNED_MAX_TURNS` (120) instead of
  the `max-turns` floor (50), with a reason that says the plan could not be measured.
  `/gh:implement` refuses to dispatch such a plan, and `/ai-funnel` reports the
  budget `classify-turns.sh` really picks (#297, #1018).

- **prompt:** on an auth failure (expired App token) the agent stops instead of
  hunting for credentials outside the work dir (#974, #1016).

- **report:** detect the plan heading without a SIGPIPE race (#1009).

- **commands:** the parked filter also matches the "🧊 parked" label spelling (#1008).

## [2.13.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.13.0) - 2026-12-22

### Added

- **ai-stats:** Break down by dispatch lane/source and enrichment source (#850)
- **azdo:** Create missing tag definitions and retry the write once

### Fixed

- **skills:** Gpu-resources checks every GPU browser, not just the primary (#988)
- **opencode:** Surface a main-model 402 from opencode's log (#168) (#875)
- **security:** Drop non-collaborator comments from the agent prompt (#995)
- **autopilot:** Exit 126/127 stops the run instead of escalating every issue (#825) (#994)
- **review:** Forward the dispatched pr-number through fromJSON (#999)
- **implement:** End the workflow-guard plan section at enrich-owned headings (#998)
- **ci:** Bump the pinned OpenCode installer checksum after reviewing the upstream diff (#1011)

### Documentation

- **review:** Add spec and plan for #981
- **review:** Use file-list bullets in the #981 plan
- **pipeline:** Add spec for #984 pre-agent setup script
- **pipeline:** Add plan for #984 pre-agent setup script
- **pipeline:** Add spec for #985 re-draft agent-readied PR
- **pipeline:** Add plan for #985 re-draft agent-readied PR
- **ideas:** Capture self-building agent-workflow from @v2 (#996)
- **ideas:** Add the blank lines markdownlint requires around the new entry (#997)
- **autopilot:** Add spec and plan for #991 Azure DevOps lane
- **pipeline:** Re-scope the #835 spec to the Claude token scrub and add its plan

## [2.12.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.12.0) - 2026-12-20

### Added

- **enrich:** Size budget per issue — label size and split oversized work before dispatch (#694) (#833)
- **review:** Review-only re-run for an existing pipeline PR (#844)

### Fixed

- **self-fix:** Re-review the pushed SHA, not an API read-back (#738) (#834)
- **pipeline:** Classify a Claude billing refusal as the claude_billing pause class (#836)
- **tests:** Feed early-exiting readers a here-string, not a pipe (#841)
- **opencode:** Refresh the pinned installer checksum for the v2 installer (#919)
- **opencode:** Resolve every headless ask permission in the injected config (#525)
- **opencode:** Self-fix runs get the headless permissions without a model (#525)
- **opencode:** Recognise a rejected headless ask as its own subtype (#525)
- **opencode:** Classify a rejected headless ask as permission_rejected, no retry (#525)
- **opencode:** Report permission_rejected and keep it off the attempt cap (#525)
- **opencode:** Count a rejected ask only when it ended the run (#525)

### Documentation

- **getting-started:** Add an Other forges section for Azure DevOps and Forgejo (#832)
- **readme:** Link the Other forges section from Getting started (#837)
- **issues:** Warn that sorting ids to drop WIP destroys the WIQL order (#635)
- **ai-stats:** Add spec and plan for #843
- **models:** Add spec and plan for #167
- **opencode:** Add spec for #168
- **opencode:** Add plan for #168
- **opencode:** Drop changelog task — CHANGELOG is git-cliff generated
- **advisor:** Add spike spec for #171
- **epic:** Add draft spec for #179
- **consumer-setup:** Add spec and plan for #189
- **review:** Add draft spec for #191
- **commands:** Add draft spec for #196
- **commands:** Add draft spec for #200
- **commands:** Add spec for git-sync vs commit+push check (#201)
- **commands:** Add plan for git-sync vs commit+push check (#201)
- **commands:** Add spec and plan for review naming clarity (#202)
- **enrich:** Add spec and plan for lock review nits (#236)
- **enrich:** Add blocked spec for lock manual verification (#245)
- **enrich:** Add blocked spec for main review requirement (#246)
- **enrich:** Add findings spec for redispatch timeout investigation (#247)
- **enrich:** Add spec and plan for self-hosted runners (#248)
- **enrich:** Add spec and plan for max-turns partial grade and retry (#250)
- **enrich:** Add Modify lines to the #250 plan so the workflow-file scan sees them
- **enrich:** Keep the #250 plan's headings below h2 so it inlines as one section
- **enrich:** Add spec and plan for manual-verification-owed promotion (#263)
- **enrich:** Add Modify lines to the #263 plan so the workflow-file scan sees them
- **enrich:** Add spec and plan for /status-md snapshot command (#266)
- **enrich:** Add spec for recording the plan baseline commit (#274)
- **enrich:** Add plan for recording the plan baseline commit (#274)
- **enrich:** Add spec and plan for zero-task plan budget (#297)
- **enrich:** Add spec and plan for release tags only on main (#300)
- **enrich:** Add spec and plan for correcting the closing-reference premise (#303)
- **enrich:** List the workflow edit as a Modify line in the #303 plan
- **enrich:** Add blocked findings spec for loop/graph gap analysis (#305)
- **enrich:** Add spec and plan for the turn-linked agent wall-clock cap (#311)
- **enrich:** List the workflow edit as a Modify line in the #311 plan
- **enrich:** Add spec and plan for retiring pre-manifest command orphans (#315)
- **enrich:** Add spec and plan for the out-of-harness contract variant (#320)
- **enrich:** Add spec and plan for the attempt-cap reset marker (#321)
- **enrich:** Add spec and plan for reviewing a non-draft pipeline PR (#322)
- **enrich:** Add spec and plan for pipeline-ref skew preflight (#323)
- **enrich:** List the workflow edits as Modify lines in the #323 plan
- **enrich:** Add spec and plan for the Forgejo sort enum fix (#331)
- **enrich:** Add spec and plan for the classifier heuristic scope fix (#333)
- **enrich:** Add spec and plan for the plan task-heading contract (#334)
- **enrich:** Add spec and plan for the review rollup check (#348)
- **enrich:** Add spec and plan for the add-to-project token fix (#355)
- **enrich:** List the workflow edit as a Modify line in the #355 plan
- **enrich:** Add spec and plan for empty-run grading (#362)
- **enrich:** Add spec and plan for the label-event trigger guard (#365)
- **enrich:** Add spec and plan for the unfinished-review-job gate (#375)
- **enrich:** List the workflow edit as a Modify line in the #375 plan
- **enrich:** Add spec for the claude-implement shim lockstep fix (#379)
- **enrich:** Add plan for the claude-implement shim lockstep fix (#379)
- **enrich:** Keep the #379 plan free of H2 headings
- **enrich:** Add spec and plan for truthful label-ensure failures (#383)
- **enrich:** Add spec and plan for the closing-link merge gate (#385)
- **enrich:** List the workflow edit as a Modify line in the #385 plan
- **enrich:** Wire the #385 gate into agent-review.yml's envelope call too
- **enrich:** Add spec and plan for contradicts-issue escalation (#388)
- **enrich:** Make the #388 gate additive, never a reason not to escalate
- **enrich:** Add spec and plan for diagnostics upload continue-on-error (#404)
- **enrich:** List the workflow edit as a Modify line in the #404 plan
- **enrich:** Keep the #404 plan free of level-2 headings so plan_section spans it
- **enrich:** Add spec and plan for Windows bootstrap (#406)
- **enrich:** Add spec and plan for timeout PR recovery (#437)
- **enrich:** Add spec and plan for fleet inventory agent/model (#445)
- **enrich:** Resolve #445 defaults from the stub's pinned reusable workflow
- **enrich:** Add spec and plan for the unfinished-review marker (#446)
- **enrich:** Add spec and plan for headless /enrich blockers (#455)
- **enrich:** Add spec and plan for migrate trailing newline (#463)
- **enrich:** Add spec for fleet instructions drift (#464)
- **enrich:** Add spec and plan for prompt comment author filter (#468)
- **enrich:** Add spec for autopilot per-issue enrich model (#486)
- **enrich:** Add spec and plan for check-json on fixtures (#496)
- **enrich:** Add spec and plan for markdownlint on docs/superpowers (#497)
- **enrich:** Add spec for azdo sandbox WIP fixture (#502)
- **enrich:** Add spec for opencode enrich runtime (#505)
- **enrich:** Add spec and plan for review re-run verdict dedupe (#507)
- **enrich:** Fix trailing newline in #507 plan
- **enrich:** Add spec and plan for autopilot pipeline-App eligibility (#508)
- **enrich:** Add spec for live enrich log via stream-json (#510)
- **enrich:** Add plan for live enrich log via stream-json (#510)
- **enrich:** Add spec and plan for headless Step 7 dispatch line (#511)
- **enrich:** Add spec and plan for ruleset-protection eligibility (#512)
- **enrich:** Add spec and plan for global per-run cap test (#513)
- **enrich:** Avoid typos false positive in #513 spec and plan
- **enrich:** Add spec and plan for plan-aware model triage (#516)
- **enrich:** Add spec and plan for headless opencode permissions (#525)
- **enrich:** Add spec and plan for Layer-2 completion gate (#530)
- **enrich:** List #530 plan files so the workflow-write guard sees them
- **enrich:** Add spec and plan for unique stub issue numbers (#531)
- **enrich:** Add spec and plan for has-plan SIGPIPE fix (#532)
- **enrich:** Add spec and plan for alarm trust-boundary tests (#537)
- **enrich:** Add spec for public-repo test-job runner exception (#548)
- **enrich:** Add plan for public-repo test-job runner exception (#548)
- **enrich:** Add draft spec for agent token scoping (#554)
- **enrich:** Add draft spec for role agent definitions (#560)
- **enrich:** Add spec and plan for opencode external-dir rejection guards (#566)
- **enrich:** Add spec and plan for size label glossary entry (#578)
- **enrich:** Fix typo in #578 spec
- **enrich:** Add spec and plan for parked label spelling (#579)
- **enrich:** Add spec and plan for knowledge-bundle push trigger (#609)
- **enrich:** List #609 plan files as Modify/Test lines
- **enrich:** Add spec and plan for the overlap check (#620)
- **enrich:** Add spec for agent fresh home and purge (#627)
- **enrich:** Add plan for agent fresh home and purge (#627)
- **enrich:** Add spec for agent branch names that shadow remote refs (#628)
- **enrich:** Add plan for agent branch names that shadow remote refs (#628)
- **enrich:** Add spec and plan for capping agent output while writing (#629)
- **enrich:** Add spec and plan for recording the bundle collect checkout (#630)
- **enrich:** Add spec and plan for the ADR-020 #592 amendment (#637)
- **enrich:** Add spec for scoping the review jobs' App tokens (#638)
- **enrich:** Fix line reference in #638 spec
- **enrich:** Add plan for scoping the review jobs' App tokens (#638)
- **enrich:** List modified files so the workflow-file scan sees them (#638)
- **enrich:** Add spec for folding the stale changelog [Unreleased] block (#661)
- **enrich:** Add plan for folding the stale changelog [Unreleased] block (#661)
- **enrich:** Add spec for the /release-package PR flow (#662)
- **enrich:** Add plan for the /release-package PR flow (#662)
- **enrich:** Add spec for passing pipeline-repo in the milestone stub (#672)
- **enrich:** Add plan for passing pipeline-repo in the milestone stub (#672)
- **enrich:** Point the #672 plan at the full test runner
- **enrich:** Add spec and plan for the ADR numbering check (#697)
- **enrich:** Add spec and plan for the 20-minute review budget (#707)
- **enrich:** List #707 plan files as Modify/Test lines
- **enrich:** Add spec for the API-credit subscription fallback (#713)
- **enrich:** Add plan for the API-credit subscription fallback (#713)
- **enrich:** Add spec for the optional OAuth token (#714)
- **enrich:** Add spec for the extended grep -q SIGPIPE guard (#728)
- **enrich:** Add plan for the extended grep -q SIGPIPE guard (#728)
- **enrich:** Spell the shebang regex without a typos hit (#728)
- **enrich:** Add spec and plan for the default-branch push guard (#743)
- **enrich:** Add spec and plan for the headless stopped-early guard (#775)
- **enrich:** Add spec and plan for the diff-size backstop (#781)
- **enrich:** Add spec and plan for the human-merge promote fix (#788)
- **enrich:** List Create/Modify lines in the #788 plan
- **enrich:** Add spec and plan for the autopilot host setup error (#825)
- **enrich:** Add spec for agent secret and comment hardening (#835)
- **enrich:** Add spec and plan for the plan_section end fix (#839)
- **enrich:** Add spec and plan for review agent token and marker trust (#845)
- **enrich:** Add spec and plan for clearing ai:review-blocked on approve (#846)
- **enrich:** List Create/Modify lines in the #846 plan
- **enrich:** Add spec and plan for agent-review test gaps (#847)
- **enrich:** List Create/Modify lines in the #847 plan
- **enrich:** Add spec and plan for review stub number input (#851)
- **enrich:** Add spec and partial plan for app token expiry (#974)
- **enrich:** Add spec and plan for runner shutdown during the agent step (#975)

## [2.11.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.11.0) - 2026-12-17

### Added

- **skills:** Add context-usage skill, judge reclaim-memory age by activity (#818)
- **skills:** Auto-resetting context watcher and credits-refilled skill (#819)
- **pipeline:** Choose the Claude OAuth secret per dispatch via a billing label (#827)
  Optional label `billing:team` / `billing:personal` selects `CLAUDE_CODE_OAUTH_TOKEN_TEAM` / `_PERSONAL`, falling back to `CLAUDE_CODE_OAUTH_TOKEN`. Consumer stubs may forward the two new optional secrets (see `docs/CONSUMER-SETUP.md`); dispatch hosts opt in via `~/.config/agent-workflow/host.conf` (#824).

### Fixed

- **skills:** Let the context watcher push to an ntfy server without auth (#820)
- **azdo:** Open the draft PR with a real title and description (#821) (#823)

### Documentation

- **azdo:** Add spec for the draft PR title and description (#821)
- **azdo:** Add plan for the draft PR title and description (#821)
- **pipeline:** Add spec and plan for the claude_billing pause class (#797) (#826)

## [2.9.1](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.9.1) - 2026-12-08

### Fixed

- **gate:** Arm the AI auto-merge with the App token (#795)

## [2.9.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.9.0) - 2026-12-08

### Added

- **azdo:** Give the write functions optimistic concurrency via /rev (#786)

### Fixed

- **enrich:** Replace a previous enrichment instead of appending a second one (#634)
- **coverage:** Read a one-line **Files:** list without a verb (#789)
- **gate:** Wait for required checks on every AI-merge approve (#790)

### Documentation

- **readme:** Add getting-started guide and entry path for new operators (#780)

## [2.8.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.8.0) - 2026-12-07

### Added

- **setup:** Make personal partials opt-in instead of force-installed (#749)

### Fixed

- **autopilot:** Enrich the earliest-due milestone first, skip roadmap (#764)
- **autopilot:** Stop the run on the subscription usage limit, don't escalate (#766)
- **security:** Isolate the review side in gate jobs (#535 part 2) (#763)
- **review:** Hold human-merge promotion when plan coverage is partial (#568) (#770)
- **pipeline:** Report an agent wall-clock timeout from the gate (#567) (#774)
- **coverage:** Read the one-line **Files:** form of a plan task (#771)

### Documentation

- **plan:** Add spec and plan for getting-started guide (#745)
- **pause:** Add spec and plan for pipeline-resume re-label dispatch
- **self-fix:** Add spec and plan for the stale re-review head SHA (#738)
- **plan:** Add spec and plan for review-only re-run (#739)
- **spec:** Add design for /enrich size labels (#694)
- **spec:** Refine size heuristic numbers (#694)
- **plan:** Add implementation plan for /enrich size labels (#694)
- **plan:** Keep size-label plan lint-clean per task (#694)

## [2.7.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.7.0) - 2026-12-06

**Upgrading from 2.6.x:** no change to a consumer's `agent.yml` is needed. The
run report now names the billing source (#757). The autopilot lane can enrich
through the Claude Agent SDK, so it draws the Max plan's monthly API credit:
opt in per host with `enrich_runtime=sdk` in `autopilot.conf`, run `npm ci` in
`scripts/sdk-runner`, and set `AUTOPILOT_ANTHROPIC_API_KEY` in `autopilot.env`
(#758, see `docs/AUTOPILOT.md`). Hosts without the key stay on the CLI path.

### Added

- **report:** Show the billing source in the run report (#757)
- **autopilot:** Run headless enrichment through the Agent SDK (#758) (#760)

### Documentation

- **report:** Add spec and plan for the billing source in the run report (#751) (#756)
- **autopilot:** Add spec and plan for Agent SDK enrichment (#758) (#759)

## [2.6.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.6.0) - 2026-12-05

**Upgrading from 2.5.x:** no change to a consumer's `agent.yml` is needed. A
repo that sets `ANTHROPIC_API_KEY` now runs the Claude implement step through
the Claude Agent SDK instead of `claude-code-base-action`, so it draws the Max
plan's monthly API credit before purchased credit (#752). The step needs Node
(installed by `actions/setup-node`) and npm registry access on the runner.
Repos without the key are unchanged.

### Added

- **azdo:** Add pwsh to the dotnet agent image (#735)
- **autopilot:** Enrich-only mode for human-merge repos (#740)
- **implement:** Add Agent SDK runner script (#752)
- **implement:** Run the Claude implement step via the Agent SDK when ANTHROPIC_API_KEY is set (#752)

### Fixed

- **implement:** Stream Agent SDK messages to the step log and tidy #752 docs
- **implement:** Log only a sanitized summary from the Agent SDK runner (#752)

### Documentation

- **azdo:** Record the PR-validation Layer-3 run (#732)
- **azdo:** Add spec and plan for pwsh in the dotnet image (#733) (#734)
- **spec:** Partials defaults vs opt-in design (#746)
- **plan:** Partials defaults vs opt-in implementation plan (#746)
- **implement:** Add design for the Agent SDK implement runtime (#752)
- **implement:** Add plan for the Agent SDK runtime (#752)
- **consumer-setup:** Describe the Agent SDK path for ANTHROPIC_API_KEY (#752)

## [2.5.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.5.0) - 2026-11-30

**Upgrading from 2.4.x:** no change to a consumer's `agent.yml` is needed. To
bill Claude implement runs to API credit instead of the Max subscription, set an
`ANTHROPIC_API_KEY` secret and forward it from `agent.yml` (#540, see
`docs/CONSUMER-SETUP.md`). Stubs generated by `onboard-consumer.sh` now forward
it; they need this release or newer, because a caller may only pass a secret the
called workflow declares.

### Added

- **skills:** Add /reclaim-memory — free RAM by closing stale sessions safely (#675)
- **azdo:** Restore from a private package feed under the agent user boundary (#641) (#678)
- **azdo:** Migrate a consumer's open GitHub issues to work items (#642) (#687)
- **azdo:** Write Markdown into Markdown-format work items (#683) (#696)
- **azdo:** Restore private NuGet feeds in PR build validation (#699) (#705)
- **migrate:** Roll the backlog milestone guard out to existing consumers (#653) (#666)
- **enrich:** Flag plans that edit workflow files before dispatch (#720)
- **implement:** Optional ANTHROPIC_API_KEY for the Claude implement step (#715)

### Fixed

- **azdo:** Size the turn budget from the plan file the work item points to (#651) (#680)
- **azdo:** Restore a solution outside the repo root via AWF_NUGET_RESTORE (#682) (#691)
- **skills:** Reclaim-memory ignores NBSP on empty input lines (#716)
- **azdo:** Accept the checkout task's sparse-checkout config (#719) (#722)
- **azdo:** Stop handing NuGet an empty file as its plugin path (#723) (#724)
- **milestone:** Warn when Forgejo triage hits its 100-issue cap (#663) (#721)
- **tests:** Feed grep -q a here-string, not a pipe, under pipefail (#660) (#727)
- **azdo:** Honour the feed scripts' test hooks only behind --test-hooks (#725) (#726)

### Documentation

- **specs:** Spec and plan for the Forgejo triage truncation guard (#663) (#673)
- **azdo:** Add spec and plan for the private-feed pre-restore (#641) (#674)
- **azdo:** Add spec and plan for sizing the ADO turn budget from the plan file (#651) (#677)
- **azdo:** Add spec and plan for migrating open GitHub issues to work items (#642) (#685)
- **azdo:** Add spec and plan for the cutover runbook (#643) (#686)
- **azdo:** Add spec and plan for Markdown work items with the plan inline (#683) (#688)
- **azdo:** Add spec and plan for private-feed restore targets (#682) (#689)
- **azdo:** Cutover runbook from GitHub to Azure DevOps (#643) (#690)
- **azdo:** Record the private-feed pre-restore Layer-3 run (#701)
- **azdo:** Spec and plan for PR validation with a private feed (#699) (#704)
- **azdo:** Spec and plan for PR validation on its own pool (#703) (#706)
- **azdo:** Run PR validation on its own agent pool (#703) (#710)
- **spec:** Optional ANTHROPIC_API_KEY for the Claude implement step (#540)
- **plan:** Implementation plan for optional ANTHROPIC_API_KEY (#540)
- **specs:** #645 spec and plan say next is deprecated, not kept (#709)
- **tests:** Spec and plan for grep -q SIGPIPE flake (#660) (#717)
- **specs:** #664 spec and plan for the workflow-file dispatch guard (#718)

## [2.4.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.4.0) - 2026-11-20

**Upgrading from 2.3.x:** no change to a consumer's `agent.yml` is needed. This
release restores the AI review: `claude.ai/install.sh` changed upstream, and
with the old pinned checksum every review job failed with "installer checksum
mismatch" (#669).

### Added

- **commands:** /parked and /roadmap move issues to backlog instead of stripping the milestone (#656)

### Fixed

- **azdo:** Judge the implement run behind an agent user boundary (#626)
- **runners:** Re-pin the Claude installer checksum (#669)

### Documentation

- **specs:** Spec for the backlog guard rollout (#653)
- **plans:** Plan for the backlog guard rollout (#653)
- Replace the personal Azure DevOps org name with a placeholder (#668)

## [2.3.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.3.0) - 2026-11-19

**Upgrading from 2.2.x:** no change to a consumer's `agent.yml` is needed on
GitHub-hosted runners. **Self-hosted consumers must act:** when `runner-labels`
names a self-hosted pool, set `gate-runner-labels` to GitHub-hosted or
ephemeral runners, or opt in with `allow-shared-gate-runner: true` (ephemeral
runners only) — otherwise the run is refused before the agent starts
(#592 F7, #640). New behaviour a consumer will see:

- **Backlog milestone guard (opt-in).** A new reusable workflow
  `backlog-milestone.yml` gives an issue opened or reopened without a milestone
  the standing `backlog` milestone (#646, freaxnx01/ai-instructions#61). Repos
  onboarded with `scripts/onboard-consumer.sh` from now on get the
  `issue-milestone.yml` caller; existing consumers add it per
  `docs/CONSUMER-SETUP.md` §3d. A repo without an open `backlog` milestone gets a
  warning, never a new milestone.
- A failure of the implement job before the agent starts now posts a run report
  and stamps `ai:failed` (#597), and the run is judged in a separate gate job
  (#571, #640).
- Every review comment carries a machine-readable `ai-review` marker (#593).

### Added

- **commands:** Add /release-package to drive a repo's release recipes (#572)
- **intake:** Label new issues needs-enrichment on intake (#549) (#556)
- **integration:** Flag path-scoped rules opencode cannot see (#563)
- **docs:** Self-updating Software Factory knowledge bundle (#601) (#603)
- **review:** Machine-readable ai-review marker (#593) (#604)
- **enrich:** Per-repo policy to let headless enrich proceed on [low] assumptions (#610)
- **new:** Fall back to the backlog milestone instead of none (#649)
- **milestone:** Assign the backlog milestone to issues opened without one (#646) (#654)

### Fixed

- **alarm:** Keep the ntfy server address out of the repo and run logs (#524)
- **security:** Judge the implement run in a separate gate job (#535) (#571)
- **pipeline:** Retry apt and report pre-agent failures (#597) (#607)
- **azdo:** Guard the two unchecked paths in azdo.sh (#623)
- **security:** Close the remaining gate-isolation gaps after #571 (#640)

### Documentation

- **partials:** Drop the 'Details gerne auf Anfrage' offer line from mails (#595)
- **review:** Spec and plan for the ai-review marker (#593)
- **review:** Reword plan verification step (#593)
- **partials:** Require leading TL;DR in /btw side answers (#600)
- **pipeline:** Spec and plan for apt retry and pre-agent failure reports (#597)
- **pipeline:** Spec and plan for the Software Factory knowledge bundle (#601)
- **pipeline:** Record operator decisions in the #597 spec
- **pipeline:** Mark #601 open questions as accepted calls
- Spec and plan for #495
- **azdo:** Add spec and plan for #498
- Spec and plan for #501
- **azdo:** Spec and plan for the /rev write guard (#500)
- **enrich:** Add spec for re-enrichment replacing its own sections (#499)
- **enrich:** Add implementation plan for re-enrichment replacing its own sections (#499)
- **azdo:** Spec and plan an agent user boundary (#591) (#614)
- **specs:** Record landing order for #498, #499 and #500
- **todo:** Park the leak-term find from the #591 enrichment (#625)
- **adr:** Cite ADR-017 for the GitHub-only pipeline claim in /new and /route (#622)
- **gate:** Spec and plan for the remaining gate-isolation gaps (#592) (#631)
- **enrich-batch:** Add spec and plan for #618
- **specs:** Spec and plan for #616 (stale GitHub-only pipeline claim)
- **specs:** Widen #616 to five files, add commands/queue.md
- **specs:** Spec and plan for /new backlog fallback (#645) (#647)
- **specs:** Spec and plan for #644 (parked/roadmap move to backlog)
- **specs:** Drop next from #644 spec and fixtures (deprecated by ai-instructions#62)
- **milestone:** Spec and plan for the backlog milestone guard (#646)
- **milestone:** Fix a shellcheck directive in the #646 plan
- **milestone:** Rename the #646 test runner to avoid #644's runner

## [2.2.1](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.2.1) - 2026-11-11

Hotfix on top of 2.2.0; no change to a consumer's `agent.yml` is needed.

### Bug Fixes

- *(pipeline)* Fall back to the ripgrep release binary when apt is unreachable (#598). An Ubuntu mirror failing DNS no longer fails every dispatch at "Ensure toolchain".

## [2.2.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.2.0) - 2026-11-10

**Upgrading from 2.1.x:** no change to a consumer's `agent.yml` is needed; the
reusable workflow's inputs, secrets and permissions are unchanged. New behaviour
a consumer will see:

- Every run report ends with a hidden, machine-readable `<!-- ai-run: {...} -->`
  line (ADR-021, #585). The visible report is byte-identical to 2.1.x. bridge
  reads it to decide retry vs. human (freaxnx01/bridge#367).
- A resume clears `ai:paused` before dispatching, so it cannot double-dispatch
  (#536), and an opencode run cut off after a tool-calls step is retried instead
  of reported as success (#565).
- The Azure DevOps pipeline (#573) is new and opt-in; GitHub consumers are
  unaffected.

### Added

- **skills:** Add /retitle — name Herdr tab and Claude Code session together (#541)
- **partials:** Add decision-interview — ask decisions via AskUserQuestion (#543)
- **azdo:** Tag-triggered ai-implement pipeline PoC (#573) (#576)
- **azdo:** Harden the Azure Pipelines ai-implement agent (#573) (#577)
- **azdo:** PR build validation for agent PRs (#573) (#581)
- **azdo:** Opt-in .NET tool-chain variant of the agent image (#573) (#582)
- **azdo:** In-job retry and attempt cap for ai-implement (#573) (#584)
- **azdo:** AI review and opt-in self-fix after the draft PR opens (#573) (#586)
- **report:** Machine-readable run marker in post-run-report.sh (#588)

### Fixed

- **commands:** Send milestone due_on at midday UTC, not midnight (#542)
- **new:** Send general-<month> milestone due_on at midday too (#544)
- **opencode:** Refresh the pinned installer checksum (#546)
- **handoff:** Allow committing on main in trunk-based repos
- **opencode:** A run cut off after a tool-calls step is retried, not called success (#565)
- **resume:** Clear ai:paused before dispatching so a resume cannot double-dispatch (#536) (#555)
- **autopilot:** Load GH_TOKEN through direnv instead of a second PAT copy (#509) (#557)

### Documentation

- **autonomy:** Add specs and plans for #535, #536, #509, #549, #550 (#552)
- **spec:** Path-scoped rules for consumer repos
- **plan:** Path-scoped rules — ai-instructions, sync, /integration
- **plan:** Gate the pointer swap behind the sync release
- **opencode:** Add spec and plan for #558 (#564)
- **review:** Add spec and plan for #568 (#569)
- **pipeline:** Add spec and plan for #567 (#570)
- **azdo:** Specs and plans for the Azure DevOps gap items (#573) (#580)
- **report:** Add run marker design spec (#585)
- **report:** Add run marker implementation plan (#585)
- **report:** Number the run marker ADR 021, survive the #571 gate-job split (#585)
- **report:** Fix ADR reservation note in run marker plan (#585)
- **report:** Account for #584's Azure DevOps run reports in the marker spec (#585)
- **report:** #584 has merged — update the Azure DevOps notes (#585)
- **todo:** Park 2026-10-16 claude-md follow-ups (#545)

## [2.1.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.1.0) - 2026-10-15

**Upgrading from 2.0.x:** no change to a consumer's `agent.yml` is needed. The
reusable workflow's inputs and permissions are unchanged; the only interface
additions are the optional `NTFY_TOKEN` secret and the
`ai-review-ai-merge-outcome-label` output. New behaviour a consumer will see:

- A run that fails on exhausted OpenRouter credit opens a `pipeline-paused`
  alarm issue and holds further dispatches until it is closed (#517, #521); set
  `NTFY_URL` / `NTFY_TOPIC` vars and `NTFY_TOKEN` to get a push. See `docs/ALARMS.md`.
- An unresolvable opencode model id stops in preflight as `model_not_found`
  instead of retrying on Claude (#518).
- The implement job now fails red when the agent run failed (#439).
- `v2.0.7` was cut off `main`; its fix (#421) is part of this release too.

### Added

- **models:** Keep Fable to a deliberate per-issue choice (#350)
- **354:** Define the quality gate once, with both callers delegating (#360)
- **enrich:** Parse --headless, which implies --quick (#373)
- **autopilot:** Load and validate the host-local config (#373)
- **autopilot:** Select enrichable candidates, oldest first (#373)
- **autopilot:** Gate repos on ai-review-ai-merge and a run gate (#373)
- **autopilot:** Keep a clean managed clone per allowlisted repo (#373)
- **autopilot:** Wrap one headless enrich per nested session (#373)
- **autopilot:** Add the driver with its guards and dry run (#373)
- **autopilot:** Dispatch clean enrichments, escalate the rest (#373)
- **commands:** Add /autopilot, dry-run by default (#373)
- **setup:** Ship the autopilot timer units and runbook (#373)
- **runners:** Install the Claude Code CLI via the native installer
- **runners:** Distinguish a runner-blocked review from a review-blocked PR
- **pipeline:** Probe whether an agent PR's checks can run
- **pipeline:** Report blocked PR checks on the issue
- **pipeline:** Report the PR number from verify-or-recover-pr
- **pipeline:** Surface PRs whose required checks cannot run
- **pipeline:** Wire the checks probe into agent-implement.yml
- **runners:** Extract the verified-installer fetch to scripts/lib
- **runners:** Install opencode via its native installer
- **pipeline:** Wire the freaxnx01-pipeline GitHub App into this repo
- **azdo:** Add shared ADO query primitives as a sourced library
- **azdo:** Add field resolution, node listing, and WIP derivation
- **milestone:** Add the Azure DevOps section
- **prs,triage:** Add the Azure DevOps sections
- **commands:** Add Azure DevOps sections for the composition commands
- **new,parked,roadmap:** Add the Azure DevOps sections, with azdo_set_tags
- **forge:** Add the read-path adapter, GitHub only
- **forge:** Add the four write verbs
- **forge:** Implement the Azure DevOps adapter (#253 step 3)
- **forge:** Add the PR verb and the Azure DevOps entry point (#253 step 4)
- **migrate:** Rename the deprecated flow inputs across a fleet (#451)
- **commands:** Add /integration — agent-workflow + ai-instructions wiring report (#450)
- **consumer:** Add a caller-permissions rewriter to migrate-consumers (#441)
- **consumer:** Roll out missing caller permissions as one PR per repo (#441)
- **commands:** /advisor — run the Software Factory advisor in Claude Code (#461)
- **advisor:** Let the advisor arm auto-merge of its own docs-only PRs (#475)
- **pipeline:** Grade a run against the plan and gate AI-merge on coverage (#473)
- **advisor:** Allow the advisor to set secrets, keep delete denied (#477)
- **partials:** Add temp-files partial (#481)
- **partials:** While the pipeline runs, enrich the next wave (#313)
- **enrich-batch:** Add the interactive batch enrichment command (#493)
- **azdo:** Port the enrichment write-back so /enrich and /enrich-phased can write (#488) (#494)
- **pipeline:** Alarm and pause on OpenRouter credit/key-limit failures (#517) (#520)

### Changed

- **runners:** Source the shared fetch-verified-installer
- **build-agent-prompt:** Add the ISSUE_JSON injection seam
- **scripts:** Route issue writes through the forge adapter

### Fixed

- **354:** Put plan tasks at h3 so the turn budget is sized (#358)
- **pipeline:** Size the turn budget from either task heading level (#363)
- **autopilot:** Use here-string for enrich prompt, tighten log assertion
- **autopilot:** Fail closed on unknown label state, log escalations
- **autopilot:** Require positive enrichment evidence before dispatch
- **autopilot:** Move test-gate declaration into host-local config
- **autopilot:** Discriminate repo test, split outcome string, doc notes
- **autopilot:** Route printf EPIPE into SIGPIPE handler
- **labels:** Create needs-human label for autopilot escalation
- **autopilot:** Ensure pipeline labels before first dispatch
- **runners:** Drop npm from the AGENT=claude install path
- **pipeline:** Deliver the implementation contract to the agent
- **runners:** Take opencode off the shared npm global prefix
- **ci:** Grant actions: write so retry-dispatch can actually re-dispatch
- **issues:** Issue ADO's WIQL through a mechanism that returns data
- **issues:** Fire the ADO Area Path guard on TF51011, not on emptiness
- **issues:** Correct the ADO iteration listing's --query path
- **detect-forge:** Parse remotes by shape so an ssh port is not a path segment
- **onboard:** Declare the agent and grant actions: write in the stub
- **labels:** Match the parked label as plain ASCII
- **pipeline:** Stop counting runs that never started as attempts
- **ci:** Randomise the GITHUB_ENV delimiter, and extract the step to a script
- **prompt:** Make the closing instructions forge-specific
- **azdo:** Make the entry point actually complete a run
- **pipeline:** Make pipeline pushes act as the App
- **ci:** Restore the Layer-2 guard by matching the caller's permissions
- **ci:** Honour dry-run in the OpenCode toolchain steps
- **retry:** Keep every opencode error message in the adapter result (#439)
- **retry:** Retry a 0-turn opencode model-not-found as transient (#439)
- **implement:** Fail the job when the agent run failed (#439)
- **consumer:** Detect caller stubs that under-grant the reusable workflow (#434)
- **consumer:** Flag permission gaps in the migrate-consumers inventory (#434)
- **consumer:** Fail loud on checker errors, count only the calling job (#434)
- **autopilot:** Require the test gate to have actually gated a pull request (#444)
- **consumer:** Fail the repo on a failed PR lookup, back off pr create (#441)
- **consumer:** Reject --fix-perms with --rename-flow (#441)
- **milestone:** Send due_on at midnight UTC, the only time GitHub keeps (#460)
- **commands:** Rename /advisor to /factory-advisor, read run actors via REST (#467)
- **enrich:** Headless escalation fails closed — ensure needs-human, never hang (#471)
- **pipeline:** Bound the review self-fix on its own and say when it does not finish (#476)
- **pipeline:** Pass the author allowlist to verify-or-recover-pr (#479)
- **pipeline:** Read required checks with the App token in the AI-merge job (#483)
- **tests:** Unset REPO (and ISSUE_BODY) explicitly in leak-prone assertions
- **review:** Review failures are not `block` verdicts (#490) (#506)
- **opencode:** Preflight and classify an unresolvable model id as model_not_found (#518) (#527)
- **security:** Alarm state marker injection and forgeable credit classification (#521) (#534)

### Security

- **specs:** Add design for taking opencode off the shared npm prefix

### Documentation

- **todo:** Add the Azure DevOps manual test plan
- **contract:** Say `gh pr create --draft` explicitly (#352)
- **354:** Add spec and plan for one quality-gate definition (#356)
- **354:** Add Task 0 for the markdownlint globs gap (#357)
- **359:** Add spec and plan for sizing turns from either heading level (#361)
- **claim:** Spec and plan for the implement claim (#366) (#367)
- **todo:** Record the quality-gate session, and correct two stale items (#368)
- **autopilot:** Design spec for the unattended enrich lane (#373)
- **autopilot:** Correct test registration and kill-switch doc home (#373)
- **autopilot:** Implementation plan for the unattended enrich lane (#373)
- **autopilot:** Fix three nested code fences in the plan (#373)
- **adr:** Record how the unattended lane drives /enrich (#373)
- **enrich:** Specify headless mode and its needs-human exit (#373)
- **superpowers:** Amend the autopilot spec with implementation fixes
- **ado:** Record the first live-org run of the manual test plan
- **specs:** Add CLI install unification design for #302
- **plans:** Add implementation plan for #302 CLI install unification
- **ai-notes:** Fix typo failing the typos pre-commit hook
- **specs:** Add design for surfacing blocked agent-PR checks (#364)
- **plans:** Add implementation plan for #364 blocked PR checks
- **plans:** Rename for_ test variables to satisfy the typos hook
- **ado:** Complete the manual test plan with the sections 7-9 write pass
- **ado:** Record that CONTAINS matches whole tags, and mark the plan as run
- **specs:** Link the parked opencode follow-up from the #302 spec
- **changelog:** Merge the #302 entries into the existing Unreleased sections
- **387:** Add design for parsing remotes by shape, not first delimiter
- **387:** Add implementation plan for the ssh-port parse fix
- **386:** Add spec and plan for the ADO section's live-org fixes
- **286:** Add spec and plan for porting the remaining ADO sections
- **397:** Add spec and plan for renaming the parked label to ASCII
- **plans:** Reword a term that crate-ci/typos wrongly corrects
- **plans:** Add implementation plan for #395 opencode native install
- **issues:** Drop the ADO tag rationale that describes a non-problem
- **issues:** Retire the ADO epistemic caveat, the section is verified
- **setup:** Name the two wiring steps the App runbook omitted
- **specs:** Add design for excluding non-starts from the attempt cap
- **plans:** Add implementation plan for #393 attempt-cap non-starts
- Say parked, not the emoji form, and record ADR-016
- **253:** Audit agent-implement and design the forge adapter
- **253:** Add the step-1 implementation plan
- **specs:** Add design for making pipeline pushes act as the App
- **plans:** Add implementation plan for #430 App-token pushes
- **setup:** Require the App's Workflows permission, and say what the token governs
- **plans:** Mark Task 3 Step 1 landed, drop the stale permission count
- **specs:** Add design for making the autopilot gate actually gate
- **plans:** Add implementation plan for #381 autopilot gate
- **specs:** Add specs and plans for #434 and #439
- **retry:** Explain the transient model-not-found retry (#439)
- **factory-map:** Correct stale list_issues quirk, note overview gap (bridge#324, #325)
- **consumer:** Explain the perms column in the fleet inventory (#434)
- **specs:** Add spec and plan for #441
- **consumer:** Document the --fix-perms rollout (#441)
- **todo:** Record the consumer-permissions / retry session
- **enrich:** Add spec and plan for #458 (#470)
- **pipeline:** Add spec and plan for #457 (#472)
- **handoff:** Record the auto-lane e2e outcome and retire the handoff (#484)
- **ai-notes:** Record the completed Azure DevOps forge work (#487)
- **ai-notes:** Record the handoff-index session (#327)
- **azdo:** Stop citing a blocker that has shipped (#489)
- **enrich:** Add cost rules — model by issue size, no dry runs, max 4 concurrent (#485)
- **azdo:** Add the spec and plan for the enrichment write-back (#488) (#491)
- **processing-test-feedback:** Look at attachments, resume check for filed entries (#503)
- **review:** Add spec and plan for #490 (#504)
- **processing-test-feedback:** Handle Testhub exports (#515)
- **spec:** Pipeline credit/key-limit alarm design (#517)
- **plan:** Pipeline credit/key-limit alarm plan (#517)
- **spec:** Add spec and plan for the alarm trust boundary (#521)
- **spec:** Opencode model-not-found design and plan (#518)
- **spec:** Amend #521 with confirmed budget rule, 403 handling, landing order
- **spec:** Amend #521 — a provider 403 pauses only on an exhausted key (C5)

## [2.0.7](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.0.7) - 2026-09-27

### Fixed

- **pipeline:** Grant `actions: write` on the implement job so the retry dispatch can fire (#421)

  A job-level `permissions:` block replaces the inherited set rather than merging with
  it, so `actions: write` granted by a consumer's caller was dropped at the job boundary
  and every retry died on `HTTP 403: Resource not accessible by integration`. A
  recoverable provider hiccup therefore became a permanent `ai:failed` needing a human.
  Patch release off 2.0.6: this is the only change, so consumers pinned to `v2` get the
  fix without the unreleased work on `main`.

## [2.0.6](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.0.6) - 2026-09-14

### Added

- **pipeline:** Warn a consumer when its pinned major line is stale (#346)
- **scripts:** `migrate-consumers.sh` — fleet inventory and major-line migration (#346)

### Fixed

- **find-pipeline-pr:** Verify the PR actually closes the issue (#343) (#345)
- **onboard:** Resolve the pin at run time instead of baking a major into the script (#346)

## [2.0.5](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.0.5) - 2026-09-13

### Fixed

- **pipeline:** Route model and max-turns through claude_args, cap the step itself (#341) (#342)

## [2.0.4](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.0.4) - 2026-09-13

### Fixed

- **pipeline:** Restore the tool allowlist via claude_args (#339) (#340)

## [2.0.3](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.0.3) - 2026-09-13

## [2.0.2](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.0.2) - 2026-09-13

### Fixed

- **pipeline:** Upload the raw Claude execution log as an artifact (#338)

## [2.0.1](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.0.1) - 2026-09-12

### Fixed

- **pipeline:** Update the Claude Code CLI the runner installs (#337)

## [2.0.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v2.0.0) - 2026-09-12

### Added

- **new:** Propose a milestone at filing time; strip it on defer/repark (#298)
- **partials:** Correspondence conventions — German style + email style (#304)
- **handoff:** Derive a handoffs.md overview and fan out under Herdr (#306)
- **azdo:** Detect Azure DevOps as a third forge; add /issues support
- **azdo:** Guard the 11 commands without an Azure DevOps section
- **commands:** Add /ai-funnel — backlog readiness, not dispatch outcome
- **triage:** Add model:fable for design-shaped work on the Claude path (#330)
- **commands:** Add /queue — issues in implementation order (#329)

### Fixed

- **implement:** Apply the trigger label alone so a missing review label cannot deadlock dispatch (#308)
- **review:** Install the CLI into a job-local prefix, not the shared global one (#309)
- **pipeline:** Warn when the PR will not auto-close its issue (#310)
- **hooks:** Resolve the branch slug in handoff-resume (#317)
- **ai-stats:** Union ClosedEvent.closer so agent PRs count as shipped
- **pipeline:** Set a git identity before the agent runs (#335)
- **release:** Move the v1 major tag when a release is published (#261) (#336)

### Documentation

- **azdo:** Disclose the --query gap; record the 11-command guard as a trap
- **azdo:** Renumber this ADR 011 -> 012 after #306 claimed 011
- **release:** Spec and plan for the moving major tag (#261) (#312)
- **partials:** Require bold + backticked TL;DR marker (#314)
- **changelog:** Record /ai-funnel, and fix a typos-hook failure
- Add a command cheat sheet, and define ship rate once
- **cheatsheet:** Drop a retracted claim, and finish two remedies
- **cheatsheet:** Collapse a double blank line (MD012)
- **changelog:** Fold the #319 entry into the existing Fixed section

<!-- A leftover from the v2.0.0 cut: this section sits between v2.0.0 and
     v1.11.0 and holds content that shipped, so it is history, not the live
     Unreleased section at the top of the file. Left as-is rather than
     rewritten; the duplicate-heading rule is suppressed for this one heading. -->
<!-- markdownlint-disable-next-line MD024 -->
## [Unreleased]

### Deprecated

- **naming:** the inputs `auto-review` / `pre-preview`, the labels
  `ai-auto-review` / `ai-pre-preview`, and the output `auto-review-enabled`
  still work but emit a warning annotation naming the replacement.
  **Removed in v3.** See the migration section in `docs/CONSUMER-SETUP.md`.

### Removed

- **commands:** Remove `/gh:done` `/gh:enrich` `/gh:enrich-phased` `/gh:issues`
  `/gh:milestone` `/gh:new` `/gh:parked` `/gh:prs` `/gh:roadmap` `/gh:route`
  `/gh:triage` `/gh:work` and their `/fj:*` equivalents — merged into the
  forge-agnostic `/done` `/enrich` `/enrich-phased` `/issues` `/milestone`
  `/new` `/parked` `/prs` `/roadmap` `/route` `/triage` `/work` commands.
  **BREAKING CHANGE:** anyone invoking a `gh:x`/`fj:x` name directly for one of
  these 12 concepts must switch to the prefix-less command; re-run
  `setup/link-commands.sh` to pick up the change (#198, #199).

### Added

- **azdo:** The dotnet agent image ships a pinned, hash-verified PowerShell (pwsh 7.7.0) (#733)
- *(migrate)* `scripts/migrate-consumers.sh --add-milestone-guard` rolls the backlog milestone guard out to existing consumers, one PR per repo (#653). Dry run by default; per repo it reports the pinned ref, whether the `issue-milestone.yml` stub and the `backlog` milestone are there, and how many open issues carry no milestone. `--apply` creates a missing `backlog` and opens the PR on `ci/backlog-milestone-guard`. A repo pinned below `v2.3.0` is skipped rather than handed a stub that 404s, and a closed `backlog` fails the repo rather than being reopened.
- **azdo:** Azure DevOps PR build validation restores private NuGet feeds from the target branch (#699). Two trusted steps in `templates/azdo/pr-validation.yml`, skipped while `AWF_NUGET_FEEDS` is empty: one clones agent-workflow at the pinned ref, the other (`scripts/azdo-pr-feed-restore.sh`, the only step the job token is mapped into) restores the PR merge commit's first parent hermetically and hands the untokened build step `NUGET_FALLBACK_PACKAGES`; `scripts/azdo-pr-feed-cleanup.sh` empties the cache on every outcome. A PR that adds or raises a private reference still needs a human override. The template's `fetchDepth: 2` applies to every copy, private feeds or not; a repo without private feeds whose build needs history (GitVersion, MinVer, Nerdbank.GitVersioning) may drop that line. See `docs/AZDO-PIPELINE-SETUP.md` section 9.6.
- **azdo:** `azdo_description_format` and `azdo_set_markdown_description` in `scripts/lib/azdo.sh` read a work item's description format and write a Markdown description, keeping the Markdown format (#683).
- **azdo:** `scripts/migrate-gh-issues-to-azdo.sh` migrates a consumer's **open** GitHub issues to Azure DevOps work items for the cutover (#642). One Markdown-format work item per issue, so the body arrives verbatim; comments copied in order with an author/date header; labels mapped to tags with the pipeline's own left behind. Each migrated issue gets a link comment carrying a marker, so a re-run skips it, and `--dry-run` writes nothing. See `docs/AZDO-PIPELINE-SETUP.md` section 15.
- **azdo:** `docs/AZDO-CUTOVER.md` — the ordered runbook for moving a consumer repository from GitHub to Azure DevOps as its only forge, with the GitHub repository kept as a read-only archive (#643). Ten checkable steps: preconditions, backup, freeze, last mirror sync, disabling the GitHub workflows, the ADO setup, the issue migration, verification, closing and archiving, and rollback. Linked from `docs/AZDO-PIPELINE-SETUP.md`.
- **azdo:** The driver restores private Azure Artifacts feeds (`AWF_NUGET_FEEDS`) into a read-only package folder before the agent starts, and refuses the run when the restore fails (#641). See `docs/AZDO-PIPELINE-SETUP.md` section 14.
- *(milestone)* Issues opened or reopened without a milestone get the standing `backlog` milestone (#646, freaxnx01/ai-instructions#61). New reusable workflow `backlog-milestone.yml`; `scripts/onboard-consumer.sh` writes the `issue-milestone.yml` stub. A repo without an open `backlog` milestone gets a warning — it is never created. `scripts/backfill-backlog-milestone.sh -R <owner/repo> [--apply]` sweeps existing issues (dry run by default). GitHub-only.
- *(pipeline)* A failure of the implement job **before the agent starts** now posts a run report on the issue naming the failed step, stamps `ai:failed`, and carries an `ai-run` marker with `class: "pre_agent"` (ADR-023, #597). It does not count as an attempt, so a repeated outage is bounded by `MAX_NON_STARTS` rather than burning the issue's budget.
- **review:** Every GitHub review comment ends with one hidden
  `<!-- ai-review: {…} -->` marker carrying the verdict, the full head SHA it
  applies to, the blocking/nit concern counts and — only where `self-fix` is
  enabled — the self-fix state, so a consumer can gate Merge on the verdict for
  a PR's current head without regexing prose. The
  visible comment and the `<!-- review-pr:<sha> -->` idempotency marker are
  byte-identical. Azure DevOps emits no marker in v1. Schema, versioning and the
  consumer trust rule: ADR-022 in `docs/DECISIONS.md` (#593)
- **report:** Every GitHub run report ends with one hidden `<!-- ai-run: {…} -->`
  marker carrying the run's attempt number, failure class, retry decision, PR and
  whether it counts as an attempt, so a consumer no longer regexes the Markdown.
  The visible report is byte-identical (golden-file tested) and the attempt cap
  and `/ai-stats` keep reading it unchanged. Azure DevOps emits no marker in v1.
  Schema, versioning and the consumer trust rule: ADR-021 in `docs/DECISIONS.md` (#585)
- **commands:** `/integration` — per-repo or fleet-wide report of how a repo is wired
  into agent-workflow and ai-instructions: pinned ref against the current release,
  agent/model, flow, timeouts, and the repo-side state a run silently depends on
  (secrets forwarded vs. set, the `ai-*` labels, Actions-can-create-PRs, auto-merge).
  Instructions drift is judged by comparing git blob SHAs against upstream `main`,
  because `ai-instructions` has no tags and the sync writes no provenance — so the
  report says "drifted", never "N commits behind", and says a secret is "set, not
  validated". Every read classifies its failure as absent / transient / fatal and
  retries the transient ones; a read that still fails makes the repo `unreadable`,
  graded with that one finding alone rather than with conclusions drawn from data
  that was never read. So neither a rate-limited sweep nor a token without admin
  scope can quietly report a wired repo as not-integrated or invent a missing
  secret.
- **migrate-consumers:** `--rename-flow` renames the deprecated flow inputs across a
  fleet — `pre-preview` → `ai-review-human-merge`, `auto-review` → `ai-review-ai-merge`.
  Both still work and both are removed in v3; a survey found 40 consumer repos still on
  the old spelling. Anchored to the key, so indentation and trailing comments survive
  and a mention inside a comment is left alone.
- **runners:** `ai:runner-blocked` — the review never started because the
  runner's toolchain is unmet, as distinct from `ai:review-blocked`, where the
  reviewer ran and refused to promote the PR. Previously a toolchain failure
  aborted the job and posted nothing at all (#384).
- **pipeline:** a run whose PR cannot get its required checks to run now says
  so — a warning at job start when `PIPELINE_APP_ID` is unset, a bounded probe
  of the PR's `statusCheckRollup` after it opens, an `ai:checks-blocked` label,
  and a warning block in the run report naming the remedy. Previously a stalled
  PR was indistinguishable from a finished one (#364).
- **docs:** `docs/PIPELINE-APP-SETUP.md` — operator runbook for configuring the
  pipeline GitHub App, which is what actually lets those checks run.
- **autopilot:** unattended enrich lane — `/autopilot` and
  `scripts/autopilot.sh` quick-enrich `needs-enrichment` issues in allowlisted
  repos and dispatch the clean ones, on a systemd timer, escalating anything
  undecidable to `needs-human` (#373)
- **enrich:** `--headless` flag — quick mode with no prompts; a one-way door or
  a `[low]` assumption routes to `needs-human` instead of asking (#373)
- **ci:** a `test` job in `.github/workflows/lint.yml` runs the Layer-1 suite on
  every PR. Nothing ran it before: `tests/run-*-tests.sh` lived only behind
  `just test`, so a PR breaking `run-script-tests.sh` — 693 assertions — merged
  green (#354, absorbing #353).
- **tests:** `tests/run-all.sh` is now the single definition of the Layer-1 test
  set, discovering every `run-*-tests.sh` with `find` rather than a hand-kept
  list. Both `just test` and the CI job call it, so the two cannot name different
  runners — `run-parse-enrich-args-tests.sh` and `run-link-skills-tests.sh` were
  in neither the old recipe nor CI, and so were run by nothing at all.
- **just:** new `lint-shell` recipe — the fast inner-loop path, shell and
  workflows only, for when the full gate is too slow.

- **release:** publishing a release now automatically moves the moving major
  tag (`vX`) to the released commit, forward-only — a hotfix released on an
  older line can no longer drag it backwards. `@vX` consumers pick up the new
  pipeline on their next dispatch, with no human step. (#261)
- **triage:** `model:fable` selects `claude-fable-5-1` on the Claude path, for
  work whose point is how it looks. It is an **override only** — the classifier
  never picks Fable on its own, because whether a task is design-shaped is the
  author's judgment, not a keyword heuristic's. Incompatible with
  `agent: opencode`, where it warns and falls through like the other Claude
  labels. The label is not created by `onboard-consumer.sh`; add it to a repo
  that wants it, as with every other `model:*` label.

- **commands:** `/queue` — open issues in implementation order, each with its
  readiness and whether it is already in flight (a linked PR, a local branch or
  worktree, or a running pipeline). Complements `/triage`, which sorts by
  category rather than sequence, and `/issues`, which hides work in flight
  instead of leading with it. Dependencies are inferred from issue text and the
  command is required to say so; an explicit `Blocked by #N` line in a body is
  honoured over its own reading, read from the full body rather than the
  preview.

- **models:** a cost guard (`scripts/lib/blocked-models.sh`) so Fable can only
  be reached by a deliberate per-issue choice. `model:fable` (#330) is
  unchanged and still selects `claude-fable-5-1` — the label *is* the decision.
  What is now substituted, with a warning annotation, is every route where
  nobody decided per issue: a Fable id in `default-model` or `escalate-model`
  (which the `claude-*` prefix test in `classify-task.sh` used to wave straight
  through, since it only separates Claude ids from OpenRouter ids), a Fable
  `review-model` (which drives both review and the self-fix loop), and a
  **retry** of a deliberate Fable run — attempt 2 onwards escalates off Fable
  rather than spending a second budget unattended. The keyword heuristic never
  picked Fable and still does not.

  Enforced at each point where `--model` gets its value: `classify-task.sh`
  (so a substituted id never reaches `$GITHUB_OUTPUT` or the run report
  either), `lib/agent-cmd-claude.sh`, `lib/agent-cmd-claude-fix.sh`, and
  `review-pr.sh`'s own ad-hoc wrapper. Guarding another model means adding one
  glob to `BLOCKED_MODEL_PATTERNS`.

- **triage:** an unrecognised `model:*` label now warns instead of resolving to
  the default silently — the same failure shape #330 removed for `model:fable`,
  now covered for typos (`model:opsu`) too.

- **docs:** new `docs/COMMAND-CHEATSHEET.md` — the task-shaped view of the
  console: the issue→PR path in the order you chain it
  (`/capture-idea` → `/new` → `/triage` → `/enrich` → `/gh:implement` →
  `/gh:review` → `/done`), the two measurement points (`/ai-funnel` before
  dispatch, `/ai-stats` after), how to read a run report, and a symptom→cause
  table for when a dispatch goes nowhere. Deliberately not a fourth inventory of
  all 37 commands — it cross-links the three that already exist and adds the
  route instead, so it does not rot when a command is added.

  Its **ship rate** section documents that "ship rate" is three different
  numbers with two different denominators, that `/ai-stats`'s "Issue shipped" and
  `/ai-funnel`'s "Shipped by the pipeline" are the same measure (both
  dispatched-only, `ai-stats.sh:174`), and that they nevertheless disagree today
  because of #319 — including that `shipped` gates the A–F grade, so an issue
  that shipped cleanly can currently read `F`. `docs/glossary.md` gains a
  **Ship rate** entry pointing there rather than duplicating the caveats.

- **commands:** new `/ai-funnel` — backlog readiness for the `ai-implement`
  pipeline, the question that comes before `/ai-stats`'s. It reports how many
  issues could be dispatched **at all**: open → live → carrying a plan → ready,
  with everything blocking the rest named per issue. "Ready" applies
  `/gh:implement`'s own preconditions, so a counted issue is one that command
  will accept. Backed by `scripts/lib/ai-funnel.sh` and 54 fixture assertions in
  `tests/run-ai-funnel-tests.sh`.

  A repo can have a flawless ship rate and still be starved, and no
  dispatch-outcome report can see it — an issue that was never dispatched leaves
  no dispatch record. On the milestone this was built against, 35 of 39 live
  issues were blocked on enrichment while the ship rate read 67%.

  It also reads **shipped** from `ClosedEvent.closer` rather than
  `closedByPullRequestsReferences` alone: GitHub forms no closing reference for a
  PR authored by `app/github-actions`, which is every PR this pipeline opens, so
  the reference list misses most agent-shipped issues. `/ai-stats` has the same
  bug and is fixed separately (#319). And it warns when a plan's task headings
  are at the wrong level (`## Task N` rather than `### Task N`), which
  `classify-turns.sh` scores zero — silently landing a large plan on the 50-turn
  floor (#297).

- **partials:** new `email-style.md` — mail drafts lead with a `TL;DR:` block
  stating the actual conclusion, then stay short: the mail carries the conclusion
  and the asks, not the reasoning chain that produced them. Detail is offered on
  request rather than pasted in. Notes how this differs from the chat-answer
  `TL;DR` rule, which repeats at the end of a long answer where a mail must not.

- **partials:** new `german-correspondence.md` — capitalize German address
  pronouns (`Du`/`Dir`/`Dein…`, `Ihr`/`Euch`/`Euer…`), leave quoted foreign text
  verbatim, and write real umlauts (`ä ö ü`) instead of `ae oe ue`. Also records
  why a "named HTML entities for Outlook" rule does not contradict it: the two
  govern different formats (plain text vs. the HTML Word renders).

- **commands:** `/handoff` and `/pickup` now maintain a **derived handoff
  overview** — `.claude/handoffs.md` for the repo (all worktrees) and
  `~/.claude/handoffs.md` for the machine (one section per repo) — rendered by the
  new `scripts/lib/handoff-index.sh`. Rows carry branch, worktree, phase, next
  step, save date, handoff file and resume line. The index is regenerated from the
  committed per-branch `.claude/handoff-<branch>.md` files on every run, so it is
  safe to write from many sessions at once; neither index is committed. Both
  commands also gained a **Herdr `all` mode**: `/handoff all` hands off every live
  `idle`/`done` agent in the Herdr session (skipping `working`/`blocked`/`unknown`,
  orchestrator last) and `/pickup all` resumes every session that has a handoff,
  reusing live panes only. See ADR-011.
- **azdo:** Detect Azure DevOps as a third forge and add an `## Azure DevOps`
  section to `/issues`. `detect_forge` keeps its two-field contract and gains
  `azdo <host>`, matched on hostname alone so an unauthenticated machine still
  routes to the ADO section; a new `resolve_azdo_context` returns
  `AZDO_ORG`/`AZDO_PROJECT`/`AZDO_REPO` as variables, since ADO project names may
  contain spaces. Milestones map to **Iteration Path**, PRs key on **`active`**
  (there is no `open`), and PR↔work-item links come from the first-class link API
  rather than a `closes #N` regex. Closed states and work-item types are read from
  the project's process template instead of hardcoded. See ADR-012 — including the
  hybrid case (ADO boards + GitHub code) recorded as out of scope.
- **azdo:** Guard the 11 commands that have no Azure DevOps section yet. Each
  gains a `## Azure DevOps` section that names the forge, explicitly refuses the
  GitHub/Forgejo fallback — `gh`/`tea` cannot read ADO work items, and on a
  writing command the fallback would aim at the wrong forge — and stops. All 12
  `## Unknown host` sections now name `az devops login` alongside
  `gh auth login` / `tea login add`.

- **ci:** `verify-or-recover-pr.sh` now **salvages uncommitted work**. A run that
  exited cleanly without opening a PR used to discard whatever it left in the
  workspace — the largest measured failure mode (24 of 48 failures across the
  fleet, reported as "run completed but no PR was opened"). Its work is now
  committed to a `salvage/issue-<n>` branch and opened as a draft PR. The run
  report flags it as `success (salvaged: ...)` so it is not counted as a clean
  success. Salvage is scoped to the clean-exit case; a genuine agent error is
  still owned by the existing handling, and the git writes only run inside
  GitHub Actions.

- **ci:** Add `scripts/check-attempt-cap.sh` and a `max-attempts` workflow input
  (default 2). After the cap, an issue is **parked for a human** instead of
  redispatched — measured across the fleet, extra attempts do not improve the
  odds, and the dispatches spent on issues that never shipped were pure loss.
  Set `max-attempts: 0` to disable.

- **ci:** **Escalate to Claude on retry.** From attempt 2 onwards a run switches
  to Claude (`escalate-on-retry`, default true; `escalate-model`, default
  `claude-sonnet-5`). A model that failed a job once rarely succeeds on an
  identical second run, so the retry is spent on a stronger agent instead. An
  explicit `agent:*` label still wins. Combined with the attempt cap this gives
  a fixed ladder: cheap attempt, Claude attempt, park.

- **ci:** Record whether an issue carried an `## Implementation Plan` when it was
  dispatched. The workflow stamps it, `post-run-report.sh` renders it as
  `**Plan:** enriched|none`, and `/ai-stats` groups ship rate and attempts by it
  — so the pipeline can finally answer whether enrichment predicts shipping.
  Runs from before this change report as `unknown`.

- **models:** Add the `model:glm` label for `z-ai/glm-5.2`.

- **commands:** Add `/ai-stats` — reports ai-implement dispatch statistics for the
  current repo (`--all` for every repo under the owner). Reconstructs each dispatch
  from `ai-implement` label events plus the `## ai-implement run` comments
  `post-run-report.sh` already posts, so no new bookkeeping is needed. Reports ship
  rate per issue and per dispatch, spend per shipped issue, an A-F grade per issue,
  and OK-rate/cost breakdowns by coding agent and by model. Backed by
  `scripts/lib/ai-stats.sh` and Layer-1 fixture tests in
  `tests/run-ai-stats-tests.sh`.

- **issues:** `/issues` takes an optional milestone argument, matching
  `/triage`'s — `/issues <name>` scopes the list to one milestone (exact title,
  else a unique case-insensitive substring), and `/issues pick` lists the open
  milestones with their counts and asks which. A bare `/issues` is unchanged and
  still lists every in-scope issue repo-wide. An argument that matches nothing,
  or more than one milestone, never resolves silently and never falls back to
  "all issues" — it asks. Rows now carry the milestone and its due date, which is
  what makes a wrongly resolved substring visible. On GitHub the scope is a
  server-side `filterBy:{milestoneNumber:}` on the existing GraphQL query — it
  takes the milestone *number*, not its title, so the REST milestones lookup runs
  even for an exact title, and passing the variable **empty** returns zero issues
  rather than all of them; the Forgejo half filters client-side for the same
  unverified-`&milestones=` reason as `/triage` (#289).
- **triage:** `/triage` takes an optional milestone argument — `/triage <name>`
  scopes the list to one milestone (exact title, else a unique case-insensitive
  substring), and `/triage pick` lists the open milestones with their counts and
  asks which. A bare `/triage` is unchanged and still lists every in-scope issue.
  An argument that matches nothing, or more than one milestone, never resolves
  silently and never falls back to "all issues" — it asks. On GitHub the scope is
  `gh issue list --milestone`, filtered server-side so the call stays one cheap
  request; the Forgejo half filters client-side because its `&milestones=` query
  parameter has not been verified against a live `tea`.
- **enrich:** `--quick` flag for non-interactive enrichment — suppress all
  clarifying questions and the user approval gate (except on [one-way
  doors](docs/glossary.md#one-way-door)), record all unaided decisions in an
  `## Assumptions` block with confidence markers and rejected alternatives,
  and include a `## Consequences` block for collateral effects. Converts the
  synchronous interview into an async review queue (#255)
- **enrich-phased:** concurrency lock — Phase `spec` now detects an existing
  `enrichment-ongoing` lock and acquires its own before brainstorming, using
  the same 24h staleness window `/enrich`'s lock now uses (see below) to
  absorb the `/clear` boundaries a phased run legitimately pauses across.
  Both steps run on a new run only, never on a resume — and a resume whose
  earlier stop (issue closed/parked, already-complete) would otherwise
  abandon the lock now releases it first. The state file is written only
  once the lock is confirmed held, so a hard-stop or a lost race leaves
  nothing resumable behind, and label application is verified before the
  race re-check runs. Phase `issue` releases the label on the success path.
  Same label and comment format as `/enrich`, so a lock set by either
  command is seen by the other (#237)
- **enrich:** concurrency lock — `/enrich` claims an `enrichment-ongoing` label
  plus a timestamped lock comment before brainstorming (Step 2.5), hard-stops
  when another session holds a lock younger than 24h (Step 1.5), offers a
  takeover past that threshold, re-checks after acquiring so the session that
  acquired first wins the race, and releases the label at Step 6 or on any
  earlier user-initiated abort (#229)
- **pre-preview:** `self-fix` and `self-fix-max-iterations` workflow
  inputs — on a `request_changes` verdict, optionally let the agent
  attempt bounded fix → re-review cycles before falling back to the
  human-review block path (#81)
- **self-fix:** generalized to also run inside auto-review (not just
  pre-preview), and to route the fix call to whichever agent (Claude or
  OpenCode) actually implemented the issue instead of a hardcoded Claude
  fallback (#193)
- **commands:** `/milestone triage` — lists open issues with no milestone,
  excluding `🧊 parked` and `roadmap`, then walks them one at a time to assign
  one, every write confirmed by read-back (#178)
- **commands:** `/parked` gains `unpark`, `repark`, and `review` verbs —
  unparking hands off to `/route`, reparking records a `🧊 parked:` reason
  comment, and `list` now shows the most recent reason (#174)
- **commands:** `/roadmap` — lists issues labeled `roadmap`, promotes one into
  a milestone (schedule first, then unlabel), and records a `roadmap:` reason
  comment; `/issues` now points here instead of a raw `gh` invocation (#175)

### Changed

- **setup:** `setup/link-partials.sh` installs only the factory-default partials listed in `partials/defaults.txt`; the personal ones (`email-style`, `german-correspondence`, `response-formatting`, `task-checklist`) are opt-in via `~/.claude/agent-workflow-partials.conf`, read on every run so `bootstrap.sh` and `/update-commands` keep a machine's selection without flags (#746). Existing machines are migrated automatically: the first run seeds the conf from the partials their managed block already imports, and prints what it kept, so no machine loses a partial it was using. A partial added to the repo later is off until it is listed in `defaults.txt`. An unknown name in the conf, or a conf that can't be read, fails the install naming the problem rather than quietly installing fewer partials — so `bootstrap.sh` now runs the partials step **last**, leaving the commands, hooks and skills refresh unaffected by a stale conf line.
- **azdo:** PR build validation runs on its own agent pool, never the `ai-implement` one (#703, ADR-026). `templates/azdo/pr-validation.yml` now says `pool: <validation-pool>`. A validation build step runs as the agent's user, which owns the persistent `/azp/agent` volume and so can read the registration's `.credentials_rsaparams` and impersonate the agent for the next `ai-implement` job — the ADR-024 boundary covers an implement run's own agent, not an earlier job on the same registration. **Operator action:** register a second agent with its own volume and unit, and set the implement pool's *Pipeline permissions* to list only the `ai-implement` pipeline with **Grant access permission to all pipelines** off. See `docs/AZDO-PIPELINE-SETUP.md` section 9.7.
- **azdo:** The package-cache path check is shared by the implement run and PR validation (`feed_cache_path_check` in `scripts/lib/private-feed-restore.sh`), so both refuse the same values with the same words (#699).
- **azdo:** `/enrich` on a Markdown work item writes the GitHub-shaped body with the plan inlined (`## Acceptance Criteria`, `## Implementation Plan`, `## Spec`); an HTML item behaves as before. `/new` creates Markdown items. Recorded as ADR-025, which amends ADR-017 (#683).
- **commands:** `/parked repark` and `/roadmap defer` move an issue to the
  standing `backlog` milestone instead of stripping its milestone, and stop with
  a pointer to `/milestone new backlog` when that milestone is missing — never
  creating it. `/milestone triage` now walks `backlog` (minus `parked` /
  `roadmap`) plus every issue with no milestone. Azure DevOps uses the root
  iteration as `backlog`, and `/parked repark` records the sprint it left in an
  `iteration-was:` comment so `/parked unpark` can offer it back. Follows
  freaxnx01/ai-instructions#61 (#644).
- **runners:** opencode installs via its native installer (checksum-pinned)
  instead of `npm install -g`, which resolved to the shared global prefix and
  died with `EACCES` on a persistent runner whose prefix was ever written as
  root (#395 — the same hazard #302 fixed for the claude path). With this, no
  pipeline path uses npm: `nodejs` is no longer a runner requirement.
- **runners:** the review and self-fix jobs install the Claude Code CLI via the
  native installer (checksum-pinned) instead of `npm`, matching how the
  implement job's base action acquires it. Removes the last `npm` dependency
  from the `AGENT=claude` path, which failed with `EACCES` on a persistent
  runner with a root-owned global prefix (#302) and with a bare
  `npm: command not found` on a runner with no Node.js (#384).
- **just:** `lint` now runs `pre-commit run --all-files`, the exact command CI
  runs, so a clean local run predicts a clean CI lint. It is therefore the whole
  polyglot gate rather than "actionlint + shellcheck", and it needs `pre-commit`
  installed — the recipe exits 127 with an install hint rather than a bare
  `command not found`. Previously the recipe scanned only `scripts/` and
  `tests/`, missing 12 tracked shell files under `gate-tests/`, `hooks/`,
  `setup/` and `.github/actions/`, and ran 1 of 11 hooks (#354).

- **models:** **Flip the default implementation agent and model** to
  `opencode` + `z-ai/glm-5.2`. Across the fleet glm-5.2 shipped 15 of 18 runs
  (83%) for $4.25 total, against 59% for `claude-opus-4-7` at $181.70 — the
  cheap OpenRouter models carry ordinary work at a better rate for a fraction
  of the cost. Two guards make the flip safe: `classify-agent.sh` falls back to
  Claude when `OPENROUTER_API_KEY` is unavailable, and `classify-task.sh`
  substitutes a compatible model whenever the resolved agent and the configured
  `default-model` come from different families (either direction).
  **BREAKING CHANGE:** consumers who relied on the implicit Claude default now
  run on OpenCode where an OpenRouter key exists. Pin `agent: claude` to keep
  the old behaviour. agent-workflow's own `agent.yml` dogfoods the new defaults
  and now forwards `OPENROUTER_API_KEY` to the reusable workflow — without that
  forwarding the credential guard silently keeps every run on Claude.

- **models:** **Retire `gpt-oss-120b`** from the selection policy. It won the
  Round-2 benchmark, but shipped only 2 of 10 dispatched runs (20%) across the
  fleet — the worst measured rate of any model with a real sample.
  `classify-task.sh` no longer selects it; the `model:gpt-oss-120b` label is
  still recognised but warns and falls through to the repo's `default-model`.
  **BREAKING CHANGE:** issues relying on that label now run on `default-model`.

- **commands:** `/ai-stats` excludes `*-sandbox` repos from its totals by
  default — a sandbox absorbs failed runs, so its zeroes are noise. Excluded
  repos are still reported under an **Excluded** heading rather than dropped
  silently. `--exclude <glob>` replaces the defaults, `--no-exclude` clears them,
  and a repo named with `--repo` always counts.

- **turns:** an issue with no `## Implementation Plan` section now gets
  `UNPLANNED_MAX_TURNS` (120) instead of the `max-turns` floor (50). A
  never-enriched issue has to pay for its own discovery before it can edit
  anything, so it needs a *bigger* budget than a planned one, not the smallest
  available. A `turns:<N>` label still overrides. `max-turns` is now only the
  floor for a plan section with no countable `### Task N` headings (#260, #262).

- **commands:** `/gh:implement` hard-stops on an issue with no
  `## Implementation Plan` section — acceptance criteria alone no longer clear
  the readiness gate. Run `/enrich` first, or dispatch deliberately with an
  explicit `turns:50` label (#260, #262).

- **naming:** the two review flows are named for their actor pair —
  `auto-review` → `ai-review-ai-merge` and `pre-preview` →
  `ai-review-human-merge` — across workflow inputs, issue labels, job ids and
  the two gate scripts (ADR-009). Behaviour and precedence are unchanged.
- **triage:** `/triage` now drops parked (`🧊 parked`) and `roadmap`
  issues in the query itself, and shows each issue's milestone + due date
  alongside its body length. Milestone is displayed, **not** sorted on — the
  bugs → quick wins → rest ordering is unchanged, because triage asks what's
  broken and what's cheap, not when it ships. Body length rides beside the
  200-char preview so the "short, well-defined" quick-win signal survives
  truncation. WIP stays deliberately unexcluded: filtering it needs `/issues`'
  GraphQL timeline query, which would cost `/triage` its single cheap
  `gh issue list` call. Both the GitHub and Forgejo halves.
- **partials:** `subagent-driven-default.md` now carves out issue-based
  dispatch — when a plan targets a GitHub issue in a repo with
  agent-workflow's pipeline wired up, default to `/enrich`'s issue-body +
  `ai-implement` dispatch instead of local `subagent-driven-development`,
  even when brainstorming/writing-plans wasn't invoked via `/enrich` itself.
- **commands:** Extract the duplicated forge host-detection snippet into
  `scripts/lib/detect-forge.sh`, sourced by the 12 merged commands above (#198,
  #199).
- **commands:** `/issues` now also excludes issues labeled `roadmap` (planned
  for a future milestone, not current work), alongside the existing
  `🧊 parked` exclusion (#173)
- **commands:** `/gh:assign` and `/gh:implement` now pick an implementation
  contract by issue shape — the TDD contract for code changes, a before/after
  verification contract for docs-only issues — from the new shared
  `/gh:implementation-contract` (#177)
- **new:** `/new` falls back to the `backlog` milestone instead of `none` (#645). `backlog` replaces the `none` option, is what a silent or declined answer and zero active milestones resolve to, and is not counted as an active milestone; it is reported, never created, when missing. `/new` no longer offers or creates `general-<month>-<year>`.

### Fixed

- **azdo:** The `AWF_TEST_*` test hooks of the private-feed scripts (`azdo-pr-feed-restore.sh`, `azdo-pr-feed-cleanup.sh`, `implement-azdo.sh`) are honoured only behind a `--test-hooks` argument (#725). Layer 3 showed that Azure DevOps drops an `env:` entry whose value is empty, so the template's `AWF_TEST_*: ''` lines blanked nothing and a pipeline variable could replace the token-holding step's `PATH`; those lines are removed.
- **azdo:** The PR-validation feed restore no longer fails every `dotnet restore` with `Problem starting the plugin` (#723). `NUGET_PLUGIN_PATHS` named an empty file, which NuGet starts as a plugin; it now names a path in the fresh home that is never created, so plugin discovery still finds nothing.
- **azdo:** The PR-validation feed restore no longer refuses every real Azure Pipelines checkout (#719). The checkout task runs `git sparse-checkout disable`, which sets `extensions.worktreeConfig` and writes a `.git/config.worktree` that only switches sparse checkout off; that exact file is now accepted, and any other entry in it, or a linked worktree's `config.worktree`, is still refused.
- **azdo:** The driver sizes the turn budget from a plan inlined in a Markdown work item and prints no "unplanned default" suffix for it (#683). A plan pointer still wins.
- **azdo:** Restore the named solution when the repo root holds none, through the new `AWF_NUGET_RESTORE` pipeline variable (#682)
- **azdo:** Refuse a private-feed run that has nothing to restore by naming `AWF_NUGET_RESTORE` instead of the Feed Reader role, which pointed at the wrong cause. A root holding a project but no solution keeps restoring as before, so no consumer has to set the new variable to stay working (#682)
- **azdo:** an `ai-implement` run now sizes its turn budget from the plan file
  the work item points to, instead of always taking the 120-turn unplanned
  default. ADR-017 keeps the plan out of the HTML description field, so the body
  carried no `## Implementation Plan` section for `classify-turns.sh` to count —
  every ADO run was budgeted as un-enriched, which is far too much for a
  one-task item and too little for a large plan. The driver resolves the
  pointer, reads it with `git show "HEAD:<path>"` and sizes from it, reaching
  the same tiers a GitHub issue with that plan inlined gets. A `turns:N` tag
  still wins; a missing or traversing pointer keeps the unplanned default and
  says which on the `turns :` line (#651).
- *(pipeline)* `ensure-toolchain.sh` retries transient apt failures (3 attempts, 5s/10s backoff, `APT_ATTEMPTS` / `APT_RETRY_DELAY`) before the release-binary fallback (#597). A mirror failing DNS for one attempt no longer fails the run.
- **autopilot:** the test-gate eligibility condition now verifies the gate
  gates. "Has completed a run on the default branch" was satisfied by a
  `workflow_dispatch`-only workflow documented as "not part of the agent
  pipeline", in a repo with no branch protection — the lane would have
  auto-merged behind a gate that gated nothing. The gate must now also have run
  for a pull request, and the default branch must require at least one status
  check; an API failure refuses with its own reason rather than reading as
  absence (#381, satisfying #263).
- **ci:** `agent-implement.test.yml` runs again. The Layer-2 guard had ended in
  `startup_failure` on every invocation since 2026-09-24 — starting no jobs and
  asserting nothing while still appearing in the checks list — because #421 added
  `actions: write` to the callee's implement job without widening the caller, and
  a caller granting less than the callee is rejected at load. The caller now
  grants the union of the callee's job permissions, and a Layer-1 test asserts
  the two sets agree so the same regression cannot recur silently a third time
  (#435, previously #34).
- **ci:** the OpenCode toolchain steps honour `dry-run`. #395 moved
  `ensure_opencode` from `npm install -g` to a `curl`-based native installer;
  the Layer-2 scenarios put `tests/mocks/` on `PATH`, so `curl` hit the mock,
  nothing downloaded, and the checksum guard correctly refused — failing every
  self-fix scenario. The old npm path was never mocked, so it never hit this,
  and the Layer-2 guard was `startup_failing` at the time so nothing caught it
  (#435).
- **pipeline:** pushes now act as the GitHub App, not `github-actions[bot]`.
  Configuring the App made pipeline *PRs* App-authored, but `actions/checkout`
  persisted `github.token`, so every push still stalled its runs at
  `action_required` — which mattered increasingly once agents began pushing
  after every task. The implement job's checkout takes the App token (and its
  mint step moved above the checkout to make that possible), and both review
  jobs now mint a token and hand it to self-fix. Consumers without the App are
  unaffected: every reference falls back to `github.token` (#430).
- **pipeline:** the attempt cap no longer counts a run that never started. A
  report stating 0 turns and `$0.00` never reached the agent, so it is not an
  attempt at the work — on #302 one such run consumed half the issue's dispatch
  budget and also spent `classify-agent.sh`'s escalate-on-retry on a run that
  never happened. Non-starts now have their own higher ceiling
  (`MAX_NON_STARTS`, default 5) so a missing credential still parks eventually,
  with a park message naming the credential rather than advising
  re-enrichment (#393).
- **pipeline:** the implementation contract now actually reaches the agent. The
  prompt was built from `gh issue view --json title,body`, so issue *comments*
  were never fetched — and the contract `/gh:implement` posts is a comment. It
  reached no agent, in any run, ever, which is why the push-per-task and
  TDD-evidence rules went unobserved while inlined plans were followed closely
  (two channels; one of them worked). Prompt assembly moves to
  `scripts/build-agent-prompt.sh`, which includes comments minus
  pipeline-generated chatter (run reports, enrichment locks, review-held
  notices) and is fixture-tested (#393).
- **ci:** the pre-commit shellcheck hook now passes `-x -e SC1091`, so CI follows
  sourced files and a `# shellcheck source=` directive is verified rather than
  inert. Without it a script sourcing a `lib/` helper was clean under `just lint`
  and failed CI — as #350 did on three `source` lines (#353, #354).
- **tests:** the Layer-1 suite is now hermetic against the ambient environment —
  `run-all.sh` and `run-script-tests.sh` clear `GITHUB_REPOSITORY`,
  `GITHUB_OUTPUT`, `GITHUB_ACTIONS` and `GITHUB_TOKEN`. On a runner
  `GITHUB_REPOSITORY` is always set and the scripts under test fall back to it,
  so six `missing REPO → exit 2` assertions passed locally and failed the first
  time the suite ran in CI. Found by wiring the suite up, which is the point of
  it (#354).
- **lint:** `.markdownlint-cli2.yaml` now ignores `.superpowers/**`. Its `globs:`
  key overrides the file list pre-commit passes, so markdownlint read the disk
  rather than the git index: the gitignored, untracked `.superpowers/` directory
  is absent from CI's fresh checkout but present on any machine that has run
  superpowers SDD, making `pre-commit run --all-files` fail locally while CI
  stayed green. The same trap the `.worktrees/**` entry already guarded (#354).

- **pipeline:** `find-pipeline-pr.sh` now verifies a candidate PR actually
  closes the issue instead of trusting the search result. GitHub tokenises
  `closes #N in:body` and drops the `#`, so the query matched every open PR
  whose body contained the bare number anywhere — a line number, a cell index.
  A false hit told `verify-or-recover-pr.sh` a PR already existed, so salvage
  stood down and a run that pushed nothing ended as `success` with its work
  discarded (59 turns, $2.76, observed on `game-wipfelkratzer#11`). Candidates
  are now checked against `closingIssuesReferences` scoped to the repo, or a
  closing keyword for the issue in the body; both fields come from the existing
  `gh pr list` call, so this costs no extra API requests. (#343)

- **pipeline:** pass the tool allowlist through `claude_args`, not the removed
  `allowed_tools` input. The action's main branch dropped that input in favour of
  `settings`/`claude_args`, and Actions silently ignores unknown `with:` keys — so
  from v2.0.1 the agent ran on default permissions. It could edit files but not
  `git checkout -b`, and sat asking for an approval no CI run can give. Six
  dispatches failed as "run completed but no PR was opened" before the raw-output
  artifact exposed the denials (#339).

- **pipeline:** upload the raw Claude execution log as an artifact, as the
  OpenCode path already did. The run report carries only the final `result`
  object, so a run that ends `success` having changed nothing tells you *that*
  there were permission denials but never *which* tools were denied — the
  per-turn detail lives in a file written to `RUNNER_TEMP` that died with the
  runner. Retained 7 days, same as the OpenCode artifact.

- **pipeline:** bump `anthropics/claude-code-base-action` to a maintained
  main-branch SHA. Its newest *release*, v0.0.63 from 2025-08-22, installs Claude
  Code 1.0.88, and the API now refuses current models on it — a `model:fable`
  dispatch died at turn 1 for $0.00 with
  `claude_code_version_too_old` ("version 2.1.251 or newer is required"). The
  action's main branch is still maintained and installs 2.1.270. Pinned by SHA as
  before; re-pin to a tag if upstream cuts one newer than v0.0.63.

- **pipeline:** configure a git identity on the runner before the agent starts.
  Without it the agent's first `git commit` died with `Author identity unknown` /
  `fatal: empty ident name`, it spent its whole turn budget working around that,
  and the run ended `error_max_turns` with no PR — surfaced only as the generic
  "run completed but no PR was opened". That reads as a weak model or a bad plan,
  so the natural response is to re-dispatch on a stronger model, which reproduces
  it exactly. Observed across five consecutive runs in one consumer repo, about
  $3.50, before anyone read the log. Commits now attribute to
  `github-actions[bot]`, the identity GitHub's own first-party actions use.

- **ai-stats:** `shipped` was read from `closedByPullRequestsReferences` alone, and
  GitHub forms **no closing reference** for a PR authored by `app/github-actions` —
  which is every PR this pipeline opens. So on exactly the repos `/ai-stats` exists to
  measure, most shipped issues read as never shipped (#319).

  It gated more than one row: `shipped` decides the grade
  (`if $shipped | not then "F"`), so an issue that shipped on the first cheap attempt
  graded **F**, and the enrichment table read *enriched 13% vs unenriched 67%* — the
  opposite of the truth, because enriched issues are the recent pipeline-driven ones.

  Now unions `ClosedEvent.closer` with the reference list. Measured on the repo this was
  found on: ship rate 36% → **79%**, grades A3/B2/F9 → **A5/B6/F3**, first-attempt
  shipped 38% → **100%**, spend per shipped issue $8.50 → $4.74 — with no run changing.

  The `ClosedEvent` selection is aliased and queried with `last:` rather than folded into
  the `LABELED_EVENT` window, in both `ai-stats.sh` and `ai-funnel.sh`: a close is late
  in an issue's timeline, so sharing one `first:100` page with label events would let a
  heavily relabelled issue push the closer off the page and reintroduce the undercount.

- **hooks:** `handoff-resume.sh` read only the pre-slug `.claude/handoff.md`, so
  the `SessionStart(clear)` context injection had been blind to every
  branch-keyed `.claude/handoff-<branch>.md` written since handoffs moved to
  branch slugs — `/clear` silently injected nothing. It now resolves the cleared
  project's branch slug (detached HEAD included), injects that branch's handoff,
  keeps the legacy name as a fallback, names the file it read, and points at
  `.claude/handoffs.md` when one is present. A sibling worktree's handoff is
  still never injected — that is the whole reason handoffs are branch-keyed.
  First test coverage for the hook: `tests/run-handoff-resume-tests.sh`
  (16 assertions).

- **enrich:** the `enrichment-ongoing` release no longer swallows its own
  failure with `2>/dev/null || true` — that pattern is for labels a repo may
  not define, and hiding a failed release leaves the lock held for the full
  staleness window with no signal. Every Forgejo read-modify-PUT of the label
  set now also guards its read: an empty or failed read used to PUT an empty
  set, wiping every label on the issue including `ai-implement` (#237)
- **enrich:** staleness threshold raised from 4h to 24h, matching
  `/enrich-phased`. The lock comment doesn't record which command acquired
  it, so both must use the same window — at 4h, `/enrich` read an
  `/enrich-phased` run's ordinary overnight pause as abandoned and offered it
  up for takeover, the exact double-enrichment bug the lock exists to
  prevent, just via the other command (#237)
- **setup:** `setup/link-commands.sh` now prunes command files it previously
  installed that no longer exist in the repo's `commands/` tree, instead of
  only ever adding/updating. Previously a re-install after a command was
  removed or merged elsewhere (e.g. the gh:/fj: -> forge-agnostic
  consolidation, #198/#199) left the superseded file installed and working
  indefinitely, alongside its replacement. Scoped to a manifest of this
  installer's own prior writes — `~/.claude/commands/` is Claude Code's
  general user-commands directory, not exclusively agent-workflow's, so a
  file this installer never placed (hand-authored, or from another tool) is
  never touched.
- **auto-review self-fix:** the post-self-fix approve path now waits (bounded, up to 3 minutes) for required checks to complete before the merge-envelope re-check, instead of routinely dead-ending at `ai:review-blocked` because checks on the freshly-pushed fix commit hadn't finished yet (#238).
- **pipeline:** `classify-turns.sh` now counts `## Task N` headings as well as
  `### Task N` when sizing an issue's turn budget. `writing-plans`, the skill
  `/enrich` invokes, emits h2 task headings, but the heuristic only matched
  h3 — so a fully enriched plan of any size silently landed at `task_count=0`
  and took the 50-turn default. #354 died at 51/50 turns on a 6-task h2 plan
  that should have earned 160: $1.24, no PR, and the issue's last allowed
  attempt consumed. An `## Implementation Plan` section that still yields
  zero countable tasks now emits a `::warning::` annotation naming the likely
  cause, instead of failing silently (#359).

## [1.11.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v1.11.0) - 2026-07-27

### Added

- **commands:** Add /milestone across GitHub and Forgejo (#172)
- **agent-implement:** Expose max_turns as a configurable input

### Fixed

- **gh:enrich:** Resolve spec/plan dirs against gitignore, push to main
- **handoff:** Key handoff files by branch so worktrees don't collide
- **claude-implement:** Forward max-turns input to keep shim in lockstep

### Documentation

- **todo:** Note the missing GLM 5.2 model comparison (#169)
- **decisions:** Add ADR-008 — advisor tool not yet wired into ai-implement
- **glossary:** Distinguish milestones, epics, and labels
- **specs:** Add milestone support design for #172
- **handoff:** Save phase for resume — #172 milestone support
- **plans:** Add milestone support implementation plan for #172
- **plans:** Make #172 plan verification CI-executable
- Add spec and implementation plan for roadmap-label filter (#173)
- **plans:** Make #173 verification CI-safe and dry-run validate it
- Add spec and implementation plan for conditional contract (#177)
- Add spec and implementation plan for /milestone triage (#178)
- Add spec and implementation plans for #174 and #175
- **commands:** Exclude `roadmap` issues from `/gh:issues` and `/fj:issues` (#181)
- **handoff:** Save queue-drain phase for resume
- **plans:** Add implementation plan for max-turns input (#166)

### commands

- **gh:** Make pre-dispatch implementation contract conditional (code vs docs-only) (#180)

## [1.10.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v1.10.0) - 2026-07-26

### Added

- **partials:** `response-formatting` partial, plus a tightened `task-checklist` (#159)
- **partials:** `scope-boundary` rule separating discovery from action
- **commands:** `/git-sync` slash command
- **processing-test-feedback:** `Source` traceability on generated entries
- **docs:** glossary with a scope-creep entry, and a partials overview table in the root README

### Fixed

- **OpenCode runs now fail fast on a missing `OPENROUTER_API_KEY`** (#164).
  Previously the run reached `opencode run`, which silently skipped registering the
  `openrouter` provider and died with a misleading `ProviderModelNotFoundError`
  that looked like a model-id bug. `scripts/check-opencode-auth.sh` now preflights
  the secret and emits an actionable `AuthError`, classified `api_auth` (no retry).
  The `openrouter/` model prefix is unchanged — it was never the cause.
- **ensure-toolchain:** surface the pinned version in the
  `opencode-present-different-version` message
- **test:** stale `[Fact(Skip =` marker whitespace mismatch in the Layer-1 suite

### Changed

- **commands:** stale `claude.yml` references updated to `agent.yml` (#163)
- **commands:** implementation plans are now inlined into the issue body
- **commands:** handoff artifacts are committed and pushed by default
- **chore:** AI instruction files refreshed from `ai-instructions` (base + ci overlay)

## [1.9.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v1.9.0) - 2026-07-22

### Added

- **commands:** global `ui/` console namespace for the 4-phase UI workflow (#140)
- **docs:** working note for the 2026-07-21 skills-delivery session under `docs/ai-notes/` (#139)
- **docs:** #133 provisioning-consolidation completion record in `docs/TODO.md` (#141)

### Changed

- **build:** markdownlint now ignores transient agent working docs — `docs/ai-notes/**` and `docs/superpowers/**` (#139)

## [1.8.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v1.8.0) - 2026-07-21

### Added — this repo is now the machine bootstrap

**`partials/` and `setup/bootstrap.sh` move here from `freaxnx01/config`**
(ADR-007, #133). agent-workflow now owns every Claude surface — partials, commands,
hooks, skills — *and* the provisioning that installs them. No cross-repo clone remains.

New machine, one line:

```bash
curl -fsSL https://raw.githubusercontent.com/freaxnx01/agent-workflow/main/setup/bootstrap.sh | bash
```

The old `config` URL still works — it forwards, and prints the new one.

**Existing machines:** re-run the bootstrap above (or `/update-commands`). The
installer sweeps the old `config`-era marker block automatically, so the partials
do not load twice. No manual edit of `~/.claude/CLAUDE.md` is needed.

- **setup:** `partials/` surface + `link-partials.sh` with legacy-block migration (#133)
- **setup:** `bootstrap.sh` moves here; verbatim flag passthrough to all link steps (#133)
- **tests:** first coverage for `setup/` — 24 assertions (#133)

### Changed

- **commands:** `/update-commands` runs this repo's bootstrap, not config's installer (#133)
- **docs:** README documents the `partials/` surface and the new bootstrap URL (#133)

### Also included since 1.7.0

Merged into this release ahead of the #133 consolidation:

- **commands:** consolidate the full user-level command surface into this repo (#128)
- **skills:** `processing-test-feedback` skill + `setup/link-skills.sh` installer (#132)
- **skills:** `/process-feedback` merged into the `processing-test-feedback` skill (#137)
- **setup:** `link-skills.sh` prunes skills that disappear upstream (#135)
- **setup:** match the `handoff-resume` hook by basename, not exact command string (#129)

## [1.7.0](https://github.com/freaxnx01/agent-workflow/releases/tag/v1.7.0) - 2026-07-21

### Changed — repository renamed

**`freaxnx01/agent-pipeline` is now `freaxnx01/agent-workflow`** (ADR-006). The repo
outgrew its name: it carries the operator console (issue-workflow slash commands)
alongside the CI, and neither `/wt:status` nor `/wrap-up` is a pipeline.

**Migration.** Update the owner/repo segment of your `uses:` references; keep your
pin exactly as it is:

```yaml
# before
uses: freaxnx01/agent-pipeline/.github/workflows/agent-implement.yml@v1
# after
uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v1
```

The same applies to the `dotnet-quality` composite action and to any explicit
`pipeline-repo:` input, whose default is now `freaxnx01/agent-workflow`.

GitHub's rename redirect keeps existing references working, so **nothing breaks
immediately** — but it is a transitional safety net, not an end state: it stops
working the moment any repo claims the old name. Update at your convenience.

### Added

- **dotnet-quality:** Composite action + self-validating gate-tests (#88)
- **lint:** Actionlint gate + selftest fixture in agent-pipeline (#90)
- **dotnet-quality:** Add run-method-size input to skip Linux-broken metrics step (#93)
- **classify-task:** Add 5 OpenRouter coding-model labels (#95)
- **classify-task:** Add 5 tool-use-capable coding-model labels (#98)
- **models:** Make Claude Sonnet 5 the default model
- **commands:** Adopt issue-workflow operator console from config
- **setup:** Add user-level console linker (link-commands.sh)
- **commands:** Adopt /process-feedback into the console (#118)

### Changed

- **workflows:** Rename `claude-*` workflows to `agent-*` (#106)

### Fixed

- **labels:** Ensure the ai-implement trigger label exists (#82)
- **classify-task:** Use exact OpenRouter catalog slugs for model labels (#96)
- **claude-implement:** Pass resolved agent to triage step (#97)
- **opencode:** Stop leaking .claude-pipeline gitlink into consumer PRs (#99) (#101)
- **pipeline:** PR-aware run status with recovery (#100) (#104)
- **setup:** Make --copy idempotent over a prior symlink install
- **lint:** Clear markdownlint debt blocking every PR (#119)
- **setup:** Default console install to --copy, not symlink (#117)
- **rename:** Revert three references missed in #123 (#124)

### Documentation

- **ai:** Regenerate AI instructions from ai-instructions@5e6ab78 (#86)
- **model-comparison:** Promote OpenCode×OpenRouter report to canonical living doc (#102)
- **#100:** Spec + implementation plan for PR-aware run status (#103)
- **specs:** Design for agent-skills workflow plugin
- **specs:** Add self-improvement loop to agent-skills design
- **plans:** Phase 0+1 implementation plan for agent-skills
- **model-comparison:** Add Round 3 — .NET authors endpoint (qwen3.6-27b debut) (#113)
- Reframe agent-pipeline as CI + operator console (ADR-005)
- **design:** List top-level commands/ (user console) in repo-structure tree
- **todo:** Add README documentation tasks
- **todo:** Add slash-cmd bootstrap and spec-commit TODOs
- **todo:** Add new-skill idea for workflow-to-repo scaffolding
- **spec:** Consolidate the personal command surface into one repo (#120)
- **plan:** Rename agent-pipeline to agent-workflow (#122)

## [1.6.0](https://github.com/freaxnx01/agent-pipeline/releases/tag/v1.6.0) - 2026-06-05

### Added

- Pre-preview mode — agent self-review → human merge (#77) (#80)

## [1.5.0](https://github.com/freaxnx01/agent-pipeline/releases/tag/v1.5.0) - 2026-06-05

### Added

- **onboard:** One-command consumer onboarding (script + just recipe) (#79)

### Documentation

- Rename stale claude-pipeline references to agent-pipeline (#78)

## [1.4.1](https://github.com/freaxnx01/agent-pipeline/releases/tag/v1.4.1) - 2026-06-03

### Fixed

- **envelope:** Gate 5 robust to unreadable branch protection (#75) (#76)

## [1.4.0](https://github.com/freaxnx01/agent-pipeline/releases/tag/v1.4.0) - 2026-06-02

### Added

- **auto-merge:** Optional GitHub App token for PR creation (#55) (#70)

### Fixed

- **workflow:** Update runtime refs to renamed agent-pipeline repo (#68)
- **review-pr:** Salvage JSON verdict from fenced/prose agent output (#73)

### Documentation

- **changelog:** Draft v1.0.0 release notes (#57)
- **runbook:** Reflect #68 merge + correct tag state (#69)
- **runbook:** Record GitHub App auto-merge setup + automation/Passbolt notes (#71)

## [1.3.1](https://github.com/freaxnx01/agent-pipeline/releases/tag/v1.3.1) - 2026-06-02

### Fixed

- **auto-review:** Normalize bot author logins; document App/PAT need (#67)

## [1.3.0](https://github.com/freaxnx01/agent-pipeline/releases/tag/v1.3.0) - 2026-06-02

### Added

- **metrics:** Cumulative token totals + resolved model/agent in report (#66)

## [1.2.0](https://github.com/freaxnx01/agent-pipeline/releases/tag/v1.2.0) - 2026-06-01

### Added

- **opencode:** Upload raw opencode output as a diagnostics artifact (#64)

### Fixed

- **opencode:** Map real --format json event stream to canonical result (#65)

## [1.1.0](https://github.com/freaxnx01/agent-pipeline/releases/tag/v1.1.0) - 2026-06-01

### Added

- **opencode:** Target the real opencode 1.x CLI (experimental) (#61)

### Fixed

- **report:** Degrade gracefully on non-JSON execution file (#60)
- **opencode:** Install opencode after agent classification (#63)

### Documentation

- Consumer onboarding runbook + checklist; ci: harden actionlint download (#51)
- **consumer:** Document two repo-settings traps for first runs (#52)
- **consumer:** Clarify agent selection — assignee vs label (#56)

## [1.0.0] - 2026-06-01

First stable release of the Issue→PR automation pipeline. Consumers pin
`freaxnx01/agent-pipeline/.github/workflows/claude-implement.yml@v1`.

### Added

- **Reusable `claude-implement.yml` workflow** — labeled-issue (`ai-implement`)
  → draft PR. Fetches issue context, runs the agent, opens a draft PR whose body
  carries `Closes #<n>`.
- **Model triage** — `classify-task.sh` selects Opus/Sonnet/Haiku per issue
  (overridable via `model:*` label).
- **Run reporting** — `post-run-report.sh` posts outcome, duration, turns, cost,
  tokens, cache-hit rate, and context-utilization metrics, and stamps lifecycle
  labels (`ai:running`/`ai:done`/`ai:failed`, `ctx:*`).
- **Retry / rate-limit handling** — `classify-failure.sh` buckets failures and
  `retry-dispatch.sh` re-dispatches transient/rate-limit runs with caps.
- **Auto-review + auto-merge** (opt-in, ADR-002) — agent review of the draft PR
  and squash-merge only when the full safety envelope passes: pipeline-author
  allowlist (gate 1), required checks green incl. pending refusal (gate 5),
  `.github/`/secret-glob/blocklist path fences (gate 6), squash+auto-merge repo
  settings and CODEOWNERS pre-check (gate 7). Hardcoded self-modification guard
  for the pipeline repo itself.
- **Issue chaining** (opt-in, ADR-003) — `chain-dispatch.yml` walks `Blocks:` /
  `Blocked by:` markers on auto-merge and dispatches newly-unblocked successors,
  with depth cap, cooldown, visited-set cycle defense, and an `ai:chain-paused`
  kill switch.
- **Second agent backend** (ADR-001) — OpenCode via OpenRouter behind an
  identical result-shape contract: `OPENROUTER_API_KEY` secret, conditional CLI
  install, `agent`/`agent:*` selection, and `adapt-opencode-result.sh`.
- **Label self-healing** — `ensure-issue-labels.sh` creates lifecycle labels
  before use.
- **Toolchain bootstrap** — `ensure-toolchain.sh` installs ripgrep et al. on
  hosted runners, idempotently.
- **Layered tests** — `actionlint` + `shellcheck` lint, fixture-driven
  `run-script-tests.sh`, and `act`-runnable `*.test.yml` workflows covering
  review-verdict, safety-envelope, chain-dispatch, and OpenCode paths.
- **Docs** — `DESIGN.md`, `DECISIONS.md` (ADR-001/002/003), `CONSUMER-SETUP.md`
  with onboarding checklist, and `RUNNER-REQUIREMENTS.md`.

### Fixed

- Default `pipeline-ref` to `main` — `workflow_sha` is caller-scoped and can't
  auto-resolve the pinned ref.
- Expose `GH_TOKEN` to the agent subprocess (workflow- and step-level) so it can
  open PRs.
- Handle the Claude action's JSON-array `execution_file` format.
- Lint workflow: retry the actionlint release download to absorb transient
  HTTP errors.

[1.0.0]: https://github.com/freaxnx01/agent-pipeline/releases/tag/v1.0.0
