# Cap agent result and bundle while writing — Implementation Plan (#629)

**Goal:** In Azure Pipelines (pipeline) mode, stop the agent's result JSON and its
git bundle at their size caps while they are written, so a hostile agent cannot
fill the disk of the `azp` agent volume.

**Architecture:** `scripts/lib/agent-boundary.sh` owns both caps:

- `AWF_RESULT_MAX_BYTES`, a fixed 64 KiB.
- `AWF_BUNDLE_MAX_BYTES`, an env-overridable 512 MiB.

Each write that crosses the boundary goes through `head -c <cap+1>`. The existing
post-write checks then see an over-cap file and reject it:

- `cap_file_bytes` for the result, which leads to `error_invalid_evidence`.
- A new return code, 5, from `boundary_collect` for the bundle.

Local runs are untouched.

**Spec:** `docs/superpowers/specs/2026-12-19-azdo-cap-agent-output-while-writing-design.md`

## Global constraints

- Bash prelude and conventions per `CLAUDE.md`: quote every expansion, use
  `[[ ]]`, no `eval`.
- Every git call in `agent-boundary.sh` stays behind `bgit`. This change adds no
  git calls, and `tests/run-azdo-isolation-tests.sh` must stay green.
- Do not change the local (non-`AGENT_WORKSPACE`) branch of either wrapper.
- Do not touch `agent-cmd-claude-fix.sh` (out of scope, see spec).
- TDD: write the failing test, watch it fail, implement, then run the full suite.

---

### Task 1 — Bundle cap in `boundary_collect`

**Files:** `scripts/lib/agent-boundary.sh`, `tests/run-agent-boundary-lib-tests.sh`

**Step 1: Write the failing test.** In `tests/run-agent-boundary-lib-tests.sh`,
in section `"seed, commit, collect"`, add this case after the
`collect_UnusableBranchName_Returns4` block:

```bash
# A bundle over the cap is cut off while it is written and refused: the driver's
# disk never holds more than the cap, and nothing reaches refs/awf/collected.
lib '
cd "$DRIVER"
ws="$(boundary_new_workspace 1)" || exit 10
boundary_seed "$ws" "$HANDOFF" origin/main || exit 11
git -C "$DRIVER" update-ref -d refs/awf/collected 2>/dev/null || true
printf "big\n" > "$ws/BIG.md"
git -C "$ws" checkout -q -b ai/big
boundary_commit "$ws" "big" || exit 13
boundary_collect "$ws" "$BASE_SHA" "$HANDOFF" >/dev/null; printf "collect_rc=%s\n" "$?"
' AWF_RUN_ID=bigbundle DRIVER="$DRIVER" HANDOFF="$TMP/handoff-big" BASE_SHA="$BASE_SHA" \
  AWF_BUNDLE_MAX_BYTES=100
assert_contains "collect_BundleOverCap_Returns5" "collect_rc=5" "$OUT"
assert_contains "collect_BundleOverCap_Returns5: says why" "over 100 bytes" "$ERR"
assert_eq "collect_BundleOverCap_Returns5: nothing was collected" "" \
  "$(git -C "$DRIVER" for-each-ref --format='%(refname)' refs/awf/collected)"
assert_eq "collect_BundleOverCap_Returns5: the over-cap bundle is not left behind" "no" \
  "$([[ -e "$TMP/handoff-big/out.bundle" ]] && echo yes || echo no)"

lib 'printf "default=%s result=%s\n" "$AWF_BUNDLE_MAX_BYTES" "$AWF_RESULT_MAX_BYTES"'
assert_contains "caps_Defaults: bundle 512 MiB" "default=536870912" "$OUT"
assert_contains "caps_Defaults: result 64 KiB" "result=65536" "$OUT"
```

A real bundle of one commit is a few hundred bytes, so a cap of 100 exercises
the real seed → commit → collect path without generating large files.

**Step 2: Run it and watch it fail.**
`bash tests/run-agent-boundary-lib-tests.sh`. Expect the new assertions to fail:
rc 1 or 0 instead of 5, and empty defaults.

**Step 3: Implement.** In `scripts/lib/agent-boundary.sh`:

1. Next to `AWF_WS_ROOT=…` (around line 51), add:

   ```bash
   AWF_BUNDLE_MAX_BYTES="${AWF_BUNDLE_MAX_BYTES:-536870912}"   # 512 MiB (#629)
   AWF_RESULT_MAX_BYTES=65536   # 64 KiB, as the GitHub gate caps it (#571)
   ```

2. Document both in the header's `Optional environment:` block (only
   `AWF_BUNDLE_MAX_BYTES` is an override). Extend the `boundary_collect` entry in
   the `Functions` list with `5 = the bundle is over AWF_BUNDLE_MAX_BYTES (#629)`.
   Also update the header sentence "Its result JSON is size-capped by the caller"
   so it says both the bundle and the result are capped while they are written.

3. In `boundary_collect`, replace

   ```bash
   boundary_sudo awf-agent-git "$workspace" bundle "$base" > "$bundle" || rc=$?
   ```

   with

   ```bash
   # Cut off while writing (#629): the agent decides how much it sends, and it
   # must not decide how much of the driver's disk that takes. cap+1 bytes is
   # enough to tell "over" from "at the cap".
   boundary_sudo awf-agent-git "$workspace" bundle "$base" \
     | head -c "$((AWF_BUNDLE_MAX_BYTES + 1))" > "$bundle" || rc="${PIPESTATUS[0]}"
   # Size first: the producer of an over-cap bundle usually dies of SIGPIPE,
   # and that status must not read as "could not read the commits".
   if ! cap_file_bytes "$bundle" "$AWF_BUNDLE_MAX_BYTES"; then
     rm -f "$bundle"
     printf 'agent boundary: the agent bundle is over %s bytes\n' "$AWF_BUNDLE_MAX_BYTES" >&2
     return 5
   fi
   ```

   Keep the existing `rc -eq 3` and `rc -ne 0` checks right after it.
   `|| rc="${PIPESTATUS[0]}"` reads the producer's status from the pipeline that
   just failed. `head` exits 0, so under `pipefail` the pipeline fails exactly
   when the producer does.

   Note that `cap_file_bytes` also returns 1 for a missing or unreadable file. If
   the redirect could not create `$bundle`, this now returns 5 instead of 1. That
   is acceptable: the caller treats both as untrusted evidence. But the check must
   come after the write, never before it.

**Step 4: Run the suite.** `bash tests/run-agent-boundary-lib-tests.sh`: all
pass, including the existing round-trip, detached, `collect_NoNewCommits_Returns3`,
`collect_WrongBase_Fails`, `collect_UnusableBranchName_Returns4` and hook cases.

**Step 5: Commit.** `fix(azdo): cap the agent bundle while it is written (#629)`

---

### Task 2 — Result cap in the implement wrapper

**Files:** `scripts/lib/agent-cmd-claude-implement.sh`, `tests/run-agent-boundary-lib-tests.sh`

**Step 1: Write the failing test.** In `tests/run-agent-boundary-lib-tests.sh`,
after the `implementWrapper_NoWorkspace_Unchanged` assertions, add:

```bash
# An agent that prints more than the result cap is cut off at cap+1 bytes while
# the wrapper writes, so the driver's cap check rejects it without the disk ever
# holding the rest (#629).
BIG_CLI="$TMP/big-cli"
cat > "$BIG_CLI" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
head -c 70000 /dev/zero | tr '\0' 'x'
STUB
chmod +x "$BIG_CLI"
wrapper agent-cmd-claude-implement.sh AGENT_WORKSPACE="$WS_ROOT/wrapws" AWF_AGENT_CLAUDE="$BIG_CLI"
assert_eq "implementWrapper_ResultOverCap_TruncatedWhileWriting: size" "65537" \
  "$(wc -c < "$WRAP_OUT" | tr -d ' ')"

# The local branch is not capped: a human at a terminal keeps today's behaviour.
cp "$BIG_CLI" "$TMP/wrap-bin/claude"
wrapper agent-cmd-claude-implement.sh
assert_eq "implementWrapper_NoWorkspace_NotCapped: size" "70000" \
  "$(wc -c < "$WRAP_OUT" | tr -d ' ')"
cp "$WRAP_CLI" "$TMP/wrap-bin/claude"
```

`wrapper` puts its own `AWF_AGENT_CLAUDE="$WRAP_CLI"` before `"$@"` in `env`.
The later assignment wins, so `BIG_CLI` replaces it for this call. Check that
this holds when you run it. If `rc` differs because the stub was killed by
SIGPIPE, do not assert on `rc` in this case: the size is the contract.

Also add a case showing that the agent's exit status survives the pipe:

```bash
FAIL_CLI="$TMP/fail-cli"
printf '#!/usr/bin/env bash\ncat >/dev/null\nprintf "{\\"type\\":\\"result\\"}\\n"\nexit 7\n' > "$FAIL_CLI"
chmod +x "$FAIL_CLI"
wrapper agent-cmd-claude-implement.sh AGENT_WORKSPACE="$WS_ROOT/wrapws" AWF_AGENT_CLAUDE="$FAIL_CLI"
assert_eq "implementWrapper_AgentFails_StatusSurvivesTheCap: rc" "7" "$RC"
```

**Step 2: Run it and watch it fail.** The size assertion fails at 70000. The rc
case should already pass (it guards against regression).

**Step 3: Implement.** In `scripts/lib/agent-cmd-claude-implement.sh`, change the
`AGENT_WORKSPACE` branch to:

```bash
  boundary_exec_claude "$AGENT_WORKSPACE" "${args[@]}" < "$prompt" \
    | head -c "$((AWF_RESULT_MAX_BYTES + 1))" > "$out"
```

Extend the comment above it with one sentence: the result is cut off at
cap+1 bytes while it is written, so `implement-azdo.sh`'s `cap_file_bytes`
rejects it without the disk ever holding more (#629). `head` exits 0, so
`pipefail` still reports the agent's own status. Leave the `else` branch as it
is.

**Step 4: Run the suite.** `bash tests/run-agent-boundary-lib-tests.sh`: all
pass.

**Step 5: Commit.** `fix(azdo): cap the agent result while it is written (#629)`

---

### Task 3 — Driver: one result constant, report an over-cap bundle

**Files:** `scripts/implement-azdo.sh`, `tests/run-implement-azdo-tests.sh`

**Step 1: Write the failing test.** In `tests/run-implement-azdo-tests.sh`, right
after the `attempt_OversizedResult_InvalidEvidence` block, add:

```bash
# A bundle over the cap fails the attempt as untrusted evidence: no PR, no push.
run_pipeline success AWF_BUNDLE_MAX_BYTES=100
assert_eq "attempt_OversizedBundle_InvalidEvidence: rc" "1" "$RC"
assert_contains "attempt_OversizedBundle_InvalidEvidence: outcome" "**Outcome:** failed: bug" "$AZLOG"
assert_contains "attempt_OversizedBundle_InvalidEvidence: evidence line" \
  "- evidence: the agent bundle is over the size cap" "$AZLOG"
assert_not_contains "attempt_OversizedBundle_InvalidEvidence: no PR" "repos pr create" "$AZLOG"
assert_eq "attempt_OversizedBundle_InvalidEvidence: nothing pushed" "" \
  "$(git -C "$BARE" branch --list 'ai/7-ok-*')"
```

Check the branch-glob against the branch name the `success` step actually
produces in this suite (`ai/7-ok-<attempt>`, as in
`attempt_Success_PushesCollectedBranch`), and adjust the glob if it differs.

**Step 2: Run it and watch it fail.** `bash tests/run-implement-azdo-tests.sh`.
Without the new case in the driver, rc 5 falls into `*)` and the evidence line
reads `the agent commits could not be verified`.

**Step 3: Implement.** In `scripts/implement-azdo.sh`:

1. Replace line 124's literal with the library's constant:

   ```bash
   RESULT_MAX_BYTES="$AWF_RESULT_MAX_BYTES"   # 64 KiB, set in lib/agent-boundary.sh (#571, #629)
   ```

   The library is sourced at line 86, before this line.

2. In `collect_agent_commits`, add before the `*)` arm:

   ```bash
       5) note_evidence_error 'the agent bundle is over the size cap'; return 1 ;;
   ```

3. Extend the comment above `import_agent_result` to say the result was already
   cut off at cap+1 bytes while it was written (pipeline mode, #629).

**Step 4: Run the suites.**

- `bash tests/run-implement-azdo-tests.sh`: all pass, including
  `attempt_OversizedResult_InvalidEvidence` unchanged.
- `bash tests/run-azdo-isolation-tests.sh`: still green.

**Step 5: Commit.** `fix(azdo): report an over-cap agent bundle as bad evidence (#629)`

---

### Task 4 — Full verification

**Files:** none (verification only)

1. Run `just test`, or `tests/run-script-tests.sh` if there is no `test` recipe
   that covers all suites. Every suite must pass, including
   `tests/run-agent-boundary-lib-tests.sh`, `tests/run-implement-azdo-tests.sh`,
   `tests/run-azdo-isolation-tests.sh` and `tests/run-azdo-pipeline-run-tests.sh`.
2. Run `just lint`, or `actionlint` plus `shellcheck -x -e SC1091` on the changed
   scripts. It must be clean.
3. Confirm with `git diff origin/main --stat` that only the files named in Tasks
   1–3 changed.
