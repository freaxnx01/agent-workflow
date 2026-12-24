# An unattended enrich and dispatch lane for Azure DevOps — design

- **Issue:** #991
- **Date:** 2026-12-22
- **Status:** approved. The owner decided B1 (the credential) on 2026-12-22:
  option A, an identity of its own. #991 delivers this spec and its plan only; it
  is never dispatched itself. The work runs under follow-up issues.

## Why

On an Azure DevOps consumer the `ai-implement` pipeline exists, but a person has
to run `/enrich` on each work item and then tag it. GitHub consumers get both
unattended. The goal is the same flow for tagged work items in one area path,
ending where the ADO pipeline already ends: a draft PR that a human reviews and
merges.

## What exists today

| Fact | Where | What it means here |
|---|---|---|
| Tagging a work item `ai-implement` starts the pipeline through a service hook | `docs/AZDO-PIPELINE-SETUP.md` §8 | Dispatch is a tag write |
| The run starts with a guard: tagger and all later editors must be allowlisted; the guard then removes the tag | `scripts/azdo-tag-guard.sh` | Queueing the pipeline without the tag does nothing; after dispatch the item no longer looks dispatched |
| `/enrich --headless` is GitHub-only | `commands/enrich.md`, "Headless mode" | It has to be ported first |
| `/enrich` pushes the spec and plan | `commands/enrich.md` Step 5 | Conflicts with "the lane never pushes" |
| A Markdown work item carries the plan inline | ADR-025 | The way out of that conflict |
| `bridge dispatch` skips every repo that is not on GitHub; its ADO client returns no issues | bridge `cmd/bridge/dispatch.go`, `internal/dispatch/tick.go`, `internal/forge/ado.go` | The bridge half is new work in that repo |

## Goals

- A tagged, trusted work item is enriched and dispatched with nobody present.
- The lane can write work items and read code. It cannot push, merge, or change
  settings, and Azure DevOps enforces that, not a prompt.
- One place holds caps, budget and time windows.

## Non-goals

- Auto-merge on Azure DevOps, or any change to the pipeline or its tag guard.
- Enriching HTML-format items unattended.
- Boards on Azure DevOps with code on GitHub (excluded by ADR-012).

## Question 1: where the lane lives

**Decision: mirror the GitHub `enrich=` split (#737).** `scripts/autopilot.sh`
enriches. `bridge dispatch` decides what to dispatch and when. The dispatch
write itself is a small script here, `scripts/azdo-dispatch.sh`, which bridge
calls and an operator can run by hand.

| Approach | For | Against |
|---|---|---|
| **A. Split, with the write in a script here (chosen)** | Caps, budget and windows stay in bridge. The revision vetting stays in one implementation, `azdo.sh` | Needs a follow-up in bridge before dispatch is unattended |
| B. All in `autopilot.sh` | No bridge change | Duplicates bridge's caps, budget and windows in bash, and two dispatchers cannot share a global cap |
| C. All in bridge | One component | Rewrites the vetting in Go, a second copy of a security gate |

This repo's part is useful alone: until bridge calls the script, items are
enriched unattended and dispatched with one command.

## Question 2: how a work item is selected

One config line per repository in `autopilot.conf`:

```ini
azdo=https://dev.azure.com/work-org/work-project/_git/work-uploader
azdo_trusted=person@example.com
azdo_trusted=lane@example.com
```

The value is the clone URL, with spaces percent-encoded, because
`resolve_azdo_context` already parses that form. File order, `max_per_run`, the
run lock and the kill switch are shared with the GitHub repos.

An item is a candidate when all of these hold:

- its area path is `<project>\<repo>` or below, the scope ADR-012 set;
- its state category is open;
- it has the tag `needs-enrichment`;
- it has none of `parked`, `roadmap`, `needs-human`, `enrichment-ongoing`,
  `ai-enriched`, `ai-implement`;
- its description is non-empty and in Markdown format;
- it passes the trust check below.

**Order.** Earliest iteration finish date first, undated iterations and the root
iteration last, lowest id first within a group. This matches the GitHub lane's
milestone order.

**Opt-in.** Nothing applies `needs-enrichment` on this forge automatically
(ADR-017). A trusted person tags the item, which is what puts it in the lane.

### Tag lifecycle

```text
needs-enrichment --/enrich--> (removed) --driver--> ai-enriched
ai-enriched --azdo-dispatch.sh, one write--> ai-implement --tag guard--> (removed), run starts
any step that needs a person --> needs-human
```

`ai-enriched` is new and means "ready, not dispatched yet". Dispatch replaces it
with `ai-implement` in a single write, so an item can be dispatched only once
even though the guard later removes `ai-implement`. A failed run is handled by
the pipeline's own retry and cap; a person re-tags to run it again. An item
enriched by hand has no `ai-enriched` tag and is never dispatched unattended.

### Trust check

The guard vets the tagger and later editors only. Once the lane's identity is on
that allowlist, tagging an item would vouch for text a stranger wrote. So the
lane vets first, with the same rule and the same helpers:

1. **Before enriching:** whoever added `needs-enrichment`, and every later
   editor or commenter, must be in `azdo_trusted`. The tagger vouches for what
   was there before, as with `ai-implement` today.
2. **After enriching:** the same check again, covering edits made during the
   session. The `ai-enriched` write is conditional on the revision checked.
3. **At dispatch:** the same check anchored on `ai-enriched`, again with a
   conditional write.

An untrusted item is skipped and logged, never written to. Every `azdo_trusted`
identity must also be on the pipeline's `TAGGER_ALLOWLIST`, or the guard refuses
the run.

## The push conflict

The issue forbids pushing; `/enrich` normally commits a spec and a plan. In
headless mode on Azure DevOps it does neither. It writes both files in the
managed clone as working files and puts the full text of **both** into the
Markdown description: `## Implementation Plan`, then `## Spec`. The next sync
cleans the clone. `implement-azdo.sh` already sizes a run from an inlined plan.

HTML-format items hold pointers to committed files (ADR-017), so they cannot
work without a push. The lane skips them and logs the reason; a person can
enrich them interactively.

## Question 3: the credential (B1, decided)

**Decision (owner, 2026-12-22): option A.** The lane gets a dedicated identity
with a token scoped to *Work Items (Read & write)* and *Code (Read)*, and that
identity is added to `TAGGER_ALLOWLIST`. B and C are rejected.

| Option | Can write | Assessment |
|---|---|---|
| **A. Own identity, narrow token (chosen)** | Work items, limited to the area node by permission | Scopes *Work Items (Read & write)* and *Code (Read)*. No branch or pipeline permission. Visible as itself in history. May cost a licence |
| B. Narrow token of an existing person | Work items in every project that person can edit | No new account. The lane's edits look like the person's, so the trust check cannot tell them apart |
| C. The existing org-wide token | Everything | Not acceptable: it can push, merge and change settings, and the enrich session can read it |

*Build (Read & execute)* is not needed, because the tag starts the run. That is
narrower than the issue allows.

An org admin has to create the identity. That blocks **activation**, not the
code: no `azdo=` line goes into a real config until the identity exists, is
listed as `azdo_trusted` and is on the pipeline's `TAGGER_ALLOWLIST`.

**Tag definitions.** Since #991 was first specified, a tag write that hits a
missing definition creates it through the Projects and Tagging APIs and retries
once (`_azdo_retry_after_tag_heal` in `scripts/lib/azdo.sh`). It is not verified
that option A's scopes cover those APIs. So the lane does not depend on it: an
operator runs `scripts/ensure-azdo-tags.sh` once with their own credential, and
that script also defines `needs-enrichment`, `needs-human` and `ai-enriched`. If
the lane's token cannot heal, the write fails and nothing is applied.

The driver reads the token from `AZDO_LANE_PAT` in the host's
`autopilot.env` (mode `0600`) and refuses to start without it. It never falls
back to another token. An ADO session gets no `GH_TOKEN`, and a GitHub session
gets no `AZDO_LANE_PAT`.

**Residual risk.** The nested session needs the token to write the item, so a
prompt injection in trusted text could use it. Its reach is what the scopes
allow: work-item edits and code reads. That is why C was rejected.

## Question 4: caps

- **Enrich:** `max_per_run` and `enrich_timeout`, shared with the GitHub repos.
- **Dispatch:** bridge's existing `per_repo`, `global_open_prs`, nightly and
  budget limits. ADO PRs share `global_open_prs`, because that cap stands for
  one person's review capacity.

A PR counts when it is `active` (drafts included, since every agent PR is one),
was created by the project's build service, and links a work item through the
link API. `azdo_active_pr_work_items` does not filter by creator, so bridge
needs its own read.

A run opens its PR only at the end. Bridge therefore also counts an item it
dispatched as in flight until a PR links it, or until 240 minutes have passed,
the documented job limit.

## Failure handling

| Case | Result |
|---|---|
| ⛔ item, one-way door, `[low]` without `accept_low=`, `size:l` | `/enrich` sets `needs-human` and releases the lock in one write |
| Session crashes, times out, or ends without enriching | Driver sets `needs-human` and releases the lock |
| Session ends without enriching and the lock is still set | Logged only: it may be another session's lock |
| Usage or spend limit | Run stops; nothing is escalated |
| Host cannot run the enrich command (exit 126 or 127, #825) | Run stops; nothing is escalated |
| Item edited while being judged | Re-read and judge again, three times at most, then leave it |
| Any tag or revision read fails | Nothing is written to that item |

## Follow-up in freaxnx01/bridge

Filed there as its own issue. Not planned here.

- The ADO client lists work items, iterations and active PRs.
- `fetchRepoInputs` and `CollectCandidates` admit ADO repos that are configured
  for it. The candidate signal is `ai-enriched`; the active milestone is the
  iteration with the earliest finish date.
- Dispatch runs `scripts/azdo-dispatch.sh` and books the run only on exit 0.
- Caps count as in Question 4.

## Testing

Layer 1 with the `az` and `curl` mocks covers every branch above. Three things
need a sandbox run before any real project is listed: the path format that
`az boards iteration project list` returns, that a push with the lane's token is
refused, and that every read and write the lane makes works with option A's
scopes.
