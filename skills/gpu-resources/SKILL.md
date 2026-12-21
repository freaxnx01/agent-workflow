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

- **GPU browsers (local sessions):** always-on Chromes in homelab containers with a CDP
  relay. The main one (Vega 11 iGPU) is `PW_CDP_ENDPOINT`; a second (Intel UHD 600) is
  `PW_CDP_ENDPOINT_FUTRO`; both exported by direnv and both have Uptime Kuma monitors.
  Repos like game-rhyflitzer read a comma-separated fallback list `PW_CDP_FALLBACKS`
  and switch to it when the primary is down, never to SwiftShader.
- **Linux CI runners** (label `gpu-browser`, plus one per host): `gpu-cirrus` (Vega 11),
  `gpu-odroid` (Intel UHD), `gpu-futro` (UHD 600). Always on.
- **Windows CI runners** (labels `gpu-browser` + `gpu-windows`): `gpu-desktop-1..3` on
  the maintainer's desktop (RX 7700 XT). Online only while that PC is on. They are
  persistent and PR code is untrusted, so workflows route only `schedule` /
  `workflow_dispatch` to them, never `pull_request` (game-rhyflitzer `tests.yml`).

## Guardrails

- GitHub only through `direnv exec <public-root> gh ...` (the PAT lives in direnv; a
  plain `gh` uses a forbidden fallback login). On 401 / "Bad credentials": stop and
  report; never use another credential.
- Read the endpoints with `direnv exec <public-root> printenv PW_CDP_ENDPOINT
  PW_CDP_FALLBACKS`. Never print an IP into a repo file, issue, PR or chat reply: show
  them as `<endpoint>`, `<fallback-1>`, ...
- Convert all times to Europe/Zurich (`TZ=Europe/Zurich date -d ...`).
- Every probe is best effort: a failing probe is a table cell ("unreachable",
  "unknown"), not an abort.
- Foreground only, no `run_in_background`. Temp files in your own `mktemp -d`, removed
  at the end.

## What to collect

1. **GPU browsers.** Probe `PW_CDP_ENDPOINT` plus every endpoint in `PW_CDP_FALLBACKS`
   (split on commas, trim, dedupe), one table row each. If `PW_CDP_FALLBACKS` is empty
   or unset, flag "no fallback configured". Per endpoint, `curl -s -m5 <endpoint>/json/version` gives reachable or not and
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

## Output

One table, a row per resource, then at most three lines of flags:

| Resource | Kind | State | Detail |
|---|---|---|---|
| GPU browser (primary / fallback N) | local CDP | up / unreachable | Chrome version, renderer (GPU or SOFTWARE), WebGPU: not checked |
| gpu-cirrus-... | Linux runner | online, idle | labels |
| last Tests run | nightly / PR | success / failure | date (Zurich), jobs per runner |

## Optional: OOM kills of the GPU browser (only when the user asks)

Checking whether the GPU browser was OOM-killed needs `dmesg`/journal on the Proxmox
node, which means root on the break-glass path. Do **not** do that yourself. Say that
it needs the user's explicit OK, and that the check would be a read-only
`journalctl -k | grep -i 'out of memory'` filtered to the browser container. Without
the OK, stop at the sentence.

If you run into blockers, find a solution and update this skill for the future.
