# pipeline-ref skew: name the cause instead of exit 127 (#323)

## Intent

A consumer that pins `uses: …/agent-implement.yml@vN` but leaves `pipeline-ref`
at its default (`main`) runs vN's workflow against `main`'s scripts. When a
script the pinned workflow calls has been renamed or deleted on `main`, the run
dies with a bare `bash: …: No such file or directory` / `exit 127` and nothing
points at version skew. Each affected repo rediscovers the cause by hand.

Goal: when the two halves disagree, the run says so in one annotation that names
the missing scripts and the fix (`pipeline-ref` matching the `uses:` ref).

## Reproduction (measured)

- `git show v1:.github/workflows/agent-implement.yml` line 393 runs
  `bash .claude-pipeline/scripts/check-auto-review-gate.sh`.
- `origin/main` has no `scripts/check-auto-review-gate.sh` (renamed to
  `check-ai-merge-gate.sh`; `check-preview-gate.sh` likewise became
  `check-human-merge-gate.sh`, ADR-009 / #280).
- Scripts referenced by any `v1` workflow and missing on `main`: exactly
  `scripts/check-auto-review-gate.sh` and `scripts/check-preview-gate.sh`.

## What already exists

- `scripts/onboard-consumer.sh:363,419,446,474,516` already writes
  `pipeline-ref: $REF` into every generated stub, so new repos do not hit this.
  The issue's "onboarding" fix is done; nothing to plan.
- `scripts/migrate-consumers.sh:155-160` already rewrites `pipeline-ref` during
  a bulk migration.
- `check-major-drift.sh` skips any non-`vN` ref, so a consumer on
  `pipeline-ref: main` gets no signal from it — the blind spot this closes.

## Two populations, two levers

1. **Frozen `@v1` consumers.** `v1` no longer moves, so no workflow change ever
   reaches them; they only ever see `main`'s *scripts*. The only lever is the
   scripts side: put **tombstones** back on `main` at the two retired names.
   Each prints a `::error::` naming the skew, the successor script and the fix,
   then exits 1.
2. **`@v2` and later.** Add a **preflight step** to the pinned workflow YAML
   itself, right after the scripts are checked out (or mirrored in self-test
   mode) in every job: it checks that each script the workflow calls exists in
   `.claude-pipeline/`, and on a miss fails with one `::error::` listing the
   missing paths and the remedy. The list of required scripts lives in the
   workflow file (workflow-level `env: REQUIRED_PIPELINE_SCRIPTS`), not in a
   script — a script fetched from the skewed ref cannot be trusted to describe
   the workflow that called it.

A Layer-1 test keeps each workflow's list equal to the set of
`.claude-pipeline/scripts/*.{sh,mjs}` paths that workflow references, checks
every listed path exists in `scripts/`, and checks every "Checkout agent-workflow
scripts" step is followed by the preflight.

## Goals / non-goals

- Goal: skew that would end in exit 127 instead ends in a named, actionable error.
- Goal: zero behaviour change for a consumer whose halves agree.
- Non-goal: changing the `pipeline-ref` default or auto-resolving it.
- Non-goal: detecting *semantic* skew (script present, but contract changed).
- Anti-goal: a warning that fires on every healthy `@v2` + default-`main` run.

## Approaches considered

| Approach | Verdict |
|---|---|
| Default `pipeline-ref` to the caller's pinned ref (via `github.job_workflow_sha`) | Rejected here. Changes behaviour for every consumer that omits the input — a public-interface change (one-way door) — and `job_workflow_sha`'s reliability in called workflows is unverified. Left as a follow-up for a human decision. |
| Warn on ref mismatch | Rejected: needs the same unverified context field, and would fire on healthy runs. |
| Preflight in a script from `.claude-pipeline/` | Rejected: the skewed ref supplies the script. |
| **Workflow-side preflight + tombstones** | Chosen: additive, no interface change, covers both populations. |
| Move `v1` forward | Rejected: `v1` is frozen by design (`check-major-drift.sh` header). |

## Scope

`agent-implement.yml` and `agent-review.yml` — the `ai-implement` path where the
failure was observed. `chain-dispatch.yml`, `issue-intake.yml`,
`backlog-milestone.yml`, `pipeline-health.yml` and `game-release.yml` share the
pattern and are a follow-up.

## Left to the builder

Exact annotation wording (must name: the `pipeline-ref` value, the missing
paths, and "pass `pipeline-ref` matching your `uses:` ref").
