# Self-hosted runners as a supported option — design (#248)

Status: approved in headless quick mode (`/enrich 248 --quick --headless`, 2026-12-18).

## Intent

Make `runner-labels` pointing at a persistent self-hosted pool a **supported,
documented** configuration, not a code path nobody has exercised. The issue was
filed before most of the hardening landed, so this design starts with a
re-baseline. Each gap is judged against the repo as it is today.

## Re-baseline: what #248 asked vs. what exists today

| Gap in #248 | State on `main` 2026-12-18 | Left to do |
|---|---|---|
| 1. Preflight for `node npm gh jq git` | `scripts/ensure-toolchain.sh:49-55,111-141` checks `rg jq gh` (or `TOOLS`), installs via apt with retry and release-binary fallback, and names the missing tool when it fails. `scripts/install-claude-cli.sh:36-38` exits 64 naming a missing `curl`/`sha256sum`. `docs/RUNNER-REQUIREMENTS.md:31-33`: no pipeline path requires Node/npm, except the API-key SDK path, which installs Node itself via `actions/setup-node` (`agent-implement.yml:945-959`). | **`git`** is not checked anywhere. When git is missing, `actions/checkout` silently falls back to a REST tarball download with no `.git`, and every later git call fails without saying why. |
| 2. `npm install -g` on a persistent runner | Gone. `scripts/install-claude-cli.sh:1-14` uses a checksum-pinned native installer into the per-user home dir (#302, #384, #395). OpenCode does the same (`docs/RUNNER-REQUIREMENTS.md:35`). | Record the decision in `docs/DECISIONS.md`. There is no ADR for it today. Docs only. |
| 3. Workspace hygiene / checkout `clean` | No `actions/checkout` step sets `clean:`, so every step relies on the default `clean: true` (`git clean -ffdx && git reset --hard HEAD` on a reused workspace). `$HOME` persistence is handled by gate placement (ADR-020, `docs/RUNNER-REQUIREMENTS.md:56-64`). | Make the reliance explicit and enforced. See the decision below. |
| 4. Secret exposure / private repos only | Stated in `docs/CONSUMER-SETUP.md:30-32,184` and DESIGN.md. | Restate it in the single self-hosted section. No new mechanism. |
| 5. `chain-dispatch.yml` hardcodes `ubuntu-latest` | `chain-dispatch.yml:137`. Consumers call it from their own stub (`docs/CONSUMER-SETUP.md:844-869`), which passes no runner labels. | Document why it stays hosted. |
| AC: green E2E on a self-hosted Linux runner | — | Needs an operator and `srvdmsbuild01`. The implementing agent cannot do it. It becomes a post-merge operator step. |

## Goals

- A consumer can switch to self-hosted by reading one section, with the prerequisites, egress, constraints and a copy-paste stub in one place.
- A runner without `git` fails before any agent step, with an error that names `git`.
- Every choice the issue asked to have "recorded" lives in one ADR.

## Non-goals

- Windows self-hosted runners (out of scope in #248).
- Changing the `runner-labels` default.
- A new workflow input, such as `runner-labels` on `chain-dispatch.yml`.
- Re-solving the CLI install, which is already done.

## Anti-goals

- Editing `.github/workflows/*` without a strong need. The implement run's App token cannot push workflow files unless the consumer opts in (#469, #646), so every workflow edit in this plan turns into a dispatch block.
- A third copy of the gate-placement text. Link to it instead.

## Approaches considered

**git preflight**

- *A (chosen): an unconditional git check in `ensure-toolchain.sh`.* It runs in every agent-bearing job before the agent (`agent-implement.yml:650,777,1309,1451,1998`). It has to run even when `TOOLS` overrides the list (e.g. `:1308`). It must **not** try to apt-install git: checkout has already run without git, so installing it afterwards leaves a workspace with no `.git`. The script fails instead, with a dedicated exit code and a message that explains this. Scripts only, and covered by Layer-1 tests.
- *B: an inline `command -v git` step before each checkout.* Fails earlier, but it is roughly 10 workflow edits and would trip the #646 dispatch block. Rejected.
- *C: docs only.* Does not meet the "fails fast with a named-tool error" AC. Rejected.

**checkout `clean`**

- *A (chosen): an enforced contract, with no YAML edits.* A Layer-1 test fails if any `actions/checkout` step in a reusable workflow sets `clean: false`, and the ADR records that the pipeline relies on the default `clean: true`. No `always()` cleanup step: the next job's checkout cleans the workspace anyway, and `$HOME` state is covered by gate placement.
- *B: add `clean: true` to every checkout* (about 14 steps across `agent-implement.yml` and `chain-dispatch.yml`). Explicit in YAML, but has the same #646 dispatch cost as above for a value that is already the default. Rejected.

**chain-dispatch**

- *A (chosen): stays hosted, documented.* It is a 5-minute job holding `actions: write` that decides what gets dispatched next, which is the same trust profile as the gate jobs. ADR-020 keeps those off persistent runners.
- *B: follow `gate-runner-labels`.* Adds an input and a consumer-stub change for a few hosted minutes per merge. Rejected for now. Can be revisited.

**Docs home**

- `docs/CONSUMER-SETUP.md` gets a new `## Self-hosted runners` section. Consumers already read this doc, and it holds the stub snippets.
- `docs/RUNNER-REQUIREMENTS.md` stays the toolchain reference.
- Replace its stale "If/when self-hosted runners are added" wording, and add `git` to the "Always required" table.
- Cross-link both ways.

## Design

1. **`scripts/ensure-toolchain.sh`**: before the `TOOLS_LIST` loop, check `command -v git`. If it is absent, print an error that names `git`, says that `actions/checkout` needs git ≥ 2.18 on `PATH` before it runs (without it the repo is downloaded without `.git`), and points at `docs/RUNNER-REQUIREMENTS.md`. Exit **3**, documented in the header. `DRY_RUN=1` reports it and still exits 3, because a missing git is never recoverable within the job.
2. **`tests/run-script-tests.sh`**: new cases, run with a `PATH` of symlinks that has no git:
   - exit 3 and the message
   - the check still runs when `TOOLS` is overridden
   - present git does not change today's behaviour
3. **`tests/run-self-hosted-doc-tests.sh`** (new, picked up by `tests/run-all.sh` discovery):
   - asserts the CONSUMER-SETUP section and its key strings (private-only, `gate-runner-labels`, the egress hosts, `git`)
   - asserts the RUNNER-REQUIREMENTS `git` row and that the "If/when" wording is gone
   - asserts the ADR heading
   - asserts that no `.github/workflows/*.yml` checkout step sets `clean: false` (parsed with python/yaml the way `tests/run-agent-isolation-tests.sh` does, or a robust grep)
4. **`docs/CONSUMER-SETUP.md` `## Self-hosted runners`**: all sourced from the repo.
   - *When*: private repos only; never on a public repo (fork PRs, a persistent `CLAUDE_CODE_OAUTH_TOKEN` environment).
   - *Prerequisites*: Linux X64, bash, `git` ≥ 2.18, `curl`, `sha256sum`, `sudo apt-get` or pre-baked `rg jq gh`, with a link to RUNNER-REQUIREMENTS.
   - *Egress*:
     - `github.com`/`api.github.com` (checkout, `gh`, the ripgrep fallback)
     - `api.anthropic.com`
     - `claude.ai` (installer) and the hosts its `install.sh` downloads from (operator verifies by running `scripts/install-claude-cli.sh` once on the runner)
     - the apt mirror
     - on the API-key path, `registry.npmjs.org` and the Node download source (setup-node)
     - for `AGENT=opencode`, `opencode.ai` and `openrouter.ai`
   - *Gate placement*: a one-paragraph link to §1 "Isolation inputs".
   - *Workspace*: relies on checkout `clean: true`, plus ADR-020 isolation.
   - *Chain dispatch* stays hosted: one sentence and the ADR link.
   - *Stub*: `runner-labels: '["self-hosted","Linux","X64"]'` + `gate-runner-labels: '["ubuntu-latest"]'`.
   - *Verify*: a smoke issue, as in Onboarding §3.
5. **`docs/DECISIONS.md`**: a new ADR (the next free number at implementation time, expected ADR-027), "Self-hosted runner contract". It covers:
   - private only
   - native per-user CLI install instead of `npm -g` (#302/#384/#395)
   - the git fail-fast without auto-install
   - reliance on checkout `clean: true`, enforced by test
   - chain-dispatch stays hosted
   - the E2E run is an operator step

## Left to the builder

- Exact wording of the docs and error message.
- Exact test mechanics (symlink PATH; YAML parse vs. grep).

## Post-merge (operator, not the implementing agent)

Run one `ai-implement` smoke issue on a consumer with `runner-labels: '["self-hosted","Linux","X64"]'` on `srvdmsbuild01` and link the green run from #248.
