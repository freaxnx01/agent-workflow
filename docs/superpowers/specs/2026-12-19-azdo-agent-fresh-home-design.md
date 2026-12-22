# Agent user boundary: no state survives from one agent call to the next (#627)

**Issue:** #627, follow-up from the review of #626 (#591, ADR-024).
**Status:** approved in headless quick mode (`/enrich 627 --quick --headless`).

## Problem

The ADO image installs the Claude CLI **as `awf-agent`**, into
`/home/awf-agent/.local/bin` (`docker/azp-agent/Dockerfile`, the `USER 1001`
block). `awf-agent-run` starts every agent with `HOME=/home/awf-agent`
(`docker/azp-agent/boundary/awf-agent-run:40,78`). Both the binary and the
home are writable by the agent. One poisoned agent call can:

- replace the CLI binary,
- drop hooks, settings or `CLAUDE.md` under `~/.claude/`,
- write `~/.gitconfig`, which `awf-agent-git` reads because it runs git as
  `awf-agent`. Its `-c` overrides cover hooks and fsmonitor only.

Every later agent call that runs as `awf-agent` then executes that. Workspaces
under `/home/awf-agent/ws/` are never deleted either, so an earlier workspace
stays readable.

### Where "later" actually is

The issue describes a long-lived container. The documented deployment is not
one: `azp-agent-start.sh:154` runs `run.sh --once`, and the unit runs
`docker run --rm` (`docker/azp-agent/azp-agent.service.example:30`). Each job
gets a fresh container. The window that is open today is **inside one job**,
where several agent calls run one after another as the same uid with the same
home and the same CLI:

- retry attempts in `attempt_loop` (`scripts/implement-azdo.sh`, the
  `while true` loop, with `RUN_ATTEMPT` incremented);
- the implement agent, then the self-fix agent (`review_draft_pr` →
  `run_self_fix`);
- self-fix iteration N, then iteration N+1 (`azdo-self-fix.sh`,
  `run_fix_in_boundary`).

A later call can be a different agent role, and in the self-fix case its
commit is what the driver pushes. Cross-job persistence becomes real as soon
as an operator runs the image without `--rm`/`--once`, for example with a
compose `restart: always`. The image does not enforce either, so this design
closes both.

## Goal

No file an agent call writes may be read or executed by a later agent call:

1. the CLI is root-owned and outside every path `awf-agent` can write;
2. every workspace gets its own fresh `HOME` (and `TMPDIR`), which is not
   inside the git workspace;
3. the driver deletes every agent workspace, home and temp file before each
   new workspace is seeded, at preflight, and on exit.

### Non-goals

- The local (terminal) run of `implement-azdo.sh`. It has no boundary and
  stays unchanged.
- The GitHub pipeline.
- Validation jobs (ADR-026 already keeps them off this registration).
- Network egress and anything else the agent can do *during* its own call.

### Anti-goals

- The agent's `~/.claude`, `.claude.json` or NuGet cache must not end up in
  the PR. This is why `HOME` must not be inside the workspace:
  `awf-agent-git commit` runs `add -A` (`awf-agent-git:104`).
- The purge must never delete anything outside the agent's own roots. It must
  never follow a symlink out of them. In a test it must never touch the
  developer's `/tmp`.

## Approaches

**Deletion mechanism**

- **A: `awf-agent-reap --purge` (chosen).** It kills every agent process the
  way reap already does, and only then deletes. Kill-before-delete is the
  correct order: a live process cannot recreate a file after it is removed.
  Reap already refuses to run unless the caller is `awf-agent` (or
  `AWF_REAP_TEST=1`). Sudoers stays at three entry points.
- **B: a new `awf-agent-git <ws> remove` verb.** It is scoped to one
  workspace, so a separate whole-root wipe is still needed at preflight. It
  does not kill first, so a surviving process could write back.
- **C: a fourth entry point.** It widens the sudoers rule for no gain over A.

**HOME location**

- **Sibling root (chosen).** The home is `/home/awf-agent/home/<workspace
  basename>`. `seed` creates it together with the workspace.
- **Inside the workspace.** Rejected because of the `add -A` anti-goal above.
- **`mktemp` inside `awf-agent-run`.** Rejected: `awf-agent-run` `exec`s the
  CLI, so it cannot clean up after itself. The home would also outlive its
  workspace with no name linking the two.

**CLI location**

- **Root-owned install under `/opt/awf-agent-cli` at build time (chosen).**
  The native installer puts the binary under `$HOME/.local/`. Running it as
  root with `HOME=/opt/awf-agent-cli` gives a root-owned tree outside every
  path `awf-agent` can write.

## Design

### Image (`docker/azp-agent/Dockerfile`)

- `/home/awf-agent` becomes `root:root`, mode 0755, with no agent-writable
  dotfiles. Remove the skeleton files `useradd --create-home` copied, or make
  them root-owned.
- Inside it, two agent-owned dirs, `awf-agent:awf-agent` 0700:
  - `ws/` (as today);
  - `home/` (new: the per-workspace homes).
- The `USER 1001` CLI install is replaced by a root install with
  `HOME=/opt/awf-agent-cli`, followed by `chmod -R go-w /opt/awf-agent-cli`.
  No `RUN` of `install-claude-cli.sh` remains under `USER 1001`.

### `awf-agent-git seed`

Seed creates `$AWF_HOME_ROOT/<basename workspace>` with mode 0700, and
`tmp/` inside it, before it clones. It refuses (exit 2) when that home
already exists, the same way it already refuses an existing workspace.
`AWF_HOME_ROOT` defaults to `/home/awf-agent/home`. Tests can override it the
same way they override `AWF_WS_ROOT`; sudo's `env_reset` drops it in the
image.

### `awf-agent-run`

- `HOME` is `$AWF_HOME_ROOT/<basename workspace>`, and `TMPDIR` is `$HOME/tmp`.
  The run refuses (exit 2) when the home does not exist: no seed, no run.
- New constant: `DISABLE_AUTOUPDATER=1`. The root-owned CLI could not update
  itself anyway, and the updater must not try to write into `$HOME`.
- `AWF_AGENT_CLAUDE` defaults to `/opt/awf-agent-cli/.local/bin/claude`.

### `awf-agent-reap --purge`

1. Kill as today (three rounds). If a process survives, print the count and
   exit 1. Nothing is deleted while a process lives.
2. For every entry directly under `AWF_WS_ROOT` and `AWF_HOME_ROOT`:
   `chmod -R u+rwx` without following symlinks (an agent can leave a 0000
   directory), then `rm -rf --one-file-system`. `rm -rf` does not follow
   symlinks inside the tree it removes.
3. For every directory in `AWF_PURGE_TMP_DIRS` (default
   `/tmp:/var/tmp:/dev/shm`): delete every top-level entry owned by the
   caller's uid. Use `find -P <dir> -mindepth 1 -maxdepth 1 -user <uid>`, then
   the same chmod + rm.
4. Print `0` and exit 0 when steps 2–3 left nothing behind. Otherwise exit 3
   and say on stderr what is left.

**Test safety.** When the caller is not `awf-agent` (`AWF_REAP_TEST=1`),
`--purge` refuses with exit 2 unless `AWF_WS_ROOT`, `AWF_HOME_ROOT` and
`AWF_PURGE_TMP_DIRS` are all set explicitly. Inside a user namespace the
developer's own files appear as the test's uid, so a default `/tmp` would be
the developer's.

### Protocol

`AWF_PROTOCOL` moves from 2 to 3 in all three entry points, in
`AWF_BOUNDARY_PROTOCOL` in `scripts/lib/agent-boundary.sh`, and in the three
test doubles. A stale image then fails preflight with
`the agent user boundary is not available: ... protocol ...`. #641 set this
precedent when it moved the protocol to 2 (`docs/AZDO-PIPELINE-SETUP.md`
§14).

### Driver (`scripts/lib/agent-boundary.sh` and callers)

- New `boundary_purge`. It runs `awf-agent-reap --purge` through
  `boundary_sudo`, returns 0 on success and 1 otherwise, with one stderr line
  naming the cause.
- `boundary_seed` calls `boundary_purge` first and fails with
  `agent boundary: could not purge the earlier agent state` when the purge
  fails. Every new workspace therefore starts with no earlier workspace, home
  or temp file present, whichever caller seeds it. The existing callers
  already map a seed failure to an evidence error or a self-fix stop.
- `preflight_boundary` (`implement-azdo.sh`) calls `boundary_purge` instead
  of `boundary_reap`. On failure the refusal text is:
  `an agent process or agent state from an earlier run could not be removed`.
- On exit:
  - `cleanup_on_exit` in `implement-azdo.sh` runs `boundary_purge`
    (best-effort, output dropped). It does so only when the run is in
    pipeline mode **and** preflight accepted the boundary, tracked with a new
    `BOUNDARY_CHECKED=1` set at the end of a successful `preflight_boundary`.
  - The self-fix `EXIT` trap in `azdo-self-fix.sh` purges too, once
    `run_fix_in_boundary` has started.
- `boundary_reap` (without `--purge`) stays where it is, after each agent
  call and before collect. Collect still needs the workspace.

### Docs

- `docs/AZDO-PIPELINE-SETUP.md` §13:
  - the "What the rebuild adds" list (root-owned CLI under
    `/opt/awf-agent-cli`, `/home/awf-agent` root-owned with `ws/` and
    `home/`);
  - item 3 (`$HOME` is now a fresh per-workspace dir, not
    `/home/awf-agent`);
  - a sentence that the rebuild moves the protocol to 3;
  - the Layer-3 check gains two lines: `ls -l "$(command -v claude)"` shows
    root, and `touch /opt/awf-agent-cli/x` is denied.
- `docs/DECISIONS.md`: an amendment under ADR-024 (dated 2026-12-19). It
  records the within-job threat, the three mechanisms, and why the deletion
  is `reap --purge`.

## Acceptance

- Built image: the CLI binary and every directory above it are root-owned and
  not writable by `awf-agent`. `/home/awf-agent` itself is root-owned.
- `awf-agent-run` gives the agent `HOME=$AWF_HOME_ROOT/<ws>`,
  `TMPDIR=$HOME/tmp` and `DISABLE_AUTOUPDATER=1`, and refuses when the home
  is missing.
- `awf-agent-git seed` creates the home and refuses when it already exists.
- `awf-agent-reap --purge` deletes all of these, and refuses in test mode
  without explicit roots:
  - workspaces;
  - homes, including a 0000 subdirectory;
  - the uid's temp entries;
  - a symlink pointing outside, removed without touching its target.
- Driver: `boundary_seed`, `preflight_boundary`, `cleanup_on_exit` and the
  self-fix `EXIT` trap purge as described. A failed purge fails the seed and
  refuses preflight.
- Protocol 3 everywhere. All tests (`just test`), `actionlint` and
  `shellcheck` pass.

## Left to the builder

- Exact stderr wording beyond the lines quoted above.
- Whether the skeleton dotfiles are removed or just chowned to root.
