#!/usr/bin/env python3
"""herdr panes whose Claude session stopped because of OpenRouter credits.

Usage: waiting_panes.py [--issue N ...]   extra alarm issue numbers to match (#N)

Prints a JSON list: pane, name, status, draft (unsent text in the input), match (the
matching line). Only idle/done claude panes are considered, never the calling pane.
"""

import json
import os
import re
import subprocess
import sys

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
WORDS = r"OpenRouter|Guthaben|credits?\b|out_of_credits|pipeline-paused|Pipeline\b.{0,20}pausiert"


def herdr(*args):
    return subprocess.run(
        ["herdr", *args], capture_output=True, text=True, timeout=30
    ).stdout


def input_text(pane):
    raw = [
        ln
        for ln in herdr(
            "agent", "read", pane, "--source", "visible", "--format", "ansi"
        ).splitlines()
        if "❯" in ln
    ]
    if not raw:
        return ""
    line = raw[-1].split("❯", 1)[1]
    if "\x1b[2m" in line:  # dimmed prompt suggestion, not a draft
        return ""
    return ANSI.sub("", line).replace("\xa0", "").replace("\r", "").strip()


def main():
    issues = [a for a in sys.argv[1:] if a.isdigit()]
    pat = re.compile(WORDS + "".join(f"|#{n}\\b" for n in issues), re.I)
    me = os.environ.get("HERDR_PANE_ID")
    out = []
    for a in json.loads(herdr("agent", "list"))["result"]["agents"]:
        if (
            a.get("agent") != "claude"
            or a["pane_id"] == me
            or a["agent_status"] not in ("idle", "done")
        ):
            continue
        text = herdr(
            "agent",
            "read",
            a["pane_id"],
            "--source",
            "recent-unwrapped",
            "--lines",
            "60",
        )
        hits = [ln.strip() for ln in text.splitlines() if pat.search(ln)]
        if hits:
            out.append(
                {
                    "pane": a["pane_id"],
                    "name": a.get("terminal_title_stripped", "").lstrip("◐◑◒◓✳ "),
                    "status": a["agent_status"],
                    "draft": input_text(a["pane_id"]),
                    "match": hits[-1][:200],
                }
            )
    print(json.dumps(out, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
