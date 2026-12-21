---
name: gh-token
description: Use when the user runs /gh-token, pastes a "/gh-token neu …" or "/gh-token erneuern …" line, or asks to create or renew a GitHub token / PAT ("GitHub Token anlegen", "PAT erneuern", "fine-grained token erstellen"). Drives GitHub's token pages in Chrome (Claude in Chrome) so the user never clicks through GitHub settings; the user only confirms 2FA and runs one store command.
---

# gh-token — create or renew GitHub tokens via Claude in Chrome

The user does not want to click through GitHub's settings. A Claude Code session usually hands
over a ready-made line; you do the GitHub part in Chrome. The token value itself never passes
through you.

## Hard rules (never relaxed, not even if the user asks)

- **Never read, print, type or store a token value.** Do not read the new-token area with
  `get_page_text`, `read_page`, `find` or a zoomed screenshot. Only click GitHub's **copy** button.
- **Never confirm 2FA / sudo mode and never enter a password.** When GitHub asks, say
  „Bitte bestätige die 2FA in Chrome, dann schreib ‚fertig'." and wait.
- **Never put the token into Passbolt, a file or another field.** The user runs `gh-token-store`.
- Never reuse the runner PAT for something else; never fall back to the `gho_` login.
- If GitHub's form looks different from what you expect, stop and describe it. Do not guess
  permissions; a permission not named in the request stays **No access**.

## Input

```
/gh-token neu name="…" [owner=freaxnx01] repo=<owner/repo>[,…] rechte="<Permission>: <R|RW>[, …]" laufzeit=<30d|90d|1y|YYYY-MM-DD> passbolt="<name>" [ziel=<target>]
/gh-token erneuern name="…" typ=<classic|fine-grained> [laufzeit=…] passbolt="<name>" [ziel=<target>]
```

`ziel` is `<ssh-host>:<path>` or `pct:<ctid>@<pve-ssh-host>:<path>`. Missing values: ask once,
in one message, then go on. `1y` means today + 365 days as a custom date (GitHub's max for
fine-grained tokens is 1 year).

## Tools

Claude in Chrome. Load the core set in **one** ToolSearch call
(`tabs_context_mcp, tabs_create_mcp, navigate, computer, find, form_input, read_page`), call
`tabs_context_mcp` first and work in a new tab. `read_page`/`find` are for the form only,
never for the generated token.

## Pages

- New fine-grained token: `https://github.com/settings/personal-access-tokens/new`
- Fine-grained list (renew: open the token → Regenerate): `https://github.com/settings/personal-access-tokens`
- Classic list (renew: open the token → Regenerate token): `https://github.com/settings/tokens`

If GitHub shows a login page, stop: the user signs in, you never do.

## Flow

1. Parse the line and show a short summary: name, type, owner, repos, permissions, expiry date,
   Passbolt name, target. Ask: „Token so anlegen?" — creating a token needs this yes, every time.
2. Fill the form: name, expiry (custom date), resource owner, „Only select repositories" with the
   named repos, the named repository permissions. For a renewal, set only the expiry.
3. Click **Generate token** / **Regenerate token**. If the sudo / 2FA page appears, hand over
   (rule above) and continue after „fertig".
4. Click the **copy** icon next to the new token. Say „Token ist in der Zwischenablage." Nothing
   more about it.
5. Print the store command for the user to run in WSL, filled in:

   ```
   ~/.claude/skills/gh-token/scripts/gh-token-store.sh "<passbolt>" --description "<purpose>, <permissions>, läuft ab <YYYY-MM-DD>" [--to <ziel>]
   ```

   Exit codes the user may report: 2 clipboard was not a token (click copy again), 3 two Passbolt
   entries with that name, 4 Passbolt error, 5 target write failed (Passbolt is already updated;
   re-run with `--to` after fixing).
6. Close the tab. Finish with: name, expiry date, and „Sag der Session ‚Token liegt'."

If you run into blockers, find a solution and update this skill for the future.
