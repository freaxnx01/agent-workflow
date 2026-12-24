# Azure DevOps unattended lane Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Enrich tagged Azure DevOps work items unattended, and give bridge and
operators one vetted command that dispatches them.

**Architecture:** `scripts/autopilot.sh` gains an `azdo=` repo kind, handled by a
sourced library. `/enrich --headless` gains an Azure DevOps path that never
pushes. `scripts/azdo-dispatch.sh` swaps `ai-enriched` for `ai-implement` after
a trust check.

**Tech Stack:** Bash 5, python3 (stdlib), `az` with the azure-devops extension,
curl, git, Layer-1 tests with `tests/mocks/az` and `tests/mocks/curl`.

**Spec:** `docs/superpowers/specs/2026-12-22-azdo-unattended-lane-design.md`

**Credential (B1, decided 2026-12-22): option A**, a dedicated identity with a
token scoped to *Work Items (Read & write)* and *Code (Read)*. An org admin
creates it. The code does not wait for that; activation does: no `azdo=` line in
a real config until the identity exists, is in `azdo_trusted` and is on
`TAGGER_ALLOWLIST`. The bridge half is a separate issue.

**Implemented under #1046.** Checked against `main` on 2026-12-23: no code has
changed since the plan was approved. Tasks 3, 4, 5 and 7 gained notes on traps in
the existing code; the design is unchanged.

## Global Constraints

- Public repo: placeholders only (`work-org`, `work-project`, `work-uploader`,
  `person@example.com`). No real organization, project, account or host names.
- New scripts start with `#!/usr/bin/env bash`, `set -euo pipefail`,
  `IFS=$'\n\t'` and a header listing purpose, env and exit codes.
- Tests make no network call. Each new `tests/run-*-tests.sh` copies the
  `pass`/`fail`/`assert_eq` header of `tests/run-autopilot-driver-tests.sh`;
  `tests/run-all.sh` discovers it.
- The token never appears in argv, a remote URL, `.git/config` or a log.
- Every tag write is conditional on a revision read earlier. Exit 64 from a
  write is a conflict and never means "proceed".
- Capture the status of every `azdo_*` call (`rc=0; x=$(…) || rc=$?`).
- Exclusion tags, exactly: `parked`, `roadmap`, `needs-human`,
  `enrichment-ongoing`, `ai-enriched`, `ai-implement`. Compare whole tags,
  case-insensitively.
- `shellcheck -x` is clean, and existing GitHub lane tests pass unmodified.

## Review Focus

- A project name with a space: `%20` in the config, a plain space in WIQL and
  area paths. Pinned in Tasks 2 and 3.
- A tag that only contains an exclusion word (`parked-review`) must not exclude
  the item. Pinned in Task 3.
- A stranger comments while the session runs: the item must not get
  `ai-enriched`. Pinned in Task 5.
- Dispatch run twice on one item: the second call writes nothing. Pinned in
  Task 6.
- A config with only `azdo=` lines must work without `GH_TOKEN`. Pinned in
  Task 5.

---

### Task 1: Atomic tag swap and iteration dates

**Files:** `scripts/lib/azdo.sh`, `scripts/ensure-azdo-tags.sh`, `tests/run-azdo-lib-tests.sh`, `tests/run-ensure-azdo-tags-tests.sh`, `tests/fixtures/azdo-iterations-dated.json`

**Interfaces:**

- Consumes: `azdo_fields`, `azdo_set_tags <id> <tags> [rev]`, `azdo_org_url`.
- Produces:
  - `azdo_swap_tags <id> <add-csv> <remove-csv> [expected-rev]`: one read, one
    write. Echoes the stored tags. Exit 0, 1 read or write failed, 2 usage,
    64 conflict. Either list may be empty, not both. It writes through
    `azdo_set_tags`, so it inherits the one-time heal of a missing tag
    definition; do not add a second one.
  - `azdo_iteration_dates`: one line per iteration,
    `<System.IterationPath><TAB><YYYY-MM-DD or 9999-12-31>`, root included.

- [ ] **Step 1: Write the failing tests**

  The fixture is one object with nested `children`: root `work-project`, child
  `work-uploader`, and under it `S1` (`attributes.finishDate`
  `2026-12-31T00:00:00Z`) and `S2` (`attributes: null`). Node `path` values have
  the form `\\work-project\\Iteration\\work-uploader\\S1`.

  - `swap adds and removes in one write`: item tagged `a; needs-enrichment`,
    call `azdo_swap_tags 7 ai-enriched needs-enrichment 5`. Exactly one curl
    body is logged, with `test /rev 5` first and the value `a; ai-enriched`.
  - `swap does not duplicate a tag already present in another case`.
  - `swap without a rev guards with the rev it read`.
  - `swap returns 64 on a conflict` (`azdo-set-tags-rev-conflict.json`).
  - `swap with both lists empty is usage error 2`, with no curl call.
  - `iteration dates strip the Iteration segment`: output contains
    `work-project\work-uploader\S1<TAB>2026-12-31`,
    `work-project\work-uploader\S2<TAB>9999-12-31` and
    `work-project<TAB>9999-12-31`.
  - In `tests/run-ensure-azdo-tags-tests.sh`, extend the expected list to
    `ai-implement`, `enrichment-ongoing`, `parked`, `roadmap`,
    `needs-enrichment`, `needs-human`, `ai-enriched`, in that order.

- [ ] **Step 2: Run** `bash tests/run-azdo-lib-tests.sh` and
  `bash tests/run-ensure-azdo-tags-tests.sh`. Expected: the new library cases
  FAIL with "command not found", and the tag-list case FAILS on the three
  missing names.
- [ ] **Step 3: Implement both functions** and list them in the file header. Add
  the three tags to `TAGS` and to the header of `scripts/ensure-azdo-tags.sh`.
  `azdo_iteration_dates` calls `az boards iteration project list --depth 3` and
  drops the second path segment, whatever its name, since it is localized.
- [ ] **Step 4: Run** the same commands. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(azdo): add atomic tag swap and iteration dates`

### Task 2: Config keys for Azure DevOps repos

**Files:** `scripts/lib/autopilot-config.sh`, `setup/autopilot.conf.example`, `tests/run-autopilot-config-tests.sh`

**Interfaces:**

- Produces, set by `load_autopilot_config`:
  - `AUTOPILOT_REPOS` also holds each `azdo=` URL, in file order.
  - `AUTOPILOT_AZDO`: assoc array, URL -> 1. Declared at source time like
    `AUTOPILOT_ENRICH_ONLY`.
  - `AZDO_TRUSTED`: array of identities from repeated `azdo_trusted=` lines.
- URL pattern:
  `^https://dev\.azure\.com/[A-Za-z0-9._%-]+/[A-Za-z0-9._%-]+/_git/[A-Za-z0-9._%-]+$`

- [ ] **Step 1: Write the failing tests**

  - `azdo line is accepted`, including a project `work%20project`.
  - `file order is kept` across `repo=`, `azdo=` and `enrich=` lines.
  - `azdo alone is a valid allowlist` when an `azdo_trusted=` line exists.
  - `azdo without azdo_trusted is an error`, naming the file.
  - `a literal space, a user@ part, an http:// URL and a missing _git are each
    rejected`, naming the line.
  - `accept_low takes an azdo URL that is allowlisted` and rejects one that is
    not.
  - `a second load does not keep entries from the first`.

- [ ] **Step 2: Run** `bash tests/run-autopilot-config-tests.sh`. Expected: FAIL
  with "unknown key: azdo".
- [ ] **Step 3: Implement the keys**, extend the empty-allowlist message to name
  `azdo=`, and add a commented-out example block to the example config.
- [ ] **Step 4: Run** the same command. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(autopilot): accept azdo repos in the config`

### Task 3: Trust check and candidate selection

**Files:** `scripts/lib/azdo-trust.sh`, `scripts/lib/autopilot-azdo-candidates.sh`, `tests/run-autopilot-azdo-candidates-tests.sh`, `tests/fixtures/azdo-batch-candidates.json`

**Interfaces:**

- Consumes: `azdo_tag_adder`, `azdo_editors_since_tag`, `azdo_wiql`,
  `azdo_closed_states`, `azdo_fields`, `azdo_description_format`,
  `azdo_description_row`, `azdo_iteration_dates` (Task 1), `AZDO_TRUSTED`
  (Task 2).
- Produces:
  - `azdo_item_trusted <id> <anchor-tag>`: exit 0 trusted; 65 the tag's adder is
    not trusted; 66 a later editor is not; 1 anything unreadable or an empty
    `AZDO_TRUSTED`. Prints the offending identity on 65 and 66.
  - `autopilot_azdo_candidates <limit>`: ids, one per line. Skip reasons go to
    stderr as `<id> <reason>`. Exit 1 if a list query fails, 2 if the area path
    does not exist.

- [ ] **Step 1: Write the failing tests**

  Trust, using the existing `azdo-revisions-*.json` fixtures: trusted adder and
  no later editor gives 0; untrusted adder gives 65; a later stranger comment
  gives 66; an unidentified later editor gives 1; identities compare
  case-insensitively; an empty trusted list gives 1.

  Selection:

  - `each exclusion tag drops the item`, one case per tag.
  - `parked-review does not drop the item`.
  - `finish date orders first, then id`: ids 30 (undated), 20 (2026-12-31),
    9 and 10 (2026-12-25) come out as 9, 10, 20, 30.
  - `limit counts only items that pass every check`: with limit 1 and an
    untrusted first item, the second is returned.
  - `HTML item is skipped` with reason `HTML description`.
  - `empty description is skipped`; `unreadable revisions skip the item`.
  - `a project name with a space reaches WIQL decoded`, asserted on
    `AZ_MOCK_STDIN_LOG`.
  - `a missing area path returns 2`.
  - `more than 200 matches are read in chunks`: 201 ids give two
    `workitemsbatch` calls, and an item in the second chunk can be selected.

- [ ] **Step 2: Run** `bash tests/run-autopilot-azdo-candidates-tests.sh`.
  Expected: FAIL, the libraries do not exist.
- [ ] **Step 3: Implement both libraries.** WIQL filters on
  `[System.AreaPath] UNDER '<project>\<repo>'`, open states and
  `CONTAINS 'needs-enrichment'`; exact tag checks run on `azdo_fields` output.
  Double any single quote in the project or repo name. Read revisions and
  descriptions lazily, in order, until the limit is reached.
  - `azdo_fields` sends all its ids in one `workitemsbatch` request, and that API
    accepts at most 200. Call it with at most 200 ids at a time.
  - `azdo_item_trusted` reads the later editors first and the adder second, as
    `scripts/azdo-tag-guard.sh` does. Its header explains the race that the
    other order opens.
- [ ] **Step 4: Run** the same command. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(autopilot): select trusted azdo work items`

### Task 4: Headless `/enrich` on Azure DevOps

**Files:** `commands/enrich.md`, `commands/enrich-batch.md`, `tests/run-enrich-headless-azdo-doc-tests.sh`, `tests/run-enrich-reenrich-doc-tests.sh`

**Interfaces:**

- Consumes: `azdo_swap_tags` (Task 1), `azdo_set_markdown_description`,
  `enrich_body_strip_markdown`.
- Produces the tag contract Task 5 reads:
  - success: `needs-enrichment` and `enrichment-ongoing` removed;
  - escalation: `needs-human` added, `enrichment-ongoing` removed,
    `needs-enrichment` kept;
  - each in one `azdo_swap_tags` call. Headless never adds `ai-enriched` or
    `ai-implement`.

- [ ] **Step 1: Write the failing doc tests**, scoped to a
  `### Headless on Azure DevOps` subsection of `## Azure DevOps`:

  - the subsection exists, and "Headless mode is GitHub-only" is gone;
  - it says not to commit or push, and contains no `git push` command;
  - it stops on an HTML item before taking the lock;
  - it stops, rather than asks, when `enrichment-ongoing` is already set;
  - it inlines both `## Implementation Plan` and `## Spec`;
  - the success and escalation `azdo_swap_tags` calls match the contract;
  - exit 64 on the escalation is retried at most three times;
  - `size:l` escalates after the body is written.

  In the re-enrich tests, assert that the Markdown branch strips `$orig` with
  `enrich_body_strip_markdown` as a statement separate from the read. This is
  the acceptance criterion of #791; if that has landed, skip this part.

- [ ] **Step 2: Run** both test files. Expected: the new cases FAIL.
- [ ] **Step 3: Write the subsection**, change the intro of "Headless mode" to
  cover GitHub and Azure DevOps with Forgejo still excluded, and fix the
  Markdown branch. Interactive ADO behaviour stays as it is.
  - Put the subsection at the end of `## Azure DevOps`, after the "Release the
    lock" and "Do not apply `ai-implement`" text. Existing doc tests slice the
    section by its first `azdo_description_format` and by `**HTML item` up to
    `**Release the lock`.
  - `commands/enrich-batch.md` says `--headless` is GitHub-only and gives that as
    the reason for Azure DevOps too. `/enrich-batch` stays unsupported on both
    forges; correct only the reason, and keep the words "Not supported".
- [ ] **Step 4: Run** both files, `bash tests/run-enrich-headless-doc-tests.sh`,
  `bash tests/run-azdo-markdown-doc-tests.sh` and
  `bash tests/run-enrich-batch-doc-tests.sh`. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(enrich): support headless mode on Azure DevOps`

### Task 5: The enrich lane in the driver

**Files:** `scripts/autopilot.sh`, `scripts/lib/autopilot-azdo.sh`, `scripts/lib/autopilot-clone.sh`, `tests/run-autopilot-azdo-driver-tests.sh`, `tests/run-autopilot-clone-tests.sh`

**Interfaces:**

- Consumes: everything from Tasks 1 to 4, plus `ENRICH_CMD <id>`,
  `AUTOPILOT_STOP`, `AUTOPILOT_WROTE`, `log_repo` and `log_issue`.
- Produces:
  - `sync_azdo_clone <url>` and `azdo_clone_dir <url>`; the directory is
    `$AUTOPILOT_CACHE_DIR/azdo__<org>__<project>__<repo>`, each part reduced to
    `[A-Za-z0-9._-]`.
  - `process_azdo_repo <url> <limit>`; sets `AZDO_ATTEMPTS` to the number of
    items attempted, which the main loop subtracts from `remaining`.

- [ ] **Step 1: Write the failing tests**, with an `ENRICH_CMD` stub that records
  its environment and swaps the `az` fixture map to simulate the session's tag
  changes.

  Startup:

  - `azdo-only config runs without GH_TOKEN`; a config with a GitHub repo still
    exits 5 without it.
  - `missing AZDO_LANE_PAT exits 5` when an `azdo=` line exists.
  - `missing az exits 3` when an `azdo=` line exists, and is not required
    otherwise.

  Isolation:

  - The ADO session sees `AZURE_DEVOPS_EXT_PAT` and neither `GH_TOKEN` nor
    `AZDO_LANE_PAT`. A GitHub session sees neither ADO variable.
  - An `AZURE_DEVOPS_EXT_PAT` already in the driver's environment reaches
    neither session: the ADO one gets the lane's token, the GitHub one none.
  - After a clone, `.git/config` does not contain the token, and
    `git remote get-url --push origin` prints `disabled://autopilot`.

  Outcomes, each asserting the log line and the tag write:

  | Case | Log | Write |
  |---|---|---|
  | success | `enriched (awaiting dispatch)` | add `ai-enriched`, guarded |
  | `needs-human` set by the session | `needs-human` | none |
  | `needs-enrichment` left, no lock | `failed (enrich did not complete)` | add `needs-human` |
  | `needs-enrichment` left, lock set | `skipped (enrichment-ongoing still set — may be another session's lock)` | none |
  | `parked` during the session | `skipped (parked during enrich)` | none |
  | stranger commented during the session | `needs-human (edited by an untrusted identity during enrich)` | add `needs-human` |
  | conflict on the final write, three times | `skipped (kept changing while being checked)` | none applied |
  | tags unreadable | `skipped (could not read tags)` | none |
  | crash or timeout (not 126 or 127) | same wording as the GitHub lane | add `needs-human`, remove the lock |
  | exit 126 or 127 | `host_setup_reason` wording, as the GitHub lane | none; run stops |
  | CLI exit 76, SDK exit 75 | same wording as the GitHub lane | none; run stops |

  Also: `--dry-run` prints `would: enrich headless (azdo)` and makes no PATCH
  or POST request through curl and no clone (reads still use curl, and WIQL is a
  POST through `az`); `max_per_run` is shared with a GitHub repo listed first,
  and with one listed after the `azdo=` line; a refusal on an ADO item also stops
  the repos after it.

- [ ] **Step 2: Run** `bash tests/run-autopilot-azdo-driver-tests.sh`. Expected:
  FAIL.
- [ ] **Step 3: Implement.**
  - Set `AZDO_ORG`, `AZDO_PROJECT` and `AZDO_REPO` from the URL and reset them
    per repo, so one repo's context never reaches the next. Do not run
    `process_azdo_repo` in a subshell: `AZDO_ATTEMPTS`, `AUTOPILOT_STOP`,
    `AUTOPILOT_STOP_REASON` and `AUTOPILOT_WROTE` would never reach `main`. Only
    the `ENRICH_CMD` call runs in one, as in the GitHub lane.
  - Move the fetch, checkout, reset and clean steps of `sync_autopilot_clone`
    into a helper that both sync functions call.
  - Pass git credentials through `GIT_CONFIG_COUNT`, `GIT_CONFIG_KEY_0`
    (`http.https://dev.azure.com/.extraheader`) and `GIT_CONFIG_VALUE_0`
    (Basic auth, empty user), for the git calls that contact the remote only:
    clone, fetch and `remote set-head origin --auto`. The last one hides its
    failure behind `|| true`. Set `GIT_TERMINAL_PROMPT=0` on all three, so a
    refused token fails instead of prompting.
  - `AUTOPILOT_AZDO_CLONE_URL_BASE` (default `https://dev.azure.com`) replaces
    the URL prefix for the clone, as `AUTOPILOT_CLONE_URL_BASE` does for GitHub,
    so the tests can use a local `file://` origin. Document both in the header
    of `scripts/lib/autopilot-clone.sh`.
  - The driver's header gains `AZDO_LANE_PAT` and the new exit 3 and 5 cases.
    `usage()` prints a fixed line range (`sed -n '3,55p'`): move its end with the
    header, and keep the existing exit 5 text, which a test pins.
  - Load the config before the token checks. Unset `AZDO_LANE_PAT` from the
    exported environment once it is read into a shell variable.
  - `stop_run_on_refusal` reads the lock through the GitHub label helpers. Give
    the ADO lane its own version that reads the tags, and set both
    `AUTOPILOT_STOP` and `AUTOPILOT_STOP_REASON`; the main loop logs the reason.
  - Judge the item after the session in this order: revision, tags, trust
    anchored on `needs-enrichment`, then `azdo_swap_tags` with that revision.
  - In the main loop, branch on `AUTOPILOT_AZDO` before `check_repo_eligible`.
- [ ] **Step 4: Run** `bash tests/run-all.sh`. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(autopilot): enrich azdo work items unattended`

### Task 6: The dispatch command

**Files:** `scripts/azdo-dispatch.sh`, `tests/run-azdo-dispatch-tests.sh`

**Interfaces:**

- Consumes: `azdo_item_trusted` (Task 3), `azdo_swap_tags` (Task 1),
  `azdo_latest_rev`, `azdo_fields`, `load_autopilot_config`.
- Produces, for bridge and operators:
  `azdo-dispatch.sh [--dry-run] <repo-url> <work-item-id>`. The URL must be an
  `azdo=` line in the config. Exit codes:

  | Code | Meaning |
  |---|---|
  | 0 | Tagged `ai-implement`; with `--dry-run`, would be |
  | 1 | A read or write failed, or the item kept changing |
  | 2 | Usage error, or the repo is not allowlisted |
  | 5 | `AZDO_LANE_PAT` is not set |
  | 64 | Not dispatchable: no `ai-enriched`, or an exclusion tag is present |
  | 65, 66 | The adder, or a later editor, is not trusted |

- [ ] **Step 1: Write the failing tests**

  - `dispatch swaps the tags in one write`: one curl body, guarded, with
    `ai-implement` present and `ai-enriched` absent.
  - `a second dispatch exits 64 and writes nothing`.
  - `needs-human, parked, roadmap, needs-enrichment, enrichment-ongoing and
    ai-implement each give 64`.
  - `an item outside the repo's area path gives 64`; ids are org-wide, so this
    must be checked with WIQL (`[System.Id] = <id>` plus the area clause).
  - `untrusted adder gives 65, later stranger gives 66`, with no write.
  - `a conflict is judged again and gives up after three attempts` with 1.
  - `dry run makes no curl call`.
  - `a non-numeric id gives 2` before any az call.

- [ ] **Step 2: Run** `bash tests/run-azdo-dispatch-tests.sh`. Expected: FAIL.
- [ ] **Step 3: Implement.** Each attempt reads the revision, then the tags, then
  trust anchored on `ai-enriched`, then swaps with that revision. The script
  checks no caps; that is bridge's job, and the header says so.
- [ ] **Step 4: Run** the same command. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(azdo): add a vetted dispatch command`

### Task 7: ADR, documentation and sandbox checklist

**Files:** `docs/DECISIONS.md`, `docs/AUTOPILOT.md`, `docs/GITHUB-VS-AZDO.md`, `docs/AZDO-PIPELINE-SETUP.md`, `CHANGELOG.md`, `tests/run-autopilot-doc-tests.sh`

- [ ] **Step 1: Extend the doc test.** Assert that `docs/AUTOPILOT.md` names
  `azdo=`, `azdo_trusted=`, `AZDO_LANE_PAT` and `ai-enriched`, and contains each
  new log line from Task 5.
- [ ] **Step 2: Run** `bash tests/run-autopilot-doc-tests.sh`. Expected: FAIL.
- [ ] **Step 3: Write the docs.**
  - The next free ADR number: the split with bridge, no push with spec and plan
    inline (amends ADR-025 for headless runs), the `ai-enriched` tag, the trust
    check, and B1: option A, a dedicated identity with *Work Items (Read &
    write)* and *Code (Read)*; B and C rejected, with the spec's reasons.
  - `docs/AUTOPILOT.md`: an "Azure DevOps repos" section with setup, token
    scopes, tag lifecycle, log lines and `azdo-dispatch.sh`. Setup says that an
    org admin creates the identity, and that an operator runs
    `scripts/ensure-azdo-tags.sh` once with their own credential, not the lane's.
  - `docs/GITHUB-VS-AZDO.md`: the "Unattended enrichment" row and the trigger
    row.
  - `docs/AZDO-PIPELINE-SETUP.md` §7: every `azdo_trusted` identity, the lane's
    included, must be on `TAGGER_ALLOWLIST`. Where that file lists the tags
    `ensure-azdo-tags.sh` defines, add the three new ones.
  - `CHANGELOG.md`: an entry under `[Unreleased]`, `Added`. Create the
    `[Unreleased]` heading above the latest release if it is absent.
  - A sandbox checklist in `docs/AUTOPILOT.md` that an operator runs before
    listing a real project: a dry run; every lane read and tag write succeeds
    with the narrow token (tag definitions already created); one item from tag to draft PR; a push
    with the lane's token is refused; the iteration order is right; a comment
    from an identity not in `azdo_trusted` blocks the item.
- [ ] **Step 4: Run** `bash tests/run-all.sh` and `just lint`. Expected: all PASS.
- [ ] **Step 5: Commit** `docs(autopilot): document the azdo lane`
