# migrate-consumers: keep the stub's trailing newline (#463)

## Intent

`scripts/migrate-consumers.sh` claims to touch **only** the key token it
rewrites. A `--rename-flow` or `--to` run must write back a stub that is
byte-identical to the original everywhere except the lines it meant to change.
That includes whether the file ends in a newline.

## What actually happens (measured, corrects the issue text)

The issue says the awk `print` **adds** a trailing newline to files that lack
one, in 2 of 40 repos. The PR diffs show the opposite, and in all 40.

- In freaxnx01/flowhub#139 and freaxnx01/game-tschau-sepp#43, the
  `\ No newline at end of file` marker sits under the `+` line. The original
  ended in a newline and the migrated file does not.
- flowhub's `agent.yml` at the PR's base commit ends in `\n`. Today it ends
  in `5`, the last character of `claude-timeout-minutes: 55`.
- All 40 merged "rename deprecated flow inputs" PRs carry the marker. In 38 of
  them the renamed key sat close enough to the last line that the two hunks
  merged, so the change was not visible as a separate hunk.

Cause, in `scripts/migrate-consumers.sh`:

- `:610`: `content="$(printf '%s' "$blob" | base64 -d)"`. Command substitution
  drops **every** trailing newline.
- `:639` and `:642`: `new="$(… | rewrite_pin …)"` and
  `new="$(… | rewrite_flow)"` strip them again. awk's `print` does add the
  newline back, but the substitution throws it away, so awk is not the cause.
- `:672`: `put_stub "$repo" "$sha" "$new" "$msg"` writes `$new` with
  `printf '%s'`, so the file goes out without a trailing newline.

The `--to` path (`rewrite_pin`) shares that loop and write, so it has the same
bug (open question 2).

## Goals

- `--to` and `--rename-flow` write a stub whose trailing newline suffix (none,
  one, or several) matches the original exactly.
- The "no change needed" comparison (`[[ "$new" == "$content" ]]`) compares
  exact bytes.
- A Layer-1 test runs through the **main loop** with the gh mock and decodes
  the written `content=`. That covers both a stub with a trailing newline and
  one without, under both `--rename-flow` and `--to`.

## Non-goals

- Changing `rewrite_pin` or `rewrite_flow` themselves. They are line filters,
  and their stdin-mode tests stay valid as they are.
- `--fix-perms` (`:410`, `"$new"$'\n'`) and `--add-milestone-guard`
  (`"$stub"$'\n'`). Both deliberately normalise to exactly one newline, and
  that behaviour has not been reported as a problem.
- Restoring the trailing newline in the 40 consumer repos already migrated.
  That would be a fleet write and is left to the operator.

## Anti-goals

- A test that decodes with `$(… | base64 -d)` and compares. That strips the
  newline too and passes with the bug still in place.

## Approaches

1. **Read exactly, re-append the suffix (chosen).** Read `content` with a
   sentinel (`…; printf .)` then `${content%.}`) so it keeps its trailing
   newlines. Leave the rewrite calls as they are, then re-append the
   original's suffix (`${content##*[!$'\n']}`) to `$new`. Two lines change and
   the existing tests are untouched. It handles no newline, one newline, and
   several.
2. **Make the awk filters byte-preserving.** awk cannot portably tell whether
   the last line had a newline (`RT` is gawk-only, and runners may ship
   mawk). This also would not help, because the shell substitution around
   them strips the newline anyway.
3. **Normalise to one newline, and say so in the PR body.** This matches the
   pre-commit hook, but it breaks the script's "only the key token" promise,
   and it is what the operator saw as an unexplained hunk.

## Decided

- Approach 1.
- Open question 3, a general "changed only intended lines" self-check, is
  deferred. Approach 1 fixes the one mechanism that changed bytes outside the
  rewritten lines, and the new main-loop test pins it.

## Left to the builder

- The test fixture's exact stub text and section placement in
  `tests/run-script-tests.sh`. The test goes next to the existing
  migrate-consumers sections.
