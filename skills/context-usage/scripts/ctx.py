#!/usr/bin/env python3
"""Context usage of every running Claude Code session on this box.

Reads each live `claude` process's session metadata (<config>/sessions/<pid>.json,
for every ~/.claude* config dir), then the last main-thread assistant turn in its
transcript: input + cache-read + cache-creation tokens = current context size.
Maps sessions to herdr panes via `herdr agent list` (agent_session.value).

Usage: ctx.py [--warn 400] [--act 600] [--window 1000] [--json]   (values in K tokens)
"""

import argparse
import glob
import json
import os
import subprocess
import time

HOME = os.path.expanduser("~")
TAIL_BYTES = 3_000_000


def herdr_panes():
    if os.environ.get("HERDR_ENV") != "1":
        return {}
    try:
        out = subprocess.run(
            ["herdr", "agent", "list"], capture_output=True, text=True, timeout=15
        ).stdout
        agents = json.loads(out)["result"]["agents"]
    except Exception:
        return {}
    return {
        (a.get("agent_session") or {}).get("value"): (
            a["pane_id"],
            a.get("agent_status", ""),
        )
        for a in agents
    }


def last_usage(path):
    with open(path, "rb") as fh:
        fh.seek(0, 2)
        fh.seek(max(0, fh.tell() - TAIL_BYTES))
        lines = fh.read().decode("utf-8", "ignore").splitlines()
    for line in reversed(lines):
        try:
            r = json.loads(line)
        except Exception:
            continue
        if r.get("isSidechain") or r.get("type") != "assistant":
            continue
        u = (r.get("message") or {}).get("usage")
        if u:
            ctx = (
                u.get("input_tokens", 0)
                + u.get("cache_read_input_tokens", 0)
                + u.get("cache_creation_input_tokens", 0)
            )
            return ctx, r["message"].get("model", "")
    return 0, ""


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--warn", type=float, default=400)
    ap.add_argument("--act", type=float, default=600)
    ap.add_argument("--window", type=float, default=1000)
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()

    panes = herdr_panes()
    self_pid = os.getppid()
    pids = subprocess.run(
        ["pgrep", "-x", "claude"], capture_output=True, text=True
    ).stdout.split()
    rows = []
    for pid in pids:
        meta, base = None, None
        for b in glob.glob(f"{HOME}/.claude*"):
            f = f"{b}/sessions/{pid}.json"
            if os.path.exists(f):
                meta, base = json.load(open(f)), b
                break
        try:
            cwd = os.readlink(f"/proc/{pid}/cwd").replace(HOME, "~")
        except OSError:
            cwd = "?"
        row = {
            "pid": int(pid),
            "cwd": cwd,
            "name": "",
            "session": "",
            "ctx": 0,
            "model": "",
            "idle_min": None,
            "pane": "",
            "status": "",
            "self": False,
        }
        if meta:
            sid = meta["sessionId"]
            row.update(session=sid, name=meta.get("name") or "")
            tr = glob.glob(f"{base}/projects/*/{sid}.jsonl")
            if tr:
                row["ctx"], row["model"] = last_usage(tr[0])
                row["idle_min"] = int((time.time() - os.path.getmtime(tr[0])) / 60)
            if sid in panes:
                row["pane"], row["status"] = panes[sid]
        # this session: its claude process is an ancestor of this script
        p = self_pid
        for _ in range(6):
            if p == row["pid"]:
                row["self"] = True
            try:
                p = int(open(f"/proc/{p}/stat").read().split(")")[1].split()[1])
            except Exception:
                break
        k = row["ctx"] / 1000
        row["level"] = "ACT" if k >= a.act else "WARN" if k >= a.warn else "ok"
        rows.append(row)

    rows.sort(key=lambda r: r["ctx"], reverse=True)
    if a.json:
        print(json.dumps(rows, indent=1))
        return
    total = sum(r["ctx"] for r in rows)
    print(
        f"{len(rows)} sessions, {total / 1e6:.2f}M tokens total; warn >= {a.warn:.0f}K, act >= {a.act:.0f}K, window {a.window:.0f}K"
    )
    for r in rows:
        idle = (
            ""
            if r["idle_min"] is None
            else f"{r['idle_min'] // 60}h{r['idle_min'] % 60:02d}"
            if r["idle_min"] >= 60
            else f"{r['idle_min']}m"
        )
        name = r["name"] or r["cwd"]
        if r["self"]:
            name += "  (this session)"
        where = r["pane"] or "outside herdr"
        print(
            f"{r['level']:>4} {r['ctx'] / 1000:7.1f}K {100 * r['ctx'] / (a.window * 1000):5.1f}%  idle {idle:>6}  {where:<14} {r['status']:<8} {name}"
        )


if __name__ == "__main__":
    main()
