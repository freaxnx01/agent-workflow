# Post-agent restore: tell a copy failure from tampering — design

Issue: #1073 (follow-up to #1026 / PR #1068, review nits N2 and N3)

## Why

`post_agent_scripts` in `agent-implement.yml` runs `cp … && … | sha256sum -c` and
calls every failure `tampered`. A full disk or an I/O error is then reported as an
attack, both verify steps skip, and an honest run loses its PR recovery.

`post_agent_cleanup` guards an `rm -rf` with the glob `/tmp/post-agent.*`, which
also matches `/tmp/post-agent.x/../../etc`.

## Goals

- `mode=tampered` only when the digest differs, or the tar is gone or no longer a
  regular file.
- Any other copy, read or unpack error gives `mode=fallback` and a `::warning`.
- Cleanup removes only `^/tmp/post-agent\.[A-Za-z0-9]{6}$`.

## Non-goals

- No change to the `if:` gates, the token mint, or `restore-post-agent.sh`.
- No retry of a failed copy.

## Design

### Restore decision

| Copy to `/tmp` | Hash | Original tar | Mode |
|---|---|---|---|
| any | any | missing or not a regular file | `tampered` |
| worked | of the copy: differs | present | `tampered` |
| worked | of the copy: unreadable | present | `fallback` |
| worked | of the copy: matches | present | unpack; error → `fallback`, else `restore-post-agent.sh` decides |
| failed | of the original: differs | present | `tampered` |
| failed | of the original: matches or unreadable | present | `fallback` |

When the copy fails, the original is hashed only to detect a change. It is never
unpacked: only a verified private copy is. A partial copy is deleted at once, as
the fallback verify needs the disk space.

`sha256sum -c` exits 1 for both a mismatch and a read error, so the step compares
the digest itself. The step shell has no `pipefail`, so the hash is read without a
pipe.

The check stays inline in the workflow. A script from the snapshot cannot vouch
for the snapshot, and one from the checkout is agent-writable. That takes it over
the five-line guideline for inline bash; the step comment says why, and the tests
run the step's real text.

### Security

The agent can force `fallback`, for example by making the tar unreadable. This
gives it nothing new: fallback has no fresh token and no push step, and uses the
first App token, which checkout already left in `.git/config`.

### Cleanup guard

A bash `=~` match with the exact pattern. The same loose glob in the test file's
exit trap gets the same pattern.

## Approaches

1. **Inline classification (chosen).** Small, and keeps the trust argument intact.
2. Move it to a script: rejected, no trusted script exists at that point.
3. Treat every `cp` failure as fallback without hashing the original: simpler, but
   a changed tar plus a failed copy would no longer be reported as tampering.

## Testing

`tests/run-post-agent-hardening-tests.sh` runs the real steps. `PATH` is pinned in
the step, so `cp` cannot be mocked; `ulimit -f` makes the real `cp` fail, also as
root. Cases: failed copy, failed copy of a changed tar, missing tar, unreadable
tar, tar that cannot be unpacked, and cleanup with a traversal value.
