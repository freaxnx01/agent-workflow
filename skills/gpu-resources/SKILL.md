---
name: gpu-resources
description: Use when the user asks which GPU test resources exist or are up for a browser-game repo ("gpu status", "which GPU runners are online", "is the GPU browser alive", "why are my browser jobs queued", "gpu resources"). Lists the GPU browser for local sessions, the self-hosted GPU CI runners of the repo and the last full Tests run in one compact table, times in Europe/Zurich. Read-only.
---

# GPU resources — what exists and what state it is in

Goal: one compact, honest table of every GPU test resource a `game-*` repo can use,
so "queued forever" or "slow screenshots" can be traced to a resource in one look.
Read-only; never changes a runner, a workflow or a container. Argument: an optional
`owner/repo`; default is the current repo (`gh repo view --json nameWithOwner`).

## Background

- **GPU browsers (local sessions):** always-on Chromes in homelab containers, each with a
  CDP relay. direnv exports every endpoint as a `PW_CDP_ENDPOINT*` variable: the primary
  `PW_CDP_ENDPOINT` (cirrus, Vega 11) plus one per further host, e.g.
  `PW_CDP_ENDPOINT_ODROID` (Intel UHD), `PW_CDP_ENDPOINT_FUTRO` (UHD 600) and
  `PW_CDP_ENDPOINT_ZIMA` (HD 500). `PW_CDP_FALLBACKS` is the comma-separated order the
  tests fall back in. Never hard-code the list: read
  whatever `PW_CDP_ENDPOINT*` variables direnv exports, so a new host shows up by itself.
- **Linux CI runners** (label `gpu-browser`, plus one per host): `gpu-cirrus` (Vega 11),
  `gpu-odroid` (Intel UHD), `gpu-futro` (UHD 600). Always on.
- **Windows CI runners** (label `gpu-windows`): `gpu-desktop-1..N` (N set at install,
  max 4) on the maintainer's desktop (RX 7700 XT), one service each. Online only while
  that PC is on. Each job starts its own Chromium on debug port `9222 + i`, so between
  jobs no Chromium is expected.
- **SSH to that desktop (optional):** if `~/.ssh/config` has a `Host enterprise` entry,
  the session can read the PC directly (admin PowerShell 7, key-only). Without the entry,
  the Windows rows come from the GitHub API alone; say so, don't ask for access.

## Guardrails

- GitHub only through `direnv exec <public-root> gh ...` (the PAT lives in direnv; a
  plain `gh` uses a forbidden fallback login). On 401 / "Bad credentials": stop and
  report; never use another credential.
- Read the endpoints with `direnv exec <public-root> env | grep '^PW_CDP_ENDPOINT'`. Never
  print an IP into a repo file, issue, PR or chat reply: show the variable name instead.
- Convert all times to Europe/Zurich (`TZ=Europe/Zurich date -d ...`).
- Every probe is best effort: a failing probe is a table cell ("unreachable",
  "unknown"), not an abort.
- Foreground only, no `run_in_background`. Temp files in your own `mktemp -d`, removed
  at the end.

## What to collect

1. **GPU browsers, one row per `PW_CDP_ENDPOINT*` variable.** Also say whether it is in
   `PW_CDP_FALLBACKS` (and at which position). Per endpoint:
   `curl -s -m5 <endpoint>/json/version` gives reachable or not and
   the Chrome version. If reachable, use Playwright (`connect_over_cdp`, python3 with the
   user's Playwright install; not `-I`, isolated mode hides user site-packages) to open a page and read
   `WEBGL_debug_renderer_info` UNMASKED_RENDERER from a `webgl2` context on a canvas.
   SwiftShader / llvmpipe / "Software" means software rendering: flag it. WebGPU needs
   a secure context and `about:blank` has none, so report it as
   "not checked (needs https/localhost)", never "missing". Close the page you opened.
2. **CI runners.** `gh api repos/<owner>/<repo>/actions/runners --jq '.runners[]'` gives
   name, status, busy, labels (a 404/403 means no runner access: say so). Group into
   pools by label (`gpu-browser` Linux, `gpu-windows`, anything else self-hosted). Then
   read the repo's `.github/workflows/tests.yml` (`gh api .../contents/...` or the local
   checkout) for the `runs-on` label set it pins, best effort; flag runners that are
   online but carry none of those labels (they can never take its jobs), and a pinned
   pool with no online runner (jobs would stay QUEUED silently).
3. **Last full Tests run.** `gh run list --workflow tests.yml --limit 20 --json
   databaseId,event,conclusion,createdAt,displayTitle`: take the latest `schedule`
   (nightly) run, else the latest completed one. Runner names come from the REST API,
   because `gh run view --json jobs` has no runner field:
   `gh api repos/<owner>/<repo>/actions/runs/<id>/jobs --paginate --jq '.jobs[] |
   select(.conclusion!="skipped") | [.name,.conclusion,.runner_name] | @tsv'`.
   Summarise as counts per runner, stripping the ephemeral numeric suffix
   (`gpu-cirrus-1796...` -> `gpu-cirrus`); "GitHub Actions NNN" is a hosted runner. A run
   whose browser jobs were all skipped or cancelled tells nothing about the GPU pool:
   step back to the newest run where GPU runners took jobs, and say which run you used.

4. **Windows desktop over SSH** (only if `ssh -G enterprise` resolves to a configured
   host: `grep -q '^Host enterprise' ~/.ssh/config`). Read-only. Multi-line scripts must
   go as `-EncodedCommand` (piping a script into `pwsh -Command -` stops after the first
   multi-line pipeline, and nested quotes break through ssh):

   ```bash
   cat > "$tmp/probe.ps1" <<'EOF'
   $ErrorActionPreference = 'SilentlyContinue'
   "--- services"
   Get-Service actions.runner.* | ForEach-Object { "{0} {1} {2}" -f ($_.Name -replace '^actions\.runner\.[^.]+\.', ''), $_.Status, $_.StartType }
   "--- chrome"
   Get-CimInstance Win32_Process -Filter "Name = 'chrome.exe' OR Name = 'chrome-headless-shell.exe'" |
     Where-Object { $_.CommandLine -match '--remote-debugging-port=(\d+)' } |
     ForEach-Object {
       $port = [regex]::Match($_.CommandLine, '--remote-debugging-port=(\d+)').Groups[1].Value
       $v = try { (Invoke-RestMethod -TimeoutSec 3 "http://127.0.0.1:$port/json/version").Browser } catch { 'no answer' }
       "{0} port {1} pid {2} {3}" -f $_.Name, $port, $_.ProcessId, $v
     }
   "--- gpu"
   Get-CimInstance Win32_VideoController | ForEach-Object { "{0} driver {1}" -f $_.Name, $_.DriverVersion }
   "--- mem"
   $os = Get-CimInstance Win32_OperatingSystem
   "free {0:N1} / {1:N1} GB" -f ($os.FreePhysicalMemory / 1MB), ($os.TotalVisibleMemorySize / 1MB)
   "--- disk"
   "C: free {0:N0} GB" -f ((Get-PSDrive C).Free / 1GB)
   "--- uptime"
   ((Get-Date) - $os.LastBootUpTime).ToString('d\.hh\:mm')
   EOF
   enc=$(iconv -f utf-8 -t utf-16le "$tmp/probe.ps1" | base64 -w0)
   ssh -o BatchMode=yes -o ConnectTimeout=5 enterprise "pwsh -NoProfile -NonInteractive -EncodedCommand $enc"
   ```

   Per instance: service state and start type (`Stopped` on all = paused with
   `install-runner.ps1 -Pause`, e.g. while gaming). Per running Chromium: binary
   (`chrome-headless-shell.exe` is the one that can screenshot WebGPU from a service),
   port (which instance: port − 9222) and version; a Chromium on a port while that
   runner is idle is a leftover the pre-job hook should have killed: flag it. Plus GPU
   and driver, free RAM (a Chromium peaks at 2–4.5 GB, so under ~5 GB free with jobs
   running explains timeouts), free disk and uptime. SSH unreachable while the GitHub
   API says online is worth a flag (sshd stopped or firewall), not an error.

## Output

One table, a row per resource, then at most three lines of flags:

| Resource | Kind | State | Detail |
|---|---|---|---|
| GPU browser `PW_CDP_ENDPOINT` | local CDP (primary) | up / unreachable | Chrome version, renderer (GPU or SOFTWARE), WebGPU: not checked |
| GPU browser `PW_CDP_ENDPOINT_FUTRO` | local CDP (fallback 1) | up / unreachable | same |
| gpu-cirrus-... | Linux runner | online, idle | labels |
| gpu-desktop-1 | Windows runner | online, idle; service Running | Chromium: none / headless-shell :9223, version |
| Windows desktop | host (SSH) | reachable / not configured | GPU + driver, RAM free, disk free, uptime |
| last Tests run | nightly / PR | success / failure | date (Zurich), jobs per runner |

## Optional: OOM kills of the GPU browser (only when the user asks)

Checking whether the GPU browser was OOM-killed needs `dmesg`/journal on the Proxmox
node, which means root on the break-glass path. Do **not** do that yourself. Say that
it needs the user's explicit OK, and that the check would be a read-only
`journalctl -k | grep -i 'out of memory'` filtered to the browser container. Without
the OK, stop at the sentence.

If you run into blockers, find a solution and update this skill for the future.
