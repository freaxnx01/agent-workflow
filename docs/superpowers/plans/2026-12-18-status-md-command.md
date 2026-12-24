**`/status-md` — committed `STATUS.md` snapshot — Implementation Plan**

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Land the drafted status command (#266) as `/status-md`: a thin command over a tested `scripts/lib/status-md.sh` that renders a repo's open issues into `STATUS.md`, with `parse-chain.sh` installed so "Blocked by" works outside this repo, and `/wrap-up` refreshing an existing `STATUS.md`.

**Architecture:** `commands/status-md.md` calls `bash "$HOME/.claude/scripts/lib/status-md.sh" $ARGUMENTS`. The lib collects open issues (GitHub GraphQL or Forgejo `tea`) into one normalized JSON shape, then a single Python renderer (heredoc) writes Markdown. Blockers come from `scripts/parse-chain.sh`, resolved relative to the lib (`../parse-chain.sh`), which `setup/link-commands.sh` now installs to `~/.claude/scripts/`. A `--from FILE` seam makes the renderer Layer-1-testable.

**Tech Stack:** Bash 5, Python 3 (stdlib), `gh`, `tea`, `jq` (tests only).

**Spec:** [`docs/superpowers/specs/2026-12-18-status-md-command-design.md`](../specs/2026-12-18-status-md-command-design.md)

### Global constraints

- The command is **`/status-md`**, not `/status` — `/status` is a Claude Code built-in. Do not create `commands/status.md`.
- Every bash file uses the repo prelude (`set -euo pipefail`, `IFS=$'\n\t'`). Because of that `IFS`, split `detect_forge`'s output with `IFS=' ' read -r forge host`.
- Python inside bash goes in quoted heredocs (`python3 - <<'PY'`), so quotes in Python need no escaping.
- Temp files via `mktemp`; no fixed `/tmp/...` paths.
- Do not change `/issues`, `/queue`, `/done`, `scripts/parse-chain.sh` or any workflow file.
- Tests never call the real `gh`/`tea`: collection is not unit-tested; rendering is, via `--from`.
- `shellcheck -x -e SC1091` must pass on every new or changed `.sh`.

### Review focus

- A missing `parse-chain.sh` exits 4 and a failing one fails the run — the draft's silent `except: return []` must not come back.
- WIP detection matches `commands/issues.md` verbatim on both forges.
- `write` never commits; `/wrap-up` only regenerates when `STATUS.md` already exists.

---

### Task 1: Failing tests and fixture

**Files:** `tests/run-status-md-tests.sh`, `tests/fixtures/status-md-issues.json`

- Create: `tests/run-status-md-tests.sh`
- Create: `tests/fixtures/status-md-issues.json`

- [ ] **Step 1: Write the fixture**

Create `tests/fixtures/status-md-issues.json`:

```json
{
  "total": 7,
  "issues": [
    {"number": 10, "title": "Alpha WIP", "body": "", "updated": "2026-12-18T09:00:00Z",
     "labels": ["P1"], "milestone": "v1", "wip": true},
    {"number": 11, "title": "Beta blocked", "body": "Some text.\nBlocked by: #10\n",
     "updated": "2026-12-16T10:00:00Z", "labels": ["P0"], "milestone": "v1", "wip": false},
    {"number": 12, "title": "Gamma ready | pipe", "body": "Blocked by: #999\n",
     "updated": "2026-11-01T00:00:00Z", "labels": [], "milestone": "v1", "wip": false},
    {"number": 13, "title": "Delta unscheduled", "body": "", "updated": "2026-12-18T11:00:00Z",
     "labels": [], "milestone": null, "wip": false},
    {"number": 14, "title": "Epsilon parked", "body": "", "updated": "2026-12-01T00:00:00Z",
     "labels": ["parked"], "milestone": "v1", "wip": false},
    {"number": 15, "title": "Zeta roadmap", "body": "", "updated": "2026-12-01T00:00:00Z",
     "labels": ["roadmap"], "milestone": null, "wip": false},
    {"number": 16, "title": "Eta in v2", "body": "", "updated": "2026-12-13T08:00:00Z",
     "labels": ["P2"], "milestone": "v2", "wip": false}
  ]
}
```

- [ ] **Step 2: Write the failing test**

Create `tests/run-status-md-tests.sh` (mode 755):

```bash
#!/usr/bin/env bash
#
# run-status-md-tests.sh — Layer-1 tests for scripts/lib/status-md.sh and the
# /status-md wiring (#266). Renders from a fixture via --from, so no gh, no tea
# and no network are involved. The collection half is not covered here.
#
# Usage: tests/run-status-md-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
#
# shellcheck disable=SC2016  # file-wide: expected output holds literal backticks and $VARS
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/lib/status-md.sh"
FIXTURE="$ROOT/tests/fixtures/status-md-issues.json"
export STATUS_NOW="2026-12-18T12:00:00Z"

PASS=0
FAIL=0
FAIL_NAMES=()

section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ -n "${2:-}" ]] && printf '    %s\n' "$2"
  return 0
}
assert_contains() {
  if [[ "$1" == *"$2"* ]]; then pass "$3"; else fail "$3" "missing: $2"; fi
}
assert_not_contains() {
  if [[ "$1" != *"$2"* ]]; then pass "$3"; else fail "$3" "unexpected: $2"; fi
}
assert_eq() {
  if [[ "$1" == "$2" ]]; then pass "$3"; else fail "$3" "want [$2], got [$1]"; fi
}
line_of() { grep -nF -- "$2" <<< "$1" | head -n 1 | cut -d: -f1; }
before() {
  local a b
  a="$(line_of "$1" "$2")"; b="$(line_of "$1" "$3")"
  if [[ -n "$a" && -n "$b" ]] && (( a < b )); then pass "$4"; else fail "$4" "lines: [$a] [$b]"; fi
}
exit_code() { local ec=0; "$@" >/dev/null 2>&1 || ec=$?; printf '%s' "$ec"; }
file_exists() { if [[ -f "$2" ]]; then pass "$1"; else fail "$1" "missing: $2"; fi; }
file_absent() { if [[ ! -e "$2" ]]; then pass "$1"; else fail "$1" "present: $2"; fi; }

section "render — states, rows, grouping"
out="$(bash "$SCRIPT" show --from "$FIXTURE" 2>&1 || true)"
assert_contains "$out" '<!-- generated by /status-md — do not hand-edit; regenerate instead -->' "banner"
assert_contains "$out" 'Open issues: **7** — 1 blocked · 1 wip · 3 ready · 1 roadmap · 1 parked. Generated 2026-12-18.' "summary line"
assert_contains "$out" '| #11 | Beta blocked | P0 | #10 | Blocked | 2d |' "open blocker -> Blocked"
assert_contains "$out" '| #10 | Alpha WIP | P1 | — | WIP | today |' "wip -> WIP"
assert_contains "$out" '| #12 | Gamma ready \| pipe | — | #999 | Ready | 1mo |' "closed blocker -> Ready, pipe escaped"
assert_contains "$out" '| #16 | Eta in v2 | P2 | — | Ready | 5d |' "v2 row"
assert_contains "$out" '| #13 | Delta unscheduled | — | — | Ready | today |' "unscheduled row"
assert_contains "$out" '**Roadmap:** 1 issue(s) — list with `/roadmap list`.' "roadmap count"
assert_contains "$out" '**Parked:** 1 issue(s) — list with `/parked`.' "parked count"
assert_not_contains "$out" '| #14 |' "parked issue has no row"
assert_not_contains "$out" '| #15 |' "roadmap issue has no row"
assert_not_contains "$out" 'may be incomplete' "no truncation note when total matches"
assert_contains "$out" 'Regenerate with `/status-md write`. Never edit this file by hand.' "footer"

section "render — order"
before "$out" '| #11 |' '| #10 |' "Blocked before WIP"
before "$out" '| #10 |' '| #12 |' "WIP before Ready"
before "$out" '## v1' '## v2' "milestones alphabetical"
before "$out" '## v2' '## Unscheduled' "Unscheduled after milestones"

section "render — truncation and empty"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
jq '.total = 150' "$FIXTURE" > "$tmp/over.json"
assert_contains "$(bash "$SCRIPT" show --from "$tmp/over.json")" 'Showing 7 of 150 open issues' "total above page -> note"
jq '.total = null' "$FIXTURE" > "$tmp/null.json"
assert_contains "$(bash "$SCRIPT" show --from "$tmp/null.json")" 'List capped at 100 issues — this snapshot may be incomplete.' "unknown total -> note"
printf '{"total":0,"issues":[]}' > "$tmp/empty.json"
empty="$(bash "$SCRIPT" show --from "$tmp/empty.json" 2>&1 || true)"
assert_contains "$empty" 'Open issues: **0** — none.' "empty summary"
assert_contains "$empty" 'No open issues.' "empty sentence"
assert_not_contains "$empty" '| # |' "empty has no table"

section "arguments and failure modes"
assert_eq "$(exit_code bash "$SCRIPT" bogus)" "2" "unknown verb -> exit 2"
assert_eq "$(exit_code bash "$SCRIPT" show --from)" "2" "--from without file -> exit 2"
assert_eq "$(PARSE_CHAIN=/nonexistent exit_code bash "$SCRIPT" show --from "$FIXTURE")" "4" "missing parse-chain -> exit 4"
printf '#!/usr/bin/env bash\nexit 7\n' > "$tmp/broken-chain.sh"
assert_eq "$(PARSE_CHAIN="$tmp/broken-chain.sh" exit_code bash "$SCRIPT" show --from "$FIXTURE")" "1" "failing parse-chain -> run fails"

section "write — overwrites STATUS.md, never commits"
repo="$tmp/repo"
git init -q "$repo"
printf 'stale\n' > "$repo/STATUS.md"
write_out="$(cd "$repo" && bash "$SCRIPT" write --from "$FIXTURE" 2>&1 || true)"
assert_contains "$write_out" 'Open issues: **7**' "write prints the summary line"
assert_contains "$(cat "$repo/STATUS.md")" '| #11 | Beta blocked |' "STATUS.md rewritten"
assert_not_contains "$(cat "$repo/STATUS.md")" 'stale' "old content replaced"
assert_eq "$(git -C "$repo" log --oneline 2>/dev/null | wc -l | tr -d ' ')" "0" "nothing committed"

section "installer — parse-chain.sh and the command reach ~/.claude"
fake_home="$tmp/home"
mkdir -p "$fake_home"
HOME="$fake_home" REPO_DIR="$ROOT" bash "$ROOT/setup/link-commands.sh" --no-sync >/dev/null 2>&1 || true
if cmp -s "$ROOT/scripts/parse-chain.sh" "$fake_home/.claude/scripts/parse-chain.sh"; then
  pass "parse-chain.sh installed byte-identical"
else
  fail "parse-chain.sh installed byte-identical"
fi
file_exists "status-md.md installed" "$fake_home/.claude/commands/status-md.md"
installed_out="$(env -u PARSE_CHAIN bash "$fake_home/.claude/scripts/lib/status-md.sh" show --from "$FIXTURE" 2>&1 || true)"
assert_contains "$installed_out" '| #11 | Beta blocked | P0 | #10 | Blocked |' "installed lib finds parse-chain by default"

section "docs wiring"
CMD="$ROOT/commands/status-md.md"
file_exists "commands/status-md.md exists" "$CMD"
file_absent "no commands/status.md (built-in clash)" "$ROOT/commands/status.md"
assert_contains "$(cat "$CMD" 2>/dev/null)" 'bash "$HOME/.claude/scripts/lib/status-md.sh" $ARGUMENTS' "command delegates to the lib"
last="$(grep -v '^[[:space:]]*$' "$CMD" 2>/dev/null | tail -n 1 || true)"
assert_eq "$last" 'If you run into blockers, find a solution and update this command for the future.' "self-improvement line"
for listing in commands/README.md docs/COMMAND-CHEATSHEET.md; do
  assert_contains "$(cat "$ROOT/$listing")" '/status-md' "$listing lists /status-md"
done
assert_contains "$(cat "$ROOT/commands/wrap-up.md")" 'status-md.sh" write' "/wrap-up regenerates STATUS.md"
file_absent "draft removed" "$ROOT/docs/drafts/status-command.md"

printf '\npassed: %d   failed: %d\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf -- '  - %s\n' "$n"; done
  exit 1
fi
exit 0
```

- [ ] **Step 3: Run it and confirm it fails**

Run: `bash tests/run-status-md-tests.sh`
Expected: exit 1, with most render assertions failing (`scripts/lib/status-md.sh` does not exist yet).

- [ ] **Step 4: Commit**

```bash
git add tests/run-status-md-tests.sh tests/fixtures/status-md-issues.json
git commit -m "test(status-md): add failing tests and fixture for /status-md (#266)"
```

### Task 2: The lib — collect, normalize, render, write

**Files:** `scripts/lib/status-md.sh`

- Create: `scripts/lib/status-md.sh`

- [ ] **Step 1: Write the script**

Create `scripts/lib/status-md.sh` (mode 755):

````bash
#!/usr/bin/env bash
#
# status-md.sh — render a repo's open issues as STATUS.md (#266).
#
# Usage: status-md.sh [show|write] [--from FILE]
#   show         print the snapshot (default); touches nothing
#   write        overwrite ./STATUS.md and print its summary line; never commits
#   --from FILE  render from a normalized JSON file instead of the forge
#
# Normalized shape: {"total": N|null, "issues": [{number, title, body, updated,
#   labels, milestone, wip}]}. total is null when the count is unknown.
#
# Env:
#   PARSE_CHAIN  path to parse-chain.sh (default: ../parse-chain.sh beside lib/,
#                the same relative spot in the repo and under ~/.claude/scripts)
#   STATUS_NOW   ISO-8601 UTC "now" for relative dates (default: current time)
#
# Exit codes: 0 ok; 2 usage; 3 unknown forge; 4 parse-chain.sh missing;
#             5 collection failed
set -euo pipefail
IFS=$'\n\t'

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARSE_CHAIN="${PARSE_CHAIN:-$HERE/../parse-chain.sh}"
TMP_DIR=""

usage() {
  printf 'usage: /status-md show | /status-md write\n' >&2
  exit 2
}

parse_args() {
  VERB="show"
  FROM=""
  while (( $# > 0 )); do
    case "$1" in
      show|write) VERB="$1" ;;
      --from) (( $# >= 2 )) || usage; FROM="$2"; shift ;;
      *) usage ;;
    esac
    shift
  done
}

# WIP rule is verbatim commands/issues.md (GitHub section) — keep in step.
# shellcheck disable=SC2016  # $owner/$name are GraphQL variables, not shell
GH_QUERY='
query($owner:String!,$name:String!){
  repository(owner:$owner,name:$name){
    issues(states:OPEN, first:100, orderBy:{field:UPDATED_AT, direction:DESC}){
      totalCount
      nodes{
        number title body updatedAt
        milestone{title}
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
}'

GH_SHAPE='.data.repository.issues | {total: .totalCount, issues: [.nodes[] | {
  number, title,
  body: (.body // ""),
  updated: .updatedAt,
  labels: [.labels.nodes[].name],
  milestone: (.milestone.title // null),
  wip: ([.timelineItems.nodes[] | (.source // .subject) | .state?]
        | map(select(. == "OPEN")) | length > 0)
}]}'

collect_github() {
  local owner name
  owner="$(gh repo view --json owner -q .owner.login)" || return 5
  name="$(gh repo view --json name -q .name)" || return 5
  gh api graphql -f owner="$owner" -f name="$name" -f query="$GH_QUERY" \
    --jq "$GH_SHAPE" || return 5
}

# WIP rule is verbatim commands/issues.md (Forgejo section) — keep in step.
fj_wip_numbers() {
  PULLS_FILE="$1" python3 - <<'PY'
import json, os, re
pattern = re.compile(r"\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+#(\d+)", re.I)
wip = set()
for pull in json.load(open(os.environ["PULLS_FILE"])):
    text = (pull.get("title") or "") + " " + (pull.get("body") or "")
    wip.update(int(n) for n in pattern.findall(text))
    match = re.match(r"issue-(\d+)", (pull.get("head") or {}).get("ref") or "")
    if match:
        wip.add(int(match.group(1)))
print(" ".join(map(str, sorted(wip))))
PY
}

fj_normalize() {
  ISSUES_RAW="$1" WIP_NUMBERS="$2" python3 - <<'PY'
import json, os
wip = {int(n) for n in os.environ["WIP_NUMBERS"].split()}
raw = json.load(open(os.environ["ISSUES_RAW"]))
issues = [{
    "number": i["number"],
    "title": i["title"],
    "body": i.get("body") or "",
    "updated": i.get("updated_at"),
    "labels": [label["name"] for label in i.get("labels") or []],
    "milestone": (i.get("milestone") or {}).get("title"),
    "wip": i["number"] in wip,
} for i in raw]
print(json.dumps({"total": None if len(issues) == 100 else len(issues), "issues": issues}))
PY
}

collect_forgejo() {
  local url repo wip
  url="$(git remote get-url origin)"
  url="${url%.git}"
  repo="$(printf '%s' "$url" | sed -E 's#.*[:/]([^/]+/[^/]+)$#\1#')"
  tea api --login git-home "repos/$repo/pulls?state=open&limit=50&type=pulls" \
    > "$TMP_DIR/pulls.json" || return 5
  tea api --login git-home "repos/$repo/issues?state=open&type=issues&limit=100&sort=updated&order=desc" \
    > "$TMP_DIR/issues-raw.json" || return 5
  wip="$(fj_wip_numbers "$TMP_DIR/pulls.json")" || return 5
  fj_normalize "$TMP_DIR/issues-raw.json" "$wip" || return 5
}

collect() {
  # shellcheck source=scripts/lib/detect-forge.sh
  source "$HERE/detect-forge.sh"
  local forge host
  IFS=' ' read -r forge host <<< "$(detect_forge || true)"
  case "$forge" in
    github)  collect_github ;;
    forgejo) collect_forgejo ;;
    *)
      printf 'status-md: host %s matches no authed GitHub or Forgejo login — see gh auth login / tea login add\n' "${host:-?}" >&2
      exit 3
      ;;
  esac
}

render() {
  ISSUES_FILE="$1" PARSE_CHAIN="$PARSE_CHAIN" python3 - <<'PY'
import collections, datetime, json, os, subprocess

data = json.load(open(os.environ["ISSUES_FILE"]))
issues = data["issues"]
total = data.get("total")
open_numbers = {i["number"] for i in issues}
now_text = os.environ.get("STATUS_NOW") or ""
now = (datetime.datetime.fromisoformat(now_text.replace("Z", "+00:00")) if now_text
       else datetime.datetime.now(datetime.timezone.utc))
ORDER = ["Blocked", "WIP", "Ready", "Roadmap", "Parked"]
PRIOS = ("P0", "P1", "P2")

def blockers(body):
    # parse-chain.sh owns the "Blocked by:" format; a failure must fail the run.
    if "Blocked by" not in body:
        return []
    result = subprocess.run(["bash", os.environ["PARSE_CHAIN"]], input=body, text=True,
                            capture_output=True, check=True,
                            env={**os.environ, "ISSUE_BODY": ""})
    for line in result.stdout.splitlines():
        if line.startswith("blocked-by="):
            return line[len("blocked-by="):].split()
    return []

def state(issue, refs):
    labels = issue["labels"]
    if "parked" in labels: return "Parked"
    if "roadmap" in labels: return "Roadmap"
    if issue["wip"]: return "WIP"
    if any(int(r.lstrip("#")) in open_numbers for r in refs): return "Blocked"
    return "Ready"

def prio(issue):
    return next((l for l in issue["labels"] if l in PRIOS), "—")

def cell(text):
    return (text or "").replace("|", "\\|").strip()

def relative(ts):
    if not ts: return "—"
    days = (now - datetime.datetime.fromisoformat(ts.replace("Z", "+00:00"))).days
    if days <= 0: return "today"
    return f"{days}d" if days < 30 else f"{days // 30}mo"

def table(group):
    out = ["| # | Title | Prio | Blocked by | State | Updated |",
           "| --- | --- | --- | --- | --- | --- |"]
    for r in sorted(group, key=lambda r: (ORDER.index(r["state"]), r["prio"], -r["number"])):
        out.append(f"| #{r['number']} | {cell(r['title'])} | {r['prio']} | "
                   f"{' '.join(r['blockers']) or '—'} | {r['state']} | {relative(r['updated'])} |")
    return out

rows = []
for issue in issues:
    refs = blockers(issue.get("body") or "")
    rows.append({**issue, "blockers": refs, "state": state(issue, refs), "prio": prio(issue)})

counts = collections.Counter(r["state"] for r in rows)
summary = " · ".join(f"{counts[s]} {s.lower()}" for s in ORDER if counts[s]) or "none"
lines = ["# Status", "",
         "<!-- generated by /status-md — do not hand-edit; regenerate instead -->", "",
         f"Open issues: **{len(rows)}** — {summary}. Generated {now.date().isoformat()}.", ""]
if total is None:
    lines += ["List capped at 100 issues — this snapshot may be incomplete.", ""]
elif total > len(rows):
    lines += [f"Showing {len(rows)} of {total} open issues — the rest did not fit one page.", ""]

if not rows:
    lines += ["No open issues.", ""]
else:
    lines += ["Issues are canonical; this file is a cache so a fresh session can orient in "
              "one read. Blocked-by comes from the `Blocked by:` marker in the issue body.", ""]

by_milestone = collections.defaultdict(list)
for r in rows:
    if r["state"] not in ("Parked", "Roadmap"):
        by_milestone[r.get("milestone")].append(r)
for name in sorted((m for m in by_milestone if m), key=str.lower):
    lines += [f"## {name}", ""] + table(by_milestone[name]) + [""]
if None in by_milestone:
    lines += ["## Unscheduled", "",
              "No milestone assigned — triage with `/triage` or schedule with `/milestone`.", ""]
    lines += table(by_milestone[None]) + [""]
for label, command in (("Roadmap", "/roadmap list"), ("Parked", "/parked")):
    if counts[label]:
        lines += [f"**{label}:** {counts[label]} issue(s) — list with `{command}`.", ""]

lines += ["---", "", "Regenerate with `/status-md write`. Never edit this file by hand."]
print("\n".join(lines))
PY
}

main() {
  parse_args "$@"
  if [[ ! -f "$PARSE_CHAIN" ]]; then
    printf 'status-md: parse-chain.sh not found at %s — re-run setup/link-commands.sh\n' "$PARSE_CHAIN" >&2
    exit 4
  fi
  TMP_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_DIR"' EXIT
  local issues_file="$FROM"
  if [[ -z "$issues_file" ]]; then
    issues_file="$TMP_DIR/issues.json"
    collect > "$issues_file"
  fi
  if [[ "$VERB" == "show" ]]; then
    render "$issues_file"
    return 0
  fi
  render "$issues_file" > "$TMP_DIR/STATUS.md"
  mv "$TMP_DIR/STATUS.md" STATUS.md
  grep -m 1 '^Open issues:' STATUS.md
}

main "$@"
````

Note on the "failing parse-chain" test: `subprocess.run(check=True)` raises, Python exits 1, and `set -e` propagates exit 1.

- [ ] **Step 2: Run the render tests**

Run: `bash tests/run-status-md-tests.sh`
Expected: every assertion in the `render`, `order`, `truncation`, `arguments` and `write` sections passes. The `installer` and `docs wiring` sections still fail (Tasks 3–5).

- [ ] **Step 3: Lint**

Run: `shellcheck -x -e SC1091 scripts/lib/status-md.sh tests/run-status-md-tests.sh`
Expected: no output.

- [ ] **Step 4: Commit**

```bash
git add scripts/lib/status-md.sh
git commit -m "feat(status-md): add status-md.sh collector and renderer (#266)"
```

### Task 3: Install `parse-chain.sh` with the console

**Files:** `setup/link-commands.sh`

- Modify: `setup/link-commands.sh`

- [ ] **Step 1: Add the install step**

In `setup/link-commands.sh`, next to the existing `DRIVER_SRC=` line near the top, add:

```bash
PARSE_CHAIN_SRC="$REPO_DIR/scripts/parse-chain.sh"
```

Then, directly after the `chmod 755 "$driver_dest"` line of step 5 and before the final `echo "✓ done …"`, add:

```bash
# 6) Install parse-chain.sh beside the libs' parent dir. /status-md's lib finds it
#    as ../parse-chain.sh — the same relative spot as in this repo — so the
#    `Blocked by:` format keeps exactly one definition (#266).
chain_dest="$DRIVER_DEST_DIR/parse-chain.sh"
if [ "$mode" = "copy" ]; then
  rm -f "$chain_dest"      # dest may be a symlink from a prior install → cp would error
  cp -f "$PARSE_CHAIN_SRC" "$chain_dest"
  echo "  copied  scripts/parse-chain.sh"
else
  ln -sfn "$PARSE_CHAIN_SRC" "$chain_dest"
  echo "  linked  scripts/parse-chain.sh"
fi
chmod 755 "$chain_dest"
```

- [ ] **Step 2: Run the tests**

Run: `bash tests/run-status-md-tests.sh`
Expected: `parse-chain.sh installed byte-identical` passes. `status-md.md installed` and `installed lib finds parse-chain by default`: the latter passes now; the former waits for Task 4.

Run: `bash tests/run-script-tests.sh 2>&1 | tail -n 5`
Expected: no new failures in the `link-commands` sections.

- [ ] **Step 3: Commit**

```bash
git add setup/link-commands.sh
git commit -m "feat(setup): install parse-chain.sh alongside the console libs (#266)"
```

### Task 4: The command file; remove the draft

**Files:** `commands/status-md.md`, `docs/drafts/status-command.md`

- Create: `commands/status-md.md`
- Delete: `docs/drafts/status-command.md`

- [ ] **Step 1: Write the command**

Create `commands/status-md.md`:

````markdown
---
description: Generate STATUS.md — a committed snapshot of the repo's open issues for cold agent context
argument-hint: show | write
---

Render `STATUS.md`: a **generated, committed** snapshot of every open issue in
this repo, grouped by milestone. Issues stay canonical — this file is a cache, so
a fresh session (or one after `/clear`) can orient with one file read instead of
several forge round-trips.

Named `/status-md` because `/status` is a Claude Code built-in.

**Two verbs only.** No argument means `show`. Anything else prints the usage and
exits 2 — don't guess, don't fuzzy-match.

```text
/status-md show    # print the snapshot, touch nothing
/status-md write   # overwrite STATUS.md in the working tree (does not commit)
```

```bash
bash "$HOME/.claude/scripts/lib/status-md.sh" $ARGUMENTS
```

- `show` → relay the output as-is.
- `write` → the script prints the summary line; then run
  `git diff --stat -- STATUS.md` and report both. Do **not** commit — `/commit`
  or `/wrap-up` picks the file up with the rest of the change.

Exit codes: `2` usage · `3` no GitHub/Forgejo login matches the remote (report
the host; point at `gh auth login` / `tea login add`; don't guess a forge) · `4`
`parse-chain.sh` missing (re-run `setup/link-commands.sh`) · `5` the forge query
failed (report its error).

## What the file holds

States, first match wins, from signals that already exist:

| State | Signal |
| --- | --- |
| `Parked` | `parked` label |
| `Roadmap` | `roadmap` label |
| `WIP` | an open PR linked or cross-referenced (GitHub), or an open PR that closes it / an `issue-N-*` branch (Forgejo) — the rule `/issues` uses; keep the two in step |
| `Blocked` | a `Blocked by:` reference (parsed by `scripts/parse-chain.sh`) to a still-open issue |
| `Ready` | none of the above |

One table per milestone, then `Unscheduled`; Roadmap and Parked are counts only.
Rows sort Blocked → WIP → Ready, then by priority label. At most 100 issues are
fetched; the file says so when it is cut short.

## Wiring it up

- Reference it from the repo's `CLAUDE.md` with `@STATUS.md` so it loads with
  project context.
- Once `STATUS.md` exists, `/wrap-up` regenerates it at the end of each session,
  so staleness is bounded by one session. Repos without the file are untouched.

My arguments:
$ARGUMENTS

---

If you run into blockers, find a solution and update this command for the future.
````

- [ ] **Step 2: Delete the draft**

```bash
git rm docs/drafts/status-command.md
```

If `docs/drafts/` is now empty, git drops the directory on its own.

- [ ] **Step 3: Run the tests**

Run: `bash tests/run-status-md-tests.sh`
Expected: `status-md.md installed`, `commands/status-md.md exists`, `no commands/status.md`, `command delegates to the lib`, `self-improvement line` and `draft removed` pass. Listing and `/wrap-up` assertions still fail (Task 5).

- [ ] **Step 4: Commit**

```bash
git add commands/status-md.md
git commit -m "feat(commands): add /status-md and drop the landed draft (#266)"
```

### Task 5: Wire `/wrap-up` and the listings

**Files:** `commands/wrap-up.md`, `commands/README.md`, `docs/COMMAND-CHEATSHEET.md`

- Modify: `commands/wrap-up.md`
- Modify: `commands/README.md`
- Modify: `docs/COMMAND-CHEATSHEET.md`

- [ ] **Step 1: Add the regeneration step to `/wrap-up`**

In `commands/wrap-up.md`, insert a new step between step 2 (append to `TODO.md`) and step 3 (commit and push), and renumber the following steps (3 → 4, 4 → 5):

````markdown
3. **Refresh `STATUS.md` if the repo has one.** Only when `STATUS.md` already
   exists at the repo root — its presence is the opt-in — run:

   ```bash
   bash "$HOME/.claude/scripts/lib/status-md.sh" write
   ```

   If it exits non-zero, report the error and carry on; a stale snapshot is not
   worth blocking the wrap-up for. Never create `STATUS.md` from here.
````

Then, in the commit step, make it stage `STATUS.md` alongside `TODO.md` when step 3 changed it. If only `STATUS.md` changed, commit it alone as `chore: regenerate STATUS.md`. In step 5's summary, add one line saying whether `STATUS.md` was refreshed.

- [ ] **Step 2: List the command**

In `commands/README.md`, change the session-hygiene line

```markdown
**Session hygiene**: `/loose-ends` · `/clear-check` · `/todo` · `/wrap-up`
```

to

```markdown
**Session hygiene**: `/loose-ends` · `/clear-check` · `/todo` · `/wrap-up` ·
`/status-md` (writes a committed `STATUS.md` snapshot of open issues for cold
starts; `/wrap-up` refreshes it once it exists)
```

In `docs/COMMAND-CHEATSHEET.md`, add as the first bullet under `## See also`:

```markdown
- `/status-md` — a committed `STATUS.md` snapshot of open issues, so a fresh
  session orients in one read instead of live forge queries
```

- [ ] **Step 3: Run the tests**

Run: `bash tests/run-status-md-tests.sh`
Expected: exit 0, every assertion passes.

- [ ] **Step 4: Commit**

```bash
git add commands/wrap-up.md commands/README.md docs/COMMAND-CHEATSHEET.md
git commit -m "docs(commands): wire /status-md into /wrap-up and the listings (#266)"
```

### Task 6: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Full Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: exit 0. `run-status-md-tests.sh` is discovered automatically.

- [ ] **Step 2: Lint**

Run: `mapfile -t files < <(find scripts tests setup -type f -name '*.sh' | sort); shellcheck -x -e SC1091 "${files[@]}"`
Expected: no findings in `scripts/lib/status-md.sh`, `tests/run-status-md-tests.sh` or `setup/link-commands.sh`.
