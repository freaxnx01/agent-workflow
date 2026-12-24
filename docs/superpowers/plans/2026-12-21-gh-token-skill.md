# gh-token skill Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A user-level skill `gh-token` for the Claude desktop app that creates or renews GitHub tokens through Claude in Chrome, plus a user-run helper `gh-token-store` that moves the token from the clipboard into Passbolt and an optional target.

**Architecture:** The skill lives in `skills/gh-token/` (installed by `setup/link-skills.sh`, zipped once for the Claude app). The helper ships inside the skill folder (`skills/gh-token/scripts/gh-token-store.sh`) so it installs with it. Claude Code sessions learn the handover line from a new partial.

**Tech Stack:** Bash (helper + Layer-1 tests via `tests/run-all.sh`), go-passbolt-cli (`passbolt`), Markdown (SKILL.md, partial).

**Spec:** `docs/superpowers/specs/2026-12-21-gh-token-skill-design.md`

## Global Constraints

- Claude never reads, prints, types or stores a token value; it only clicks GitHub's copy button.
- Claude never confirms 2FA / sudo mode and never enters a password.
- `gh-token-store` is run by the user only; it prints `stored in Passbolt: <name>` / `written to <target>`, never the value, and clears the clipboard afterwards.
- No reuse of the runner PAT, no fallback to the `gho_` login.
- SKILL.md ends with: "If you run into blockers, find a solution and update this skill for the future."
- Bash: `set -euo pipefail`, passes `just lint-shell` (shellcheck).

## Review Focus

- Empty or multi-line clipboard (user copied something else) → helper refuses before touching Passbolt (exit 2, message "clipboard does not look like a GitHub token"). Test in Task 1.
- Passbolt name matches two resources → helper refuses (exit 3) instead of updating a random one. Test in Task 1.
- Target write fails (ssh down) after Passbolt succeeded → helper exits non-zero, says Passbolt is already updated, and still clears the clipboard. Test in Task 1.
- Token value never appears on stdout/stderr, even with `--to` or on errors. Test in Task 1 (grep the captured output for the fake token).
- 2FA page appears mid-flow → skill stops and waits for the user's "fertig", never types. Covered by SKILL.md wording in Task 2 (manual check).

---

### Task 1: gh-token-store helper

**Files:**
- Create: `skills/gh-token/scripts/gh-token-store.sh`
- Test: `tests/run-gh-token-store-tests.sh` (discovered by `tests/run-all.sh`)

**Interfaces:**
- Produces: `gh-token-store.sh "<passbolt name>" [--description "<text>"] [--to <target>]`
  - `<target>` is `<ssh-host>:<path>` or `pct:<ctid>@<pve-ssh-host>:<path>`.
  - Exit codes: 0 ok; 2 bad clipboard; 3 ambiguous Passbolt name; 4 Passbolt error; 5 target write failed; 64 usage.
  - Seams for tests (env): `GH_TOKEN_STORE_CLIP_READ` (default: `powershell.exe -NoProfile -Command Get-Clipboard` if present, else `wl-paste -n`, else `xclip -o -selection clipboard`), `GH_TOKEN_STORE_CLIP_CLEAR` (default: matching clear command), `PASSBOLT_BIN` (default `passbolt`), `SSH_BIN` (default `ssh`).

- [ ] **Step 1: Write the failing tests** in the style of `tests/run-ai-funnel-tests.sh` (section/pass/fail helpers), using mocks in a `mktemp -d` dir:
  - `store_new_resource_creates_in_passbolt`: clipboard `github_pat_FAKE123`, passbolt mock `list` returns `[]` → mock records `create resource --name "X" --password github_pat_FAKE123`; stdout is `stored in Passbolt: X`; clear mock called.
  - `store_existing_resource_updates_by_id`: `list` returns one id → `update resource --id <id> --password …`.
  - `store_ambiguous_name_exits_3`: `list` returns two ids → exit 3, no create/update call.
  - `store_bad_clipboard_exits_2`: clipboard empty, and clipboard `hello world\nsecond` → exit 2, passbolt mock never called. Accept only `^(ghp_|github_pat_)[A-Za-z0-9_]+$` after trimming CR/LF.
  - `store_to_ssh_target_pipes_token_on_stdin`: `--to h:/etc/x` → ssh mock called as `h 'umask 077; cat > /etc/x'` and its stdin equals the token.
  - `store_to_pct_target`: `--to pct:142@cirrus-pve:/etc/gh-runner/dispatch-pat` → ssh mock called as `cirrus-pve pct exec 142 -- sh -c 'umask 077; cat > /etc/gh-runner/dispatch-pat'`, stdin = token.
  - `target_failure_exits_5_and_clears`: ssh mock exits 1 → exit 5, stderr contains `Passbolt already updated`, clear mock called.
  - `token_never_printed`: across all cases above, captured stdout+stderr never contain `FAKE123`.
- [ ] **Step 2:** Run `bash tests/run-gh-token-store-tests.sh` → FAIL (script missing).
- [ ] **Step 3:** Implement `skills/gh-token/scripts/gh-token-store.sh`. Lookup via `"$PASSBOLT_BIN" list resource --filter 'Name == "<name>"' --column ID --json`; create with `--name --password --description` (description default: `created by gh-token-store <date>`), update with `--id --password` (and `--description` only if given). Clear the clipboard in an `EXIT` trap. Note in the header comment: go-passbolt-cli takes the secret as an argument, so it is briefly visible in the local process list; acceptable on the user's single-user desktop.
- [ ] **Step 4:** Run `bash tests/run-gh-token-store-tests.sh` and `just lint-shell` → all PASS.
- [ ] **Step 5:** Commit `feat(skills): add gh-token-store helper`.

### Task 2: gh-token skill

**Files:**
- Create: `skills/gh-token/SKILL.md`
- Modify: `justfile` (new recipe `skill-zip name`)
- Test: `tests/run-link-skills-tests.sh` (existing; must still pass with the new skill dir)

**Interfaces:**
- Consumes: Task 1 command line and exit codes.
- Produces: invocation grammar used by Task 3:
  `/gh-token neu name="…" [owner=freaxnx01] repo=<owner/repo>[,…] rechte="<Permission>: <R|RW>[, …]" laufzeit=<30d|90d|1y|YYYY-MM-DD> passbolt="<name>" [ziel=<target>]`
  `/gh-token erneuern name="…" typ=<classic|fine-grained> [laufzeit=…] passbolt="<name>" [ziel=<target>]`

- [ ] **Step 1:** Write SKILL.md. Frontmatter `name: gh-token`, description triggering on "/gh-token", "GitHub Token anlegen/erneuern", "PAT erneuern". Body (intent + guardrails, not click-by-click):
  - Tools: Claude in Chrome (load core set in one ToolSearch call; new tab via `tabs_create_mcp`).
  - Pages: new fine-grained `https://github.com/settings/personal-access-tokens/new`; fine-grained list `https://github.com/settings/personal-access-tokens`; classic list `https://github.com/settings/tokens`.
  - Flow: parse the line → show a one-screen summary (name, type, repos, permissions, expiry, Passbolt name, target) and ask "Token so anlegen?" → fill the form (permissions not named stay "No access") → click Generate/Regenerate → if GitHub shows sudo/2FA, say "Bitte 2FA bestätigen, dann 'fertig'" and wait; never type there → click the copy button next to the new token (never read it with get_page_text/read_page/screenshot zoom on the token) → print the `gh-token-store.sh` command with `--description "<purpose>, <permissions>, läuft ab <date>"` and `--to` if `ziel` was given.
  - Hard rules from Global Constraints, verbatim; plus: if GitHub's form differs from expectations, stop and describe, don't guess permissions.
  - Closing self-improving line.
- [ ] **Step 2:** Add `skill-zip name:` recipe: `cd skills && zip -r "${TMPDIR:-/tmp}/{{name}}.zip" "{{name}}"` and echo the path.
- [ ] **Step 3:** Run `bash tests/run-link-skills-tests.sh` and `just skill-zip gh-token` → pass; zip lists `gh-token/SKILL.md` and `gh-token/scripts/gh-token-store.sh`.
- [ ] **Step 4:** Commit `feat(skills): add gh-token skill for the Claude desktop app`.

### Task 3: Handover partial and docs

**Files:**
- Create: `partials/gh-token-handover.md`
- Modify: `partials/README.md` (list it), `CHANGELOG.md` (Unreleased)

**Interfaces:**
- Consumes: Task 2 invocation grammar.

- [ ] **Step 1:** Write the partial: when a session needs a new or renewed GitHub token, it does not send the user through GitHub; it prints one fenced `/gh-token …` line (Task 2 grammar) with name, repos, minimal permissions, expiry and Passbolt name, says "in der Claude-App einfügen", and waits for "Token liegt". On the PAT expiry reminder, offer the `erneuern` line for `GitHub PAT freaxnx01`.
- [ ] **Step 2:** List it in `partials/README.md`; CHANGELOG entry under Unreleased/Added.
- [ ] **Step 3:** Run `bash tests/run-all.sh` → all pass.
- [ ] **Step 4:** Commit `docs(partials): add gh-token handover partial`.

**After merge (user steps, not tasks):** upload the zip in the Claude app (Settings → Capabilities → Skills); install the skill in WSL on the desktop (`setup/link-skills.sh`) and set up go-passbolt-cli there; add `@…/partials/gh-token-handover.md` to the global CLAUDE.md.
