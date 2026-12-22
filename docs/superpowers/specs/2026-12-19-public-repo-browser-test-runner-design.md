# Public-repo browser-test job on an isolated self-hosted runner — design (#548)

Status: approved in headless quick mode (`/enrich 548 --quick --headless`, 2026-12-19).

## Intent

The maintainer decided on 2026-10-18 to allow **one narrow exception** to the
"public repos: hosted runners only" rule. In the public repo
`freaxnx01/game-rhyflitzer`, the **browser-test job** (`tests.yml`) may run on
an isolated self-hosted runner that reaches the homelab GPU browser. The
consumer-side work is game-rhyflitzer#369. Today the browser suite renders WebGL
in software on hosted runners and one PR's suite takes about 27 minutes.

agent-workflow's docs still say "no self-hosted, ever" and leave the public-repo
question as an open human decision. This issue records the decision and its
conditions, so the docs and the decision agree. **Docs only**: the decision is
made, and nothing here reopens it.

## Where the rule lives today

| Place | Current text |
|---|---|
| `docs/DESIGN.md:82-94` (Runner strategy) | "Whether to ever admit a public repo to self-hosted runners remains an open human decision … treat 'never attach self-hosted runners to public repos' as still in force." |
| `docs/DESIGN.md:427` (Critical constraints #1) | "No self-hosted runner on public repos. Ever." |
| `docs/DESIGN.md:76-80` (runner table) | Public → `ubuntu-latest`; no row for the exception. |
| `docs/CONSUMER-SETUP.md:30-32` (Onboarding §0) | "Never attach a self-hosted runner to a public repo … non-negotiable." |
| `docs/CONSUMER-SETUP.md:184` (gotcha 3) | "Public repos: hosted runners only. No self-hosted, ever." |
| `docs/DECISIONS.md` | No ADR on runner placement for public repos. Last ADR is ADR-026. |

## Goals

- One ADR states the exception, its scope (one repo, one job) and the
  conditions that make it acceptable.
- DESIGN.md's runner strategy closes the "open human decision" and points at the
  ADR. The runner table and critical constraint #1 name the exception.
- CONSUMER-SETUP.md's two public-repo rules keep "the agent pipeline stays on
  hosted runners" and add a pointer to the exception.
- A Layer-1 doc test pins the key strings, so a later edit cannot silently drop
  the conditions.

## Non-goals

- Any change to agent-workflow's workflows or scripts. The exception concerns a
  consumer's own `tests.yml`, which this repo does not ship.
- Enforcing the conditions from inside agent-workflow. They are enforced in
  game-rhyflitzer (`tests.yml` job condition, repo approval setting) and on the
  runner host.
- Opening the exception to other repos or jobs. That needs a new ADR.
- Editing `CLAUDE.md`, `.github/copilot-instructions.md` or `.ai/stacks/ci.md`.
  They are generated from the upstream `ai-instructions` repo
  (`CLAUDE.md:1`), and their rule targets repos of the CI stack, not a game
  repo's test job.

## Anti-goals

- Any wording that reads as "public repos may use self-hosted runners". The
  agent pipeline stays on `ubuntu-latest` for every public repo, game-rhyflitzer
  included.
- Homelab addresses, host names or IPs in public docs. The GPU browser is named
  by role only.
- Removing the "private repos only" statements that #248's plan
  (`docs/superpowers/plans/2026-12-18-self-hosted-runners.md`) adds and tests.
  That statement is about the agent pipeline, and it stays true.

## Approaches

- **A (chosen): a new ADR in `docs/DECISIONS.md`, plus short pointers in
  DESIGN.md and CONSUMER-SETUP.md, plus a doc test.** DECISIONS.md is the
  repo's immutable record of decisions ("supersession is captured by a
  follow-on entry", `docs/DECISIONS.md:3-5`). The conditions are the decision,
  so they belong there. The other docs link to it instead of repeating the list.
- **B: a "Runner strategy" paragraph in DESIGN.md only.** The issue allows it,
  but DESIGN.md is edited freely and has no history convention, so the
  conditions could drift. Rejected.
- **C: the conditions repeated in full in all three docs.** Three copies drift
  apart. Rejected.

## Design

1. **`docs/DECISIONS.md`**: a new ADR at the end of the file, with the next free
   number at implementation time (ADR-027 today, but #248 and the
   manual-verification plan also expect ADR-027, so re-check). Title:
   `Public repos: one test job may run on an isolated self-hosted runner`.
   Dated 2026-10-18 (the decision date), in the same layout as ADR-026
   (**Status** / **Context** / **Decision** / **Rejected** / **Consequences** /
   **Source**).
   - *Context*: the 27-minute software-rendered suite; the GPU browser is only
     reachable from the homelab; DESIGN.md's open question and the residual
     risks it names (repo token readable by the job, privileged DinD, state
     persisting across jobs).
   - *Decision*: in `freaxnx01/game-rhyflitzer` only, the browser-test job in
     `tests.yml` may run on an isolated self-hosted runner. The agent pipeline
     stays on `ubuntu-latest` for every public repo, game-rhyflitzer included.
     Conditions, as numbered rules, taken from the issue:
     1. Test jobs only. Never the agent pipeline, never `pull_request_target`,
        no repo secrets in the job.
     2. Only runs from the repo's own branches (push, `workflow_dispatch`, PRs
        whose head repo is the repo itself). Fork PRs stay on hosted runners,
        and workflow runs from outside collaborators need approval.
     3. Its own runner host, separate from the private-repo runner host. No
        multi-repo PAT on it.
     4. No Docker-in-Docker and no privileged containers. A fresh container
        per job. Egress only to GitHub and the GPU browser.
     Plus one sentence: any other repo or job needs a new ADR.
   - *Rejected*: self-hosted for the whole public repo; leaving the suite on
     hosted runners (cost: 27 minutes per PR).
   - *Consequences*: the conditions are enforced in game-rhyflitzer and on the
     runner host, not by agent-workflow; the residual risk (a malicious change
     on the repo's own branch runs on the runner) is accepted because only the
     maintainer pushes there; the rule text elsewhere now carries an exception.
   - *Source*: issue #548, game-rhyflitzer#369, and this spec.
2. **`docs/DESIGN.md`**:
   - Runner table: a new row
     `| Public, test job only (game-rhyflitzer browser tests) | isolated self-hosted runner, own host — see ADR-0NN |`.
   - Replace the last two sentences of "Security constraint, current state"
     ("Whether to ever admit … still in force.") with: the decision was made on
     2026-10-18, one test job in one public repo, under the conditions in
     ADR-0NN; the agent pipeline still never runs on a self-hosted runner for a
     public repo. Keep the broker and residual-risk text above it unchanged.
   - Critical constraint #1 becomes: "**No self-hosted runner runs the agent
     pipeline for a public repo.** Ever. Pwn-request attack model. The only
     self-hosted job in a public repo is the test job allowed by
     [DECISIONS.md](DECISIONS.md) ADR-0NN, under its conditions."
3. **`docs/CONSUMER-SETUP.md`**:
   - Onboarding §0 bullet: keep "Public → GitHub-hosted runners only" for the
     pipeline. Change "Never attach a self-hosted runner to a public repo" so it
     says this about the agent pipeline, and add one sentence: the one exception
     is a test job, under ADR-0NN.
   - Gotcha 3 becomes: "**Public repos: hosted runners only for the agent
     pipeline.** The one exception is a test job, under the conditions in
     DECISIONS.md ADR-0NN."
   - If #248's `## Self-hosted runners` section exists when this is
     implemented, add one sentence to its *When* paragraph pointing at the ADR.
     If it does not exist yet, skip this. Do not create it.
4. **`tests/run-public-runner-exception-doc-tests.sh`** (new, picked up by
   `tests/run-all.sh` discovery), in the `has`/`lacks` style of
   `tests/run-autopilot-doc-tests.sh`:
   - the ADR heading exists, and the ADR contains `game-rhyflitzer`,
     `pull_request_target`, `Docker-in-Docker`, `fork`, `ubuntu-latest`;
   - DESIGN.md no longer contains `remains an open human decision`;
   - DESIGN.md and CONSUMER-SETUP.md each link the ADR;
   - CONSUMER-SETUP.md no longer contains `No self-hosted, ever.`

## Left to the builder

- Exact wording, within the rules above.
- The ADR number, chosen at implementation time.

## Calls made without the maintainer

- The ADR is dated with the decision date (2026-10-18), not the write-up date.
- Condition 2's "need approval" is phrased as GitHub's "require approval for
  workflow runs from outside collaborators" setting, which game-rhyflitzer#369
  names.
- The test-job runner's homelab details (endpoint, host) stay out of this repo.
