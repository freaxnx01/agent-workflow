# Getting-started guide for new operators — design (#745)

## Intent

A second operator is about to use the factory. Today the README explains the
architecture but gives a newcomer no entry path: no machine prerequisites, the
bootstrap one-liner sits ~250 lines down inside "Slash commands — where they
come from", and nothing says which parts are the owner's private setup. Success:
a new operator gets from "nothing installed" to a first pipeline draft PR on
their own repo in about an hour, without asking the owner, and can tell which
components to ignore.

## Decisions (made with the owner, 2026-12-07)

- **Placement — hybrid.** A short `## Getting started` block near the top of
  `README.md` (bootstrap line, how to verify, link), and the full guide in a new
  `docs/GETTING-STARTED.md`.
- **Operator model — use as-is.** The new operator runs `bootstrap.sh` against
  `freaxnx01/agent-workflow` and pins consumer repos to
  `freaxnx01/agent-workflow/...@v2`. No fork path is documented.

## Approaches considered

| Approach | Trade-off | Outcome |
|---|---|---|
| Hybrid: short README block + `docs/GETTING-STARTED.md` | Visible on the GitHub landing page, README barely grows, full guide linkable on its own | **Chosen** |
| Everything in the README | One page, but +80–100 lines in front of / around the diagram | Rejected |
| Separate doc only, one link line | Smallest README diff, but the entry path stays easy to miss on GitHub | Rejected |

## Goals

1. `README.md`
   - Opening sentence describes the factory (an Issue→PR pipeline plus its
     operator console), not "the personal" pipeline.
   - New `## Getting started` section directly after the intro block (before
     `## Diagram`): the one-line `curl … bootstrap.sh | bash`, the verify step
     (new session → `/commands` lists the console, `/memory` shows the
     imported partials), and a link to `docs/GETTING-STARTED.md`.
   - One line above the diagram: it shows the owner's full setup; components
     a new operator won't have (homelab, Forgejo, private repos) are listed in
     the guide's owner-specific section.
   - The existing "Refreshing" bootstrap block stays where it is (it documents
     refresh, not first install).
2. `docs/GETTING-STARTED.md`, sections in this order:
   1. **Prerequisites** — table: tool · required/optional · why · verify
      command. Required: Claude Code with a Max subscription (`claude
      --version`; `claude setup-token` mints the token `/agent-workflow-init`
      stores as the consumer secret), `git`, `gh` authenticated with write
      scope (`gh auth status`), `jq` (`jq --version`), the superpowers plugin
      (`/work`, `/enrich` and the default partials depend on it), the
      `agent-skills` marketplace (`/plugin marketplace add
      freaxnx01/agent-skills`, `/plugin install
      sync-ai-instructions@freax-agent-skills` — needed by `/init-repo`).
      Optional: `bridge` (Go toolchain), `tea` (Forgejo only).
   2. **Install** — the bootstrap one-liner, what it does (clone + four link
      steps), the **fixed clone location**
      `~/repos/github/freaxnx01/public/agent-workflow` and that it **cannot be
      changed** (`REPO_DIR` is hardcoded in `setup/bootstrap.sh` and every
      `setup/link-*.sh`), how to verify, and `/update-commands` for later
      refreshes.
   3. **Partials** — defaults from `partials/defaults.txt` are always
      installed; every other partial is opt-in via
      `~/.claude/agent-workflow-partials.conf` (one name per line).
   4. **First hour walkthrough** — a fresh repo → `/init-repo` (or
      `/agent-workflow-init` if the repo already has its instructions) →
      `/new` → `/enrich <n>` → `/gh:implement <n>` → review the draft PR.
      Each step one or two lines; the repo-side detail is a link to
      `docs/CONSUMER-SETUP.md` §"Onboarding checklist", not a copy.
   5. **Owner-specific — skip these** — table of what applies only to the
      owner: Forgejo commands/paths (`/roadmap`, `/parked`, `/route`, `/new`
      on a Forgejo remote, `tea`), `/factory-advisor` (local paths), homelab
      components and private repos in the diagram, self-hosted runner labels.
      The implementer verifies each listed command against its source in
      `commands/` before listing it.

## Non-goals

- No behaviour change: no edits under `setup/`, `commands/`, `scripts/`,
  workflows. Making the clone path configurable is a separate issue.
- No fork guide.
- No duplication of `docs/CONSUMER-SETUP.md`; link to it.
- The partials split itself (#749, merged) is not redone, only documented.

## Constraints

- Public repo: no names of private hosts or work repos beyond what the README
  already shows.
- Markdown must pass the repo's existing markdownlint/pre-commit checks.
- Every command, path and flag the guide names must exist on `main` at
  implementation time (grep each one).

## Left to the builder

Exact wording, table formatting, and which owner-specific commands make the
final list after checking `commands/`.
