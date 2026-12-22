#!/usr/bin/env bash
#
# run-pipeline-ref-skew-tests.sh — Layer-1 tests for the pipeline-ref skew
# preflight (#323): a consumer that pins `uses: …@vN` but leaves `pipeline-ref`
# at its default (`main`) runs vN's workflow against main's scripts, and when a
# script was renamed on main the run dies with a bare `exit 127`.
#
# Two levers are covered:
#   1. Tombstones — scripts/check-auto-review-gate.sh and
#      scripts/check-preview-gate.sh exist on main only to name the skew for
#      frozen `@v1` consumers (v1 no longer moves, so a workflow-side fix never
#      reaches them).
#   2. The workflow-side preflight — each in-scope workflow declares a
#      workflow-level `env: REQUIRED_PIPELINE_SCRIPTS` and runs a verify step
#      after every scripts checkout/mirror. The list is kept equal to the set of
#      `.claude-pipeline/scripts/*.{sh,mjs}` paths that workflow references, so a
#      future rename cannot silently weaken the preflight.
#
# Usage: tests/run-pipeline-ref-skew-tests.sh
# Exit codes: 0 all pass; 1 at least one assertion failed.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

PASS=0
FAIL=0
FAIL_NAMES=()

section() { printf '\n── %s ──\n' "$1"; }
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() {
  FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1")
  printf '  ✗ %s\n' "$1"
  [[ $# -gt 1 ]] && printf '      %s\n' "$2"
  return 0
}
assert_eq() {
  if [[ "$3" == "$2" ]]; then pass "$1"; else fail "$1" "expected: $2 | actual: $3"; fi
}
assert_has() {
  if [[ "$3" == *"$2"* ]]; then pass "$1"; else fail "$1" "missing: $2 | in: $3"; fi
}
assert_lacks() {
  if [[ "$3" == *"$2"* ]]; then fail "$1" "unexpected: $2 | in: $3"; else pass "$1"; fi
}

section "tombstones"
for pair in "check-auto-review-gate.sh:check-ai-merge-gate.sh" \
            "check-preview-gate.sh:check-human-merge-gate.sh"; do
  old="${pair%%:*}"; new="${pair##*:}"
  rc=0; out="$(PIPELINE_REF=main bash "$ROOT/scripts/$old" 2>&1)" || rc=$?
  assert_eq "$old exits 1" "1" "$rc"
  assert_has "$old emits an error annotation" "::error" "$out"
  assert_has "$old names itself" "$old" "$out"
  assert_has "$old names its successor" "$new" "$out"
  assert_has "$old names the pipeline-ref value" "pipeline-ref=main" "$out"
  assert_has "$old gives the remedy" "uses:" "$out"
  # A tombstone must never look like a working gate: callers branch on
  # `enabled=true|false`, and a line opening with `true`/`false` would be read
  # as a verdict rather than as a failure.
  assert_lacks "$old prints no gate value (true)" $'\ntrue' $'\n'"$out"
  assert_lacks "$old prints no gate value (false)" $'\nfalse' $'\n'"$out"
  rc=0; out="$(bash "$ROOT/scripts/$old" 2>&1)" || rc=$?
  assert_eq "$old exits 1 with PIPELINE_REF unset" "1" "$rc"
  assert_has "$old falls back to main when PIPELINE_REF is unset" "pipeline-ref=main" "$out"
done

section "workflow manifests"
for wf in agent-implement agent-review; do
  f="$ROOT/.github/workflows/$wf.yml"
  referenced="$(grep -oE '\.claude-pipeline/scripts/[A-Za-z0-9_./-]+\.(sh|mjs)' "$f" \
    | sed 's#^\.claude-pipeline/##' | sort -u)"
  listed="$(awk '/^  REQUIRED_PIPELINE_SCRIPTS: >-/{p=1; next}
                 p && /^    [^ ]/{sub(/^ +/, ""); print; next} p{exit}' "$f" | sort -u)"
  assert_eq "$wf: list equals referenced scripts" "$referenced" "$listed"
  missing=''
  while IFS= read -r s; do [[ -z "$s" || -e "$ROOT/$s" ]] || missing+="$s "; done <<< "$listed"
  assert_eq "$wf: every listed script exists" "" "$missing"
  mirrors="$(grep -c 'name: Mirror local scripts to .claude-pipeline (self-test mode)' "$f" || true)"
  checks="$(grep -c "name: Verify pipeline-ref provides this workflow's scripts" "$f" || true)"
  assert_eq "$wf: one preflight per scripts checkout" "$mirrors" "$checks"
  # Ordering: the preflight reads the mirrored copy, so it has to sit *after*
  # the mirror step, in every job. Flattening both step names to one token per
  # occurrence turns that into a single string comparison.
  order="$(grep -E "name: (Mirror local scripts to \.claude-pipeline|Verify pipeline-ref provides)" "$f" \
    | sed -E 's/.*name: (Mirror|Verify).*/\1/' | paste -sd' ')"
  expected_order=''
  for ((i = 0; i < mirrors; i++)); do expected_order+="${expected_order:+ }Mirror Verify"; done
  assert_eq "$wf: preflight follows each mirror" "$expected_order" "$order"
done

section "preflight behaviour"
# Structure alone does not prove the step works, so run its actual `run:` body —
# lifted out of the workflow, not retyped — against a fixture .claude-pipeline/.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# preflight_body WORKFLOW — the run: script of the verify step, as the runner
# would execute it. Every occurrence is identical; the first one is the contract.
preflight_body() {
  python3 - "$1" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
want = "Verify pipeline-ref provides this workflow's scripts"
for job in wf["jobs"].values():
    for step in job.get("steps", []):
        if step.get("name") == want:
            sys.stdout.write(step["run"])
            sys.exit(0)
sys.exit(f"no step named {want!r}")
PY
}

body="$(preflight_body "$ROOT/.github/workflows/agent-implement.yml")"
assert_has "the step body reads the manifest" 'REQUIRED_PIPELINE_SCRIPTS' "$body"

mkdir -p "$WORK/.claude-pipeline/scripts/lib"
touch "$WORK/.claude-pipeline/scripts/present.sh" \
      "$WORK/.claude-pipeline/scripts/lib/present-lib.sh"

# run_preflight MANIFEST — the body's exit status and stdout, from $WORK.
run_preflight() {
  ( cd "$WORK" && REQUIRED_PIPELINE_SCRIPTS="$1" PIPELINE_REF=main bash -c "$body" ) 2>&1
}

rc=0; out="$(run_preflight 'scripts/present.sh scripts/lib/present-lib.sh')" || rc=$?
assert_eq "every script present → exit 0" "0" "$rc"
assert_eq "every script present → silent" "" "$out"

rc=0; out="$(run_preflight 'scripts/present.sh scripts/gone.sh scripts/lib/also-gone.sh')" || rc=$?
assert_eq "a missing script → exit 1" "1" "$rc"
assert_eq "a missing script → exactly one annotation" "1" "$(grep -c '::error' <<< "$out")"
assert_has "the annotation carries the skew title" '::error title=agent-workflow version skew::' "$out"
assert_has "the annotation names pipeline-ref" 'pipeline-ref=main' "$out"
assert_has "the annotation names a missing script" 'scripts/gone.sh' "$out"
assert_has "the annotation names every missing script" 'scripts/lib/also-gone.sh' "$out"
assert_lacks "the annotation does not name a present script" 'scripts/present.sh' "$out"
assert_has "the annotation gives the remedy" 'pipeline-ref matching the ref in your uses: line' "$out"

printf '\n── summary ──\n  %d passed, %d failed\n' "$PASS" "$FAIL"
if ((FAIL > 0)); then
  printf '  failed:\n'
  for n in "${FAIL_NAMES[@]}"; do printf '    - %s\n' "$n"; done
  exit 1
fi
