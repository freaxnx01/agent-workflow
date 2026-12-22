# App token expires during long agent runs (#974)

Status: **partially blocked.** Part A, the prompt rule, is specified and planned. Part B,
keeping a valid token for agent steps longer than 60 minutes, is a credentials decision
for a human. Enrichment ran headless (`/enrich --quick --headless`) and handed the issue
over with `needs-human`.

## Problem

`agent-implement.yml` mints one GitHub App installation token per job
(`Mint pipeline App token`, `.github/workflows/agent-implement.yml:501-538`). An
installation token is valid for **1 hour** and cannot be extended. The same token is:

- persisted by `actions/checkout` (`agent-implement.yml:566-575`) as a static
  `http.https://github.com/.extraheader` in `.git/config`, which `git push` sends;
- passed as `GH_TOKEN` to the agent step (`agent-implement.yml:883`, `:975`, `:1018`),
  fixed in the step's env when the step starts;
- used by post-agent steps such as `Verify or recover PR` (`agent-implement.yml:1228`).

Agent steps can run much longer than an hour. `claude-timeout-minutes` defaults to 10
(`agent-implement.yml:83-96`), but game-rhyflitzer sets 100 with a 120-minute job cap.
The OpenCode step has **no** step-level `timeout-minutes` at all
(`agent-implement.yml:1001-1093`), so only the job cap bounds it.

### Measured: the mint-to-agent gap is ~30 seconds

Step timestamps from game-rhyflitzer runs cited in the issue:

| Run | Mint | `Run OpenCode` start | `Run OpenCode` end |
|---|---|---|---|
| 49367778738 | 19:03:40 | 19:04:09 (+29 s) | 20:06:01 |
| 49603703233 | 17:32:57 | 17:33:22 (+25 s) | 18:53:43 |

The first auth failure in run 49367778738 was ~61 minutes into the agent, about 60
minutes after the mint, which matches a 1-hour expiry. **Moving the mint closer to the
agent step buys under a minute and is not a fix.**

### Why the run then dies

After the first `401` the agent goes looking for credentials (`~/.git-credentials`,
`~/.config/gh/hosts.yml`, `env | grep TOKEN`). That touches paths outside the work dir,
the run ends as `error_agent_cut_off` (`scripts/adapt-opencode-result.sh:124`), and
`scripts/classify-failure.sh:135-141` classes it `transient` and retries. The retry can
die the same way.

## Part A — the agent stops on an auth failure (unblocked)

Add one paragraph to the GitHub branch of the closing instructions in
`scripts/build-agent-prompt.sh` (the `else` branch at `:145-149`): when `git push` or
`gh` fails with an authentication error (`401`, `Bad credentials`,
`could not read Username`), the agent stops and does not look for other credentials.
Its work is already committed. It ends with a closing message that names the failed
command and its error. The Azure DevOps branches are left alone: the pipeline-mode one
already tells the agent not to push, and the other uses a different auth path.

This does not stop the failure. It turns a long credential hunt that ends in
`error_agent_cut_off` into a short run whose last message states the cause.

## Part B — a token valid for the whole agent step (⛔ blocked)

Every option either gives the agent's environment a credential it does not have today,
or changes a public input of the `@v2` reusable workflow:

1. **Mint on demand.** A `git` credential helper plus a `gh` wrapper that mint a fresh
   installation token when the cached one is near expiry. This needs
   `PIPELINE_APP_PRIVATE_KEY` reachable from the agent's step. The agent runs as the
   same OS user, so it can read the key: it could mint tokens without the #592 F8
   scoping (`agent-implement.yml:530-538`), and the key is long-lived. This contradicts
   the "an installation token must never travel" design that every job follows
   (`agent-implement.yml:1375`, `:1768`, `:2073`, `:2380`). It also has to replace
   checkout's static `extraheader` (set `persist-credentials: false` and configure the
   helper), because a credential helper alone is never asked while that header is
   present.
2. **Refresh sidecar.** A background process started before the agent holds the key
   and rewrites the token into a file that the helper and `gh` wrapper read. The key
   stays out of the agent's env, but it is still readable via `/proc/<pid>/environ` or
   the sidecar's files by the same user. The exposure is about the same as option 1,
   with more moving parts.
3. **Cap the agent step below the token lifetime.** Clamp `claude-timeout-minutes` to
   about 55 and add the missing step timeout to `Run OpenCode`. No new credential, but it
   silently overrides a consumer's explicit `claude-timeout-minutes: 100`, which changes
   the meaning of a public input. A 6-task plan with browser tests (game-rhyflitzer's
   reason for 100) would then end as `error_agent_timeout`, which is not retried
   (`classify-failure.sh:142-147`). Its pushed work would remain on the PR.
4. **Hand the push to the pipeline.** The agent commits only. A post-agent step mints a
   fresh token and pushes and opens the PR, as the Azure DevOps pipeline mode does
   (`build-agent-prompt.sh:124-135`). This is the largest change: the GitHub contract
   ("Commit and push after every task", "Open the draft PR after the first task") and
   `verify-or-recover-pr.sh` both assume the agent pushes.

Which one, or which combination (for example 3 now and 4 later), is a human decision.
It is recorded as ⛔ in the issue's Assumptions block.

## Out of scope

- Changing `classify-failure.sh`'s retry of `error_agent_cut_off`. Once Part A ships,
  auth-failure runs should no longer end in that subtype. Whether a new subtype is
  wanted depends on Part B.
- The Claude path's exposure. It is the same token, and the issue suspects it is hidden
  by `error_max_turns`. Part A's prompt rule covers both agents. Part B's fix would also
  apply to both.
