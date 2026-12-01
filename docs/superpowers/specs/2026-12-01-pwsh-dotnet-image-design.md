# PowerShell in the dotnet agent image — design (#733)

## Why

A consumer's .NET build checks its PowerShell install scripts for syntax with
`[System.Management.Automation.Language.Parser]::ParseFile`. The ADO agent
image's `dotnet` stage has no `pwsh`, and section 10.3 of
`docs/AZDO-PIPELINE-SETUP.md` forbids installing tools while a job runs. So a
PR-validation or CI pipeline on the awf pools cannot run that check, and that
blocks the consumer's cutover to Azure DevOps.

## Goals

- `pwsh` is on `PATH` in the `dotnet` image, at a pinned version whose tarball
  is hash-verified at build time.
- The `base` and `default` images do not change.

## Non-goals

- PowerShell modules (PSScriptAnalyzer, Pester). Nothing needs them yet.
- `pwsh` in the default image.
- Updating PowerShell automatically. It is bumped by hand, like the SDK.

## Approaches

1. **Pinned release tarball, SHA-256 verified.** Chosen. This is the same
   pattern as the SDK in the same stage: one `RUN` that downloads, verifies
   with `sha256sum -c` and only then extracts.
2. **Microsoft's apt repository.** Rejected. It adds a third-party signing key
   and apt source to the image, and Debian 13 support there lags behind.
3. **`dotnet tool install --global PowerShell`.** Rejected. It installs per
   user and is pinned by NuGet version only, with no hash the Dockerfile
   controls.

## Design

In the `dotnet` stage of `docker/azp-agent/Dockerfile`, after the SDK, as
`USER 0`:

- `ARG PWSH_VERSION=7.7.0`
- `ARG PWSH_SHA256=c89d9c682d2c403dfe726f3df948e359675235a5bd6fab535776de69729ca0cb`
  - This is `powershell-7.7.0-linux-x64.tar.gz` as listed in the release's
    `hashes.sha256`.
  - It matched a fresh download on 2026-12-01.
- One `RUN` that:
  1. downloads
     `https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-x64.tar.gz`;
  2. verifies it with `sha256sum -c`, with no pipe and no `|| true`;
  3. only then extracts it to `/opt/microsoft/powershell/7`;
  4. runs `chmod +x` on `pwsh` and links `/usr/local/bin/pwsh`;
  5. removes the tarball.
- `ENV POWERSHELL_TELEMETRY_OPTOUT=1 POWERSHELL_UPDATECHECK=Off`.
- The stage still ends as `USER 1000`.

The runtime dependencies (`libicu76`, `libssl3t64`, `zlib1g`) are already in
`base` for the agent itself.

`tests/run-azp-agent-dockerfile-tests.sh` gets static guards that mirror the
SDK ones, plus a negative case for each guard that can be broken.

`docs/AZDO-PIPELINE-SETUP.md` §10 says the dotnet image also ships `pwsh`. The
CHANGELOG gets an entry under `Added`.

## Left to the builder

Comment wording, and the exact order of the new `RUN` relative to the SDK
`ENV` line. The SDK guards must stay untouched and green.

## Layer 3 (after merge, by hand)

Rebuild with `--target dotnet` and run
`docker run --rm --entrypoint pwsh <image>-dotnet -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'`.
Expected output: `7.7.0`.
