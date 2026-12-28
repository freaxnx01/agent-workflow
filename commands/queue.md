---
description: What to implement next — open issues in implementation order, each with its status and whether it is already in flight — optionally scoped to one milestone
argument-hint: "[<milestone> | --milestone <name> | pick]"
---

Detect the forge, then run the matching section below.

```bash
source "$HOME/.claude/scripts/lib/detect-forge.sh"
detect_forge
```

## Argument — optional milestone scope

The argument is **optional** and chooses which issues to queue:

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

One thing a scope changes beyond the fetch: a blocker may now sit **outside the
milestone**, so it is absent from the list without being resolved. See
`## Ordering`, stage 2.

My arguments:
$ARGUMENTS

## What this answers

`/triage` asks *what is broken and what is cheap*. `/queue` asks a different
question: **what should I build next, and what is already being built?**

So it keeps two things `/triage` drops:

- **Work in flight stays in the list**, marked — an issue with a linked PR, a
  local branch or worktree, or a running pipeline is the first thing you need
  to see, not the first thing to filter out. `/issues` hides those on purpose;
  here they lead.
- **Order reflects sequence, not category** — blockers before what they block,
  same code area adjacent, so one pass through a file serves both.

This is a reading aid. **Do not start any work from it.**

## Ordering

Two stages. **Place** every issue in exactly one bucket, then **adjust** the
resulting list. Keeping these apart matters: the adjustments are re-positioning
rules, not bucket predicates, and treating them as a fifth and sixth bucket
makes them unreachable for anything that already matched 1–4.

**Stage 1 — place.** First match wins:

1. **Already in flight** — finish before starting anything new. Half-done work
   is the most expensive thing in the list.
2. **Blocks something else** — an issue another one waits on.
3. **Breaks normal use** — a defect that stops the product doing its job on the
   primary device or path. Read the body for *what the user cannot do*, not for
   the word "bug".
4. **Everything else**, cheapest first — small and self-contained before large
   or vague.

Within a bucket, ready-to-dispatch beats not-ready: an issue still carrying
`needs-enrichment` needs `/enrich` before `/gh:implement`, which is real work
sitting in front of it.

**Stage 2 — adjust**, in this order:

1. **Move every blocked issue behind the issue it waits on.** If the blocker is
   closed or absent, leave it in place and say the blocker is gone — do not
   silently treat it as unblocked.

   **When a milestone is in scope, "absent" is not evidence of "gone".** The
   fetch only holds that milestone's issues, so a blocker in another one is
   missing from the list while still being wide open. Look it up before you
   conclude anything:

   ```bash
   gh issue view <n> --json state,milestone      # Forgejo: tea api "repos/$repo/issues/<n>"
   ```

   On Azure DevOps read the work item with `azdo_fields <n>` instead. If it is
   **open**, the blocked issue is still blocked: move it to the **end** of the
   list and say it waits on `#N` **outside the milestone**. Only a **closed** or
   genuinely **missing** blocker is gone.
2. **Cluster by area.** Move an issue that touches the same code as one already
   placed to sit directly after it — but never past a blocker relationship set
   by the previous step. Clustering is a convenience; dependency order is not.

An issue that is both blocked *and* in flight stays in bucket 1: something is
already happening to it, which is what the reader needs to know first.

## Dependencies are inferred — say so

Dependencies are **not recorded anywhere structured**, so you derive them from
issue titles and bodies, from labels, and from what the code shows. That is a
guess, and a guess presented as fact is worse than no order at all.

So, every run:

- Print **one line per ordering decision that isn't obvious** — which issue
  waits on which, and what you read that from.
- End with a sentence saying the order is a proposal derived from issue text,
  not from recorded dependencies.
- When two issues could go either way, say so rather than picking silently.

**An explicit `Blocked by #N` or `Depends on #N` line in an issue body wins over
your own reading** — say when you used one. Both fetches below extract those
references from the **full body**, as their own `blocked_by` field, precisely
because the body text you read is truncated to a preview. Never look for a
dependency line in the preview: on an enriched issue the whole implementation
plan sits in the body, so anything past the first few hundred characters is not
there. Nothing creates these lines today; they are simply honoured when present,
so the convention can grow without another change here.

## Output

One table, ordered, no grouping headers — the order *is* the message:

| # | Title | Status | In flight | Why here |
|---|---|---|---|---|

- **Status** — the readiness of the issue: needs enrichment, ready to
  dispatch, enrichment running, blocked.
- **In flight** — empty for most rows. Otherwise what is in flight and where:
  a linked PR number, a branch or worktree name, or a running pipeline.
- **Why here** — three to six words. The reason this row sits at this
  position, not a summary of the issue.

Render the table in the language the conversation is being held in — the
headings above are the English form; translate them when the session is not.

Close with the count of issues that need enrichment before they can be
dispatched at all — that number is the queue's real length, and it is usually
larger than people expect.

When a milestone is in scope, **name it** — in the opening line and again in
that closing count, which then counts only its issues. A bare number from a
scoped run reads as the whole repo's queue, which is the one thing it is not.

## GitHub

One GraphQL call gets the issues **and** their PR links, so in-flight detection
costs no extra request. Keep parked and roadmap out — matched with an optional
leading emoji, so `🧊 parked` counts (#579) — and keep work in flight **in**,
because showing it is the point.

```bash
gh api graphql \
  -f owner="$(gh repo view --json owner -q .owner.login)" \
  -f name="$(gh repo view --json name -q .name)" \
  -f ms="<resolved milestone number>" \
  -f query='
query($owner:String!,$name:String!,$ms:String){
  repository(owner:$owner,name:$name){
    issues(states:OPEN, first:100, filterBy:{milestoneNumber:$ms}, orderBy:{field:CREATED_AT, direction:ASC}){
      totalCount
      nodes{
        number title createdAt
        labels(first:20){nodes{name}}
        body
        linked: timelineItems(itemTypes:[CONNECTED_EVENT], first:50){
          nodes{ ... on ConnectedEvent{subject{... on PullRequest{number state}}} }
        }
        mentioned: timelineItems(itemTypes:[CROSS_REFERENCED_EVENT], first:50){
          nodes{ ... on CrossReferencedEvent{source{... on PullRequest{number state}}} }
        }
      }
    }
  }
}' \
  --jq '.data.repository.issues
    | "prefilter_total=\(.totalCount) fetched=\(.nodes | length)",
      (.nodes
        | map(select([.labels.nodes[].name] | any(test("^([^\\sA-Za-z0-9]+\\s*)?parked$")) | not))
        | map(select([.labels.nodes[].name] | any(test("^([^\\sA-Za-z0-9]+\\s*)?roadmap$")) | not))
        | .[] | {
            number, title,
            labels: [.labels.nodes[].name],
            body_len: ((.body // "") | length),
            body: ((.body // "") | gsub("\n"; " ") | .[0:400]),
            blocked_by: ([ (.body // "")
                           | scan("(?i)(?:blocked by|depends on)[[:space:]]*#([0-9]+)") ]
                         | flatten | map(tonumber) | unique),
            linked_prs: [.linked.nodes[].subject | select(.state == "OPEN") | .number],
            mentioned_prs: [.mentioned.nodes[].source | select(.state == "OPEN") | .number]
          })'
```

Labels here are `.labels.nodes[].name` — the GraphQL shape — **not**
`[.labels[].name]`, which is what `gh issue list --json labels` yields.

**Delete the whole `-f ms=` line when no milestone is in scope.** A null `$ms`
(flag omitted) returns the full unscoped set, identical to having no `filterBy`
at all — but an **empty string** silently matches *nothing*, so an unset variable
interpolated into the flag produces a confident "no issues" rather than an error.
`filterBy` filters server-side, so a scoped call is still one request and the
`first:100` cap applies to the scoped set.

**`linked_prs` and `mentioned_prs` are not the same signal.** A `ConnectedEvent`
means someone actually linked the PR to the issue, so a non-empty `linked_prs`
is in flight. A `CrossReferencedEvent` fires when *any* open PR merely names
`#N` in its body or a comment — a PR saying "similar to #42" cross-references
42 without anybody working on it. So treat `mentioned_prs` as a hint worth one
sentence, never as grounds for bucket 1, and say which of the two a row rests on.

`blocked_by` is extracted from the **full** body; `body` is a 400-char preview
for reading only. Ordering is `CREATED_AT ASC`, so the oldest issue is row one
before you re-order — that keeps a long-ignored issue from hiding at the bottom
of the fetch.

**Truncation guard:** the cap of 100 applies *before* the parked/roadmap filter,
so if 100 came back pre-filter, say the list may be incomplete rather than
implying it is the whole set.

### Local signals the forge cannot see

An issue can be in flight with nothing on the forge yet — someone is working in
a branch or worktree that has never been pushed. Check locally as well:

```bash
git worktree list
git branch --list
git status -sb | head -1
```

Match a branch or worktree to an issue by its number (`feat/123-…`), and
otherwise by name against the issue title — say when the match is by name,
because that one is a guess. A dirty worktree on such a branch is a stronger
in-flight signal than the branch existing alone; mention it when you see it.

Pipeline state lives in labels: `ai:running` means a dispatch is executing,
`enrichment-ongoing` means a `/enrich` holds the lock, `ai-implement` means it is
queued. Treat all three as in flight.

### Resolving the milestone

Run this **before** the query above when a milestone is in scope — it is what
turns the name into the `ms` number, and GraphQL filters by milestone **number**,
not title. The **number** in the first column is what the query filters on:

```bash
repo=$(gh repo view --json nameWithOwner -q .nameWithOwner)
gh api "repos/$repo/milestones?state=open&per_page=100" \
  --jq 'sort_by(.due_on // "9999") | .[] | [.number, .title, (.due_on // "-"), .open_issues] | @tsv'
```

## Forgejo

Same question, same output, same ordering. Forgejo has no timeline equivalent,
so in-flight detection needs a second call and matches PRs to issues by text.

### Forgejo access

Target the homelab Forgejo (`git.home.freaxnx01.ch`) via **`tea`** (login
`git-home`):

```bash
url=$(git remote get-url origin); url=${url%.git}
repo=$(echo "$url" | sed -E 's#.*[:/]([^/]+/[^/]+)$#\1#')
tea api --login git-home "repos/$repo/issues?state=open&type=issues&limit=100&sort=oldest" \
  | python3 -c '
import sys, json, re
want = ""                             # <- resolved milestone title when scoped, else ""
dep = re.compile(r"(?:blocked by|depends on)\s*#(\d+)", re.I)
for i in json.load(sys.stdin):
    labels = [l["name"] for l in i.get("labels") or []]
    if any(re.fullmatch(r"(?:[^\sA-Za-z0-9]+\s*)?(?:parked|roadmap)", n) for n in labels): continue
    if want and ((i.get("milestone") or {}).get("title") or "") != want: continue
    body = i.get("body") or ""
    blocked = sorted({int(n) for n in dep.findall(body)})
    print(i["number"], "||", i["title"], "||", ",".join(labels) or "-",
          "||", len(body),
          "||", ",".join(map(str, blocked)) or "-",
          "||", body[:400].replace(chr(10), " "))'
```

**`sort=oldest`, and no `order` parameter.** The Forgejo issues API takes `sort`
from a fixed enum (`relevance`, `latest`, `oldest`, `recentupdate`,
`leastupdate`, `mostcomment`, `leastcomment`, `nearduedate`, `farduedate`;
default `latest`) and has no `order` at all — a `sort=created&order=asc` pair is
silently ignored and returns newest-first, which with `limit=100` would drop
exactly the oldest issues this ordering exists to surface.

`blocked` comes from the **full** body, before the 400-char preview is cut.

Then the open PRs, to find which issues they belong to:

```bash
tea api --login git-home "repos/$repo/pulls?state=open&limit=100" | python3 -c '
import sys, json, re
closes = re.compile(r"\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+#(\d+)", re.I)
mentions = re.compile(r"#(\d+)")
branch = re.compile(r"^(?:issue-)?(?:[a-z]+/)?(\d+)[-_]")
for p in json.load(sys.stdin):
    text = (p.get("title") or "") + " " + (p.get("body") or "")
    ref = (p.get("head") or {}).get("ref") or ""
    strong = {int(n) for n in closes.findall(text)}
    m = branch.match(ref)
    if m: strong.add(int(m.group(1)))
    weak = {int(n) for n in mentions.findall(text)} - strong
    print(p["number"], "||", p.get("title") or "-",
          "||", ",".join(map(str, sorted(strong))) or "-",
          "||", ",".join(map(str, sorted(weak))) or "-")'
```

Three columns, and the last two carry different weight — the same split the
GitHub half makes:

- **strong** — a closing keyword, or a branch named for the issue
  (`issue-123-…`, `feat/123-…`). Treat as in flight.
- **weak** — the issue number appears somewhere in the PR text without either.
  A hint, not grounds for bucket 1.

Both are sorted numerically, so `#9` precedes `#10`. The match is still
**textual**: a PR that names its issue nowhere and uses an unnumbered branch
stays invisible. Say so when you report, rather than implying the in-flight
column is complete.

The local-signal checks (`git worktree list`, `git branch --list`,
`git status -sb`) apply unchanged — they are forge-independent.

### Resolving the milestone

Set `want` in the issues fence above to the resolved milestone **title**; leave
it the empty string when none is in scope — an empty `want` is what makes the
check a no-op. Here the **title** is what the check compares, so no number is
needed:

```bash
tea api --login git-home "repos/$repo/milestones?state=open&limit=50" | python3 -c '
import sys, json
for m in sorted(json.load(sys.stdin), key=lambda x: x.get("due_on") or "9999"):
    print(m["title"], m.get("due_on") or "-", m.get("open_issues", 0), sep="\t")'
```

The filter is **client-side**, after the `limit=100` fetch. In a repo with more
open issues than one page, a scoped list can therefore be short a few rows — say
so when 100 came back pre-filter rather than implying it is the whole milestone.

## Azure DevOps

Open **work items** in implementation order, each with whether it is already in
flight.

```bash
source "$HOME/.claude/scripts/lib/detect-forge.sh"
source "$HOME/.claude/scripts/lib/azdo.sh"
resolve_azdo_context || { echo "not an Azure DevOps remote"; exit 1; }
```

```bash
iteration=""   # the resolved iteration path when scoped — see below
rc=0; ids=$(azdo_wiql "SELECT [System.Id] FROM WorkItems
WHERE [System.TeamProject] = @project
  AND [System.AreaPath] UNDER '$AZDO_PROJECT\\$AZDO_REPO'
  AND [System.State] NOT IN ($(azdo_closed_states))
  AND [System.Tags] NOT CONTAINS 'parked'
  AND [System.Tags] NOT CONTAINS 'roadmap'$(azdo_iteration_clause "$iteration")
ORDER BY [System.CreatedDate] DESC" | tr '\n' ',' | sed 's/,$//') || rc=$?

wip="$(azdo_active_pr_work_items)"      # ids linked to an ACTIVE pull request
```

### The milestone argument maps to Iteration Path

A milestone on this forge is an **iteration** (ADR-012). Resolve the name
**before** the query above — it reads `iteration`, and `azdo_iteration_clause`
expands to nothing while that is empty, so an unscoped run is unchanged.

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

Set `iteration` to the full path from column one. Iterations **nest**, and a
listing node's own `path` is not what a work item stores — `azdo_iteration_dates`
handles both; see `commands/issues.md` step 5.

Capture `azdo_wiql`'s status; never call it bare. Sourcing `azdo.sh` applies
`set -e`, and the function returns **2** when the Area Path does not exist
(`TF51011`) — a different answer from "nothing matched", which must not be
reported as one.

**In flight** means an **active** PR links the work item. A completed or
abandoned one does not count — `azdo_active_pr_work_items` already encodes that,
so don't re-derive it from `--status all`.

`ids` is the **comma-joined** newest-first WIQL order; `wip` is a sorted set,
**one id per line**. Split before you test — `tr ',' '\n' <<<"$ids"` — or a
per-id test sees the whole list as a single line, matches nothing, and reports
every in-flight item as fresh. Mark in-flight items with a membership test
(`grep -qxF "$id" <<<"$wip"`), never a `comm` over sorted lists: `sort` without
`-n` is lexicographic, so that hands the ids back in string order (`10` before
`9`) — and `sort -n` is no fix either, since neither order is the WIQL one. Keep
the comma-joined form for `azdo_fields`. See the trap note in
`commands/issues.md` step 4.

Resolve fields with `azdo_fields "$ids"` and show id, title, state, iteration and
an in-flight marker. Order as the other forges do; the ordering rules are
forge-independent.

Dispatch on this forge depends on the Azure Pipeline being installed: tagging a
work item `ai-implement` triggers it (ADR-017, amended 2026-11-02). This command
does not apply the tag, so report readiness, and don't offer to dispatch.

## Unknown host

Report the detected host and that it matched no authed GitHub or Forgejo login
and none of the Azure DevOps host forms; point at `gh auth login` /
`tea login add` / `az devops login`. Don't guess a forge.

---

If you run into blockers — a forge shape that doesn't match, an in-flight signal
this misses, an ordering rule that keeps producing a sequence you then have to
correct by hand — find a solution and update this command so the next run
inherits it.
