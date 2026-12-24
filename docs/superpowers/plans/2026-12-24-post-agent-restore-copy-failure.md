# Post-agent Restore Copy Failure Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A failed copy of the post-agent snapshot falls back with a warning instead of counting as tampering, and the cleanup step only removes the exact directory the restore made.

**Architecture:** Both changes are in the inline bash of two steps of the `implement` job. The restore step compares the digest itself, so it can tell a mismatch from a read error. Tests run the real steps through `tests/lib/run-workflow-step.py`.

**Tech Stack:** Bash, GitHub Actions YAML

**Spec:** `docs/superpowers/specs/2026-12-24-post-agent-restore-copy-failure-design.md`

## Global Constraints

- `mode=tampered` only for a digest mismatch, or a tar that is missing or not a regular file.
- Every other copy, read or unpack error: `mode=fallback` and a `::warning`.
- Unpack only the verified copy in `/tmp`, never the original tar.
- Cleanup pattern, exactly: `^/tmp/post-agent\.[A-Za-z0-9]{6}$`
- Keep `shell: /bin/bash -p -e {0}`, the blanked env vars, the fixed `PATH` and every `if:` as they are.
- The restore check stays inline in the workflow (see the spec for why).

## Review Focus

- Copy fails and the tar was changed too: still `tampered` (Task 1, `c1_copy_fail_changed`).
- Tar deleted: `tampered`, not fallback (Task 1, `c1_vanished`).
- Tar present but unreadable: `fallback` (Task 1, `c1_unreadable`).
- Copy is intact but unpacking fails: `fallback` with a warning, not a silent crash (Task 1, `c1_unpack_fail`).
- A path below the restored directory: refused by cleanup (Task 2, `cleanup_subdir`).

---

### Task 1: Classify restore failures

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-post-agent-hardening-tests.sh`, `CHANGELOG.md`

- Modify: `.github/workflows/agent-implement.yml` — steps `post_agent_scripts` and `verify_pr_fallback` (comment only)
- Modify: `CHANGELOG.md`
- Test: `tests/run-post-agent-hardening-tests.sh`

**Interfaces:**

- Consumes: `c1_case`, `wf_if_step`, `out_of`, `state_set`, `assert_eq` in the test file.
- Produces: `c1_after_restore`, a test helper that runs every post-agent step after the restore. Outputs of `post_agent_scripts` keep their names (`tmp`, `mode`, `dir`, `path`).

- [ ] **Step 1: Write the failing tests**

Split `c1_post_agent` so the restore can run alone under a file size limit:

```bash
# c1_after_restore — every step after the restore, to the end of the job.
c1_after_restore() {
  local id
  for id in post_agent_token push_commits verify_pr verify_pr_fallback post_agent_cleanup; do
    wf_if_step "$id"
  done
}
# c1_post_agent — every step from the restore to the end of the job.
c1_post_agent() { wf_if_step post_agent_scripts; c1_after_restore; }
```

Add after the section "C1: a tampered snapshot fails closed, with an error":

```bash
# c1_restore_copy_fails — the restore step with a 256 KiB file size limit: the
# snapshot tar is larger, so the real cp fails as on a full disk. The step pins
# PATH, so cp cannot be mocked, and a chmod would not stop root.
c1_restore_copy_fails() { (ulimit -c 0; ulimit -f 256; wf_if_step post_agent_scripts); }
# assert_c1_fallback <label> — fallback mode, a warning, no error, PR recovered.
assert_c1_fallback() {
  assert_eq "$1: mode" "fallback" "$(out_of post_agent_scripts mode)"
  assert_eq "$1: steps that ran" \
    "post_agent_snapshot post_agent_scripts verify_pr_fallback post_agent_cleanup " "$(cat "$T/ran")"
  if grep -q '::warning title=Post-agent snapshot not restored::' "$T/wf.out"; then
    pass "$1: the restore step warns"; else fail "$1: the restore step warns"; fi
  if grep -q '::error title=Post-agent snapshot changed::' "$T/wf.out"; then
    fail "$1: no tampering error"; else pass "$1: no tampering error"; fi
  assert_eq "$1: the fallback verify recovers the PR" "true" "$(out_of verify_pr_fallback recovered)"
}
# assert_c1_tampered <label> — fails closed, with an error.
assert_c1_tampered() {
  assert_eq "$1: mode" "tampered" "$(out_of post_agent_scripts mode)"
  assert_eq "$1: steps that ran" \
    "post_agent_snapshot post_agent_scripts post_agent_cleanup " "$(cat "$T/ran")"
  if grep -q '::error title=Post-agent snapshot changed::' "$T/wf.out"; then
    pass "$1: the restore step errors"; else fail "$1: the restore step errors"; fi
}

section "C1: a failed copy of an intact snapshot falls back"
c1_case c1copyfail
wf_if_step post_agent_snapshot
c1_restore_copy_fails
partial="$(out_of post_agent_scripts tmp)/s.tar"
if [[ ! -e "$partial" ]]; then pass "c1_copy_fail: the partial copy is removed"; else
  fail "c1_copy_fail: the partial copy is removed" "$partial still exists"; fi
c1_after_restore
assert_c1_fallback "c1_copy_fail"

section "C1: a failed copy of a changed snapshot is still tampering"
c1_case c1copyfailchanged
wf_if_step post_agent_snapshot
printf 'tampered\n' >> "$(out_of post_agent_snapshot tar)"
c1_restore_copy_fails
c1_after_restore
assert_c1_tampered "c1_copy_fail_changed"

section "C1: a vanished snapshot is tampering"
c1_case c1vanished
wf_if_step post_agent_snapshot
rm -f "$(out_of post_agent_snapshot tar)"
c1_post_agent
assert_c1_tampered "c1_vanished"

section "C1: an unreadable snapshot falls back"
if (( EUID == 0 )); then
  printf '  - skipped: root reads a mode-000 file\n'
else
  c1_case c1unreadable
  wf_if_step post_agent_snapshot
  chmod 000 "$(out_of post_agent_snapshot tar)"
  c1_post_agent
  assert_c1_fallback "c1_unreadable"
fi

section "C1: a verified snapshot that cannot be unpacked falls back"
c1_case c1unpack
wf_if_step post_agent_snapshot
printf 'not a tar\n' > "$(out_of post_agent_snapshot tar)"
unpack_digest="$(sha256sum "$(out_of post_agent_snapshot tar)" | cut -d' ' -f1)"
state_set "s['outputs']['post_agent_snapshot']['digest'] = '$unpack_digest'"
c1_post_agent
assert_c1_fallback "c1_unpack_fail"
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `bash tests/run-post-agent-hardening-tests.sh`
Expected: FAIL. `c1_copy_fail: mode` and `c1_unreadable: mode` report `tampered`; `c1_unpack_fail: mode` is empty. The `c1_copy_fail_changed` and `c1_vanished` cases already pass; they guard against loosening too far.

- [ ] **Step 3: Rewrite the `run:` block of `post_agent_scripts`**

Add to the step's `env:`, after `TAMPERED`:

```yaml
          NOT_RESTORED: The pre-agent snapshot could not be copied, read or unpacked (full disk or I/O error?), and no change to it was found. No fresh token and no push of the agent commits; Verify or recover PR runs the pre-#1026 way.
```

Replace the `run:` block:

```yaml
        run: |
          PATH=/usr/bin:/bin; d="$(mktemp -d /tmp/post-agent.XXXXXX)"; t="$d/s.tar"; printf 'tmp=%s\n' "$d" >> "$GITHUB_OUTPUT"
          fallback() { rm -f "$t"; printf '::warning title=%s::%s\n' "$1" "$2"; printf 'mode=fallback\n' >> "$GITHUB_OUTPUT"; exit 0; }
          tampered() { printf '::error title=Post-agent snapshot changed::%s\n' "$TAMPERED"; printf 'mode=tampered\n' >> "$GITHUB_OUTPUT"; exit 1; }
          if [[ -z "$SNAPSHOT_DIGEST" ]]; then fallback 'No post-agent snapshot' "$NO_SNAPSHOT"; fi
          hashed="$t"; cp "$SNAPSHOT_TAR" "$t" || { rm -f "$t"; hashed="$SNAPSHOT_TAR"; }
          got="$(sha256sum < "$hashed")" || got=''
          if [[ ! -f "$SNAPSHOT_TAR" || ( -n "$got" && "${got%% *}" != "$SNAPSHOT_DIGEST" ) ]]; then tampered; fi
          if [[ -z "$got" || "$hashed" != "$t" ]] || ! tar -xf "$t" -C "$d"; then fallback 'Post-agent snapshot not restored' "$NOT_RESTORED"; fi
          rm -f "$t"; bash -p "$d/scripts/restore-post-agent.sh" "$d"
```

- [ ] **Step 4: Update the comments**

In the `post_agent_scripts` comment, the `tampered` entry becomes "the snapshot's digest changed, or the tar vanished". Add "the copy, read or unpack failed" to the fallback entry's list of causes. Extend the last paragraph ("The sha check stays inline: …") with:

```yaml
        # That is why this block exceeds the five-line inline limit (#1073).
        # A failed copy is not tampering: the original is then hashed, only to
        # see whether it changed. Only the verified copy is ever unpacked.
```

In the `verify_pr_fallback` comment, extend "(no snapshot, a tool changed, the restore step crashed)" with "the snapshot could not be copied, read or unpacked".

- [ ] **Step 5: Run the tests to verify they pass**

Run: `bash tests/run-post-agent-hardening-tests.sh && bash tests/run-agent-isolation-tests.sh`
Expected: both exit 0, with `0 failed` from the first.

- [ ] **Step 6: Add the changelog entry**

Under `## [Unreleased]` → `### Fixed` in `CHANGELOG.md`:

```markdown
- **pipeline:** a full disk or I/O error while restoring the post-agent snapshot
  no longer counts as tampering. The run warns and falls back to the pre-#1026
  PR recovery; only a changed or vanished snapshot still fails closed. The
  cleanup step now removes only the exact directory the restore created (#1073).
```

- [ ] **Step 7: Commit**

```bash
git add .github/workflows/agent-implement.yml tests/run-post-agent-hardening-tests.sh CHANGELOG.md
git commit -m "fix(pipeline): fall back when the post-agent snapshot copy fails (#1073)"
```

### Task 2: Exact path guard in the cleanup step

**Files:** `.github/workflows/agent-implement.yml`, `tests/run-post-agent-hardening-tests.sh`

- Modify: `.github/workflows/agent-implement.yml` — step `post_agent_cleanup`
- Test: `tests/run-post-agent-hardening-tests.sh`

**Interfaces:**

- Consumes: `c1_case`, `wf_if_step`, `state_set` in the test file.
- Produces: nothing later tasks use.

- [ ] **Step 1: Write the failing test**

Add after the Task 1 sections:

```bash
section "cleanup removes only the exact restored directory"
c1_case cleanupguard
restored="$(mktemp -d /tmp/post-agent.XXXXXX)"
mkdir -p "$T/cleanup-victim" "$restored/sub"
# cleanup_with <path> — the cleanup step with <path> as the restore's tmp output.
cleanup_with() {
  state_set "s['outputs']['post_agent_scripts'] = {'tmp': '$1'}"
  wf_if_step post_agent_cleanup
}
cleanup_with "$restored/../..$T/cleanup-victim"
if [[ -d "$T/cleanup-victim" ]]; then pass "cleanup_traversal: refused"; else
  fail "cleanup_traversal: refused" "the victim directory was removed"; fi
cleanup_with "$restored/sub"
if [[ -d "$restored/sub" ]]; then pass "cleanup_subdir: refused"; else
  fail "cleanup_subdir: refused" "the subdirectory was removed"; fi
cleanup_with "$restored"
if [[ ! -e "$restored" ]]; then pass "cleanup_exact: removed"; else
  fail "cleanup_exact: removed" "$restored still exists"; rm -rf -- "$restored"; fi
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `bash tests/run-post-agent-hardening-tests.sh`
Expected: FAIL on `cleanup_traversal: refused` and `cleanup_subdir: refused`; `cleanup_exact: removed` passes.

- [ ] **Step 3: Tighten both guards**

In `post_agent_cleanup`:

```yaml
        run: if [[ "$RESTORED_DIR" =~ ^/tmp/post-agent\.[A-Za-z0-9]{6}$ ]]; then /bin/rm -rf -- "$RESTORED_DIR"; fi
```

In the test file's `remove_restored_dirs`, which has the same loose glob:

```bash
    if [[ "$dir" =~ ^/tmp/post-agent\.[A-Za-z0-9]{6}$ ]]; then rm -rf -- "$dir"; fi
```

- [ ] **Step 4: Run all checks**

Run: `bash tests/run-post-agent-hardening-tests.sh && just test && just lint`
Expected: all exit 0; `actionlint` and `shellcheck` report nothing new.

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/agent-implement.yml tests/run-post-agent-hardening-tests.sh
git commit -m "fix(pipeline): match the post-agent cleanup path exactly (#1073)"
```
