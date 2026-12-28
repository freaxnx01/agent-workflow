Follow-up from a review.

## Acceptance Criteria

- [ ] The prompt names R&D paths such as `a\nb` and {{DIFF}} literally.
- [ ] The probe header states the real exit codes.

## Implementation Plan

# Sandbox-excluded paths Implementation Plan

### Task 1: Name the excluded paths

**Files:** `scripts/exclude.sh`, `tests/run-exclude-tests.sh`

### Task 2: Run the suite

**Files:** none (verification only)

### Task 3: Review leftovers

**Files:** `tests/run-scrub-tests.sh`, `scripts/probe.sh:3-9`, `docs/hardening.md`

## Spec

[spec](docs/spec.md)
