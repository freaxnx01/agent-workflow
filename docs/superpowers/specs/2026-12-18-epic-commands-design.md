# `/epic` — slash command to manage epics (#179)

Status: **approved for planning** (2026-12-22). First written by a headless
`/enrich` run on 2026-12-18, which stopped on the Forgejo mapping (A3). The
operator settled A3 on 2026-12-22: a checklist tracker issue. This revision also
corrects the GitHub mechanics (`gh` has native sub-issue flags now) and adds the
intake exclusion the first version missed.

## Intent

`docs/glossary.md` separates three axes: an **epic** is *what work, what scope*, a
**milestone** is *when does this ship*, a **label** only marks. #172 gave the
milestone axis `/milestone`; epics were explicitly out of scope there. This adds
the epic axis so an operator can create an epic, attach issues to it, and see its
progress without leaving Claude Code.

## Goals

- Create an epic tracker issue.
- Attach an existing issue to an epic, and detach it again.
- List open epics with child progress (`done/total`).
- Show one epic with its children and their state.
- Report every write from a read-back, never from an exit code (same rule as
  `/milestone`, `commands/milestone.md:41-45`).

## Non-goals

- Converting the existing checklist epics (#2, #3, #4, all closed).
- Nested epics. `add` refuses an epic as a child.
- Children from another repository.
- Closing an epic, or ticking its checkboxes, when its children close.
- Any change to `/enrich`, `/queue` or the autopilot driver. The one pipeline
  change is the intake exclusion below.
- Azure DevOps (see below).

## Anti-goals

- An epic must never be picked up by enrichment or dispatch.
- No silent re-parenting: attaching an issue that already has a parent stops and
  reports the current parent.
- No fuzzy matching of epic names. An epic is addressed by issue number.
- A failed read must never turn into a write that loses body text.

## Approaches considered

### GitHub

1. **Native sub-issues + `epic` label** *(chosen)*. GitHub keeps the relation and
   the progress count itself.
2. **Checklist tracker.** What #2–#4 used. Rejected on GitHub: bookkeeping is
   manual (`docs/glossary.md:41-43`).
3. **Label only** (`epic:<name>` on each child). Rejected: a label is not a
   grouping mechanism (`docs/glossary.md:60-63`).

### GitHub mechanics

1. **Native `gh` flags** *(chosen)*: `gh issue edit --add-sub-issue` /
   `--remove-sub-issue`, and the JSON fields `parent`, `subIssues`,
   `subIssuesSummary`. Present in `gh` 2.103.3 (checked 2026-12-22).
2. **`gh api` REST calls**, as the 2026-12-18 draft planned. Rejected: they take
   the child's numeric REST id, not its issue number, and need a typed field.
   More to get wrong, for no gain. `docs/glossary.md:48-51` still says `gh` has
   no sub-issue support (checked on 2.92.0); this issue corrects it.

### Forgejo (operator decision, 2026-12-22)

1. **Checklist tracker issue labelled `epic`** *(chosen)*. `add` / `remove`
   rewrite its body. The same model applies on any forge without native
   sub-issues.
2. **Issue dependencies.** Rejected: they mean *blocks*, not *contains*.

## Design

### Shape

One forge-detecting command file, `commands/epic.md`, with `## GitHub`,
`## Forgejo`, `## Azure DevOps` and `## Unknown host` sections, like
`commands/milestone.md`. No `/gh:epic` / `/fj:epic` split.

### Verbs

Anything else prints the usage block and stops. No argument → `list`.

```text
/epic list
/epic show <epic>
/epic new <title>
/epic add <issue> to <epic>
/epic remove <issue> from <epic>
```

### Rules on both forges

- An epic is an issue labelled `epic`, titled `[epic] <title>`. `show`, `add` and
  `remove` refuse a target without the label.
- `add` refuses, writing nothing, when the child: is the epic itself, carries the
  `epic` label, is a pull request, or already has another parent. The refusal
  names the current parent. A child already in *this* epic is reported as such,
  and nothing is written.
- `remove` first confirms that the issue is a child of the named epic.
- `list` and `show` print the reported total next to the number shown, so a
  truncated read is visible.
- `new` creates the `epic` label if missing (`8B5CF6`, "Tracking epic — has child
  issues", the values this repo already uses). It never applies
  `needs-enrichment`. It puts the epic in the `backlog` milestone when that exists,
  because every open issue has a milestone; it never creates `backlog`.

### GitHub mechanics

- **list**: `gh issue list --label epic --state open --json
  number,title,subIssuesSummary` → `#n title completed/total`.
- **show**: `gh issue view <epic> --json number,title,labels,subIssues`; children
  are `.subIssues.nodes[]` (`number`, `title`, `state`, `url`), the total is
  `.subIssues.totalCount`.
- **add**: read `parent` from the child, compare by `url` (a parent can live in
  another repo), then `gh issue edit <epic> --add-sub-issue <issue>`; read back
  `parent.url`.
- **remove**: `gh issue edit <epic> --remove-sub-issue <issue>`, not
  `--remove-parent`, which drops whichever parent is there. Read back `parent`.
- A `gh` that rejects these flags or fields is too old: say to upgrade `gh` and
  stop. No second code path.

### Forgejo mechanics

- Children are `- [ ] #N` lines under one `## Children` heading in the epic body.
  Only that section is ever read or changed; checklists elsewhere stay untouched.
- **Membership** comes from the checklist. **State** comes from the child issue,
  read live. A ticked box is never counted as progress.
- The text handling lives in `scripts/lib/epic-body.sh`: three stdin→stdout
  filters (list, add, remove), pure and fixture-tested, like
  `scripts/lib/enrich-body.sh`. `setup/link-commands.sh` installs every file in
  `scripts/lib/` already.
- **add** has no parent pointer to ask, so it scans the bodies of all issues
  labelled `epic`, open and closed, paging until an empty page. If any read
  fails, it refuses to write.
- **Body writes** re-read the epic right before the change, check that the JSON
  parsed and its `number` matches, build the PATCH payload as JSON with Python,
  and send it with `tea api -X PATCH … -d @file`. An empty body is legitimate; an
  unparsed response is not. Then read back.
- Not run live: the machine this was planned on has no `git-home` login. The
  section says so, as `commands/milestone.md:457-462` does.

### Azure DevOps

Out of scope: the section says `/epic` is not supported there, points at the
native **Epic** work item type, and stops. Not every process template offers one.

### Intake exclusion

`scripts/issue-intake.sh` stamps `needs-enrichment` on issues opened by a trusted
author, and that label is the entry ticket to the autopilot lane. `/epic new` runs
as that author, so in any repo with the intake stub a new epic would be enriched
and dispatched. `epic` joins the script's `blocking` list. No workflow file
changes.

## Tests

- `tests/run-epic-body-tests.sh`: the three filters.
- `tests/run-epic-doc-tests.sh`: contract of `commands/epic.md`.
- `tests/run-issue-intake-tests.sh`: `epic` blocks intake.

`tests/run-all.sh` discovers the new runners by name.

## Docs

`commands/README.md`, `docs/COMMAND-CHEATSHEET.md`, `docs/glossary.md`,
`docs/CONSUMER-SETUP.md`, `docs/GETTING-STARTED.md` and the command list in
`README.md`. `docs/generated/` is regenerated by CI.

## Left to the builder

Exact rendering of `list` / `show`, the `new` body text, error wording.
