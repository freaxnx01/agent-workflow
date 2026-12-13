#!/usr/bin/env python3
"""Reset one herdr-hosted Claude session's context: /handoff -> verify -> /clear -> /pickup.

Usage:
  reset.py <pane_id> --check     prechecks only, prints JSON verdict, sends nothing
  reset.py <pane_id>             prechecks, then the full sequence

Prints one JSON object: {"pane", "ok", "stage", "detail", ...}. Exit 0 on success.
Only call the full sequence for panes the user confirmed.
"""

import glob
import json
import os
import re
import subprocess
import sys
import time

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
BUSY = re.compile(
    r"\d+ (shells?|monitors?)\b|background agents?|still running|◯ ", re.I
)


def herdr(*args, timeout=60):
    r = subprocess.run(
        ["herdr", *args], capture_output=True, text=True, timeout=timeout
    )
    return r.stdout or r.stderr


def get(pane):
    try:
        return json.loads(herdr("agent", "get", pane))["result"]["agent"]
    except Exception:
        return None


def read(pane, ansi=False):
    args = ["agent", "read", pane, "--source", "visible"]
    if ansi:
        args += ["--format", "ansi"]
    return herdr(*args)


def input_line(pane):
    """Return (text, dimmed) of the prompt line; NBSP/CR/whitespace stripped."""
    raw = [ln for ln in read(pane, ansi=True).splitlines() if "❯" in ln]
    if not raw:
        return "", False
    line = raw[-1].split("❯", 1)[1]
    dim = "\x1b[2m" in line
    text = ANSI.sub("", line).replace("\xa0", "").replace("\r", "").strip()
    return text, dim


def done(pane, ok, stage, detail, **kw):
    print(
        json.dumps(
            {"pane": pane, "ok": ok, "stage": stage, "detail": detail, **kw},
            ensure_ascii=False,
        )
    )
    sys.exit(0 if ok else 1)


def wait_settled(pane, timeout):
    """Wait until the pane has started working on the prompt, then until it settles.
    Without the first phase a pane that hasn't picked up the prompt yet reads as idle."""
    end = time.time() + timeout
    start_by = time.time() + 90
    while time.time() < start_by:
        a = get(pane)
        if a and a["agent_status"] in ("working", "blocked"):
            break
        time.sleep(2)
    while time.time() < end:
        a = get(pane)
        if a and a["agent_status"] in ("idle", "done", "blocked"):
            return a
        time.sleep(5)
    return get(pane)


def handoff_written(cwd, since):
    try:
        top = (
            subprocess.run(
                ["git", "-C", cwd, "rev-parse", "--show-toplevel"],
                capture_output=True,
                text=True,
            ).stdout.strip()
            or cwd
        )
    except Exception:
        top = cwd
    hits = []
    for d in {os.path.join(top, ".claude"), os.path.join(cwd, ".claude")}:
        if os.path.isdir(d):
            for f in os.listdir(d):
                if f.startswith("handoff") and f.endswith(".md"):
                    p = os.path.join(d, f)
                    if os.path.getmtime(p) > since:
                        hits.append(p)
    return sorted(hits)


def session_cwd(sid):
    """The session's own cwd from <config>/sessions/<pid>.json. herdr's cwd/foreground_cwd
    are unreliable: foreground_cwd can be an MCP child's dir (e.g. the telegram plugin)."""

    for f in glob.glob(os.path.expanduser("~/.claude*/sessions/*.json")):
        try:
            m = json.load(open(f))
        except Exception:
            continue
        if m.get("sessionId") == sid:
            return m.get("cwd")
    return None


def precheck(pane):
    a = get(pane)
    if not a:
        done(pane, False, "precheck", "no agent in this pane")
    if a.get("agent") != "claude":
        done(pane, False, "precheck", f"agent is {a.get('agent')}, not claude")
    if pane == os.environ.get("HERDR_PANE_ID"):
        done(pane, False, "precheck", "this is the calling session")
    if a["agent_status"] not in ("idle", "done"):
        done(pane, False, "precheck", f"status {a['agent_status']}")
    text, dim = input_line(pane)
    if text and not dim:
        done(pane, False, "precheck", f"unsent draft in input: {text[:80]!r}")
    busy = BUSY.search(ANSI.sub("", read(pane)))
    if busy:
        done(pane, False, "precheck", f"background work visible: {busy.group(0)!r}")
    return a


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(2)
    pane, check_only = sys.argv[1], "--check" in sys.argv
    a = precheck(pane)
    old_sid = (a.get("agent_session") or {}).get("value")
    cwd = session_cwd(old_sid)
    if not cwd:
        done(
            pane,
            False,
            "precheck",
            f"no session metadata for {old_sid}; can't verify a handoff",
        )
    if check_only:
        done(pane, True, "precheck", "eligible", cwd=cwd)

    # 1. handoff
    t0 = time.time()
    herdr("agent", "prompt", pane, "/handoff", timeout=30)
    a = wait_settled(pane, 900)
    files = handoff_written(cwd, t0)
    if a and a["agent_status"] == "blocked":
        done(
            pane,
            False,
            "handoff",
            "handoff asked a question; answer it in the pane",
            files=files,
        )
    if not files:
        done(
            pane,
            False,
            "handoff",
            "no handoff file newer than the request; not clearing",
            cwd=cwd,
        )

    # 2. clear (the line may hold a /clear suggestion or prefill from /handoff: wipe it first)
    text, dim = input_line(pane)
    if text and not dim and text != "/clear":
        done(
            pane,
            False,
            "clear",
            f"unexpected text in input after handoff: {text[:80]!r}",
            files=files,
        )
    if text and not dim:
        herdr("agent", "send-keys", pane, "ctrl+u")
        time.sleep(1)
    herdr("agent", "prompt", pane, "/clear", timeout=30)
    new_sid = None
    for _ in range(24):
        time.sleep(5)
        b = get(pane)
        sid = ((b or {}).get("agent_session") or {}).get("value")
        if sid and sid != old_sid:
            new_sid = sid
            break
    if not new_sid:
        done(
            pane,
            False,
            "clear",
            "session id unchanged after /clear; check the pane",
            files=files,
        )

    # 3. pickup
    wait_settled(pane, 60)
    herdr("agent", "prompt", pane, "/pickup", timeout=30)
    c = wait_settled(pane, 900)
    done(
        pane,
        True,
        "pickup",
        f"status {c['agent_status'] if c else '?'}",
        files=files,
        old_session=old_sid,
        new_session=new_sid,
    )


if __name__ == "__main__":
    main()
