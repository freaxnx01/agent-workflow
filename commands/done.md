---
description: Recently implemented (closed) issues — optionally scoped to one milestone
argument-hint: "[<milestone> | --milestone <name> | pick]"
---

Detect the forge, then run the matching section below.

```bash
source "$HOME/.claude/scripts/lib/detect-forge.sh"
detect_forge
```

## Argument — optional milestone scope

The argument is **optional** and chooses which issues to list:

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

Resolving `<name>`:

- An exact title match wins outright.
- Otherwise match milestones whose title *contains* the argument,
  case-insensitively. Exactly one match → use it, and **say which title you
  resolved to** so a surprising match is visible. Zero matches, or more than
  one → print the milestones and ask which, i.e. fall into `pick`.
- **Never** fall back to "all issues" when a name was given but did not
  resolve, and **never** create a milestone. Ask instead.

**Here the lookup covers open *and closed* milestones**, unlike `/issues`,
`/triage` and `/queue`. This command answers "what did that batch ship?", and a
batch that shipped is usually a milestone someone has since closed — looking at
open ones only would fail to resolve exactly the names this is asked for.

**A scoped run drops the recency limits.** Unscoped, each section fetches the
last 30 rows or 30 days, which is the right answer for "what shipped lately". A
milestone is itself the limit, and one finished months ago falls entirely
outside those windows — the scoped forms below raise or remove them.

Whenever a milestone **is** in scope, say which one you scoped to.

My arguments:
$ARGUMENTS

## GitHub

List recently implemented issues — closed issues, most recently closed first:

`gh issue list --state closed --limit 30 --json number,title,closedAt,labels,stateReason --jq 'sort_by(.closedAt) | reverse'`

Prefer issues closed as **completed** (`stateReason` = `COMPLETED`); list any that
were closed **not planned** separately at the end. Compact table: number, title,
when closed (relative), labels. Concise.

### Scoped to a milestone

Resolve the name first — `state=all`, so a closed milestone resolves too:

```bash
repo=$(gh repo view --json nameWithOwner -q .nameWithOwner)
gh api "repos/$repo/milestones?state=all&per_page=100" \
  --jq 'sort_by(.due_on // "9999") | .[] | [.title, (.due_on // "-"), .state, .closed_issues] | @tsv'
```

Then the same command with the milestone and a raised cap:

```bash
gh issue list --state closed --limit 100 \
  --milestone "<resolved title>" \
  --json number,title,closedAt,labels,stateReason --jq 'sort_by(.closedAt) | reverse'
```

`--milestone` filters **server-side**, so this is still one request. If 100 rows
come back, say the list may be incomplete rather than implying it is the whole
milestone.

## Forgejo

List recently implemented issues in the current Forgejo repo — closed issues, most
recently closed first.

### Forgejo access

Target the homelab Forgejo (`git.home.freaxnx01.ch`) via **`tea`** (login
`git-home`). `tea issues list --state closed` works from inside the clone:

```bash
tea issues list --login git-home --state closed --fields index,title,updated,labels 2>/dev/null
```

For precise "closed at" ordering, query the API and sort by `closed_at`:

```bash
url=$(git remote get-url origin); url=${url%.git}
repo=$(echo "$url" | sed -E 's#.*[:/]([^/]+/[^/]+)$#\1#')
limit=30   # 100 when scoped — see below
tea api --login git-home "repos/$repo/issues?state=closed&type=issues&limit=$limit&sort=updated&order=desc" \
  | python3 -c '
import sys,json
want = ""                             # <- resolved milestone title when scoped, else ""
rows=[i for i in json.load(sys.stdin)]
if want:
    print("fetched=%d" % len(rows), file=sys.stderr)
    rows=[i for i in rows if ((i.get("milestone") or {}).get("title") or "") == want]
rows.sort(key=lambda i:i.get("closed_at") or "", reverse=True)
for i in rows:
    labels=[l["name"] for l in i.get("labels") or []]
    print(i["number"],"|",i["title"],"|",i.get("closed_at"),"|",",".join(labels) or "-")'
```

> **Forgejo has no `stateReason`** (no GitHub-style "completed" vs "not planned"
> distinction) — a closed issue is just closed. So, unlike `/done`, this can't
> split completed from not-planned. If you need that signal, infer it from labels
> (e.g. a `wontfix`/`duplicate` label) and list those separately.

Compact table: number, title, when closed (relative), labels. Concise.

### Scoped to a milestone

Resolve the name first — `state=all`, so a closed milestone resolves too:

```bash
tea api --login git-home "repos/$repo/milestones?state=all&limit=50" | python3 -c '
import sys, json
for m in sorted(json.load(sys.stdin), key=lambda x: x.get("due_on") or "9999"):
    print(m["title"], m.get("due_on") or "-", m.get("state", "?"), sep="\t")'
```

Then set `want` to the resolved **title** and `limit` to `100` in the API fence
above, and use **only that fence** — not `tea issues list`, which cannot filter
by milestone at all.

The filter is **client-side**, after the fetch, so the only honest truncation
signal is how many rows the server returned *before* it ran: that is what
`fetched=` prints to stderr. If `fetched` reached the page size, say the list may
be incomplete — and note a server may cap `limit` below the 100 asked for, so
compare against `fetched`, not against 100.

## Azure DevOps

Recently **completed** work items.

```bash
source "$HOME/.claude/scripts/lib/detect-forge.sh"
source "$HOME/.claude/scripts/lib/azdo.sh"
resolve_azdo_context || { echo "not an Azure DevOps remote"; exit 1; }
```

Closed is `State IN (closed states)` — the inverse of every other query here — and
the state list is **derived**, never written out, because it is template-specific:
a Basic project has `Done`, an Agile-derived one does not.

```bash
recency=$'\n  AND [System.ChangedDate] >= @today - 30'   # "" when scoped
iteration=""   # the resolved iteration path when scoped — see below
rc=0; ids=$(azdo_wiql "SELECT [System.Id] FROM WorkItems
WHERE [System.TeamProject] = @project
  AND [System.AreaPath] UNDER '$AZDO_PROJECT\\$AZDO_REPO'
  AND [System.State] IN ($(azdo_closed_states))$recency$(azdo_iteration_clause "$iteration")
ORDER BY [System.ChangedDate] DESC" | tr '\n' ',' | sed 's/,$//') || rc=$?
```

Capture `azdo_wiql`'s status; never call it bare. Sourcing `azdo.sh` applies
`set -e`, and the function returns **2** when the Area Path does not exist
(`TF51011`) — a different answer from "nothing matched", which must not be
reported as one.

`@today - 30` is valid WIQL and is the recency window; adjust the number rather
than filtering in the shell. There is no "closed at" field to sort on —
`System.ChangedDate` is the closest, and it moves on any edit, so treat the
ordering as approximate and say so if it matters.

**A scoped run sets `recency=""`.** The iteration is itself the limit, and a
sprint that finished in March has changed nothing in the last 30 days — keeping
the window would report a completed milestone as empty. Both pieces are shell
variables rather than query text precisely so that an unscoped run sends exactly
the query it always did.

### The milestone argument maps to Iteration Path

A milestone on this forge is an **iteration** (ADR-012). Resolve the name
**before** the query above — it reads `iteration`.

```bash
azdo_iteration_dates     # <System.IterationPath><TAB><finish date>, parents first
```

- Match the name against an iteration's **last path segment** or its **full
  path**, case-insensitively, exact before substring. Two iterations sharing a
  last segment are **ambiguous** — print the list and ask, as for a name that
  matches nothing. Never fall back to every work item.
- **`backlog` means the project root**, i.e. the row whose path is just the
  project name, unless an iteration is genuinely *named* `backlog`. Say which
  you used. The root is filtered with `=`, not `UNDER`, because every work item
  in the project is UNDER the root.
- The second column is the **finish date**; `9999-12-31` means there is none.
  Here it is also the most useful column to pick from: a finished batch is a
  past finish date.

Set `iteration` to the full path from column one. Iterations **nest**, and a
listing node's own `path` is not what a work item stores — `azdo_iteration_dates`
handles both; see `commands/issues.md` step 5.

Resolve fields with `azdo_fields "$ids"` and show id, title, state and iteration.

## Unknown host

Report the detected host and that it matched no authed GitHub or Forgejo login
and none of the Azure DevOps host forms; point at `gh auth login` /
`tea login add` / `az devops login`. Don't guess a forge.
