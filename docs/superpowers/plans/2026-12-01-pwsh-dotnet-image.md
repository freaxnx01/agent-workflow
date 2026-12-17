# PowerShell in the dotnet agent image — implementation plan (#733)

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `pwsh` 7.7.0 is on `PATH` in the `dotnet` stage of the ADO agent
image. Its tarball is SHA-256 verified at build time. `base` and `default` stay
unchanged.

**Architecture:** One more pinned, hash-gated download `RUN` in the `dotnet`
stage of `docker/azp-agent/Dockerfile`, mirroring the SDK install above it.
Static awk guards in `tests/run-azp-agent-dockerfile-tests.sh` pin the
contract, and each guard that can be broken gets a negative mutation.

**Tech Stack:** Dockerfile, bash, awk.

**Spec:** `docs/superpowers/specs/2026-12-01-pwsh-dotnet-image-design.md`

## Global Constraints

- `PWSH_VERSION=7.7.0`
- `PWSH_SHA256=c89d9c682d2c403dfe726f3df948e359675235a5bd6fab535776de69729ca0cb`
- Download URL:
  `https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-x64.tar.gz`
- Install dir: `/opt/microsoft/powershell/7`; link: `/usr/local/bin/pwsh`.
- `ENV POWERSHELL_TELEMETRY_OPTOUT=1 POWERSHELL_UPDATECHECK=Off`, in `dotnet`
  only.
- The `dotnet` stage still ends as `USER 1000`.
- No `pwsh` anywhere in `base` or `default`.
- Do not change any existing SDK guard or its negative case.
- Tests need no Docker and no network (Layer 1).

## Review Focus

- A `| sha256sum` pipe or a `|| true` would let a bad tarball through. The
  guard must reject both, exactly as the SDK guard does.
- A `pwsh` install added to `base` would grow the default image. The
  only-in-dotnet guard must catch it.
- A hash that is not 64 hex characters (truncated or SHA-512 pasted) must
  fail.
- The URL must use `${PWSH_VERSION}`, not a hard-coded version, so a bump
  cannot leave the URL behind.
- The new `RUN` must run as `USER 0` and must not move the final `USER 1000`.

---

### Task 1: Hash-verified pwsh in the dotnet stage, with guards

**Files:**
- Modify: `tests/run-azp-agent-dockerfile-tests.sh`
- Modify: `docker/azp-agent/Dockerfile` (the `dotnet` stage)

**Interfaces:**
- Consumes: the existing helpers `normalize`, `stage_lines`, `raw_stage`,
  `check <name> <ok|bad> <detail>`, `verdict <rc>` and
  `negative <name> <mutator> <expected-check>`.
- Produces: the check names `dockerfile_pwsh_sha256_arg_is_64_hex`,
  `dockerfile_pwsh_version_arg_set`,
  `dockerfile_pwsh_sha256_check_precedes_extract`,
  `dockerfile_pwsh_download_uses_version_arg`,
  `dockerfile_pwsh_only_in_dotnet` and `dockerfile_pwsh_env_set`.

- [ ] **Step 1: Write the failing guards.** Add
  `check_pwsh <norm> <dotnet-stage>` and call it from `run_checks` after
  `check_dotnet_env_and_user`. It asserts:
  - `ARG PWSH_SHA256=` matches `^[0-9a-f]{64}$`
    (`dockerfile_pwsh_sha256_arg_is_64_hex`);
  - `ARG PWSH_VERSION=` matches `^[0-9]+\.[0-9]+\.[0-9]+$`
    (`dockerfile_pwsh_version_arg_set`);
  - the `RUN` matching `tar .*/opt/microsoft/powershell` contains
    `sha256sum -c … &&` before `tar`, no `|| true` and no `| sha256sum`
    (`dockerfile_pwsh_sha256_check_precedes_extract`). Same logic as
    `check_install_run`;
  - its first `https://` URL starts with
    `https://github.com/PowerShell/PowerShell/releases/download/` and contains
    the literal `${PWSH_VERSION}` (`dockerfile_pwsh_download_uses_version_arg`);
  - `stage_lines base` plus `stage_lines default` contain neither `pwsh` nor
    `powershell`, case-insensitive (`dockerfile_pwsh_only_in_dotnet`);
  - the dotnet stage's `ENV` lines hold `POWERSHELL_TELEMETRY_OPTOUT=1` and
    `POWERSHELL_UPDATECHECK=Off` (`dockerfile_pwsh_env_set`).

  Add two mutators and their negative cases:

  ```bash
  mutate_shorten_pwsh_sha() {
    sed -E 's/(PWSH_SHA256=[0-9a-f]{63})[0-9a-f]/\1/' "$1" > "$2"
  }
  mutate_pwsh_into_base() {
    awk 'BEGIN { done = 0 } { print } /^FROM / && !done { print "RUN ln -s /opt/microsoft/powershell/7/pwsh /usr/local/bin/pwsh"; done = 1 }' "$1" > "$2"
  }
  ```

  ```bash
  negative negative_short_pwsh_sha_is_caught mutate_shorten_pwsh_sha \
    dockerfile_pwsh_sha256_arg_is_64_hex
  negative negative_pwsh_in_base_is_caught mutate_pwsh_into_base \
    dockerfile_pwsh_only_in_dotnet
  ```

  Also extend the header comment: the `dotnet` stage also installs a SHA-256
  verified `pwsh`.

- [ ] **Step 2: Run it and see it fail.**
  Run: `bash tests/run-azp-agent-dockerfile-tests.sh`
  Expected: FAIL on the six new `dockerfile_pwsh_*` checks. Every existing
  check still passes.

- [ ] **Step 3: Implement it in the `dotnet` stage of
  `docker/azp-agent/Dockerfile`.** While still `USER 0`, after the SDK `RUN`:
  - add the two `ARG`s from Global Constraints;
  - add one `RUN`: `curl -fsSL -o /tmp/pwsh.tar.gz "<URL>"`, then
    `printf '%s  %s\n' "${PWSH_SHA256}" /tmp/pwsh.tar.gz > /tmp/pwsh.sha256`,
    then `sha256sum -c /tmp/pwsh.sha256`, then
    `mkdir -p /opt/microsoft/powershell/7`, then
    `tar -xzf /tmp/pwsh.tar.gz -C /opt/microsoft/powershell/7`, then
    `chmod +x /opt/microsoft/powershell/7/pwsh`, then
    `ln -s /opt/microsoft/powershell/7/pwsh /usr/local/bin/pwsh`, then
    `rm -f /tmp/pwsh.tar.gz /tmp/pwsh.sha256`, all chained with `&&`;
  - add the two `POWERSHELL_*` variables, either on the existing `ENV` block or
    on a new `ENV` line in the stage.

  Put a comment above the `ARG`s naming the source of the hash: the release's
  `hashes.sha256`, read 2026-12-01, matched a fresh download. Say there that
  both ARGs are bumped together.

- [ ] **Step 4: Run it and see it pass.**
  Run: `bash tests/run-azp-agent-dockerfile-tests.sh`
  Expected: all checks pass, including both new negative cases.
  Then run: `shellcheck -x tests/run-azp-agent-dockerfile-tests.sh` and
  `hadolint docker/azp-agent/Dockerfile`, if installed. Both must be clean.

- [ ] **Step 5: Commit.**

  ```bash
  git add tests/run-azp-agent-dockerfile-tests.sh docker/azp-agent/Dockerfile
  git commit -m "feat(azdo): add hash-verified pwsh to the dotnet agent image"
  git push
  ```

### Task 2: Document it

**Files:**
- Modify: `docs/AZDO-PIPELINE-SETUP.md` (section 10, after the paragraph
  that ends "…the default image does not.")
- Modify: `CHANGELOG.md` (`[Unreleased]` → `Added`)

**Interfaces:**
- Consumes: Task 1's pinned version.
- Produces: nothing code-facing.

- [ ] **Step 1: Write the section 10 paragraph.** It says the dotnet image
  also ships PowerShell (`pwsh`, version pinned and SHA-256 verified like the
  SDK), for builds that check or run PowerShell scripts. Per 10.3 it is never
  installed at job time.

- [ ] **Step 2: Add the CHANGELOG line** under `[Unreleased]` → `### Added`:
  `- azdo: the dotnet agent image ships a pinned, hash-verified PowerShell (pwsh 7.7.0) (#733)`.

- [ ] **Step 3: Verify.**
  Run: `pre-commit run --files docs/AZDO-PIPELINE-SETUP.md CHANGELOG.md`
  Expected: markdownlint and typos pass.

- [ ] **Step 4: Commit.**

  ```bash
  git add docs/AZDO-PIPELINE-SETUP.md CHANGELOG.md
  git commit -m "docs(azdo): note pwsh in the dotnet agent image"
  git push
  ```
