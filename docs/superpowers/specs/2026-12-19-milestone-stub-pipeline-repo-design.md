# The issue-milestone stub passes `pipeline-repo` (#672)

Small change. Headless `/enrich --quick` run — no human approval gate; the
decisions below are recorded as assumptions in the issue body.

## Intent

`build_milestone_yml <pipeline-repo> <ref>` (`scripts/lib/milestone-stub.sh:22-42`)
writes the consumer's `.github/workflows/issue-milestone.yml`. It puts
`<pipeline-repo>` into the `uses:` line but passes only `issue-number` and
`pipeline-ref` in `with:`. `backlog-milestone.yml:25-28` defaults
`pipeline-repo` to `freaxnx01/agent-workflow` and checks out its scripts from
that repo (`backlog-milestone.yml:86-88`). So a consumer of a fork calls the
fork's workflow but runs upstream's `scripts/` at the fork's ref — a ref that
may not exist upstream, or that means different code there. `onboard-consumer.sh`
(`:574`, `:593`) and `migrate-consumers.sh --add-milestone-guard` (`:518`, fed by
`pipeline_repo_from_stub`) already hand the right repo to the function; it just
drops it from `with:`.

## Goals

- The generated stub's `with:` block carries `pipeline-repo: <pipeline-repo>`,
  the same value as the repo in its `uses:` line.
- Both stub test suites assert it, including for a non-default repo.
- The copy-paste stub in `docs/CONSUMER-SETUP.md` matches what the function
  generates.

## Non-goals

- Rewriting stubs already merged in consumer repos. The rollout's
  `put_new_file` only creates the file; upstream consumers are unaffected
  anyway, because the input's default already equals the `uses:` repo.
- Any change to `backlog-milestone.yml` or to this repo's own dogfooding
  `issue-milestone.yml` (it uses `local-scripts`, not the generated stub).
- A `CHANGELOG.md` entry — release commits generate it (`chore(release)` via git-cliff).

## Approaches

1. **Pass `pipeline-repo` explicitly in the stub (chosen).** One line in the
   heredoc; the function already has the value, and `backlog-milestone.yml`
   already exposes the input for exactly this. (Whether the other generated
   stubs — e.g. the intake stub — have the same gap is a separate question,
   not checked or changed here.)
2. Derive the scripts repo inside `backlog-milestone.yml` from
   `github.workflow_ref` / `job_workflow_sha`. Rejected: changes a reusable
   workflow's behaviour for every caller and fights the existing explicit-input
   convention.
3. Drop the default from the input so it is required. Rejected: breaks every
   consumer stub already merged without the input — a public-interface change.

## Design

In `build_milestone_yml`, add `      pipeline-repo: $pipeline_repo` to `with:`,
between `issue-number` and `pipeline-ref`. Tests:

- `tests/run-migrate-guard-tests.sh` — assert `      pipeline-repo: freaxnx01/agent-workflow`
  on the default stub and `      pipeline-repo: o/p` on the `o/p` stub, and drop
  "only" from the "passes only the issue number, unexpanded" message; the existing
  actionlint/yamllint checks keep covering validity. The apply-path test at
  `:393` compares against the function's own output, so it follows automatically.
- `tests/run-onboard-stub-tests.sh` — assert `pipeline-repo: freaxnx01/agent-workflow`
  in the milestone-stub section. Rename the "passes only the issue number"
  message, which is no longer literally true, to "passes the issue number".
- `docs/CONSUMER-SETUP.md` — add the line to the stub snippet.

Left to the builder: exact assertion messages.
