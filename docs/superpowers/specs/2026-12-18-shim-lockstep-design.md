# Restore the `claude-implement.yml` shim to lockstep, and guard it (#379) — Design

## Intent

`.github/workflows/claude-implement.yml` is the deprecated compatibility shim kept so
consumers still pinning the old path keep loading. Its header promises it "forwards
every input, secret, and output verbatim to `agent-implement.yml`", but it has drifted:
it declares 20 `workflow_call` inputs, `agent-implement.yml` declares 30.

Two failure modes follow:

1. Features silently unavailable to shim consumers (AI-merge, human-merge, self-fix,
   retry escalation).
2. A consumer that follows current docs and sets e.g. `ai-review-ai-merge: true` on the
   shim hard-fails **every** run — GitHub rejects an undeclared `workflow_call` input.

## Findings beyond the issue

A structural comparison of the two `workflow_call` blocks shows the drift is wider
than the ten inputs the issue lists:

| Kind | Drift |
|---|---|
| Inputs missing from the shim | `ai-review-ai-merge`, `ai-review-human-merge`, `claude-timeout-minutes`, `escalate-model`, `escalate-on-retry`, `max-attempts`, `review-model`, `self-fix`, `self-fix-max-iterations`, `stub-self-fix-verdict-sequence` |
| Secrets missing from the shim | `NTFY_TOKEN`, `NTFY_URL` — the shim forwards with `secrets: inherit`, and a caller can only pass a secret the shim declares (shim comment at `claude-implement.yml:108-110`) |
| Defaults that differ | `agent` (shim `claude`, real `opencode`), `default-model` (shim `claude-sonnet-5`, real `z-ai/glm-5.2`), `max-turns` (shim `30`, real `50`) |
| Stale removal promise | Shim header (`claude-implement.yml:14-15`) and `docs/CONSUMER-SETUP.md:205-209` say the shim "is removed at v2". `v2` is already cut (tag `v2` is on `main`, `VERSION` = 2.11.0) and the shim shipped in it. |

## Goals

- A consumer on `claude-implement.yml` can set every input and pass every secret
  `agent-implement.yml` accepts.
- A Layer-1 test fails the moment the two input or secret lists diverge again — names,
  types, defaults (minus a frozen allowlist), and verbatim forwarding.
- `docs/CONSUMER-SETUP.md` says which path consumers belong on and how to migrate,
  including the three defaults that differ.

## Non-goals

- Removing the shim. That is a breaking change to a public interface pinned at the
  moving `v2` tag, so it belongs to v3 (where the other deprecated names already go,
  `CHANGELOG.md:621`, `:674`).
- Aligning the three drifted defaults (see Approaches / Decisions).
- A runtime deprecation warning in the shim.
- Output lockstep. The shim's outputs are deliberately v1-spelled aliases
  (`claude-implement.yml:130-131`); outputs missing from a callee do not hard-fail a run.
- Fixing `@v1` pins. `uses: ./…` resolves at the caller's pinned ref, so a fix on
  `main` reaches `@v2` callers only.

## Anti-goals

- Changing behaviour for an existing shim consumer who sets nothing new. Every added
  input must carry `agent-implement.yml`'s exact type and default, which is what the
  consumer already gets today (the shim does not pass it, so the callee default applies).

## Approaches

1. **Restore lockstep + structural drift test** (chosen). Add the ten inputs and two
   secrets, forward each verbatim, and add `tests/run-shim-lockstep-tests.sh` that
   compares the two `workflow_call` blocks with PyYAML and mutation-tests itself.
   Reversible and purely additive.
2. **Drop the shim now.** Cheapest long-term, but it breaks every `@v2` caller on the
   old path the moment the `v2` tag moves — a one-way door on a public interface.
   Rejected.
3. **Generate the shim from `agent-implement.yml`** (a script that rewrites the
   `workflow_call` block). Removes the drift class entirely, but adds a generator and a
   regeneration step for a file that dies at v3. The test in (1) gives the same
   guarantee — drift cannot merge — at a fraction of the machinery. Rejected.

## Design

### Shim (`.github/workflows/claude-implement.yml`)

- Add the ten inputs with type and default copied from `agent-implement.yml`.
- Forward each in `jobs.forward.with` as `${{ inputs.<name> }}`.
- Declare `NTFY_TOKEN` and `NTFY_URL` as `required: false` secrets.
- Keep `agent`, `default-model`, `max-turns` defaults frozen at their current shim
  values, each with a one-line comment pointing at the test's allowlist.
- Header: replace "(identical interface)" with a statement that the interface is
  identical except three frozen defaults; replace "removed at the next major (v2)"
  with "removed at v3"; mention the lockstep test by path.

### Test (`tests/run-shim-lockstep-tests.sh`)

Same harness shape as `tests/run-api-key-billing-tests.sh`: a Python `check` that
prints one problem per line, a clean-run assertion on the real files, and a mutation
loop asserting each problem appears as a **delta** against the clean report.

Checks:

1. Every `agent-implement.yml` input is declared in the shim, and vice versa.
2. For each shared input, `type` and `required` match.
3. For each shared input, `default` matches, except `FROZEN_DEFAULTS =
   {"agent": "claude", "default-model": "claude-sonnet-5", "max-turns": 30}` — those
   must equal their frozen value exactly (so an accidental alignment is caught too).
4. Every shim input is forwarded in `jobs.forward.with` as exactly
   `${{ inputs.<name> }}`, and `with` has no key that is not a declared input.
5. Secret names are equal both ways.

Mutations: drop a shim input, add a callee input, drop a forward, change a type, change
a non-frozen default, change a frozen default, drop a shim secret.

`tests/run-all.sh` discovers `run-*-tests.sh` automatically, so no registration step.

### Docs (`docs/CONSUMER-SETUP.md`)

Rewrite the "Migrating from `claude-implement.yml`?" note (lines 205-209):

- Consumers belong on `agent-implement.yml@v2`; the shim is kept through v2 and
  removed at v3.
- Migration is the `uses:` path change, **plus** setting `agent: claude`,
  `default-model: claude-sonnet-5`, `max-turns: 30` explicitly if the consumer relied
  on the shim's defaults — otherwise the switch moves them to `opencode`/OpenRouter.
- `@v1` pins of the shim never receive inputs added after v1; those consumers must
  migrate.

### CHANGELOG

No hand edit needed: git-cliff (`cliff.toml`) generates the entry from the `fix(workflows):` commit subject at release, and release commits (`chore(release): vX.Y.Z`) are what write `CHANGELOG.md`.

## What's left to the builder

- Exact comment wording in the shim and the doc note.
- Ordering of the new inputs in the shim (suggested: same order as in
  `agent-implement.yml`).
