# gh-token skill: create and renew GitHub tokens without clicking through GitHub

Status: approved in conversation 2026-12-21 (short design).

## Intent

The user does not want to click through GitHub's settings pages any more to create or renew
tokens (fine-grained tokens such as the nightly dispatch token, the classic `GitHub PAT freaxnx01`).
A Claude Code session that notices a token is needed hands over a ready-made request; a skill in
the Claude desktop app drives Chrome (Claude in Chrome) and does the GitHub part.

## Goals

- The Claude Code session prints one pasteable invocation line, e.g.
  `/gh-token neu name="rhyflitzer nightly dispatch" repo=freaxnx01/game-rhyflitzer rechte="Actions: RW" laufzeit=1y passbolt="GitHub PAT rhyflitzer nightly dispatch" ziel=ct142:/etc/gh-runner/dispatch-pat`
  and `/gh-token erneuern name="..." ...` for a renewal (classic: Regenerate; fine-grained: Regenerate on the token page).
- The desktop skill opens the right GitHub page, fills name, expiry, resource owner, repository
  access and permissions, and clicks Generate/Regenerate once the user confirms in chat.
- It clicks GitHub's copy button so the token lands in the clipboard. Claude never reads, prints or
  types the token value.
- It then shows the user one ready-to-run command: `gh-token-store "<Passbolt name>" [--to <target>]`.

## gh-token-store (user-run helper)

- Reads the token from the clipboard, creates or updates the Passbolt resource (password field;
  description gets purpose, scopes and expiry date), optionally writes it to the target, then
  clears the clipboard. Prints only "stored in Passbolt: <name>" / "written to <target>", never the value.
- The user runs it. Claude never runs it (fixed rule: Claude does not enter tokens anywhere).

## Non-goals and anti-goals

- No 2FA/sudo-mode confirmation by Claude, no password entry. The user confirms GitHub's 2FA.
- No token value in chat, logs, files written by Claude, or URL parameters.
- No reuse of the runner PAT for dispatch; no fallback to the `gho_` login.
- Not a scheduler: reminders about expiry stay with the Claude Code sessions (global CLAUDE.md rule).

## Constraints

- Desktop is Windows (the user works in WSL; `wclip`). Clipboard and Passbolt CLI availability on
  the desktop side are for the plan to settle; the helper may live in WSL and read the Windows
  clipboard via `powershell.exe Get-Clipboard`.
- Targets on homelab hosts (e.g. CT 142 via `cirrus-pve` + `pct exec 142`) are reached with the
  user's own SSH from the desktop.
- Skill source lives in agent-workflow `skills/gh-token/SKILL.md` (synced user skills); a zip of
  the same folder is uploaded once to the Claude app (Settings → Capabilities → Skills). The helper
  lives in `scripts/` and is installed by `/update-commands`.
- The skill ends with the self-improving line (skill-authoring partial).

## Approaches

1. **Chosen:** Claude Code session hands over a pasteable line; desktop skill drives Chrome; token
   via GitHub's copy button into the clipboard; user-run `gh-token-store` writes Passbolt and target.
2. Claude writes the token into Passbolt itself (browser or CLI): ruled out, Claude never enters
   tokens anywhere, even with the user's permission.
3. Fully manual (today): ruled out, it is what the user wants to stop.

## Left to the builder

- Exact GitHub selectors/flow (fine-grained form, classic Regenerate, sudo-mode page), and how the
  skill detects the 2FA step and waits for the user.
- Passbolt CLI commands for create vs update (lookup by name), and where the helper runs.
- A short line in the global CLAUDE.md GitHub-auth section: "to renew, run /gh-token in the desktop app".
