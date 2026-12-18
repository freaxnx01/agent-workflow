# Infer automated tests from "what to manually test" — design (#196)

Status: **draft, waiting on a human decision** (headless `/enrich`, 2026-12-18).
No implementation plan yet. The plan depends on decisions D1 and D2 below.

Issue: [freaxnx01/agent-workflow#196](https://github.com/freaxnx01/agent-workflow/issues/196)

## Intent

Add a user-level slash command. It reads the "what to manually test" notes and
proposes automated tests that would cover the same behaviour:

- **Unit / component tests** (xUnit, bUnit for Blazor, or the stack's equivalent)
- **E2E tests** (Playwright or the stack's equivalent)

The issue says it depends on #158 (`/manual-test`). That command produces the
notes this one consumes.

## What exists today

- **#158 is enriched, not implemented.** Its spec and plan are on `main`
  (`docs/superpowers/specs/2026-07-29-manual-test-checklist-design.md`), but
  there is no `commands/manual-test.md` yet.
- **The #158 checklist is thin input.** Each line is only
  `- [ ] <summary> (<type>, <short-hash>)`, grouped by scope
  (`docs/superpowers/specs/2026-07-29-manual-test-checklist-design.md:103-119`).
  It deliberately has no issue/PR enrichment and no diff analysis (`:137-143`).
  A commit subject alone is not enough to write a test from. This command
  would have to read each commit's diff (and probably its linked issue's
  acceptance criteria) to infer anything useful.
- **bUnit is a consumer-repo concern.** This repo's product is `.md` command
  files with no test harness that can cover them
  (`commands/gh/implementation-contract.md:52-55`). bUnit appears only in
  consumer contexts such as `work-uploader#308`
  (`commands/gh/implementation-contract.md:58-63`) and in `/ui:build`'s
  per-stack reminder (`commands/ui/build.md:64`). So the command runs in a
  consumer repo and must pick test kinds per stack.
- **Neighbouring command.** `/processing-test-feedback` triages tester notes
  into issues / `TODO.md` / implement-now (`commands/README.md:78-81`). It
  handles *defects found*. This command handles *coverage missing*.

## Proposed shape (recommended defaults)

- **Name:** `/infer-tests`, at `commands/infer-tests.md`, forge-agnostic and
  local, listed next to `/manual-test` in `commands/README.md`.
- **Input:** either the `/manual-test` checklist from the current session, or
  notes pasted as the argument. This means the command does not hard-block on
  #158 being implemented.
- **Per item:** read the commit diff (`git show <hash>`), find the touched
  source files and any existing tests next to them, then classify the
  behaviour:
  - pure logic → unit test
  - component rendering / interaction → component test (bUnit for Blazor)
  - cross-page or browser-only behaviour → E2E test
  - not automatable (visual judgement, hardware, third-party UI) → stays manual,
    with a one-line reason
- **Stack detection:** read `.ai/stacks/*.md` or the existing test projects to
  choose frameworks. Never add a test framework the repo does not already
  have. That would violate the "do not install packages" guardrail.
- **Output:** see D1.

## Open decisions

- ⛔ **D1 — What does the command produce?**
  - **A (recommended):** a proposal only. A table per item: behaviour → test
    level → target test file → test name (`Method_State_Expected`) → one-line
    assertion. No files are written. The user turns rows into work with
    `/new` or `/capture-todo`.
  - **B:** A, then on confirmation write the failing test files (TDD red step)
    into the consumer repo.
  - **C:** create one GitHub issue per uncovered behaviour, labelled
    `needs-enrichment`.

  B writes code into consumer repos from inferred intent. C creates issues on
  a forge in bulk. Both change what the command is for, so a human chooses.

- ⛔ **D2 — Wait for #158, or build standalone now?** The recommended default
  accepts pasted notes, so it works without #158. The alternative is to block
  #196 until `/manual-test` ships and consume only its output format.

## Testing

Markdown command file, no runtime code. Verification is a manual run in a
consumer repo with at least one Blazor component change and one E2E-only
change, plus a non-automatable item. Plus `markdownlint-cli2` on the new file.
