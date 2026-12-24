# Keep `OPENROUTER_API_KEY` out of the opencode agent's shell (#1007)

Status: **draft, blocked on two owner decisions (B1, B2).** There is no
implementation plan yet. The headless enrich run on 2026-12-22 stopped here,
because how a credential is delivered is a one-way door it may not decide alone.

## Problem

The key is in the environment of opencode and of everything opencode starts:

| Job | Step | How opencode gets the key |
|---|---|---|
| `implement` | `Run OpenCode` | step `env:` |
| `ai_review_ai_merge` | `Self-fix loop (AI-merge optional self-fix pass)` | step `env:`, through `self-fix-loop.sh` and `scripts/lib/agent-cmd-opencode-fix.sh` |
| `ai_review_human_merge` | `Self-fix loop (human-merge optional self-fix pass)` | same |

opencode builds the Bash tool's environment from its own `process.env`, so a
prompt-injected `env` prints the key. The Claude scrub (#835) does not cover it.

## Goals

- A command run by the agent cannot read the key from an environment, a file, or
  another process.
- opencode still reaches OpenRouter, in both the implement and the self-fix path.
- A test fails if either stops being true.

## Non-goals

- `GH_TOKEN`: the agent needs it to push and open its PR.
- Stopping the agent from *spending* on the key during its own run. It drives a
  paid model by design; the aim is that it cannot take the key away.
- The Claude path, and Azure DevOps (runs Claude only).

## Open decisions

### B1: how does opencode authenticate?

**Recommended: a local proxy holds the key, and opencode runs in bubblewrap with a
dummy key** (option 1 below).

1. **Proxy + sandbox (recommended).** A small loopback proxy holds the real key and
   adds the `Authorization` header. opencode gets `options.baseURL` pointing at the
   proxy and a dummy `apiKey`, and runs in its own user and PID namespace.
   The key is never inside the sandbox, so this does not depend on how opencode
   passes its environment on. Cost: a new component in the path of every request.
2. **Strip the variable from the Bash tool** (a `shell.env` plugin or a wrapper
   shell). Small, but opencode itself still holds the key, and a process of the same
   user can read `/proc/<pid>/environ`. Fails the first criterion.
3. **Credential file** (`auth.json`, or a config file). opencode must be able to
   read it, and the agent runs as the same user. Fails the first criterion.
4. **opencode permission rules.** Command patterns are easy to get around, and
   `scripts/lib/opencode-permissions.sh` already says they are no containment
   boundary. Fails the first criterion.
5. **Accept the residual.** Keep today's rule: personal key, personal-account repos
   only. No work, and the exposure stays.

### B2: what happens on a runner where bubblewrap does not work?

GitHub-hosted runners get it from `scripts/setup-subprocess-isolation.sh`. A
self-hosted runner has to provide it.

- **Run with the proxy but without the sandbox, and warn (recommended).** This
  matches what #1024 chose for Claude. The key is still in no environment and no
  file the agent can read. What remains is reading the proxy's memory, where the
  host allows it (`ptrace_scope=0`, or passwordless `sudo`).
- **Refuse opencode on that runner.** Strict, but every opencode run there fails
  until the runner is fixed.
- **Fall back to Claude.** Runs continue, but silently move cost to the
  subscription.

## Evidence (2026-12-22)

Measured with a dummy key and a local stub API, on **opencode 1.14.48**. The
pipeline pins **1.15.13**, so this must be repeated there. No Bash tool call was
exercised.

- opencode sent its requests to the configured `baseURL`, with the dummy key as the
  bearer token.
- It did the same inside `bwrap --dev-bind / / --unshare-user --unshare-pid
  --proc /proc --cap-drop ALL`.
- `sudo` does not work inside that sandbox (`no new privileges`).
- On a 402, the error event's `metadata.url` was the **local** address, not
  `openrouter.ai`. See "Error host" below.

## Design, if B1 is approved as recommended

1. **Proxy.** Listens on `127.0.0.1` on a free port. It has one fixed upstream,
   `https://openrouter.ai`, and accepts only the paths opencode needs (measured so
   far: `POST /api/v1/chat/completions`). It passes streamed responses through
   unbuffered, passes status codes and bodies through unchanged, and logs no
   headers.
2. **Key hand-over.** The proxy reads the key from stdin, never from argv, a file or
   its own environment. It must also not sit in the environment of a parent that
   stays alive during the agent run, because `/proc/<ppid>/environ` keeps a
   process's initial environment even after `unset`. So a separate step starts the
   proxy, and the agent steps no longer list `OPENROUTER_API_KEY`.
3. **Preflight.** `check-opencode-auth.sh` moves to the step that has the key. A
   missing key must still produce today's `AuthError` result.
4. **Sandbox.** One shared wrapper starts opencode for both call sites, with the
   namespace flags above. `scripts/probe-subprocess-isolation.sh` already decides
   whether bubblewrap works, but is written for the Claude steps, so its gating
   needs extending.
5. **Read-only paths.** `.claude-pipeline/`, `.git/hooks` and `.git/config` are
   mounted read-only. Later steps run them outside the sandbox. The plan must check
   that `git push` and `gh pr create` still work with that.
6. **Error host.** `classify-failure.sh` accepts a 402/403 as `out_of_credits` only
   when the host is `openrouter.ai`. With the proxy the host becomes `127.0.0.1`, and
   an empty balance would stop pausing the repo. `adapt-opencode-result.sh` must map
   exactly this run's proxy origin back to `openrouter.ai`, and no other local
   address.
7. **Config.** `opencode-model-config.sh` and `opencode-permission-config.sh` emit
   the `baseURL` and dummy key. The latter has no provider block today.

`Classify failure` keeps the real key: it runs in the gate job, with no agent.

## Tests

- **Layer 1:** the proxy against a stub upstream (header replaced, other paths
  refused, streaming, 402 passed through); the adapter's host mapping; the wrapper's
  arguments with and without bubblewrap.
- **Structural:** no step that starts an agent lists `OPENROUTER_API_KEY`. Also
  driven against a mutated workflow, as in `tests/run-agent-isolation-tests.sh`.
- **End to end, pinned opencode, no network:** a stub API answers with a Bash tool
  call that dumps `env` and every readable `/proc/*/environ`. A sentinel key must be
  missing from the output, and the stub upstream must have received it. This is the
  test that pins the first acceptance criterion.

## Residual risks

- The agent can send requests through the proxy while its run lasts.
- If the runner exposes a Docker socket, the agent can leave the sandbox through it.
- Without bubblewrap, see B2.

## Consequences

- Inside the sandbox the agent has no `sudo`. A consumer whose opencode runs install
  system packages that way will break.
- If the proxy dies, the run fails. It needs a readiness check before opencode
  starts and a clear error.
- `docs/RUNNER-REQUIREMENTS.md` lists no Python. If the proxy is written in Python,
  that contract changes.
- The rule that only personal-account repos get this key stays until the owner lifts
  it.

## Delivery

The change edits `.github/workflows/agent-implement.yml`, which the pipeline's App
token cannot push (#469, #646). Implement it locally; do not label it
`ai-implement`.
