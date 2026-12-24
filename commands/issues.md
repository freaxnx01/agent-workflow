---
description: List open issues that are not WIP (no open PR), not parked, and not roadmap, newest first — optionally scoped to one milestone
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
- Otherwise match open milestones whose title *contains* the argument,
  case-insensitively. Exactly one match → use it, and **say which title you
  resolved to** so a surprising match is visible. Zero matches, or more than
  one → print the open milestones and ask which, i.e. fall into `pick`.
- **Never** fall back to "all issues" when a name was given but did not
  resolve, and **never** create a milestone. Ask instead.

> Substring resolution here does **not** contradict `/milestone`'s "no fuzzy
> matching" rule. That rule protects *writes* — assigning or creating against a
> wrongly resolved name corrupts data. `/issues` only reads, an ambiguous argument
> never resolves silently, and every row prints its milestone, so a wrong guess
> is visible immediately rather than persisted.

**On GitHub the lookup is doubly unavoidable here.** Every forge needs it to
catch a typo (see above). `/issues` additionally *cannot* filter without it: it
runs a GraphQL query (it needs the timeline to drop WIP issues) and GraphQL
filters by milestone **number**, not title. There is no path from a user-typed
title to a `milestoneNumber` without listing the milestones first.

Whenever a milestone **is** in scope, say which one you scoped to.

## GitHub

List open issues in the current repo that are **not work-in-progress** — i.e. have no **open** PR — **not parked** (no `parked` label), and **not roadmap** (no `roadmap` label) — **newest first**. Issues whose only linked PR is already merged still count as not-WIP and are shown. Parked issues are deliberately deferred; list them with `/parked`. Roadmap issues are planned for a future milestone rather than current work; list them with `/roadmap`.

For `pick`, or to resolve any `<name>` (see above — required for an exact title
too), list the open milestones first. The **number** in the first column is what
the query below filters on:

```bash
repo=$(gh repo view --json nameWithOwner -q .nameWithOwner)
gh api "repos/$repo/milestones?state=open&per_page=100" \
  --jq 'sort_by(.due_on // "9999") | .[] | [.number, .title, (.due_on // "-"), .open_issues] | @tsv'
```

`gh issue list` can't see PR links, so query the timeline via GraphQL and drop any issue that has an open linked PR (a `Closes #`/cross-reference or a development-linked PR still in flight), then drop any issue carrying the `parked` label, then any carrying the `roadmap` label — matched with an optional leading emoji, so `🧊 parked` counts (#579).

Add `-f ms=<number>` when a milestone is in scope; **omit the flag entirely** when
it is not (see the trap below — an empty value is not the same as no value):

```bash
gh api graphql \
  -f owner="$(gh repo view --json owner -q .owner.login)" \
  -f name="$(gh repo view --json name -q .name)" \
  -f ms="<resolved milestone number>" \
  -f query='
query($owner:String!,$name:String!,$ms:String){
  repository(owner:$owner,name:$name){
    issues(states:OPEN, first:100, filterBy:{milestoneNumber:$ms}, orderBy:{field:CREATED_AT, direction:DESC}){
      totalCount
      nodes{
        number title createdAt
        author{login}
        milestone{title dueOn}
        labels(first:20){nodes{name}}
        timelineItems(itemTypes:[CROSS_REFERENCED_EVENT,CONNECTED_EVENT], first:50){
          nodes{
            ... on CrossReferencedEvent{source{... on PullRequest{state}}}
            ... on ConnectedEvent{subject{... on PullRequest{state}}}
          }
        }
      }
    }
  }
}' \
  --jq '.data.repository.issues
    | "prefilter_total=\(.totalCount) fetched=\(.nodes | length)",
      (.nodes
        | map(select([.timelineItems.nodes[] | (.source // .subject) | .state] | map(select(. == "OPEN")) | length == 0))
        | map(select([.labels.nodes[].name] | any(test("^([^\\sA-Za-z0-9]+\\s*)?parked$")) | not))
        | map(select([.labels.nodes[].name] | any(test("^([^\\sA-Za-z0-9]+\\s*)?roadmap$")) | not))
        | .[] | {number, title, milestone: (.milestone.title // "-"), due: ((.milestone.dueOn // "-") | .[0:10]), labels: [.labels.nodes[].name], age: .createdAt, author: .author.login})'
```

`filterBy` filters **server-side**, so the call stays one request and the `first:100`
cap applies to the scoped set — do not fetch everything and discard non-matching
milestones in jq instead.

Three traps, all verified live against a repo with two open milestones:

- **`-f ms=` with an empty value returns zero issues, not all of them.** A null
  `$ms` (flag omitted) returns the full unscoped set — identical to having no
  `filterBy` at all — but an empty *string* silently matches nothing. So an unset
  shell variable interpolated into the flag produces a confident "no issues"
  rather than an error. Omit the flag; never pass it empty.
- **`filterBy:{milestone:}` is not an alias for the number.** For the same value
  that `milestoneNumber:"7"` returned 7 issues for, the older `milestone:` field
  returned **0**. Use `milestoneNumber:` only.
- **The due date is `.milestone.dueOn`** (camelCase), unlike Forgejo's `due_on`,
  and it is **null** for a milestone with no due date — hence the `// "-"`. Labels
  here are `.labels.nodes[].name` (the GraphQL shape), **not** `[.labels[].name]`,
  which is what `gh issue list --json labels` yields in `/triage`.

**Truncation guard:** `prefilter_total` is the server-side count *before* jq drops
WIP/parked/roadmap, so the visible count is twice-removed from it. A gap between
the two is normal. But if `fetched` is 100, say the list may be incomplete rather
than implying it is the whole set.

Show a compact table — number, title, **milestone + due date**, labels, age (relative), author. Render an issue with no milestone as `no milestone` rather than a blank column. No preamble. If there are none, just say so — and when a milestone was in scope, say which one, so "none" doesn't read as "nothing anywhere".

My arguments:
$ARGUMENTS

## Forgejo

List open issues in the current Forgejo repo that are **not work-in-progress** —
i.e. have no **open** linked PR — **not parked** (no `parked` label), and **not
roadmap** (no `roadmap` label) — **newest first**. Issues whose only linked PR is
already merged/closed still count as not-WIP and are shown. Parked issues are
deliberately deferred; list them with `/parked`. Roadmap issues are planned for
a future milestone rather than current work; list them with `/roadmap`.

### Forgejo access

Target the homelab Forgejo (`git.home.freaxnx01.ch`) via **`tea`** (login
`git-home`). Prefer `tea` subcommands; use `tea api [-X METHOD] [-f k=v | -d JSON]
<path>` for anything tea lacks. The repo resolves from the cwd git remote — pass
`--repo owner/name` when outside a clone. Forgejo has **no GraphQL**, so PR↔issue
links are derived from REST.

Resolve `owner/name` from the clone's remote (needed for `tea api` paths):

```bash
url=$(git remote get-url origin); url=${url%.git}
repo=$(echo "$url" | sed -E 's#.*[:/]([^/]+/[^/]+)$#\1#')   # e.g. freax/hello-forgejo
```

> `tea` infers the repo from the cwd for its subcommands, but `tea api` needs the
> explicit path above. Note `tea issues create` uses `--description`/`-d` (not
> `--body`); comments are `tea comment <index> "body"`.

For `pick`, or to resolve an ambiguous `<name>`, list the open milestones first —
here the **title** is what the check below compares, so no number is needed:

```bash
tea api --login git-home "repos/$repo/milestones?state=open&limit=50" | python3 -c '
import sys, json
for m in sorted(json.load(sys.stdin), key=lambda x: x.get("due_on") or "9999"):
    print(m["title"], m.get("due_on") or "-", m.get("open_issues", 0), sep="\t")'
```

### Approach

`tea issues list` can't tell you which issues have an open PR. Forgejo has no
GraphQL timeline, so derive WIP from the open PRs themselves: an issue is WIP if an
**open** PR closes it (`closes/fixes/resolves #N` in the PR title or body, or a
same-named `issue-N-*` branch). Then drop parked and roadmap issues, and any issue
outside the scoped milestone.

Set `want` in the second snippet below to the resolved milestone **title** when a
milestone is in scope; **leave it the empty string** when none is — an empty
`want` is what makes the check a no-op:

```bash
# repo resolved as above
# 1) issue numbers referenced by OPEN pull requests
tea api --login git-home "repos/$repo/pulls?state=open&limit=50&type=pulls" \
  | python3 -c '
import sys,json,re
prs=json.load(sys.stdin)
wip=set()
pat=re.compile(r"\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+#(\d+)", re.I)
for p in prs:
    for n in pat.findall((p.get("title") or "")+" "+(p.get("body") or "")): wip.add(int(n))
    m=re.match(r"issue-(\d+)", p.get("head",{}).get("ref","") or "")
    if m: wip.add(int(m.group(1)))
print(" ".join(map(str,sorted(wip))))' > /tmp/fj_wip.txt
# 2) open issues, newest first, minus WIP, minus parked, minus roadmap
tea api --login git-home "repos/$repo/issues?state=open&type=issues&limit=100&sort=created&order=desc" \
  | python3 -c '
import sys,json,re
want = ""                             # <- resolved milestone title when scoped, else ""
wip=set(int(x) for x in open("/tmp/fj_wip.txt").read().split())
for i in json.load(sys.stdin):
    labels=[l["name"] for l in i.get("labels") or []]
    if i["number"] in wip: continue
    if any(re.fullmatch(r"(?:[^\sA-Za-z0-9]+\s*)?(?:parked|roadmap)", n) for n in labels): continue
    m=i.get("milestone") or {}
    if want and (m.get("title") or "") != want: continue
    print(i["number"], "|", i["title"], "|", m.get("title") or "-", "|",
          (m.get("due_on") or "-")[:10], "|", ",".join(labels) or "-", "|",
          i["created_at"], "|", (i.get("user") or {}).get("login","?"))'
```

The Forgejo issues API also accepts a `&milestones=<name>` query parameter,
which would filter server-side like GitHub's `filterBy`. It is **not used here
because it has never been verified against a live `tea`** — switch to it once
someone confirms it, and delete the client-side check.

Forgejo spells the due date `due_on` (snake_case), unlike GitHub's `dueOn`. The
`limit=100` caps the fetch *before* the skips, so if 100 came back pre-filter, say
the list may be incomplete.

Show a compact table — number, title, **milestone + due date**, labels, age (relative), author. Render an issue with no milestone as `no milestone` rather than a blank column. No preamble. If there are none, just say so — and when a milestone was in scope, say which one, so "none" doesn't read as "nothing anywhere".

My arguments:
$ARGUMENTS

### Forgejo blockers

If you hit a blocker (repo not resolvable, `tea` login missing, PR-link regex
misses a convention this repo uses), find a fix and update this command for the
future.

## Azure DevOps

List open **work items** in the current project that are **not work-in-progress** —
i.e. have no **active** pull request linked — **not parked** (no `parked` tag),
and **not roadmap** (no `roadmap` tag) — **newest first**. Work items whose only
linked PR is already `completed`/`abandoned` still count as not-WIP and are shown.

### Two structural differences to hold on to

Neither has an equivalent on GitHub or Forgejo, and both change the query shape:

1. **Work items are project-scoped, not repo-scoped.** A repo does not own work
   items, so "this repo's issues" has to be *chosen* rather than read off the
   remote. This command scopes by **Area Path** matching the repo name (see the
   guard below — a *missing* area errors with `TF51011`, while a *present* area
   that simply holds nothing returns an empty set; the two are different answers).
2. **There is no `az boards work-item list`.** The verbs are `create`, `delete`,
   `show`, `update` only. Every listing goes through **WIQL** — and, since
   `az boards query` returns nothing at all (see step 2), via
   `az devops invoke --area wit --resource wiql`, which then needs a second
   `workitemsbatch` call to turn the ids it returns into fields.

### Azure DevOps access

Needs `az` with the **`azure-devops` extension** (`az extension add --name
azure-devops`). Authenticate by exporting a PAT as `AZURE_DEVOPS_EXT_PAT` —
prefer an `.envrc` that direnv already allows over an interactive `az devops
login`, and remember the agent shell does not fire direnv hooks, so reach it with
`direnv exec <dir> …`. If neither a PAT nor a login is present, say so and point
at the PAT env var; **don't** fall through to a bare `az` call whose auth prompt
would hang.

`az devops invoke` is the arbitrary-REST escape hatch here, the counterpart of
`gh api` and `tea api`. Its own help warns the response shape is not fixed, so
always pass `--output json` and parse defensively.

Resolve org/project/repo from the remote with the shared helper — it handles the
`dev.azure.com` https form, the `<org>@` variant, the scp-style and `ssh://`
`v3/` forms, and legacy `<org>.visualstudio.com`:

```bash
source "$HOME/.claude/scripts/lib/detect-forge.sh"
source "$HOME/.claude/scripts/lib/azdo.sh"
resolve_azdo_context || { echo "not an Azure DevOps remote"; exit 1; }
org_url="https://dev.azure.com/$AZDO_ORG"
# Legacy remotes: if the remote host ends in .visualstudio.com and the call above
# 404s, retry with org_url="https://$AZDO_ORG.visualstudio.com".
echo "$AZDO_ORG / $AZDO_PROJECT / $AZDO_REPO"
```

> These are shell **variables**, deliberately, not a space-separated echo like
> `detect_forge`'s: an ADO project name may legitimately contain spaces. Quote
> every use of `"$AZDO_PROJECT"`.

### Step 1 — read the states and types from the project, don't assume them

**Do not hardcode a list of closed states.** State names are set by the project's
process template, so any fixed list is wrong somewhere: Basic is `To Do / Doing /
Done`, Agile is `New / Active / Resolved / Closed`, Scrum is `New / Approved /
Committed / Done / Removed`. Read the project's own metadata instead and use each
state's **`category`** — the categories are template-independent, and `Completed`
and `Removed` are the ones that mean "not open":

```bash
az devops invoke --org "$org_url" --area wit --resource workitemtypes \
  --route-parameters project="$AZDO_PROJECT" \
  --api-version 7.1 --output json \
  | python3 -c '
import sys, json
d = json.load(sys.stdin)
closed = sorted({s["name"] for t in d.get("value", [])
                 for s in t.get("states", [])
                 if s.get("category") in ("Completed", "Removed")})
print("|".join(closed))'
```

The same call also enumerates the valid **work item types**, which is what
`/new` needs on this forge — one lookup answers both. Cache it per invocation
rather than repeating it.

### Step 2 — WIQL for the candidate work items

**Do not use `az boards query`.** On `az` 2.87.0 with azure-devops 1.0.4 it exits
**0 and prints nothing at all** — not `[]`, zero bytes — in every output format
(`json`, `table`, `tsv`, `yaml`), verified against two organizations and three
projects. It is not auth and not the query: the identical WIQL through the REST
escape hatch returns rows in the same shell with the same token. Go through
`az devops invoke`:

```bash
# $closed is the list derived in step 1 — never a literal.
iteration=""   # step 5: the resolved iteration path when scoped
# Fail loudly: without the helper the clause expands to nothing and a scoped
# run silently becomes an unscoped one.
declare -F azdo_iteration_clause >/dev/null \
  || { echo "azdo.sh is not loaded: run the 'Azure DevOps access' fence first" >&2; exit 1; }
wiql="SELECT [System.Id]
FROM WorkItems
WHERE [System.TeamProject] = @project
  AND [System.AreaPath] UNDER '$AZDO_PROJECT\\$AZDO_REPO'
  AND [System.State] NOT IN ($closed)
  AND [System.Tags] NOT CONTAINS 'parked'
  AND [System.Tags] NOT CONTAINS 'roadmap'$(azdo_iteration_clause "$iteration")
ORDER BY [System.CreatedDate] DESC"

az devops invoke --org "$org_url" --area wit --resource wiql \
  --route-parameters project="$AZDO_PROJECT" \
  --http-method POST --in-file /dev/stdin --api-version 7.1 \
  --output json --only-show-errors \
  <<<"$(python3 -c 'import json,sys; print(json.dumps({"query": sys.argv[1]}))' "$wiql")"
```

Build the JSON body with `python3`, not by hand: the query contains both single
quotes and a backslash, and hand-quoting it into a JSON string is where the
escaping breaks.

`@project` resolves against `--route-parameters project=`, so the team-project
clause needs no quoting of its own. The single backslash in `'$AZDO_PROJECT\\$AZDO_REPO'`
is correct and survives bash → `az` → REST → the WIQL parser intact.

The `declare -F` guard stops the fence when `azdo.sh` is not loaded in this
shell. Shell functions do not survive from one tool call to the next, and a
missing helper would otherwise expand to nothing and drop the milestone scope
without a word.

`azdo_iteration_clause` expands to **nothing** while `iteration` is empty, so an
unscoped run sends exactly the query it always did. Step 5 fills `iteration` in
before this fence runs — resolve first, query once. It has to sit on the last
`WHERE` line and not after `ORDER BY`, which WIQL rejects.

**Interpolate the state list from step 1 — never write state names out.** They are
template-specific: a **Basic** project derives `Closed, Completed, Done, Inactive,
Removed`, while an **Agile**-derived one derives the same set *without* `Done`. No
fixed list is right on both, which is the entire reason step 1 exists.

Two notes on the tag clauses:

- The tags are matched as the bare words **`parked`** and **`roadmap`**, which on
  this forge is simply what they are called. **Azure DevOps rejects emoji in tag
  names** (`TF401407`, with or without a space), so the `parked` form used on
  GitHub and Forgejo **cannot exist here at all**. The convention is therefore
  **not portable across forges** — see #397, which owns that decision.
- There is no substring false-positive to guard against: WIQL's `CONTAINS` on
  `System.Tags` matches **whole tags**, despite the operator's name. Verified — a
  `parked` filter leaves `unparked`, `parkedx` and `parked-later` untouched.
- `NOT CONTAINS` is a single WIQL operator; it is not spelled `NOT ... CONTAINS`.

### Step 2b — resolve the fields

The WIQL call returns **ids only**. The `SELECT`ed columns come back as a
`columns[]` *description* of the fields, not as their values, so titles and states
need a second call:

```bash
az devops invoke --org "$org_url" --area wit --resource workitemsbatch \
  --route-parameters project="$AZDO_PROJECT" \
  --http-method POST --in-file /dev/stdin --api-version 7.1 \
  --output json --only-show-errors \
  <<<"{\"ids\":[$ids],\"fields\":[\"System.Id\",\"System.Title\",\"System.State\",\"System.Tags\",\"System.IterationPath\"]}"
```

Fields land at `.value[].fields."System.Title"` and friends. **`System.Tags` is
absent from `fields` when a work item has no tags** — the key is missing, not null
and not empty — so default it on every read rather than indexing it directly.

### Step 3 — the Area Path guard (do not skip this)

A missing Area Path does **not** return zero rows — it fails the query outright:

```text
ERROR: TF51011: The specified area path does not exist.
       The error is caused by «'MyProject\my-repo'».
```

So branch on **the error**, not on emptiness. These are two different answers and
conflating them is how the wrong one gets reported:

- **`TF51011` in stderr** → the area does not exist. List the ones that do:

  ```bash
  az boards area project list --org "$org_url" --project "$AZDO_PROJECT" \
    --depth 3 --output json --only-show-errors --query 'children[].name'
  ```

  Then say exactly: *"no Area Path matching `<repo>` in project `<project>` — this
  project may not scope work items by repo."* Then **ask** whether to re-run
  project-wide. **Never widen automatically** — in a multi-repo project that
  silently presents other repos' work as this repo's, which is not hypothetical:
  a real project was found with 7 of its 10 repos mirrored into areas and 3 not.

- **A clean run returning no rows** → the area exists and holds nothing open.
  Report that as "nothing open", not as a failure.

Two traps in the listing itself:

- The response is a **single object**, not an array, so a top-level `'[].name'`
  silently yields nothing at all — no output, no error, exit 0. Use `children[]`.
- `children` is **`null`** on a project with no child areas, which makes
  `length(children)` *error* rather than return 0. `children[].name` handles it
  by yielding nothing; if you need a count, use ``length(children || `[]`)``.

`--depth` **defaults to 1**, so nested areas are invisible without it — pass it.

### Step 4 — drop the WIP ones

Unlike Forgejo, links here are **first-class**, so this is a lookup rather than a
regex over PR text — the one place ADO is better than both other forges. Iterate
the **active PRs** (few) and collect their linked work items, rather than asking
each work item for its PRs (many):

```bash
wip=$(for pr in $(az repos pr list --org "$org_url" --project "$AZDO_PROJECT" \
                    --repository "$AZDO_REPO" --status active \
                    --output tsv --query '[].pullRequestId'); do
  az repos pr work-item list --org "$org_url" --id "$pr" \
    --output tsv --query '[].id'
done | sort -u)      # $wip: one id per line — this is azdo_active_pr_work_items
```

`--status` takes **`active` / `completed` / `abandoned` / `all`** — there is no
`open`. "Not WIP" means no **`active`** PR; a `completed` or `abandoned` one does
not make a work item WIP. Drop any work item whose id appears in that list.

An **empty result here is a legitimate answer** — it means no active PRs, so
nothing is WIP and every candidate work item survives. Don't read it as a failed
lookup. It is, however, indistinguishable from a wrong `--query` path (see the
epistemic note at the end of this section), so if you expected WIP items and got
none, verify the shape before trusting the empty set.

**Filter with an order-preserving tool, never `comm`/`sort`.** Step 2 returns ids
newest first (`ORDER BY [System.CreatedDate] DESC`) and the render step depends
on that order. The obvious set difference destroys it silently:

```bash
keep=$(comm -23 <(tr ',' '\n' <<<"$ids" | sort) <(printf '%s\n' "$wip" | sort))   # WRONG
```

`comm` requires sorted input, and `sort` without `-n` is **lexicographic**, so
the ids come back in string order — `10` lands before `9`. Observed live: WIQL
returned `7 6 4 1` and this produced `1 4 6 7`, exactly reversed, with no error.
Those are all single digits, so that run can't distinguish lexicographic from
numeric; don't read it as `sort -n` being the fix — neither order is the WIQL one.

Filter the ordered list in place instead. **Mind the shape:** `ids` is the
**comma-separated** form that step 2b interpolates and `azdo_fields` takes
(`scripts/lib/azdo.sh`), while `grep -f` matches **one id per line** — so split,
filter, and re-join before the next call:

```bash
if [[ -n "$wip" ]]; then
  # rc 1 = every candidate is WIP (legitimate); rc >= 2 = real grep error, so fail
  keep=$(tr ',' '\n' <<<"$ids" | grep -vxFf <(printf '%s\n' "$wip")) || [[ $? -eq 1 ]]
else
  keep=$(tr ',' '\n' <<<"$ids")      # no active PRs: nothing is WIP
fi
ids=$(printf '%s' "$keep" | tr '\n' ',' | sed 's/,$//')   # back to CSV for step 2b
```

Three details there are load-bearing. `-x` anchors each pattern to the whole line,
so WIP id `6` does not also drop `16` and `61`; without it an empty `$wip` would
match every line and drop the entire list, which is what the `-n` guard covers.
`grep -v` exits **1** when nothing survives, a legitimate answer here (every
candidate is WIP) that would otherwise abort the step under `set -e` — so allow
exactly that code and nothing else: a bare `|| true` would also swallow grep's
rc **2** (a real error, e.g. an unreadable pattern file), leaving `keep` empty and
indistinguishable from "everything is WIP". And the re-join is not cosmetic: feed
the newline form to step 2b and the request body is invalid JSON.

The `sort -u` above is deliberate: the WIP list is a **set** and order-insensitive.
Only the candidate list carries an order. GitHub and Forgejo don't hit this trap
because both filter a **server-ordered** list with order-preserving tools, not
because they re-sort later: GitHub orders in the query
(`orderBy:{field:CREATED_AT, direction:DESC}`) and filters with `map(select(…))`,
which keeps input order; Forgejo orders with `sort=created&order=desc` and
filters in a python loop that prints in response order. So neither path wants a
render-time sort bolted on, and neither may give up its order preservation.

### Step 5 — the milestone argument maps to Iteration Path

A milestone on this forge is an **iteration** (see ADR-012 for why Iteration Path
and not Area Path or a parent Feature). **Resolve the name here, before running
step 2** — that fence reads `iteration`, so the lookup has to have happened.

```bash
azdo_iteration_dates     # <System.IterationPath><TAB><finish date>, parents first
```

Resolution rules:

- Match the name against an iteration's **last path segment** or its **full
  path**, case-insensitively, exact before substring. Two iterations sharing a
  last segment (`Sprint 1\Week A` and `Sprint 2\Week A`) are **ambiguous** — print
  the list and ask, the same as a name that matches nothing. Never fall back to
  every work item.
- **`backlog` means the project root**, i.e. the row whose path is just the
  project name — that is where an unscheduled work item sits on this forge, and
  it is what `/parked repark` and `/roadmap defer` move items to. If an iteration
  is genuinely *named* `backlog`, that name wins; say which you used.
- The second column is the **finish date**; `9999-12-31` means the iteration has
  none. It is the due date the table prints, and what orders the list in `pick`.

Then set `iteration` to the full path from column one and run step 2;
`azdo_iteration_clause` turns it into the WIQL condition, using `=` at the
project root and `UNDER` below it.

Two reasons this goes through the helper rather than a `--query` on the listing.
**Iterations nest** — unlike a flat GitHub milestone — so a first-level listing
hides the sprints that actually hold work items; verified, with `Sprint 1\Week A`
present both `--depth 1` **and the default** report `Sprint 1` as childless. And a
node's `path` is `\MyProject\Iteration\Sprint 1`, while `System.IterationPath`
stores `MyProject\Sprint 1` — filtering on the raw path matches **no work item at
all**, silently. `azdo_iteration_dates` descends and converts; see
`scripts/lib/azdo.sh`.

Show a compact table — id, title, **iteration + finish date**, tags, age (relative), author. Render a work item with no iteration as `no milestone` rather than a blank column, so the column reads the same as on the other forges. No preamble. If there are none, just say so — and when an iteration was in scope, say which one, so "none" doesn't read as "nothing anywhere".

My arguments:
$ARGUMENTS

### Verified

Every command, JSON shape, WIQL clause and `--query` path in this section has been
run against **live Azure DevOps organizations** (`az` 2.87.0, azure-devops 1.0.4),
and the section reproduces its documented output end to end. See
`docs/ai-notes/2026-09-22-ado-manual-test-run.md` for the run and its findings.

Three things remain worth knowing:

- **`az boards query` is unusable** — it exits 0 and prints nothing at all, in
  every output format. That is why step 2 goes through `az devops invoke`. Do not
  "simplify" it back.
- **A `--query` path that stops matching fails silently.** It is a global `az`
  argument, so it always *exists*, but a JMESPath like `[].name` against an
  object-wrapped response yields nothing rather than erroring — and on this
  command an empty result is also a legitimate answer. When a call comes back
  empty where the web UI shows data, re-run it with plain `--output json`, read
  the real shape, and fix the path. Two paths on this page were wrong this way.
- **Run the plain call before adding the `--query`,** always, for the same reason.

If a field name, an `az devops invoke` resource, or a WIQL operator turns out
different in practice, **find the working form and update this command.**

## Unknown host

Report the detected host and that it matched no authed GitHub or Forgejo login
and none of the Azure DevOps host forms; point at `gh auth login` /
`tea login add` / `az devops login`. Don't guess a forge.
