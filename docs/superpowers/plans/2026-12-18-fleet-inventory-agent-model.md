# Fleet Inventory Agent/Model Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `scripts/migrate-consumers.sh` inventory mode reports, per consumer, the configured agent, model, review model, key forwarding and retry trigger. It also reports the agent/model the pipeline would *effectively* use for an unlabelled attempt-1 issue, flagged `(implicit)` when that differs from the configured agent. Three opt-in flags come with it: `--summary`, `--format json` and `--expect-agent` (#445).

**Architecture:** Stub parsing and effective resolution live in a new sourced lib, `scripts/lib/stub-routing.sh`, as pure functions on stdin. The effective resolution calls the real `classify-agent.sh` and `classify-task.sh` through their existing env seams, so it cannot drift from the pipeline. Defaults come from `$REUSABLE` (`agent-implement.yml`), not from the classifiers' own defaults. `migrate-consumers.sh` appends the new columns after `perms:` on inventory lines only, and adds the new inventory-only flags and inventory-only `gh repo list` discovery.

**Tech Stack:** bash 5, awk, jq, gh (mocked in tests).

**Spec:** `docs/superpowers/specs/2026-12-18-fleet-inventory-agent-model-design.md`

### Global Constraints

- **Read-only.** No new code path writes to a consumer.
- **The existing output stays byte-identical up to and including the `perms:` column.** That covers `<repo>  <ref>  inventory  perms:…`, and every line of `--to` / `--rename-flow` / `--fix-perms` / `--add-milestone-guard` is unchanged. The assertions at `tests/run-script-tests.sh:2777-2808` and the migrate-guard tests must pass untouched.
- **New flags are inventory-only.** Combining `--summary`, `--format`, `--last-run` or `--expect-agent` with `--to`, `--rename-flow`, `--fix-perms` or `--add-milestone-guard` exits 2.
- **Discovery changes for inventory mode only.** The write modes keep the code search at `migrate-consumers.sh:339`.
- **Defaults come from `$REUSABLE`.** Never use the classifier defaults (`claude` / `claude-sonnet-5`): a stub without `agent:` must resolve configured → `opencode`.
- **No hardcoded owner or repo names** in scripts. The factory list is passed in by the operator via `--repo`.
- Every new script or lib starts with the stack prelude: `#!/usr/bin/env bash`, `set -euo pipefail`, `IFS=$'\n\t'`. A sourced lib omits `set`, matching `scripts/lib/gh-retry.sh`.
- Every new script or lib passes `shellcheck -x -e SC1091`. The new test file is named `tests/run-*-tests.sh` so `tests/run-all.sh` discovers it.
- Tests make no network calls: gh goes through `tests/mocks/gh` (`GH_MOCK_STDOUT_MAP`, `GH_MOCK_FAIL_MAP`).

### Task 1: Stub parsers in `scripts/lib/stub-routing.sh`

**Files:** `scripts/lib/stub-routing.sh`, `tests/run-stub-routing-tests.sh`, `tests/fixtures/stub-routing/implicit-claude.yml`, `tests/fixtures/stub-routing/explicit-opencode.yml`, `tests/fixtures/stub-routing/inherit-v1.yml`

- [ ] **Step 1: Write the fixtures**

`tests/fixtures/stub-routing/implicit-claude.yml`. This stub has no `agent:` and does not forward the key. Its comments mention the keys to prove they are ignored.

```yaml
name: Claude
on:
  issues:
    types: [labeled]
permissions:
  contents: write
  pull-requests: write
  issues: write
  actions: write
jobs:
  claude:
    if: github.event.label.name == 'ai-implement'
    uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      # OPENROUTER_API_KEY: deliberately not forwarded
    with:
      pipeline-ref: v2
      # agent: opencode would flip this repo
      default-model: claude-sonnet-5
```

`tests/fixtures/stub-routing/explicit-opencode.yml`. This one has an explicit agent, forwards the key, has a dispatch trigger, and quotes two values.

```yaml
name: Claude
on:
  issues:
    types: [labeled]
  workflow_dispatch:
permissions:
  contents: write
jobs:
  claude:
    uses: freaxnx01/agent-workflow/.github/workflows/agent-implement.yml@v2.4.0
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      OPENROUTER_API_KEY: ${{ secrets.OPENROUTER_API_KEY }}
    with:
      agent: "opencode"
      default-model: 'z-ai/glm-5.2'  # fleet default
      review-model: claude-sonnet-5
```

`tests/fixtures/stub-routing/inherit-v1.yml`. A v1 `claude.yml` shape with `secrets: inherit`:

```yaml
on:
  issues:
    types: [labeled]
jobs:
  claude:
    uses: freaxnx01/agent-workflow/.github/workflows/claude-implement.yml@38875eeeaddf323ad3f47238da6dc5dfaca4c303
    secrets: inherit
    with:
      default-model: claude-opus-4-7
```

- [ ] **Step 2: Write the failing test**

`tests/run-stub-routing-tests.sh`:

```bash
#!/usr/bin/env bash
#
# run-stub-routing-tests.sh — Layer-1 tests for scripts/lib/stub-routing.sh and
# the agent/model columns of `migrate-consumers.sh` inventory (#445). gh is
# mocked; no network.
#
# Usage: tests/run-stub-routing-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIX="$ROOT/tests/fixtures/stub-routing"
MOCKS="$ROOT/tests/mocks"
MIGRATE="$ROOT/scripts/migrate-consumers.sh"

unset GITHUB_REPOSITORY GITHUB_OUTPUT GITHUB_STEP_SUMMARY REPO OPENROUTER_API_KEY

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
section() { printf '\n── %s ──\n' "$1"; }
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi
}
assert_contains() {
  if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "missing: $3 | in: $2"; fi
}
assert_not_contains() {
  if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1" "unexpected: $3 | in: $2"; fi
}

# shellcheck source=scripts/lib/stub-routing.sh
source "$ROOT/scripts/lib/stub-routing.sh"

section "stub parsers"

assert_eq "absent agent prints nothing" "" "$(stub_with_value agent < "$FIX/implicit-claude.yml")"
assert_eq "agent mentioned only in a comment is ignored" "" "$(stub_with_value agent < "$FIX/implicit-claude.yml")"
assert_eq "default-model read" "claude-sonnet-5" "$(stub_with_value default-model < "$FIX/implicit-claude.yml")"
assert_eq "double quotes stripped" "opencode" "$(stub_with_value agent < "$FIX/explicit-opencode.yml")"
assert_eq "single quotes and trailing comment stripped" "z-ai/glm-5.2" "$(stub_with_value default-model < "$FIX/explicit-opencode.yml")"
assert_eq "review-model read" "claude-sonnet-5" "$(stub_with_value review-model < "$FIX/explicit-opencode.yml")"

assert_eq "commented-out key is not forwarding" "no" "$(stub_key_forwarding < "$FIX/implicit-claude.yml")"
assert_eq "forwarded key reads yes" "yes" "$(stub_key_forwarding < "$FIX/explicit-opencode.yml")"
assert_eq "secrets: inherit reads inherit" "inherit" "$(stub_key_forwarding < "$FIX/inherit-v1.yml")"

assert_eq "no workflow_dispatch reads missing" "missing" "$(stub_retry_trigger < "$FIX/implicit-claude.yml")"
assert_eq "workflow_dispatch reads ok" "ok" "$(stub_retry_trigger < "$FIX/explicit-opencode.yml")"

assert_eq "v2 ref" "v2" "$(stub_ref < "$FIX/implicit-claude.yml")"
assert_eq "v1 claude-implement.yml ref" "38875eeeaddf323ad3f47238da6dc5dfaca4c303" "$(stub_ref < "$FIX/inherit-v1.yml")"
assert_eq "no ref reads -" "-" "$(printf 'jobs: {}\n' | stub_ref)"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf 'failed: %s\n' "${FAIL_NAMES[*]}"; exit 1; fi
```

- [ ] **Step 3: Run it and confirm it fails**

Run: `bash tests/run-stub-routing-tests.sh`
Expected: it fails because `scripts/lib/stub-routing.sh` does not exist.

- [ ] **Step 4: Implement the parsers**

`scripts/lib/stub-routing.sh`:

```bash
#!/usr/bin/env bash
#
# stub-routing.sh — Read what a consumer stub configures for agent and model,
# and resolve what the pipeline would effectively run (#445). Sourced by
# scripts/migrate-consumers.sh. Every function is a query: stub on stdin,
# answer on stdout, no network.
#
# Keys are matched only as YAML keys at the start of a line inside the named
# block: stubs explain `agent:` and friends in comments, and a mention must
# never read as a setting.

# stub_block_value <block> <key> — value of <key> directly under the first
# `<block>:` mapping, quotes and trailing comment stripped; nothing if absent.
stub_block_value() {
  awk -v block="$1" -v key="$2" '
    function indent(s) { match(s, /^ */); return RLENGTH }
    /^[[:space:]]*(#|$)/ { next }
    {
      ind = indent($0); t = $0
      sub(/^ +/, "", t); sub(/[[:space:]]+#.*$/, "", t)
      if (inb && ind <= bind) exit
      if (!inb && t == block ":") { inb = 1; bind = ind; eind = -1; next }
      if (!inb) next
      if (eind < 0) eind = ind
      if (ind != eind || index(t, key ":") != 1) next
      v = substr(t, length(key) + 2); sub(/^[[:space:]]+/, "", v)
      if (v ~ /^".*"$/ || v ~ /^\047.*\047$/) v = substr(v, 2, length(v) - 2)
      print v; exit
    }'
}

# stub_with_value <key> — a `with:` input of the calling job.
stub_with_value() { stub_block_value with "$1"; }

# stub_key_forwarding — yes | no | inherit: does the stub hand
# OPENROUTER_API_KEY to the reusable workflow?
stub_key_forwarding() {
  local stub
  stub="$(cat)"
  if grep -qE '^[[:space:]]+secrets:[[:space:]]*inherit([[:space:]]|$)' <<< "$stub"; then
    printf 'inherit'; return
  fi
  if [[ -n "$(stub_block_value secrets OPENROUTER_API_KEY <<< "$stub")" ]]; then
    printf 'yes'; return
  fi
  printf 'no'
}

# stub_retry_trigger — ok when `on:` has workflow_dispatch (#351), else missing.
stub_retry_trigger() {
  if grep -qE '^[[:space:]]+workflow_dispatch:' ; then printf 'ok'; else printf 'missing'; fi
}

# stub_ref — the ref after agent-implement.yml@ or the v1 claude-implement.yml@.
stub_ref() {
  local ref
  ref="$(grep -oE '(agent|claude)-implement\.yml@[^[:space:]]+' | head -1 | sed 's|.*@||' || true)"
  printf '%s' "${ref:--}"
}
```

- [ ] **Step 5: Run it and confirm it passes**

Run: `bash tests/run-stub-routing-tests.sh && shellcheck -x -e SC1091 scripts/lib/stub-routing.sh tests/run-stub-routing-tests.sh`
Expected: every assertion passes and shellcheck is clean.

- [ ] **Step 6: Commit**

```bash
git add scripts/lib/stub-routing.sh tests/run-stub-routing-tests.sh tests/fixtures/stub-routing
git commit -m "feat(consumer): parse agent, model and key forwarding from a stub (#445)"
```

### Task 2: Reusable defaults and effective resolution

**Files:** `scripts/lib/stub-routing.sh`, `tests/run-stub-routing-tests.sh`

- [ ] **Step 1: Write the failing test**

Insert before the summary `printf` in `tests/run-stub-routing-tests.sh`:

```bash
section "reusable defaults and effective resolution"

REUSABLE="$ROOT/.github/workflows/agent-implement.yml"
export REUSABLE
assert_eq "reusable agent default" "opencode" "$(reusable_input_default agent)"
assert_eq "reusable default-model default" "z-ai/glm-5.2" "$(reusable_input_default default-model)"
assert_eq "reusable escalate-model default" "claude-sonnet-5" "$(reusable_input_default escalate-model)"

# The 24 implicit repos: no agent, no key, a Claude model.
assert_eq "no agent + no key resolves to claude, implicit" \
  $'claude\tclaude-sonnet-5\timplicit' \
  "$(resolve_effective o/r '' claude-sonnet-5 '' no)"
# Explicit opencode with the key forwarded stays opencode on its model.
assert_eq "explicit opencode with key stays explicit" \
  $'opencode\tz-ai/glm-5.2\texplicit' \
  "$(resolve_effective o/r opencode z-ai/glm-5.2 '' yes)"
# Explicit opencode without a key is implicit too: the credential guard flips it.
assert_eq "explicit opencode without key flips to claude" \
  $'claude\tclaude-sonnet-5\timplicit' \
  "$(resolve_effective o/r opencode z-ai/glm-5.2 '' no)"
# inherit counts as forwarded.
assert_eq "inherit counts as a forwarded key" \
  $'opencode\tz-ai/glm-5.2\texplicit' \
  "$(resolve_effective o/r '' '' '' inherit)"
assert_eq "explicit claude is explicit" \
  $'claude\tclaude-opus-5\texplicit' \
  "$(resolve_effective o/r claude claude-opus-5 '' yes)"
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-stub-routing-tests.sh`
Expected: it fails because `reusable_input_default` and `resolve_effective` are not defined yet.

- [ ] **Step 3: Implement**

Append to `scripts/lib/stub-routing.sh`:

```bash
STUB_ROUTING_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# reusable_input_default <input> — the `default:` of a workflow_call input in
# $REUSABLE. Read rather than hardcoded: the classifiers' own defaults
# (claude / claude-sonnet-5) are not what a consumer inherits, and using them
# would make every implicit-Claude repo read as explicit.
reusable_input_default() {
  awk -v input="$1" '
    $0 ~ "^      " input ":[[:space:]]*$" { inb = 1; next }
    inb && /^      [A-Za-z0-9_-]+:/ { exit }
    inb && /^        default:/ {
      v = $0; sub(/^        default:[[:space:]]*/, "", v); sub(/[[:space:]]+#.*$/, "", v)
      if (v ~ /^".*"$/ || v ~ /^\047.*\047$/) v = substr(v, 2, length(v) - 2)
      print v; exit
    }' "${REUSABLE:?REUSABLE must point at agent-implement.yml}"
}

# chosen_from <output> — the <x> of a classifier's `chosen: <x> (…)` line.
chosen_from() { sed -n 's/^chosen: \([^ ]*\) .*/\1/p' | head -1; }

# resolve_effective <repo> <agent> <model> <escalate-model> <key> — prints
# "<agent>\t<model>\t<implicit|explicit>" for an unlabelled attempt-1 issue
# with an empty body, by running the pipeline's own classifiers through their
# test seams (empty-but-set ISSUE_LABELS/ISSUE_BODY skip gh). Empty arguments
# fall back to $REUSABLE's defaults.
resolve_effective() {
  local repo="$1" configured="${2:-$(reusable_input_default agent)}"
  local model="${3:-$(reusable_input_default default-model)}"
  local escalate="${4:-$(reusable_input_default escalate-model)}"
  local has_key=false agent chosen_model marker=explicit
  [[ "$5" == yes || "$5" == inherit ]] && has_key=true
  agent="$(env -u GITHUB_OUTPUT ISSUE_NUMBER=0 REPO="$repo" ISSUE_LABELS='' ATTEMPT=1 \
             DEFAULT_AGENT="$configured" HAS_OPENROUTER_KEY="$has_key" \
             bash "$STUB_ROUTING_DIR/classify-agent.sh" 2>/dev/null | chosen_from)"
  chosen_model="$(env -u GITHUB_OUTPUT ISSUE_NUMBER=0 REPO="$repo" ISSUE_LABELS='' ISSUE_BODY='' \
                    ATTEMPT=1 AGENT="$agent" DEFAULT_MODEL="$model" ESCALATE_MODEL="$escalate" \
                    bash "$STUB_ROUTING_DIR/classify-task.sh" 2>/dev/null | chosen_from)"
  [[ "$agent" != "$configured" ]] && marker=implicit
  printf '%s\t%s\t%s' "$agent" "$chosen_model" "$marker"
}
```

- [ ] **Step 4: Run it and confirm it passes**

Run: `bash tests/run-stub-routing-tests.sh && shellcheck -x -e SC1091 scripts/lib/stub-routing.sh`
Expected: every assertion passes. If `reusable_input_default` prints nothing, check the indentation of `agent-implement.yml`'s `workflow_call.inputs` (inputs sit at 6 spaces, `default:` at 8) and adjust the awk, not the test.

- [ ] **Step 5: Commit**

```bash
git add scripts/lib/stub-routing.sh tests/run-stub-routing-tests.sh
git commit -m "feat(consumer): resolve a stub's effective agent and model via the classifiers (#445)"
```

### Task 3: Inventory columns, and the claude.yml fallback

**Files:** `scripts/migrate-consumers.sh`, `tests/run-stub-routing-tests.sh`

- [ ] **Step 1: Write the failing test**

Insert before the summary `printf`:

```bash
section "migrate-consumers inventory — agent/model columns"

inv_tmp="$(mktemp -d)"
printf 'deadbeef\n' > "$inv_tmp/sha"
base64 -w0 < "$FIX/implicit-claude.yml"   > "$inv_tmp/implicit.b64"
base64 -w0 < "$FIX/explicit-opencode.yml" > "$inv_tmp/explicit.b64"
base64 -w0 < "$FIX/inherit-v1.yml"        > "$inv_tmp/v1.b64"
# ORDER MATTERS: the mock answers the first matching substring.
printf '.sha\t%s\nrepos/o/implicit/contents\t%s\nrepos/o/explicit/contents\t%s\nrepos/o/v1/contents/.github/workflows/claude.yml\t%s\n' \
  "$inv_tmp/sha" "$inv_tmp/implicit.b64" "$inv_tmp/explicit.b64" "$inv_tmp/v1.b64" > "$inv_tmp/map"
printf 'repos/o/v1/contents/.github/workflows/agent.yml\tgh: Not Found (HTTP 404)\n' > "$inv_tmp/fail"

run_inv() {
  PATH="$MOCKS:$PATH" GH_MOCK_LOG="$inv_tmp/log" GH_MOCK_STDOUT_MAP="$inv_tmp/map" \
    GH_MOCK_FAIL_MAP="$inv_tmp/fail" bash "$MIGRATE" "$@"
}

out="$(CONSUMERS=$'o/implicit\no/explicit\no/v1' run_inv)"
assert_contains "implicit repo line" "$out" \
  'o/implicit  v2  inventory  perms:ok  agent:-  model:claude-sonnet-5  review:claude-opus-5  key:no  retry:missing  effective:claude/claude-sonnet-5 (implicit)'
assert_contains "explicit opencode line" "$out" \
  'agent:opencode  model:z-ai/glm-5.2  review:claude-sonnet-5  key:yes  retry:ok  effective:opencode/z-ai/glm-5.2'
assert_not_contains "explicit is not flagged implicit" "$(grep '^o/explicit' <<< "$out")" '(implicit)'
assert_contains "v1 claude.yml stub is read when agent.yml is absent" "$out" \
  'o/v1  38875eeeaddf323ad3f47238da6dc5dfaca4c303  inventory'
assert_contains "v1 stub inherits the key" "$(grep '^o/v1' <<< "$out")" 'key:inherit'

# Migrate-mode lines carry no new columns.
out="$(CONSUMERS='o/implicit' run_inv --to v3)"
assert_not_contains "dry-run migrate line unchanged" "$out" 'effective:'
```

The `review:claude-opus-5` expectation is the reusable workflow's current `review-model` default. If `agent-implement.yml:53` has a different default, use that value. The test pins the reusable's default and is not a fixed constant.

The v1 fixture's `permissions:` block is absent, so its `perms:` column is whatever `check-caller-permissions.sh` says. The test deliberately asserts only the prefix and the key column for it.

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-stub-routing-tests.sh`
Expected: the new section fails because there are no columns yet and `o/v1` shows `UNREADABLE`.

- [ ] **Step 3: Implement**

In `scripts/migrate-consumers.sh`:

1. Source the lib next to the others (`:113-118`):

   ```bash
   # shellcheck source=scripts/lib/stub-routing.sh disable=SC1091
   source "$SCRIPT_DIR/lib/stub-routing.sh"
   ```

2. Add a query that builds the new columns. Place it after `perms_verdict`. It sets `ROUTING_*` globals as well as printing, because `--summary`, `--format json` and `--expect-agent` (Tasks 5–6) read the same values. To keep command-query separation, make it a pure printer of one tab-separated record, `agent model review key retry eff_agent eff_model marker`, plus a formatter:

   ```bash
   # routing_record <repo> — stub on stdin; prints the tab-separated record
   # agent, model, review, key, retry, effective agent, effective model,
   # implicit|explicit. `agent` is `-` when the stub does not set it.
   routing_record() {
     local repo="$1" stub agent model review key retry escalate eff
     stub="$(cat)"
     agent="$(stub_with_value agent <<< "$stub")"
     model="$(stub_with_value default-model <<< "$stub")"
     review="$(stub_with_value review-model <<< "$stub")"
     escalate="$(stub_with_value escalate-model <<< "$stub")"
     key="$(stub_key_forwarding <<< "$stub")"
     retry="$(stub_retry_trigger <<< "$stub")"
     eff="$(resolve_effective "$repo" "$agent" "$model" "$escalate" "$key")"
     printf '%s\t%s\t%s\t%s\t%s\t%s' "${agent:--}" \
       "${model:-$(reusable_input_default default-model)}" \
       "${review:-$(reusable_input_default review-model)}" "$key" "$retry" "$eff"
   }

   # routing_columns — a routing_record on stdin; prints the inventory columns.
   routing_columns() {
     local agent model review key retry ea em marker suffix=''
     IFS=$'\t' read -r agent model review key retry ea em marker
     [[ "$marker" == implicit ]] && suffix=' (implicit)'
     printf 'agent:%s  model:%s  review:%s  key:%s  retry:%s  effective:%s/%s%s' \
       "$agent" "$model" "$review" "$key" "$retry" "$ea" "$em" "$suffix"
   }
   ```

3. In the main loop (`:603-627`), inventory mode only, fall back to `claude.yml` when `agent.yml` 404s. Leave the existing fetch for every other mode alone. Introduce `INVENTORY` as true when none of `--to`, `--rename-flow`, `--fix-perms` or `--add-milestone-guard` is set. Compute it after argument parsing.

   ```bash
   # fetch_stub <repo> — prints "<path>\t<base64>" for the stub; inventory mode
   # also tries the v1 claude.yml. Returns 1 when neither exists (404), 2 on any
   # other failure.
   ```

   Implement it with `gh api "repos/${repo}/contents/${path}" --jq '.content'`, and capture stderr to tell a 404 from an outage, as `guard_file_state` (`:445-451`) does. In inventory mode, use `stub_ref` instead of `current_ref` for the ref column. Keep `current_ref` for the write modes.

4. Replace the inventory print at `:627`:

   ```bash
   printf '%s  %s  inventory  %s  %s\n' "$repo" "$cur" "$perms" \
     "$(printf '%s' "$content" | routing_record "$repo" | routing_columns)"
   continue
   ```

- [ ] **Step 4: Run both suites and confirm they pass**

Run: `bash tests/run-stub-routing-tests.sh && bash tests/run-script-tests.sh && bash tests/run-migrate-guard-tests.sh`
Expected: everything passes. The `perms:` assertions at `run-script-tests.sh:2792-2807` still match, because the new columns come after them.

- [ ] **Step 5: Commit**

```bash
git add scripts/migrate-consumers.sh tests/run-stub-routing-tests.sh
git commit -m "feat(consumer): show configured and effective agent/model in the inventory (#445)"
```

### Task 4: `--last-run` column

**Files:** `scripts/migrate-consumers.sh`, `tests/run-stub-routing-tests.sh`, `tests/fixtures/stub-routing/comments-run.json`

- [ ] **Step 1: Write the fixture and the failing test**

`tests/fixtures/stub-routing/comments-run.json` holds the **already-filtered** output the script's `--jq` produces, because the gh mock does not evaluate jq:

```json
{"model":"claude-opus-5","agent":"claude","date":"2026-10-01"}
```

Test:

```bash
section "migrate-consumers inventory — --last-run"

printf 'issues/comments\t%s\n' "$FIX/comments-run.json" | cat - "$inv_tmp/map" > "$inv_tmp/map-run"
out="$(PATH="$MOCKS:$PATH" GH_MOCK_LOG="$inv_tmp/log" GH_MOCK_STDOUT_MAP="$inv_tmp/map-run" \
       CONSUMERS='o/implicit' bash "$MIGRATE" --last-run)"
assert_contains "last-run column" "$out" 'last-run:claude-opus-5/claude 2026-10-01'

out="$(CONSUMERS='o/implicit' run_inv)"
assert_not_contains "no last-run without the flag" "$out" 'last-run:'
assert_not_contains "no comment lookup without the flag" "$(cat "$inv_tmp/log")" 'issues/comments'

printf 'issues/comments\n' >> "$inv_tmp/fail"
out="$(CONSUMERS='o/implicit' run_inv --last-run)"
assert_contains "a failed lookup reads ERROR, not -" "$out" 'last-run:ERROR'
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-stub-routing-tests.sh`
Expected: it fails because `--last-run` is an unknown argument (exit 2).

- [ ] **Step 3: Implement**

- Add `LAST_RUN=false` and the `--last-run) LAST_RUN=true; shift ;;` case.
- Add the query below.
- Append `"  $(last_run_column "$repo")"` to the inventory line when `LAST_RUN` is true.

The query:

```bash
# last_run_column <repo> — `last-run:<model>/<agent> <date>` from the newest
# `## ai-implement run` comment (post-run-report.sh), `last-run:-` when there is
# none, `last-run:ERROR` when the lookup failed. One API call per repo.
last_run_column() {
  local out rc=0
  out="$(with_backoff gh api "repos/$1/issues/comments?sort=created&direction=desc&per_page=100" \
    --jq '[.[] | select(.body | startswith("## ai-implement run"))][0]
          | select(. != null)
          | {model: (.body | capture("\\*\\*Model:\\*\\* (?<m>[^ ]+)").m),
             agent: (.body | capture("\\*\\*Agent:\\*\\* (?<a>[^ \\n]+)").a),
             date: .created_at[0:10]} | tojson' 2>/dev/null)" || rc=$?
  if (( rc != 0 )); then printf 'last-run:ERROR'; return; fi
  if [[ -z "$out" ]]; then printf 'last-run:-'; return; fi
  jq -r '"last-run:\(.model)/\(.agent) \(.date)"' <<< "$out"
}
```

- [ ] **Step 4: Run it and confirm it passes**

Run: `bash tests/run-stub-routing-tests.sh`
Expected: every assertion passes.

- [ ] **Step 5: Commit**

```bash
git add scripts/migrate-consumers.sh tests/run-stub-routing-tests.sh tests/fixtures/stub-routing/comments-run.json
git commit -m "feat(consumer): opt-in last-run column in the inventory (#445)"
```

### Task 5: `--summary` and `--format json`

**Files:** `scripts/migrate-consumers.sh`, `tests/run-stub-routing-tests.sh`

- [ ] **Step 1: Write the failing test**

```bash
section "migrate-consumers inventory — --summary and --format json"

out="$(CONSUMERS=$'o/implicit\no/explicit' run_inv --summary)"
assert_contains "claude group with implicit count" "$out" '1  (1 implicit)'
assert_contains "claude group names the model" "$(grep '^claude' <<< "$out")" 'claude-sonnet-5'
assert_contains "opencode group" "$(grep '^opencode' <<< "$out")" 'z-ai/glm-5.2'
assert_not_contains "summary replaces per-repo lines" "$out" 'o/implicit  v2  inventory'

json="$(CONSUMERS=$'o/implicit\no/explicit' run_inv --format json)"
assert_eq "json is an array of two" "2" "$(jq 'length' <<< "$json")"
assert_eq "json implicit flag" "true" "$(jq '.[] | select(.repo=="o/implicit") | .implicit' <<< "$json")"
assert_eq "json configured agent is null-free dash" "-" "$(jq -r '.[] | select(.repo=="o/implicit") | .agent' <<< "$json")"
assert_eq "json effective model" "z-ai/glm-5.2" "$(jq -r '.[] | select(.repo=="o/explicit") | .effective_model' <<< "$json")"
assert_not_contains "json has no text footer" "$json" 'changed,'

sjson="$(CONSUMERS=$'o/implicit\no/explicit' run_inv --summary --format json)"
assert_eq "summary json implicit count" "1" \
  "$(jq '.[] | select(.agent=="claude") | .implicit' <<< "$sjson")"

rc=0; CONSUMERS='o/implicit' run_inv --summary --to v3 >/dev/null 2>&1 || rc=$?
assert_eq "--summary with --to is a usage error" "2" "$rc"
rc=0; CONSUMERS='o/implicit' run_inv --format yaml >/dev/null 2>&1 || rc=$?
assert_eq "unknown --format is a usage error" "2" "$rc"
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-stub-routing-tests.sh`
Expected: it fails with unknown arguments.

- [ ] **Step 3: Implement**

- Parse `--summary` (`SUMMARY=true`) and `--format <text|json>` (`FORMAT`, default `text`). Any other format is a `usage_error`.
- After parsing, if any of `SUMMARY`, `FORMAT=json`, `LAST_RUN` or `EXPECT_AGENT` (Task 6) is set while `INVENTORY` is false, `usage_error "--summary/--format/--last-run/--expect-agent are inventory-only"`.
- In inventory mode, collect one JSON object per repo into a temp file. Use `mktemp` with `trap 'rm -f …' EXIT`, and build each object with `jq -n --arg …`. Fields:
  - `repo`, `ref`, `perms`, `agent`, `model`, `review_model`, `key`, `retry`
  - `effective_agent`, `effective_model`, `implicit` (`--argjson`), `last_run`
  - `last_run` is an object or null. Parse it from `last_run_column`'s output only when `--last-run` is set.
- An `UNREADABLE` repo becomes `{repo, error:"unreadable"}`.
- Print the per-repo text line only when `FORMAT=text` and not `SUMMARY`.
- At the end of the loop:
  - `FORMAT=json` without `SUMMARY`: `jq -s '.' "$records"`.
  - `SUMMARY`: one `jq -s` grouping. Group by `[effective_agent, effective_model]` over records without `error`, produce `{agent, model, count, implicit}`, and sort by `count` descending. Unreadable repos go on a trailing `{agent:"unreadable", model:"-", count:N, implicit:0}` row when N > 0.
  - With `FORMAT=json`, print that array. With text, print each row:

    ```bash
    printf '%-9s/ %-20s %4d%s\n' "$agent" "$model" "$count" "$implicit_suffix"
    ```

    The suffix is `  (N implicit)` when N > 0.
- Suppress the `N changed, N skipped, N failed` footer when `FORMAT=json` or `SUMMARY`.

- [ ] **Step 4: Run it and confirm it passes**

Run: `bash tests/run-stub-routing-tests.sh && bash tests/run-script-tests.sh`
Expected: everything passes.

- [ ] **Step 5: Commit**

```bash
git add scripts/migrate-consumers.sh tests/run-stub-routing-tests.sh
git commit -m "feat(consumer): fleet summary and JSON output for the inventory (#445)"
```

### Task 6: `--expect-agent`

**Files:** `scripts/migrate-consumers.sh`, `tests/run-stub-routing-tests.sh`

- [ ] **Step 1: Write the failing test**

```bash
section "migrate-consumers inventory — --expect-agent"

rc=0; err="$(CONSUMERS=$'o/implicit\no/explicit' run_inv --expect-agent claude 2>&1 >/dev/null)" || rc=$?
assert_eq "implicit claude does not satisfy --expect-agent claude" "1" "$rc"
assert_contains "offender named" "$err" 'o/implicit'
assert_contains "explicit opencode named too" "$err" 'o/explicit'

rc=0; CONSUMERS='o/explicit' run_inv --expect-agent opencode >/dev/null 2>&1 || rc=$?
assert_eq "explicitly configured agent passes" "0" "$rc"
rc=0; CONSUMERS='o/explicit' run_inv --expect-agent gpt >/dev/null 2>&1 || rc=$?
assert_eq "unknown agent is a usage error" "2" "$rc"
rm -rf "$inv_tmp"
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-stub-routing-tests.sh`
Expected: it fails with an unknown argument.

- [ ] **Step 3: Implement**

- Parse `--expect-agent <claude|opencode>` (`EXPECT_AGENT`). Any other value is a `usage_error`.
- Inventory-only, per Task 5's check.
- In the loop, when `EXPECT_AGENT` is set and the configured agent (the record's first field) is not exactly `$EXPECT_AGENT`, append the repo to an `offenders` list. Implicit agents count as offenders: FACTORY-MAP asks for an explicit `agent: claude` (`docs/FACTORY-MAP.md:147-163`).
- After the output, print each offender to stderr:

  ```bash
  printf 'expect-agent: %s configures agent:%s, not %s\n' "$repo" "$agent" "$EXPECT_AGENT"
  ```

  Then `exit 1` if there is any.
- `UNREADABLE` repos also fail `--expect-agent`, because a check that could not run must not pass. The message says `unreadable`.
- Document exit code 1 for `--expect-agent` in the header's exit-code list.

- [ ] **Step 4: Run it and confirm it passes**

Run: `bash tests/run-stub-routing-tests.sh`
Expected: every assertion passes.

- [ ] **Step 5: Commit**

```bash
git add scripts/migrate-consumers.sh tests/run-stub-routing-tests.sh
git commit -m "feat(consumer): --expect-agent fails the inventory on an unconfigured agent (#445)"
```

### Task 7: Inventory discovery by repo enumeration

**Files:** `scripts/migrate-consumers.sh`, `tests/run-stub-routing-tests.sh`

- [ ] **Step 1: Write the failing test**

Add before the `rm -rf "$inv_tmp"` line of Task 6. The mock returns the already-`--jq`-filtered list.

```bash
section "migrate-consumers inventory — --owner enumerates repos"

printf 'o/implicit\no/v1\no/none\n' > "$inv_tmp/repos"
printf 'repo list\t%s\n' "$inv_tmp/repos" | cat - "$inv_tmp/map" > "$inv_tmp/map-owner"
printf 'repos/o/none/contents\tgh: Not Found (HTTP 404)\n' >> "$inv_tmp/fail"
: > "$inv_tmp/log"
out="$(PATH="$MOCKS:$PATH" GH_MOCK_LOG="$inv_tmp/log" GH_MOCK_STDOUT_MAP="$inv_tmp/map-owner" \
       GH_MOCK_FAIL_MAP="$inv_tmp/fail" bash "$MIGRATE" --owner o)"
assert_contains "enumerated repo listed" "$out" 'o/implicit  v2  inventory'
assert_contains "v1 stub found by enumeration" "$out" 'o/v1  '
assert_not_contains "repo without any stub skipped silently" "$out" 'o/none'
assert_contains "used gh repo list" "$(cat "$inv_tmp/log")" 'repo list o'
assert_not_contains "no code search in inventory" "$(cat "$inv_tmp/log")" 'search code'

: > "$inv_tmp/log"
PATH="$MOCKS:$PATH" GH_MOCK_LOG="$inv_tmp/log" GH_MOCK_STDOUT_MAP="$inv_tmp/map-owner" \
  GH_MOCK_FAIL_MAP="$inv_tmp/fail" bash "$MIGRATE" --owner o --to v3 >/dev/null 2>&1 || true
assert_contains "write modes keep code search" "$(cat "$inv_tmp/log")" 'search code'
```

- [ ] **Step 2: Run it and confirm it fails**

Run: `bash tests/run-stub-routing-tests.sh`
Expected: it fails because inventory still runs code search.

- [ ] **Step 3: Implement**

In the discovery block (`:335-346`), when `INVENTORY` is true and `OWNER` is set (and neither `--repo` nor `CONSUMERS` was given), enumerate instead of searching:

```bash
REPOS="$(gh repo list "$OWNER" --no-archived --limit 1000 \
           --json nameWithOwner --jq '.[].nameWithOwner' | sort -u)" \
  || usage_error "could not list repos for $OWNER"
```

In the loop, `fetch_stub` (Task 3) already returns 1 when both stub paths 404. In inventory mode:

- **Enumerated** repos: return 1 means skip silently (`continue`, no counter change). That repo is not a consumer.
- **Explicitly named** repos (`--repo` / `CONSUMERS`): keep printing `UNREADABLE`.
- **Return 2** is `UNREADABLE` in every case.

Track which case applies with a `DISCOVERED=true` flag set only on the enumeration path.

- [ ] **Step 4: Run all suites and confirm they pass**

Run: `bash tests/run-stub-routing-tests.sh && bash tests/run-script-tests.sh && bash tests/run-migrate-guard-tests.sh`
Expected: everything passes.

- [ ] **Step 5: Commit**

```bash
git add scripts/migrate-consumers.sh tests/run-stub-routing-tests.sh
git commit -m "feat(consumer): inventory discovers consumers by repo listing, v1 stubs included (#445)"
```

### Task 8: Documentation

**Files:** `scripts/migrate-consumers.sh`, `docs/CONSUMER-SETUP.md`, `CHANGELOG.md`

- [ ] **Step 1: Update the header comment of `migrate-consumers.sh`**

- Under `Arguments:`, add `--summary`, `--format <text|json>`, `--last-run` and `--expect-agent <agent>`, each marked inventory-only.
- Under `Output:`, describe the new inventory columns, what `(implicit)` means, and what `key:inherit` means.
- Under exit codes, add `1` for `--expect-agent` and say that inventory `--owner` discovery enumerates repos.

- [ ] **Step 2: Update `docs/CONSUMER-SETUP.md`**

In the fleet section (around line 947), add a "Which agent and model each repo runs" subsection covering:

- the columns, with the example line from the spec;
- `(implicit)`, linking FACTORY-MAP's "Factory repos are implemented by Claude" trap;
- that `key:yes` proves only forwarding, not that the secret is set;
- that `effective:` assumes an unlabelled attempt-1 issue with no keyword match;
- `--summary` and `--format json`;
- the factory check: `bash scripts/migrate-consumers.sh --repo <owner>/<repo> … --expect-agent claude`;
- a pointer to `/ai-stats --all` for observed per-run history.

- [ ] **Step 3: Add a `CHANGELOG.md` entry**

Under `[Unreleased]` → `Added`:

```
- Fleet inventory shows configured and effective agent/model per consumer, with `--summary`, `--format json`, `--last-run` and `--expect-agent` (#445).
```

- [ ] **Step 4: Commit**

```bash
git add scripts/migrate-consumers.sh docs/CONSUMER-SETUP.md CHANGELOG.md
git commit -m "docs(consumer): document the agent/model inventory columns (#445)"
```

### Task 9: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Lint**

Run: `just lint`
Expected: actionlint and shellcheck pass. If `just` is unavailable, run `shellcheck -x -e SC1091 scripts/migrate-consumers.sh scripts/lib/stub-routing.sh tests/run-stub-routing-tests.sh`.

- [ ] **Step 2: Full suite**

Run: `bash tests/run-all.sh`
Expected: every suite passes, including `run-stub-routing-tests.sh`, which is discovered automatically.

- [ ] **Step 3: Check the format contract**

Run: `git diff origin/main -- tests/run-script-tests.sh tests/run-migrate-guard-tests.sh`
Expected: there is no diff, so no existing assertion was edited to pass.
