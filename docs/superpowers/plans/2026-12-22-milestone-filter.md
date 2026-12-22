# Milestone Filter Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/issues`, `/triage`, `/queue` and `/done` accept `--milestone <name>` and show only that milestone's issues on GitHub, Forgejo and Azure DevOps.

**Architecture:** The commands are Markdown prompts with embedded bash. Each gets the same argument section and a scoped form of its existing query. Azure DevOps gets two helpers in `scripts/lib/azdo.sh`. A new Layer-1 test runs the commands' own fences against fixtures.

**Tech Stack:** Markdown prompts, Bash 5, jq, Python 3, WIQL.

**Spec:** [`docs/superpowers/specs/2026-12-22-milestone-filter-design.md`](../specs/2026-12-22-milestone-filter-design.md)

## Global Constraints

- Without a milestone argument, each command's output stays the same.
- The positional forms `<milestone>` and `pick` of `/issues` and `/triage` keep working.
- An unknown name never falls back to all issues, is never reported as an empty list, and never creates a milestone.
- `--milestone current` gets no special meaning (#149 owns it).
- `tests/run-parked-label-spelling-tests.sh` and `tests/run-backlog-milestone-tests.sh` pass **unmodified**. The first selects fences by index, so add new `bash` fences **after** the existing ones in `## GitHub` and `## Forgejo`.
- Do not change the Forgejo `sort`/`order` parameters (#331 owns them).
- Test scripts: `set -euo pipefail`, `IFS=$'\n\t'`, clean under `shellcheck -x -e SC1091`.
- Do not edit `CHANGELOG.md` or anything under `.github/workflows/`.

### The argument section (exact copy, used by Tasks 2 to 5)

Frontmatter: `argument-hint: "[<milestone> | --milestone <name> | pick]"`

```markdown
| Argument | Meaning |
| --- | --- |
| *(none)* | Every in-scope issue. The default, unchanged. |
| `pick`, or `--milestone` with no name | List the milestones with their open counts, ask which one, then scope to the answer. |
| `<name>`, `--milestone <name>` or `--milestone=<name>` | Scope to one milestone — exact title, else a **unique** case-insensitive substring. |

The name is **everything after the flag**, minus one pair of surrounding quotes, so
a title with spaces needs no quoting. Text before the flag, or any other flag →
print the usage line and **stop**.

**Always look the name up, on every forge, even when it looks exact.** A filter on a
title that does not exist returns an empty list and exit 0 (`gh issue list
--milestone` does), so a typo would read as "nothing open".
```

## Review Focus

- A name that matches no milestone: the command lists the milestones and asks, instead of printing "none" (Tasks 2 to 5, `always looks the name up`).
- `backlog` on Azure DevOps: only items at the root iteration, not every item (Task 1, `root uses =`).
- An iteration name with an apostrophe: the WIQL stays valid (Task 1, `doubles single quotes`).
- A milestone finished months ago: `/done` still lists its issues (Task 5, `scoped drops the 30-day window`, `scoped fetches 100`).
- A `/queue` issue blocked by an open issue in another milestone: reported as waiting, not as "blocker gone" (Task 4, `blocker outside the milestone`).

---

### Task 1: Azure DevOps iteration helpers

**Files:** `scripts/lib/azdo.sh`, `tests/run-azdo-lib-tests.sh`, `tests/fixtures/azdo-iterations-dated.json`

**Interfaces:**

- Consumes: `azdo_org_url`, `AZDO_PROJECT`.
- Produces:
  - `azdo_iteration_dates`: one line per iteration, root included, parents before children: `<System.IterationPath><TAB><YYYY-MM-DD or 9999-12-31>`.
  - `azdo_iteration_clause <path>`: prints nothing for an empty path, otherwise a newline followed by `  AND [System.IterationPath] = '<path>'` when `<path>` equals `$AZDO_PROJECT`, or `  AND [System.IterationPath] UNDER '<path>'` for any other path.

If `azdo_iteration_dates` is already in `azdo.sh` (#991 plans the same function), keep it and its fixture, and add only the clause helper and any missing test.

- [ ] **Step 1: Write the failing tests** in `tests/run-azdo-lib-tests.sh`, after the `azdo_areas / azdo_iterations` section. The fixture is one object shaped like `azdo-areas-nested.json`: root `MyProject` (`path` `\\MyProject\\Iteration`), child `Sprint 1` (`path` `\\MyProject\\Iteration\\Sprint 1`, `attributes.finishDate` `2026-12-31T00:00:00Z`), and under it `Week A` (`path` `\\MyProject\\Iteration\\Sprint 1\\Week A`, `attributes: null`, `children: null`).

```bash
section "azdo_iteration_dates / azdo_iteration_clause"

assert_eq "iteration dates cover the root and nested nodes" \
  "$(printf 'MyProject\t9999-12-31\nMyProject\\Sprint 1\t2026-12-31\nMyProject\\Sprint 1\\Week A\t9999-12-31')" \
  "$(run_lib azdo-iterations-dated.json azdo_iteration_dates)"
assert_eq "a childless project yields only the root" "$(printf 'MyProject\t9999-12-31')" \
  "$(run_lib azdo-areas-childless.json azdo_iteration_dates)"
assert_eq "clause: an empty path adds nothing" "" \
  "$(run_lib azdo-wiql-rows.json azdo_iteration_clause '')"
assert_eq "clause: root uses =" "$(printf "\n  AND [System.IterationPath] = 'MyProject'")" \
  "$(run_lib azdo-wiql-rows.json azdo_iteration_clause 'MyProject')"
assert_eq "clause: a sprint uses UNDER" "$(printf "\n  AND [System.IterationPath] UNDER 'MyProject\\\\Sprint 1'")" \
  "$(run_lib azdo-wiql-rows.json azdo_iteration_clause 'MyProject\Sprint 1')"
assert_eq "clause: doubles single quotes" "$(printf "\n  AND [System.IterationPath] UNDER 'MyProject\\\\Bob''s'")" \
  "$(run_lib azdo-wiql-rows.json azdo_iteration_clause "MyProject\\Bob's")"
```

- [ ] **Step 2: Run** `bash tests/run-azdo-lib-tests.sh`. Expected: the new cases FAIL with "command not found".
- [ ] **Step 3: Implement both functions** beside `azdo_iterations`, and list them in the file header.
  - `azdo_iteration_dates` calls `az boards iteration project list --org … --project … --depth 3 --output json --only-show-errors` and walks `children` recursively in Python. Split `path` on `\`, drop the empty first element, then drop the element at index 1 **by position**: that segment is localized. `children` and `attributes` may be null.
  - Do not change `azdo_iterations`; other commands use its output.
- [ ] **Step 4: Run** `bash tests/run-azdo-lib-tests.sh`. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(azdo): add iteration path and WIQL clause helpers`

### Task 2: `/issues --milestone`

**Files:** `commands/issues.md`, `tests/run-milestone-filter-tests.sh`

**Interfaces:**

- Consumes: `azdo_iteration_dates`, `azdo_iteration_clause` (Task 1).
- Produces: `tests/run-milestone-filter-tests.sh` with these helpers for Tasks 3 to 5:
  - `section`, `pass`, `fail`, `ok`, `no`, `blocks`, `fence`, `unscoped`, `wipstate`, `numbers`, `json_numbers`, `fail_closed` and the `gh`/`tea` stubs with their bracketed call log, copied from `tests/run-parked-label-spelling-tests.sh`
  - `run_azdo` and `wiql`, copied from `tests/run-backlog-milestone-tests.sh`
  - `arg_section <file>`: the text of `## Argument — optional milestone scope`
  - `check_args <command>`: the assertions of Step 1, first bullet
  - `scope_ms <number>` / `scope_title <title>`: replace the placeholders `<resolved milestone number>` and `<resolved title>`
  - `scope_want <title>`: replaces `want = ""` with the title
  - `scope_iteration <path>`: replaces the line starting `iteration=""`

- [ ] **Step 1: Write the failing tests.** Forgejo fixture: issues 1 and 2 in `v1.2 · goal`, issue 3 in `backlog`, issue 4 with no milestone. GraphQL fixture: the same four. Assertions:
  - `check_args issues`: the `argument-hint` line equals the exact copy; the argument section contains `--milestone=<name>`, `everything after the flag`, and `Always look the name up`.
  - GitHub fence 2, `scope_ms 7`: the log contains `[ms=7]` and `filterBy:{milestoneNumber:$ms}`. With `unscoped`: the log contains no `[ms=`.
  - Forgejo `Approach`, `scope_want 'v1.2 · goal'`: lists exactly `1,2`. Unscoped: exactly `1,2,3,4`.
  - Azure DevOps step 2 fence, with `org_url=https://dev.azure.com/contoso` and `closed="'Done'"` set first: unscoped, the WIQL has no `IterationPath`; with `iteration` set to `MyProject\Sprint 1`, it contains `AND [System.IterationPath] UNDER 'MyProject\Sprint 1'`, and that text comes before `ORDER BY`.
  - The Azure DevOps section contains `azdo_iteration_dates` and no longer contains `children[].{name:name,path:path}`.
- [ ] **Step 2: Run** `bash tests/run-milestone-filter-tests.sh`. Expected: FAIL on the argument and Azure DevOps cases. The GitHub and Forgejo filter cases already pass.
- [ ] **Step 3: Edit `commands/issues.md`.**
  - Use the exact copy for the argument table and hint. Keep the "Resolving `<name>`" bullets and the "does not contradict" note.
  - Rewrite the "The milestones lookup is not optional on GitHub" paragraph: drop the claim that `/triage` can skip the lookup; keep the reason specific to GraphQL (it filters by number).
  - Azure DevOps step 2: start the fence with `iteration=""   # step 5: the resolved iteration path when scoped`, and end the `roadmap` line with `$(azdo_iteration_clause "$iteration")`. Source `azdo.sh` next to `detect-forge.sh` in the "Azure DevOps access" fence.
  - Azure DevOps step 5: replace the listing and the hand-written `AND` line with `azdo_iteration_dates`. State: match the name against the last path segment or the full path; a shared last segment is ambiguous, so ask; `backlog` means the project root unless an iteration has that name; the date column is the finish date, `9999-12-31` means none. Resolve before running step 2. Keep the note that iterations nest.
- [ ] **Step 4: Run** `bash tests/run-milestone-filter-tests.sh` and `bash tests/run-parked-label-spelling-tests.sh`. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(commands): accept --milestone in /issues`

### Task 3: `/triage --milestone`

**Files:** `commands/triage.md`, `tests/run-milestone-filter-tests.sh`

**Interfaces:**

- Consumes: the Task 2 test helpers, `azdo_iteration_dates`, `azdo_iteration_clause`.
- Produces: nothing for later tasks.

- [ ] **Step 1: Write the failing tests:**
  - `check_args triage`.
  - GitHub fence 2, `scope_title 'v1.2 · goal'`: the log contains `[--milestone] [v1.2 · goal]` as one argument. With `unscoped`: no `[--milestone]`.
  - Azure DevOps WIQL fence: unscoped has no `IterationPath`; `scope_iteration 'MyProject\Sprint 1'` gives the `UNDER` condition; `scope_iteration 'MyProject'` gives `= 'MyProject'`. Serve `workitemtypes` from `azdo-workitemtypes-basic.json` and `--resource wiql` from `azdo-wiql-rows.json` through `AZ_MAP`.
- [ ] **Step 2: Run** `bash tests/run-milestone-filter-tests.sh`. Expected: the `/triage` argument and Azure DevOps cases FAIL.
- [ ] **Step 3: Edit `commands/triage.md`.**
  - Use the exact copy for the argument table and hint. Keep the "Resolving" bullets and the rule about the un-milestoned count.
  - GitHub and Forgejo: the lookup text says "to resolve an ambiguous `<name>`"; change it to "to resolve any `<name>`".
  - Azure DevOps: put `iteration=""` before the `azdo_wiql` call and `$(azdo_iteration_clause "$iteration")` at the end of the `roadmap` line. Add the resolution rules from Task 2 (name matching, `backlog`, ambiguity). When scoped, skip the closing count here too.
- [ ] **Step 4: Run** `bash tests/run-milestone-filter-tests.sh` and `bash tests/run-parked-label-spelling-tests.sh`. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(commands): accept --milestone in /triage on every forge`

### Task 4: `/queue --milestone`

**Files:** `commands/queue.md`, `tests/run-milestone-filter-tests.sh`

**Interfaces:**

- Consumes: the Task 2 test helpers, `azdo_iteration_dates`, `azdo_iteration_clause`.
- Produces: nothing for later tasks.

- [ ] **Step 1: Write the failing tests:**
  - `check_args queue`; the file no longer contains `takes **no arguments**`; it contains `$ARGUMENTS`.
  - GitHub fence 1, `scope_ms 7`: the log contains `[ms=7]` and `filterBy:{milestoneNumber:$ms}`. With `unscoped`: no `[ms=`.
  - Forgejo fence 1, `scope_want 'v1.2 · goal'`: lists exactly `1,2`. Unscoped: exactly `1,2,3,4`.
  - Azure DevOps WIQL fence: the same three cases as Task 3, with `repos pr list` served from `azdo-pr-list-empty.tsv`.
  - `blocker outside the milestone`: the `## Ordering` section contains `outside the milestone` and `gh issue view <n> --json state,milestone`.
- [ ] **Step 2: Run** `bash tests/run-milestone-filter-tests.sh`. Expected: the `/queue` cases FAIL.
- [ ] **Step 3: Edit `commands/queue.md`.**
  - Replace the "takes **no arguments**" paragraph with the argument section: the exact copy, the "Resolving" bullets from `commands/issues.md`, and `My arguments:` / `$ARGUMENTS`. Add the `argument-hint` line.
  - GitHub fence 1: add `-f ms="<resolved milestone number>"` on its own line, `$ms:String` in the query header, and `filterBy:{milestoneNumber:$ms}` in `issues(…)`. State that the whole `-f ms=` line is omitted when unscoped, because an empty value matches nothing. After the existing fences, add the milestone lookup from `commands/issues.md`.
  - Forgejo fence 1: add `want = ""` and the title check from `commands/issues.md`. Add the milestone lookup after the existing fences.
  - Azure DevOps: the same edit as Task 3.
  - `## Ordering`, Stage 2 step 1, when scoped: a blocker missing from the list may only be outside the milestone. Look it up (`gh issue view <n> --json state,milestone`; `tea api` on Forgejo; `azdo_fields` on Azure DevOps). If it is open, move the blocked issue to the end and say it waits on `#N` outside the milestone. Only a closed or missing blocker is gone.
  - `## Output`: name the milestone when scoped, and count only its issues in the closing line.
- [ ] **Step 4: Run** `bash tests/run-milestone-filter-tests.sh`, `bash tests/run-parked-label-spelling-tests.sh` and `bash tests/run-script-tests.sh`. Expected: all PASS.
- [ ] **Step 5: Commit** `feat(commands): accept --milestone in /queue`

### Task 5: `/done --milestone` and docs

**Files:** `commands/done.md`, `commands/README.md`, `tests/run-milestone-filter-tests.sh`

**Interfaces:**

- Consumes: the Task 2 test helpers, `azdo_iteration_dates`, `azdo_iteration_clause`.
- Produces: nothing for later tasks.

- [ ] **Step 1: Write the failing tests:**
  - `check_args done`; the file contains `$ARGUMENTS`.
  - GitHub: the unscoped command `gh issue list --state closed --limit 30 --json number,title,closedAt,labels,stateReason` is still in the file. The scoped fence, `scope_title 'v1.2 · goal'`, logs `[--milestone] [v1.2 · goal]` and `[--limit] [100]`.
  - The GitHub and Forgejo lookups in this file use `state=all`.
  - Forgejo API fence: unscoped, the log contains `limit=30` and all four fixture issues are listed. With `scope_want 'v1.2 · goal'` and `limit=30` replaced by `limit=100` at the start of its line: the log contains `limit=100`, the rows are exactly `1,2`, and the output contains `fetched=4`.
  - Azure DevOps WIQL fence: unscoped contains `@today - 30` and no `IterationPath`. `scoped drops the 30-day window`: with `recency=""` and `scope_iteration 'MyProject\Sprint 1'`, it contains the `UNDER` condition and no `@today`.
- [ ] **Step 2: Run** `bash tests/run-milestone-filter-tests.sh`. Expected: the `/done` cases FAIL.
- [ ] **Step 3: Edit `commands/done.md`.**
  - Add the argument section as in Task 4, with one difference: names resolve against open **and closed** milestones, because a finished batch is usually closed.
  - GitHub: leave the unscoped command alone. Add a fence for the scoped form: the same command with `--milestone "<resolved title>"` and `--limit 100`. Add the lookup with `state=all`. If 100 rows come back, say the list may be incomplete.
  - Forgejo: in the API fence add `limit=30   # 100 when scoped` on its own line, use `limit=$limit` in the URL, and add `want = ""` with the title check. When `want` is set, print `fetched=<rows before the check>` to stderr. State: when scoped, use only this fence, not `tea issues list`; if `fetched` reached the page size (servers may cap it below 100), say the list may be incomplete.
  - Azure DevOps: move the window into `recency=$'\n  AND [System.ChangedDate] >= @today - 30'` before the call, with `iteration=""`, and end the `State IN` line with `$recency$(azdo_iteration_clause "$iteration")`. State that a scoped run sets `recency=""`, because the milestone is the limit.
- [ ] **Step 4: Edit `commands/README.md`.** After the "Forge-agnostic" list add: `/issues`, `/triage`, `/queue` and `/done` take `--milestone <name>` (or just the name, or `pick`) and then show only that milestone's issues.
- [ ] **Step 5: Run** `just test` and `just lint` (without Docker: `shellcheck -x -e SC1091 tests/run-milestone-filter-tests.sh scripts/lib/azdo.sh`). Expected: all PASS.
- [ ] **Step 6: Commit** `feat(commands): accept --milestone in /done`
