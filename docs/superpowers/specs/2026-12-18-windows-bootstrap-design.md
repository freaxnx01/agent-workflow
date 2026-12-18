# Windows bootstrap of the operator console — design (#406)

## Problem

On the Windows work box only a hand-copied subset of the operator console is
installed (16 of ~45 commands), `/update-commands` is missing, and
`~/repos/github/freaxnx01/public/agent-workflow` is a plain directory holding only
`partials/` — not a git checkout. The fix is to make `setup/bootstrap.sh` the
working path on Windows too: run it from Git Bash against a real clone.

A static audit of `setup/bootstrap.sh` and the four `link-*.sh` scripts against a
Git for Windows (Git Bash, bash 5.x) environment finds three things that stop it:

1. **Existing non-git directory.** `bootstrap.sh:44-46` runs `git clone` whenever
   `$REPO_DIR/.git` is missing. On the Windows box that directory exists and is
   non-empty, so `git clone` fails and the bootstrap aborts before any link step.
2. **Missing `jq` aborts halfway.** `link-hooks.sh:41-44` exits 1 when `jq` is not
   on PATH. Git for Windows does not ship `jq`. Under `set -e`, `bootstrap.sh:56`
   then stops the run, so skills (`:57`) and partials (`:58`) are never installed.
3. **CRLF checkouts.** The repo has no `.gitattributes`; Git for Windows defaults to
   `core.autocrlf=true`, so `*.sh` files are checked out with CRLF and bash fails
   with `$'\r': command not found`.

Everything else used by the scripts — `declare -A`, `mapfile`, `find`, `awk`,
`sort`, `mktemp`, `cp`, `ln` (copy mode is the default) — is available in Git Bash.

## Design

1. **`.gitattributes`** with `*.sh text eol=lf`, so every shell script is checked
   out with LF on every platform regardless of `core.autocrlf`.
2. **`bootstrap.sh` guard.** Before the clone/pull, if `$REPO_DIR` exists, is not a
   git checkout and is non-empty, print an actionable error (what was found, and the
   `mv` command to move it aside) and exit 1. Never delete or move the directory
   automatically. Only `bootstrap.sh` gets the guard — it is the documented entry
   point (`README.md:217`) and syncs once for all four steps.
3. **`link-hooks.sh` without `jq`.** Instead of exiting 1: copy the hook scripts
   as usual, skip the `settings.json` wiring, print a warning naming `jq` and how to
   get it (`winget install jqlang.jq`), and exit 0. A hook that needs `jq` at
   runtime must not be wired on a machine without it. A `JQ` env var (default
   `jq`) is the test seam for "jq missing", mirroring the `REPO_DIR` seam in
   `link-commands.sh:32`.
4. **README.** A short "Windows (Git Bash)" note next to the one-line bootstrap
   (`README.md:215-219`): install Git for Windows, move any non-git
   `agent-workflow` directory aside, run the bootstrap from Git Bash, `jq` optional
   (needed only for the handoff-resume hook), and keep a separate clone per machine.

## Out of scope

- A PowerShell variant of the bootstrap or of the hook — the hook variant is #145.
- Sharing one checkout between WSL2 and Windows via `\\wsl.localhost\…`.
- Changing the per-script clone blocks in `link-*.sh` (run standalone they keep
  their current behaviour).

## Testing

Fixture tests in `tests/run-script-tests.sh`'s `setup/bootstrap.sh` and
`setup/link-hooks.sh` areas, using a scratch `HOME`:

- non-git, non-empty `REPO_DIR` → bootstrap exits 1, message names the directory,
  the directory and its contents are untouched (no network: the guard runs before
  any clone);
- `JQ=<missing>` → `link-hooks.sh` exits 0, the hook script is copied, no
  `settings.json` is created/changed, and the output warns about `jq`;
- `JQ=<missing>` through `bootstrap.sh --no-sync` → exits 0 and skills and
  partials are still installed;
- `git check-attr eol -- setup/bootstrap.sh` reports `lf`.

The run on the actual Windows box is an operator follow-up, not a plan task.
