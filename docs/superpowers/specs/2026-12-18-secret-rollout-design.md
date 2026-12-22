# Bulk secret rollout docs — design (#189)

## Problem

`docs/CONSUMER-SETUP.md` §1 (lines 49-148) only shows how to set
`CLAUDE_CODE_OAUTH_TOKEN` / `OPENROUTER_API_KEY` on **one** repo. An operator
onboarding or rotating the token across many consumer repos has no guidance.
The only multi-repo hint lives in `docs/DEFAULT-MODEL-CHEATSHEET.md:121-133`
(a `gh repo list` loop for `OPENROUTER_API_KEY`), which a consumer reading
CONSUMER-SETUP never finds.

## Facts that shape the design

- **Org secrets exist only for Organization accounts.** `freaxnx01` is a `User`
  (`gh api users/freaxnx01 --jq .type` → `User`), and
  `docs/DEFAULT-MODEL-CHEATSHEET.md:111-113` records `gh secret set --org`
  returning 404 for it (2026-07-29). So the doc needs two paths, chosen by the
  owner type, not one "bulk" recipe.
- `scripts/onboard-consumer.sh:41-49` already supports
  `--secret-scope org --org <name> --secret-visibility all|private|selected
  --secret-repos r1,r2` (`set_secret`, lines 259-277). The doc points at it
  rather than inventing a mechanism.
- `gh secret set --org … --repos r1,r2` sends the **complete** selected-repo
  list (`gh secret set --help`: "List of repositories that can access an
  organization or user secret"; REST `PUT /orgs/{org}/actions/secrets/{name}`
  takes `selected_repository_ids` as the full set). Re-running it with one repo
  replaces the list. Adding a single repo without touching the value is
  `PUT /orgs/{org}/actions/secrets/{name}/repositories/{repository_id}`.
- A repo-level secret with the same name takes precedence over the org secret,
  so a stale per-repo copy silently shadows a freshly rotated org secret.
- `OPENROUTER_API_KEY` is only needed by OpenCode consumers
  (`docs/CONSUMER-SETUP.md:73-74`, `:585`).

## Design

Add one subsection to `docs/CONSUMER-SETUP.md` §1, directly after the
"Secret hygiene" blockquote (line 148) and before `### 2. Commit the consumer
stub`:

`#### Rolling the secrets out to many repos`

1. **Pick the path by owner type** — one command to check
   (`gh api users/<owner> --jq .type`).
2. **Organization owner → one org secret.** `gh secret set … --org <org>
   --visibility selected --repos <full list>`; warning that `--repos` replaces
   the list (and that per-repo `onboard-consumer.sh --secret-scope org` runs
   therefore each narrow it to one repo); the `gh api -X PUT …/repositories/<id>`
   one-liner to add a single repo; note on repo-level shadowing.
3. **Personal account (or per-repo secrets on purpose) → loop.** Read the value
   once from the secrets manager into a shell variable, loop over consumer repos
   — those that carry `.github/workflows/agent.yml` — with `gh repo list --limit
   … --no-archived`, `printf '%s' | gh secret set … -R`, `unset` at the end.
   `OPENROUTER_API_KEY` variant filtered the same way, sent only to OpenCode
   consumers.
4. **Verify** with a loop over `gh secret list -R` (names/dates only).
5. **Rotation** is the same command re-run (tokens from `claude setup-token`
   last ~1 year, line 53-54).

Plus a one-sentence pointer in §3 "Mint the OpenRouter key" step 4 (line 581)
to the new subsection.

## Out of scope

- No new script (`scripts/`) — the issue asks for docs; the loop is short and
  `onboard-consumer.sh` already covers the org case.
- The cheatsheet's own loop (`DEFAULT-MODEL-CHEATSHEET.md:121-133`) stays as is.
- `onboard-consumer.sh`'s default `--secret-repos` = target repo, which narrows
  an existing org secret's list on every onboarding, is documented as a pitfall,
  not changed.
- No CHANGELOG edit — CHANGELOG is git-cliff generated (commit `c7cb592`).

## Acceptance criteria

- `docs/CONSUMER-SETUP.md` §1 has a `#### Rolling the secrets out to many repos`
  subsection between the Secret-hygiene blockquote and `### 2.`.
- It states that org secrets require an Organization owner and shows how to
  check the owner type.
- It shows the org-secret command with `--visibility selected --repos`, warns
  that `--repos` replaces the list, and gives the single-repo add call.
- It notes that a repo-level secret of the same name overrides the org secret.
- It shows a loop for personal accounts that targets only repos carrying
  `.github/workflows/agent.yml`, skips archived repos, never echoes the value,
  and unsets the variable afterwards.
- It covers `OPENROUTER_API_KEY` (OpenCode consumers only) and a verify loop.
- §3 "Mint the OpenRouter key" links to the new subsection.
- `pre-commit run --files docs/CONSUMER-SETUP.md` passes.
