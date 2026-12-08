# Getting started

For a new operator setting up the factory on their own machine, using this repo
as-is (`freaxnx01/agent-workflow`; consumer repos pin the released `@v2` line).
Work through it in order and you should go from nothing installed to a first
pipeline draft PR on one of your own repos in about an hour. Parts of the
factory belong to the repo owner's private setup — those are listed at the end
under [Owner-specific — skip these](#owner-specific--skip-these), and you can
ignore every one of them.

## Prerequisites

Everything marked **required** must be in place before the first-hour
walkthrough below. Commands starting with `/` are run inside a Claude Code
session, not in a shell.

| Tool | Required | Why | Verify |
|---|---|---|---|
| Claude Code, on a Max subscription | Required | Runs the operator console. `claude setup-token` mints the OAuth token a consumer repo stores as the `CLAUDE_CODE_OAUTH_TOKEN` secret, which is what the CI pipeline authenticates with. | `claude --version` |
| `git` | Required | The bootstrap clones this repo; every command works against a checkout. | `git --version` |
| `gh`, authenticated with write scope | Required | Every GitHub-side console command and [`scripts/onboard-consumer.sh`](../scripts/onboard-consumer.sh) call it. | `gh auth status` |
| `jq` | Required | The console scripts and the onboarding script parse GitHub JSON with it. | `jq --version` |
| `superpowers` plugin | Required | `/work`, `/enrich`, `/enrich-phased`, `/pickup`, `/handoff`, `/wt:finish` and the default [`subagent-driven-default`](../partials/subagent-driven-default.md) partial all invoke `superpowers:*` skills. | `/plugin` lists it |
| `agent-skills` marketplace + the `sync-ai-instructions` plugin | Required for `/init-repo` | Step 1 of `/init-repo` invokes the `sync-ai-instructions` skill, which is published from a separate repo and is **not** installed by this one. | `/plugin` lists it |
| `bridge` (Go toolchain) | Optional | The owner's MCP forge abstraction and WebUI. No console command in this repo depends on it. | `go version` |
| `tea` | Optional — Forgejo only | [`scripts/lib/detect-forge.sh`](../scripts/lib/detect-forge.sh) uses `tea logins list` to recognise a Forgejo host. Not needed on GitHub. | `tea --version` |

Install the `agent-skills` plugin once, from inside Claude Code:

```text
/plugin marketplace add freaxnx01/agent-skills
/plugin install sync-ai-instructions@freax-agent-skills
/reload-plugins
```

## Install

One line on a new machine:

```bash
curl -fsSL https://raw.githubusercontent.com/freaxnx01/agent-workflow/main/setup/bootstrap.sh | bash
```

[`setup/bootstrap.sh`](../setup/bootstrap.sh) clones (or pulls) this repo and
then runs four link steps in order: the slash commands into `~/.claude/commands/`,
the `handoff-resume` hook into `~/.claude/hooks/` (wiring it into
`~/.claude/settings.json`, which it backs up first), the user-level skills into
`~/.claude/skills/`, and the CLAUDE.md partials as `@`-imports in
`~/.claude/CLAUDE.md`. It is idempotent — re-running it is how you update a
machine.

**Clone location — fixed.** The checkout always lands at
`~/repos/github/freaxnx01/public/agent-workflow`. This is not configurable from
the bootstrap: `REPO_DIR` is hardcoded in `setup/bootstrap.sh` and in
`setup/link-hooks.sh`, `setup/link-skills.sh` and `setup/link-partials.sh`. Only
`setup/link-commands.sh` honours a `REPO_DIR` environment variable, and the
bootstrap never passes one — so moving the checkout means editing the scripts.

**Verify.** Start a *new* Claude Code session (an open one won't pick up the
install), then:

- `/commands` — lists the console's commands
- `/memory` — shows the partials imported into `~/.claude/CLAUDE.md`

**Later refreshes.** Run `/update-commands`, a thin wrapper around the same
bootstrap that reports what changed. Note that `git pull` in the checkout does
**not** update your installed commands — the installer copies rather than
symlinks, so it has to run again.

## Partials

Partials are CLAUDE.md fragments installed machine-wide, so they apply in every
repo you work in. They come in two groups:

- **Defaults** — the names listed in [`partials/defaults.txt`](../partials/defaults.txt)
  are installed on every machine, no configuration needed.
- **Opt-in** — every other `partials/*.md` loads only where you ask for it. Name
  it, one per line (the `.md` suffix optional, `#` starts a comment), in
  `~/.claude/agent-workflow-partials.conf`, then re-run the bootstrap or
  `/update-commands`.

A partial added to the directory later is opt-in until it is listed in
`defaults.txt`. See [`partials/README.md`](../partials/README.md#opting-in) for
the conf-file format and verification steps.

## First hour

Pick one GitHub repo of your own to onboard — ideally a throwaway, so a bad
first run costs nothing.

1. **Onboard the repo.** In its working directory run `/init-repo <stack>`,
   which syncs the AI agent instructions and then onboards the repo onto the
   pipeline. If the repo already has its `CLAUDE.md` and `.ai/` in place, run
   `/agent-workflow-init` instead — that is just the second half. Either way
   this sets the `CLAUDE_CODE_OAUTH_TOKEN` secret, creates the labels, flips the
   Actions "create/approve PRs" setting and commits the ~15-line consumer stub.
   What each of those steps does, and why, is in
   [`docs/CONSUMER-SETUP.md` → Onboarding checklist (operator quick-start)](CONSUMER-SETUP.md#onboarding-checklist-operator-quick-start)
   — read that rather than a copy here.
   *Without Passbolt:* `/agent-workflow-init` resolves the token from the
   owner's Passbolt vault. If you don't have one, run the script directly and
   pipe the token in yourself:
   `bash ~/repos/github/freaxnx01/public/agent-workflow/scripts/onboard-consumer.sh -R <owner>/<repo> --secret-stdin`.
2. **File an issue.** `/new <notes describing the issue>` turns rough notes into
   an issue labelled `needs-enrichment`.
3. **Enrich it.** `/enrich <n>` brainstorms a spec and writes an implementation
   plan into the issue body, so the agent has something concrete to build.
4. **Dispatch it.** `/gh:implement <n>` validates that the issue is ready and
   labels it `ai-implement`, which is what the CI pipeline watches.
5. **Review the draft PR.** The pipeline opens one against your default branch.
   Read the run-report comment on the issue, check the diff against the plan's
   tasks, then merge it yourself — the first run is a smoke test, not something
   to auto-merge.

Auto-review and auto-merge, issue chaining, the OpenCode/OpenRouter backend and
the credit alarm are all opt-in layers on top. Add them once the plain path
works; each has its own section in [`docs/CONSUMER-SETUP.md`](CONSUMER-SETUP.md).

## Owner-specific — skip these

These exist for the repo owner's own environment. Nothing below is needed to run
the factory on GitHub.

| Item | Why it doesn't apply |
|---|---|
| The **Forgejo** and **Azure DevOps** sections of `/new`, `/enrich`, `/issues`, `/prs`, `/triage`, `/queue`, `/route`, `/roadmap`, `/parked`, `/milestone`, `/done`, `/work` | These commands are forge-agnostic: they call `detect_forge` first and run the matching section. On a GitHub remote the GitHub section runs and the others never do. The commands themselves are *not* owner-specific — only those branches are. |
| `tea` | The CLI for the owner's self-hosted Forgejo. Only `detect_forge` and the Forgejo branches above use it. |
| `/factory-advisor` | Reads `docs/ADVISOR-PROMPT.md` and `docs/FACTORY-MAP.md` from a checkout at the fixed path, and works a standing agenda of issues in `freaxnx01/agent-workflow`. It advises on the owner's factory, not yours. |
| Homelab components in the README diagram — `agent-dev-lxc`, `agent-memory`, `config`, `locutus` | The owner's self-hosted runtime (an LXC container, a pgvector/mem0 memory service, shell provisioning, a Telegram bot). The console and the CI pipeline work without any of them. |
| The owner's other repos in the README diagram — `flowhub`, `ideas-lab`, `claude-code-plugins`, `llmeter`, the output fleet and the test targets | Issue intake, an idea inbox, a private plugin marketplace, cost tracking, and the projects the factory produces. None of them is part of the pipeline you are installing. |
| `bridge` | The owner's forge-abstraction MCP server, REST core, WebUI and TUI. Useful, but no command here requires it. |
| Self-hosted runner labels (`runner-labels`, `gate-runner-labels`) | Leave them at the default `'["ubuntu-latest"]'`. A self-hosted runner must **never** be attached to a public repo — fork-PR attack surface, non-negotiable per [`docs/DESIGN.md`](DESIGN.md). |
| Passbolt lookups in `/agent-workflow-init` | The owner's secrets manager. Use `--secret-stdin` on `onboard-consumer.sh` instead, as in step 1 above. |
| `docs/AZDO-*.md` | Runbooks for the Azure DevOps port of the pipeline, for the owner's work environment. |

---

Next: [`docs/CONSUMER-SETUP.md`](CONSUMER-SETUP.md) for the full consumer
reference, [`commands/README.md`](../commands/README.md) for the command list,
[`docs/DESIGN.md`](DESIGN.md) and [`docs/DECISIONS.md`](DECISIONS.md) for why the
factory is shaped the way it is.
