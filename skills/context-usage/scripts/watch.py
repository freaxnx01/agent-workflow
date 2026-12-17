#!/usr/bin/env python3
"""Context watcher: reset sessions that grew too full, push the outcome to ntfy.

Run by a systemd user timer. For every herdr session at WARN or ACT
(ctx.py thresholds) that has been quiet long enough, it runs reset.py
(/handoff -> verify -> /clear -> /pickup). A session that can't be reset
(draft, background work, outside herdr, handoff failed) is reported once per
level, then retried silently on later runs. Resets give a new session id, so
a reset session starts over at ok.

Environment: WARN_K / ACT_K (400 / 600), WARN_IDLE_MIN / ACT_IDLE_MIN
(30 / 5), AUTO_RESET (1; 0 = only notify), NTFY_URL, NTFY_SECRET (Passbolt
resource name of the publisher token; empty = server without auth, no token),
XDG_STATE_HOME.
Never trace this with a shell -x wrapper: the ntfy token would be printed.
"""

import json
import os
import subprocess
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ENV = os.environ.get
NTFY = ENV("NTFY_URL", "https://ntfy.home.freaxnx01.ch/pipeline-alerts")
SECRET = ENV("NTFY_SECRET", "ntfy – pipeline publisher token (topic pipeline-alerts)")
STATE = os.path.join(
    ENV("XDG_STATE_HOME", os.path.expanduser("~/.local/state")),
    "context-usage",
    "state.json",
)
IDLE = {"WARN": int(ENV("WARN_IDLE_MIN", "30")), "ACT": int(ENV("ACT_IDLE_MIN", "5"))}
AUTO = ENV("AUTO_RESET", "1") == "1"


def run(*cmd, timeout=1800):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout).stdout


def passbolt_secret(name):
    res = json.loads(run("passbolt", "list", "resource", "--json", timeout=60))
    rid = next(r["id"] for r in res if r.get("name") == name)
    return json.loads(
        run("passbolt", "get", "resource", "--id", rid, "--json", timeout=60)
    )["password"]


def push(title, body, prio):
    """POST to ntfy with urllib, so the token never shows up in a process's argv."""
    headers = {
        "Title": title.encode().decode("latin-1"),
        "Priority": prio,
        "Tags": "brain",
    }
    if SECRET:  # empty NTFY_SECRET: a server without auth, send no token
        headers["Authorization"] = f"Bearer {passbolt_secret(SECRET)}"
    request = urllib.request.Request(NTFY, data=body.encode(), headers=headers)
    try:
        urllib.request.urlopen(request, timeout=20).close()
    except OSError as error:
        print(f"ntfy push failed: {error}", file=sys.stderr)


def main():
    rows = json.loads(
        run(
            sys.executable,
            "-I",
            f"{HERE}/ctx.py",
            "--json",
            "--warn",
            ENV("WARN_K", "400"),
            "--act",
            ENV("ACT_K", "600"),
            timeout=120,
        )
    )
    try:
        state = json.load(open(STATE))
    except Exception:
        state = {}
    new_state, done, stuck, high = {}, [], [], False
    for r in rows:
        sid, level = r["session"], r["level"]
        if not sid or level == "ok":
            continue
        label = f"{r['name'] or r['cwd']} {r['ctx'] / 1000:.0f}K"
        reported = state.get(sid, {}).get("reported")
        new_state[sid] = {"reported": reported}
        reason = None
        if not r["pane"]:
            reason = "ausserhalb herdr"
        elif not AUTO:
            reason = "Auto-Reset aus"
        elif (r["idle_min"] or 0) < IDLE[level]:
            continue  # not quiet long enough yet: try again next run, say nothing
        else:
            out = run(sys.executable, "-I", f"{HERE}/reset.py", r["pane"])
            try:
                res = json.loads(out.strip().splitlines()[-1])
            except Exception:
                res = {"ok": False, "detail": "reset.py lieferte nichts Lesbares"}
            if res.get("ok"):
                done.append(
                    f"{level}: {label} ({r['pane']}) zurückgesetzt, Handoff {', '.join(os.path.basename(f) for f in res.get('files', []))}"
                )
                new_state.pop(sid, None)
                continue
            reason = f"{res.get('stage', '?')}: {res.get('detail', '?')}"
        if reported != level:  # tell once per level
            stuck.append(f"{level}: {label} ({r['pane'] or '–'}) – {reason}")
            new_state[sid]["reported"] = level
            high = high or level == "ACT"
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    json.dump(new_state, open(STATE, "w"))
    if done:
        push("Claude-Kontext zurückgesetzt", "\n".join(done), "default")
    if stuck:
        push(
            "Claude-Kontext hoch, Reset nicht möglich",
            "\n".join(stuck) + "\nDetails: /context-usage",
            "high" if high else "default",
        )
    print(json.dumps({"reset": done, "stuck": stuck}, ensure_ascii=False))


if __name__ == "__main__":
    main()
