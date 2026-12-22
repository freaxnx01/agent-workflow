# Record that the agent bundle is collected into the driver's checkout — design (#630)

## Problem

The #591 spec (`docs/superpowers/specs/2026-11-16-azdo-agent-user-boundary-design.md`)
says the driver verifies the agent's returned bundle in a **fresh clone of its
own**, and judges and publishes from that clone. It says this in three places:

- step 4 "Collect" (line 123);
- step 5 "Judge and publish" (line 133);
- the success-criteria bullet (line 196).

The implementation (#626) does neither in a fresh clone. Both happen in the
driver's own checkout, which is the pipeline's checkout of the consumer repo:

- `boundary_collect` (`scripts/lib/agent-boundary.sh:183-212`) verifies the
  bundle there. It force-fetches the bundle into `refs/awf/collected`, with
  `core.hooksPath=/dev/null` and `core.fsmonitor=false` on every call through
  `bgit` (`agent-boundary.sh:59-61`).
- `implement-azdo.sh` `collect_agent_commits` (`scripts/implement-azdo.sh:490-512`)
  runs `git checkout -B <branch> refs/awf/collected`.
- `azdo-self-fix.sh` `collect_fix` (`scripts/azdo-self-fix.sh:130-135`)
  fast-forwards the PR branch to `refs/awf/collected`.

ADR-024 point 3 (`docs/DECISIONS.md:2304-2310`) already describes the shipped
behaviour: "verified in the driver's checkout — which the agent cannot write".
Nothing records that this differs from the spec, or why. The #626 reviewer found
no exploit.

## Decision

Record the deviation and its rationale. Keep the code as it is. The issue's own
direction is "recording it is probably enough".

1. **ADR-024 gets an `**Amendment (2026-12-19, #630).**` paragraph** in
   `docs/DECISIONS.md`, placed after its `**Source:**` line. This is the
   convention ADR-017 uses (`docs/DECISIONS.md:1693`, `:1705`). The amendment
   states:
   - **What the spec said:** a fresh clone for collect, judge and publish.
   - **What the code does:** the driver's own checkout, for both entry points
     (`implement-azdo.sh` and `azdo-self-fix.sh`).
   - **Why that is safe.** The fresh clone existed to keep agent-controlled
     config and hooks away from the git calls that read the bundle, and neither
     can reach this checkout:
     - The checkout is owned by `azp`.
     - `awf-agent` cannot write it.
     - A bundle carries commits only.
     - What git runs is decided by the checkout's own `.git/config` and
       `.git/hooks`.

     The `bgit` flags are a second layer, not the reason. The later
     `git checkout -B` in `implement-azdo.sh:507` runs without them, and that
     is safe for the same reason.
   - **That the checkout is vetted before any agent starts:**
     `checkout_has_credentials`, `implement-azdo.sh:193`.
   - **That no attempt inherits the previous one's commits.** The fetch is
     forced, and `reset_workspace` deletes `refs/awf/collected` and the agent's
     branch (`implement-azdo.sh:785-797`).
   - **Rejected: a fresh clone.** A network clone needs a credential, which
     means a second authenticated path. A local clone of this same checkout
     adds a copy but no boundary.
2. **The #591 spec gets a one-line note under step 4** that points at the
   amendment. A reader who opens the spec then learns that the fresh clone was
   not built.
3. **A Layer-1 doc test** (`tests/run-azdo-collect-checkout-doc-tests.sh`,
   found by `tests/run-all.sh`) pins both: the amendment names #630, the fresh
   clone, the driver's checkout and both entry points, and the spec note
   points at the amendment. It follows the repo's existing ADR doc tests
   (`tests/run-azdo-validation-pool-tests.sh`).

## Out of scope

- Changing `implement-azdo.sh:507` to use `bgit`. It is not needed for safety,
  as the amendment explains, and it is a code change.
- `docs/generated/software-factory-knowledge.md`, which
  `knowledge-bundle.yml` regenerates.
- `CHANGELOG.md`, which git-cliff generates.

## Acceptance criteria

- ADR-024 in `docs/DECISIONS.md` has an `**Amendment (2026-12-19, #630).**`
  paragraph. It records the spec's fresh clone, the driver's-checkout behaviour
  of both entry points, the rationale and the rejected alternative.
- ADR-024's existing points 1–6 and its Consequences are unchanged.
- The #591 spec has a note at its step 4 that points to the ADR-024 amendment.
- `tests/run-azdo-collect-checkout-doc-tests.sh` exists. It fails without the
  two doc edits, passes with them, and `bash tests/run-all.sh` is green.
- `pre-commit run --all-files` passes, which covers markdownlint, typos and
  shellcheck.
