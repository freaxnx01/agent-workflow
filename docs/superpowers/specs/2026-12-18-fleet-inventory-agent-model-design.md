# Fleet inventory: agent and model per repo (#445) — design

## Intent

The operator wants to answer **"which repos run which agent and which LLM?"**
without reading ~75 consumer stubs by hand. `scripts/migrate-consumers.sh`
inventory mode already lists every consumer's pin and `perms:` verdict (#434).
This adds the agent and model columns to that inventory, plus a grouped summary
and JSON output.

A stub's text and the agent a run actually uses can differ (see the issue).
The design therefore reports the **configured** values, the **effective**
values, and a flag where they differ.

## Goals

- Each inventory line gains these columns, in order, after `perms:`:
  `agent:`, `model:`, `review:`, `key:`, `retry:`, `effective:`.
  `last-run:` is added only with `--last-run`.
- `(implicit)` is appended to `effective:` when the effective agent differs from
  the configured one. A configured value of `-` resolves to the reusable
  workflow's default.
- `--summary` groups the fleet by effective agent/model, with counts and the
  number of implicit repos.
- `--format json` produces machine-readable output for the bridge WebUI.
- `--expect-agent <agent>` fails (exit 1) when any listed repo does not
  **configure** that agent explicitly. This is the hook for FACTORY-MAP's
  "factory repos run `agent: claude`" rule.
- Inventory discovery with `--owner` also finds `claude.yml` (v1) stubs.

## Non-goals

- No writes to consumers. Everything here is read-only.
- No observed per-run history. `/ai-stats --all` covers that, and the docs link
  to it.
- The non-inventory modes keep their current discovery: `--to`, `--fix-perms`,
  `--add-milestone-guard`.
- No stub/workflow drift gate (#433), no `actions: write` rollout (#441), no
  dispatch-trigger rollout (#351), no timeout default change (#311).

## Anti-goals

- **The 24 implicit-Claude repos must not read as explicit Claude.** That would
  hide condition 1 of the issue, which is the whole point.
- The `effective:` resolution must not drift from the pipeline's real
  decision logic.
- Existing inventory and migrate output lines must not change. Their substrings
  are asserted in `tests/run-script-tests.sh:2792-2807`, and the code calls the
  report format an interface (`migrate-consumers.sh:649-650`).

## Approaches considered

1. **Extend `migrate-consumers.sh` inventory, with the parsing and resolution
   in a new `scripts/lib/stub-routing.sh` (chosen).** The issue asks for exactly
   this ("add to each inventory line"). A lib keeps the 685-line script from
   growing much and makes the parsing testable without gh.
2. **New standalone `scripts/fleet-inventory.sh`.** Rejected. It would duplicate
   discovery, stub fetching and the `perms:` verdict, and the operator would
   have two inventories to reconcile.
3. **Reimplement the default-path resolution inline.** Rejected. It is simpler,
   but it drifts from `classify-agent.sh`/`classify-task.sh`, and those scripts
   already have seams that make them callable without an issue.

## Design

### Stub parsing (`scripts/lib/stub-routing.sh`, pure functions on stdin)

- **`stub_with_value <key>`** prints the value of `<key>:` inside the calling
  job's `with:` block, or nothing if absent.
  - Keys match only at line start after indentation.
  - Comment lines and trailing `# …` are ignored. Stubs explain these keys in
    prose comments (`migrate-consumers.sh:180-183`).
  - Surrounding quotes are stripped.
- **`stub_key_forwarding`** prints `yes`, `no` or `inherit`:
  - `yes`: an `OPENROUTER_API_KEY:` key appears under `secrets:`.
  - `inherit`: the stub says `secrets: inherit`.
  - `no`: otherwise.
- **`stub_retry_trigger`** prints `ok` when the stub's `on:` has a
  `workflow_dispatch:` trigger, else `missing` (#351).
- **`stub_ref`** prints the ref after `agent-implement.yml@` or
  `claude-implement.yml@` (the v1 name, e.g. `quotes`), else `-`.
  - Used by inventory only.
  - The migrate modes keep `current_ref`, so their behaviour is unchanged.
- **`reusable_input_default <input> <reusable-file>`** prints the `default:`
  of a `workflow_call` input from a reusable workflow file. It prints nothing
  when the input does not exist.
  - The values are read rather than hardcoded.
  - **Trap:** the classifier scripts' own defaults are `claude` and
    `claude-sonnet-5`. Leaning on them would make every implicit repo read as
    explicit Claude.
- **The defaults come from the reusable workflow the stub actually calls, at
  the ref it pins**, not from this checkout's HEAD. The defaults moved between
  major lines:
  - HEAD `agent-implement.yml` defaults `agent` → `opencode` (`:78`) and
    `default-model` → `z-ai/glm-5.2` (`:52`).
  - v1 `claude-implement.yml` at `38875ee…` (the `quotes` pin) defaults
    `agent` → `claude` and `default-model` → `claude-sonnet-5`. It has no
    `review-model` or `escalate-model` input.
  - Reading HEAD's defaults for a v1 stub would report `quotes`
    (`default-model: claude-opus-4-7`, key forwarded) as `opencode/z-ai/glm-5.2`.
    It actually runs `claude/claude-opus-4-7`, the issue's own example row.
- `stub_pipeline_target` prints `<owner/repo>\t<file>` from the stub's `uses:`
  line.
- The inventory fetches that file at the pinned ref:
  - One `gh api repos/<owner/repo>/contents/.github/workflows/<file>?ref=<ref>`
    call per distinct (repo, file, ref), cached in a temp dir for the run.
  - Most of the fleet pins `v2`, so a full sweep costs a handful of calls.
  - **When that fetch fails, the columns that depend on defaults read `?`**,
    e.g. `effective:?`. They never silently fall back to HEAD.
- An input the pinned reusable lacks prints `-`, e.g. `review:-` on v1.
  An absent `escalate-model` is left to `classify-task.sh`'s own default.

### Effective resolution (`resolve_effective`)

`classify-agent.sh` runs first, then `classify-task.sh`, through their existing
test seams. The pipeline never calls them this way, so neither reaches gh. The
inputs:

- `ISSUE_NUMBER=0` and `REPO=<repo>`.
- `ISSUE_LABELS=` and `ISSUE_BODY=`, empty but set. The `+x` checks skip gh
  (`classify-agent.sh:72-74`).
- `ATTEMPT=1`, and `GITHUB_OUTPUT` unset.
- `DEFAULT_AGENT` = the stub's `agent`, or the pinned reusable's default.
- `HAS_OPENROUTER_KEY=true` for `key:yes` and `key:inherit`, `false` for
  `key:no`.
- classify-task gets `AGENT` = the agent chosen above.
- classify-task gets `DEFAULT_MODEL` and `ESCALATE_MODEL` from the stub, or from
  the pinned reusable's defaults.
- The classifiers themselves are this checkout's. For an old pin, the agent and
  model *defaults* are exact, but the decision logic is current logic. Where an
  old line's classifier differed, `effective:` shows what current logic makes of
  the pinned defaults. The `ref` column shows how old the pin is.
- Each script's `chosen: <x> (…)` stdout line is parsed. stderr notes are
  discarded.

`effective:<agent>/<model>` gets ` (implicit)` appended when the effective agent
differs from the configured agent, with configured `-` resolving to the reusable
default. Two examples:

- `-` + `key:no` → `opencode` configured, `claude` effective → implicit.
- `agent: opencode` + `key:no` → implicit as well.

### Inventory line

The existing prefix stays byte-identical. New columns are appended after it:

```text
o/repo  v2  inventory  perms:ok  agent:-  model:claude-sonnet-5  review:claude-opus-5  key:no  retry:ok  effective:claude/claude-sonnet-5 (implicit)
```

Column rules:

- `agent:` prints `-` when the stub omits it, as the issue's table says.
- `model:` prints the stub's value, or the pinned reusable's default when absent.
- `review:` prints the stub's `review-model`, or the pinned reusable's default.
  It prints `-` when that reusable has no such input.
- Item 3 of the issue: review is a separate column.
- The columns are added to inventory lines only. `would migrate`,
  `already on target` and the other mode lines are untouched.

### `--last-run` (opt-in, one API call per repo)

`last-run:` is read from the newest issue comment that starts with
`## ai-implement run` (`post-run-report.sh:455`). It parses the
`**Model:** <m> · **Agent:** <a>` line (`:410`) and the comment date. The output
looks like `last-run:<model>/<agent> <YYYY-MM-DD>`.

- No such comment gives `last-run:-`.
- A failed lookup gives `last-run:ERROR`, never `-`.

The issue's own wording marks the column as optional and costly. It therefore
sits behind a flag.

### `--summary`

After the per-repo pass, print one row per effective `agent / model`, sorted by
count (descending):

```text
claude   / claude-sonnet-5   30  (24 implicit)
opencode / z-ai/glm-5.2      38
```

- `--summary` replaces the per-repo lines.
- `UNREADABLE` repos are counted on a final `unreadable  N` row.

### `--format json`

Prints one JSON array instead of text. Each object holds:

- `repo`, `ref`, `perms`, `agent`, `model`, `review_model`, `key`, `retry`
- `effective_agent`, `effective_model`, `implicit` (bool)
- `last_run` (object or null)

With `--summary`, it prints an array of `{agent, model, count, implicit}` instead.

- The JSON is built with `jq -n`, never by string concatenation.
- The `N changed, …` footer is suppressed in JSON mode.

### `--expect-agent <agent>`

After the pass, exit 1 if any readable repo's **configured** agent is not
`<agent>`, listing the offenders on stderr. Implicit claude does not satisfy
`--expect-agent claude`. That matches FACTORY-MAP's "declare `agent: claude`
explicitly" (`docs/FACTORY-MAP.md:147-163`).

- The operator passes the factory repos with `--repo`. The script contains no
  repo list, because the stack rules forbid hardcoded repo names.
- The new flags (`--summary`, `--format`, `--last-run`, `--expect-agent`) are
  inventory-only. Combining any of them with `--to`, `--rename-flow`,
  `--fix-perms` or `--add-milestone-guard` exits 2.

### Inventory discovery (`--owner`, inventory mode only)

1. Enumerate `gh repo list <owner> --no-archived --limit 1000 --json nameWithOwner`.
2. Per repo, read `.github/workflows/agent.yml`. On a 404, read
   `.github/workflows/claude.yml`.
3. Handle the result:
   - A 404 on both: the repo is not a consumer, skip it silently.
   - Any other failure: `UNREADABLE`, as today.

This fixes both the code search's 100-result cap and its truncation, and finds
the v1 `claude.yml` stubs (`quotes`, `quicktask-vikunja`). `--repo` and
`CONSUMERS` keep precedence.

### Docs

- `docs/CONSUMER-SETUP.md` (fleet section, ~line 947): document the new columns
  and flags, and the `--expect-agent claude` factory check.
- Link `/ai-stats --all` for observed history.
- Update the header comment of `migrate-consumers.sh`.

### Tests

The tests are Layer 1, with no network:

- New `tests/run-stub-routing-tests.sh`, auto-discovered by `run-all.sh:49`.
  - Parser functions against fixture stubs: agent present/absent; model
    present/absent; key forwarded/absent/inherit; `workflow_dispatch`
    present/absent; keys only mentioned in comments; v1 `claude-implement.yml`
    ref.
  - `resolve_effective` for the implicit-Claude case, the explicit-opencode case
    with a key, and explicit claude.
  - A v1 `claude.yml` stub resolves against a mocked v1 `claude-implement.yml`
    to `claude/claude-opus-4-7`, not implicit. A failed reusable fetch reads
    `effective:?`.
- Inventory, summary, JSON and `--expect-agent` through the gh mock
  (`tests/mocks/gh`, `GH_MOCK_STDOUT_MAP`), extending the pattern at
  `run-script-tests.sh:2777`.
- The existing inventory assertions must keep passing unchanged.

## Left to the builder

- The exact awk used for the block-scoped `with:`/`secrets:` parsing.
- Column padding in `--summary`.
- The order of keys inside JSON objects.
