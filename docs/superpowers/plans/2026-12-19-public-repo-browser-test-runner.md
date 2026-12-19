# Public-repo test-job runner exception Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Record the maintainer's 2026-10-18 decision (#548) that one test job in the public repo `freaxnx01/game-rhyflitzer` may run on an isolated self-hosted runner, and make DESIGN.md and CONSUMER-SETUP.md agree with it.

**Architecture:** Docs only. A new ADR in `docs/DECISIONS.md` holds the exception and its conditions. DESIGN.md and CONSUMER-SETUP.md keep "the agent pipeline stays on hosted runners for public repos" and link the ADR instead of repeating the conditions. A Layer-1 doc test pins the key strings.

**Tech Stack:** Markdown, Bash 5 Layer-1 doc test.

**Spec:** `docs/superpowers/specs/2026-12-19-public-repo-browser-test-runner-design.md`

## Global Constraints

- **No edits under `.github/workflows/` and no edits to `scripts/`.**
- **Do not edit `CLAUDE.md`, `.github/copilot-instructions.md` or `.ai/`.** They are generated from upstream `ai-instructions`.
- **Do not edit any existing ADR.** `docs/DECISIONS.md` entries are immutable; append a new one.
- **The ADR number is the next free `## ADR-0NN` at implementation time.** ADR-026 is the last one today; #248 and the manual-verification plan also expect ADR-027. Run `grep -n '^## ADR-' docs/DECISIONS.md | tail -1` and take the next number. Below, `ADR-0NN` means that number.
- **No homelab host names, IPs or endpoints** in any file. The GPU browser is named by role only.
- **Never word it as "public repos may use self-hosted runners".** The agent pipeline stays on `ubuntu-latest` for every public repo, game-rhyflitzer included.
- **Keep any "private repos only" text** that #248's `## Self-hosted runners` section may already contain. It is about the agent pipeline and stays true.

## Review Focus

- **#248 landed first** (CONSUMER-SETUP.md has a `## Self-hosted runners` section and DECISIONS.md has an ADR-027): this plan's ADR takes the next number, and the section gets one pointer sentence. Task 2 Step 3 covers this branch.
- **#248 not landed yet**: no `## Self-hosted runners` section exists. Do not create one. Task 2 Step 3 covers this.
- **A reader skimming only CONSUMER-SETUP gotcha 3** must still read "hosted only for the agent pipeline". The test asserts the old absolute sentence is gone and the ADR is linked.
- **The four conditions dropped or softened in a later edit**: the doc test pins one key term per condition.
- **`tests/run-all.sh` discovery**: the new file must match `run-*-tests.sh` and be executable, or it never runs.

---

### Task 1: ADR recording the exception, with its doc test

**Files:** `docs/DECISIONS.md`, `tests/run-public-runner-exception-doc-tests.sh`

**Interfaces:**
- Produces: an ADR heading `## ADR-0NN — Public repos: one test job may run on an isolated self-hosted runner (2026-10-18)`. Task 2 links it as `DECISIONS.md` ADR-0NN.
- Produces: `tests/run-public-runner-exception-doc-tests.sh` with `has`/`lacks` helpers and a `$ADR` variable holding the `ADR-0NN` string read from the heading. Task 2 appends assertions to it.

- [ ] **Step 1: Write the failing test** `tests/run-public-runner-exception-doc-tests.sh` (mode 755). Copy the prelude, `pass`/`fail`/`has` skeleton and exit block from `tests/run-autopilot-doc-tests.sh`, add `lacks NAME FILE FIXED-STRING` (pass when `grep -qF` finds nothing). Header comment names #548. Body:

```bash
DEC="$ROOT/docs/DECISIONS.md"
TITLE='Public repos: one test job may run on an isolated self-hosted runner'

has "DECISIONS.md has the public-repo test-job ADR" "$DEC" "$TITLE"
ADR="$(grep -F -- "$TITLE" "$DEC" | grep -oE 'ADR-[0-9]+' | head -n1 || true)"
if [[ -n "$ADR" ]]; then pass "ADR number readable ($ADR)"; else fail "ADR number readable"; fi

# The ADR body: from its heading to the next "## ADR-" heading.
ADR_BODY="$(mktemp)"; trap 'rm -f "$ADR_BODY"' EXIT
awk -v t="$TITLE" 'index($0, t) {p=1; print; next} p && /^## ADR-/ {exit} p' "$DEC" > "$ADR_BODY"

has "ADR names the repo"                    "$ADR_BODY" 'freaxnx01/game-rhyflitzer'
has "ADR names the job file"                "$ADR_BODY" 'tests.yml'
has "ADR keeps the pipeline hosted"         "$ADR_BODY" 'ubuntu-latest'
has "ADR forbids pull_request_target"       "$ADR_BODY" 'pull_request_target'
has "ADR forbids repo secrets"              "$ADR_BODY" 'secrets'
has "ADR keeps fork PRs hosted"             "$ADR_BODY" 'fork'
has "ADR requires a separate runner host"   "$ADR_BODY" 'private-repo runner'
has "ADR forbids Docker-in-Docker"          "$ADR_BODY" 'Docker-in-Docker'
has "ADR limits egress"                     "$ADR_BODY" 'egress'
has "ADR requires a new ADR to widen it"    "$ADR_BODY" 'new ADR'
```

- [ ] **Step 2: Run and see it fail.** `bash tests/run-public-runner-exception-doc-tests.sh` → exits 1, the heading and ADR-body assertions fail.

- [ ] **Step 3: Append the ADR to `docs/DECISIONS.md`.** Heading as in Interfaces, layout as ADR-026 (`**Status:**`, `**Context.**`, `**Decision.**`, `**Rejected.**`, `**Consequences.**`, `**Source:**`). Status: `accepted (maintainer decision 2026-10-18); amends the public-repo rule in DESIGN.md "Runner strategy" and critical constraint #1.` Content per spec Design §1:
  - *Context*: hosted runners render WebGL in software, one PR's browser suite takes ~27 min; the homelab GPU browser runs it ~10× faster but is unreachable from hosted runners; DESIGN.md left admitting a public repo as an open decision, weighed against the residual risks it lists (job-readable repo token, privileged DinD, state persisting across jobs).
  - *Decision*: in `freaxnx01/game-rhyflitzer` only, the browser-test job in `tests.yml` may run on an isolated self-hosted runner that reaches the GPU browser. The agent pipeline stays on `ubuntu-latest` for every public repo, game-rhyflitzer included. Then the four numbered conditions verbatim in substance:
    1. Test jobs only — never the agent pipeline, never `pull_request_target`, no repo secrets in the job.
    2. Only runs from the repo's own branches (push, `workflow_dispatch`, PRs whose head repo is the repo itself). Fork PRs stay on hosted runners, and runs from outside collaborators need approval (repo setting).
    3. Its own runner host, separate from the private-repo runner host; no multi-repo PAT on it.
    4. No Docker-in-Docker, no privileged containers; a fresh container per job; egress only to GitHub and the GPU browser.
    Closing sentence: any other repo or job needs a new ADR.
  - *Rejected*: the whole public repo on self-hosted (exposes the agent pipeline to the pwn-request model); keeping the suite on hosted runners only (27 min per PR).
  - *Consequences*: enforcement lives in game-rhyflitzer (`tests.yml` job condition, approval setting) and on the runner host, not in agent-workflow; accepted residual risk is a malicious change on the repo's own branch running on the runner, which only the maintainer can push; the rule text in DESIGN.md and CONSUMER-SETUP.md now carries this exception.
  - *Source*: #548, game-rhyflitzer#369, `docs/superpowers/specs/2026-12-19-public-repo-browser-test-runner-design.md`.

- [ ] **Step 4: Run.** `bash tests/run-public-runner-exception-doc-tests.sh` → all pass, exit 0. `shellcheck -x tests/run-public-runner-exception-doc-tests.sh` → clean.

- [ ] **Step 5: Commit.** `docs(decisions): allow one public-repo test job on an isolated self-hosted runner (#548)`

### Task 2: DESIGN.md and CONSUMER-SETUP.md point at the ADR

**Files:** `docs/DESIGN.md`, `docs/CONSUMER-SETUP.md`, `tests/run-public-runner-exception-doc-tests.sh`

**Interfaces:**
- Consumes: `$ADR`, `has`, `lacks` from Task 1's test file; the ADR heading from Task 1.

- [ ] **Step 1: Write the failing test.** Append to `tests/run-public-runner-exception-doc-tests.sh`, before the summary block:

```bash
DESIGN="$ROOT/docs/DESIGN.md"
CS="$ROOT/docs/CONSUMER-SETUP.md"

lacks "DESIGN.md no longer leaves the decision open" "$DESIGN" 'remains an open human decision'
lacks "DESIGN.md constraint #1 no longer absolute"   "$DESIGN" '**No self-hosted runner on public repos.** Ever.'
has   "DESIGN.md constraint #1 scopes to the pipeline" "$DESIGN" 'No self-hosted runner runs the agent pipeline for a public repo.'
has   "DESIGN.md runner table has the exception row" "$DESIGN" 'game-rhyflitzer browser tests'
has   "DESIGN.md links the ADR"                       "$DESIGN" "$ADR"
lacks "CONSUMER-SETUP gotcha no longer absolute"      "$CS" 'No self-hosted, ever.'
has   "CONSUMER-SETUP gotcha scopes to the pipeline"  "$CS" 'hosted runners only for the agent pipeline'
has   "CONSUMER-SETUP links the ADR"                  "$CS" "$ADR"
```

- [ ] **Step 2: Run and see it fail.** `bash tests/run-public-runner-exception-doc-tests.sh` → the new assertions fail, Task 1's still pass.

- [ ] **Step 3: Edit the docs**, per spec Design §2–3:
  - `docs/DESIGN.md` runner table (`### Runner strategy`): add the row `| Public, test job only (game-rhyflitzer browser tests) | Isolated self-hosted runner on its own host — see [DECISIONS.md](DECISIONS.md) ADR-0NN |`.
  - Same section, "Security constraint, current state": replace the two sentences from "Whether to ever admit a public repo …" to "… as still in force." with: the maintainer decided on 2026-10-18 to admit one test job in one public repo under the conditions in ADR-0NN; the agent pipeline still never runs on a self-hosted runner for a public repo. Leave the broker and residual-risk text above unchanged.
  - `## Critical constraints — non-negotiable` item 1 becomes: `**No self-hosted runner runs the agent pipeline for a public repo.** Ever. Pwn-request attack model. The only self-hosted job in a public repo is the test job allowed by [DECISIONS.md](DECISIONS.md) ADR-0NN, under its conditions.`
  - `docs/CONSUMER-SETUP.md` Onboarding §0, first bullet: keep "Public → GitHub-hosted runners only (`'["ubuntu-latest"]'`)"; reword the bold sentence to say a self-hosted runner never runs the agent pipeline for a public repo, and add: "The one exception is a test job, under [DECISIONS.md](DECISIONS.md) ADR-0NN."
  - Gotcha 3 becomes: `3. **Public repos: hosted runners only for the agent pipeline.** The one exception is a test job, under the conditions in [DECISIONS.md](DECISIONS.md) ADR-0NN.`
  - If a `## Self-hosted runners` section exists in `docs/CONSUMER-SETUP.md` (#248), add one sentence to its *When* paragraph pointing at ADR-0NN for the public-repo test-job exception. If it does not exist, change nothing else — do not create it.

- [ ] **Step 4: Run.** `bash tests/run-public-runner-exception-doc-tests.sh` → all pass. `bash tests/run-all.sh` → green (includes #248's doc test if present). `shellcheck -x tests/run-public-runner-exception-doc-tests.sh` → clean.

- [ ] **Step 5: Commit.** `docs(design): point the public-repo runner rule at the test-job exception (#548)`
