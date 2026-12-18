# Advisor Tool headless spike — design (#171)

**Status:** Blocked. A human has to decide before any run happens (`needs-human`).
**Issue:** [#171](https://github.com/freaxnx01/agent-workflow/issues/171)
**Follows:** ADR-008 (`docs/DECISIONS.md:976`)

## Goal

Answer one yes/no question: does the Advisor Tool engage in a headless
`ai-implement` run? Record the answer as an addendum to ADR-008. This is a
single probe, not a benchmark.

## Evidence gathered during enrichment (2026-12-18)

These are data probes only. No pipeline run was made.

1. **ADR-008's version premise is stale.** ADR-008 reasons about CLI 2.1.218
   (`docs/DECISIONS.md:994-996`). The `implement` step now pins
   `anthropics/claude-code-base-action@b95ab06…`, which installs **CLI 2.1.270**
   (`.github/workflows/agent-implement.yml:901`).
2. **The advisor works in non-interactive mode on a newer CLI.** The autopilot
   enrich lane runs `claude --print` on this host (CLI **2.1.352**), and that
   session had a working `advisor` tool. On this host it is switched on by a
   user-level settings key, `"advisorModel": "opus"`, in
   `~/.claude/settings.json:2`. No CLI flag was involved.
3. **There is a candidate injection path.** The action's main branch accepts a
   `settings` input next to `claude_args`
   (`.github/workflows/agent-implement.yml:914-917`). The implement step uses
   `claude_args` only today (`:937-940`). The candidate change is therefore
   `settings: '{"advisorModel":"opus"}'`, not a new `claude_args` flag.
4. **How to verify.** The step's own comment names the `init` object in the
   `claude-raw-output` artifact as the only proof that an argument landed
   (`.github/workflows/agent-implement.yml:931-935`). The run's result/usage
   block shows whether an advisor-model call happened.

## Proposed experiment (needs human approval)

1. Use the existing sandbox `agent-action-sandbox`, which #752 already uses as
   its measurement repo. Do not create a new repo.
2. On a branch of agent-workflow, add
   `settings: '{"advisorModel":"opus"}'` to the `implement` step, run the
   executor on `--model sonnet`, and point the sandbox's consumer stub at that
   branch.
3. Dispatch one small `ai-implement` issue in the sandbox.
4. Read `claude-raw-output`:
   - Did `init` list the advisor tool or the advisor model?
   - Did the usage/cost breakdown include an advisor-model (Opus) call?
5. Write the result into ADR-008 as an addendum, whatever it is. If the tool
   is missing on 2.1.270, record that as well. The answer may change once the
   action pins a newer CLI.

## Blocked items (one-way doors)

- ⛔ **Paid live run.** The probe spends subscription quota, which it shares
  with real dispatches (#456). The advisor calls are extra Opus usage on top.
- ⛔ **Credentials and sandbox wiring.** Pointing a sandbox consumer at an
  experimental workflow branch, and any secret or App setup it needs, is
  operator work.
- ⛔ **Executor cannot do this.** The `ai-implement` agent works inside one repo
  with a scoped App token. It cannot fire a run in another repo and read that
  run's artifacts. So this spike is operator-run, not dispatchable.

## Out of scope

- Wiring the advisor into the production `implement` step. That is a separate
  decision after the probe.
- Contacting Anthropic support. The issue mentions it, but it is not needed now
  that a settings-key candidate exists (evidence item 2).
