# Extend the pipe-into-early-exit guard beyond `tests/run-*-tests.sh` (#728)

## Intent

`producer | grep -q` under `set -o pipefail` is a flaky false failure: the reader
exits on the first match, the producer takes SIGPIPE (141), and pipefail turns a
successful match into a failed condition. #660 / #831 removed the shape from
`tests/run-*-tests.sh` and added `tests/run-no-grep-q-pipe-tests.sh`, but that
guard scans only `tests/run-*-tests.sh` (`-maxdepth 1`). The same bug class lives
in production code (#280 was in `scripts/`), and the guard has known blind spots.
This change closes the three scope notes parked from the PR #727 review.

## Goals

1. Every live pipe-into-early-exit site under `scripts/` is converted to a
   here-string (no allowlist).
2. The guard also scans `scripts/` and `tests/mocks/` (and `tests/lib/` if it
   ever exists), selects shell files correctly, and catches two more forms:
   - a pipe at line end (`producer |`) with the reader on the next line;
   - an env-prefixed reader (`| LC_ALL=C grep -q`).
   It stops flagging the shape inside a trailing `cmd  # … | grep -q …` comment.
   Each behaviour has a self-test fixture.
3. `| head -N` consumers in `tests/` are fixed where the risk is real, and the
   rest are justified once, in the guard header.

## Non-goals

- The 19 `| head` sites in `scripts/` (not in the AC).
- Inline `run:` bash in `.github/workflows/*.yml` and bash blocks in `commands/*.md`.
- Adding `| head` to the guard regex. #831 left it out on purpose ("~90 `| head`
  sites in the suite cut short outputs"); this keeps that decision.

## Anti-goals

- A per-site "documented safe" annotation syntax in the guard — a new mechanism to
  maintain, and every annotated site is one future edit away from being unsafe.
- Scanning non-shell files under `scripts/` (`*.md` prompts, `*.mjs`,
  `package.json`): example code in a prompt would be a false positive.

## Current state (measured 2026-12-19 with the guard's own `SHAPE`)

`scripts/` hits (22): `migrate-gh-issues-to-azdo.sh:143,168`,
`find-next-blocked-issue.sh:162`, `check-merge-envelope.sh:412`,
`verify-or-recover-pr.sh:89`, `classify-task.sh:222,225`,
`lib/integration-status.sh:91,264,280,303,314`, `lib/detect-forge.sh:76`,
`lib/parse-enrich-args.sh:21,24,28`, `build-agent-prompt.sh:163`,
`classify-failure.sh:124,176,189,191,197`.

`tests/mocks/`: 0 hits (all files are extensionless bash scripts plus three
subdirectories). `tests/lib/`: does not exist. Continuation-line and env-prefixed
forms: 0 current hits anywhere — the new rules are preventive.

`parse-enrich-args.sh:21-28` is a live bug, not just style: a SIGPIPE there makes
`$(echo … | grep -q … && echo yes || echo no)` print `no`, silently dropping
`--quick`/`--headless`/`--accept-low` when the caller runs under pipefail.

## Approaches

1. **Convert every site, extend the guard without an allowlist** (chosen).
   Uniform, already the remedy the guard header prescribes, and the guard can stay
   a pure regex scan.
2. Convert some, annotate the rest as safe. The AC allows it, but the guard would
   then need an annotation syntax (anti-goal) and every site still needs analysis.
3. Replace the regex guard with a bash parser (e.g. `shfmt --to-json`). Precise,
   but adds a tool dependency the runners do not have; rejected.

## Design

### Site conversions (`scripts/`)

Plain here-string for a single-stage producer of a variable:

```bash
grep -qxF -- "$1" <<< "$project_types"
```

Capture-first for a command producer or multi-stage producer:

```bash
grep -qFx -- "$closed_ref" <<< "$(tr ' ' '\n' <<< "$blocked_by")"
grep -q -- '-n' <<< "$(help wait 2>/dev/null)"
grep -qiF -- "$host" <<< "$(tea logins list 2>/dev/null)"
```

`grep -m1` site (`integration-status.sh:264`):
`line="$(grep -m1 -E "^[[:space:]]*${key}:" <<< "$text" || true)"`.

`printf '%s' "$x" | grep` → `grep … <<< "$x"` adds a trailing newline; every
converted pattern is a line-content match, so the result is unchanged.

### Guard (`tests/run-no-grep-q-pipe-tests.sh`)

- **Scan-only mode takes a root directory** (`[ROOT]`) instead of a flat dir.
  Under ROOT it scans:
  - `tests/run-*-tests.sh` (maxdepth 1, excluding the guard itself),
  - `scripts/` recursively, files named `*.sh`,
  - `tests/mocks/` and `tests/lib/` (when present) recursively, files named
    `*.sh` **or** whose first line is a `bash`/`sh` shebang.
  `tests/fixtures/` is never scanned. Without arguments ROOT is the repo root.
- **Pre-pass (awk)** per file, before matching:
  - drop full-line comments (as today);
  - strip a trailing comment: from the first `#` preceded by whitespace to end
    of line;
  - join a line ending in `|` (optionally followed by whitespace) or `\` with the
    next line, reporting the first line's number.
- **Regex**: allow an optional run of `NAME=value ` assignments between `|` and
  `grep`/`awk` in all three alternatives.
- Header gains a `| head` justification paragraph (below).

### `| head -N` in `tests/`

Criterion, written once in the guard header: SIGPIPE needs a writer that writes
**again after** `head` exits. An external stdio-buffered tool (`grep`, `sed`,
`find`) with a few lines of output writes once at exit, so `head` cannot cut it
short; a shell function or builtin loop writes per `printf`/`echo` and can. A
substitution in argument position (`assert_eq … "$(… | head -1)"`) does not
propagate its status to `set -e`; an assignment does.

Fixed (`head -N` → `sed -n '1,Np'`, which reads to EOF):

- `tests/run-azdo-cutover-doc-tests.sh:94-95` — named in the issue; becomes
  `grep -nF -m1 -- '…' <<< "$step2" | cut -d: -f1`.
- Shell-function writers: `tests/run-azdo-lib-tests.sh:116,123,139,469`,
  `tests/run-migrate-gh-issues-tests.sh:309`,
  `tests/run-forge-adapter-tests.sh:369,378`.

Justified by the criterion: the remaining ~80 sites (external single-write
producers, argument positions, `|| true`).

## Left to the builder

- Exact awk for the pre-pass; it must keep reported line numbers pointing at the
  original first line.
- Wording of the header paragraphs.
