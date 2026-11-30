# Tests: no `printf | grep -q` under pipefail (#660) — Design

## Problem

`tests/run-enrich-batch-doc-tests.sh` fails intermittently, and different
assertions fail on different runs. Its `check()` (`tests/run-enrich-batch-doc-tests.sh:33-40`)
runs:

```bash
if printf '%s\n' "$text" | grep -q "$flags" -- "$pattern"; then
```

under `set -euo pipefail` (line 15). `grep -q` exits on the first match. When
`printf` has not finished writing, it dies of SIGPIPE (exit 141) and
`pipefail` turns a successful match into a false condition. The test then
reports `no match for: ...` although the text matches.

This is the same class as #280 (`scripts/classify-turns.sh:110-117`, fixed there
with a here-string) and #547. The production script was fixed; the test tree was
not swept.

## Evidence (reproduced headless, 2026-11-30)

Confirmed by the orchestrating session on the merged-#666 branch:

- `bash tests/run-all.sh`: `run-enrich-batch-doc-tests.sh` failed in 2 of 2 runs,
  each time on different assertions (run 1: six whole-doc `check`s such as
  "mentions isolation", "mentions worktree", "links enrich.md#cost-rules";
  run 2: only "names the 'quick and clear' group"). Standalone: 46/46 several
  times. Clean `origin/main`: `run-all` passed once (67/67).

Reproduced and measured by this enrich run (8-core box, `commands/enrich-batch.md`
= 9063 bytes):

| Experiment | Result |
|---|---|
| `printf '%s\n' "$doc" \| grep -q -E '^# '` under pipefail, 2000 runs, idle | **29 failures (1.45 %), every one exit status 141** (SIGPIPE) |
| same, pattern `isolation`, 6 parallel loops x 1000 runs | **548-588 failures per 1000 (55-59 %), every one exit 141** |
| here-string `grep -q -E -- 'isolation' <<<"$doc"`, 6 parallel x 1000 | **0 failures in 6000** |
| the real runner `tests/run-enrich-batch-doc-tests.sh`, idle, 40 runs | **2 failing runs (5 %)**; names seen: `calls autopilot_candidates`, `every subagent prompt carries the confirmed answers` |
| the real runner, 6 in parallel x 15 runs | **90 of 90 runs failed** |
| 10-byte and 9 KB single-line texts, idle | 0 to 5 failures per 1000: needs a multi-line text that is not delivered in a single write |

Mechanism, as far as measured: exit status is 141 in every failure, so the
failure is SIGPIPE on `printf`, not a grep or pattern problem. It needs a text
large enough that `printf` writes it in more than one chunk (and a final `\n`
write after the text), so grep can match, exit, and close the pipe before the
last write. The exact chunking was not traced: `strace` is not installed on the
box. The rate rises with CPU contention, which is why a loaded `run-all.sh`
(many runners in parallel on CI or a busy box) fails far more often than a quiet
standalone run, and why the failing assertions differ run to run.

## Sweep: same shape elsewhere

`grep -E '\|\s*grep( +-[a-zA-Z-]+)* +-[a-zA-Z]*q' tests/*.sh`:

- **53 live sites in 15 of the 68 `tests/run-*-tests.sh`** (54 raw matches; one is a comment), all under `set -o pipefail`.
  47 are `printf ... | grep -q*`, 1 is `echo ... | grep -q*`, the rest are
  multi-stage (`printf | tr | grep -q`, `grep -A3 | grep -qF`, `! printf | grep -qF`).
- Per file: `run-azdo-cutover-doc-tests.sh` 12, `run-enrich-headless-doc-tests.sh` 13,
  `run-azdo-validation-pool-tests.sh` 10, `run-autopilot-driver-tests.sh` 5,
  `run-azdo-markdown-doc-tests.sh` 2, `run-enrich-cost-rules-doc-tests.sh` 2,
  and one each in `run-advisor`, `run-autopilot-candidates`, `run-azdo-pipeline-run`,
  `run-azdo-tag-guard`, `run-enrich-batch-doc`, `run-integration-status`,
  `run-new-milestone`, `run-plan-coverage`, `run-run-report-golden`.
- `tests/run-script-tests.sh:703` is the one comment match: it documents the #280 regression test
  for `classify-turns.sh`; not a live pipe.

**Decision for the fix: cover all of them.** The issue's AC says "no
`printf … | grep -q` remains under pipefail in `tests/`", the change is
mechanical, and the other runners are only less flaky because their inputs are
smaller or the match is late, not because they are correct. A fix to one file
would leave the same failure waiting in `run-enrich-headless-doc-tests.sh` (a
13-site doc test of the same kind).

## Design

1. **Replace each pipe with a here-string**, `grep -q… -- "$pattern" <<< "$text"`,
   which has no pipe and no writer to signal (the form already used in
   `scripts/classify-turns.sh:117`). Multi-stage forms capture the earlier stage
   in a command substitution first, so the pipe's producer finishes before grep
   starts: `grep -qF -- "$p" <<< "$(tr -s '[:space:]' ' ' <<< "$text")"`.
2. **Add a guard runner** `tests/run-no-grep-q-pipe-tests.sh` that fails when any
   `tests/run-*-tests.sh` (itself excluded) contains the `| grep -q` shape on a
   non-comment line. `run-all.sh` discovers it automatically. Without it the
   shape comes back with the next doc test, as it did after #280.
3. **Out of scope, recorded:** see Discoveries.

## Acceptance criteria

- [ ] No `printf … | grep -q` (any `-q` flag cluster, also `echo … | grep -q`) remains
      in `tests/run-*-tests.sh`
- [ ] `tests/run-no-grep-q-pipe-tests.sh` exists, fails on a fixture containing the
      shape and passes on the tree
- [ ] `bash tests/run-enrich-batch-doc-tests.sh` passes 100 of 100 runs while 6
      copies run in parallel (before the fix: 90 of 90 runs failed under that load)
- [ ] `bash tests/run-all.sh` passes 20 times in a row
- [ ] No assertion was loosened or removed; every converted site keeps its
      pattern, flags and failure message

## Discoveries (not acted on)

- `scripts/*.sh` and `scripts/lib/*.sh` carry 22 more `| grep -q` sites. Production
  code, same class as #280; each needs a look at whether its input can be large.
  Park as a separate issue.
- Early-exit consumers other than `grep -q` have the same hazard in `$(…)`:
  `tests/run-azdo-cutover-doc-tests.sh:94-95`, `tests/run-azdo-isolation-tests.sh:96-97`,
  `tests/run-autopilot-driver-tests.sh:281` (`printf … | grep -n … | head -1`).
  The AC names `grep -q`; park these too.

## Assumptions

- **A1** [high] The cause is SIGPIPE of `printf` under `pipefail`. Rejected: a
  pattern or `grep` bug, a test-order dependency. Every one of 600+ failures in
  the repro had status 141, and the here-string variant had 0 failures in 6000
  (`tests/run-enrich-batch-doc-tests.sh:35`).
- **A2** [high] Fix with a here-string, not `[[ =~ ]]`. Rejected: `[[ =~ ]]` changes
  regex dialect (ERE vs. bash, and breaks the `-F`/`-i` flags `check()` accepts).
  `scripts/classify-turns.sh:117` already uses the here-string form.
- **A3** [med] Cover all 53 live sites in 15 runners, not only the file in the title.
  Rejected: fixing `run-enrich-batch-doc-tests.sh` alone. The AC says "no
  `printf … | grep -q` remains under pipefail in `tests/`", which needs the sweep.
  A reviewer who wants a smaller diff could disagree.
- **A4** [med] Add a guard runner. Rejected: relying on review. The same class was
  fixed once in #280 for `scripts/` and recurred in `tests/`. A reviewer could
  call the guard scope creep, but it is one small test file.
- **A5** [med] "20 times in a row" is verified on a quiet box and, additionally,
  `run-enrich-batch-doc-tests.sh` under 6-way parallel load (where it failed 90
  of 90 before). A quiet-box 20/20 alone is a weak proof: the standalone failure
  rate was 5 %.
- **A6** [med] `scripts/` sites and the `| head -1` consumers stay out of scope
  (see Discoveries). The AC is limited to `tests/` and `grep -q`.

## Consequences

- Every converted test now holds the whole text in a here-string (bash writes it
  to a temp file or pipe): no behavior change for assertions, slightly different
  cost for very large texts. All texts here are under 70 KB.
- A new runner raises the discovered runner count by one (`run-all.sh` prints the
  total; the 68 known today become 69).
