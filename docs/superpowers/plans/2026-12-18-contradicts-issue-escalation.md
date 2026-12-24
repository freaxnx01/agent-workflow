# Contradicts-issue escalation (#388) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** In headless `/enrich`, an assumption tagged `[contradicts-issue]` routes the issue to `needs-human` and withholds `ai-implement`, at any confidence and even under `--accept-low`. Attended quick mode writes the tag and changes nothing else.

**Architecture:** A new sourced library, `scripts/lib/assumptions-gate.sh`, with one query function, `assumptions_escalations <yes|no>`. It reads an Assumptions block on stdin and prints `<id> <reason>` for each entry that must escalate: `blocked` (⛔), `contradicts-issue`, or `low` (only when accept-low is `no`). `commands/enrich.md` defines the tag in the quick-mode Assumptions format. Its headless section lists the tag as a trigger and runs the gate before Step 6. `setup/link-commands.sh` already installs every `scripts/lib/*.sh` into `~/.claude/scripts/lib/`, so the installer does not change.

**Tech Stack:** Bash 5, awk (must run under mawk and gawk), `shellcheck`.

**Spec:** `docs/superpowers/specs/2026-12-18-contradicts-issue-escalation-design.md`

**Global Constraints:**

- **Tag syntax, exact:** `[contradicts-issue]`, placed directly after the confidence marker, as in `- **A2** [med] [contradicts-issue] …`.
- **Entry head:** a list line matching `- **A<n>**`. An optional `⛔` may come before the id. Markers are that prefix plus the run of `[...]` / `⛔` tokens directly after the id. Text after that run, and continuation lines, are never read. Fenced lines are ignored.
- **Output order per entry:** `blocked`, then `contradicts-issue`, then `low`, one line each, formatted `A<n> <reason>`.
- **Return codes:** `0` always on valid input; `2` when the argument is not exactly `yes` or `no`, with a message on stderr.
- **Do not change** `scripts/autopilot.sh`. It already stops on `needs-human` at `scripts/autopilot.sh:373-376`.
- **Do not change** the existing `[low]` bullet text in `commands/enrich.md` (``- **any `[low]`-confidence assumption** — unless `$ACCEPT_LOW` is `yes` ``). `tests/run-enrich-headless-doc-tests.sh` greps it verbatim.
- **No H2 headings in this plan's fenced blocks.** The plan is inlined into the issue body.
- **Do not edit `CHANGELOG.md`.** git-cliff generates it.

---

### Task 1: The assumptions gate library, test-first

**Files:** `scripts/lib/assumptions-gate.sh`, `tests/run-assumptions-gate-tests.sh`, `tests/fixtures/assumptions/sandbox-13.md`, `tests/fixtures/assumptions/quoted-markers.md`, `tests/fixtures/assumptions/low-only.md`, `tests/fixtures/assumptions/blocked.md`

- Create: `tests/fixtures/assumptions/sandbox-13.md`
- Create: `tests/fixtures/assumptions/quoted-markers.md`
- Create: `tests/fixtures/assumptions/low-only.md`
- Create: `tests/fixtures/assumptions/blocked.md`
- Create: `tests/run-assumptions-gate-tests.sh`
- Create: `scripts/lib/assumptions-gate.sh`

- [ ] **Step 1: Write the fixtures**

`tests/fixtures/assumptions/sandbox-13.md`. This is the agent-action-sandbox#13 shape: a `[med]` entry that says the issue's premise is false.

```markdown
- **A1** [high] Docs-only change to `README.md`; no workflow is edited.
  Rejected: adding a status badge. The issue only asks for prose.
- **A2** [med] [contradicts-issue] The issue asks the docs to name
  `dind-smoke.yml` as the repo's test gate, but the workflow is manual-only.
  Rejected: documenting it as the gate. `.github/workflows/dind-smoke.yml:1-4`
  says it is not part of the agent pipeline, and `main` is unprotected.
```

`tests/fixtures/assumptions/quoted-markers.md`. No entry escalates. The markers appear only in evidence prose and inside a fence.

```markdown
- **A1** [high] Keep the `[low]` routing as written; only add a bullet.
  Rejected: renaming `[contradicts-issue]` to `[premise]`. A ⛔ entry is
  unrelated here.
- **A2** [med] Tests live in `tests/run-assumptions-gate-tests.sh`.
  Rejected: a doc-only check.
~~~
- **A9** [low] [contradicts-issue] fenced example, never read
~~~
```

`tests/fixtures/assumptions/low-only.md`:

```markdown
- **A1** [low] Default timeout of 30 minutes; the repo gives no signal.
  Rejected: 60 minutes.
```

`tests/fixtures/assumptions/blocked.md`:

```markdown
- **A1** [high] Reuse the existing label registry.
- ⛔ **A2** [med] Blocked: rotating the deploy key is a one-way door.
```

- [ ] **Step 2: Write the failing test runner**

`tests/run-assumptions-gate-tests.sh`:

```bash
#!/usr/bin/env bash
#
# run-assumptions-gate-tests.sh — Layer-1 tests for
# scripts/lib/assumptions-gate.sh (#388): which Assumptions entries hand a
# headless /enrich run to needs-human.
#
# Usage: tests/run-assumptions-gate-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIX="$ROOT/tests/fixtures/assumptions"

PASS=0
FAIL=0
FAIL_NAMES=()

pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: [$2] | actual: [$3]"; fi
}

# shellcheck source=../scripts/lib/assumptions-gate.sh
source "$ROOT/scripts/lib/assumptions-gate.sh"

gate() { assumptions_escalations "$1" < "$2"; }

assert_eq "sandbox#13: [med] + contradiction escalates" \
  'A2 contradicts-issue' "$(gate no "$FIX/sandbox-13.md")"
assert_eq "sandbox#13: --accept-low does not loosen a contradiction" \
  'A2 contradicts-issue' "$(gate yes "$FIX/sandbox-13.md")"
assert_eq "a [high] contradiction escalates too" \
  'A1 contradicts-issue' \
  "$(printf -- '- **A1** [high] [contradicts-issue] The premise is false.\n' | assumptions_escalations no)"
assert_eq "markers quoted in prose or a fence do not escalate" \
  '' "$(gate no "$FIX/quoted-markers.md")"
assert_eq "[low] escalates without accept-low" \
  'A1 low' "$(gate no "$FIX/low-only.md")"
assert_eq "[low] passes with accept-low" \
  '' "$(gate yes "$FIX/low-only.md")"
assert_eq "a ⛔ entry escalates even with accept-low" \
  'A2 blocked' "$(gate yes "$FIX/blocked.md")"
assert_eq "one entry with several markers lists each reason in order" \
  $'A3 blocked\nA3 contradicts-issue\nA3 low' \
  "$(printf -- '- ⛔ **A3** [low] [contradicts-issue] Both.\n' | assumptions_escalations no)"

rc=0
assumptions_escalations maybe < /dev/null 2>/dev/null || rc=$?
assert_eq "an accept-low value other than yes|no is a usage error" '2' "$rc"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then
  printf 'failed: %s\n' "${FAIL_NAMES[@]}"
  exit 1
fi
```

Run `chmod +x tests/run-assumptions-gate-tests.sh`.

- [ ] **Step 3: Run it and watch it fail**

Run: `bash tests/run-assumptions-gate-tests.sh`
Expected: the run fails at `source`, because `scripts/lib/assumptions-gate.sh` does not exist yet.

- [ ] **Step 4: Write the library**

`scripts/lib/assumptions-gate.sh`:

```bash
#!/usr/bin/env bash
#
# assumptions-gate.sh — which entries of an /enrich Assumptions block hand a
# headless run to a human (#388). Sourced by commands/enrich.md's headless mode.
#
# An entry's head is a list line `- **A<n>**`, optionally with a ⛔ before the
# id. Its markers are that ⛔ plus the run of [..] / ⛔ tokens directly after
# the id. Evidence prose is never read, so an entry that quotes `[low]` does
# not escalate. Fenced lines are skipped.
#
# Functions:
#   assumptions_escalations <yes|no>   stdin Assumptions block -> one
#       "A<n> <reason>" line per escalating marker, reasons in the order
#       blocked, contradicts-issue, low. The argument is the accept-low policy:
#       with yes, [low] alone does not escalate; nothing else is loosened.
#       Returns 2 on any other argument. Query.

assumptions_escalations() {
  local accept_low="${1:-}"
  if [[ "$accept_low" != yes && "$accept_low" != no ]]; then
    printf 'assumptions_escalations: accept-low must be yes or no, got "%s"\n' "$accept_low" >&2
    return 2
  fi
  awk -v accept_low="$accept_low" '
    /^[ \t]*(```|~~~)/ { fenced = !fenced; next }
    fenced { next }
    match($0, /^[ \t]*[-*][ \t]+(⛔[ \t]*)?\*\*A[0-9]+\*\*/) {
      markers = substr($0, RSTART, RLENGTH)
      rest = substr($0, RSTART + RLENGTH)
      match(markers, /A[0-9]+/)
      id = substr(markers, RSTART, RLENGTH)
      while (match(rest, /^[ \t]*(\[[a-z-]+\]|⛔)/)) {
        markers = markers substr(rest, RSTART, RLENGTH)
        rest = substr(rest, RSTART + RLENGTH)
      }
      if (index(markers, "⛔")) print id " blocked"
      if (index(markers, "[contradicts-issue]")) print id " contradicts-issue"
      if (accept_low == "no" && index(markers, "[low]")) print id " low"
    }'
}
```

- [ ] **Step 5: Run the tests and watch them pass**

Run: `bash tests/run-assumptions-gate-tests.sh`
Expected: `9 passed, 0 failed`.

If `mawk` (the default `awk` on Ubuntu runners) is installed, run the suite again with it as `awk`:

```bash
d=$(mktemp -d); ln -s "$(command -v mawk)" "$d/awk"
PATH="$d:$PATH" bash tests/run-assumptions-gate-tests.sh; rm -rf "$d"
```

Expected: the same `9 passed, 0 failed`.

- [ ] **Step 6: Lint**

Run: `shellcheck -x -e SC1091 scripts/lib/assumptions-gate.sh tests/run-assumptions-gate-tests.sh`
Expected: no output.

- [ ] **Step 7: Commit**

```bash
git add scripts/lib/assumptions-gate.sh tests/run-assumptions-gate-tests.sh tests/fixtures/assumptions/
git commit -m "feat(enrich): add the assumptions gate for headless escalation (#388)"
```

### Task 2: Define the category and route it in commands/enrich.md

**Files:** `commands/enrich.md`, `tests/run-enrich-headless-doc-tests.sh`

- Modify: `commands/enrich.md`
- Modify: `tests/run-enrich-headless-doc-tests.sh`

- [ ] **Step 1: Write the failing doc assertions**

In `tests/run-enrich-headless-doc-tests.sh`, add a `#388` block directly before the final pass/fail summary. Reuse the `$section` and `$policy` variables the file already builds, and add a `quick` variable for the `## Quick mode` section:

```bash
# --- #388: assumptions that contradict the issue ------------------------------

quick="$(awk '/^## Quick mode$/{on=1; print; next} on && /^## /{exit} on{print}' "$DOC")"

if grep -qF '**Assumptions that contradict the issue.**' <<< "$quick"; then
  pass "quick mode defines the contradicts-issue category"
else
  fail "quick mode defines the contradicts-issue category"
fi

if grep -qE '^- \*\*A[0-9]+\*\* \[med\] \[contradicts-issue\] ' <<< "$quick"; then
  pass "the category has a [med] example in the Assumptions format"
else
  fail "the category has a [med] example in the Assumptions format"
fi

if grep -qF 'Attended quick mode writes the tag and shows the entry like any other; it routes nothing.' <<< "$quick"; then
  pass "attended quick mode is unchanged"
else
  fail "attended quick mode is unchanged"
fi

# shellcheck disable=SC2016  # doc text
if grep -qF -- '- **an assumption tagged `[contradicts-issue]`**, at any confidence' <<< "$section"; then
  pass "headless routes [contradicts-issue] at any confidence"
else
  fail "headless routes [contradicts-issue] at any confidence"
fi

if grep -qF 'assumptions-gate.sh' <<< "$section" && grep -qF 'assumptions_escalations' <<< "$section"; then
  pass "headless decides the marker triggers with the gate"
else
  fail "headless decides the marker triggers with the gate"
fi

# shellcheck disable=SC2016  # doc text
if grep -qF '`[contradicts-issue]`' <<< "$policy"; then
  pass "under the policy, [contradicts-issue] still escalates"
else
  fail "under the policy, [contradicts-issue] still escalates"
fi

if grep -qF 'An empty result never overrides an entry the run can see' <<< "$section"; then
  pass "the gate only adds escalations, never removes one"
else
  fail "the gate only adds escalations, never removes one"
fi
```

- [ ] **Step 2: Run it and watch the new checks fail**

Run: `bash tests/run-enrich-headless-doc-tests.sh`
Expected: the 7 new checks fail, and every existing check passes.

- [ ] **Step 3: Define the category in Quick mode**

In `commands/enrich.md`, in `## Quick mode`, directly after the paragraph that starts `Confidence is \`[high]\`/\`[med]\`/\`[low]\``, insert:

````markdown
**Assumptions that contradict the issue.** When the repo shows that what the
issue asks for is wrong (its premise conflicts with the code, a file header, or
the repo's settings), tag the entry `[contradicts-issue]`, directly after its
confidence marker. This is a category, not a confidence level. The enricher can
be certain of the contradiction and still not be the one to overrule the issue
(#388). Example, from the first live autopilot run (agent-action-sandbox#13):

```markdown
- **A2** [med] [contradicts-issue] The issue asks the docs to name
  `dind-smoke.yml` as the repo's test gate, but the workflow is manual-only.
  Rejected: documenting it as the gate. `.github/workflows/dind-smoke.yml:1-4`
  says it is not part of the agent pipeline, and `main` is unprotected.
```

Attended quick mode writes the tag and shows the entry like any other; it routes nothing. Only [headless mode](#headless-mode) acts on it.
````

- [ ] **Step 4: Add the headless trigger and the gate**

In `## Headless mode`, add a bullet to the trigger list directly after the `[low]` bullet, leaving the `[low]` bullet's text unchanged:

```markdown
- **an assumption tagged `[contradicts-issue]`**, at any confidence (see
  [Quick mode](#quick-mode)): `--accept-low` does not loosen it,
```

After the paragraph that starts ``\`[low]\` routing to a human follows #252``, insert:

````markdown
`[contradicts-issue]` routes at any confidence for a different reason.
Reviewing the Assumptions block asynchronously can catch a wrong guess, but a
finding that the issue itself is wrong needs the issue's author before anyone
builds it. It is one concrete answer to #252.

Check the marker triggers (⛔, `[low]`, `[contradicts-issue]`) with the gate
as well as by reading the block. Write the Assumptions entries to
`assumptions.md` before Step 6, then run:

```bash
source "$HOME/.claude/scripts/lib/assumptions-gate.sh"
assumptions_escalations no < assumptions.md | tee escalations.txt
```

Pass `yes` instead of `no` when `$ACCEPT_LOW` is `yes`. Any line in
`escalations.txt` means escalate; each names an entry and its reason. The gate
only adds escalations. An empty result never overrides an entry the run can see
is a one-way door, Blocked, `[low]` (without accept-low) or a contradiction of
the issue, even when its marker is written out of position. `size:l` comes from
Step 5.6, not from the gate. If the call exits non-zero, follow
[Never wait](#never-wait).
````

- [ ] **Step 5: Keep the category under the Accept-low policy**

In `### Accept-low policy`, directly after the bullet that starts `- A **one-way door** or a **⛔ Blocked** entry still triggers`, add:

```markdown
- An entry tagged **`[contradicts-issue]`** still escalates too: a
  contradiction is not a confidence level.
```

- [ ] **Step 6: Run the doc tests and watch them pass**

Run: `bash tests/run-enrich-headless-doc-tests.sh`
Expected: every check passes, the 7 new ones included.

- [ ] **Step 7: Commit**

```bash
git add commands/enrich.md tests/run-enrich-headless-doc-tests.sh
git commit -m "fix(enrich): escalate headless runs on assumptions that contradict the issue (#388)"
```

### Task 3: Bring the other trigger lists in line

**Files:** `docs/AUTOPILOT.md`, `docs/glossary.md`, `scripts/lib/autopilot-config.sh`

- Modify: `docs/AUTOPILOT.md`
- Modify: `docs/glossary.md`
- Modify: `scripts/lib/autopilot-config.sh`

- [ ] **Step 1: docs/AUTOPILOT.md**

In `## Letting \`[low]\` assumptions through, per repo`, replace:

```markdown
**One-way doors and ⛔ Blocked items still go to `needs-human`**: the policy
loosens `[low]` and nothing else (#550).
```

with:

```markdown
**One-way doors, ⛔ Blocked items and `[contradicts-issue]` entries still go to
`needs-human`**: the policy loosens `[low]` and nothing else (#550, #388).
```

In the log-line table, replace the `needs-human` row's explanation with:

```markdown
| `needs-human` | The enrich session hit a one-way door, a ⛔ Blocked item, a `[contradicts-issue]` assumption, or a `[low]` assumption (the last only on a repo without `accept_low=`) and handed it over |
```

- [ ] **Step 2: docs/glossary.md**

In `## Assumptions block`, replace `The unit of async review: scan \`[low]\` entries first, skim the rest.` with:

```markdown
An entry that finds the issue's own premise wrong is tagged
`[contradicts-issue]` after its confidence marker. Headless `/enrich` hands
those to a human at any confidence (#388).

The unit of async review: scan `[contradicts-issue]` and `[low]` entries first,
skim the rest.
```

- [ ] **Step 3: scripts/lib/autopilot-config.sh**

In the header comment, replace:

```bash
# one-way doors and ⛔ items still go to needs-human. The repo must also have a
```

with:

```bash
# one-way doors, ⛔ items and [contradicts-issue] entries (#388) still go to
# needs-human. The repo must also have a
```

Comment-only change. Do not touch any code line.

- [ ] **Step 4: Commit**

```bash
git add docs/AUTOPILOT.md docs/glossary.md scripts/lib/autopilot-config.sh
git commit -m "docs(autopilot): list contradicts-issue among the needs-human triggers (#388)"
```

### Task 4: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Lint**

Run: `just lint`
Expected: actionlint and shellcheck are clean.

- [ ] **Step 2: Full Layer-1 suite**

Run: `just test`
Expected: every runner passes, including the discovered `tests/run-assumptions-gate-tests.sh`.

- [ ] **Step 3: Acceptance check**

Confirm each Acceptance Criterion against the diff:
- The headless trigger list and the gate route `[contradicts-issue]` to `needs-human` at any confidence.
- `commands/enrich.md` defines the category with the sandbox#13 example.
- `tests/fixtures/assumptions/sandbox-13.md` (`[med]` + contradiction) escalates, with and without accept-low.
- The quick-mode text and the doc assertion show that attended quick mode routes nothing.
