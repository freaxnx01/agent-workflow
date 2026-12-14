---
name: context-usage
description: Use when the user asks how full the context of their Claude Code sessions is ("context usage", "how full are my sessions", "which session should I clear", also asked in German, e.g. "Kontext-Auslastung"), or wants sessions over the limit reset. Reports context size of every running claude session on this box, mapped to herdr panes, against a recommended limit; on confirmation resets chosen herdr panes via /handoff → /clear → /pickup.
---

# Context usage across all sessions

Run the bundled script and present its table:

```bash
python3 -I ~/.claude/skills/context-usage/scripts/ctx.py            # table
python3 -I ~/.claude/skills/context-usage/scripts/ctx.py --json     # for further processing
```

It reads, for every live `claude` process, `<config>/sessions/<pid>.json` (all `~/.claude*`
config dirs, e.g. a second `CLAUDE_CONFIG_DIR` like `~/.claude-s0`) and the last main-thread assistant turn
of its transcript: `input + cache_read + cache_creation` tokens = current context. That
matches the `Ctx` value in the status line. Sessions are matched to herdr panes via
`herdr agent list` (`agent_session.value` = session id); everything else shows as
`outside herdr`. `idle` is the age of the transcript's last write.

## Recommended limit (1M window)

| Level | Context | What to do |
|---|---|---|
| `ok` | under 400K (40 %) | nothing |
| `WARN` | 400K to 600K | `/handoff` + `/clear` at the next natural break (after a PR, an issue, a topic) |
| `ACT` | 600K and up | handoff and clear now, before starting anything new |

Why these numbers, not "until auto-compact":

- **Quality:** the longer the context, the less reliably early details are used
  ("context rot"). Past ~40 % sessions start to mix up old and new state.
- **Quota:** every turn re-reads the whole context from cache. At 500K, each small
  question costs ~500K cache-read tokens against the plan's usage limits.
- **RAM:** big sessions also hold more memory (seen: 730 MB at 465K on a 12 GB box).
- **Auto-compact** near the limit summarizes uncontrolled; a `/handoff` keeps what matters.

For a 200K-window model scale the limits: `--window 200 --warn 80 --act 120`.

## Reporting

- Lead with the count of `WARN`/`ACT` sessions and name them; the full table follows.
- Mark this session. Note `working`/`blocked` panes: don't suggest clearing those now.
- `0K` usually means a fresh session with no turn yet, or the transcript moved after
  `/clear` (new session id). Not an error.

## Reset (only with confirmation)

A session over the limit gets a fresh context without losing its thread:
`/handoff` → verify the handoff file → `/clear` → `/pickup`. `reset.py` does one pane:

```bash
python3 -I ~/.claude/skills/context-usage/scripts/reset.py <pane> --check   # precheck only, sends nothing
python3 -I ~/.claude/skills/context-usage/scripts/reset.py <pane>           # full sequence
```

1. Run `--check` on every `WARN`/`ACT` pane. It refuses: not claude, this session,
   status other than `idle`/`done`, an unsent draft in the input (a dimmed prompt
   suggestion is fine), or visible background work (shells, monitors, running
   subagents). Background work hangs on the old context; after `/clear` the session
   forgets it. Report refusals with their reason.
2. Ask the user which eligible panes to reset (interview, multi-select, `ACT` first).
   **Never reset without that answer.** A session outside herdr can't be reset from here.
3. Run the confirmed panes in parallel (each takes a few minutes). `reset.py` stops
   before `/clear` if no handoff file newer than the request turns up in the repo's
   `.claude/`, or if `/handoff` asks a question (status `blocked`): report those, the
   user answers in the pane.
4. Report per pane: handoff file, old → new session id, status after `/pickup`, and
   the new context size (re-run `ctx.py`).

## Watcher (automatic reset)

`scripts/watch.py`, run every 30 min by a systemd user timer, resets sessions on its
own: for each herdr session at `WARN` that has been quiet for `WARN_IDLE_MIN` (30) min,
or at `ACT` quiet for `ACT_IDLE_MIN` (5) min, it runs `reset.py` (same prechecks, same
sequence). It pushes the outcome to ntfy (default topic `pipeline-alerts`, publisher
token from Passbolt): one message for resets done, one for sessions it can't reset
(draft, background work, outside herdr, handoff failed), each such session once per
level. It keeps retrying those silently. A reset gives a new session id, so the session
starts over at `ok`. State: `~/.local/state/context-usage/state.json`. `AUTO_RESET=0`
turns it into a pure notifier.

Install (units ship in `systemd/`):

```bash
cp ~/.claude/skills/context-usage/systemd/context-usage-watch.* ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable --now context-usage-watch.timer
```

Another ntfy server, e.g. a business box with its own unauthenticated ntfy, goes in a
drop-in (`systemctl --user edit context-usage-watch.service`):

```ini
[Service]
Environment=NTFY_URL=http://<host>:<port>/<topic>
Environment=NTFY_SECRET=
```

An empty `NTFY_SECRET` sends no token. It is also the way out where Passbolt can't
decrypt without a terminal (`gpg: problem with the agent`): a timer gets no pinentry.

Test without resetting or pushing:
`AUTO_RESET=0 NTFY_URL=http://127.0.0.1:9/x XDG_STATE_HOME=$(mktemp -d) HERDR_ENV=1 python3 -I scripts/watch.py`.
Never trace it with a `bash -x` wrapper: the ntfy token would be printed.

If you run into blockers, find a solution and update this skill for the future.
