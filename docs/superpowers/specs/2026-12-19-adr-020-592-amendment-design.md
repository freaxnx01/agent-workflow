# ADR-020: record the #592 gate-isolation changes — design

**Issue:** #637 · **Related:** #535, #571, #592 (merged as #640, `58f7503`), #763 (`13073de`), #626

## Why

Issue #637 was filed on 2026-11-18 because ADR-020 ("Agents produce evidence; a fresh
gate job decides") was cited all over the code but missing from `docs/DECISIONS.md`.
The ADR has since landed: #763 (`13073de`, 2026-12-07) added it at
`docs/DECISIONS.md:1806`, between ADR-019 (`:1758`) and ADR-021 (`:1845`), and #626
(ADR-024, `:2261`) is merged. So the **insertion** half of the issue is done.

The other half is still open: "bring it up to date with #571 and #592". #571 is the
`implement_gate` the ADR body already describes. #592 (merged 2026-11-19 as #640) is
**not** reflected, and the ADR's Residual-risk paragraph now reads stale:

- "`gate-runner-labels` moves the gates elsewhere" reads as optional. Since #592 F7 a
  `runner-labels` that is not a GitHub-hosted image, with empty `gate-runner-labels`,
  is **refused before the agent starts** (`scripts/check-gate-runner-isolation.sh`,
  wired at `.github/workflows/agent-implement.yml:668`), unless
  `allow-shared-gate-runner: true` (`agent-implement.yml:25-34`).
- Nothing says the App tokens are scoped. Since #592 F8 the implement job's token
  holds only `contents`/`pull-requests`/`issues: write` (+ opt-in `workflows`), never
  `actions`, so the agent cannot `gh run cancel` its own run to skip the gate
  (`agent-implement.yml:530-538`); the gate's token is read-only except
  `issues: write` (`agent-implement.yml:1397-1407`).

`grep` over `docs/DECISIONS.md:1806-1843` finds none of `allow-shared-gate-runner`,
`check-gate-runner-isolation`, `permission-`.

## Goal

ADR-020 states the decision as it stands after #592, without rewriting history.

## Non-goals

- Adding a second `## ADR-020` block. The original issue text says "add it"; that is
  done. There must be exactly one ADR-020.
- #592 F6 (secret masking named in a warning) and F9 (act scenarios): operational and
  test details, not decision content.
- Touching `RUNNER-REQUIREMENTS.md` / `CONSUMER-SETUP.md`: both already document F7
  (`docs/RUNNER-REQUIREMENTS.md:58-62`, `docs/CONSUMER-SETUP.md:255-269`).
- Any code, workflow or test change.

## Approaches

1. **Dated amendment paragraph appended to ADR-020 (chosen).** `**Amendment
   (2026-11-19, #592).** …` after the Residual-risk paragraph. Matches how the repo
   updates accepted ADRs: `docs/DECISIONS.md:1693`, `:1705` (ADR-017), `:1103-1115`
   (ADR-010). Keeps the 2026-10-19 decision readable as decided.
2. **Rewrite the Residual-risk paragraph in place.** Shorter, but loses what the
   decision was at the time and breaks the repo's amend-don't-rewrite convention.
3. **Close #637 as done.** Leaves the stale "moves the gates elsewhere" sentence,
   which contradicts the refusal the pipeline now enforces.

## Design

One paragraph, appended directly after ADR-020's Residual-risk paragraph (before
`## ADR-021`), dated with #592's merge date. It says:

- Self-hosted isolation is no longer opt-in: a run whose `runner-labels` is not a
  GitHub-hosted image and whose `gate-runner-labels` is empty is refused before the
  agent starts; `allow-shared-gate-runner: true` is the explicit opt-out for
  ephemeral pools. The check tests for hosted images, not the `self-hosted` label.
- Both App tokens are minted with explicit `permission-*` scopes. The implement
  token holds no `actions`, closing the "cancel own run to dodge the gate" path
  (the gate ignores cancelled runs). The gate token is read-only except
  `issues: write`.
- What it does not change: the agents' write tokens can still push and enable
  auto-merge, bounded by branch protection — that residual stands.

Left to the builder: exact wording, within the repo's ADR prose style.
