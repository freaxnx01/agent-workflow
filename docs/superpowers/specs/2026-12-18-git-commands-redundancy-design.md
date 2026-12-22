# `/git-sync` vs `/commit` + `/push` — redundancy check (#201)

Status: **approved (headless quick `/enrich`, 2026-12-18)**. Small change, short design.

Issue: [freaxnx01/agent-workflow#201](https://github.com/freaxnx01/agent-workflow/issues/201)

## Question

Is `/git-sync` just `/commit` + `/push` combined, which would make one of the three
project-scoped commands redundant?

## Finding: no. The three commands cover opposite directions

| Command | Direction | What it does | Source |
|---|---|---|---|
| `/git-sync` | **inbound** (remote → local) | `git fetch -p`, ahead/behind count, `git pull --ff-only` when behind and clean; stops on dirty or diverged | `.claude/commands/git-sync.md` Steps 1–3 |
| `/commit` | local | stages and commits with a Conventional Commits message | `.claude/commands/commit.md` |
| `/push` | **outbound** (local → remote) | shows the unpushed commits, then `git push` | `.claude/commands/push.md` |

- `/git-sync` never commits and never pushes. Its Rules say "Never push", and when
  the branch is only ahead it refers the user to `/push` (`git-sync.md`, Step 3 and
  Rules).
- `/commit` ends with "Never push — use `/push` for that". `/push` suggests `/commit`
  when the tree is dirty.
- The overlap is limited to read-only inspection: each command runs `git status`.

The issue's condition ("if so, consolidate") does not hold, so all three commands stay.

## Why it looked redundant

1. The project docs still describe this repo's project-scoped commands as only
   "commit, push":
   - `README.md:261`
   - `commands/README.md:10`
   - the `setup/link-commands.sh:6` header comment

   `/git-sync` was added later, in eb13d27 (2026-07-24), and none of these were updated.
2. None of the three files has `description:` front-matter, so the `/` menu shows the
   bare H1: "Git Sync — Slash Command". That says nothing about direction.

## Goals

- Record the finding (this spec).
- Make the docs name all three project-scoped commands and state the inbound/outbound
  split.
- Give `/git-sync` a `description:` that states it only pulls.

## Non-goals and anti-goals

- **No removal, rename or merge of any command.** That would change public command
  names other people and skills rely on. It is a one-way door, and the finding does
  not call for it.
- **No edit to `commit.md` or `push.md`.** They are delivered by `ai-instructions`
  through `/sync-ai-instructions` (`README.md:151`, `README.md:244-247`). A local
  edit would be overwritten on the next sync. Their descriptions belong upstream.
- **No edit to ADR-005** (`docs/DECISIONS.md:837`). An ADR records the state at the
  time it was decided, so it is not rewritten.
- No new test runner. The change is a few doc sentences.

## Approaches

1. **Keep all three and fix the docs plus the `/git-sync` description** (chosen). It
   fixes the cause of the confusion and changes no behaviour.
2. **Make `/git-sync` the single entry point** (fetch, commit, push). Rejected. It
   would merge a safe inbound check with an outbound write that needs confirmation,
   which is the reverse of `/git-sync`'s "never push" rule. It is also a public-name
   change.
3. **Answer on the issue and close it with no change.** Rejected. The stale docs that
   caused the question would stay as they are.

## Design

- Add front-matter to `.claude/commands/git-sync.md`. Keep the body byte-identical:

  ```yaml
  ---
  description: Bring the local clone up to date with its remote (fetch + fast-forward pull only) — never commits or pushes
  ---
  ```

- `README.md` §4: name `/commit`, `/push` and `/git-sync`, and add one sentence on the
  split: `/git-sync` pulls in, `/commit` + `/push` send out, so none replaces another.
  Make clear that `ai-instructions` ships only `/commit` and `/push`, not `/git-sync`.
- `commands/README.md:10`: list `commit`, `push`, `git-sync`.
- `setup/link-commands.sh:6`: comment lists `commit, push, git-sync`. This is a
  comment-only change, so shellcheck is unaffected.

## Left to the builder

The exact wording of the README sentence.
