# GitHub tokens — hand over a /gh-token line, never a click guide

When a session needs a new or renewed GitHub token (a fine-grained token for a timer, a renewed
classic PAT, …), do **not** walk the user through GitHub's settings pages. The `gh-token` skill in
the Claude desktop app does the GitHub part in Chrome.

Print exactly one fenced line for the user to paste into the Claude app, with the minimal
permissions the job needs:

```
/gh-token neu name="<name>" repo=<owner/repo> rechte="<Permission>: <R|RW>" laufzeit=1y passbolt="<Passbolt entry>" [ziel=<ssh-host>:<path> | ziel=pct:<ctid>@<pve-host>:<path>]
/gh-token erneuern name="<name>" typ=<classic|fine-grained> laufzeit=1y passbolt="<Passbolt entry>"
```

Say „in der Claude-App einfügen", then wait for „Token liegt" before using the token. The user
confirms 2FA and runs the store command the skill prints; you never handle the token value.

When the GitHub PAT expiry reminder is due, offer the `erneuern` line for that PAT.
