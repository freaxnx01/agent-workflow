# Billing source in the run report (#751) — design

## Intent

Since #540 and #752 a Claude implement run bills either the API key (through
the Claude Agent SDK) or the Max subscription (through
`claude-code-base-action`). The run report on the issue shows `Cost`, `Model`
and `Agent`, but not which of the two paid. A reader cannot tell real API spend
from subscription usage without opening the workflow run.

The goal: every implement run report states its billing source in the meta
line, for example

```text
**Model:** claude-sonnet-5 · **Agent:** claude · **Plan:** enriched · **Billing:** API key
```

Decided with the operator (2026-12-05): the source is the trusted
`has-api-key` output of the `Detect API key` step, not `apiKeySource` from the
`init` event. `Detect API key` runs before any agent step and is what selects
the SDK step or the base-action step, so it is the fact that decides billing.
`apiKeySource` sits in the execution log, which is written after the agent ran
and is evidence under ADR-020, so it would need re-validation in the gate for no
added accuracy.

## Goals

- The implement job exposes `has-api-key` as a trusted job output, next to
  `max-turns` and `has-plan`.
- `implement_gate`'s `Post run report` step passes it as `HAS_API_KEY`.
- `post-run-report.sh` appends ` · **Billing:** <source>` to the meta line:

  | `AGENT` | `HAS_API_KEY` | Rendered |
  |---|---|---|
  | `claude` | `true` | `**Billing:** API key` |
  | `claude` | `false` | `**Billing:** subscription` |
  | `opencode` | any | `**Billing:** OpenRouter` |
  | `claude` | empty or other | no Billing field |
  | empty | any | no Billing field |

- With `HAS_API_KEY` unset the comment is byte-identical to today, so the golden
  files and older reports stay valid.

## Non-goals

- A remaining-balance figure (needs an Admin API key in CI and puts account
  financials into public repos).
- Reading `apiKeySource` from the execution log, or a cross-check between the
  two.
- A `billing` field in the hidden `ai-run` marker (ADR-021) and `/ai-stats`.
- The pre-agent failure report (no agent ran, nothing was billed) and the Azure
  DevOps path (`implement-azdo.sh`).

## Design

### Workflow — `agent-implement.yml`

- In the implement job's `outputs:` block, in the trusted group right after
  `has-plan`:

  ```yaml
      has-api-key:         ${{ steps.api_key.outputs.has-api-key }}
  ```

  `Detect API key` (`id: api_key`) has no `if:` and runs before the first agent
  step, so the output is trusted like `has-plan`. It carries only `true` or
  `false`, never the key.
- In `implement_gate`'s `Post run report` step `env:`, after `HAS_PLAN`:

  ```yaml
          HAS_API_KEY: ${{ needs.implement.outputs.has-api-key }}
  ```

### Script — `scripts/post-run-report.sh`

- Document `HAS_API_KEY` in the header's optional-env list.
- Read it next to `HAS_PLAN`: `HAS_API_KEY="${HAS_API_KEY:-}"`.
- After the `Plan` field is appended to `MODEL_AGENT_LINE`, append the Billing
  field per the table above. Only the exact values `true` and `false` count,
  so an unexpected value renders nothing rather than a wrong source.

### Documentation

`docs/CONSUMER-SETUP.md`, `ANTHROPIC_API_KEY` section, "Verify after the first
run" bullet: the run report on the issue now shows `**Billing:** API key`; the
`claude-raw-output` artifact check stays as the deeper proof.

## Testing

- **Layer 1, `tests/run-script-tests.sh`**, next to the `HAS_PLAN` cases, with
  `RENDER_ONLY=1` and `result-success-cheap.json`:
  1. `AGENT=claude HAS_API_KEY=true` → contains `· **Billing:** API key`.
  2. `AGENT=claude HAS_API_KEY=false` → contains `· **Billing:** subscription`.
  3. `AGENT=opencode HAS_API_KEY=false` → contains `· **Billing:** OpenRouter`.
  4. `AGENT=claude`, `HAS_API_KEY` unset → no `**Billing:**`.
  5. `AGENT=claude HAS_API_KEY=yes` → no `**Billing:**`.
- **Layer 1, `tests/run-run-report-golden-tests.sh`**: the wiring loop also
  checks `HAS_API_KEY: ${{ needs.implement.outputs.has-api-key }}` in the
  `Post run report` step. The golden files do not change.
- **Layer 1, `tests/run-script-tests.sh`**: the implement job's outputs contain
  `has-api-key: ${{ steps.api_key.outputs.has-api-key }}`.
- `tests/run-api-key-billing-tests.sh` stays green: the key itself still reaches
  only `Detect API key` and `Run Claude Agent SDK`.

## Acceptance criteria

- A Claude run with the key set reports `**Billing:** API key`; without it,
  `**Billing:** subscription`; an OpenCode run reports `**Billing:** OpenRouter`.
- With `HAS_API_KEY` unset the rendered comment is unchanged (golden tests
  green).
- `has-api-key` is a trusted implement-job output and reaches `Post run report`
  as `HAS_API_KEY`, both enforced by tests.
- No step besides the two from #752 receives `ANTHROPIC_API_KEY`.
- `docs/CONSUMER-SETUP.md` mentions the Billing field.

## Risks

- **The label states the configured path, not the invoice.** It says which
  credential the run used, not which credit pool Anthropic charged (Max API
  credit or purchased credit). The docs keep the Console check for that.
