# Agent fresh home and purge — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** No file one `awf-agent` call writes can be read or executed by a later agent call (#627). The CLI becomes root-owned, every workspace gets its own fresh `HOME`, and the driver purges all agent state before each seed, at preflight and on exit.

**Architecture:** There are three boundary entry points in `docker/azp-agent/boundary/`, and this plan changes their behaviour:

- `awf-agent-git seed` also creates a per-workspace home under a new `AWF_HOME_ROOT`.
- `awf-agent-run` points `HOME`/`TMPDIR` at that home.
- `awf-agent-reap --purge` kills every agent process, then deletes all workspaces, homes and temp files of the agent uid.

The driver library (`scripts/lib/agent-boundary.sh`) gains `boundary_purge`, and `boundary_seed`, preflight and the `EXIT` traps call it. The boundary protocol moves from 2 to 3, so a stale image is refused.

**Tech Stack:** Bash 5 entry points and driver scripts, a Dockerfile, and Bash Layer-1 tests (`tests/run-*-tests.sh`, discovered by `tests/run-all.sh`).

**Spec:** `docs/superpowers/specs/2026-12-19-azdo-agent-fresh-home-design.md`

## Global Constraints

- Paths, verbatim:
  - `AWF_HOME_ROOT` default `/home/awf-agent/home`;
  - CLI default `/opt/awf-agent-cli/.local/bin/claude` (install `HOME=/opt/awf-agent-cli`);
  - `AWF_PURGE_TMP_DIRS` default `/tmp:/var/tmp:/dev/shm`.
- Per-workspace home: `$AWF_HOME_ROOT/$(basename <workspace>)`. `TMPDIR` is `<home>/tmp`.
- `awf-agent-run` adds the constant `DISABLE_AUTOUPDATER=1`. Like the NuGet constants, it is set before the allowlist loop and cannot be overridden by the caller.
- The boundary protocol is `3` everywhere: `AWF_PROTOCOL` in the three entry points and the three `tests/mocks/awf-boundary/*` doubles, `AWF_BOUNDARY_PROTOCOL` in `scripts/lib/agent-boundary.sh`, and `BOUNDARY_PROTOCOL` in `tests/run-azp-agent-dockerfile-tests.sh`.
- The sudoers rule keeps exactly three commands, and its `env_keep` does not change.
- Exit codes:
  - `awf-agent-reap --purge`: 0 clean, 1 a process survived (nothing deleted), 2 usage/refused, 3 something could not be deleted.
  - `awf-agent-git seed`: 2 when the home already exists.
  - `awf-agent-run`: 2 when the home is missing.
- In test mode (caller is not `awf-agent`, `AWF_REAP_TEST=1`), `--purge` refuses with exit 2 unless `AWF_WS_ROOT`, `AWF_HOME_ROOT` and `AWF_PURGE_TMP_DIRS` are all set in the environment.
- Purge never follows symlinks: `find -P`, `chmod` without `-L`, and `rm -rf --one-file-system`.
- Driver strings, verbatim:
  - `agent boundary: could not purge the earlier agent state`;
  - preflight refusal `an agent process or agent state from an earlier run could not be removed`.
- Local (non-pipeline) runs of `implement-azdo.sh` are unchanged. No purge runs outside pipeline mode.
- Every script keeps `set -euo pipefail` + `IFS=$'\n\t'`. `just lint` and `bash tests/run-all.sh` stay green after every task.

## Review Focus

- **A symlink planted under the ws or home root points at a driver-owned path.** Purge must remove the link and leave the target. Test in Task 4: `reap_Purge_SymlinkOut_TargetSurvives`.
- **The agent leaves a mode-0000 directory.** `rm -rf` alone fails on it, and purge must still empty the root. Test in Task 4: `reap_Purge_Mode0000Dir_Removed`.
- **Purge in a test run defaults to the developer's real `/tmp`.** Test in Task 4: `reap_Purge_TestModeWithoutRoots_Refuses`.
- **`HOME` lands inside the git workspace, and `commit` stages `.claude/`.** Test in Task 2: `seed_CreatesHomeOutsideWorkspace` asserts the home is not under the workspace. Test in Task 3: `run_HomeIsPerWorkspace`.
- **The `EXIT` trap purges in a local run, or before preflight accepted the boundary.** Test in Task 5: `implement_LocalRun_NeverPurges`, `implement_PipelineExit_Purges`.

---

### Task 1: Move the boundary protocol to 3

**Files:**
- Modify: `docker/azp-agent/boundary/awf-agent-run`
- Modify: `docker/azp-agent/boundary/awf-agent-git`
- Modify: `docker/azp-agent/boundary/awf-agent-reap`
- Modify: `scripts/lib/agent-boundary.sh`
- Modify: `tests/mocks/awf-boundary/awf-agent-run`
- Modify: `tests/mocks/awf-boundary/awf-agent-git`
- Modify: `tests/mocks/awf-boundary/awf-agent-reap`
- Test: `tests/run-agent-boundary-entrypoint-tests.sh`
- Test: `tests/run-awf-agent-run-tests.sh`
- Test: `tests/run-azp-agent-dockerfile-tests.sh`
- Test: `tests/run-agent-boundary-lib-tests.sh`

**Interfaces:**
- Produces: protocol `3`, which every later task assumes.

- [ ] **Step 1: Write the failing tests.**
  - In `run-agent-boundary-entrypoint-tests.sh`, rename the three `*_Protocol_PrintsTwo` cases to `*_Protocol_PrintsThree` and expect `"3"`.
  - In `run-awf-agent-run-tests.sh`, rename `awf_agent_run_ProtocolIsTwo` to `awf_agent_run_ProtocolIsThree` and compare with `3`.
  - In `run-azp-agent-dockerfile-tests.sh`, set `BOUNDARY_PROTOCOL=3`.
  - In `run-agent-boundary-lib-tests.sh`, change the stub bodies that print `2` to print `3` (`stub_boundary`, and the matching-protocol stub near the `exec and reap` section). Keep the mismatch case printing `1`.
- [ ] **Step 2: Run them.** Run `bash tests/run-agent-boundary-entrypoint-tests.sh; bash tests/run-awf-agent-run-tests.sh; bash tests/run-azp-agent-dockerfile-tests.sh; bash tests/run-agent-boundary-lib-tests.sh`. Expected: the protocol cases FAIL.
- [ ] **Step 3: Set `AWF_PROTOCOL=3` and `AWF_BOUNDARY_PROTOCOL=3`.** Make the three doubles answer `--protocol` with `3`. Run `rg -n 'protocol.*2|PROTOCOL=2|"2\\n"' tests scripts docker` and fix every remaining pin of the boundary protocol.
- [ ] **Step 4: Run `bash tests/run-all.sh`.** Expected: all pass.
- [ ] **Step 5: Commit.** `git commit -m "feat(azdo): move the agent boundary protocol to 3 (#627)"`

### Task 2: `awf-agent-git seed` creates the workspace's home

**Files:**
- Modify: `docker/azp-agent/boundary/awf-agent-git`
- Test: `tests/run-agent-boundary-entrypoint-tests.sh`
- Test: `tests/run-agent-boundary-lib-tests.sh`
- Test: `tests/run-implement-azdo-tests.sh`

**Interfaces:**
- Produces: the seeded home at `$AWF_HOME_ROOT/<basename ws>`, mode 0700, with an empty `tmp/` inside. `AWF_HOME_ROOT` defaults to `/home/awf-agent/home`.

- [ ] **Step 1: Write the failing tests** in the `awf-agent-git` section.
  - Add `AWF_HOME_ROOT="$HOME_ROOT"` to the `entry` helper's `env`. `HOME_ROOT="$TMP/home"` is created next to `WS_ROOT`.
  - `seed_CreatesHome`: after a successful seed of `$WS_ROOT/s1`:
    - `[[ -d "$HOME_ROOT/s1/tmp" ]]`;
    - `stat -c %a "$HOME_ROOT/s1"` is `700`.
  - `seed_CreatesHomeOutsideWorkspace`: `$WS_ROOT/s1/.claude` does not exist, and `git -C "$WS_ROOT/s1" status --porcelain` is empty.
  - `seed_HomeExists_Exit2`: run `mkdir -p "$HOME_ROOT/s2"`, then seed `$WS_ROOT/s2`. Expect `RC=2`, and `$WS_ROOT/s2` must not exist.
- [ ] **Step 2: Run** `bash tests/run-agent-boundary-entrypoint-tests.sh`. Expected: the three new cases FAIL.
- [ ] **Step 3: Implement in `cmd_seed`.**
  - Before `git init`, compute `home="$AWF_HOME_ROOT/$(basename -- "$dir")"`.
  - Refuse with exit 2 when it exists (message `awf-agent-git: home %s already exists`).
  - Then `install -d -m 0700 "$home" "$home/tmp"`. A failure exits 1.
  - Update the header comment (the usage block and the optional environment).
  - The git double (`tests/mocks/awf-boundary/awf-agent-git`) execs the real entry point, and `tests/mocks/sudo` passes every `AWF_*` through. So set `AWF_HOME_ROOT` to a temp dir in the lib tests' `lib` helper and in the pipeline-mode env of `run-implement-azdo-tests.sh` (next to `AWF_WS_ROOT="$PIPE_WS"`). Otherwise seed tries `/home/awf-agent/home`.
- [ ] **Step 4: Run** `bash tests/run-all.sh`. Expected: all pass.
- [ ] **Step 5: Commit.** `git commit -m "feat(azdo): seed a fresh home next to every agent workspace (#627)"`

### Task 3: `awf-agent-run` uses the workspace's home and the root-owned CLI

**Files:**
- Modify: `docker/azp-agent/boundary/awf-agent-run`
- Test: `tests/run-agent-boundary-entrypoint-tests.sh`
- Test: `tests/run-awf-agent-run-tests.sh`

**Interfaces:**
- Consumes: the home that Task 2 seeds.
- Produces: the agent environment `HOME=<home>`, `TMPDIR=<home>/tmp`, `DISABLE_AUTOUPDATER=1`. The `AWF_AGENT_CLAUDE` default is `/opt/awf-agent-cli/.local/bin/claude`.

- [ ] **Step 1: Write the failing tests.**
  - In the entrypoint tests, replace the `run_StripsCredentials: own home` assertion with `run_HomeIsPerWorkspace`:
    - before the run, `mkdir -p "$HOME_ROOT/w1/tmp"`;
    - assert `HOME=$HOME_ROOT/w1`, `TMPDIR=$HOME_ROOT/w1/tmp` and `DISABLE_AUTOUPDATER=1` are in `$OUT`;
    - assert `HOME=/home/awf-agent` is not in `$OUT` (`assert_not_contains` on `HOME=/home/awf-agent\n`, or a `grep -qx` check).
  - Add `run_NoHome_Exit2`: run on `$WS_ROOT/w9` with no `$HOME_ROOT/w9`. Expect `RC=2`, and the stub log stays empty.
  - In `run-awf-agent-run-tests.sh`:
    - pass `AWF_HOME_ROOT="$WORK/home"` and create `$WORK/home/ws1/tmp`;
    - add `awf_agent_run_SetsUpdaterOff` (`grep -qx 'DISABLE_AUTOUPDATER=1'`);
    - add `awf_agent_run_IgnoresCallerHome`: the caller sets `HOME=/evil TMPDIR=/evil`, and `/evil` must not appear.
  - Add `awf_agent_run_DefaultCliIsRootInstall`: `grep -q 'AWF_AGENT_CLAUDE:-/opt/awf-agent-cli/.local/bin/claude' "$RUN"`.
- [ ] **Step 2: Run** both test files. Expected: the new cases FAIL.
- [ ] **Step 3: Implement.**
  - Add `AWF_HOME_ROOT="${AWF_HOME_ROOT:-/home/awf-agent/home}"`.
  - Drop `AWF_AGENT_HOME`.
  - After `require_workspace`, derive `home` and refuse with exit 2 when `[[ ! -d "$home/tmp" ]]`.
  - Build `env_args` with `HOME=$home`, `TMPDIR=$home/tmp` and `DISABLE_AUTOUPDATER=1` among the constants.
  - Change the `AWF_AGENT_CLAUDE` default.
  - Update the header comment.
- [ ] **Step 4: Run** `bash tests/run-all.sh`. Expected: all pass.
- [ ] **Step 5: Commit.** `git commit -m "feat(azdo): run the agent with its workspace's own HOME (#627)"`

### Task 4: `awf-agent-reap --purge`

**Files:**
- Modify: `docker/azp-agent/boundary/awf-agent-reap`
- Modify: `tests/mocks/awf-boundary/awf-agent-reap`
- Test: `tests/run-agent-boundary-entrypoint-tests.sh`

**Interfaces:**
- Produces: `awf-agent-reap --purge`. It prints the survivor count and exits 0/1/2/3 per Global Constraints. The double accepts `--purge`: it prints `0` and exits 0, and appends `purge` to `$AWF_REAP_LOG` when that is set.

- [ ] **Step 1: Write the failing tests** in the `awf-agent-reap` section. Use a fixture builder `purge_fixture <dir>` that creates:
  - `ws/a/file`;
  - `home/a/.claude/settings.json`;
  - `home/a/locked/` with an inner file, then `chmod 000` on `locked`;
  - `ws/link -> $TMP/outside` (with `$TMP/outside/keep` present);
  - `tmp/agent-file`, owned by the test uid.

  Cases:
  - `reap_Purge_TestModeWithoutRoots_Refuses`: `AWF_REAP_TEST=1 awf-agent-reap --purge` with no root variables. Expect `RC=2`, and the fixture is untouched. This one runs outside `unshare`, and the refusal comes before any kill.
  - The cases below run inside `unshare --user --pid --fork --mount-proc`, the same guard and `skip` as `reap_KillsBackgroundProcess`, with `AWF_REAP_TEST=1`, `AWF_WS_ROOT`, `AWF_HOME_ROOT` and `AWF_PURGE_TMP_DIRS` pointing into the fixture:
    - `reap_Purge_EmptiesRoots`: RC 0, output `0`, and `ws/` and `home/` exist but are empty;
    - `reap_Purge_Mode0000Dir_Removed`: `home/a/locked` is gone;
    - `reap_Purge_SymlinkOut_TargetSurvives`: `$TMP/outside/keep` still exists;
    - `reap_Purge_TmpEntriesRemoved`: `tmp/agent-file` is gone;
    - `reap_Purge_KillsFirst`: a background `sleep 30` started in the namespace is dead after the purge.
  - `reap_UnknownFlag_Exit2`: `awf-agent-reap --bogus` returns RC 2.
- [ ] **Step 2: Run** `bash tests/run-agent-boundary-entrypoint-tests.sh`. Expected: the new cases FAIL, or skip where `unshare` is unavailable. The refusal case must FAIL, not skip.
- [ ] **Step 3: Implement.**
  - Accept exactly `--protocol`, `--purge` or no argument.
  - With `--purge` in test mode, require the three variables to be set (`${VAR+set}`), else exit 2. The roots and temp dirs default as in Global Constraints only when the caller is `awf-agent`.
  - After the kill loop, exit 1 without deleting if `remaining != 0`.
  - Otherwise, for each entry directly under each root: `chmod -R u+rwx` (no `-L`, errors ignored), then `rm -rf --one-file-system`.
  - For each temp dir, use `find -P "$dir" -mindepth 1 -maxdepth 1 -user "$MY_UID" -print0`, then the same chmod/rm.
  - Re-scan. Exit 3 with one stderr line per leftover path if anything remains, else print `0`.
  - Keep `live_pids` free of subshells as it is today. The purge runs after the kill loop, so forked helpers there are fine.
  - Extend the header comment (usage and exit codes).
  - Update the double.
- [ ] **Step 4: Run** `bash tests/run-all.sh`. Expected: all pass.
- [ ] **Step 5: Commit.** `git commit -m "feat(azdo): purge every agent workspace, home and temp file (#627)"`

### Task 5: The driver purges before each seed, at preflight and on exit

**Files:**
- Modify: `scripts/lib/agent-boundary.sh`
- Modify: `scripts/implement-azdo.sh`
- Modify: `scripts/azdo-self-fix.sh`
- Test: `tests/run-agent-boundary-lib-tests.sh`
- Test: `tests/run-implement-azdo-tests.sh`

**Interfaces:**
- Consumes: `awf-agent-reap --purge` (Task 4) and the double's `AWF_REAP_LOG`.
- Produces: `boundary_purge`, which takes no arguments and returns 0 on success, or 1 with the stderr line `agent boundary: could not purge the earlier agent state (<first line of output>)`. Also produces `BOUNDARY_CHECKED` in `implement-azdo.sh` (0/1).

- [ ] **Step 1: Write the failing tests.**
  - In the lib tests (`exec and reap` section):
    - `purge_Success_Returns0` uses the default double.
    - `purge_Failure_Returns1` uses `stub_boundary purgefail awf-agent-reap '... exit 3'`. Expect RC 1, and stderr contains `could not purge`.
    - `seed_PurgesFirst`: `boundary_seed` with the double, and `AWF_REAP_LOG` holds `purge` before the seed call. Use the sudo log order, or `AWF_REAP_LOG` plus a seed marker.
    - `seed_PurgeFails_SeedFails`: with the purge-failing stub, `boundary_seed` returns 1, and the git double's seed never ran.
  - In `run-implement-azdo-tests.sh`, in the section `pipeline mode: the agent runs behind the user boundary (#591)`:
    - `implement_Preflight_Purges`: `AWF_REAP_LOG` contains `purge` once preflight has run.
    - `implement_PreflightPurgeFails_Refuses`: the report contains `an agent process or agent state from an earlier run could not be removed`, and the agent never ran.
    - `implement_PipelineExit_Purges`: the last line of `AWF_REAP_LOG` is `purge` after the script exits.
    - `implement_LocalRun_NeverPurges`: a local-mode run leaves `AWF_REAP_LOG` without `purge`.
- [ ] **Step 2: Run** both files. Expected: the new cases FAIL.
- [ ] **Step 3: Implement.**
  - `agent-boundary.sh`:
    - add `boundary_purge`, which runs `boundary_sudo awf-agent-reap --purge`, modelled on `boundary_reap`;
    - list it in the header's Functions block;
    - call it at the top of `boundary_seed`, and return 1 with the verbatim seed line on failure.
  - `implement-azdo.sh`:
    - `preflight_boundary` calls `boundary_purge` in place of `boundary_reap`, with the verbatim refusal text;
    - it sets `BOUNDARY_CHECKED=1` only when no refusal was recorded (declare `BOUNDARY_CHECKED=0` with the other run state);
    - `cleanup_on_exit` adds `[[ "$BOUNDARY_CHECKED" != 1 ]] || boundary_purge >/dev/null 2>&1 || true`.
  - `azdo-self-fix.sh`: the `EXIT` trap in `run_fix_in_boundary` also runs `boundary_purge >/dev/null 2>&1 || true` after removing `SF_TMP`.
- [ ] **Step 4: Run** `bash tests/run-all.sh` and `just lint`. Expected: all pass.
- [ ] **Step 5: Commit.** `git commit -m "feat(azdo): purge agent state before each seed, at preflight and on exit (#627)"`

### Task 6: Image — root-owned CLI and a home the agent cannot write

**Files:**
- Modify: `docker/azp-agent/Dockerfile`
- Test: `tests/run-azp-agent-dockerfile-tests.sh`

**Interfaces:**
- Consumes: the paths in Global Constraints (Tasks 3–4 default to them).

- [ ] **Step 1: Write the failing tests** (invert, don't just edit).
  - Replace `dockerfile_installs_claude_for_awf_agent` with `dockerfile_installs_claude_root_owned`. Exactly one `RUN` of `install-claude-cli.sh` sits under `USER 0` and contains `HOME=/opt/awf-agent-cli`. Zero sit under `USER 1001` (use `runs_under_user`).
  - Add `dockerfile_cli_not_agent_writable`: a `RUN` contains `chmod -R go-w /opt/awf-agent-cli`.
  - Add `dockerfile_agent_home_root_owned`: a `RUN` sets `/home/awf-agent` to `root:root` and `0755`, and creates `/home/awf-agent/ws` and `/home/awf-agent/home` owned by `awf-agent` with mode `0700`. Checking for `install -d -o awf-agent -g awf-agent -m 0700` naming both paths is acceptable.
  - Replace the mutation `mutate_drop_awf_agent_claude_install` with `mutate_install_claude_as_awf_agent`, which moves the install back under `USER 1001`. The negative case must make `dockerfile_installs_claude_root_owned` fail.
  - Add `mutate_agent_home_owned_by_agent`, which changes the home `chown` to `awf-agent`. It must make `dockerfile_agent_home_root_owned` fail.
- [ ] **Step 2: Run** `bash tests/run-azp-agent-dockerfile-tests.sh`. Expected: the new cases FAIL.
- [ ] **Step 3: Implement in the `base` stage.**
  - In the `awf-agent` `useradd` block:
    - `chown root:root /home/awf-agent && chmod 0755 /home/awf-agent`;
    - delete the skeleton dotfiles (`rm -f /home/awf-agent/.bash* /home/awf-agent/.profile`);
    - `install -d -o awf-agent -g awf-agent -m 0700 /home/awf-agent/ws /home/awf-agent/home`.
  - Replace the `USER 1001` block with a root `RUN HOME=/opt/awf-agent-cli bash /opt/agent-workflow/scripts/install-claude-cli.sh && chmod -R go-w /opt/awf-agent-cli`. It runs before `USER 1000`, while the build is still root.
  - Update the comments: the "installed as itself" text becomes "root-owned, outside every path awf-agent can write (#627)".
- [ ] **Step 4: Run** `bash tests/run-all.sh` and `just lint`. Expected: all pass. If `hadolint` runs in lint, it stays green.
- [ ] **Step 5: Commit.** `git commit -m "feat(azdo): install the agent CLI root-owned and lock the agent home (#627)"`

### Task 7: Operator docs and ADR-024 amendment

**Files:**
- Modify: `docs/AZDO-PIPELINE-SETUP.md` (section `## 13. Agent user boundary` and its `### Layer-3 check after a rebuild`)
- Modify: `docs/DECISIONS.md` (append to `## ADR-024`)

**Interfaces:**
- Consumes: every name and path from Tasks 1–6.

- [ ] **Step 1: Update §13.** Anchor every edit to a heading, never a line number.
  - In the "What the rebuild adds" list:
    - the CLI is root-owned under `/opt/awf-agent-cli`;
    - `/home/awf-agent` is root-owned, with `ws/` and `home/` the agent's.
  - Item 3: `$HOME` is a fresh per-workspace directory under `/home/awf-agent/home/`.
  - Add one paragraph: every new workspace and the end of every run purge all agent workspaces, homes and the agent's temp files, and the rebuild moves the boundary protocol to `3`. A stale image is refused at preflight with `the agent user boundary is not available: ...`.
  - Layer-3 check: add `ls -l "$(command -v claude)"` (expected root) and `touch /opt/awf-agent-cli/x` (expected permission denied).
- [ ] **Step 2: Append an amendment to ADR-024** dated 2026-12-19. It covers:
  - the within-job threat (retries, implement→self-fix, self-fix iterations) and the cross-job case without `--rm`/`--once`;
  - the three mechanisms;
  - why deletion is `awf-agent-reap --purge` (kill before delete, no fourth sudoers command) and why `HOME` is not inside the workspace (`commit` runs `add -A`).
- [ ] **Step 3: Run** `bash tests/run-all.sh`. Expected: all pass, including any doc-pinning tests that read §13.
- [ ] **Step 4: Commit.** `git commit -m "docs(azdo): document the fresh agent home and purge (#627)"`
