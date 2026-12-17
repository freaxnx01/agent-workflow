# Billing Label Implementation Plan (#824)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An optional `billing:team` / `billing:personal` issue label, applied by the dispatcher from a per-host config, picks which Claude OAuth secret every Claude call of an `ai-implement` run uses, falling back to `CLAUDE_CODE_OAUTH_TOKEN`.

**Architecture:** `scripts/classify-billing.sh` (like `classify-agent.sh`) turns the issue's labels plus secret-presence flags into `billing=team|personal|default`, exposed as an `implement` job output. Each Claude step selects its token with one fixed GitHub expression. Dispatchers read `~/.config/agent-workflow/host.conf` through `scripts/lib/host-billing.sh` and add the label.

**Tech Stack:** Bash 5, GitHub Actions YAML, `gh`, Python+PyYAML for structural workflow tests (as in `tests/run-api-key-billing-tests.sh`).

**Spec:** `docs/superpowers/specs/2026-12-16-billing-label-design.md`

## Global Constraints

- Use Test-Driven Development for every task: write a failing test first, watch it fail, implement minimally to pass, verify green.
- Secret names, verbatim: `CLAUDE_CODE_OAUTH_TOKEN_TEAM`, `CLAUDE_CODE_OAUTH_TOKEN_PERSONAL`, fallback `CLAUDE_CODE_OAUTH_TOKEN`. New ones are `required: false`.
- Label names, verbatim: `billing:team`, `billing:personal`.
- Host config: `~/.config/agent-workflow/host.conf`, key `billing=team|personal`; override path via `AGENT_WORKFLOW_HOST_CONF`. Absent file or key → no label. Invalid value → hard error, exit/return 4.
- Never log a token value; only the chosen source.
- agent-workflow is public: docs/examples say "team host" / "personal host" only — no real host, org or subscription names.
- Every script: `set -euo pipefail` + `IFS=$'\n\t'`; `shellcheck -x` and `actionlint` clean. Every new `tests/run-*-tests.sh` is auto-discovered by `tests/run-all.sh`.
- Commits reference `(#824)`; Conventional Commits; end with the session's Co-Authored-By/Claude-Session lines.

## Review Focus

1. Both `billing:team` and `billing:personal` on one issue → `default` + `::warning::` (Task 1 fixture).
2. Label `billing:team` but `CLAUDE_CODE_OAUTH_TOKEN_TEAM` unset → `default` + `::warning::`, run does not fail (Task 1 fixture; Task 2 expression falls back too).
3. Stub/act mode (`stub-claude: true`) where the classify step is skipped → empty output → expression yields `CLAUDE_CODE_OAUTH_TOKEN` (Task 2 structural assertion that the expression ends in the bare fallback).
4. Re-dispatch from the other host: a stale opposite label must be removed in the same edit (Task 4 driver test, Task 5 doc).
5. host.conf with `billing=Team`, trailing spaces, comments, or an unknown key → defined behavior (Task 3 fixtures: comments/blank lines ignored, surrounding whitespace trimmed, any other value incl. wrong case → exit 4).

---

### Task 1: `classify-billing.sh`

**Files:**
- Create: `scripts/classify-billing.sh`
- Test: `tests/run-classify-billing-tests.sh`

**Interfaces:**
- Produces: script reading env `ISSUE_LABELS` (newline/space separated; when unset, `gh issue view "$ISSUE_NUMBER" --repo "$REPO" --json labels`), `HAS_TEAM_TOKEN`, `HAS_PERSONAL_TOKEN` (`"true"`/`"false"`). Writes `billing=<team|personal|default>` and `reason=<text>` to `$GITHUB_OUTPUT` when set; prints `chosen: <billing> (<reason>)`. Prints `::warning::…` lines for the conflict and missing-secret cases. Exit 0 always on valid input; 2 on usage error (neither `ISSUE_LABELS` nor `ISSUE_NUMBER`).

- [ ] **Step 1: Write failing tests** in `tests/run-classify-billing-tests.sh` (same pass/fail helpers as `tests/run-api-key-billing-tests.sh`), each run with `GITHUB_OUTPUT` pointing at a temp file:
  - no billing label → `billing=default`, no `::warning::`
  - `billing:team`, `HAS_TEAM_TOKEN=true` → `billing=team`
  - `billing:personal`, `HAS_PERSONAL_TOKEN=true` → `billing=personal`
  - both labels, both tokens true → `billing=default`, stdout contains `::warning::`
  - `billing:team`, `HAS_TEAM_TOKEN=false` → `billing=default`, `::warning::` naming `CLAUDE_CODE_OAUTH_TOKEN_TEAM`
  - unknown `billing:foo` → `billing=default` (no warning needed)
  - labels like `ai-implement` alongside → unaffected
  - neither `ISSUE_LABELS` nor `ISSUE_NUMBER` → exit 2

- [ ] **Step 2:** `bash tests/run-classify-billing-tests.sh` → FAIL (script missing).
- [ ] **Step 3:** Implement `scripts/classify-billing.sh` (header comment in the `classify-agent.sh` style, documenting env and exit codes).
- [ ] **Step 4:** Run the test → all ✓; `shellcheck -x scripts/classify-billing.sh tests/run-classify-billing-tests.sh` clean.
- [ ] **Step 5:** Commit `feat(pipeline): classify the billing label of an issue (#824)`.

### Task 2: Wire the selection into the reusable workflow

**Files:**
- Modify: `.github/workflows/agent-implement.yml` (secrets block ~l.320; new step after "Classify agent" ~l.725; `implement.outputs` ~l.465; the token lines at ~l.875, 1910, 1987, 2468, 2538)
- Modify: `.github/workflows/claude-implement.yml` (secrets block ~l.99)
- Create: `tests/run-billing-label-workflow-tests.sh`
- Modify: `tests/run-api-key-billing-tests.sh` (`WANT_OAUTH`)

**Interfaces:**
- Consumes: Task 1's script and outputs.
- Produces: `implement` job output `billing`; secrets `CLAUDE_CODE_OAUTH_TOKEN_TEAM` / `_PERSONAL` declared on both workflows.

Exact expressions (the only accepted forms):
- implement job: `${{ steps.billing.outputs.billing == 'team' && secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM || steps.billing.outputs.billing == 'personal' && secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL || secrets.CLAUDE_CODE_OAUTH_TOKEN }}`
- review jobs: same with `needs.implement.outputs.billing` in place of `steps.billing.outputs.billing`.

- [ ] **Step 1: Write the new structural test** `tests/run-billing-label-workflow-tests.sh` (PyYAML, same mutation-delta pattern as `run-api-key-billing-tests.sh`) asserting:
  1. both workflows declare the two new secrets with `required: false`;
  2. `implement` has a step `id: billing` running `classify-billing.sh`, placed before the "Run Claude Code" step, whose `if:` does not reference `has-api-key` and whose env passes `HAS_TEAM_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM != '' }}` and `HAS_PERSONAL_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL != '' }}` (presence only, never the value);
  3. `implement.outputs.billing` is `${{ steps.billing.outputs.billing }}`;
  4. no step anywhere contains the bare `${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}`; the five token uses equal the exact expressions above (implement form in `implement`, needs form in `ai_review_ai_merge` / `ai_review_human_merge`);
  5. the `_TEAM` / `_PERSONAL` secrets appear nowhere else except the `billing` step's presence flags.
  Mutations: drop a secret declaration; gate the billing step on `has-api-key`; revert one review-job line to the bare secret; drop the job output.

- [ ] **Step 2: Contract change in `tests/run-api-key-billing-tests.sh` (named on purpose).** #824 changes the contract that "Run Claude Code" gets the bare OAuth token: it now gets the implement-form selection expression. Set `WANT_OAUTH` to the implement-form expression and update the header comment (point 4) to say so. This is a deliberate contract change, not a test edited to go green; it must agree with assertion 4 above.

- [ ] **Step 3:** Run both test files → both FAIL against the current workflow.
- [ ] **Step 4:** Implement in the workflows: declare secrets (descriptions: optional, selected by the `billing:*` label, empty/unset falls back to `CLAUDE_CODE_OAUTH_TOKEN`); add the "Classify billing" step (`if: ${{ !inputs.stub-claude }}`, env `REPO`, `ISSUE_NUMBER`, `GH_TOKEN`, presence flags; `ISSUE_LABELS` already comes from the export step); add the output; replace the five lines. Update the comment above "Run Claude Code" so it names the label.
- [ ] **Step 5:** Run both tests → ✓; `bash tests/run-all.sh` → green; `actionlint` clean.
- [ ] **Step 6:** Commit `feat(pipeline): select the Claude OAuth secret by billing label (#824)`.

### Task 3: Forward the secrets from consumer stubs + host config helper

**Files:**
- Modify: `.github/workflows/agent.yml` (secrets block), `scripts/onboard-consumer.sh` (`build_agent_yml`), `docs/CONSUMER-SETUP.md` (secrets section ~l.55–100 and every stub block that lists `CLAUDE_CODE_OAUTH_TOKEN`)
- Test: `tests/run-onboard-stub-tests.sh`
- Create: `scripts/lib/host-billing.sh`, `tests/run-host-billing-tests.sh`, `setup/host.conf.example`

**Interfaces:**
- Produces (sourced lib): `host_billing_label` → prints `billing:team`, `billing:personal`, or nothing; returns 4 on invalid value or unreadable file. `host_billing_other_label` → prints the opposite label, or nothing when none configured; same return codes. Reads `${AGENT_WORKFLOW_HOST_CONF:-$HOME/.config/agent-workflow/host.conf}`. Syntax `key=value`, `#` comments, blank lines ignored, surrounding whitespace trimmed; keys other than `billing` are ignored (host.conf is a shared file).

- [ ] **Step 1: Failing tests.** In `run-onboard-stub-tests.sh`: generated stub (both claude and opencode variants) contains `CLAUDE_CODE_OAUTH_TOKEN_TEAM: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}` and the `_PERSONAL` line. New `run-host-billing-tests.sh`: no file → empty, rc 0; `billing=team` → `billing:team` / other `billing:personal`; `billing=personal` likewise; comments + blank lines + ` billing = team ` → `billing:team`; `billing=Team` → rc 4; `billing=` → rc 4; unrelated key only → empty, rc 0.
- [ ] **Step 2:** Run both → FAIL.
- [ ] **Step 3:** Implement the lib, the stub lines (with the same "release ordering" note as `ANTHROPIC_API_KEY`), `agent.yml` lines, and `setup/host.conf.example` (documents `billing=`; generic wording).
- [ ] **Step 4:** Tests ✓; `bash tests/run-all.sh` green; shellcheck/actionlint clean.
- [ ] **Step 5:** Update `docs/CONSUMER-SETUP.md`: the two optional secrets, which label selects them, fallback behavior, and that review/self-fix follow the label too (replace the "Review and self-fix always stay on `CLAUDE_CODE_OAUTH_TOKEN`" line accordingly); add the lines to each stub block.
- [ ] **Step 6:** Commit `feat(pipeline): forward per-billing OAuth secrets and add host billing config (#824)`.

### Task 4: Dispatchers apply the label

**Files:**
- Modify: `scripts/ensure-issue-labels.sh` (registry), `scripts/autopilot.sh` (startup validation + dispatch call ~l.410), `commands/gh/implement.md` ("Apply the label(s)" section)
- Test: `tests/run-autopilot-driver-tests.sh`, `tests/run-script-tests.sh` (ensure-labels coverage)

**Interfaces:**
- Consumes: Task 3's `host_billing_label` / `host_billing_other_label`.

- [ ] **Step 1: Failing tests.**
  - ensure-issue-labels: output/gh log contains `billing:team` and `billing:personal` creates.
  - autopilot driver with `AGENT_WORKFLOW_HOST_CONF` → `billing=team`: the dispatch call is `--add-label ai-implement,ai-review-ai-merge,billing:team --remove-label billing:personal` (one call, #365).
  - no host.conf: dispatch call unchanged (`--add-label ai-implement,ai-review-ai-merge` with no billing args).
  - invalid host.conf: driver exits 4 before any mutating `gh` call (gh log has no `issue edit`).
- [ ] **Step 2:** Run → FAIL.
- [ ] **Step 3:** Implement. Add `create billing:team` / `create billing:personal` (color `C5DEF5`, descriptions "Bill this run to the team Claude subscription" / "…personal…"). In autopilot, resolve the label once at startup next to the config load (invalid → `die … 4`), then extend the dispatch edit. Before relying on `--remove-label`, verify with the gh mock contract and `gh issue edit --help` that removing a label that exists in the repo but not on the issue is accepted; record the finding in a code comment.
- [ ] **Step 4:** Tests ✓; `bash tests/run-all.sh` green.
- [ ] **Step 5:** `commands/gh/implement.md`: source `$HOME/.claude/scripts/lib/host-billing.sh`; if a label is configured, `gh label create` both billing labels with `--force`, then apply it **before** the `ai-implement` call (`gh issue edit <N> --add-label <label> --remove-label <other>`) so the run sees it; invalid host.conf → stop and report; mention the applied billing label in the final report.
- [ ] **Step 6:** Commit `feat(autopilot): apply the host's billing label on dispatch (#824)`.

### Task 5: Operator docs and changelog

**Files:**
- Modify: `docs/AUTOPILOT.md`, `setup/agent-autopilot.service`, `CHANGELOG.md`

- [ ] **Step 1:** Doc tests first where a doc test exists (`grep -l AUTOPILOT.md tests/*.sh`); add an assertion that AUTOPILOT.md documents `host.conf` and the `.envrc` directory as an edit point, run → FAIL.
- [ ] **Step 2:** `docs/AUTOPILOT.md`: a "Billing" subsection (host.conf, labels, secrets, fallback); mark the `.envrc` directory (`~/repos/github/freaxnx01/public`) as an edit point — on some hosts the `.envrc` sits one level up, and every `direnv exec` path in the doc and the unit must name the same directory. `setup/agent-autopilot.service`: an `# EDIT POINT:` comment at the `direnv allow` line and above `ExecStart`.
- [ ] **Step 3:** `CHANGELOG.md` `[Unreleased]` → `Added`: billing label (#824).
- [ ] **Step 4:** `bash tests/run-all.sh` green; `pre-commit run --all-files` (after `git add`) clean.
- [ ] **Step 5:** Commit `docs(autopilot): document host billing config and the .envrc edit point (#824)`.
