# Billing label: choose the Claude OAuth secret per dispatch (#824)

## Intent

Every `ai-implement` run bills one repo secret, `CLAUDE_CODE_OAUTH_TOKEN`, no
matter who dispatched it. Operator rule: the subscription follows **where the
task is created** (team host → team subscription, personal host → personal),
not who owns the repo. Public consumers stay on GitHub-hosted runners, so the
runner cannot carry the decision; the issue has to.

## Goals

- An optional issue label `billing:team` / `billing:personal`, applied by the
  dispatcher, picks `CLAUDE_CODE_OAUTH_TOKEN_TEAM` /
  `CLAUDE_CODE_OAUTH_TOKEN_PERSONAL` for **every** Claude call of the run:
  implement, both review jobs, and self-fix.
- The dispatchers (autopilot driver, `/gh:implement`) read the choice from one
  per-host file, `~/.config/agent-workflow/host.conf`, key `billing=`.
- Make the `.envrc` directory in `docs/AUTOPILOT.md` and
  `setup/agent-autopilot.service` a documented edit point (side note).

## Non-goals

- The `ANTHROPIC_API_KEY` / Agent SDK path (#540, #752) is unchanged; the label
  only chooses among OAuth tokens.
- Migrating other consumer repos' stubs (separate follow-up).
- Azure DevOps pipeline.

## Anti-goals

- Breaking an existing consumer: no label, an unknown `billing:*` value, or a
  selected secret that is not set must all fall back to
  `CLAUDE_CODE_OAUTH_TOKEN` and never fail a run.
- A token value in logs.

## Approaches

1. **Classifier script + expression selection (picked).** A new
   `scripts/classify-billing.sh` reads the issue's labels at run time (the
   same `ISSUE_LABELS` seam as `classify-agent.sh`) and emits
   `billing=team|personal|default`. It is exposed as an `implement` job output.
   Each Claude step picks its secret with
   `billing == 'team' && secrets.TEAM || billing == 'personal' && secrets.PERSONAL || secrets.CLAUDE_CODE_OAUTH_TOKEN`.
   An empty secret makes the `&&` branch falsy, so the fallback comes for free.
2. **Label read from `github.event.issue.labels` in the stub.** Rejected: when
   the dispatcher adds `billing:*` in the same edit as `ai-implement`, the
   payload's label set is not guaranteed to include it, and the reusable
   workflow cannot see the event when called from another dispatcher.
3. **Dynamic `secrets[...]` indexing.** Rejected: harder to read and to test
   structurally, and no fallback without the same expression anyway.

## Design

- **Workflow** (`agent-implement.yml`): declare the two new secrets,
  `required: false`. Add a "Classify billing" step in `implement` (before the
  Claude step) → job output `billing`. Replace the five
  `secrets.CLAUDE_CODE_OAUTH_TOKEN` uses (implement step, review + self-fix in
  both review jobs) with the selection expression; the review jobs read
  `needs.implement.outputs.billing`. The step is **not** behind the API-key
  gate: on the SDK path implement bills the API credit, but review and
  self-fix still bill OAuth. `billing` is added to the `implement` job's
  `outputs:`.
- **Classifier rules**: exactly one `billing:team` or `billing:personal` →
  that value; neither → `default`; **both → `default` plus a `::warning::`**
  (conflicting labels must not silently pick a subscription). When the chosen
  secret is not set, the run falls back to `CLAUDE_CODE_OAUTH_TOKEN` and emits
  a `::warning::` annotation so the wrong-subscription bill shows in the run
  summary. Only the source is logged, never a value.
- **Shim + stubs**: `claude-implement.yml`, this repo's `agent.yml`, the stub in
  `docs/CONSUMER-SETUP.md` and `scripts/onboard-consumer.sh` forward the two
  secrets (stubs do not use `secrets: inherit`).
- **Host config helper** `scripts/lib/host-billing.sh` (auto-installed to
  `~/.claude/scripts/lib/` by `link-commands.sh`): `host_billing_label` prints
  `billing:team`, `billing:personal`, or nothing when the file or key is
  absent; an invalid value is a hard error (exit 4), never a silent default.
  Path override: `AGENT_WORKFLOW_HOST_CONF`.
- **Labels exist before the edit**: `gh issue edit` is atomic over labels, so
  one missing label fails the whole edit. Both `billing:*` labels go into
  `scripts/ensure-issue-labels.sh`'s registry, which autopilot already runs
  before a repo's first dispatch; `/gh:implement`'s label-create step creates
  them too.
- **Stale label**: a dispatch adds its host's label and removes the opposite
  one in the same edit, so an issue re-dispatched from another host does not
  keep the earlier host's billing. (Builder: verify `--remove-label` on a
  label that exists in the repo but not on the issue is a no-op.)
- **Autopilot**: at dispatch, add the host's billing label alongside
  `ai-implement,ai-review-ai-merge`. Invalid host.conf fails the run before any
  write.
- **`/gh:implement`**: same helper; adds the label in the same edit as
  `ai-implement` when one is configured; mentions it in its report.
- **Docs**: `CONSUMER-SETUP.md` secrets section, `AUTOPILOT.md` (host.conf,
  `.envrc` path edit point), `setup/host.conf.example`, `agent-autopilot.service`
  comment, CHANGELOG `[Unreleased]`.
- **Tests**: Layer-1 fixture tests for `classify-billing.sh` and
  `host-billing.sh`; a structural test (in the style of
  `run-api-key-billing-tests.sh`, with mutations) asserting no Claude step reads
  the bare `secrets.CLAUDE_CODE_OAUTH_TOKEN` any more and every one uses the
  selection expression; autopilot dispatch test covers the label.
- **Existing contract change**: `tests/run-api-key-billing-tests.sh` check 4
  pins "Run Claude Code" to the bare `secrets.CLAUDE_CODE_OAUTH_TOKEN`. #824
  changes that contract on purpose, so updating its `WANT_OAUTH` is its own
  plan task with that reason, consistent with the new structural test — not
  an edit to make a test green.
- **Public repo**: examples and docs say "team host" / "personal host" only;
  no real host, org or subscription names.

## Left to the builder

Exact step placement, log wording, and how the existing autopilot test harness
mocks the label call.
