# Partials: factory defaults vs. opt-in — design (#746)

## Intent

A second operator is starting to use the factory. `setup/link-partials.sh` currently
`@`-imports **every** `partials/*.md` into the user's global `~/.claude/CLAUDE.md`, so
running the bootstrap also installs one person's writing preferences (German
correspondence, mail style, answer layout, checklist format) into every Claude Code
session on the new operator's machine. Split the partials so the bootstrap installs only
the factory conventions, and personal ones load only where someone asks for them.

## Goals

- Fresh install → the five factory defaults only.
- An operator opts in to more partials with a local list file that survives every
  `bootstrap.sh` / `/update-commands` refresh without flags.
- Machines that already have all nine partials keep them after the upgrade, without a
  manual step.
- A partial added to the repo later is opt-in unless deliberately made a default.

## Non-goals

- Opting **out** of a default partial.
- Changing any partial's content.
- Per-project (repo-level) partials.
- Moving the clone location or the `@~/repos/github/freaxnx01/public/agent-workflow/partials/` import path.

## Anti-goals

- A machine silently losing partials it used yesterday.
- A typo in the list file being ignored.
- Hand-maintained `@`-lines becoming a second opt-in route (the installer keeps sweeping them).

## Decisions (maintainer)

| Group | Partials |
|---|---|
| **Default** | `decision-interview`, `scope-boundary`, `skill-authoring`, `subagent-driven-default`, `temp-files` |
| **Opt-in** | `email-style`, `german-correspondence`, `response-formatting`, `task-checklist` |

- **Opt-in mechanism:** `~/.claude/agent-workflow-partials.conf`, read on every install.
- **Classification:** an in-repo manifest, `partials/defaults.txt` (chosen over a
  `partials/optional/` subfolder).
- **Migration:** auto-seed the list file once (chosen over a manual per-machine step).

## Approaches considered

1. **Manifest `partials/defaults.txt` — chosen.** Files stay in place, so no import path
   and no doc link changes. Anything not listed is opt-in, which is exactly the "new
   means opt-in" rule.
2. **Subfolder `partials/optional/`.** The tree shows the classification, but a new file
   dropped into `partials/` would become a default (the opposite of the rule), and the
   opt-in files' paths and links would change.
3. **Front matter in each partial.** Rejected: partials are `@`-imported verbatim, so
   front matter would land in every session's context as text.

## Design

### Repo side

- `partials/defaults.txt`: one partial name per line (`name` or `name.md`), `#` comments
  and blank lines allowed. Lists the five defaults.
- Opt-in set = every `partials/*.md` except `README.md` whose name is not in `defaults.txt`.

### User side: `~/.claude/agent-workflow-partials.conf`

- Same format as the manifest: one opt-in partial name per line, `.md` optional,
  `#` comments, blank lines.
- **Missing file → defaults only.**
- A listed name that is not an existing partial → **exit 1, naming it**, before
  `CLAUDE.md` is touched.
- A listed name that is already a default → accepted, no effect.

### Installer (`setup/link-partials.sh`)

1. Read `defaults.txt`. Fail (exit 1, naming it) if it is missing or empty, or if it
   names a file that doesn't exist in `partials/`. This replaces today's
   "no partials found" guard as the hard-fail path.
2. **Auto-seed (one-time migration).** Applies only when the conf file does not exist.
   If the existing managed block in `CLAUDE.md` (current marker or the legacy one) already
   imports any opt-in partial:
   - write the conf with exactly those names, sorted, under a header comment saying
     it was auto-generated from the previous install;
   - print a notice naming the file and the partials it kept.

   With no block, or a block holding defaults only, nothing is written. The installer
   never overwrites an existing conf file.
3. Selected set = defaults ∪ conf entries, sorted by name. That keeps the block
   deterministic and the run byte-idempotent, as today.
4. The rest is unchanged: strip the old block, the legacy block and stray `@`-lines,
   then append the new block.

Order matters: seeding (step 2) runs before the old block is stripped, because it
reads that block.

### Docs

- `partials/README.md`: add a Group column (Default / Opt-in) to the table and an
  "Opting in" section with the conf format. Replace the sentence "any `*.md` dropped
  here is imported automatically" with the new rule: a new file is opt-in until it is
  listed in `defaults.txt`.
- `README.md` partials table: mark each row default or opt-in, and link the opt-in section.
- `CHANGELOG.md` `[Unreleased]`: a `Changed` entry. Fresh installs now get defaults only,
  and existing machines are auto-migrated.

### Tests (Layer 1, in the existing `setup/link-partials.sh` section of `tests/run-script-tests.sh`)

- Fresh `HOME` → block has exactly the five defaults; no opt-in partial; no conf
  written. This updates the existing cases that assert `task-checklist.md` is installed.
- Conf with `german-correspondence` (with and without `.md`, plus a comment and a blank
  line) → defaults + that one.
- Conf with an unknown name → exit 1, the name in stderr, `CLAUDE.md` unchanged.
- Auto-seed: an existing block with all nine → conf created with the four opt-ins, the
  block still has all nine, and the notice is printed.
- Auto-seed skipped when the conf already exists (its content wins, even if it lists fewer).
- Idempotency with a conf present: two runs, byte-identical.
- Missing or empty `defaults.txt` → exit 1.
- The bootstrap case that asserts `task-checklist.md` is updated to assert a default instead.

## Consequences

- The new operator's sessions lose `response-formatting` and `task-checklist`, which
  changes how answers are laid out. That's intended; they can opt in.
- The maintainer's machines keep their nine partials through the auto-seed, each on
  its first run of the new installer. A machine that is wiped and re-bootstrapped gets
  defaults only, unless its conf file is restored.
- `decision-interview.md` mentions `task-checklist.md` as its companion. That mention
  stays, and it reads fine when the companion isn't loaded.

## Left to the builder

- Helper function names and how the name parsing is factored, within the stack's bash
  conventions (`set -euo pipefail`, quoted expansions, `mktemp` + `trap`).
- The exact notice wording.
