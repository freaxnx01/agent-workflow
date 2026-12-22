# Record the bundle-into-driver-checkout deviation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Record in ADR-024 that the Azure DevOps driver collects the agent's bundle into its own checkout, where the #591 spec called for a fresh clone, and why that is safe. Point the #591 spec at that record, and pin both with a Layer-1 doc test (#630).

**Architecture:** Docs only, plus one doc test. A new `**Amendment (2026-12-19, #630).**` paragraph goes at the end of ADR-024 in `docs/DECISIONS.md`, following the ADR-017 amendment convention. The spec gets a blockquote note at its step 4. A new `tests/run-azdo-collect-checkout-doc-tests.sh`, modelled on `tests/run-azdo-validation-pool-tests.sh`, asserts both. `tests/run-all.sh` picks it up through its `run-*-tests.sh` `find`.

**Tech Stack:** Bash 5, `awk`, `grep -F`, Markdown.

**Spec:** [docs/superpowers/specs/2026-12-19-azdo-bundle-driver-checkout-adr-design.md](../specs/2026-12-19-azdo-bundle-driver-checkout-adr-design.md)

## Global Constraints

- No code changes under `scripts/`.
- Do not edit `docs/generated/software-factory-knowledge.md`; it is generated.
- Do not edit `CHANGELOG.md`; it is generated.
- ADR-024's existing text stays as it is: points 1–6, Rejected, Consequences and Source. Only append.
- No `| grep -q`, `| grep -m` or `| awk '…exit…'` pipes. `tests/run-no-grep-q-pipe-tests.sh` rejects them. Feed `grep` through a here-string instead, as `assert_has` does below.
- `shellcheck -x` must pass on the new test file.

## Review Focus

- The amendment must not overclaim. The `bgit` hook and fsmonitor flags are a second layer. The reason the checkout is safe is that `awf-agent` cannot write it. `implement-azdo.sh:507` (`git checkout -B`) runs without those flags.
- The amendment must cover both entry points, implement and self-fix.

---

### Task 1: Failing doc test

**Files:** `tests/run-azdo-collect-checkout-doc-tests.sh`

- [ ] **Step 1: Write the failing test**

Create `tests/run-azdo-collect-checkout-doc-tests.sh` (mode 0755):

```bash
#!/usr/bin/env bash
#
# run-azdo-collect-checkout-doc-tests.sh — Layer-1 checks that where the agent's
# bundle is collected is recorded (#630).
#
# The #591 spec said a fresh clone; the code collects into the driver's own
# checkout (scripts/lib/agent-boundary.sh boundary_collect). This pins:
#   - ADR-024 carries an amendment naming #630 that records the spec's fresh
#     clone, the driver's checkout, both entry points, why it is safe and the
#     rejected fresh clone;
#   - ADR-024's original point 3 is still there;
#   - the #591 spec's step 4 points at the amendment.
#
# Usage: tests/run-azdo-collect-checkout-doc-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DECISIONS="$ROOT/docs/DECISIONS.md"
SPEC_591="$ROOT/docs/superpowers/specs/2026-11-16-azdo-agent-user-boundary-design.md"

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

# assert_has NAME NEEDLE TEXT — TEXT contains NEEDLE, with runs of whitespace in
# both collapsed to one space so a needle that prose wraps still counts.
assert_has() {
  local name="$1" needle="$2" text="$3"
  if grep -qF -- "$(printf '%s' "$needle" | tr -s '[:space:]' ' ')" \
    <<< "$(tr -s '[:space:]' ' ' <<< "$text")"; then
    pass "$name"
  else
    fail "$name" "missing: $needle"
  fi
}

# adr024 — ADR-024's body, from its heading up to the next "## " heading.
adr024() {
  awk '/^## ADR-024 /{on=1; print; next} on && /^## /{exit} on{print}' "$DECISIONS"
}

# amendment_630 — ADR-024 from the #630 amendment to the end of the ADR.
amendment_630() {
  awk '/^\*\*Amendment \(2026-12-19, #630\)\.\*\*/{on=1} on{print}' <<< "$(adr024)"
}

# spec_step4 — the #591 spec's step 4 "Collect", up to step 5.
spec_step4() {
  awk '/^4\. \*\*Collect/{on=1} /^5\. \*\*Judge/{on=0} on{print}' "$SPEC_591"
}

printf 'ADR-024 records where the bundle is collected (#630)\n'
ADR="$(adr024)"
AMEND="$(amendment_630)"
assert_has adr024_original_point3_kept "verified in the driver's checkout" "$ADR"
assert_has adr024_has_630_amendment "**Amendment (2026-12-19, #630).**" "$ADR"
assert_has amendment_names_the_spec_fresh_clone "fresh clone" "$AMEND"
assert_has amendment_names_the_driver_checkout "driver's own checkout" "$AMEND"
assert_has amendment_names_boundary_collect "boundary_collect" "$AMEND"
assert_has amendment_covers_implement "implement-azdo.sh" "$AMEND"
assert_has amendment_covers_self_fix "azdo-self-fix.sh" "$AMEND"
assert_has amendment_says_agent_cannot_write "\`awf-agent\` cannot write" "$AMEND"
assert_has amendment_names_the_credential_check "checkout_has_credentials" "$AMEND"
assert_has amendment_names_the_reset "reset_workspace" "$AMEND"
assert_has amendment_rejects_the_fresh_clone "Rejected: a fresh clone" "$AMEND"

printf 'the #591 spec points at the amendment\n'
STEP4="$(spec_step4)"
assert_has spec_step4_names_630 "As built (#630)" "$STEP4"
assert_has spec_step4_points_at_adr024 "ADR-024" "$STEP4"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf 'Failed: %s\n' "${FAIL_NAMES[*]}"; exit 1; fi
```

- [ ] **Step 2: Run it and watch it fail**

Run: `chmod +x tests/run-azdo-collect-checkout-doc-tests.sh && bash tests/run-azdo-collect-checkout-doc-tests.sh`

Expected: exit 1. `adr024_original_point3_kept` passes. Every `amendment_*` assertion, `adr024_has_630_amendment` and both `spec_step4_*` fail.

- [ ] **Step 3: shellcheck**

Run: `shellcheck -x -e SC1091 tests/run-azdo-collect-checkout-doc-tests.sh`
Expected: no output.

- [ ] **Step 4: Commit**

```bash
git add tests/run-azdo-collect-checkout-doc-tests.sh
git commit -m "test(azdo): pin the record of where the agent bundle is collected (#630)"
```

### Task 2: ADR-024 amendment

**Files:** `docs/DECISIONS.md`

- [ ] **Step 1: Append the amendment to ADR-024**

In `docs/DECISIONS.md`, find ADR-024's last line:

```markdown
**Source:** `docs/superpowers/specs/2026-11-16-azdo-agent-user-boundary-design.md`
```

Directly after it, and before `## ADR-025`, insert a blank line and then this text verbatim. Keep one blank line before the `## ADR-025` heading.

```markdown
**Amendment (2026-12-19, #630).** The agent's bundle is collected into the
driver's own checkout, not into a fresh clone. The #591 spec
(`docs/superpowers/specs/2026-11-16-azdo-agent-user-boundary-design.md`, steps
4 and 5) has the driver verify the bundle in a fresh clone of its own, and judge
and publish from that clone. #626 shipped it differently, on purpose.
`boundary_collect` (`scripts/lib/agent-boundary.sh`) verifies the bundle in the
pipeline's checkout of the consumer repo and force-fetches it into
`refs/awf/collected`. Then `implement-azdo.sh` (`collect_agent_commits`) checks
it out onto the validated branch, and `azdo-self-fix.sh` (`collect_fix`)
fast-forwards the PR branch to it. Point 3 above describes this behaviour; this
amendment records why.

+ **The fresh clone guarded against something this checkout cannot hold.** It
  was meant to keep agent-controlled config and hooks away from the git calls
  that read the bundle. The driver's checkout is owned by `azp`, `awf-agent`
  cannot write it, and a bundle carries objects and one ref: no config, no
  hooks. What git runs here is set by this checkout's own `.git/config` and
  `.git/hooks`. The `core.hooksPath=/dev/null` and `core.fsmonitor=false` on
  every call in `agent-boundary.sh` are a second layer, not the reason. The
  later `git checkout -B` in `implement-azdo.sh` runs without them and is safe
  for the same reason.
+ **The checkout is vetted before any agent starts.**
  `checkout_has_credentials` refuses a checkout that carries a credential
  (point 4).
+ **No attempt inherits the last one's commits.** The fetch is forced
  (`+<ref>:refs/awf/collected`), and `reset_workspace` deletes
  `refs/awf/collected` and the agent's branch before the next attempt starts.
+ **Rejected: a fresh clone, as the spec said.** A clone from the remote would
  put a credential into the clone: a second authenticated path to the same
  data. A local clone of this checkout adds a copy but no boundary, because its
  objects come from the same place and the same `azp` user owns it.

The #626 review found no exploit in this arrangement. Points 1–6 are unchanged.
```

- [ ] **Step 2: Run the doc test**

Run: `bash tests/run-azdo-collect-checkout-doc-tests.sh`
Expected: every `adr024_*` and `amendment_*` assertion passes. Both `spec_step4_*` still fail, so the exit code is 1.

- [ ] **Step 3: Commit**

```bash
git add docs/DECISIONS.md
git commit -m "docs(azdo): record that the bundle is collected into the driver checkout (#630)"
```

### Task 3: Point the #591 spec at the amendment

**Files:** `docs/superpowers/specs/2026-11-16-azdo-agent-user-boundary-design.md`

- [ ] **Step 1: Add the note under step 4**

In `docs/superpowers/specs/2026-11-16-azdo-agent-user-boundary-design.md`, step 4 "Collect (as `azp`)" ends with this line:

```markdown
   (allowlisted fields, strict types, fail closed).
```

Directly after it, and before the `5. **Judge and publish (as `azp`).**` line, insert the following. The blockquote is indented three spaces so it stays inside list item 4. Put a blank line before it and a blank line after it.

```markdown

   > **As built (#630):** the bundle is verified in the driver's own checkout,
   > not a fresh clone, and step 5 runs there too. ADR-024's
   > "Amendment (2026-12-19, #630)" in `docs/DECISIONS.md` records why.

```

Change nothing else in the spec.

- [ ] **Step 2: Run the doc test**

Run: `bash tests/run-azdo-collect-checkout-doc-tests.sh`
Expected: `13 passed, 0 failed`, exit 0.

- [ ] **Step 3: Commit**

```bash
git add docs/superpowers/specs/2026-11-16-azdo-agent-user-boundary-design.md
git commit -m "docs(azdo): point the #591 spec at the ADR-024 collect amendment (#630)"
```

### Task 4: Full verification

**Files:** none (verification only)

- [ ] **Step 1: Full Layer-1 suite**

Run: `bash tests/run-all.sh`
Expected: exit 0. The summary includes `run-azdo-collect-checkout-doc-tests.sh`.

- [ ] **Step 2: Lint**

Run: `pre-commit run --all-files`
Expected: every hook passes. That includes markdownlint-cli2, typos, shellcheck and end-of-file-fixer. If markdownlint flags the list-nested blockquote in the spec, keep the indentation and fix only what the rule names.
