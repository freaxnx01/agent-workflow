# Pipeline wave 2026-12-17 — handoff

State of the agent-workflow dispatch wave (#807, #797, #738, #694, #739) when the
context was cleared. Repo: `freaxnx01/agent-workflow`. gh writes need
`direnv exec /home/admin/repos/github/freaxnx01 gh …` (default login is read-only);
git push needs `GITHUB_TOKEN="$(direnv exec /home/admin/repos/github/freaxnx01 bash -c 'echo $GH_TOKEN')"`.
The shell here does not word-split `$VAR` holding spaces — write `--repo freaxnx01/agent-workflow` out.

## Done

- **#807 tutorial "Other forges"** — PR #832 merged; live at `docs/GETTING-STARTED.md#other-forges`.
  README link to it: PR #837 merged.
- **#738** (self-fix stale head SHA) — PR #834 merged, issue closed.
- **#797** enriched (spec `docs/superpowers/specs/2026-12-16-claude-billing-pause-design.md`,
  plan `docs/superpowers/plans/2026-12-16-claude-billing-pause.md`, PR #826) and dispatched.
- Repo secret `ANTHROPIC_API_KEY` deleted (owner's decision). Dispatches bill via label
  `billing:team` → `CLAUDE_CODE_OAUTH_TOKEN_TEAM` (v2.11.0, #824); host.conf says `billing=team`.
- Filed **#839**: `/gh:implement` workflow-file guard (`plan_section` in
  `scripts/lib/plan-workflows.sh`) stops at the first `##` after `## Implementation Plan`, so it
  misses every task behind `## Global Constraints`. Until fixed, check plans with a direct
  `plan_workflow_paths < body` too.
- Evidence comments on #797 (both billing shapes).

## Open — owner decisions already made (2026-12-17)

Owner said: keep monitoring and **merge when approved**.

1. **PR #833 (#694 size labels, branch `feat/694-enrich-size-labels`)** — review `request_changes`
   (1 blocking: `plan_size_for` / enrich.md Step 5.6 fail open to `size:s` on a missing plan file;
   plus 4 lows). A background subagent was fixing it (rebase on main, TDD fix, force-with-lease push).
   **Check first:** does the branch carry a new commit like `fix(enrich): fail closed …`? If not,
   redo it from the review comment's Concerns list (skip the "non-dispatch label on split parent" one).
   Then review the diff yourself, and merge if clean.
2. **PR #836 (#797 claude_billing, branch `fix/797-claude-billing-pause`)** — review
   `request_changes`: the workflow is not wired. Decision: **push the wiring onto this PR branch
   myself** (the pipeline cannot push workflow files):
   - `.github/workflows/agent-implement.yml:1517` — alarm step `if:` →
     `always() && steps.classify_failure.outputs.pause == 'true'`
   - `:1699` judge warning — key on the pause output (pass it as env, e.g. `PAUSE`), not
     `FAILURE_CLASS == out_of_credits`
   - `:394` failure-class description — add `claude_billing`
   - check `tests/run-pipeline-alarm-tests.sh` for assertions on the old `contains(...)` string;
     update consistently; `actionlint`; `tests/run-all.sh`
   - docs claim at `docs/CONSUMER-SETUP.md:567` is then true; fix `docs/ALARMS.md` "wiring is a
     separate PR" note. Then review and merge.
3. **#739 (review-only re-run)** — the plan creates `.github/workflows/agent-review.yml`,
   `agent-review.test.yml`, `review.yml`; pipeline cannot push those. Decision: **implement in
   session, subagent-driven**, from `docs/superpowers/plans/2026-12-07-review-only-rerun.md`
   (also inlined in the issue body). Open a PR; merge after review. Issue body: Task 4 can be
   split off; consumer stubs need a release.

## Merge procedure (what worked)

- `gh pr update-branch <n> --rebase` when `BEHIND`; wait for **required** checks only
  (`gh pr checks <n> --required`: `gate-selftest`, `test`); `gh pr ready <n>`;
  `gh pr merge <n> --squash --delete-branch`. Never `--auto` on a fresh head.
- Approved PRs stay draft (bug **#788**) — mark ready by hand.
- `run-enrich-reenrich-doc-tests.sh` SIGPIPE flake (**#831**) — rerun failed jobs.
- `agent-implement-test` runs get cancelled by a branch update; not required.

## Parked

- #781, #788, #831, #839: `needs-enrichment`, not touched.
- `scripts/lib/agent-cmd-enrich.sh:70` `USAGE_LIMIT_RE` misses "hit your org's monthly spend limit"
  (autopilot CLI wrapper) — not filed yet.
