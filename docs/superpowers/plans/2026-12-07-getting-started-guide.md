# Getting-Started Guide Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give a new operator an entry path: a new `docs/GETTING-STARTED.md` plus a short `## Getting started` block near the top of `README.md`.

**Architecture:** Docs-only. The guide holds prerequisites, install, partials, a first-hour walkthrough and an owner-specific list; the README gets a reworded opening, a short pointer section before the diagram, and one note above the diagram. Repo-side onboarding detail stays in `docs/CONSUMER-SETUP.md` and is linked, not copied.

**Tech Stack:** Markdown; checked by `markdownlint-cli2` via pre-commit (`.markdownlint-cli2.yaml`).

**Spec:** `docs/superpowers/specs/2026-12-07-getting-started-guide-design.md`

## Global Constraints

- Docs-only: no edits under `setup/`, `commands/`, `scripts/`, `.github/`.
- The operator uses the repo as-is (`freaxnx01/agent-workflow`, consumers pin `@v2`). No fork instructions.
- Clone location is `~/repos/github/freaxnx01/public/agent-workflow` and is documented as **not changeable** (`REPO_DIR` is hardcoded in `setup/bootstrap.sh` and each `setup/link-*.sh`).
- Do not duplicate `docs/CONSUMER-SETUP.md`; link to its `## Onboarding checklist (operator quick-start)` section.
- Public repo: name no private hosts or repos beyond those the README already shows.
- Every command, path, flag and file the docs name must exist on `main`: grep for each before writing it.
- Lint a new file only after `git add` (pre-commit `--files` skips untracked files and passes falsely).

## Review Focus

1. A command named in the guide that does not exist, or has a different name: a reader copies it and it fails. Task 1 Step 4 greps every `/command` the guide names against `commands/`.
2. The bootstrap one-liner differs from the one in `setup/bootstrap.sh`'s header: Task 1 Step 4 diffs them.
3. A command listed as owner-only that also works on GitHub (e.g. `/new`, `/roadmap`, `/parked`, `/route` have GitHub sections): describe only their **Forgejo path** as owner-specific, never the whole command. Task 1 Step 2 states this.
4. Broken relative links between README, guide and CONSUMER-SETUP anchors: Task 2 Step 4 checks every link target exists.
5. README section order: `## Getting started` must sit between the intro block and `## Diagram`. Task 2 Step 4 asserts the order.

---

### Task 1: `docs/GETTING-STARTED.md`

**Files:**

- Create: `docs/GETTING-STARTED.md`

**Interfaces:**

- Produces: the file `docs/GETTING-STARTED.md` with these exact h2 headings, in order (Task 2 links to the file and to `#prerequisites` and `#owner-specific--skip-these`):
  `## Prerequisites`, `## Install`, `## Partials`, `## First hour`, `## Owner-specific — skip these`

- [ ] **Step 1: Write the failing check**

```bash
f=docs/GETTING-STARTED.md
test -f "$f" && [ "$(grep -E '^## ' "$f")" = "$(printf '%s\n' \
  '## Prerequisites' '## Install' '## Partials' '## First hour' \
  '## Owner-specific — skip these')" ] && echo PASS || echo FAIL
```

Expected now: `FAIL` (file missing).

- [ ] **Step 2: Write the guide**

Title `# Getting started`, one intro paragraph (who it's for: an operator using this repo as-is; goal: first pipeline draft PR in about an hour). Then:

- `## Prerequisites` — table with columns `Tool | Required | Why | Verify`. Rows:
  - Claude Code with a Max subscription — required — runs the console; `claude setup-token` mints the token `/agent-workflow-init` stores as the consumer repo secret — `claude --version`
  - `git` — required — `git --version`
  - `gh`, authenticated with write scope — required — every GitHub command and the onboarding script — `gh auth status`
  - `jq` — required — used by the scripts — `jq --version`
  - superpowers plugin — required — `/work`, `/enrich` and the default partials depend on it — `/plugin` lists it
  - `agent-skills` marketplace + `sync-ai-instructions` plugin — required for `/init-repo` — install with `/plugin marketplace add freaxnx01/agent-skills`, `/plugin install sync-ai-instructions@freax-agent-skills`, `/reload-plugins` — `/plugin` lists it
  - `bridge` (Go toolchain) — optional — `go version`
  - `tea` — optional, Forgejo only — `tea --version`
- `## Install` — the one-liner copied verbatim from the header of `setup/bootstrap.sh` (`curl -fsSL https://raw.githubusercontent.com/freaxnx01/agent-workflow/main/setup/bootstrap.sh | bash`); one line on what it does (clone, then link commands, hooks, skills, partials into `~/.claude/`); the clone location and that it cannot be changed (reason: hardcoded `REPO_DIR`); verify: start a new Claude Code session, `/commands` lists the console commands, `/memory` shows the imported partials; later refreshes: `/update-commands`.
- `## Partials` — defaults listed in `partials/defaults.txt` are always installed; every other `partials/*.md` is opt-in by naming it (one per line) in `~/.claude/agent-workflow-partials.conf`, then re-running the bootstrap or `/update-commands`.
- `## First hour` — numbered steps, one or two lines each: (1) in a fresh GitHub repo run `/init-repo` (or `/agent-workflow-init` when the repo already has its AI instructions) — link `CONSUMER-SETUP.md#onboarding-checklist-operator-quick-start` for what it wires and why; (2) `/new` to file an issue from notes; (3) `/enrich <n>`; (4) `/gh:implement <n>`; (5) review the draft PR the pipeline opens.
- `## Owner-specific — skip these` — table `Item | Why it doesn't apply`. Rows: the Forgejo paths of the forge-agnostic commands (`/new`, `/roadmap`, `/parked`, `/route` on a Forgejo remote) and `tea` — the owner's self-hosted Forgejo; `/factory-advisor` — reads the owner's local paths; homelab and private repos shown in the README diagram; self-hosted runner labels. Check each against `commands/<name>.md` before listing; drop or reword any row the source contradicts.

- [ ] **Step 3: Run the Step 1 check**

Expected: `PASS`.

- [ ] **Step 4: Verify names and lint**

```bash
f=docs/GETTING-STARTED.md
for c in $(grep -oE '`/[a-z][a-z:-]*' "$f" | tr -d '`/' | sort -u); do
  case "$c" in plugin|reload-plugins|memory|commands) continue;; esac
  p="commands/${c/://}.md"; test -f "$p" || echo "MISSING $p"
done
one='curl -fsSL https://raw.githubusercontent.com/freaxnx01/agent-workflow/main/setup/bootstrap.sh | bash'
grep -qF "$one" setup/bootstrap.sh && grep -qF "$one" "$f" && echo ONELINER-OK
git add "$f" && pre-commit run --files "$f"
```

Expected: no `MISSING` line (built-ins `/plugin`, `/reload-plugins`, `/memory` and `/commands` exempt; `/commands` also exists as `commands/commands.md`), `ONELINER-OK`, all pre-commit hooks `Passed`.

- [ ] **Step 5: Commit**

```bash
git add docs/GETTING-STARTED.md
git commit -m "docs(getting-started): add operator guide for new users"
```

### Task 2: README entry path

**Files:**

- Modify: `README.md` (opening paragraph, lines 1–5; new section before `## Diagram`; one line under `## Diagram`)

**Interfaces:**

- Consumes: `docs/GETTING-STARTED.md` and its anchors `#prerequisites`, `#owner-specific--skip-these` from Task 1.

- [ ] **Step 1: Write the failing check**

```bash
order=$(grep -nE '^## (Getting started|Diagram)$' README.md | cut -d: -f2 | tr '\n' '|')
[ "$order" = "## Getting started|## Diagram|" ] \
  && ! grep -q 'The personal Issue' README.md \
  && grep -q 'docs/GETTING-STARTED.md#owner-specific--skip-these' README.md \
  && echo PASS || echo FAIL
```

Expected now: `FAIL`.

- [ ] **Step 2: Reword the opening**

Replace "The personal Issue→PR pipeline, end to end:" with a sentence describing the factory itself (an Issue→PR pipeline that runs Claude Code in GitHub Actions, plus the operator console you drive it with). Keep the rest of the intro block and the links line.

- [ ] **Step 3: Add the section and the diagram note**

- New `## Getting started` directly after the intro's links line and before the `---` that precedes `## Diagram`: the bootstrap one-liner (same as Task 1), "start a new Claude Code session; `/commands` should list the console", and a link to `docs/GETTING-STARTED.md` for prerequisites, the first-hour walkthrough and what to skip.
- First line under `## Diagram`: the diagram shows the owner's full setup; components a new operator won't have are listed in [Owner-specific — skip these](docs/GETTING-STARTED.md#owner-specific--skip-these).
- Leave the existing "Refreshing" bootstrap block unchanged.

- [ ] **Step 4: Run the Step 1 check, links and lint**

```bash
# Step 1 check → PASS
grep -oE '\]\((docs/[^)#]+)' README.md | sed 's/](//' | sort -u | while read -r p; do test -e "$p" || echo "BROKEN $p"; done
pre-commit run --files README.md
```

Expected: `PASS`, no `BROKEN` line, pre-commit `Passed`. Also render the anchor names by hand: GitHub drops `—` and turns spaces into `-`, giving `owner-specific--skip-these`.

- [ ] **Step 5: Commit**

```bash
git add README.md
git commit -m "docs(readme): add getting-started entry point and reword opening"
```
