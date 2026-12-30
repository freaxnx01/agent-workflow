# Consumer Setup

How to wire `agent-workflow` into a consumer repo. Three flows:

1. **Minimum stub** — labeled-issue → draft PR (no auto-merge).
2. **Auto-review + auto-merge** — labeled-issue → draft PR → agent review → squash-merge, inside ADR-002's safety envelope.
3. **AI review, human merge** — labeled-issue → draft PR → agent reviews its own PR → on approve, promote draft→ready unless a plan task is missing from the PR (plan coverage `partial` on the final head — the PR then stays draft with `ai:review-blocked`); a human merges. No envelope, no auto-merge. Opt in with `ai-review-human-merge: true` + the `ai-review-human-merge` label. On `request_changes` from either this flow or the AI-merge flow above, optionally opt into a bounded self-fix pass with `self-fix: true` (+ `self-fix-max-iterations`, default 2) — the *original implementer's* agent (Claude or OpenCode, whichever wrote the PR) attempts to fix its own findings and re-review before falling back to `ai:review-blocked`. The pass ends itself after 28 minutes: a fix that would leave no time for its re-review is stopped and not pushed, a second iteration starts only with at least 16 minutes left, and a comment on the PR says why it stopped. See ADR-004.

> **Agent selection — two independent mechanisms, don't conflate them:**
>
> - **GitHub-native agents** (Copilot, `anthropic-code-agent`, `openai-code-agent`
>   — GitHub's Agent HQ): steered by **assignee**. You choose the agent by
>   assigning the issue to that bot actor (e.g. the `replaceActorsForAssignable`
>   GraphQL mutation). There is **no label** for this, and these agents run
>   entirely on GitHub's side — they never invoke this pipeline.
> - **This pipeline** (`agent-implement.yml`): steered by **label**
>   (`agent:claude` / `agent:opencode`) or the `agent:` workflow input — the
>   ADR-001 mechanism. It is unrelated to GitHub issue assignment; the pipeline
>   is triggered by the `ai-implement` label, not by assigning a bot.

## Onboarding checklist (operator quick-start)

A repo-agnostic walkthrough for bringing a new consumer online. The numbered
sections below (§1–§4) are the reference detail; this is the order to do them in.
Replace `<owner>/<repo>` with the target consumer repo throughout. For a worked
example see `ai-notes/quicktask-vikunja-pipeline-runbook.md`.

### 0. Pre-flight

- [ ] Decide **public vs private**. Public → GitHub-hosted runners only
      (`'["ubuntu-latest"]'`). **Never attach a self-hosted runner to a public
      repo** — fork-PR attack surface (DESIGN.md, non-negotiable).
- [ ] `runner-labels` anything other than a GitHub-hosted image? Decide where
      the **gate jobs** run. They never run an agent and must not land on the
      machine that just did, so either point `gate-runner-labels` at a hosted or
      ephemeral pool, or set `allow-shared-gate-runner: true` to accept the
      risk. With neither, the run is **refused before the agent starts**
      (#592 F7 — see §1).
- [ ] Confirm the pipeline ref to pin. `@vX` is a **moving** tag that follows
      the newest non-prerelease `vX.*.*` release, updated automatically by
      `release.yml` when a release is published — a consumer pinned to `@vX`
      picks up the new pipeline on its **next dispatch**, with no review step
      and no human action required. It may point at a commit that is **not on
      `main`** — a backport release is still a release; "what is released" is
      answered by the tags, never by `main`. Consumers who want pipeline
      changes to arrive as reviewable PRs instead should pin an exact
      `@vX.Y.Z` and use Dependabot.

### 1. Add the auth secret

The pipeline authenticates Claude via a Max-subscription OAuth token.

- [ ] Generate once on any logged-in Claude Code machine: `claude setup-token`
      (valid ~1 year).
- [ ] Store it as a **repository secret** named exactly `CLAUDE_CODE_OAUTH_TOKEN`.

Set it without the value touching a transcript or shell history. From a secrets
manager (Passbolt example — adjust CLI/field to yours):

```bash
passbolt get resource --id <RESOURCE_ID> --json \
  | jq -r '.password' \
  | gh secret set CLAUDE_CODE_OAUTH_TOKEN -R <owner>/<repo>
```

Or interactively (paste, then Ctrl-D), then verify:

```bash
gh secret set  CLAUDE_CODE_OAUTH_TOKEN -R <owner>/<repo>
gh secret list -R <owner>/<repo>   # value never displayed
```

Only if using the OpenCode/OpenRouter backend (§3 below): also set
`OPENROUTER_API_KEY`. Skip for the Claude path.

#### Optional: bill Claude implement runs to API credit (`ANTHROPIC_API_KEY`)

By default every Claude run — implement, review, self-fix — counts against the
Max subscription's usage limit. The Max plan also comes with monthly API
credit, which covers the Claude API and the **Claude Agent SDK** but not Claude
Code. A repo can move its **implement** runs onto that credit by setting an API
key from the Console organization linked to the subscription:

```bash
gh secret set ANTHROPIC_API_KEY -R <owner>/<repo>   # paste, then Ctrl-D
```

- With the secret set, the implement step runs through the Claude Agent SDK
  ("Run Claude Agent SDK") instead of `claude-code-base-action`, with the same
  prompt, model, turn budget and tools. Remove the secret to go back to the
  subscription.
- Anthropic spends included credit before purchased credit, so the monthly
  Max credit is used first. Once it is used up, purchased credit is spent.
  Without a payment method or purchased credit the run fails, and today that
  is classified as a failed run, not as a credit problem (#713). If runs start
  failing right after the key was set, or once the month's credit is used up,
  check the Console balance first.
- The API key only bills the implement step. Review and self-fix stay on an
  OAuth token (see "Per-billing OAuth tokens" below), so one is still required.
- With the secret set, `cost-usd` in the run report is actual spend; track it in the Console.
- Verify after the first run: the run report on the issue shows
  `**Billing:** API key` (without the key it shows `subscription`; OpenCode
  runs show `OpenRouter`). For the deeper proof, download the
  `claude-raw-output` artifact and check that the `init` object reports
  `apiKeySource: ANTHROPIC_API_KEY`. The report names the credential, not the
  credit pool: in the Console, the "API credit (Max)" balance goes down while
  purchased credit stays the same.
- Self-hosted runners need network access to the npm registry (`npm ci` from a
  pinned lockfile) and to the Node.js download source, since `actions/setup-node`
  fetches Node 22 when it is not in the runner's tool cache. On this path the
  agent's own shell also sees Node 22 on `PATH`.
- The stub generated by `scripts/onboard-consumer.sh` already forwards
  `ANTHROPIC_API_KEY`. Hand-written stubs without `secrets: inherit` must add
  `ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}` to the `secrets:` block.
- **Release ordering matters.** A caller may only pass a secret the called
  workflow declares; passing an undeclared one is a workflow-validation error,
  so the run dies at `startup_failure` rather than ignoring the line. The pin
  (`pipeline-ref` / `@vN`) therefore has to resolve to a release that contains
  #540. `onboard-consumer.sh` pins the newest released major, and that moving
  `vN` tag only advances when a release is cut — so a repo onboarded after
  #540 merged but before the next release is pinned to a line that predates
  the secret. Cut the release first, or pass `--ref main` for that run.

#### Optional: per-billing OAuth tokens (`billing:team` / `billing:personal`)

A repo worked from both a team host and a personal host can keep one OAuth
token per subscription and let a label pick the right one (#824).

- Store the tokens as repo secrets `CLAUDE_CODE_OAUTH_TOKEN_TEAM` and
  `CLAUDE_CODE_OAUTH_TOKEN_PERSONAL` (both optional; generate each with
  `claude setup-token` on the matching account).
- The issue's `billing:team` or `billing:personal` label selects the secret,
  for implement, review **and** self-fix.
- Fallback: with neither label, with both labels at once, or when the selected
  secret is unset, the run uses `CLAUDE_CODE_OAUTH_TOKEN` and logs a
  `::warning::` where the label could not be honoured. Nothing fails.
- The dispatchers add the label from the host's
  `~/.config/agent-workflow/host.conf` (`billing=team` or `billing=personal`,
  see `setup/host.conf.example`); you can also apply the label by hand.
- The stub generated by `scripts/onboard-consumer.sh` forwards both secrets;
  hand-written stubs without `secrets: inherit` must list them, and the same
  release-ordering caveat as above applies.

> Secret hygiene: keep the token on the path secrets-manager → your shell →
> GitHub's encrypted store. Don't paste it into files, issues, commits, or an
> agent's chat context. Setting an Actions secret is always a human/CLI step —
> there is no API/MCP tool exposed for it, and a long-lived token shouldn't flow
> through an agent's context anyway.

### 2. Commit the consumer stub

Add `.github/workflows/agent.yml` (§1 below has the full template).
`scripts/onboard-consumer.sh` (see below) commits it **directly to the
default branch** by default — this is one-shot infra bootstrapping on a repo
you already control, not day-to-day app code, so the base branching-strategy
PR requirement doesn't apply here by design. Pass `--pr` to that script if
you'd rather review the stub via a branch + PR first.

### 3. First run = a trivial smoke test

Validate wiring with a near-zero-risk issue before trusting the pipeline with
path-sensitive work (DESIGN.md). A good smoke test touches only files certain to
be safe (e.g. a new `CONTRIBUTING.md` + a one-line `README.md` link), fences off
source/test/build dirs in an **Out of scope** section, and uses the DESIGN.md
spec template. Create it, then label it **`ai-implement`**.

### 4. Observe, then graduate

Watch the run (§1 below describes the expected draft PR + metrics comment). Only
after several clean draft-only runs, enable auto-merge per §2 — including the
**required vulnerable-dependency check** (ADR-002 gate 5).

### Gotchas (learned in practice)

1. **`pipeline-repo` / `pipeline-ref` MUST be overridden** when the pipeline repo
   isn't `freaxnx01/agent-workflow`. They default to that name, the cross-repo
   `scripts/` checkout uses them, and `@v1` in `uses:` does **not** propagate to
   that checkout (GitHub's `workflow_ref` points at the caller). Mismatch breaks
   the run at the scripts step.
2. **`v1` moves automatically on release, and may point off `main`.**
   `release.yml` force-updates `v1` to the newest non-prerelease `v1.*.*`
   release whenever one is published, including releases cut on a backport
   branch — the moving tag follows the newest *release*, not `main`.
3. **Public repos: hosted runners only.** No self-hosted, ever.
4. **First run draft-only.** Don't enable auto-merge until the required vuln
   check is in place and you've watched the pipeline behave on the repo.
5. **Caller needs a `permissions:` block.** Most repos default the workflow
   `GITHUB_TOKEN` to read-only, and a reusable workflow can't be granted more
   than its caller. Omitting `contents`/`pull-requests`/`issues: write` fails the
   run at **`startup_failure`** before any job runs (zero jobs, no logs). See §1.
6. **"Actions can create PRs" must be enabled.** Even draft-only runs need
   *Settings → Actions → General → Workflow permissions → Allow GitHub Actions to
   create and approve pull requests*. Off ⇒ the branch is pushed but `gh pr
   create` fails — and the run may still report **success**, so the absent PR is
   silent. See §1. As of #100 the implement job verifies a PR exists after the run and, when the work is on a pushed branch, recovers by opening the PR itself (with retry/backoff); if no PR can be opened the run is marked **`ai:failed`** instead of silently reporting success.
7. **The `$X.XX` in the metrics comment is notional under subscription auth.**
   It's Claude Code's reported `total_cost_usd`, computed from token counts ×
   public API list prices regardless of how you authenticated. With a
   `claude setup-token` (Max subscription) token nothing is billed per-token —
   usage counts against subscription limits. Read it as "equivalent API cost".
8. **The Claude agent runs in a sandbox: git config is read-only.** With the
   subprocess scrub (#835) the CLI runs the agent's shell inside bubblewrap and
   masks `.git/config`. The scrub is on only where bubblewrap works (normally on
   GitHub-hosted runners, after the pipeline installs it); on a runner without a
   usable `bwrap` the pipeline turns it off, warns that the Claude token is
   exposed to agent subprocesses, and the rest of this item does not apply —
   see `docs/RUNNER-REQUIREMENTS.md`. With the scrub on: inside the agent session `git push -u` pushes but then
   errors on the upstream write, and `git branch --set-upstream-to`,
   `git remote add` and `git config` fail. Plain `git push origin HEAD:<branch>`
   and `gh pr create --head <branch>` work, and the prompt says so.
   bubblewrap also leaves empty read-only placeholder files in the checkout.
   `scripts/exclude-sandbox-placeholders.sh` lists them in `.git/info/exclude`,
   so no `git add` stages them:
   - files: `.bash_profile`, `.bashrc`, `.gitconfig`, `.gitmodules`, `.mcp.json`,
     `.profile`, `.ripgreprc`, `.zprofile`, `.zshrc`, `.claude/settings.json`,
     `.claude/settings.local.json`
   - only as a plain file, a real directory of that name is staged normally:
     `.claude`, `.claude/agents`, `.claude/commands`, `.idea`, `.vscode`, `scripts`
   - any other untracked, empty file without a write bit — a placeholder by that
     test alone. Each one is printed to the run log, the first time it is excluded,
     as `sandbox placeholder excluded from git: <path>`.

   Trade-off: the two fixed lists apply no such test, so a genuinely new, untracked
   file on one of their paths is hidden from `git add -A` as well. The agent prompt
   says so and tells the agent to stage it by name with `git add -f`, and the script
   prints a `::warning::` for every fixed-list path that holds a real file rather
   than a placeholder. A tracked file is never affected.

## 1. Minimum stub

> **Migrating from `claude-implement.yml`?** The reusable workflow was renamed
> `claude-implement.yml` → `agent-implement.yml`. Every consumer belongs on
>
> ```yaml
> uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2
> ```
>
> The old path is kept through v2 as a thin forwarding shim declaring the same
> inputs and secrets (enforced by `tests/run-shim-lockstep-tests.sh`), so
> existing callers keep running unchanged. It is **removed at `v3`**.
>
> Migrating is the `uses:` path change — **plus three defaults**. The shim's
> `agent` (`claude`), `default-model` (`claude-sonnet-5`) and `max-turns` (`30`)
> deliberately differ from `agent-implement.yml`'s (`opencode`, `z-ai/glm-5.2`,
> `50`). If you relied on the shim's values, set them explicitly in `with:` when
> you switch, otherwise the run moves to OpenCode and the OpenRouter model:
>
> ```yaml
> with:
>   agent: claude
>   default-model: claude-sonnet-5
>   max-turns: 30
> ```
>
> Three shim outputs have no counterpart on `agent-implement.yml`:
> `auto-review-merge-attempted`, `pre-preview-merge-attempted` and
> `pre-preview-ready-attempted`. A caller that reads them gets empty strings
> after it switches.
>
> **A shim pinned at `@v1` must migrate, not grow inputs.** `uses: ./…` resolves
> at the ref you pinned, so an `@v1` shim forwards to the *v1*
> `agent-implement.yml` and never sees an input added later (e.g.
> `ai-review-ai-merge`). Passing one to it fails the run at startup. Move the
> `uses:` to `agent-implement.yml@v2` instead.
>
> **Also rename your trigger stub `claude.yml` → `agent.yml`.** The shim only
> covers the `uses:` path. Both the retry path and chain-dispatch now redispatch
> `agent.yml` by default, so a consumer whose trigger workflow is still named
> `claude.yml` will have **retry-on-rate-limit and chain follow-ups silently
> 404** (the initial run still works). Renaming the stub to `agent.yml` is the
> simplest fix and the only one that covers retry — retry-dispatch's target is
> not consumer-overridable. If you must keep the `claude.yml` filename, you can
> at least fix the chain path by passing `target-workflow: claude.yml` to
> `chain-dispatch.yml`; the retry path will still target `agent.yml`.

Add `.github/workflows/agent.yml`:

```yaml
name: Claude
on:
  issues:
    types: [labeled]

permissions:            # the reusable jobs need these; a caller can't grant a
  contents: write       # reusable workflow more than it has, and the repo's
  pull-requests: write  # default GITHUB_TOKEN is read-only on most repos, so
  issues: write         # omitting this fails the run at startup (see below)
  actions: write        # retry-dispatch.sh re-dispatches THIS workflow; without
                        # it every retry 403s and transient failures go hard

jobs:
  claude:
    if: github.event.label.name == 'ai-implement'
    uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      CLAUDE_CODE_OAUTH_TOKEN_TEAM: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}
      CLAUDE_CODE_OAUTH_TOKEN_PERSONAL: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL }}
    with:
      issue-number: ${{ github.event.issue.number }}
      runner-labels: '["ubuntu-latest"]'
      default-model: claude-sonnet-5
```

Drop in:

- `CLAUDE_CODE_OAUTH_TOKEN` secret (generate via `claude setup-token` against your Max subscription).
- Repo labels — the pipeline self-heals these, but a manual `bash scripts/ensure-issue-labels.sh` before the first run keeps the first issue tidy.

### Isolation inputs (#592)

Three inputs govern how far an agent's run can reach. All three default to the
safe value, so a consumer on GitHub-hosted runners needs none of them.

| Input | Default | When to set it |
|---|---|---|
| `gate-runner-labels` | `''` (uses `runner-labels`) | **Required whenever `runner-labels` is not a GitHub-hosted image.** A JSON array naming where the gate jobs run — hosted runners, or an ephemeral self-hosted pool. The gate decides the verdict and must not inherit the workspace and `$HOME` the agent just wrote: a planted git hook or a modified `~/.local/bin` tool would otherwise run inside the job that judges the run. |
| `allow-shared-gate-runner` | `false` | Only as the explicit way out of the above, e.g. ephemeral self-hosted runners, or GitHub-hosted larger runners, that start clean per job. The run proceeds with a `::warning::`. |
| `app-token-workflows-write` | `false` | Set it when plans will edit files under `.github/workflows/`. The implement job's App token is minted with an explicit scope (contents, pull requests, issues — never `actions`), so `workflows: write` has to be asked for. It also requires the **App** to hold the Workflows permission: without it the token mint fails, which is why this is opt-in. Off, a push touching a workflow file is rejected by GitHub (`… without 'workflows' permission`). See `PIPELINE-APP-SETUP.md`. |

No consumer stub change is required for the gate jobs.

With a `runner-labels` that may be a persistent machine, an empty
`gate-runner-labels` and no opt-out, the implement job **refuses before the
agent starts**:

```text
::error title=Gate shares the agent's runner::runner-labels names a self-hosted
pool, and gate-runner-labels is empty …
```

Nothing is spent, and `implement_prefail` reports the refusal on the issue.

**What counts as "may be a persistent machine".** Not the `self-hosted` label —
GitHub dispatches to a self-hosted runner on custom labels alone, so
`runner-labels: '["homelab","claude"]'` names the same machine as
`'["self-hosted","homelab"]'`. The check is therefore the other way round: a
pool is accepted only when **every** label is a GitHub-hosted image
(`ubuntu-*`, `windows-*`, `macos-*`, matched case-insensitively, so
`Self-Hosted` cannot slip past either). Anything else is refused.

That deliberately includes **GitHub-hosted larger runners**, whose group name is
indistinguishable from a self-hosted label. They are ephemeral and start clean
per job, so `allow-shared-gate-runner: true` is the right answer there — the
guard fails closed rather than guessing.

`gate-runner-labels: '[]'` counts as unset; a `gate-runner-labels` that is not a
JSON array of strings is refused as a usage error, since the gate job could not
start on it either.

### Required repo settings (even for draft-only runs)

These two are needed for the **first** draft-only run — separate from the
auto-merge gate-7 settings in §2:

| Setting | Path | Why |
|---|---|---|
| **Allow GitHub Actions to create and approve pull requests** | Settings → Actions → General → Workflow permissions | The agent opens the draft PR with `gh pr create` using the ambient `GITHUB_TOKEN`. If this is off, the run pushes the branch but `gh pr create` fails with *"GitHub Actions is not permitted to create or approve pull requests"* — and the run can still report **success** (branch + `Closes #N` exist), so the missing PR is easy to miss. Enable via `gh api -X PUT repos/<owner>/<repo>/actions/permissions/workflow -F can_approve_pull_request_reviews=true`. |
| **Caller `permissions:` block** | the stub above | Not a repo setting but the same class of trap: a reusable workflow can't be granted more than its caller, and most repos default the workflow token to read-only. Without the block the run ends in `startup_failure` before any job runs. |

Apply `ai-implement` to an issue; Claude opens a draft PR. That's it.

## 2. Auto-review + auto-merge

The AI-merge flow promotes the draft → ready → `gh pr merge --auto --squash` **only when every gate in [ADR-002](DECISIONS.md#adr-002--auto-review-and-auto-merge-safety-envelope) is satisfied**. Failing any gate leaves the PR draft and stamps `ai:review-blocked` on the originating issue.

> **Auto-merge requires a GitHub App or PAT for PR creation — the ambient
> `GITHUB_TOKEN` is not enough.** GitHub does **not** run workflows on PRs opened
> by `GITHUB_TOKEN` (anti-recursion), so the required vulnerable-dependency check
> (gate 5) never runs and `gh pr merge --auto` waits forever. Create the PR with
> a **GitHub App token or a PAT** instead, and add that bot's login to
> `pipeline-author-allowlist` (the workflow normalizes `app/<name>` ⇄
> `<name>[bot]`, so either spelling matches — see #54). Draft-PR-only (§1) works
> fine with `GITHUB_TOKEN`; only auto-merge needs the App/PAT.
>
> **The PR must be linked to its issue (gate 8).** Auto-merge is refused when GitHub
> lists no closing-issue reference from the PR to its issue in this repository, or when
> that list cannot be read. The PR then stays draft and the issue gets
> `ai:review-blocked`. Check that the PR body says `Closes #N` and re-save it
> (`gh pr edit <pr> --body-file <file>`), then re-run the review. In one private
> repository every `GITHUB_TOKEN`-authored PR lacked the reference while App-authored
> ones had it (#303), so on a private repository the App may be needed here too.

### Enabling the GitHub App for PR creation (#55)

The reusable workflow accepts a GitHub App so the agent opens the PR *as the
App* (triggers required checks; stable bot login). To enable:

1. **Create a GitHub App** — Settings → Developer settings → GitHub Apps → New.
   Repository permissions: **Contents: R/W**, **Pull requests: R/W**,
   **Issues: R/W**, **Actions: read**, **Checks: read**, **Commit statuses:
   read**, and **Workflows: R/W** if any plan will edit a file under
   `.github/workflows/` — without it such a push is rejected outright and the
   run ends with no branch and no PR. A job asks for all its permissions at
   once, so one that is missing fails that job's whole token. If you add a
   permission later, also accept it on the installation. No webhook needed. See
   [`PIPELINE-APP-SETUP.md`](PIPELINE-APP-SETUP.md) for the full permission
   table and what each one is used for.
2. **Generate a private key** (downloads a `.pem`) and **install the App** on the
   consumer repo.
3. **Add two repo secrets:** `PIPELINE_APP_ID` (the numeric App ID) and
   `PIPELINE_APP_PRIVATE_KEY` (the full `.pem` contents).
4. **Pass them through** in the consumer stub and allowlist the App's bot login
   (`<app-name>[bot]`; the `app/…` ⇄ `…[bot]` normalization makes either work):

   ```yaml
   jobs:
     claude:
       uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2
       with:
         issue-number: ${{ github.event.issue.number }}
         ai-review-ai-merge: true
         pipeline-author-allowlist: my-app[bot]
       secrets:
         CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
         CLAUDE_CODE_OAUTH_TOKEN_TEAM: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}
         CLAUDE_CODE_OAUTH_TOKEN_PERSONAL: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL }}
         PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}
         PIPELINE_APP_PRIVATE_KEY: ${{ secrets.PIPELINE_APP_PRIVATE_KEY }}
   ```

When `PIPELINE_APP_ID` is unset the workflow mints nothing and falls back to
`GITHUB_TOKEN` (the draft-PR-only posture) — so this is a no-op until you opt in.

**Optional but recommended:** `PIPELINE_APP_ID` + `PIPELINE_APP_PRIVATE_KEY`.
Without them the pipeline's PRs are authored by `github-actions` and their
required checks stall awaiting manual approval — the PR then satisfies no
required check and sits `BLOCKED` (#364). Each such run says so on the issue
(`ai:checks-blocked` plus a warning block in the run report). Step-by-step
runbook: [`PIPELINE-APP-SETUP.md`](PIPELINE-APP-SETUP.md).

> ⚠️ **Experimental:** the App-token path is wired and falls back safely, but has
> not yet been verified end-to-end against a real installed App.

### Required GitHub repo settings (gate 7)

Two repo-level toggles **both** must be on, or gate 7 refuses promotion:

| Setting | Path | Default | Why |
|---|---|---|---|
| **Allow squash merging** | Settings → General → Pull Requests | usually on | The promote step calls `gh pr merge --squash`. |
| **Allow auto-merge** | Settings → General → Pull Requests | **off on new repos** | The promote step also passes `--auto`. Without this on, `gh pr merge --auto` fails *after* the draft has already been promoted to ready, leaving the PR in an awkward half-promoted state. Gate 7 verifies it up front. |

### CODEOWNERS (gate 7, optional)

If `.github/CODEOWNERS` (or root `CODEOWNERS`, or `docs/CODEOWNERS` — GitHub's resolution order) exists, gate 7 additionally verifies that every owner of a touched path either is the PR author or has left an `APPROVED` review on the PR.

Caveats:

- **Team owners** (`@org/team`) cannot be resolved without the team-membership API. They're logged as `codeowners-deferred-teams: …` and left to GitHub's native auto-merge to enforce (`gh pr merge --auto` honors CODEOWNERS as a hard requirement).
- **Path matching** uses bash `[[ p == pat ]]` semantics, not gitignore-style globstar. If your CODEOWNERS uses `**` deeply, the matcher may over- or under-match. Stick to simple `*.ext` or `dir/*` patterns for predictable behavior.
- No CODEOWNERS file → this sub-check vacuously passes.

### Opt-in (two layers)

```yaml
# .github/workflows/agent.yml
jobs:
  claude:
    uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2
    with:
      issue-number: ${{ github.event.issue.number }}
      ai-review-ai-merge: true        # per-repo opt-in (ADR-002 gate 3)
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      CLAUDE_CODE_OAUTH_TOKEN_TEAM: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}
      CLAUDE_CODE_OAUTH_TOKEN_PERSONAL: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL }}
```

Then apply both `ai-implement` AND `ai-review-ai-merge` to the issue (ADR-002 gate 2). Either alone leaves the PR draft.

### Required: a dependency-vulnerability check

ADR-002 gate 5 ("all required status checks green") is the only thing standing between auto-merge and a supply-chain attack. **Wire a vulnerable-dependency check as a required status check on the target branch.** Pick one that matches your stack:

| Stack | Check |
|---|---|
| Node | `npm audit --audit-level=high` step or Dependabot's review action |
| Python | `pip-audit --strict` |
| .NET | `dotnet list package --vulnerable --include-transitive` (fails build on findings) |
| Rust | `cargo audit` |
| Go | `govulncheck ./...` |

Mark it required under **Settings → Branches → Branch protection → Require status checks**.

If no such check is required, `ai-review-ai-merge: true` lets a malicious dependency bump squash-merge into `main`. The pipeline does not block manifest changes itself — gate 6 only blocks `.github/` and secret files (full list in ADR-002 §2.6).

### Recommended: protect the default branch

An implement run never starts on the default branch: the pipeline puts the agent on the open pipeline PR's branch, or on a fresh `ai/issue-<N>-<run-id>` branch. It does **not** continue an open PR, and says so in a warning, when nobody could vouch for that branch:

- its tip is not the PR's head commit, or cannot be fetched or checked out;
- it or the default branch tracks `.claude-pipeline`;
- it changes agent startup configuration at the repo root (`.claude/settings*.json`, `.claude/hooks`, `.mcp.json`, `opencode.json(c)`, `.opencode`, `bunfig.toml`, `.env*` except `.env.example`), or one of these is a symlink. Changes made only on the default branch do not count.

A PR from a fork is passed over as if it did not exist.

A run that does not continue the open PR opens a new one. It neither reviews nor merges the old PR, which stays open for a human to close. If no new PR can be opened, the run fails, and its log names the old PR.

Two more guards protect the default branch (#743):

- **A `pre-push` hook** in the runner checkout's `.git/hooks` refuses pushes to the default branch. It is untracked, removed after the run, and refuses nothing in any other run. An existing `pre-push` hook there keeps running after it. The hook is **not installed when `core.hooksPath` is set**, and it stops working when a tool sets `core.hooksPath` or replaces the hook during the run (husky, lefthook). `git push --no-verify` skips it.
- **A check after the agent** fails the run when it pushed to the default branch directly. It reports the push but does not revert it. GitHub's repository activity tells merges from direct pushes, so pull requests merged during the run are fine. Two false alarms remain, both only when the agent fetched the commit: someone else's **direct** push during the run, and any move while GitHub's activity API gives no complete answer.

A run that tampers with the pipeline's post-agent snapshot fails too, because the check cannot run then.

Neither is a server-side guarantee. Only **branch protection** (or a ruleset) that requires a pull request stops a push to the default branch, so turn it on wherever `ai-implement` runs.

### Optional: per-repo path blocklist

Drop a `.claude-auto-merge-blocklist` at the repo root, one glob per line, `#` for comments:

```text
# Don't auto-merge infra or DB changes
terraform/**
migrations/**
*.tf
```

Absent file = empty blocklist. The hardcoded list (`.github/`, `*.sops.yaml`, `*.enc.*`, `*.age`, `*.gpg`, `*.pem`, `*.key`, `*.kbx`, `*.p12`, `*.pfx`, `secrets.*`) is always in effect — the blocklist file extends it, never weakens it.

### Optional: custom pipeline author allowlist

If your consumer repo uses a GitHub App or PAT for `gh pr create` instead of the ambient `GITHUB_TOKEN`, the PRs appear as a different `pr.user.login`. Add it to the allowlist (ADR-002 gate 1):

```yaml
with:
  ai-review-ai-merge: true
  pipeline-author-allowlist: |
    github-actions[bot]
    my-app[bot]
```

Never set this to a value that matches arbitrary humans — gate 1's purpose is defense in depth against label injection.

### Kill switches

- **Per-repo:** `ai-review-ai-merge: false` at the call site.
- **Per-issue:** remove `ai-review-ai-merge` from the issue.

Both only take effect on the next run; PRs that already armed `gh pr merge --auto` will still land once required checks pass. Disarm in-flight with `gh pr merge --disable-auto <PR>`.

## 2b. Re-running the AI review on an existing PR

Use this when a pipeline PR needs its AI review again without re-implementing the issue: the implement run failed after it opened the PR, a human pushed to the pipeline branch, or the last verdict is stale or `review_failed`. It reviews the PR's **current head** as the pipeline identity and applies the lane's gate: on approve the human-merge lane promotes the draft to ready, the AI-merge lane arms auto-merge behind the merge envelope.

It is a separate stub. `scripts/onboard-consumer.sh` writes it as `.github/workflows/agent-review.yml` whenever a review lane is on; to add it by hand:

```yaml
name: Agent review
on:
  workflow_dispatch:
    inputs:
      pr-number:
        description: Pipeline PR to review again (its current head)
        required: true
        type: number

# The union of agent-review.yml's job permissions; less fails the run at
# startup_failure.
permissions:
  contents: write
  pull-requests: write
  issues: write

jobs:
  review:
    uses: freaxnx01/agent-workflow/.github/workflows/agent-review.yml@v2
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      CLAUDE_CODE_OAUTH_TOKEN_TEAM: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}
      CLAUDE_CODE_OAUTH_TOKEN_PERSONAL: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL }}
      PIPELINE_APP_ID: ${{ secrets.PIPELINE_APP_ID }}
      PIPELINE_APP_PRIVATE_KEY: ${{ secrets.PIPELINE_APP_PRIVATE_KEY }}
    with:
      # A CLI/API dispatch delivers the number as a string; agent-review.yml's input is type: number (#851).
      pr-number: ${{ fromJSON(inputs.pr-number) }}
      runner-labels: '["ubuntu-latest"]'
      pipeline-ref: v2
      ai-review-human-merge: true
```

Mirror the lane inputs (`ai-review-human-merge` / `ai-review-ai-merge`), `runner-labels` and any `pipeline-author-allowlist` from the repo's `agent.yml`. Trigger it with:

```bash
gh workflow run agent-review.yml -f pr-number=N
```

- **In agent-workflow itself** the stub is `review.yml` — `gh workflow run review.yml -f pr-number=N`. `agent-review.yml` is `workflow_call` only, so dispatching it directly returns 422.
- **What it refuses:** fork PRs, closed or non-draft (ready) PRs, authors outside the allowlist, and PRs that do not close exactly one issue. A refusal is an `::error::` annotation on a green run, not a red one.
- **The PR must be a draft:** an already-promoted (ready) PR is refused as "not a draft". Convert it back first (`gh pr ready N --undo`), then dispatch.
- **Repeat dispatches are free:** a second dispatch for a head that already carries a usable review posts nothing and re-runs nothing; the run ends green with a `::notice::` and a step-summary line saying so. To get a new review, push a commit to the PR; otherwise promote or merge it by hand.
- **It never self-fixes:** a `request_changes` verdict is held, not fixed.
- **Release ordering:** the stub's `pipeline-ref` must point at a release that contains `agent-review.yml`; see "Release ordering matters" above.

## 3. Using OpenCode via OpenRouter (optional)

The pipeline supports a second agent backend besides Claude Code — [OpenCode](https://github.com/opencode-ai/opencode) talking to [OpenRouter](https://openrouter.ai) (Mistral models are the obvious first stop, but any model on OpenRouter works). Per ADR-001, the result-shape contract is identical to the Claude path, so downstream scripts don't branch on agent identity.

### Opt-in

Choose the agent at the call site or per-issue:

```yaml
# .github/workflows/agent.yml
jobs:
  claude:
    uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2
    with:
      issue-number: ${{ github.event.issue.number }}
      agent: opencode             # ← workflow-input default for this repo
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      CLAUDE_CODE_OAUTH_TOKEN_TEAM: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}
      CLAUDE_CODE_OAUTH_TOKEN_PERSONAL: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL }}
      OPENROUTER_API_KEY: ${{ secrets.OPENROUTER_API_KEY }}
```

Per-issue override: apply the `agent:opencode` (or `agent:claude`) label on the issue. Label wins over the workflow input.

### Per-issue model labels

Pick the model per issue with a `model:*` label (alongside `agent:opencode`). The label wins over the workflow's `default-model`. OpenCode-path labels are ignored (warn + fall back to default) when the run is on the Claude agent, and vice-versa.

| Label | OpenRouter model | Notes |
|---|---|---|
| `model:codestral` | `mistralai/codestral-2508` | Mistral code specialist |
| `model:mistral-large` | `mistralai/mistral-large` | Mistral general flagship |
| `model:deepseek-v3` | `deepseek/deepseek-chat-v3-0324` | Strong non-reasoning coder |
| `model:qwen-coder` | `qwen/qwen-2.5-coder-32b-instruct` | Purpose-built for code, cheapest |
| `model:gemini-flash` | `google/gemini-2.5-flash` | Fast, capable |
| `model:deepseek-r1` | `deepseek/deepseek-r1-0528` | Reasoning model |
| `model:llama-4-maverick` | `meta-llama/llama-4-maverick` | Meta open-weight |
| `model:qwen3-coder` | `qwen/qwen3-coder-30b-a3b-instruct` | Qwen3 coder (tool-use capable, unlike 2.5-coder) |
| ~~`model:gpt-oss-120b`~~ | `openai/gpt-oss-120b` | **Retired** — 2 of 10 runs shipped across the fleet. The label warns and falls back to `default-model`. See [model-comparison](model-comparison.md#retired-models) |
| `model:glm` | `z-ai/glm-5.2` | **Fleet default** — best measured OpenRouter model (15 of 18 runs shipped) |
| `model:glm-flash` | `z-ai/glm-4.7-flash` | GLM agentic coder |
| `model:minimax-m2` | `minimax/minimax-m2.5` | Agentic/tool-use coder |
| `model:deepseek-v32` | `deepseek/deepseek-v3.2` | Newer DeepSeek all-rounder |
| `model:qwen3-27b` | `qwen/qwen3.6-27b` | Qwen3.6 27B, tool-use capable; mid-cost (~Gemini-Flash tier), unbenchmarked |

> **OpenCode requires tool-use.** OpenCode drives edits through function/tool calls, so only OpenRouter models that advertise `tools` in their `supported_parameters` work. Models without it fail with *"No endpoints found that support tool use"* (e.g. `qwen-2.5-coder-32b`); some advertise tools but emit malformed tool calls (e.g. `codestral`) and silently make no edits. Verify tool support before adding a model.

### Adding a new OpenRouter model

Set `default-model` (or map a `model:*` label) to the id exactly as
[openrouter.ai/models](https://openrouter.ai/models) shows it, e.g.
`z-ai/glm-5.3`. Nothing else is needed, however new the model is:

- The pipeline declares the id to opencode itself
  (`scripts/opencode-model-config.sh`), so it does not have to be in the model
  catalog bundled with the pinned opencode version.
- Before each run the pipeline refreshes opencode's catalog from models.dev so
  cost and context limits are reported. A model too new for models.dev still
  runs; its run report then shows `$0.00`.
- An id OpenRouter does not list stops the run before the agent starts, as
  `model_not_found` (see Troubleshooting below).

Check that the model advertises `tools` first — see the note above.

For measured per-model results — which model produced the cleanest code on a real task, and which ones failed — see the living [model-comparison report](model-comparison.md).

Claude-path labels (`model:opus` / `model:sonnet` / `model:haiku` / `model:fable`) are documented in DESIGN.md.

### Mint the OpenRouter key

1. Create an account at <https://openrouter.ai>.
2. Top up credits or attach billing per their docs.
3. Settings → Keys → "Create Key". Scope it to a single model family if you want a tighter blast radius.
4. **Repo secret**: Settings → Secrets and variables → Actions → New repository secret. Name: `OPENROUTER_API_KEY`. Paste the value.

### Security notes

- The secret is declared `required: false` at the workflow boundary; consumers that never set `agent: opencode` don't need to provide it.
- Inside the runner, the OpenCode step (added in #10) reads it via `${{ secrets.OPENROUTER_API_KEY }}`. The value is never logged: `set +x` is applied around any line that interpolates it, and the GitHub Actions runtime auto-masks secret values in log output by default.
- **Only on the owner's personal-account repos.** opencode's shell tool can read
  `OPENROUTER_API_KEY`: the Claude subprocess scrub (#835) does not cover it, and
  isolating it is tracked in
  [#1007](https://github.com/freaxnx01/agent-workflow/issues/1007). The key is a personal key, so repos of any other
  account must never be given `OPENROUTER_API_KEY` and must run `agent: claude`.

> **Troubleshooting — `ProviderModelNotFoundError` / "Model not found: openrouter/…".**
> This is almost always a **missing `OPENROUTER_API_KEY`**, not a bad model id.
> Without a credential, opencode never registers the `openrouter` provider, so
> every model under it looks unknown. The `openrouter/<model-id>` form is
> correct even when the id already contains a slash — `openrouter/openai/gpt-oss-120b`
> is what opencode documents. Since #164 the pipeline preflights the secret and
> fails with an explicit `OPENROUTER_API_KEY is not set` message instead.
> Verify with `gh secret list -R <owner>/<repo>`.
>
> If the key *is* present (the run log shows `OPENROUTER_API_KEY present`), the
> model id is wrong. Since #518 the pipeline checks the id against
> [OpenRouter's model list](https://openrouter.ai/models) before the agent
> starts and fails the run as `model_not_found`: the run report names the model
> and the fix, the operator gets one ntfy push (when ntfy is configured), and
> the run is neither retried nor counted as an attempt. Correct `default-model`
> or the issue's `model:` label and re-dispatch.

- The same `ai-review-ai-merge` opt-in (§2) and chain semantics (§4 — below) apply regardless of which agent ran the implementation.

### What's left (multi-agent epic)

Wiring the secret is just the first piece. The OpenCode CLI install (#8), classifier (#9), runner step (#10), and act fixtures (#11) land next. Until #10 merges, setting `agent: opencode` produces a no-op job per the workflow input docstring.

## 3b. Credit alarm + daily budget check (recommended for OpenCode consumers)

An exhausted OpenRouter key fails every dispatch in the repo within minutes.
The pipeline recognises that as the `out_of_credits` **pause class**: it raises
one alarm issue, pushes one ntfy notification, and stops new dispatches until
the alarm is closed. Full operator guide: [ALARMS.md](ALARMS.md).

The Claude path has the same failure with a different bill. When Anthropic
refuses a run for billing — an API key past its spend limit, a subscription past
its monthly spend limit, or an account past its usage cap — that is the
`claude_billing` pause class (#797): same alarm issue, same ntfy push, same
resume flow, and likewise never counted as an attempt. It needs no extra secret
or variable; the pipeline reads it out of the run's own result. Note that this
includes the 5-hour usage cap, which resets on its own — closing the alarm after
the reset re-dispatches everything that queued behind it
([why](ALARMS.md#claude_billing-covers-limits-that-reset-on-their-own--deliberately)).

Nothing here is required — with none of it configured, the alarm issue is still
raised and read; only the push is skipped.

### Secrets and variables

| Name | Kind | Scope | Purpose |
|---|---|---|---|
| `NTFY_TOKEN` | secret | repo or org | Bearer token for a write-restricted ntfy topic. Optional. |
| `NTFY_URL` | secret | repo or org | ntfy server base URL, e.g. `https://ntfy.example.com`. A secret so public run logs mask it. |
| `NTFY_TOPIC` | variable | repo or org | Topic to publish to, e.g. `pipeline-alerts`. |
| `AGENT_PAUSED` | variable | repo | **Manual** kill switch. Non-empty → every dispatch stops at the gate. Nothing in the pipeline can set or clear it (ADR-018). |

```bash
gh secret   set NTFY_TOKEN --repo <owner>/<repo>          # value from your secrets manager
gh secret   set NTFY_URL   --repo <owner>/<repo>          # your ntfy server's base URL
gh variable set NTFY_TOPIC --repo <owner>/<repo> --body 'pipeline-alerts'
```

Org-level is the better default for a fleet: one key, one topic, one place to
rotate them.

> **Gotcha — a secret you don't list never arrives.** The consumer stub does not
> use `secrets: inherit`, so `NTFY_TOKEN` and `NTFY_URL` must appear in its
> `secrets:` block.
> Set on the repo but missing from the stub, the alarm raises its issue and
> silently never pushes — with no error anywhere. Same failure mode as
> `PIPELINE_APP_ID` (see PIPELINE-APP-SETUP.md step 7).

### Daily budget check stub

Catches the problem *before* a run hits it: warns via ntfy when the key is below
20 % of its limit (or below $3), and raises the alarm preemptively when it is
already empty. The cron lives here because a reusable workflow cannot add a
trigger to the repo that calls it.

```yaml
# .github/workflows/pipeline-health.yml
name: Pipeline health
on:
  schedule:
    - cron: '17 6 * * *'   # off the hour, so it isn't queued behind every other repo
  workflow_dispatch:

permissions:
  contents: read
  issues: write

jobs:
  budget:
    uses: freaxnx01/agent-workflow/.github/workflows/pipeline-health.yml@v2
    with:
      pipeline-ref: v2
    secrets:
      OPENROUTER_API_KEY: ${{ secrets.OPENROUTER_API_KEY }}
      NTFY_TOKEN: ${{ secrets.NTFY_TOKEN }}
      NTFY_URL: ${{ secrets.NTFY_URL }}
```

`scripts/onboard-consumer.sh` generates this stub automatically. A repo with no
`OPENROUTER_API_KEY` skips the job green — there is no OpenRouter budget to
report on.

## 3c. Issue intake (recommended)

An issue filed through bridge (flowhub's path) or `/new` is born carrying
`needs-enrichment`. One opened in the GitHub UI is not, so the autopilot lane
([`AUTOPILOT.md`](AUTOPILOT.md)) never sees it. The intake stub gives it the
same start (#549). `scripts/onboard-consumer.sh` writes it on every onboarding.

```yaml
# .github/workflows/issue-intake.yml
name: Issue intake
on:
  issues:
    types: [opened]

permissions:
  contents: read
  issues: write

jobs:
  intake:
    uses: freaxnx01/agent-workflow/.github/workflows/issue-intake.yml@v2
    with:
      issue-number: ${{ github.event.issue.number }}
      pipeline-ref: v2
```

It labels the new issue `needs-enrichment` **unless** the issue was opened by
a bot, was opened by someone without write access to the repo (see below),
already carries the label, carries a pipeline label (`ai-implement`,
`enrichment-ongoing`, `needs-human`, `parked`, `🧊 parked`, `roadmap`,
`pipeline-paused`, or any `ai:*`), or its body already has a
`## Implementation Plan` heading. Category labels (`bug`, `area:*`, …) do not
stop it. To keep an issue out of the lane, remove the label or park it.

### Who may stamp an issue

`needs-enrichment` is the entry ticket to the unattended lane: a labelled
issue may be enriched by a paid nested session and, with
`ai-review-ai-merge` on the repo, end as an agent-written PR that merges
itself. So the stub is fail-closed on the author — it stamps only issues whose
`author_association` is `OWNER`, `MEMBER` or `COLLABORATOR`. An issue from an
outside contributor, a first-time contributor, or an author GitHub reported no
association for is skipped with
`intake: #<n> skipped (author without write access (NONE))`. That makes the
stub safe to install in a public repo or one open to outside collaborators:
anyone can still file an issue, but only someone who can already write to the
repo starts the lane. A maintainer who wants an outsider's issue enriched
applies the label by hand.

Existing issues are not touched; the stub only sees issues opened after it is
merged.

### Reading the decision

The reusable workflow exposes `decision` (`labelled` or `skipped`) and
`reason` as `workflow_call` outputs, so a caller can gate a later job on them:

```yaml
jobs:
  intake:
    uses: freaxnx01/agent-workflow/.github/workflows/issue-intake.yml@v2
    with:
      issue-number: ${{ github.event.issue.number }}
      pipeline-ref: v2
  notify:
    needs: intake
    if: ${{ needs.intake.outputs.decision == 'skipped' }}
    runs-on: ubuntu-latest
    steps:
      - run: echo "not stamped — ${{ needs.intake.outputs.reason }}"
```

## 3d. Backlog milestone guard (recommended)

Every open issue carries a milestone (freaxnx01/ai-instructions#61); the
standing `backlog` milestone holds whatever is not scheduled. Issues filed by
agents and scripts often arrive without one. This stub assigns `backlog` to an
issue opened or reopened without a milestone (#646).
`scripts/onboard-consumer.sh` writes it on every onboarding.

A consumer onboarded before the guard existed gets the same stub from the
rollout mode (#653) — one PR per repo, and `backlog` created where it is
missing:

```bash
scripts/migrate-consumers.sh --owner <owner> --add-milestone-guard          # dry run: reports per repo
scripts/migrate-consumers.sh --owner <owner> --add-milestone-guard --apply  # creates backlog, opens the PRs
```

Per repo it prints the current pin, whether the stub and `backlog` are there,
and how many open issues carry no milestone. A repo pinned below `v2.3.0`
(the release that shipped the guard) is skipped rather than handed a stub that
404s on every issue event; a **closed** `backlog` fails the repo rather than
being reopened. The rollout opens the PRs — merging them, and the backfill
below, stay separate steps. This is meant for repos whose milestones are
planning buckets; a repo that scopes releases by milestone wants a decision
about the default, not this command.

```yaml
# .github/workflows/issue-milestone.yml
name: Issue milestone
on:
  issues:
    types: [opened, reopened]

permissions:
  contents: read

jobs:
  milestone:
    permissions:
      contents: read
      issues: write
    uses: freaxnx01/agent-workflow/.github/workflows/backlog-milestone.yml@v2
    with:
      issue-number: ${{ github.event.issue.number }}
      pipeline-ref: v2
```

Rules (`scripts/assign-backlog-milestone.sh`):

- An issue that already has **any** milestone is left alone.
- Closed issues and pull requests are left alone.
- Only an **open** milestone titled exactly `backlog` counts. If there is
  none, the run logs a `::warning::` and exits green — it **never creates**
  the milestone. Create it with `/milestone new backlog`.
- Only the issue number is passed in; the script re-reads the issue itself.
  No title, body or author ever reaches a step, so the stub is safe in a
  public repo where anyone can open an issue.

Not covered:

- **Issues created with a workflow's `GITHUB_TOKEN`** start no workflow, so
  the guard never sees them — for example the pipeline alarm that
  `pipeline-health.yml` raises. Sweep those, and every issue opened before the
  stub was merged, with the backfill:

  ```bash
  scripts/backfill-backlog-milestone.sh -R <owner/repo>          # dry run: prints the count
  scripts/backfill-backlog-milestone.sh -R <owner/repo> --apply  # assigns
  ```

- **Forgejo.** GitHub-only for now: there is no Forgejo Actions tier yet
  (ADR-005, `docs/DESIGN.md`), and most Forgejo repos have no runner
  (`docs/FACTORY-MAP.md`).
- **Azure DevOps** needs nothing: every work item has at least the root
  iteration.

## 4. Issue chaining (optional, requires ai-review-ai-merge)

When an auto-merged PR closes an issue, the pipeline can dispatch a follow-up issue that was `Blocked by:` it. Conventions live in [ADR-003](DECISIONS.md#adr-003--issue-chain-dispatch-on-auto-merge); this section is just the wiring.

### Consumer-side trigger stub

Add `.github/workflows/chain-dispatch.yml` to the consumer repo (alongside the `agent.yml` stub from §1):

```yaml
name: Chain-dispatch on merged ai-implement PR
on:
  pull_request:
    types: [closed]

permissions:
  issues: read
  pull-requests: read
  actions: write

jobs:
  chain:
    if: |
      github.event.pull_request.merged == true
      && contains(github.event.pull_request.labels.*.name, 'ai-implement')
    uses: freaxnx01/agent-workflow/.github/workflows/chain-dispatch.yml@v1
    with:
      closed-pr-number: ${{ github.event.pull_request.number }}
      # `target-workflow` defaults to agent.yml — override if your
      # consumer pipeline stub lives under a different filename.
    secrets:
      GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
```

### File issues with chain markers

In each chained issue's body, declare dependencies using GitHub's native convention:

```text
Blocks: #101
Blocked by: #100
```

Then label each chained issue with **both** `ai-implement` and `ai-chain`. Label the *first* one only with `ai-implement` initially (or also with `ai-chain` — the dispatcher adds `ai-implement` to opted-in successors automatically).

Dispatch the first issue. The pipeline implements + auto-merges it (subject to all ADR-002 gates). On merge, the chain-dispatch workflow fires, finds the next eligible issue, and dispatches it. The chain walks to completion.

### Kill switch

Open an issue **titled exactly** `ai:chain-paused`. The dispatcher checks for this title before each step and refuses to dispatch while it's open. Close the issue to lift the pause.

### Out of scope (today)

- **Cross-repo dependencies.** `Blocks: org/other-repo#42` is parsed but ignored.
- **Cycle / depth caps.** Coming in #19. Until then, file shallow chains and watch the chain-state issue.
- **Manual merges don't trigger the chain** — by design. A human who steps in mid-chain takes over the rest.

## Pinning: which ref to use, and when to move it

Pin the **moving major tag**, in both places the stub names it:

```yaml
uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2
with:
  pipeline-ref: v2
```

`v2` follows every `v2.x.y` release on its own — `release.yml` moves it when a
release is published, forward-only, so a hotfix on an older line cannot drag it
backwards (#261). A consumer picks up pipeline fixes on its next dispatch with
no human step and no PR in the consumer repo.

**Do not pin a full version** (`@v2.0.5`). It freezes you out of every fix and
nothing will tell you. One repo was pinned that way and it turned a routine bulk
migration into a broken ref, because a find-and-replace on `@v1` naturally
caught `@v1.13.0` too.

**Do not pin `main`** unless you are deliberately testing unreleased pipeline
changes. `main` is where the pipeline's own agent works.

### What the moving tag does not cover

It keeps you current *within* a major line. It does nothing *between* them.
`update-moving-tag.sh` derives the tag from the pushed release
(`major="${RELEASE_TAG%%.*}"`), so releasing `v3.0.0` moves `v3` — never `v2`.
The day a new major line opens, every `@v2` consumer stops receiving anything.

This is not theoretical. `v1` froze at `v1.11.1` on 2026-08-03 and sat 173
commits behind `main` while **70 repos** pinned it. Not one of the fixes in
issues #335, #337, #338, #340, #342 and #345 reached them, and
`classify-turns.sh` did not exist at `v1` at all — so those runs silently used
`max_turns: 30` and died at
`error_max_turns`, which is indistinguishable from a legitimate agent failure.
Six weeks, no signal, real money.

So since then the pipeline **tells you**. Every dispatch runs
`check-major-drift.sh`, which compares your pinned major against the newest
released one and raises a workflow annotation when you are behind:

> **agent-workflow major line v2 is no longer maintained** — This repo pins
> `@v2`, but `v3` has been released. The moving tag `v2` only follows `v2.x.y`
> releases, and there will be no more of them …

It is advisory and never fails your run: a major bump is allowed to break
things, so *when* to upgrade stays your decision. Only *noticing* is taken off
your plate — the moving-tag design already established that anything relying on
a human remembering has been falsified in practice.

### Migrating to a new major line

`scripts/migrate-consumers.sh` does this across a fleet. Its two modes answer
the two questions separately.

**Where do I stand?** No target, no writes, safe any time:

```bash
bash scripts/migrate-consumers.sh --owner <owner>
# freaxnx01/flowhub              v2  inventory  perms:ok
# freaxnx01/game-tank-toys       v2  inventory  perms:MISSING actions
```

> **`perms:MISSING <scope>`** means the stub grants less than
> `agent-implement.yml`'s jobs request. A reusable workflow can't be granted
> more than its caller, so that repo fails **every** `ai-implement` dispatch at
> `startup_failure` (zero jobs, no logs). Add the named scopes to the stub's
> `permissions:` block — compare with the stub in §1. Most often this is
> `actions: write`, which `@v2` needs for retry re-dispatch (#351) and which
> stubs created before 2026-09-23 lack (#434).

**Fix a `perms:MISSING` fleet.** `--fix-perms` adds exactly the missing scopes
to each stub's caller `permissions:` block — the calling job's own block if it
has one, else the top-level one — and opens **one PR per repo** on
`fix/agent-workflow-caller-permissions`. Dry run first:

```bash
bash scripts/migrate-consumers.sh --owner <owner> --fix-perms            # dry run
bash scripts/migrate-consumers.sh --owner <owner> --fix-perms --apply    # one PR per repo
bash scripts/migrate-consumers.sh --owner <owner>                        # after merging: expect perms:ok
```

`perms:ok` repos are skipped. `perms:ERROR`, and shapes it will not edit
(flow-style `{ … }`, `read-all`/`write-all`, no block at all), are reported for
a hand edit and make the run exit 1. A repo whose fix PR is already open is
skipped, so a re-run is safe.

**Roll out a new line.** Dry run first — `--apply` is required to write
anything:

```bash
bash scripts/migrate-consumers.sh --owner <owner> --to v3           # dry run
bash scripts/migrate-consumers.sh --owner <owner> --to v3 --apply
```

Before the rollout, read the major release's `CHANGELOG.md` entry for
`BREAKING CHANGE:` and check whether an input you actually set was removed.
Inputs are deprecated for a full major line before removal, so the usual answer
is no. Then migrate **one** repo, dispatch an issue there, and confirm the run
is green before doing the rest.

Three behaviours worth knowing, each of them a mistake someone already made:

- **The whole ref is replaced, never a substring.** A stub pinned `@v1.13.0`
  becomes `@v2` — not `@v2.13.0`. A find-and-replace of `@v1` → `@v2` produces
  exactly that non-existent ref, and did.
- **Non-version pins are left alone.** `main`, a branch or a SHA is a
  deliberate choice; `--force` overrides.
- **It is idempotent.** Running it twice changes nothing the second time, so a
  partial run is safe to repeat.

Use `--pr` wherever the default branch is protected — it opens a pull request
per repo instead of committing directly, which is the normal case outside
personal repos.

## Troubleshooting

### "Auto-merge held: …" comment on the PR

The review job ran, but a gate refused promotion. The comment names the reason. The originating issue gets `ai:review-blocked`; a later review that promotes the PR clears it. Take over manually: review the diff, fix any blocker, then `gh pr ready` + `gh pr merge --squash` yourself.

### Draft PR opens but no review job runs

Check the workflow run for the `auto_review` job. It only triggers when:

- the `implement` job succeeded
- `ai-review-ai-merge: true` was passed
- the issue carries `ai-review-ai-merge`
- the `implement` job's `ai-review-ai-merge-enabled` output is `true`

If all four hold and the job still didn't run, the issue is in workflow plumbing — file an issue against `agent-workflow`.

### Self-modification guard

The `freaxnx01/agent-workflow` repo itself never auto-merges, regardless of input or label state — ADR-002 §"Self-modification / dogfooding". Hardcoded; no way to disable. If you forked `agent-workflow`, update the guard's hardcoded repo string before enabling `ai-review-ai-merge: true` on the fork.

---

## Migrating from `auto-review` / `pre-preview` (ADR-009)

The pre-ADR-009 input and label names still work, but every run that uses
one emits a warning annotation, and they are **removed in v3**. Two steps
per repo.

**1. Rename the inputs** in `.github/workflows/agent.yml`:

```yaml
auto-review: true    # ->  ai-review-ai-merge: true
pre-preview: true    # ->  ai-review-human-merge: true
```

**2. Relabel open issues.** The pipeline never does this for you — it
tolerates the old labels but does not rewrite labels a human applied. Run
`scripts/ensure-issue-labels.sh` first so the new labels exist:

```bash
gh issue list --label ai-pre-preview --json number --jq '.[].number' \
  | xargs -I{} gh issue edit {} \
      --add-label ai-review-human-merge \
      --remove-label ai-pre-preview

gh issue list --label ai-auto-review --json number --jq '.[].number' \
  | xargs -I{} gh issue edit {} \
      --add-label ai-review-ai-merge \
      --remove-label ai-auto-review
```

The old labels are left in place; delete them yourself once no issue carries
one. Consumers still calling `claude-implement.yml` (the v1 shim) need no
change: its public inputs and outputs keep their v1 names.

### Migrating an existing repo's parked label

The parked label was `🧊 parked` before 2026-09-24. Azure DevOps rejects emoji in
tag names (`TF401407`), so it is now plain `parked` — see **ADR-016**. Rename it
**in place**; do **not** delete and re-create, which would silently unpark every
parked issue:

```bash
gh label edit '🧊 parked' --name 'parked' --repo <owner>/<repo>
```

Repos onboarded after that date get the new name from `ensure-issue-labels.sh`
and need nothing. If you cannot migrate yet, `export PARK_LABEL='🧊 parked'` keeps
`check-attempt-cap.sh` matching the old name.
