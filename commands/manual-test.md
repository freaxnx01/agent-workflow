---
description: Show a manual-test checklist of user-facing changes on main since your last bookmark, or advance the bookmark once you are done testing
argument-hint: [done]
---

Track what still needs manual testing on `main`, using a personal, local-only
bookmark. Two forms:

- `/manual-test` (no argument) — show what changed since the bookmark.
- `/manual-test done` — advance the bookmark to `origin/main`'s current HEAD,
  once you have verified everything the checklist listed.

Verb: $ARGUMENTS

## Bookmark file

The bookmark lives at `.claude/manual-test-bookmark.md` in **this repo** (the
repo the command is run from) and is **local-only — never commit it**. Two
lines:

```text
commit: <full 40-char sha>
date: <ISO 8601 timestamp>
```

Whenever you write it, make sure the path is gitignored — the single line
`.claude/manual-test-bookmark.md`, never the whole `.claude/` directory, since
other files under it (handoff files) are committed on purpose:

```bash
path='.claude/manual-test-bookmark.md'
if ! git check-ignore -q "$path"; then
  if [[ -s .gitignore ]] && [[ -n "$(tail -c1 .gitignore)" ]]; then
    printf '\n' >> .gitignore
  fi
  printf '%s\n' "$path" >> .gitignore
fi
```

## Both verbs start here

1. **Resolve the repo root** and work from it, so the bookmark and `.gitignore`
   land at the top level even when invoked from a subdirectory:

   ```bash
   git rev-parse --show-toplevel
   ```

   If this fails (exit 128), say the current directory is not a git repo and
   stop. Otherwise `cd` to the printed path for everything below.

2. **Refresh `main`** and confirm it exists:

   ```bash
   GIT_TERMINAL_PROMPT=0 git -c credential.helper= fetch -p origin main
   git rev-parse --verify --quiet refs/remotes/origin/main
   ```

   If the fetch fails or `origin/main` does not resolve, say this repo has no
   `main` branch on `origin` and stop. Do not fall back to the checked-out
   branch or any other branch — this command is `main`-specific by design.

## If `$ARGUMENTS` is `done`

1. Write the bookmark:

   ```bash
   mkdir -p .claude
   {
     printf 'commit: %s\n' "$(git rev-parse origin/main)"
     printf 'date: %s\n' "$(date -Iseconds)"
   } > .claude/manual-test-bookmark.md
   ```

2. Ensure the `.gitignore` entry exists (snippet above).

3. Print: `Bookmark advanced to <short-hash> (<date>). Future /manual-test runs
   will show changes after this point.`

Stop here — do not also show the checklist in the same invocation.

## Otherwise (bare `/manual-test`)

1. **Read the bookmark.** If `.claude/manual-test-bookmark.md` does not exist,
   print:

   > No bookmark set yet — run `/manual-test done` to set today's `main` HEAD
   > as your baseline, then `/manual-test` will show what changes going
   > forward.

   and stop. Do not guess a fallback window (e.g. "last N commits") — an unset
   bookmark has no principled starting point.

2. **Validate the bookmark is still reachable:**

   ```bash
   git merge-base --is-ancestor <bookmark-hash> origin/main
   ```

   Any non-zero exit means the bookmark is unusable: exit 1 for a commit that
   is not an ancestor of `origin/main`, exit 128 for a sha that is not in this
   repo at all. `main` is protected against force-push, so in practice the file
   is stale or hand-edited. Print a warning that the bookmark is no longer
   valid, suggest `/manual-test done` to reset it, and stop — do not attempt
   the diff in step 3 against an unreachable commit.

3. **Collect commits since the bookmark, excluding merges:**

   ```bash
   git log <bookmark-hash>..origin/main --no-merges --pretty=format:'%H%x09%s'
   ```

   Output is tab-separated `<full-sha><TAB><subject>` pairs, newest first. If
   it is empty, print:

   > No changes since last test (`<short-hash>`, `<date>`) — nothing to verify.

   and stop, without printing any group headers.

4. **Parse each subject** as Conventional Commits: `type(scope): summary` or
   `type: summary`. A subject matching neither is kept verbatim and grouped
   under `other`.

5. **Filter.** Drop commits whose `type` is `chore`, `docs`, `ci`, `test` or
   `refactor` — the types that never bump a version in this project's SemVer
   mapping, so they carry no user-facing behaviour to test. Count the drops.
   Keep `feat`, `fix`, `perf` and unparsed subjects.

6. **Group** the kept commits by `scope`, falling back to `type` when there is
   no scope and to `other` when neither parsed. Sort groups alphabetically.
   Within a group, sort oldest-first — that is the reverse of the `git log`
   order above.

7. **Render and print:**

   ```markdown
   ## Manual test checklist — since <short-hash> (<bookmark-date>)

   ### <scope-1>
   - [ ] <summary> (<type>, <short-hash>)
   - [ ] <summary> (<type>, <short-hash>)

   ### <scope-2>
   - [ ] <summary> (<type>, <short-hash>)

   _Skipped <N> non-user-facing commits (chore/docs/ci/refactor/test)._

   Run `/manual-test done` once you've verified all of the above.
   ```

   Omit the "Skipped" line entirely when `N` is 0. An unparsed subject has no
   type, so its item ends with just the short hash: `- [ ] <subject> (<short-hash>)`.

## Rules

- Never advance the bookmark implicitly — only `/manual-test done` writes it.
- Never call `gh`/`fj` or any network API beyond the `git fetch` above. Commit
  subjects are the whole input; no issue or PR enrichment, no diff analysis.
- Never commit the bookmark file.

---

If you run into blockers, find a solution and update this skill for the future.
