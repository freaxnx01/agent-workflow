# Subscription usage in `/route` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/route` shows the weekly Claude usage the operator states and prefers cheaper routes when usage is high.

**Architecture:** A pure Bash function maps used percent and hours to reset to `ok`, `high` or `unknown`. The GitHub section of `commands/route.md` asks for the figure, calls the function and adjusts its recommendation. `setup/link-commands.sh` installs every `scripts/lib/*.sh`, so the function needs no installer change.

**Tech Stack:** Bash 5, Markdown command text, the repo's Layer-1 test runner style.

**Spec:** [`docs/superpowers/specs/2026-12-18-subscription-usage-routing-design.md`](https://github.com/freaxnx01/agent-workflow/blob/main/docs/superpowers/specs/2026-12-18-subscription-usage-routing-design.md)

## Global Constraints

- The operator decision of 2026-12-22 supersedes the issue's original text: do not change `scripts/classify-agent.sh`, `scripts/classify-task.sh`, `scripts/autopilot.sh` or anything under `.github/workflows/`.
- Read no credential, call no usage endpoint, store no reading.
- `high` means: at least 80% used and the reset more than 48 hours away, or at least 95% used.
- `unknown` leaves the recommendation exactly as it is today.
- Change only the `## GitHub` section of `commands/route.md`. Keep the heading `### Step 4b — If the route is the agent-workflow, also pick the model`; `docs/model-comparison.md` refers to it.
- Write no `$0`, `$1` or other positional parameter in `commands/route.md`: slash-command rendering substitutes them.
- `shellcheck -x -e SC1091` is clean on both new scripts.

## Review Focus

- A percentage with a leading zero (`08`): must not be read as octal and crash. Task 1.
- A reading from before the last reset (negative hours): must be `unknown`, not `high`. Task 1.
- 80 to 94% used with no reset time given: must be `unknown`, not a guess. Task 1.
- The operator skips the question: the recommendation is today's. Task 2.
- High usage in a repo without `OPENROUTER_API_KEY`: must still fall back to Claude Sonnet. Task 2.

---

### Task 1: Threshold function

**Files:** `scripts/lib/usage-pressure.sh`, `tests/run-usage-pressure-tests.sh`

**Interfaces:**

- Consumes: nothing.
- Produces: `usage_pressure_for <used-percent> <hours-to-reset>`, which prints `ok`, `high` or `unknown` and always returns 0. An empty second argument means the reset is not known. Constants: `USAGE_HIGH_PCT=80`, `USAGE_HIGH_MIN_HOURS=48`, `USAGE_CRITICAL_PCT=95`.

- [ ] **Step 1: Write the failing test** `tests/run-usage-pressure-tests.sh`, executable. Copy the prelude, `ROOT`, the `PASS`/`FAIL` counters, `section`, `pass`, `fail`, `assert_eq`, `assert_has` and the closing summary from `tests/run-plan-size-tests.sh`. Source `$ROOT/scripts/lib/usage-pressure.sh`, then:

```bash
section "usage_pressure_for"
while IFS='|' read -r pct hours want; do
  assert_eq "used='$pct' hours='$hours' -> $want" "$want" "$(usage_pressure_for "$pct" "$hours")"
done <<'CASES'
0|100|ok
79|100|ok
79.9|100|ok
80|49|high
80|48|ok
80%|49|high
94|10|ok
95|1|high
95||high
100|0|high
50||ok
80||unknown
94||unknown
08|100|ok
|100|unknown
abc|100|unknown
-5|100|unknown
80|soon|unknown
96|-3|unknown
50|-3|unknown
CASES
assert_eq "no arguments -> unknown" "unknown" "$(usage_pressure_for)"
```

- [ ] **Step 2: Run** `bash tests/run-usage-pressure-tests.sh`. Expected: FAIL, `scripts/lib/usage-pressure.sh` does not exist.
- [ ] **Step 3: Implement** `usage_pressure_for` in `scripts/lib/usage-pressure.sh`, with a header comment in the style of `scripts/lib/plan-size.sh` that states the thresholds and their source (#192). It is a sourced library: a `#!/usr/bin/env bash` line, no `set` line. Accept a percentage matching `^[0-9]{1,3}(\.[0-9]+)?%?$` and hours matching `^[0-9]+(\.[0-9]+)?$` or empty. Anything else is `unknown`. Truncate decimals and force base 10 (`10#`) before comparing. The arguments must be optional under `set -u`.
- [ ] **Step 4: Run** `bash tests/run-usage-pressure-tests.sh && shellcheck -x -e SC1091 scripts/lib/usage-pressure.sh tests/run-usage-pressure-tests.sh`. Expected: every assertion passes and shellcheck prints nothing.
- [ ] **Step 5: Commit** `feat(route): add usage pressure thresholds`.

---

### Task 2: Use it in `/route`

**Files:** `commands/route.md`, `tests/run-usage-pressure-tests.sh`, `docs/COMMAND-CHEATSHEET.md`, `CHANGELOG.md`

**Interfaces:**

- Consumes: `usage_pressure_for <used-percent> <hours-to-reset>` from Task 1.
- Produces: nothing for later tasks.

- [ ] **Step 1: Write the failing test.** Append to `tests/run-usage-pressure-tests.sh`, before the summary:

```bash
section "/route text"
# The GitHub section only, joined to one line so wrapping does not matter.
github="$(sed -n '/^## GitHub$/,/^## Forgejo$/p' "$ROOT/commands/route.md" | tr '\n' ' ' | tr -s ' ')"
step3b="${github#*### Step 3b}"; step3b="${step3b%%### Step 4 *}"
step5="${github#*### Step 5}"

assert_has "Step 3b exists" '### Step 3b — Check weekly Claude usage' "$github"
assert_has "Step 3b sources the library" 'scripts/lib/usage-pressure.sh' "$step3b"
assert_has "Step 3b calls the function" 'usage_pressure_for' "$step3b"
assert_has "no answer is unknown" 'No answer or "skip" is `unknown`' "$step3b"
assert_has "unknown changes nothing" 'On `ok` or `unknown`, change nothing' "$step3b"
assert_has "high prefers OpenCode" 'instead of `/gh:assign <N> claude`' "$step3b"
assert_has "high drops Opus" 'recommend `model:sonnet` where Step 4b says `model:opus`' "$step3b"
assert_has "existing labels win" 'label already on the issue wins' "$step3b"
assert_has "fallback stays" 'falls back to `agent:claude` + `model:sonnet`' "$step3b"
assert_has "Step 5 prints usage" 'Weekly Claude usage:' "$step5"
if grep -qE '\$[0-9]' "$ROOT/commands/route.md"; then
  fail "route.md has no positional parameters"
else
  pass "route.md has no positional parameters"
fi
```

- [ ] **Step 2: Run** `bash tests/run-usage-pressure-tests.sh`. Expected: the new `/route text` assertions fail, except the positional-parameter one. The Task 1 assertions pass.
- [ ] **Step 3: Add Step 3b** to `commands/route.md`, between Step 3 and `### Step 4 — Map to a route` in the GitHub section, with this text:

````markdown
### Step 3b — Check weekly Claude usage

Every Claude route draws on the weekly subscription limit. Use the figure I
already gave in this session. Otherwise ask me **once** for the weekly line from
`/usage` (percent used and reset time). No answer or "skip" is `unknown`. Never
read a credential or call an endpoint to find it.

Turn the reset time into an ISO timestamp with its UTC offset (it is the next
such date from now), then run this with both placeholders replaced. If I gave no
reset time, pass `""` as the second argument instead:

```bash
source "$HOME/.claude/scripts/lib/usage-pressure.sh"
hours=$(( ($(date -d '<reset ISO timestamp>' +%s) - $(date +%s)) / 3600 ))
usage_pressure_for '<percent used>' "$hours"
```

On `ok` or `unknown`, change nothing in the steps below. On `high`:

- Small or mechanical work: recommend `/gh:implement <N>` with an OpenCode model
  (Step 4b) instead of `/gh:assign <N> claude`.
- Never escalate to Opus: recommend `model:sonnet` where Step 4b says
  `model:opus`.
- The Step 4b caveat moves work to Claude only when it is ambiguous, high-stakes
  or a large refactor.

These hold on `high` too:

- Ambiguous, high-stakes and large-refactor work stays on Claude.
- A repo that cannot run OpenCode still falls back to `agent:claude` +
  `model:sonnet`.
- Work that needs my machine or my eyes stays on `/work`.
- An `agent:*` or `model:*` label already on the issue wins.

Do not suggest postponing the issue. Throttling dispatch is bridge's job.
````

- [ ] **Step 4: Add the usage line to Step 5** of the GitHub section, as the second bullet under "Print:":

```markdown
- `Weekly Claude usage: <percent>, resets <time> (<ok|high>)`, or
  `Weekly Claude usage: unknown`. On `high`, say what it changed in the
  recommendation, or that it changed nothing.
```

- [ ] **Step 5: Update the docs.** In `docs/COMMAND-CHEATSHEET.md`, extend the `/route <N>` bullet with: "Asks for your weekly `/usage` figure and prefers OpenCode over Claude when it is high." In `CHANGELOG.md`, add an `### Added` section above `### Fixed` under `[Unreleased]` (or extend it if it exists): "**route:** `/route` asks for the weekly Claude usage, shows it, and prefers OpenCode and Sonnet over Claude direct-assign and Opus when usage is high (#192)."
- [ ] **Step 6: Run** `bash tests/run-usage-pressure-tests.sh && just test && just lint`. Expected: all pass. If a tool `just lint` needs is missing, run the shellcheck command from Task 1 and say so in the PR.
- [ ] **Step 7: Commit** `feat(route): weigh weekly Claude usage in the recommendation`.
