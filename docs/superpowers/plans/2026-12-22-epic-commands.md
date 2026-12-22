# `/epic` command (#179) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a forge-detecting `/epic` slash command that lists, shows and creates epics and adds or removes their child issues on GitHub and Forgejo.

**Architecture:** One command file, `commands/epic.md`, shaped like `commands/milestone.md`. GitHub uses native sub-issues through `gh issue` flags. Forgejo keeps children as a checklist in the epic's body, rewritten by pure filters in a new `scripts/lib/epic-body.sh`. `scripts/issue-intake.sh` learns to skip epics.

**Tech Stack:** Markdown command files, Bash 5, `python3` for text handling, `jq`, `gh`, `tea`; Layer-1 bash tests.

**Spec:** `docs/superpowers/specs/2026-12-18-epic-commands-design.md`

## Global Constraints

- Do not edit any file under `.github/workflows/`, and nothing under `docs/generated/`.
- Every script starts with `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`; `shellcheck -x -e SC1091` stays clean.
- Verbs are exactly `list`, `show <epic>`, `new <title>`, `add <issue> to <epic>`, `remove <issue> from <epic>`. No arguments → `list`. Anything else → print usage and stop.
- Label: name `epic`, colour `8B5CF6`, description `Tracking epic — has child issues`. Title prefix: `[epic] `.
- Forgejo child section heading: `## Children`. Child line: `- [ ] #N`.
- Every write is reported from a read-back, never from the exit code.
- `/epic` never applies `needs-enrichment` and never creates the `backlog` milestone.
- This repo is public: no work organization, host or repository names in code, tests or docs.
- Tests never call the real GitHub or Forgejo API. Do not create test epics on a live repo.

## Review Focus

- `#1` versus `#12`: removing `#1` must leave `#12` in place (Task 1 test).
- An epic body edited in the web UI uses CRLF: untouched lines stay byte-identical (Task 1 test).
- The body has another checklist, or a fenced example of `## Children`: neither is read or changed (Task 1 tests).
- A failed Forgejo read (error JSON or empty output) must not be PATCHed back as an empty body (Task 2 contract test on the guard).
- An epic opened by the repo owner must not enter the autopilot lane (Task 3 test).

---

### Task 1: Epic body filters

**Files:** `scripts/lib/epic-body.sh`, `tests/run-epic-body-tests.sh`

**Interfaces:**
- Produces, sourced and not executed, all reading the body on stdin:
  - `epic_body_children` prints the child issue numbers, one per line, in order, without duplicates. No children → no output, exit 0.
  - `epic_body_add <n>` prints the body with `- [ ] #<n>` added. Already a child → byte-identical output.
  - `epic_body_remove <n>` prints the body without that child's lines. Not a child → byte-identical output.
  - `<n>` must match `^[1-9][0-9]*$`; otherwise a message on stderr and return 2, no stdout.

- [ ] **Step 1: Write the failing test** `tests/run-epic-body-tests.sh`. Copy the header, `pass` / `fail` / `section` helpers and summary block from `tests/run-milestone-due-tests.sh`, source the library, and use inline `printf` inputs. Compare through files with `cmp`, because command substitution eats trailing newlines:

```bash
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# check <name> <input> <expected> <filter> [args...]: input and expected are printf %b strings
check() {
  local name="$1" in="$2" want="$3"; shift 3
  printf '%b' "$in" > "$TMP/in"; printf '%b' "$want" > "$TMP/want"
  if "$@" < "$TMP/in" > "$TMP/got" && cmp -s "$TMP/want" "$TMP/got"; then
    pass "$name"
  else
    fail "$name" "got: $(od -c "$TMP/got" | head -20)"
  fi
}

BODY='Intro\n\n## Children\n\n- [ ] #1\n- [x] #12 done one\n\n## Notes\n\n- [ ] #99\n'

section "children"
check "lists open and ticked children, only from the section" "$BODY" '1\n12\n' epic_body_children
check "an empty body has none" '' '' epic_body_children
check "no section means none" 'Intro\n- [ ] #5\n' '' epic_body_children
check "duplicates are listed once" '## Children\n- [ ] #5\n- [x] #5\n' '5\n' epic_body_children
check "a fenced example is not the section" '```\n## Children\n- [ ] #5\n```\n' '' epic_body_children
check "a fenced line in the section is not a child" '## Children\n```\n- [ ] #5\n```\n- [ ] #6\n' '6\n' epic_body_children
check "a plain #N mention is not a child" '## Children\nsee #7\n' '' epic_body_children
check "CRLF bodies are read" '## Children\r\n\r\n- [ ] #5\r\n' '5\n' epic_body_children

section "add"
check "appends after the last child" "$BODY" \
  'Intro\n\n## Children\n\n- [ ] #1\n- [x] #12 done one\n- [ ] #7\n\n## Notes\n\n- [ ] #99\n' epic_body_add 7
check "an existing child leaves the body alone" "$BODY" "$BODY" epic_body_add 12
check "a missing section is created" 'Intro\n' 'Intro\n\n## Children\n\n- [ ] #7\n' epic_body_add 7
check "an empty body gets only the section" '' '## Children\n\n- [ ] #7\n' epic_body_add 7
check "a body without a final newline" 'Intro' 'Intro\n\n## Children\n\n- [ ] #7\n' epic_body_add 7
check "an empty section gets its first child" '## Children\n\n## Notes\n' '## Children\n\n- [ ] #7\n\n## Notes\n' epic_body_add 7
check "CRLF is kept" '## Children\r\n\r\n- [ ] #5\r\n' '## Children\r\n\r\n- [ ] #5\r\n- [ ] #7\r\n' epic_body_add 7

section "remove"
check "#1 goes, #12 stays" "$BODY" \
  'Intro\n\n## Children\n\n- [x] #12 done one\n\n## Notes\n\n- [ ] #99\n' epic_body_remove 1
check "a checklist outside the section is not touched" "$BODY" "$BODY" epic_body_remove 99
check "a ticked child is removed" '## Children\n\n- [x] #5\n' '## Children\n\n' epic_body_remove 5

section "bad input"
for bad in '' 0 abc '1;2' '#5'; do
  for f in epic_body_add epic_body_remove; do
    rc=0; out="$(printf 'x\n' | "$f" "$bad" 2>/dev/null)" || rc=$?
    if [[ "$rc" == 2 && -z "$out" ]]; then pass "$f '$bad' returns 2"; else fail "$f '$bad' returns 2" "rc=$rc out=$out"; fi
  done
done
```

- [ ] **Step 2: Run it and see it fail.** `bash tests/run-epic-body-tests.sh` → fails, the library does not exist.

- [ ] **Step 3: Implement `scripts/lib/epic-body.sh`.** Three thin functions around one private `_epic_body <mode> [n]` that runs `python3 -c`. Read and write bytes (`sys.stdin.buffer`, `sys.stdout.buffer`). Rules:
  - The section starts at the first line outside a fence matching `##[ \t]+Children[ \t]*` and ends before the next level-1 or level-2 heading outside a fence, or at the end of the body.
  - Fence rule: the same as `enrich_body_strip_markdown` in `scripts/lib/enrich-body.sh` (close only on the same character, at least as long).
  - A child line is `[ \t]*[-*+][ \t]+\[[ xX]\][ \t]+#([0-9]+)` followed by a non-word character or the end of the line. Compare numbers as whole values.
  - Line ending for inserted lines: `\r\n` if the body contains it, otherwise `\n`.
  - Insert position for `add`: after the last child line. With no child yet, directly after the heading as blank line + child line. With no section, at the end as blank line (only if the body is non-empty and its last line is not blank) + `## Children` + blank line + child line. Terminate the preceding line first if it has no newline.
  - The Python sits in a single-quoted shell string, so it must contain no single quote.

- [ ] **Step 4: Run the tests.** `bash tests/run-epic-body-tests.sh` → all pass. `shellcheck -x -e SC1091 scripts/lib/epic-body.sh tests/run-epic-body-tests.sh` → clean.

- [ ] **Step 5: Commit** `feat(commands): add epic body checklist filters`

### Task 2: The `/epic` command

**Files:** `commands/epic.md`, `tests/run-epic-doc-tests.sh`

**Interfaces:**
- Consumes: `epic_body_children`, `epic_body_add <n>`, `epic_body_remove <n>` from Task 1, sourced from `$HOME/.claude/scripts/lib/epic-body.sh`.
- Produces: the `/epic` command with the five verbs.

- [ ] **Step 1: Write the failing test** `tests/run-epic-doc-tests.sh`, with the same helpers as Task 1. Cut each forge section with `awk` from its `## <name>` heading to the next of the four forge headings, then assert:

```bash
CMD="$ROOT/commands/epic.md"
# forge_section <heading>: the text from "## <heading>" to the next forge heading
forge_section() {
  awk -v want="## $1" '
    /^## (GitHub|Forgejo|Azure DevOps|Unknown host)$/ { on = ($0 == want) }
    on' "$CMD"
}
has()   { if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "missing: $3"; fi; }
lacks() { if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1" "unexpected: $3"; fi; }

gh_sec="$(forge_section GitHub)"; fj_sec="$(forge_section Forgejo)"
az_sec="$(forge_section 'Azure DevOps')"; un_sec="$(forge_section 'Unknown host')"

for s in "$gh_sec" "$fj_sec" "$az_sec" "$un_sec"; do
  if [[ -n "$s" ]]; then pass "forge section present"; else fail "forge section present"; fi
done
for s in "$gh_sec" "$fj_sec"; do
  for usage in '/epic list' '/epic show <epic>' '/epic new <title>' \
               '/epic add <issue> to <epic>' '/epic remove <issue> from <epic>'; do
    has "usage: $usage" "$s" "$usage"
  done
  has "titles carry the prefix" "$s" '[epic] <title>'
  has "write rule is stated" "$s" 'read-back'
  lacks "never labels needs-enrichment (gh)" "$s" '--label needs-enrichment'
  lacks "never labels needs-enrichment (tea)" "$s" '--labels needs-enrichment'
done

has   "GitHub adds a native sub-issue"    "$gh_sec" 'gh issue edit <epic> --add-sub-issue <issue>'
has   "GitHub removes from the named epic" "$gh_sec" 'gh issue edit <epic> --remove-sub-issue <issue>'
lacks "GitHub never drops an unnamed parent" "$gh_sec" 'gh issue edit <issue> --remove-parent'
has   "GitHub reads the parent"           "$gh_sec" '.parent.url'
has   "GitHub reads progress"             "$gh_sec" 'subIssuesSummary'
has   "GitHub shows the reported total"   "$gh_sec" 'totalCount'

has   "Forgejo sources the filters"  "$fj_sec" 'scripts/lib/epic-body.sh'
for f in epic_body_children epic_body_add epic_body_remove; do has "Forgejo uses $f" "$fj_sec" "$f"; done
has   "Forgejo PATCHes a JSON file"  "$fj_sec" '-X PATCH "repos/$repo/issues/<epic>" -d @'
has   "Forgejo guards the read"      "$fj_sec" 'could not read epic'
has   "Forgejo scans closed epics too" "$fj_sec" 'state=all'
lacks "Forgejo has no native sub-issues" "$fj_sec" '--add-sub-issue'

has   "Azure DevOps is not supported" "$az_sec" 'not supported'
lacks "Azure DevOps writes nothing"   "$az_sec" 'az boards'
```

  The two `lacks … '--label…'` patterns are literal: put `--` handling in the helper only if you switch it to `grep`.

- [ ] **Step 2: Run it and see it fail.** `bash tests/run-epic-doc-tests.sh` → fails, no `commands/epic.md`.

- [ ] **Step 3: Write the frame and the GitHub section of `commands/epic.md`.** Front matter: `description: List, show, create epics and manage their child issues — list | show <epic> | new <title> | add <issue> to <epic> | remove <issue> from <epic>`, plus the matching `argument-hint`. Then the detect-forge block, verb parsing, the "report from a read-back" rule, `$ARGUMENTS` in the GitHub and Forgejo sections, a "No forge context" subsection each, and the closing "update this command for the future" note, all as in `commands/milestone.md`. State in one line what an epic is and link `docs/glossary.md`. GitHub calls:

```bash
# list: print the row count and the limit too; 100 rows means the list may be cut
gh issue list --label epic --state open --limit 100 --json number,title,subIssuesSummary \
  --jq '.[] | [.number, .title, "\(.subIssuesSummary.completed)/\(.subIssuesSummary.total)"] | @tsv'

# show, and the label check for add/remove. First line: is it an epic, and the reported total
gh issue view <epic> --json number,title,url,labels,subIssues \
  --jq '([.url, ([.labels[].name] | any(. == "epic")), .subIssues.totalCount] | @tsv),
        (.subIssues.nodes[] | [.number, .state, .title, .url] | @tsv)'

# new
gh label create epic --color 8B5CF6 --description "Tracking epic — has child issues" 2>/dev/null || true
gh api "repos/$repo/milestones?state=open&per_page=100" --jq '.[] | select(.title == "backlog") | .title'
gh issue create --title "[epic] <title>" --label epic --body "<body>" --milestone backlog
gh issue view <number> --json number,title,url,labels,milestone

# add / remove: the child's state before, and the same call as the read-back after
gh issue view <issue> --json number,url,labels,parent \
  --jq '[.url, ([.labels[].name] | any(. == "epic")), (.parent.url // "-")] | @tsv'
gh issue edit <epic> --add-sub-issue <issue>
gh issue edit <epic> --remove-sub-issue <issue>
```

  Prose the section must carry:
  - `new`: omit `--milestone` when there is no `backlog`, say so, and point at `/milestone new backlog`. The body is a one-line scope statement taken from my words, nothing invented. Never `needs-enrichment`: an epic must not enter the enrich lane.
  - `add` stops without writing if the target lacks the `epic` label, the child is the epic itself, the child carries `epic`, the child's `url` contains `/pull/`, or its parent URL is another issue (report that URL). Parent is already this epic → say so and stop.
  - `remove` stops unless the child's parent URL is the named epic's URL. Never use the parent-dropping flag on the child: it removes whichever parent is there.
  - Any failed read stops the verb before a write.
  - Print `shown/total` in `show`; a difference means the read was cut.
  - `unknown flag` or `Unknown JSON field` means `gh` is too old: say to upgrade it (works with 2.103.3) and stop.

- [ ] **Step 4: Write the Forgejo section.** Resolve `$repo` as in `commands/milestone.md` and source `epic-body.sh`. Use this read and write pattern for every body change; membership and state rules go in the prose:

```bash
tmp=$(mktemp -d)
# guarded read: valid JSON, the right issue, and it carries the label. A null or empty body is fine.
tea api --login git-home "repos/$repo/issues/<epic>" > "$tmp/epic.json"
python3 -c '
import json, sys
i = json.load(open(sys.argv[1], encoding="utf-8"))
assert i["number"] == int(sys.argv[2])
assert "epic" in [l["name"] for l in i.get("labels") or []], "not labelled epic"
open(sys.argv[3], "w", encoding="utf-8", newline="").write(i.get("body") or "")
' "$tmp/epic.json" <epic> "$tmp/body.md" || { echo "could not read epic <epic> — nothing written" >&2; exit 1; }

epic_body_add <issue> < "$tmp/body.md" > "$tmp/new.md" || exit 1     # or epic_body_remove
python3 -c '
import json, sys
body = open(sys.argv[1], encoding="utf-8", newline="").read()
json.dump({"body": body}, open(sys.argv[2], "w", encoding="utf-8"))
' "$tmp/new.md" "$tmp/patch.json" || exit 1
tea api --login git-home -X PATCH "repos/$repo/issues/<epic>" -d @"$tmp/patch.json" > /dev/null
# read back: repeat the guarded read, then
epic_body_children < "$tmp/body.md"
rm -rf "$tmp"
```

  Prose and calls the section must carry:
  - `list`: page through `repos/$repo/issues?state=open&type=issues&limit=50&page=<p>` until an empty page and keep issues labelled `epic` client-side, the same idiom as `commands/parked.md:269`. For each epic, get its children with `epic_body_children` and read each child's live state.
  - Membership comes from the checklist, state from the child issue. Never count ticked boxes. A child that cannot be read is shown as `unknown`, not as open or closed.
  - `show`: number, state and title per child, plus `done/total`.
  - `new`: `tea labels create --login git-home --name epic --color "#8B5CF6" --description "Tracking epic — has child issues"` (tolerate "already exists"), then `tea issues create --login git-home --title "[epic] <title>" --description "<body>" --labels epic`, with `-m backlog` only if that milestone exists. The body ends with an empty `## Children` section. Read back.
  - `add`: the same refusals as GitHub. A pull request is an issue whose `pull_request` field is set. There is no parent pointer, so first scan every issue labelled `epic` with `state=all`, all pages, running `epic_body_children` on each body. Found in another epic → name it and stop. Any page that fails to parse → stop without writing.
  - `remove`: stop unless `epic_body_children` lists the issue.
  - The body is re-read right before the change; two sessions editing the same epic at the same moment can still overwrite each other.
  - Say plainly that this section was written without a live Forgejo run, and to fix it here if a call behaves differently.

- [ ] **Step 5: Write the Azure DevOps and Unknown host sections.** Azure DevOps: `/epic` is not supported there; use the native **Epic** work item type with parent links where the process template has one; stop. Unknown host: copy the paragraph from `commands/milestone.md:614-618`.

- [ ] **Step 6: Run the tests.** `bash tests/run-epic-doc-tests.sh` → all pass; `shellcheck -x -e SC1091 tests/run-epic-doc-tests.sh` → clean (the literal `$repo` assertion needs an inline `# shellcheck disable=SC2016` with a reason).

- [ ] **Step 7: Commit** `feat(commands): add /epic to manage epics`

### Task 3: Keep epics out of the enrich lane

**Files:** `scripts/issue-intake.sh`, `tests/run-issue-intake-tests.sh`, `docs/CONSUMER-SETUP.md`

**Interfaces:**
- Produces: `intake_decision` prints `skip pipeline label epic` for an issue carrying `epic`.

- [ ] **Step 1: Write the failing test.** In `tests/run-issue-intake-tests.sh:58` add `epic` to the loop list: `for l in enrichment-ongoing needs-human parked roadmap pipeline-paused epic; do`.
- [ ] **Step 2: Run it.** `bash tests/run-issue-intake-tests.sh` → `epic blocks intake` fails with actual `label`.
- [ ] **Step 3: Implement.** Add `"epic"` to `def blocking` in `intake_decision`, and one sentence to the comment above it: an epic is a tracker with no work of its own, so enriching and dispatching it would implement its children in one run.
- [ ] **Step 4: Update the doc.** In `docs/CONSUMER-SETUP.md` §3c, add `epic` to the list of labels that stop the stamp.
- [ ] **Step 5: Run the tests.** `bash tests/run-issue-intake-tests.sh` → all pass, including the existing "a category label does not block it" case.
- [ ] **Step 6: Commit** `fix(intake): do not stamp epics needs-enrichment`

### Task 4: Document `/epic`

**Files:** `commands/README.md`, `docs/COMMAND-CHEATSHEET.md`, `docs/glossary.md`, `docs/GETTING-STARTED.md`, `README.md`, `tests/run-epic-doc-tests.sh`

**Interfaces:**
- Consumes: the verbs from Task 2.

- [ ] **Step 1: Write the failing test.** Append to `tests/run-epic-doc-tests.sh`, before the summary:

```bash
section "docs mention /epic"
for doc in commands/README.md docs/COMMAND-CHEATSHEET.md docs/glossary.md docs/GETTING-STARTED.md README.md; do
  has "$doc" "$(<"$ROOT/$doc")" '/epic'
done
lacks "the glossary no longer denies gh sub-issue support" "$(<"$ROOT/docs/glossary.md")" 'has no first-class'
```

- [ ] **Step 2: Run it.** `bash tests/run-epic-doc-tests.sh` → the new assertions fail.
- [ ] **Step 3: Edit the docs.**
  - `commands/README.md`: add `/epic` after `/milestone` in the forge-agnostic list.
  - `docs/COMMAND-CHEATSHEET.md`: one bullet under "Variants worth knowing": `/epic` groups issues by scope, `/milestone` by date; an epic itself is never enriched or dispatched.
  - `docs/glossary.md` `## Epic`: replace the "`gh` CLI has no first-class sub-issue command" clause with: `gh issue edit` has `--add-sub-issue`, `--remove-sub-issue` and `--parent` (checked on 2.103.3; 2.92.0 did not have them). Add that `/epic` uses native sub-issues on GitHub and the checklist, under `## Children`, on Forgejo.
  - `docs/GETTING-STARTED.md`: add `/epic` to the Forgejo row of the table (line 167) only, not to the Azure DevOps list at line 128.
  - `README.md:164`: add `/epic` to the command list in the diagram, keeping its alignment.
- [ ] **Step 4: Run the full suite.** `just lint` and `just test` → all pass.
- [ ] **Step 5: Commit** `docs(commands): document /epic`
