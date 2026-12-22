# Azure DevOps Pipeline Agent Setup

How to run the hardened self-hosted Azure Pipelines agent that executes the
`ai-implement` trigger. The agent runs one job per container, from a pinned and
hash-verified agent version. Replace `<org>`, `<pool>`, `<project>`, `<name>`,
`<volume>`, `<image>` and `<agent-host>` throughout. To move a repository that
runs the GitHub pipeline today, follow the [cutover runbook](AZDO-CUTOVER.md),
which orders these sections against the GitHub-side steps.
For how issues, milestones, labels and PRs map between the two forges, see
[GITHUB-VS-AZDO.md](GITHUB-VS-AZDO.md).

## 1. Build the image

From the repo root:

```bash
docker build -f docker/azp-agent/Dockerfile -t <image> .
```

The Dockerfile pins the base image digest, `AZP_AGENT_VERSION` and
`AZP_AGENT_SHA256`. Bump the version and its SHA-256 together, and the base
digest by hand.

A build with no `--target` is the default image, unchanged. The `dotnet`
variant adds a pinned .NET SDK on top of it:

```bash
docker build -f docker/azp-agent/Dockerfile --target dotnet -t <image>-dotnet .
```

The variant is a superset of the default image. It sets
`AWF_TOOLCHAIN=dotnet`, which section 10 uses to route jobs to it.

Both variants carry the agent user boundary: the agent runs as `awf-agent`, not
as the pipeline user. An existing deployment needs this rebuild before an
`ai-implement` run will start at all — see section 13.

Bump `DOTNET_SDK_VERSION` and `DOTNET_SDK_SHA512` together. Read both from the
channel's `releases.json`: in `releases[].sdk.files[]` (also
`releases[].sdks[].files[]`), the entry named `dotnet-sdk-linux-x64.tar.gz`,
field `hash` (SHA-512). A mismatch fails the build.

## 2. Register the agent once

Registration needs a PAT with *Agent Pools (read, manage)*. Keep it out of the
long-running unit: register in a one-shot container, with the PAT in a mode-600
env file that is deleted afterwards, on a fresh volume.

```bash
(
  umask 077
  trap 'shred -u azp.env 2>/dev/null || rm -f azp.env' EXIT
  cat > azp.env <<'EOF'
AZP_URL=https://dev.azure.com/<org>
AZP_TOKEN=<pat>
AZP_POOL=<pool>
AZP_AGENT_NAME=<name>
EOF
  docker volume create <volume>
  docker run -d --rm --name <name>-reg --env-file azp.env -v <volume>:/azp/agent <image>
)
```

The `trap` is scoped to the subshell, so it deletes the env file as soon as
the block finishes. `docker run -d` returns once the container has started and
already holds its environment, so the file is not needed any longer. Confirm
with `ls azp.env` that it is gone.

The container registers the agent, then listens for a single job
(`run.sh --once`). Watch it until *Listening for Jobs* appears, then stop it:

```bash
docker logs -f <name>-reg
docker kill <name>-reg
```

The agent ignores SIGINT and SIGTERM, so Ctrl+C or a plain `docker stop` does
not end it promptly; `docker kill` does. If a job happened to be queued, it may
run in this container first, which is harmless. Either way the registration is
on the volume, and the unit's first start works without any `AZP_*` variable.
Revoke the PAT afterwards.

## 3. Install the unit

```bash
sudo cp docker/azp-agent/azp-agent.service.example /etc/systemd/system/<name>.service
sudoedit /etc/systemd/system/<name>.service   # fill in the placeholders
sudo systemctl daemon-reload
sudo systemctl enable --now <name>.service
```

The unit passes no `AZP_*` variable and no secret. Exit codes 64 (registration
or variable missing), 65 (SHA-256 mismatch) and 66 (version drift) stop the
restart loop; check `journalctl -u <name>`.

For the unit of a second, dotnet agent, see section 10.

## 4. Pool setting

In *Organization settings > Agent pools > `<pool>` > Settings*, turn
**auto-update off**. The agent version is pinned by the image; an in-place
update would defeat the hash check and trip exit 66.

## 5. Repository permissions

Grant the project's build service identity on the repository:

- Contribute
- Create branch
- Contribute to pull requests

and on the work item area: **Edit work items in this node**.

Do **not** grant it *Queue builds* on any pipeline. That is the default:
verified live, a queue attempt with the job token was refused with `TF215106`.
With that permission the agent could run any pipeline's YAML from a branch it
pushed itself, which bypasses the CI-trigger override in sections 7 and 9.2.

### 5.1 Workflow tags

Create the tags agent-workflow writes before the first run, from a checkout of
the consumer repository:

```bash
AZURE_DEVOPS_EXT_PAT=<pat> bash <agent-workflow>/scripts/ensure-azdo-tags.sh
```

It defines `ai-implement` (or `TRIGGER_TAG`), `enrichment-ongoing`, `parked`
and `roadmap` through the Tagging API and is safe to re-run. A human tags work
items by hand, so `ai-implement` has to exist before anyone can pick it. A tag
write by the commands also creates a missing definition and retries once when
Azure DevOps answers `TagDefinitionNotFoundException`
([live notes](ai-notes/2026-12-22-azdo-tag-definition-missing.md)).

## 6. Branch policy

On the default branch, **require a pull request** and give the build service
**no bypass** (no *Bypass policies when pushing / completing pull requests*).
The agent must only ever propose changes.

## 7. Pipeline variables

Set on the pipeline (not in YAML):

- `TAGGER_ALLOWLIST` — who may trigger the agent by tagging.
- `AGENT_WORKFLOW_REF` — the pinned agent-workflow commit SHA to clone.
- `CLAUDE_CODE_OAUTH_TOKEN` — mark **secret**.
- `MAX_ATTEMPTS` — optional, default 2. See section 11.
- `IMPLEMENT_TIMEOUT_MIN` — optional, default 45. See section 11.
- `AI_REVIEW` — optional, default 1. `0` skips the AI review. See section 12.
- `SELF_FIX` — optional, default 0. `1` lets the agent fix what the review
  found. See section 12.
- `SELF_FIX_MAX_ITERATIONS` — optional, default 2. See section 12.
- `AWF_NUGET_FEEDS` — optional, empty by default. Private NuGet feeds to
  restore before the agent starts. See section 14.
- `AWF_NUGET_RESTORE` — optional, empty by default. What that restore restores,
  for a repo whose solution or project is not at the root. See section 14.2.

Leave *Let users override this value when running this pipeline* **off** for
each of them.

`CLAUDE_CODE_OAUTH_TOKEN` is the only credential the agent itself receives; the
boundary of section 13 drops every other variable from its environment, the
Azure DevOps token included. A logged-in CLI session instead of this token does
not work in pipeline mode.

Also override the YAML CI trigger on this pipeline: *Pipelines > (pipeline) >
Edit > ... > Triggers > Continuous integration*, tick **Override the YAML
continuous integration trigger from here** and leave **Enable continuous
integration** unticked. Without it, the pipeline's CI trigger is read from the
YAML on the pushed branch, so a branch the agent pushed could queue this
pipeline with its own YAML, and this pipeline holds the Claude token. The
webhook resource trigger is not the CI trigger and is unaffected.

## 8. Service hook and webhook connection

1. *Project settings > Service connections*: create an **Incoming WebHook**
   connection named `aiImplementHook`.
2. *Project settings > Service hooks*: create a subscription on
   **Work item updated**, with the field filter **Tags** and an area filter,
   targeting the webhook:

   ```text
   https://dev.azure.com/<org>/_apis/public/distributedtask/webhooks/aiImplementHook?api-version=6.0-preview
   ```

3. The pipeline YAML calls `scripts/azdo-pipeline-run.sh` and, on failure,
   `scripts/azdo-report-failure.sh`.

## 9. PR build validation

The agent opens a PR; this section makes a **build validation** run gate it
before a human merges. The pipeline is separate from the `ai-implement` one and
holds no secrets. It also runs on its own agent pool, so no PR's code ever runs
on the agent registration that takes `ai-implement` jobs — see *Run validation
on its own pool* below.

### 9.1 Add the pipeline file

Copy `templates/azdo/pr-validation.yml` to `azure-pipelines-pr.yml` in the repo
root and edit only the build/test step. Do this through a human PR: the
driver refuses to push or open a PR for agent changes to pipeline files
(see 9.4).

### 9.2 Create the pipeline

1. *Pipelines > New pipeline > Azure Repos Git > Existing YAML file*, and pick
   `azure-pipelines-pr.yml`.
2. Create it with **no secret** variables and link **no** variable group. Never
   put `CLAUDE_CODE_OAUTH_TOKEN` here. Variables are per pipeline, so this one
   inherits nothing from the `ai-implement` pipeline. Only these non-secret
   variables belong here, and only for a repo with private feeds (9.6):
   `AGENT_WORKFLOW_REF`, `AWF_NUGET_FEEDS`, `AWF_NUGET_RESTORE` and, when the
   default branch is not `main`, `AWF_DEFAULT_BRANCH`.
3. Turn on *Project settings > Pipelines > Settings > Limit job authorization
   scope to current project*.
4. Authorize the pipeline on the **validation** pool: *Project settings > Agent
   pools > `<validation-pool>` > Security > Pipeline permissions*, or approve
   the prompt on its first run. Not on `<pool>` — that pool admits only the
   `ai-implement` pipeline (*Run validation on its own pool*). Until it is
   authorized, every validation build stays *not started*, and the policy waits
   on it indefinitely.
5. *Pipelines > (pipeline) > Edit > ... > Triggers > Continuous integration*:
   tick **Override the YAML continuous integration trigger from here** and
   leave **Enable continuous integration** unticked. Through the REST API this
   means removing the `continuousIntegration` entry from the build definition's
   `triggers`. Otherwise the CI trigger is read from the YAML on the pushed
   branch, and an agent-pushed branch could queue this pipeline with no PR.

A build service token is still issued to the job, but no step sees it unless it
is mapped. The template maps it into one step only — the private-feed restore
of 9.6, which runs agent-workflow's own code and is skipped entirely while
`AWF_NUGET_FEEDS` is empty or unset. For a repo without private feeds the
template therefore still maps nothing.

### 9.3 Require it on the default branch

*Repos > Branches > `<default>` > Branch policies > Build validation > +*:

- pick the pipeline;
- set Trigger to **Automatic**;
- set Policy requirement to **Required**;
- set Build expiration to **Immediately when `<default>` is updated**.

`pr:` in YAML is ignored on Azure Repos, which is why the template says
`pr: none`. The branch policy is what queues the run.

### 9.4 Pipeline files are changed by humans

An `ai-implement` run whose changes touch any of these globs fails before the
push and opens no PR. Its log names the files:

- `azure-pipelines*.yml`
- `azure-pipelines*.yaml`
- `.azure-pipelines/**`
- `.azuredevops/**`

A glob without `/` matches the file name at any depth; a glob with `/` matches
the full repo-relative path. To protect more paths, set the pipeline variable
`PIPELINE_FILE_GLOBS` (comma-separated, for example
`build/*.yml,deploy/**`). It is additive only: it cannot remove the defaults.

Files pulled in with `template:` are as privileged as the root YAML, so add
their paths to `PIPELINE_FILE_GLOBS`. It must be a plain (non-secret)
variable: secret variables are not mapped into the script's environment, so a
secret value is silently ignored.

The work-item failure comment only links the run; the offending files are named
in the run log. The run also fails, closed, when the diff against the default
branch cannot be computed (guard return code 2).

Limitation: with the CI-trigger override from 9.2 and section 7 in place, a
branch the agent pushed itself queues no pipeline, and the build service cannot
queue one (section 5). The residual risk is a PR from such a branch, because
build validation runs the PR's YAML. A human may open that PR, or the agent may
open one itself, since section 5 grants it *Contribute to pull requests*. Its
drafts are not validated until a human publishes them (9.5). So check a PR's
diff for pipeline files before publishing it. The exposure is small: the
validation job holds no secret beyond the build-service token the agent already
has.

### 9.5 Draft PRs

The policy does **not** queue a build while the PR is a draft. Its status stays
*queued* with no build attached. Publishing the PR queues the build at once.
This was observed live: the agent's draft PR had no build after several
minutes, and the build started as soon as the PR was published.

The agent's PRs are always drafts, so validation runs when a human publishes
the PR, which is also when the policy starts to gate completion. This is
intended. Do not let the agent publish its own PRs to get an earlier build.

### 9.6 Private feeds

A repo whose build needs a package that only a private Azure Artifacts feed
serves cannot restore in this pipeline: it maps no credential, because it runs
code from the PR. With a required build-validation policy every one of its PRs
would be red. The template's two trusted steps solve that without handing the
PR's code a token (#699).

**What they do.** The first clones agent-workflow at the pinned
`AGENT_WORKFLOW_REF`. The second — the only step of this pipeline that holds
`System.AccessToken` — runs `scripts/azdo-pr-feed-restore.sh`, which restores
into `/var/cache/awf-nuget` exactly as the implement run does (section 14) and
then sets `NUGET_FALLBACK_PACKAGES` for the build step. The build step itself
gets no token and no clone; it reads the private packages out of that folder.
A final `always()` step empties the folder again, so nothing private outlives
the job.

**Why the target branch.** For a PR build Azure DevOps checks out
`refs/pull/<n>/merge`, a merge commit whose **first parent** is the target
branch's tip at merge time. That parent is the seed: a commit the policy
already vouched for, which is why the restore may evaluate its MSBuild logic
while the token is set. Nothing from the PR is ever evaluated. The template's
`fetchDepth: 2` is what makes that parent available.

`fetchDepth: 2` is in every copy of the template, with or without private
feeds, and makes the checkout shallow. A repo without private feeds whose build
needs history — GitVersion, MinVer, Nerdbank.GitVersioning — may drop the line.

**Variables.** On the validation pipeline (9.2), all non-secret:

- `AGENT_WORKFLOW_REF` — the same pinned SHA as the `ai-implement` pipeline.
- `AWF_NUGET_FEEDS` — the same value as section 14.1. Leave it unset and both
  steps are skipped, which is the behaviour of a repo without private feeds.
- `AWF_NUGET_RESTORE` — only if section 14.2 applies.
- `AWF_DEFAULT_BRANCH` — only if the default branch is not `main`: its short
  name, for example `master`, not `refs/heads/master`. Azure DevOps does not
  report the default branch to the job, so without it the restore takes `main`
  and refuses every PR to any other branch.

A step cannot shield itself from a pipeline variable: Azure DevOps drops an
`env:` entry whose value is empty, so `NAME: ''` in the YAML leaves an inherited
variable of that name in place (#725). The scripts' `AWF_TEST_*` test hooks are
therefore ignored unless the tests pass `--test-hooks` on the command line,
which the template never does.

**No extra permission.** Both pipelines run as the same project build service,
so the **Feed Reader** role granted in 14.3 already covers this one.

**Preconditions.**

- **A fresh agent per job**, as in
  `docker/azp-agent/azp-agent.service.example`. The validation pipeline has no
  user boundary: the PR's build step runs as the same user as the token-holding
  step. Within one job the order protects the token; across jobs it does not,
  so an earlier job must not be able to leave anything behind for the next
  one's trusted step to pick up. Both trusted steps run hermetically — a fresh
  `HOME`, no global or system git config, a fixed `PATH`, MSBuild user imports
  and NuGet plugins off, and the entry point refuses a `dotnet` this user can
  write — which reduces the damage when the precondition is not met, but does
  not remove the precondition.
- **The PR targets the default branch.** The restore refuses otherwise:
  a PR retargeted onto an agent-pushed branch would make agent-written code
  the seed.
- **The agent has the .NET SDK and the package folder**, which is the `dotnet`
  image of 14.4 — the same one the implement pipeline needs.
- **The repo's tracked `nuget.config` must not list the private feed.** The
  untokened build would otherwise ask the feed for every package that is not
  in the fallback folder and fail with `NU1301` — see 14.5 for the
  `packageSourceMapping` that avoids this.

**The limitation.** A PR that **adds** a private package, or **raises** its
version, stays red: the new package is not on the target branch, so the
restore never fetched it and the build cannot. Such a PR needs a human with
*Bypass policies when completing pull requests* to complete it with an
override. Add the package to the default branch first and the next PR is green
again.

**When the step refuses.** The log line says which kind of problem it is:

- `pr feed restore: <cause>` — an input was refused and nothing was restored:
  a feed URL that is not an Azure DevOps one (14.1), an `AWF_NUGET_RESTORE`
  entry that is not a relative solution or project path (14.2), a cache folder
  that is a symlink or not owned by the job user (rebuild the image), a build
  that is not a PR merge commit (someone queued the pipeline by hand), a PR
  that does not target the default branch (or a default branch other than
  `main` without `AWF_DEFAULT_BRANCH`), a `dotnet` that this user can write,
  or an MSBuild/NuGet file above `Agent.TempDirectory` left by an earlier job.
- `private feed restore: <cause>` — there was nothing to restore, so the Feed
  Reader role is not the cause. Set `AWF_NUGET_RESTORE` (14.2).
- `private feed restore failed (<feed>): check that the build service has the
  Feed Reader role on the feed` — the restore itself failed. Same checklist as
  14.6; `dotnet restore`'s own error is in the log just above the line.

A refusal fails the validation build, so a PR is never merged on the strength
of a build whose private packages were missing.

### 9.7 Run validation on its own pool

The validation pipeline runs the PR's own YAML, and its build step runs as the
agent's user. That user owns `/azp/agent`, the volume the unit in section 3
keeps across jobs, which holds the agent binaries and the registration files
`.credentials` and `.credentials_rsaparams`. PR code can read those two and
impersonate the agent from anywhere — the impersonating agent then receives the
next job on that registration, an `ai-implement` one with its secrets — or
rewrite the binaries the next job runs.

The section 13 boundary does not cover this. It protects an implement run from
the agent *it* starts, not from a job that ran earlier on the same
registration. Nor does the `pool:` value in the PR's YAML: the PR controls that
file (9.4). The separation has to be enforced by Azure DevOps, which is what
the pool permissions below do.

**Set up a second agent**, exactly as in 10.1: its own `<name>` (for example
`<name>-validation`) and so its own `AZP_AGENT_NAME`, container name and
`<volume>`, its own one-shot registration from section 2 with
`AZP_POOL=<validation-pool>`, and its own unit from section 3. Never the
implement agent's volume. Use `<image>-dotnet` if the repo's validation builds
.NET (section 10).

> **Warning:** as in 10.1, `scripts/azp-agent-start.sh` registers with
> `--replace`: reusing the implement agent's `<name>` silently replaces it in
> its pool, and that agent stops connecting.

**Then set the pool permissions.** On *Project settings > Agent pools >
`<pool>` > Security > Pipeline permissions*: turn **Grant access permission to
all pipelines** off, and list only the `ai-implement` pipeline. Leaving open
access on is the trap — authorizing `ai-implement` explicitly changes nothing
while every other pipeline is admitted too. On `<validation-pool>`, authorize
the validation pipeline (9.2 step 4).

Check: open a throwaway PR whose `azure-pipelines-pr.yml` says `pool: <pool>`.
Its validation build gets no agent — it stays *not started*, waiting for pool
authorization — and the branch policy stays unsatisfied. Abandon the PR.

**What this does not cover.** The validation agent's own registration is still
readable by the PR's code, and nothing above changes that. Stolen, it yields
validation jobs only, plus whatever those jobs carry: with private feeds
(section 14), the feed-read token the restore step maps in.

## 10. Route .NET jobs to the dotnet agent

Jobs that need the .NET SDK demand it in the pipeline YAML, which lives in the
consumer repo:

```yaml
pool:
  name: <pool>
  demands:
    - AWF_TOOLCHAIN -equals dotnet
```

The agent advertises its environment variables as capabilities, so the
`dotnet` image (which sets `AWF_TOOLCHAIN=dotnet`) matches this demand and the
default image does not. There are two ways to run the variant.

The dotnet image also ships PowerShell, so `pwsh` is on `PATH` for builds that
check or run PowerShell scripts. Its version is pinned and its tarball is
SHA-256 verified at build time, exactly like the SDK, and per 10.3 it is never
installed while a job runs.

The validation agent (9.7, *Run validation on its own pool*) needs the dotnet
image too when the repo's validation builds .NET — it is a separate agent in a
separate pool, so routing within `<pool>` does not reach it.

### 10.1 A second registration

Give the dotnet agent its own `<name>` (for example `<name>-dotnet`), so it
gets its own `AZP_AGENT_NAME`, unit file and container name, plus its own
`<volume>`, its own one-shot registration from section 2 and its own unit from
section 3, using `<image>-dotnet`. One pool
then holds mixed agents: default jobs run on either, .NET jobs only on the
dotnet one.

> **Warning:** `scripts/azp-agent-start.sh` registers with `--replace`. Reusing
> an existing agent's name silently replaces that agent in the pool, and the
> first agent stops connecting.

### 10.2 Switch the existing agent

Change the unit's `<image>` to the dotnet image and restart it. Because the
variant is a superset, default jobs still run. The registration on the volume
is reused, so no new registration is needed.

### 10.3 No SDK install at job time

The SDK is baked into the image, never installed while a job runs. Do not add
`UseDotNet@2` to a pipeline: the version is pinned and hash-verified at build
time.

## 11. Retry, attempt cap and job timeout

A failed attempt is retried inside the same job. The retry policy lives in
`scripts/lib/retry-policy.sh`.

### 11.1 Retry policy

| Class | Attempts in one run | Delay before the retry |
|---|---|---|
| `rate_limit` | 3 | 300 s |
| `transient` (including a timed-out attempt) | 3 | 10 s, 20 s |
| `task_failure` | 2 | 10 s |
| anything else | no retry | — |

A timed-out attempt (exit 124 or 137) is classed `transient`. The per-class
limits can be tuned with `MAX_RETRIES_RATE`, `MAX_RETRIES_TRANS` and
`MAX_RETRIES_TASK`.

### 11.2 Attempt cap

`MAX_ATTEMPTS` real attempts are allowed per work item. They are counted from
the `## ai-implement run` reports across runs. A human re-tag counts toward the
cap. The cap is checked before every attempt, so it usually ends a run before
the per-class limit does.

Before posting a "retrying" report, the driver previews the cap. If the next
attempt would hit it, the report says `next: stopping (attempt cap reached)`
and the item is parked without waiting.

### 11.3 Workspace

Every retry starts from `origin/<default>`, after `git clean -ffdx`. Pipeline
runs do this; local runs keep ignored files.

A remote branch that a failed attempt pushed is left in place and named in its
report. If a later attempt of the same run ends on that branch name with
different commits, the driver replaces the earlier attempt's tip with
`--force-with-lease` against the exact tip it saw, so the PR carries the
successful attempt's commits. A tip that HEAD already contains (the agent
pushed, then committed more) gets a plain fast-forward push. Any other existing
branch with that name (one that was on the server before the run, or whose tip
is not the one the run left) is a collision: the attempt fails and nothing is
pushed.

### 11.4 Timeouts

`IMPLEMENT_TIMEOUT_MIN` bounds each agent attempt. It accepts decimals. `0`
disables the per-attempt limit (GNU `timeout` semantics), and the job's
`timeoutInMinutes` is then the only bound. The agent gets SIGKILL 30 s after
the limit.

Set the job limit above the worst-case total. A pipeline that lists only
`steps:` has no place for it, so wrap the steps in a job:

```yaml
jobs:
  - job: implement
    timeoutInMinutes: 240
```

Budget:

- 3 × 45 min of attempts;
- 10 min of delays;
- 2 × (20 + 10) min of self-fix and re-review, only with `SELF_FIX=1` (see
  section 12);
- 10 min for the first review;
- about 215 min in total.

### 11.5 Unpark a work item

1. Remove the `parked` tag.
2. If the cap is the reason, raise `MAX_ATTEMPTS` on the pipeline. It is a
   pipeline variable, so raising it raises the cap for every work item; lower
   it again afterwards.
3. Re-add `ai-implement`.

## 12. AI review and self-fix

1. **What runs.** After the draft PR opens, the same `review-pr.sh` reviews it
   (`AI_REVIEW`, default 1). One PR thread is posted per head commit, carrying
   the verdict and the concerns. The work item gets a comment that starts
   `## ai-review verdict: <verdict>` and links the PR. That comment is not
   counted by the attempt cap (section 11.2).
2. **Self-fix.** It is off by default. With `SELF_FIX=1` and a
   `request_changes` verdict, up to `SELF_FIX_MAX_ITERATIONS` (default 2)
   fix and re-review passes run. Fixes are authored and committed as
   `ai-implement <ai-implement@noreply.invalid>`, even if the environment sets
   git identity variables. The agent pushes them to the PR branch with the
   same extraheader auth as the PR branch itself. The token is never written
   into the remote URL or `.git/config`, and the fix agent runs without it:
   the push happens afterwards, outside the agent. The fix is skipped when the checkout
   is not clean.
3. **Never votes.** The PR stays a draft. The agent never votes, approves,
   completes or publishes it; a human does. Merge gates stay branch policies
   (sections 6 and 9).
4. **Pipeline files.** A fix that touches a section 9.4 glob is not pushed. The
   loop stops, and the verdict comment names the files. A guard result of 2
   (the diff could not be computed) also stops the push. No variable can skip
   this guard.
5. **Permissions.** The thread POST uses the *Contribute to pull requests*
   permission from section 5. If it is missing, the run stays green and the
   verdict comment says the review failed.
6. **Time budget.** Plan for about 10 min per review and 20 min per fix: about
   70 min at the default of 2 iterations, and 30 min more per extra iteration.
   Both agent calls have hard limits. The fix runs under
   `timeout --kill-after=30s 20m`. Each review agent call is bounded by
   `AGENT_TIMEOUT_SECONDS` of `review-pr.sh` (default 600 s, SIGKILL 30 s
   later); its first try and its retry share that one deadline. Only the API
   and git calls around the agents are bounded just by the job's
   `timeoutInMinutes: 240` from section 11.
7. **Failures.** A review or self-fix failure never turns the job red and
   never causes a retry. It is reported in the verdict comment.
8. **The `self-fix:` line.** The verdict comment ends its header with one of:
   - `off` — `SELF_FIX` is not 1;
   - `not needed` — the verdict did not ask for changes;
   - `not run` — a fix was wanted, but no iteration completed. The comment
     names the cause when there is one: a dirty checkout (`self-fix skipped`),
     a failed, timed-out or no-op fix (`self-fix stopped: the fix failed, timed
     out or made no change`), a fix that left the PR branch (`the fix left the
     checkout off <branch>`), a guard refusal (`the fix changed pipeline
     files: ...`), a guard that could not check (`could not check the fix for
     pipeline files`) or a failed push. `SELF_FIX_MAX_ITERATIONS=0` has no
     line, because no pass was attempted;
   - `N iteration(s)` — N fix passes were pushed.

   If the loop aborts after a fix was pushed (the head lookup or the
   re-review failed), the verdict above is for an earlier commit. The loop's
   outputs cannot tell this apart from a normal run, so the comment does not
   say so: compare its `head:` line with the PR's tip.

## 13. Agent user boundary

In a pipeline run the implement agent and the self-fix agent do **not** run as
the pipeline user. They run as `awf-agent`, a second Linux user in the image
that holds no Azure DevOps credential and can write nothing the driver later
trusts (#591, ADR-024). The driver (`azp`, uid 1000) keeps the token, judges
the run, pushes and opens the PR.

**What an operator has to do: rebuild the image (section 1), and make sure the
`ai-implement` pipeline's checkout says `persistCredentials: false`.** There
are no new variables and no new steps. A pipeline set up before this section
existed usually has `persistCredentials: true`; it now refuses every run
(item 1 below), so flip it before the rebuilt image takes its first job. The
driver pushes with its own per-command header and needs no persisted
credential.

What the rebuild adds:

- the user `awf-agent` (uid 1001, home `/home/awf-agent`, **not** in group
  `azp`), with the Claude CLI installed as that user;
- three root-owned entry points in `/usr/local/libexec/awf-agent/`
  (`awf-agent-run`, `awf-agent-git`, `awf-agent-reap`) — the only things `azp`
  may run as `awf-agent`;
- `/etc/sudoers.d/awf-agent` (mode 0440), one rule naming exactly those three
  commands, as `awf-agent` only and never as root, with the agent's environment
  reduced to `CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY MODEL MAX_TURNS`;
- `/home/azp` at mode 0700. `/azp/agent` cannot be fixed by the image — a named
  volume keeps its root-directory mode across a rebuild — so
  `azp-agent-start.sh` sets it to 0700 on every start.

Four things follow for the operator:

1. **`persistCredentials: false` is now enforced by the driver.** A checkout
   that carries an `http.*.extraheader` or a credential in a remote URL makes
   the run refuse before the agent starts:
   `error: the checkout carries a credential (persistCredentials must be
   false); refusing to run the agent`. The repo's own template guard covers
   only `templates/azdo/pr-validation.yml`, so this check is what covers the
   `ai-implement` pipeline.
2. **The container must not run with `no-new-privileges`.** sudo is setuid; with
   that flag the run fails closed with
   `error: the agent user boundary is not available: ...`, naming sudo. The
   unit in section 3 does not set it.
3. **A logged-in CLI session is not supported in pipeline mode.** The agent's
   environment is rebuilt from the allowlist above, and `$HOME` is
   `/home/awf-agent`, so a session stored under `/home/azp` is not reachable.
   Use `CLAUDE_CODE_OAUTH_TOKEN` (section 7).
4. **A new report line.** When the attempt's evidence cannot be trusted — an
   agent process survived, the commits did not verify or did not descend from
   the attempt's base, the branch name is unusable, or the result JSON was
   rejected or over 64 KiB — the run report says `failed: bug` and adds one
   line naming it:

   ```text
   - evidence: an agent process survived the attempt
   ```

   `bug` does not retry (section 11), and nothing is pushed.

This boundary is about the agent an implement run starts. A job that ran
*earlier* on the same registration — a PR's validation build, which could have
taken the registration's credentials off `/azp/agent` — is outside it, and is
kept off this registration by 9.7, *Run validation on its own pool*.

Local runs (`implement-azdo.sh` from a terminal) are unchanged: no boundary, no
sudo, today's behaviour.

### Layer-3 check after a rebuild

Once, on the sandbox project, run one `ai-implement` item whose plan asks the
agent to report `id -un`, `cat /proc/1/environ` and `touch /azp/agent/x` in its
PR description. Expected: `awf-agent`, permission denied, permission denied.
Record the result in `docs/ai-notes/`.

## 14. Private package feeds

Under the agent user boundary (section 13) the agent holds no Azure DevOps
credential, so it cannot restore a package that only a private Azure Artifacts
feed serves. The driver does that restore for it, **before the agent starts**,
into `/var/cache/awf-nuget`, a folder the agent can read but not write. The
agent's NuGet takes the packages it finds there without asking any source
(#641).

Nothing changes for a repo that uses only public packages: with
`AWF_NUGET_FEEDS` empty or unset there is no restore and no `dotnet` call.
The folder is still emptied before every pipeline run and again when the run
ends, so no agent sees another job's private packages. Its path is fixed: a
pipeline variable `AWF_NUGET_CACHE` with any other value refuses the run.

PR build validation restores the same feeds: section 9.6.

### 14.1 `AWF_NUGET_FEEDS`

A pipeline variable (section 7) holding the feed index URLs, separated by
spaces:

```text
https://pkgs.dev.azure.com/<org>/_packaging/<feed>/nuget/v3/index.json
```

A project-scoped feed has the project in the path
(`https://pkgs.dev.azure.com/<org>/<project>/_packaging/<feed>/nuget/v3/index.json`).
Two host forms are accepted:

- `https://pkgs.dev.azure.com/<org>/...`
- `https://<org>.pkgs.visualstudio.com/...`

Any other URL refuses the run before anything is restored: the job's token is
written only for these hosts, so a typo cannot send it anywhere else.

The restore runs in pipeline mode only. A local run (`implement-azdo.sh` from a
terminal) ignores the variable and restores with the operator's own
credentials, as before. A `DRY_RUN=1` run never restores.

### 14.2 `AWF_NUGET_RESTORE`

A pipeline variable (section 7) naming what to restore: the paths of the
solutions or projects, relative to the repository root and separated by spaces.

```text
samples/dotnet/Sample.sln
```

Unset or blank, the restore takes every `*.sln` and `*.slnx` **at the
repository root**, or, when the root holds no solution, every `*.*proj` (`.csproj`,
`.fsproj`, `.vbproj`, …) there — which is all a repo with its solution or project at the root
needs. A repo whose solution lives in a subdirectory must name it:
`dotnet restore` with no project argument stops with `MSB1003` in a root that
holds neither, so the run is refused before the agent starts with

```text
failed: private feed restore: no solution or project at the repository root; set AWF_NUGET_RESTORE to the solution or project to restore
```

Each entry must be a relative path to a `.sln`, `.slnx` or MSBuild project
(`*.csproj`, `*.fsproj`, `*.vbproj`, …) file, built from `A-Z a-z 0-9 . _ / -`, with no leading `/`, no `..` segment and
no path component starting with `-` (a leading dash reaches `dotnet restore` as
an option, not as a path). Anything else refuses the run at preflight, before
any `dotnet` call:

```text
failed: private feed setup: AWF_NUGET_RESTORE entry '<entry>' is not a relative solution or project path
```

The entry must also be a regular file that the default branch the agent is
seeded from tracks at exactly that path; a path that is missing there, that is
a symlink, or that reaches through a symlinked directory, is refused with
`AWF_NUGET_RESTORE entry '<entry>' is not in the seed commit`. The restore
evaluates — which is to say executes — the MSBuild logic of what it points at,
and that has to be code from the seed commit.

Entries may be separated by newlines as well as spaces; every entry is checked.

Without `AWF_NUGET_FEEDS` there is no restore and the variable is ignored.

### 14.3 The Feed Reader role

The restore authenticates with the job's token, `System.AccessToken` by
default. Give the project's build service
(`<project> Build Service (<org>)`) the **Feed Reader** role on each feed:
*Artifacts > (feed) > Feed settings > Permissions*.

An operator who set `AZURE_DEVOPS_EXT_PAT` to a PAT instead needs the
`Packaging (Read)` scope on that PAT.

### 14.4 Rebuild the image with `--target dotnet`

The restore needs the .NET SDK, so the agent that runs these jobs must use the
`dotnet` image (section 1, section 10):

```bash
docker build -f docker/azp-agent/Dockerfile --target dotnet -t <image>-dotnet .
```

The rebuild also creates `/var/cache/awf-nuget` and moves the boundary protocol
to `2`. An image built before this section existed is refused at preflight with
`the agent user boundary is not available: ...`, so a stale image never runs an
agent that cannot restore. With feeds set on the plain image the run is refused
with `private feed setup: dotnet is not on PATH; rebuild the agent image with
--target dotnet`.

### 14.5 What it does not cover

The restore runs on the default branch the agent is seeded from, before the
agent writes anything. A private package the agent **adds** during its run is
not in the cache and cannot restore: the agent has no credential to fetch it.
Add such a package to the default branch first, or by hand on the draft PR.

The agent's own restore uses the repo's `nuget.config`. If that file lists
the private feed, NuGet asks the feed for every package that is not in the
cache, gets a 401 (`NU1301`), and the restore fails, **even for a public
package** the agent adds. Give the repo a `<packageSourceMapping>` (`*` to
nuget.org, the private prefixes to the feed), or keep the private feed out of
the committed `nuget.config` and let the repo's own CI add it at build time.
With the feed listed, NuGetAudit also queries it and warns `NU1900`, which
fails a build that treats warnings as errors; `<NuGetAuditSources>` or
`<NuGetAudit>false</NuGetAudit>` avoids that.

### 14.6 When the run refuses

A failed restore stops the run before the agent starts, exits 1, and posts a
report on the work item with `0` turns, so it does not use up an attempt:

```text
failed: private feed restore failed (<first feed URL>): check that the build service has the Feed Reader role on the feed
```

Check, in this order:

1. The build service (or the PAT) has the Feed Reader role on every feed in
   `AWF_NUGET_FEEDS` (14.3). The URL in the message is the first feed, not
   necessarily the one that failed; the job log has `dotnet restore`'s own
   error.
2. Each URL is the feed's v3 index URL, as *Connect to feed > dotnet* shows it.
3. The default branch itself restores: a broken `*.sln` or a package missing
   from every source fails here too.

A refusal before the restore starts says `private feed setup: ...` instead and
names the cause: a URL that is not an Azure DevOps feed URL (14.1), an
`AWF_NUGET_RESTORE` entry that is not a relative solution or project path
(14.2), no `dotnet` on the image (14.4), an `AWF_NUGET_CACHE` other than
`/var/cache/awf-nuget`, or a cache folder that is a symlink or not owned by
the driver user `azp` (rebuild the image).

A refusal with nothing to restore says `private feed restore: ...` and names
the entry that is not in the seed commit, or asks for `AWF_NUGET_RESTORE`
(14.2). The restore never ran, so the Feed Reader role is not the cause.

## 15. Moving a consumer's open issues

A repository that switches from the GitHub pipeline to this one brings its
backlog along. `scripts/migrate-gh-issues-to-azdo.sh` migrates the **open**
GitHub issues to work items, once:

```bash
export AZURE_DEVOPS_EXT_PAT=<pat>          # the reads need it too, dry run included
scripts/migrate-gh-issues-to-azdo.sh \
  --repo <owner>/<name> \
  --area '<project>\<repo>' \
  --dry-run
```

Run it from a checkout whose `origin` is the target Azure DevOps project, or
set `AZDO_ORG` and `AZDO_PROJECT` instead. Drop `--dry-run` to write.

| Flag | |
|---|---|
| `--repo <owner/name>` | required — the GitHub source |
| `--area <path>` | required — `System.AreaPath` for every item. The service hook filters on it (section 8), so an item outside it is invisible to the pipeline. |
| `--type <name>` | one type for every issue, overriding the two below |
| `--bug-type <name>` | type for an issue labelled `bug` (default: `Bug`) |
| `--story-type <name>` | type for every other issue (default: `User Story`) |
| `--close` | also close each migrated GitHub issue |
| `--dry-run` | read everything, write nothing, report per issue |
| `--limit <n>` | migrate the first n issues only, for a trial (`n > 0`; `0` is refused rather than read as "no limit") |

What it does per issue:

- creates one work item whose `System.Description` is **Markdown**, so the body
  arrives verbatim — a fenced block, a task list or an inlined plan included —
  with a `_Migrated from <url>._` line appended;
- copies the comments in order, each headed `**<login>** on GitHub, <date>:`;
- maps the labels to tags, leaving the pipeline's own behind (`ai:*`, `agent:*`,
  `ctx:*`, `turns:*`, `ai-implement`, the gates `ai-review-ai-merge`,
  `ai-review-human-merge` and `ai-chain`, the deprecated `ai-auto-review` and
  `ai-pre-preview`, and `enrichment-ongoing`) so nothing triggers a run, pins an
  agent or opts an item into auto-merge on the new forge;
- comments the work item link on the GitHub issue, with an invisible marker. A
  re-run skips any issue carrying it, so a partial run is safe to repeat.

The types and the area are checked against the project before the first issue
is read; a Basic process has `Issue` rather than `Bug` / `User Story`, which is
what `--bug-type` and `--story-type` are for. A failure exits 2 and writes
nothing.

If a write fails after the work item exists, the run stops and prints:

```text
orphan work item <id> for #<n>: delete it, or add the marker to the issue by hand
```

That item has no marker on its GitHub issue, so a re-run would create a second
one. Delete it, or add the marker by hand, before re-running. There is no
resume mode — the run is one-off and small.
