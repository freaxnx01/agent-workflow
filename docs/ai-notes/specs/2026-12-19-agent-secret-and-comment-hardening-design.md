# Keep the Claude OAuth token out of agent subprocesses (#835)

Status: **re-enriched 2026-12-22, ready to plan.** The first headless enrich
(2026-12-19) stopped on two open decisions, B1 and C1. Both are now decided, and
the scope is cut:

- **Comment author filter: done.** B1 was resolved as option (c) and shipped by
  #468 (PR #995). `build-agent-prompt.sh` now keeps only OWNER/MEMBER/COLLABORATOR
  comments. That half of #835 is closed and is no longer part of this spec.
- **opencode / `OPENROUTER_API_KEY` isolation: split off** into #1007. This spec
  only states the constraint that keeps the residual acceptable (Design item 5).

**Corrected by #1024:** there is no env-only fallback. Without a usable
bubblewrap and socat the CLI aborts or refuses every Bash call, so a probe step
decides the value: '1' where the sandbox works, otherwise '0' with a warning
that the token is exposed. Where this spec says the steps set a literal '1',
read "the probed value".

What is left is **part A: keep the Claude OAuth token (`CLAUDE_CODE_OAUTH_TOKEN`
and its `_TEAM` / `_PERSONAL` variants) and `ANTHROPIC_API_KEY` out of the
subprocesses of every Claude step on the GitHub path.**

## Problem

Every Claude step lets the agent run shell commands, or runs a CLI that could, and
no step sets `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`. Every command the agent runs can
therefore read the credential that step was given:

| Job | Step | Credential | Agent runs Bash |
|---|---|---|---|
| `implement` | `Run Claude Code` | OAuth token via the base action's `claude_code_oauth_token` input | yes (`--allowedTools …,Bash`) |
| `implement` | `Run Claude Agent SDK` | `ANTHROPIC_API_KEY` in `env:` | yes (`ALLOWED_TOOLS …,Bash`) |
| `ai_review_ai_merge` | `Run agent review` | OAuth token in `env:` | no (`claude --print`, no tool grant) |
| `ai_review_ai_merge` | `Self-fix loop (AI-merge optional self-fix pass)` | OAuth token (+ `OPENROUTER_API_KEY`) | yes |
| `ai_review_human_merge` | `Run agent review` | OAuth token | no |
| `ai_review_human_merge` | `Self-fix loop (human-merge optional self-fix pass)` | OAuth token (+ `OPENROUTER_API_KEY`) | yes |
| `agent-review.yml` → `review` | `Run agent review` | OAuth token | no |

`claude-code-base-action` (pinned at `b95ab06…`, installs CLI 2.1.270) hands the
input to the CLI as `CLAUDE_CODE_OAUTH_TOKEN` in the env of its own run step. The
calling step's `env:` reaches that run step too — this is how `GH_TOKEN` already
gets there. The base action never sets the scrub. The full
`anthropics/claude-code-action` sets it only when `allowed_non_write_users` is
used, and this pipeline does not use that action.

## What `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB` does (verified 2026-12-22)

From the Claude Code CHANGELOG and the strings of the installed CLI (2.1.355):

- **2.1.83** added it. It strips Anthropic and cloud-provider credentials from the
  env of the Bash tool, hooks and MCP stdio servers. It "does not scrub arbitrary
  secrets such as `GITHUB_TOKEN` or `NPM_TOKEN`", so `GH_TOKEN` stays reachable
  and `gh` / `git push` keep working.
- **2.1.98** added PID-namespace isolation of subprocesses on Linux when the scrub
  is set. That needs bubblewrap; without it CLI 2.1.270 aborts at startup (#1024).
  Without PID isolation, a subprocess running as the same user can still
  read the parent's `/proc/<pid>/environ`, so the env scrub alone does not put the
  token out of reach.
- With the scrub on, the CLI forces permission mode `default`. Tools must then be
  allowed via `--allowedTools` / `permissions.allow`, which every GitHub-path
  Claude step already does. `bypassPermissions` is used only by
  `agent-cmd-claude-implement.sh` on Azure DevOps, which is why the scrub goes into
  the workflow steps and not into the shared wrappers.
- Known Linux bugs fixed **after** the pinned 2.1.270:
  - 2.1.323: read-only git commands needed approval or were refused under `claude -p`
  - 2.1.345: Bash did not load `~/.profile`
  - 2.1.348: `gh` was signed out during token renewal

  The SDK path bundles CLI 2.1.336 (`@anthropic-ai/claude-agent-sdk` 0.3.336). It
  has the first fix, but not the other two.

Upstream `claude-code-action` (`action.yml`, step "Install subprocess isolation
dependencies") makes PID isolation work on hosted runners with a best-effort step.
It installs `bubblewrap socat` with `apt-get`, then sets
`sysctl -w kernel.apparmor_restrict_unprivileged_userns=0`, because Ubuntu 24.04
restricts unprivileged user namespaces through AppArmor. The step runs with
`continue-on-error` and is skipped when `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=0`.

## Design

1. **Scrub on every Claude step.** Set `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'` in
   the `env:` of the seven steps in the table. The review steps get it too,
   although they grant no tools: it costs nothing, and the structural test keeps
   one rule with no exceptions.
2. **Isolation setup step.** A new script, `scripts/setup-subprocess-isolation.sh`,
   mirrors upstream's step. It runs as `Set up subprocess isolation` in each of the
   four jobs, before the first Claude step:
   - `implement`: after `Detect API key`, gated on `agent == 'claude'` and the same
     pause/attempt-cap gates as the run steps.
   - the three review jobs: directly after `Install Claude Code CLI`, with that
     step's `if:`.

   Behaviour:
   - `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB=0`: prints an opt-out notice and exits 0.
   - Not Linux: exits 0.
   - **GitHub-hosted** (`RUNNER_ENVIRONMENT=github-hosted`) with `sudo` and
     `apt-get`: installs `bubblewrap socat` (3 tries). Then it sets the AppArmor
     sysctl, when `/proc/sys/kernel/apparmor_restrict_unprivileged_userns` exists.
   - **Self-hosted**: installs nothing and changes no kernel setting. A runner host
     is shared and long-lived, and a pipeline step must not flip a host-wide
     security sysctl. When `bwrap` is missing, it emits a `::warning::` that
     subprocesses run without PID isolation, pointing at
     `docs/RUNNER-REQUIREMENTS.md`.
   - Never fails the job: every path exits 0. After a failed install the probe
     turns the scrub off (#1024).
3. **Structural guard.** `tests/run-subprocess-env-scrub-tests.sh` loads
   `agent-implement.yml` and `agent-review.yml` with PyYAML. It finds every step
   whose `env:` or `with:` references `CLAUDE_CODE_OAUTH_TOKEN` (any variant) or
   `secrets.ANTHROPIC_API_KEY`. `Detect API key` is excluded: it only tests whether
   the key is present and runs no agent. The test fails when:
   - one of those steps lacks `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'`
   - its job has no `Set up subprocess isolation` step before it
   - fewer than the seven known steps are found, because a guard that matches
     nothing must not pass

   Each rule is also driven against a mutated copy, as in
   `tests/run-api-key-billing-tests.sh`.
4. **No CLI bump in this change.** 2.1.270 already has the scrub. Every step that
   runs Bash grants it explicitly, and the review wrapper runs no tools, because
   `review-pr.sh` embeds the diff in the prompt. So the 2.1.323 git bug should not
   bite. The sandbox run decides: if it shows git refused, stop and open a
   follow-up that bumps the base-action SHA, `install-claude-cli.sh` and its tests
   together.
5. **OpenRouter residual, documented.** The self-fix steps still give opencode
   `OPENROUTER_API_KEY`, and the scrub does not strip it. That is #1007. The
   operator decided on 2026-12-22 that the residual is acceptable only because that
   key is a personal key, used only on the owner's personal-account repos.
   **Repos of any other account must never be given `OPENROUTER_API_KEY`, and must
   run `agent: claude`.** `docs/CONSUMER-SETUP.md` states this under the
   OpenRouter "Security notes".

## Delivery: local only

Items 1 and 2 edit `.github/workflows/agent-implement.yml` and
`.github/workflows/agent-review.yml`. The pipeline's App token cannot push
workflow files (#469, #646). This issue is therefore **implemented locally**, not
dispatched with `ai-implement`. The release and the move of `v2` follow the usual
flow: a release PR plus a tag push.

## Acceptance criteria

- [ ] Every Claude step sets `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: '1'`:
  - `Run Claude Code`
  - `Run Claude Agent SDK`
  - both `Run agent review` steps and both self-fix steps in `agent-implement.yml`
  - `Run agent review` in `agent-review.yml`

  `tests/run-subprocess-env-scrub-tests.sh` fails if one does not, and its
  mutations prove that.
- [ ] Each of the four jobs runs `Set up subprocess isolation` before its first
      Claude step. `scripts/setup-subprocess-isolation.sh` has Layer-1 tests for
      these paths:
  - the opt-out
  - non-Linux
  - hosted
  - hosted with a failed install
  - self-hosted: no install, no sysctl, and a warning when `bwrap` is missing
- [ ] A sandbox-repo run on a GitHub-hosted runner shows, from inside the agent's
      Bash tool:
  - `CLAUDE_CODE_OAUTH_TOKEN` and `ANTHROPIC_API_KEY` are ABSENT from `env`
  - the same names are ABSENT from `/proc/$PPID/environ`
  - `GH_TOKEN` is PRESENT
  - the run still pushes its branch and opens its PR

  Only PRESENT/ABSENT is printed, never values.
- [ ] `docs/CONSUMER-SETUP.md` states the `OPENROUTER_API_KEY` constraint and
      links #1007.
- [ ] Release (CHANGELOG via git-cliff) and move `v2`.

## Consequences

- On GitHub-hosted runners, each Claude job spends a few seconds on `apt-get`
  before the agent starts.
- On self-hosted runners without a usable `bwrap` and `socat`, the scrub is off and
  the token is exposed to agent subprocesses. A warning says so on every run until
  the runner image gains both. That gap belongs to the
  runner toolchain contract, not to this change.
- The scrub forces permission mode `default`. A future step that relies on
  `bypassPermissions` together with the scrub would prompt and stall headless.
- A consumer cannot opt out with `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB: 0` short of
  forking the workflow: step `env:` overrides job and workflow env, and no input
  exposes it. That is on purpose.
- Azure DevOps (`agent-cmd-claude-implement.sh`, `bypassPermissions`) is out of
  scope. It already runs the agent behind the user boundary (#591).

## History

- 2026-12-19: first headless enrich, escalated on B1 (trusted commenters) and C1
  (opencode key isolation).
- 2026-12-22: B1 → option (c), shipped by #468 (PR #995). C1 → ship the Claude part
  now, with opencode split into #1007. This spec was rewritten to cover part A
  only.
