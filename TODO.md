# TODO

## Session 2026-12-17 (context-usage watcher on the business box) — installed, end-to-end push verified; first real reset unobserved

The `context-usage` watcher timer runs on the business box with a local systemd
drop-in (`context-usage-watch.service.d/business-ntfy.conf`) that points `NTFY_URL`
at the box's own unauthenticated ntfy, topic `claude-context`, with `NTFY_SECRET=`
empty (#820 made that possible: Passbolt can't decrypt without a TTY in a timer).
Test messages reach the Windows ntfy client. Windows Do Not Disturb hid them at first.

- [ ] **Watch the first real auto-reset.** Through 2026-12-17 every run logged
      `{"reset": [], "stuck": []}`: no session has crossed 400K yet, so `reset.py` has
      never run unattended and no real "zurückgesetzt" / "Reset nicht möglich" message
      has been sent. When one arrives, check `journalctl --user -u
      context-usage-watch.service` and the handoff file it names. If it fails, fix the
      skill (`skills/context-usage/`).

## Session 2026-12-09 (Azure DevOps cutover of a work repo) — cutover done; six template/driver gaps to file

A consumer repo was moved from GitHub to Azure DevOps using `docs/AZDO-CUTOVER.md`.
The run is finished; these gaps in agent-workflow's ADO templates and driver came up
and are not yet filed as issues. File each one without work org, repo or host names
(leak-grep first, see the private term list).

- [ ] **Template default webhook name is org-wide.** The default `aiImplementHook`
      collides as soon as a second repo in the same org uses it, and the driver has no
      area-path check to tell the runs apart. Make the name per repo, add an area check.
- [ ] **Webhook trigger not registered if the YAML lands first.** If the pipeline YAML
      reaches the default branch before its service connection exists, the webhook
      trigger stays unregistered until another push. Document it in the cutover runbook or
      order the steps so the connection exists first.
- [ ] **Driver feed-restore config trips NU1507** under central package management with
      warnings-as-errors, and the error text wrongly blames missing Feed Reader rights.
- [ ] **Every tag change re-fires the hook**, so one tagging produces extra no-op
      implement runs. Filter on the tag that was actually added.
- [ ] **Empty `System.Tags` is ignored by ADO** — clearing tags needs a JSON-patch
      `remove` op, not an empty `add`/`replace`.
- [ ] **A GitHub→ADO mirror goes red once the target has a PR** (`refs/pull/*` cannot be
      pruned). Scope the mirror push to `refs/heads/*` + `refs/tags/*` and limit `--prune`
      to those.

## Session 2026-12-02 (#737 enrich-only autopilot) — shipped (PR #740), lane configured but not running

Issue #737 merged as `940182a`. The issue covers the feature; below is only the host
state and what the first dry run showed.

- [ ] **Autopilot lane on devhost01: config only, no real run, no timer.**
      `~/.config/agent-workflow/autopilot.conf` (0600) holds
      `enrich=freaxnx01/bridge` and `enrich=freaxnx01/agent-workflow`, and the
      dry run exits 0. Still missing: `~/.config/agent-workflow/autopilot.env`
      with `CLAUDE_CODE_OAUTH_TOKEN` (docs/AUTOPILOT.md "Setup" step 2), then
      one real run (`direnv exec ~/repos/github/freaxnx01 env -u
      ANTHROPIC_API_KEY scripts/autopilot.sh --max 1` from the main checkout),
      then a separate decision on installing `setup/agent-autopilot.{service,timer}`.

- [ ] **The lane picks the oldest `needs-enrichment` issues, not the AutoDispatch
      milestone.** The 2026-12-02 dry run would enrich bridge #179, #180 and #192;
      the issues #737 was written for (bridge #370 and up, agent-workflow #684 and
      #694) are not next. Also, bridge comes first in the file and uses up
      `max_per_run=3`, so agent-workflow never gets a turn. Fixing either means
      ordering or filtering in `scripts/lib/autopilot-candidates.sh` (e.g. by
      milestone, or a per-repo cap). Open an issue if it matters.

- [ ] **Duplicate `repo=` / `enrich=` lines are not rejected** in
      `scripts/lib/autopilot-config.sh`. A repo listed twice is processed twice
      per run. This was already true for `repo=` before #737, and it was left out
      of #737's scope.

## Session 2026-11-17 (#591 enrichment) — parked

- [ ] **Older `docs/superpowers/` plans and specs contain leak-list terms.** The
      leak grep run for #591 matched several plans and specs from July–November
      2026 that name the work organisation, its repositories and the personal
      sandbox organisation. Nothing was changed. Decide whether to redact them
      (and whether history matters) in a dedicated pass; the term list lives
      outside the repo.

## Azure DevOps track (#573) — found during the item-c live proof (2026-11-09)

- [ ] **The service hook missed one `ai-implement` tag.** Work item 12 was
      tagged one revision after it was moved into the hook's area path, and no
      event was delivered. Other tag changes the same day fired normally.
      Find out whether the area filter evaluates the old area for that
      update. Details: `docs/ai-notes/2026-11-09-azdo-pr-validation-run.md`.
      The items a and b proofs saw it four more times on freshly created
      items; manual `workItemId` runs went through the same guard.
- [ ] **Agent commits carry the agent image's git identity.** The implement
      agent's commits use whatever identity the image configures; self-fix
      commits use `ai-implement`. Decide whether the implement commit should
      use a neutral identity too. Details:
      `docs/ai-notes/2026-11-09-azdo-ai-review-run.md`.
- [ ] **`tests/run-enrich-batch-doc-tests.sh` is flaky under a full sweep.**
      It failed four times in `tests/run-all.sh` and passed alone every time.
- [ ] **`tests/run-implement-azdo-tests.sh` takes about 20 s.** Layer 1
      aims for under 5 s; `run_loop` builds a bare repo and clone per case.

## Session 2026-10-16 (claude-md sync, decision-interview partial) — parked threads

Shipped: #543 (`decision-interview` partial), #544 (general-month `due_on` at midday,
guard widened, a `typos` false positive on a past-tense "PATCH" removed from `main`).

- [ ] **`tests/run-all.sh` hangs on WSL2** — killed twice by a 280 s `timeout`
      (exit 143), while the same suite passes in ~40 s in CI. Find which
      runner blocks locally (network/`gh`/credential prompt?) and make it fail
      fast or skip.

- [ ] **claude-md skill: native pwsh on Windows.** The skill drives Windows via
      Git Bash and only hops from pwsh to WSL2. Collect what is actually
      missing in a pwsh session before changing anything.

- [ ] **Promote overlapping local CLAUDE.md sections to partials.** GitHub
      auth / `.envrc` PAT exists on all three machines in different wording;
      Obsidian Vaults on WSL2 + Windows. Genericise (public repo), show the
      redacted text for approval, then remove the local copies.

## Session 2026-10-01/02 (consumer permissions + model-not-found retry) — 3 issues shipped, rollout and #449 open

Shipped: #439 (PR #443), #434 (PR #442), #441 (PR #448). Specs in PR #440 / #447.
Found while dogfooding from `game-sky-fury`. Only what the issues do **not**
record is below.

- [ ] **Run the `--fix-perms` rollout — operator step, deliberately not
      automated (#441 A12).** 37 `freaxnx01/game-*` consumers on `@v2` lack
      `actions: write` (list in #441's body), so every `ai-implement` there
      ends in `startup_failure`. From an up-to-date `main`:
      `bash scripts/migrate-consumers.sh --owner freaxnx01 --fix-perms` (dry
      run, expect 37 × `would fix → actions`), then the same with `--apply`
      (one PR per repo), merge them, then
      `bash scripts/migrate-consumers.sh --owner freaxnx01` → all `perms:ok`.
      game-sky-fury itself was fixed by hand (game-sky-fury#7).

- [ ] **#449 needs enrichment — check it against #365 first.** Both review-job
      cancellations (#442 run 36919529933, #448 run 36976975197) happened
      **~10 min 15 s after the job started**, inside the self-fix loop, after
      the verdict was posted — matching `ai_review_human_merge`'s
      `timeout-minutes: 10`, not a competing run (the label-event sibling
      run had already completed as `skipped`). #365 describes a different
      cancel route for the same job; fix both or close one as a duplicate.

- [ ] **Low review findings left on purpose** (not in any issue):
      - #442 / `check-caller-permissions.sh`: parser assumes 2/4-space job
        indentation and block-style `permissions:`; 4-space or flow-style
        (`{…}`) callers read as `perms:MISSING` (false alarm, not a false
        pass). `perms` column absent on the `skipped` and `no change needed`
        lines. Stub-coverage test asserts `>= 1` per pattern, not an exact
        count, so an indented stub fence goes unchecked.
      - #448 / `rewrite_perms`: an entry with no value (`contents:`) is mangled
        by the in-place raise (the re-check stops the write, but the message
        says "rewrite did not close the gap"). Extracting `put_stub` turned a
        failed default-branch lookup in migrate mode from a run abort into a
        per-repo `WRITE FAILED`. The trailing-newline assertion is vacuous
        (`$(…)` strips newlines before the compare).

- [ ] **Pre-existing in migrate mode (`--to` / `--rename-flow`):**
      `gh pr create … || true` (`scripts/migrate-consumers.sh` ~L442) prints
      `migrated` even when the PR was never opened, and the written stub loses
      its trailing newline. `--fix-perms` does both correctly; migrate mode
      could reuse its PR path.

- [ ] **Documented chain stub still pins `chain-dispatch.yml@v1`**
      (`docs/CONSUMER-SETUP.md` ~L444) while everything else is on `@v2`.

- [ ] **#434 was closed at dispatch time, not by its PR** — 2026-10-01
      20:10 UTC, actor `freaxnx01`, ~14 min before PR #442 existed. Most likely
      the pipeline acting on the owner's token (`PIPELINE_APP_ID` empty).
      Harmless here, but an issue that closes on dispatch looks done while its
      PR is still under review.

## Session 2026-09-18 (quality gate + turn budget) — 3 issues shipped, 3 open, #355 blocked on you

Shipped: #353+#354 (one quality-gate definition, PR #360) and #359 (turn budget
sized from either heading level, PR #363). Details are in those issues; only what
they do **not** record is below.

- [ ] **#355 `ADD_TO_PROJECT_PAT` — blocked on a token only you can mint.**
      Still failing (`Bad credentials`, 100+ consecutive runs, latest 2026-09-17
      11:26). Passbolt was audited this session and **has no usable token** —
      this is the part #355 does not record:
      - `51026ce1` "GitHub PAT freaxnx01" — right account, but `read:project`
        only (read-only). Insufficient.
      - `6684328d` "work-org CLI+CI" — has `project` **write**, but is
        account `work-org`; project 5 is `users/freaxnx01/projects/5`.
      - `c458813c` "agent-action-sandbox GH Runner PAT" — freaxnx01,
        fine-grained, capability **untested** (scope probing was blocked, and it
        is the wrong credential to couple this workflow to anyway).
      - `c25fe9c0`, `af3c3701` — not a token / expired.

      All five had **empty descriptions**, which is why scope had to be probed
      at all — record scopes in the description for whatever replaces them.
      Decision taken: mint a **fine-grained** PAT, owner `freaxnx01`, repo
      `freaxnx01/agent-workflow`, **Account permissions → Projects: read &
      write** (the action's README misfiles this under *Organization*
      permissions — wrong for a user-owned project), plus repo `issues` and
      `pull requests` read-only. Longest available expiry: the outage is a
      30-day lapse (secret set 2026-06-04, failing from ~2026-07-12).
      Then `gh secret set ADD_TO_PROJECT_PAT --repo freaxnx01/agent-workflow`
      and tell me — verification is re-running the failed run and confirming an
      issue **lands in project 5**, not just that the secret was written.

- [ ] **#364 / #365 need enrichment** — both `needs-enrichment`, bodies complete.
      Not recorded in either: they **compound**. An agent PR gets
      `action_required` checks (#364) *and* its review job can be cancelled by
      a competing label-event run (#365), so a correct implementation can look
      like a dead end via two independent routes at once — which is exactly what
      #359's dispatch did before it was finished by hand.

- [ ] **`just lint` now needs `pre-commit` locally.** Installed this session at
      `~/.local/share/pre-commit-venv`, symlinked to `~/.local/bin/pre-commit`
      (system Python is externally-managed; no `pipx`). On a fresh machine the
      recipe exits 127 with an install hint. Two traps it exposed, both cheap to
      re-learn the hard way: `pre-commit run --all-files` only checks files git
      **tracks**, so lint a new file *after* `git add` or the green is a false
      pass; and `markdownlint-cli2` is the exception, because its
      `globs: ["**/*.md"]` reads the disk instead (that is why `.superpowers/**`
      had to be added to its `ignores:`).

- [ ] **Plan task headings must be `### Task N`.** `classify-turns.sh` counted h3
      only, and `writing-plans` emits h2 — an enriched 6-task plan silently got
      the 50-turn default. #359 fixed the script to accept both, so this is no
      longer load-bearing, but verifying a plan's budget before dispatch is still
      worth doing:
      `ISSUE_LABELS='ai-implement' ISSUE_NUMBER=1 REPO=o/r ISSUE_BODY="$(printf '## Implementation Plan\n\n'; cat <plan>)" bash scripts/classify-turns.sh`

## Azure DevOps forge support — finish the port (2026-09-09, PR #307, ADR-012)

PR #307 added ADO detection plus an `## Azure DevOps` section to `/issues` only.
Reasoning and caveats are in **ADR-012**; these are the follow-ups it names.

- [x] **Guard the other 12 commands** — done in PR #307. Each carries a
      `## Azure DevOps` section that names the forge, refuses the GitHub/Forgejo
      fallback and stops; all 12 `## Unknown host` sections now name
      `az devops login` too. They are unsupported but safe.
- [ ] **Port the 12 sections properly** — `done`, `enrich`, `enrich-phased`,
      `milestone`, `new`, `parked`, `prs`, `queue`, `roadmap`, `route`, `triage`,
      `work`. Now unblocked: the `/issues` model was confirmed
      against a live org. `/milestone` is the interesting one: iteration create
      is two steps (`iteration project create` then `iteration team add`, or the
      result is unassignable), iterations nest where GitHub milestones are flat,
      and `--depth` defaults to 1 on the listing commands. `/triage`'s "bugs
      first" ordering needs to key off work-item **type**, not a `bug` tag.
- [ ] **Verify against a live organization and delete the epistemic caveat** in
      `/issues`. Flags came from `--help`; JSON shapes, WIQL clauses and every
      `--query` path did not. The `--query` paths are the likeliest to be wrong
      and fail *silently* (empty result, not an error). Step-by-step checklist:
      see the next section.
- [ ] **Hybrid case: ADO boards + GitHub code** — out of scope in ADR-012 by
      choice. `detect_forge` keys off the git remote, so such a repo detects as
      `github` and never reaches the ADO path. Supporting it means splitting
      "code host" from "work-item backend", reshaping dispatch in all 12 files.

## Azure DevOps — manual test plan (needs a live org; nothing here can be faked)

> **RUN 2026-09-22/23 — every section has now met a live organization.**
> Read pass against `work-org`; write pass (§7–§9) against a purpose-made
> `agent-workflow-sandbox` project (Basic template) in the personal org
> `<personal-org>`, which is **left in place** so a fix can be verified.
> Full results, per checkbox, in
> [`docs/ai-notes/2026-09-22-ado-manual-test-run.md`](docs/ai-notes/2026-09-22-ado-manual-test-run.md).
>
> | Section | Outcome |
> |---|---|
> | §1 detection | pass, except `ssh://host:PORT/v3/…` → **#387** |
> | §2 auth failure | pass — errors in 0s, no hang |
> | §3 metadata | **pass, and proven** across two genuinely different templates |
> | §4 WIQL | **fails** — `az boards query` returns 0 bytes → **#386** |
> | §5 `--query` paths | 2 of 4 wrong (both classification-node listings) → **#386** |
> | §6 area guard | works, but a miss **errors** (`TF51011`) rather than returning empty → **#386** |
> | §7 WIP derivation | **pass** |
> | §8 tags | **cannot pass as written** — emoji tags are rejected by the server |
> | §9 iterations | **pass** — the `--depth` trap is real |
> | §10 guards | pass, verified by inspection |
>
> The remaining unchecked boxes below are left as the original specification;
> the table above and the note are the authoritative result.

Everything below is what `--help` and the fixture tests **cannot** reach. The unit
tests cover remote-URL parsing only; they build throwaway repos and never call
`az`. So treat every JSON shape, WIQL clause and `--query` path in `/issues`'
`## Azure DevOps` section as unverified until a run below confirms it.

**Golden rule for the whole pass: run each call with plain `--output json` FIRST
and look at the real shape, then add the `--query`.** A wrong JMESPath returns an
empty list, not an error — so testing `--query` first can "pass" by printing
nothing while proving nothing.

### Setup

- [ ] An ADO org with a project and a git repo in Azure Repos; clone it so
      `origin` is a real `dev.azure.com` remote.
- [ ] `az` + `az extension add --name azure-devops`.
- [ ] PAT exported as `AZURE_DEVOPS_EXT_PAT` from an allowed `.envrc`; reach it
      with `direnv exec <dir> …` (the agent shell fires no direnv hook).
- [ ] Ideally **two** projects on different process templates (Agile + Basic or
      Scrum) — the design's core claim is that state *categories* are
      template-independent where state *names* are not, and one project cannot
      test that claim.

### 1. Detection and context

- [ ] `detect_forge` on the real clone returns `azdo dev.azure.com`.
- [ ] `resolve_azdo_context` yields the right `AZDO_ORG` / `AZDO_PROJECT` /
      `AZDO_REPO`.
- [ ] Repeat against an **ssh** remote (`git@ssh.dev.azure.com:v3/...`).
- [ ] Repeat with a **project name containing a space**. The unit tests cover
      `%20` synthetically; this is the first time a real remote produces it, and
      it is the entire reason the helper returns variables instead of one line.
- [ ] If a legacy `<org>.visualstudio.com` remote is reachable, confirm whether
      `org_url="https://dev.azure.com/$AZDO_ORG"` works or the documented
      `https://$AZDO_ORG.visualstudio.com` fallback is actually needed.

### 2. Auth failure path

- [ ] With **no** PAT and no `az devops login`, confirm the command *reports* the
      missing auth and stops. The section claims it must not fall through to a
      bare `az` call whose prompt would hang — verify it truly does not hang.

### 3. Work-item metadata (this is what removes the template guessing)

- [ ] `az devops invoke --area wit --resource workitemtypes --route-parameters
      project=<p> --api-version 7.1 --output json` returns successfully — confirm
      the **resource name and api-version are right**, since both were guessed.
- [ ] The response really has `.value[].states[]` with `.name` and `.category`.
- [ ] `Completed` and `Removed` appear as categories, and the derived closed-state
      list matches that project's template.
- [ ] Run it on the **second** project (different template) and confirm the
      category names are identical while the state names differ. If this fails,
      the whole "read it from metadata" decision in ADR-012 needs revisiting.

### 4. The WIQL query

- [ ] `az boards query --wiql` accepts the multi-field `SELECT` as written.
- [ ] `[System.AreaPath] UNDER 'Project\repo'` — the single backslash survives
      bash → `az` → REST → the WIQL parser. Verified locally only as far as bash.
- [ ] `NOT CONTAINS` is one operator and parses as written.
- [ ] The `@project` macro resolves against `--project`.
- [ ] `ORDER BY [System.CreatedDate] DESC` is honoured.
- [ ] Record the **result JSON shape** — where the fields actually live (e.g.
      `.fields."System.Title"`) — and fix the section if it differs.

### 5. Every `--query` path (the silent failures)

For each: run without `--query` first, record the shape, then confirm the path.

- [ ] `az repos pr list … --query '[].pullRequestId'` — is the response a
      top-level array, or object-wrapped?
- [ ] `az repos pr work-item list --id <pr> --query '[].id'`
- [ ] `az boards area project list --query '[].name'`
- [ ] `az boards iteration project list --query '[].{name:name,path:path}'`

### 6. Area Path guard

- [ ] In a project that **does** mirror repo names into its area tree: rows come
      back.
- [ ] In a project that **does not**: confirm the command says *"no Area Path
      matching `<repo>`"* and **asks**, rather than printing a confident empty
      list.
- [ ] Confirm it never widens to project-wide on its own — the failure this guard
      exists for is showing other repos' work as this repo's.

### 7. WIP derivation

- [ ] Link a work item to an **active** PR → it disappears from `/issues`.
- [ ] Complete or abandon that PR → the work item comes back (only `active`
      counts as WIP).
- [ ] With no active PRs at all, confirm the empty result reads as "nothing is
      WIP" and not as a failure.

### 8. Tags

- [!] **CANNOT PASS** — tag a work item `parked`. Azure DevOps **rejects emoji
      in tag names** (`TF401407`), with or without the space, while non-ASCII such
      as `übung` is fine. The tag cannot be created, so the question is void rather
      than answered. ADO must use a bare `parked`; the convention is **not**
      portable across forges. Separately, WIQL `CONTAINS` on tags turns out to be
      **whole-tag**, not substring (`unparked`, `parkedx`, `parked-later` are all
      untouched by a `parked` filter) — so the section's stated "cost" of bare-word
      matching does not exist either. Both feed **#386**.
- [ ] Tag another `roadmap` → it drops out.
- [ ] Write tags via `--fields "System.Tags=a;b"` (semicolon-delimited) and
      confirm both land — `work-item create` has no `--tags` flag.

### 9. Iteration scope (the milestone argument)

- [ ] `/issues <iteration-name>` scopes correctly, and `/issues pick` lists them.
- [ ] Create a **nested** iteration and confirm the default `--depth 1` listing
      hides it while `--depth 3` shows it — the documented trap.
- [ ] Matching on the leaf name while filtering on the full path behaves.

### 10. The guards on the other 12 commands

- [ ] On an ADO remote, run `/milestone`, `/new`, `/prs`, `/triage`, `/work` and
      confirm each **names the forge and stops** — no `gh` call, and in
      particular no write aimed at the wrong forge.

### Closing the loop

- [ ] Fold every correction back into `commands/issues.md`, then **delete its
      "Epistemic status" paragraph** — that paragraph is the marker that this
      pass has not happened, so removing it is the definition of done.
- [ ] Only then port the other 12 sections (see the previous section).

## Re-enable GitHub Copilot Coding Agent once access is restored (disabled 2026-09-01, PR #282)

- [ ] Copilot access was revoked on this account, so `/gh:assign`, `/gh:review`,
      and `/route` were changed to route to Claude only (PR #282, commit
      `732d204`). Once access is restored, restore the pre-2026-09-01 versions of:
      - `commands/gh/assign.md` — the `copilot`/`claude` case branch in
        "Resolve the actor and assign", and the "Agent default" section.
      - `commands/gh/review.md` — the `@copilot` nudge logic and "Learned
        default — prefer `@copilot`" section in "Triggering the owning agent".
      - `commands/route.md` — the Copilot row and "Stack fit" criterion in the
        GitHub routing table, and the rule-of-thumb line.
      Each disabled section carries a one-line "see git history" pointer at
      the exact spot to revert.

## Handoff index follow-ups (discovered 2026-09-09 while adding `.claude/handoffs.md`, ADR-011)

- [x] `hooks/handoff-resume.sh` read the legacy unslugged `.claude/handoff.md`, so
      the `SessionStart(clear)` injection was blind to every branch-slugged handoff
      `/handoff` had written since. Fixed 2026-09-10: it resolves the branch slug
      (detached HEAD included), prefers that branch's file, keeps the legacy name as
      a fallback, and points at `.claude/handoffs.md` when one exists. Covered by
      `tests/run-handoff-resume-tests.sh` — the hook had no tests at all before.
- [x] Stale committed handoffs on `main`, surfaced by the first index run — all
      three verified done and deleted 2026-09-10: `handoff-worktree-enrich.md`
      (#193 closed 2026-08-04), `handoff-issue-198-199-forge-agnostic-commands.md`
      (its plan shipped — `scripts/lib/detect-forge.sh` and the command merge are
      in; issues #198/#199 stay **open** for the separate skills-layer refactor),
      and the pre-slug `.claude/handoff.md` (PR #187 merged, and its three parked
      follow-ups all resolved since). The real lesson is upstream: `/pickup` is
      supposed to delete a handoff when its phase completes, and three in a row
      were left behind.
- [x] No CI job runs the Layer-1 suite. **Done 2026-09-16/17** via #354 (which
      absorbed #353) and PR #360. `lint.yml` gained a `test` job; both it and
      `just test` now call `tests/run-all.sh`, which *discovers* every
      `run-*-tests.sh` with `find` instead of listing them — so the two
      orphaned runners (`run-link-skills-tests.sh`,
      `run-parse-enrich-args-tests.sh`) are picked up by construction. 10
      runners, was 7. `test` is now a **required** status check on `main`.
      Wiring it up immediately found a real bug: six `missing REPO → exit 2`
      assertions passed locally and failed in CI, because a runner always sets
      `GITHUB_REPOSITORY` and the scripts fall back to it — the suite is now
      hermetic against ambient `GITHUB_*` vars.

## Pipeline flake: `ensure-toolchain.sh` apt install hang (discovered 2026-08-17, issue #255 dispatch)

- [ ] `agent-implement-test`'s "stub rate-limit (retry path)" matrix job hung on
      `installing missing tools via apt: ripgrep` in
      `scripts/ensure-toolchain.sh` for the full 10-minute job timeout, then got
      cancelled (`The operation was canceled`) — see
      [run 32068197101](https://github.com/freaxnx01/agent-workflow/actions/runs/32068197101/job/95505110588).
      Not a required check (as of 2026-09-17 main requires `gate-selftest`
      **and** `test`; `agent-implement-test` is neither) so it didn't block
      merging PR #256, and it wasn't caused by
      anything in that PR's content — looks like apt lock contention or a slow
      runner mirror. Worth a closer look if it recurs: retry/timeout logic
      around the `apt-get install` call, or pin a faster mirror.

## PR #215 follow-ups (deferred, non-blocking, flagged in the PR itself)

- [ ] No fixture asserts `setup/link-commands.sh` actually installs
      `scripts/lib/detect-forge.sh` to `~/.claude/scripts/lib/` (in either copy or
      `--link` mode) — a regression there would go green.
- [ ] `README.md`'s delivery-path table doesn't document the
      `scripts/lib/` → `~/.claude/scripts/lib/` mapping the installer now performs.

## `/enrich` + `/enrich-phased` concurrency lock (2026-08-04/05 session)

- [x] Core lock mechanism shipped: `commands/enrich.md` Step 1.5/2.5/6,
      `enrichment-ongoing` label, race re-check-after-acquire. Issue #229, merged
      `bf01ae3`.
- [x] Cosmetic review nits filed as follow-up issue #236, cross-linked on PR #233.
- [x] `/enrich-phased` lock shipped (issue #237, merged `cce9ecb` in PR #244) —
      detect/acquire/release adapted to its phase/`/clear` structure, gated on
      new-run vs resume, staleness threshold aligned to **24h in both commands**
      (`/enrich`'s own threshold was raised from 4h — the lock comment doesn't
      record which command acquired it, so both must agree on one window).
      Took 3 automated pipeline rounds (PRs #240/#241/#243, all closed as
      superseded after real review findings — a state-file race, a self-collision
      bug on mid-phase resume, the threshold mismatch) plus a 4th round that
      timed out before opening a PR; the final threshold/resume-release/
      label-verify fixes were applied by hand and merged directly as PR #244.
- [ ] **Manual verification never run** — filed as issue #245 (7 dry-run
      scenarios across both specs, no automated coverage exists).
- [ ] Issue #236 (the two cosmetic nits from #233's review — missing
      `2>/dev/null || true` comment, gh/tea tie-break wording) is still open,
      still `needs-enrichment` — never enriched or dispatched.
- [ ] Cosmetic: `docs/superpowers/plans/2026-08-04-enrich-phased-lock.md` was
      rewritten mid-review to describe the diff in prose ("as implemented in
      commands/enrich-phased.md") rather than keep the original verbatim
      find/replace blocks — flagged as circular/hard-to-independently-verify in
      round 3's review, explicitly deferred as not worth another round. Still
      true after the final hand-applied fixes. Not filed as an issue — too
      minor.
- [ ] `main`'s branch protection vs. `CLAUDE.md`'s "1 PR review" convention —
      filed as issue #246.
- [ ] Pipeline review-agent mid-run timeout on round 4 — filed as issue #247.

## Worktree/branch cleanup (2026-09-22) — one unlanded doc left parked

Swept the repo: 11 local branches, 11 remote branches and 3 worktrees removed
(all verified content-landed first), and `delete_branch_on_merge` turned **on**
so merged heads stop accumulating on `origin`.

- [ ] **`worktree-div` holds work that has never landed.** The branch is back —
      the 2026-08-18 entry below records removing it after confirming its single
      commit was a duplicate, but `origin/worktree-div` was never deleted, so a
      later fetch recreated the local branch on top of *different* commits. It
      now carries `3e3e4a7 docs(planning): add issue prioritization algorithm
      handover`, whose `docs/ai-notes/issue-prioritization-algorithm.md` (168
      lines) is **not on `main` under that or any other name** — checked by
      content and by a rename grep. Its other two commits landed via PR #115.
      Decide: PR the doc, or delete branch + remote as genuinely abandoned.
      Kept deliberately in this sweep; it is the only survivor with unlanded work.
- [ ] **The recurrence is the real lesson** — deleting a local branch while
      leaving its remote means the next `git fetch` resurrects it. Cleanup has to
      take both sides, which is what the 2026-09-22 sweep did and 2026-08-18 did
      not.

## Worktrees (status as of 2026-08-18)

- [x] `.worktrees/div` (branch `worktree-div`) — removed. Its 1 local commit
      ("don't default to @copilot for agent-workflow PRs") was byte-identical
      to `1638a66` (merged via PR #208) — confirmed zero diff before removing
      the worktree and force-deleting the local branch.
- [x] `.worktrees/enrich` (branch `worktree-enrich`) — removed. Content
      (self-fix routing, #193) had already landed via PRs #232/#235/#239 and
      #238's PR #242; confirmed zero diff against `main` before removing the
      worktree and force-deleting the local branch (`git branch -D` — it
      wasn't merged to its own stale `origin/worktree-enrich` remote, only to
      `main`, which is what mattered).
- [x] `.worktrees/factory-map` (branch `docs/pre-preview-self-fix-enrich-81`) —
      removed. The branch was stale from 2026-07-31: its "unique" files vs.
      `main` turned out to be pre-forge-agnostic-consolidation `commands/gh/*`
      and `commands/fj/*` duplicates that `main` deliberately removed (see
      CHANGELOG's `## Removed` entry for #198/#199), and its one real doc
      (`docs/superpowers/plans/2026-07-31-pre-preview-self-fix.md`) was
      byte-identical to what merged via PR #218. No unmerged work found.
- [ ] `.worktrees/new` (branch `worktree-new`) — this session's own worktree,
      still in active use for issue #255 dispatch work. Not stale.

## Bridge dispatch — subscription budget (2026-09-01/03 session)

Both issues live in **`freaxnx01/bridge`**, not this repo — `/enrich` must run from
`~/repos/github/freaxnx01/public/bridge`. Nothing was implemented; this session only
investigated and filed.

- [ ] Enrich + dispatch **bridge#253** — `feat(dispatch): wire up --retry-only mode
      for the hourly timer ticks`. `NextAction` in `internal/dispatch/failure.go`
      fully specifies transient-vs-substantive retry handling but nothing calls it;
      the hourly systemd ticks (23:00–06:00) re-run the full dispatch path, guarded
      only by the "already dispatched" eligibility check. Self-contained and ready
      to enrich now. <https://github.com/freaxnx01/bridge/issues/253>
- [x] **Daytime-dispatch schedule decided (2026-09-03): extend the timer to
      07:00–18:00.** Recorded on the issue, which pulls the schedule change into
      #254's scope. Sequencing constraint: the timer extension must ship *with* the
      budget rung, never ahead of it — a daytime timer without the guard is bounded
      only by the existing caps, i.e. the exact failure mode #254 prevents.
      `docs/systemd/bridge-dispatch.timer` is unchanged so far, deliberately.
      <https://github.com/freaxnx01/bridge/issues/254#issuecomment-5529972799>
- [ ] Enrich **bridge#254** — `feat(dispatch): reserve subscription headroom with a
      daytime usage-budget rung` (only after the decision above). Night 18:00–07:00:
      rung off. Day 07:00–18:00: refuse dispatch once combined trailing-5h usage
      (HITL + pipeline) hits 80% of the window, leaving 20% for the operator.
      API key for CI is ruled out (cost). <https://github.com/freaxnx01/bridge/issues/254>
- [ ] Confirm empirically that subscription limits are account-scoped, i.e. that a
      local `/usage` reading already includes Action-run consumption. Recorded as an
      inference, not a documented fact, in
      <https://github.com/freaxnx01/bridge/issues/254#issuecomment-5500108394> — it is
      the calibration reference for `window_budget_usd`, so it matters.
