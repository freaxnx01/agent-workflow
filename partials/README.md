# Claude Code shared partials

Importable fragments for your **user-level** `CLAUDE.md` (the global one, not a
project's). Keeping them here means every machine version-controls the same rules
and picks up changes with a `git pull`.

| File | Group | What it does |
|------|-------|--------------|
| [`task-checklist.md`](task-checklist.md) | Opt-in | Makes Claude present action items it hands back to you as bare `[ ]` (no dash) numbered Markdown checkboxes. |
| [`skill-authoring.md`](skill-authoring.md) | Default | When creating or editing a skill, makes it **self-improving** — appends a "fix blockers and update yourself" instruction to the skill body (plus the don't-be-prescriptive / mention-tools rules). |
| [`subagent-driven-default.md`](subagent-driven-default.md) | Default | Makes Claude execute approved implementation plans with `superpowers:subagent-driven-development` **by default** (unless told otherwise) — except issue-based plans in agent-workflow-enabled repos, which dispatch via the issue body + `ai-implement` label (`/gh:implement`) instead. Pairs with the [`/subagent-driven`](https://github.com/freaxnx01/agent-workflow/blob/main/commands/subagent-driven.md) command for explicit re-assertion. |
| [`scope-boundary.md`](scope-boundary.md) | Default | Keeps sessions from drifting: state scope up front, treat incidental findings as discoveries to capture (not auto-tasks), ask before expanding scope, and cap open threads at two. |
| [`response-formatting.md`](response-formatting.md) | Opt-in | Layout rules for answers: bold key terms, open with a `TL;DR:` line past two sentences and repeat it as the closing line once the answer is long enough to scroll, turn comma-separated runs into one-per-line bullets, and blank-line-separate list items. |
| [`german-correspondence.md`](german-correspondence.md) | Opt-in | German writing conventions: capitalize the address pronouns (`Du`/`Dir`/`Dein…`, `Ihr`/`Euch`/`Euer…`) except in quoted foreign text, and always write real umlauts (`ä ö ü`) rather than `ae oe ue`. Explains why a companion "named HTML entities for Outlook" rule is the same rule encoded for Word, not an exception. |
| [`email-style.md`](email-style.md) | Opt-in | Mail drafts open with a `TL;DR:` block carrying the actual conclusion, then stay short — the mail holds the conclusion and the asks, not the derivation; detail is held back (no offer line), not pasted in. |
| [`temp-files.md`](temp-files.md) | Default | Throwaway files go in the session scratchpad or the OS temp dir, not a hand-picked fixed folder like `C:\Temp`; a shared folder only when another identity (app pool, service, elevated process) must read it, in a per-task subfolder; clean up before finishing. |
| [`decision-interview.md`](decision-interview.md) | Default | Decisions Claude needs from you are asked as a structured interview (`AskUserQuestion`) with concrete options and the recommendation marked — never left as open questions buried in the answer. Action items stay with `task-checklist.md`. |
| [`gh-token-handover.md`](gh-token-handover.md) | Opt-in | When a session needs a new or renewed GitHub token, it prints one `/gh-token …` line for the `gh-token` skill in the Claude desktop app instead of a click guide, and waits for „Token liegt". |

> `README.md` (this file) is **not** `@`-imported — the installer skips it. A new
> `*.md` dropped into this directory is **opt-in** until it is listed in
> [`defaults.txt`](defaults.txt).
>
> Looking for **slash commands** (`/loose-ends`, `/clear-check`, `/handoff`,
> `/pickup`, `/subagent-driven`)? As of 2026-07-21 every command lives in
> [agent-workflow](https://github.com/freaxnx01/agent-workflow)`/commands/`,
> installed as copies by this repo's bootstrap — not `@`-imported. The
> `handoff-resume` hook moved with them.

## Opting in

The **Default** partials above are listed in [`defaults.txt`](defaults.txt) and are
installed on every machine. The **Opt-in** ones are personal preferences, so they
load only where you ask for them — name them in

```text
~/.claude/agent-workflow-partials.conf
```

one per line. The `.md` suffix is optional, `#` starts a comment, and blank lines
and surrounding whitespace are ignored:

```text
# ~/.claude/agent-workflow-partials.conf
german-correspondence
email-style
```

The installer reads that file on every run, so `bootstrap.sh` and
`/update-commands` keep your selection without any flags. No file means defaults
only; a name that isn't a partial fails the install and is printed, rather than
being skipped silently. There is no way to opt **out** of a default.

Hand-written `@`-lines are not a second route in — the installer sweeps them into
its managed block on every run, so the conf file is the only durable selection.

On a machine that already imported the opt-in partials before this file existed,
the first run writes the conf for you, from the partials its managed block
already lists, and prints what it kept. So an upgrade keeps the set you had.
Edit the file afterwards like any other. An existing conf is never overwritten.

## Setup in a new environment

### Recommended — one command

The repo ships an idempotent setup script that clones (or pulls) the repo at the
canonical path AND maintains an `@`-includes marker block in `~/.claude/CLAUDE.md`:

```bash
curl -fsSL https://raw.githubusercontent.com/freaxnx01/agent-workflow/main/setup/bootstrap.sh | bash
```

(Or, if you've already cloned the repo, run
`~/repos/github/freaxnx01/public/agent-workflow/setup/link-partials.sh`.)

It's safe to re-run anytime — same script keeps existing machines current after
a `git pull` in this repo. It also **migrates** any free-floating `@`-include
lines for the managed partials into a single marker-bracketed block, so the file
stays tidy.

### Manual (if you prefer)

1. **Clone this repo** (if not already present) somewhere stable, e.g. under your
   home dir so `~` resolves to it:

   ```bash
   git clone https://github.com/freaxnx01/agent-workflow.git ~/repos/github/freaxnx01/public/agent-workflow
   ```

2. **Find your user-level CLAUDE.md** — it lives at `~/.claude/CLAUDE.md`
   (Windows: `%USERPROFILE%\.claude\CLAUDE.md`). Create it if it doesn't exist.

3. **Add an `@` import line** pointing at the partial. The path must resolve in
   *this* environment — `~` expands to the home dir on both WSL2/Linux and Windows:

   ```text
   @~/repos/github/freaxnx01/public/agent-workflow/partials/task-checklist.md
   ```

   If you cloned the repo somewhere else, use that absolute path instead
   (e.g. `@C:\Develop\Repos\agent-workflow\partials\task-checklist.md` on native Windows).

   > Imports can sit anywhere in the file. Placing it near the top keeps it obvious.

## Verify it loaded

- Start a **new** Claude Code session and run `/memory`. The imported file should
  appear as a nested entry under your user `CLAUDE.md`. If it doesn't, the import
  path didn't resolve — fix the path in step 3.

## Verify the behavior

- Ask something that makes Claude hand you action items, e.g.
  *"What do I need to do to deploy this?"* — the steps should come back as `- [ ]`
  checkboxes, **unprompted**.
- Negative check: a pure-information question (*"How does OAuth work?"*) should
  **not** force checkboxes — the rule is scoped to action items, not all output.

If `/memory` shows the file but checkboxes don't appear, it's a model-adherence
gap, not a setup problem — strengthen the wording in `task-checklist.md`.
