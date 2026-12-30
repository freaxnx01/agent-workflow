#!/usr/bin/env bash
#
# onboard-consumer.sh — Bring a consumer repo onto the agent-workflow in one
# command. Automates the §0–§4 checklist in docs/CONSUMER-SETUP.md:
#
#   1. Pre-flight   — resolve repo visibility + default branch; refuse to wire
#                     self-hosted runners onto a public repo (DESIGN.md).
#   2. Auth secret  — set CLAUDE_CODE_OAUTH_TOKEN (and optionally
#                     OPENROUTER_API_KEY) as a repo OR org secret. The value is
#                     read from a command or stdin and never echoed.
#   3. Labels       — run ensure-issue-labels.sh against the target repo.
#   4. Repo settings— enable "Actions can create PRs"; for --ai-review-ai-merge also
#                     enable allow-auto-merge + allow-squash-merge.
#   5. Consumer stub— commit .github/workflows/agent.yml, pipeline-health.yml,
#                     issue-intake.yml and issue-milestone.yml (and
#                     chain-dispatch.yml with
#                     --chain, and agent-review.yml — the review-only re-run —
#                     when a review lane is on) — via the GitHub API, no local clone
#                     required. Idempotent. Commits DIRECTLY to the repo's
#                     default branch by default (this is operator-invoked,
#                     one-shot infra bootstrapping, not day-to-day app code);
#                     pass --pr to get the old branch + PR review flow instead.
#
# This is HUMAN-INVOKED operator tooling, so it is flag-driven (unlike the
# env-driven CI scripts in this repo).
#
# Usage:
#   onboard-consumer.sh -R <owner>/<repo> [options]
#
# Required:
#   -R, --repo <owner/repo>     Target consumer repo.
#
# Auth secret source (pick one, or --no-secret to skip):
#       --secret-cmd '<cmd>'    Command whose stdout is the Claude token
#                               (e.g. 'passbolt get resource --id X --json | jq -r .password').
#       --secret-stdin          Read the Claude token from this script's stdin.
#       --no-secret             Skip setting CLAUDE_CODE_OAUTH_TOKEN.
#       --openrouter-cmd '<cmd>' Command whose stdout is the OpenRouter key
#                               (only needed for the opencode agent).
#
# Secret scope (default: repo):
#       --secret-scope repo|org Where to store the secret(s). Default 'repo'.
#       --org <name>            Org for --secret-scope org. Default: repo owner.
#       --secret-visibility all|private|selected
#                               Org-secret visibility. Default 'selected' — the
#                               tightest option, so colleagues' repos cannot use
#                               the token. See the SECURITY note below.
#       --secret-repos r1,r2    Repos the org secret is scoped to when
#                               visibility=selected. Default: just the target repo.
#
# Pipeline wiring:
#       --ref <ref>             Pipeline ref to pin in `uses:` / `pipeline-ref:`.
#                               Default: the newest released major line,
#                               resolved at run time (see below). Pass this
#                               only for a deliberate pin — a self-test, or
#                               tracking `main`.
#                               Default 'v1'.
#       --agent claude|opencode Default agent for the stub. Default 'claude'.
#       --model <model>         default-model input. Default 'claude-sonnet-5'.
#       --runner-labels '<json>' JSON array of runner labels.
#                               Default '["ubuntu-latest"]'.
#       --ai-review-ai-merge    Wire ai-review-ai-merge: true and enable the
#                               repo settings auto-merge needs (ADR-002
#                               gate 7). The AI reviews the PR and merges it
#                               on approve+green. Per-issue opt-in via the
#                               ai-review-ai-merge label (not applied here).
#                               Loses to --ai-review-human-merge at the
#                               per-issue level when an issue enables both.
#       --ai-review-human-merge Wire ai-review-human-merge: true (ADR-004,
#                               named by ADR-009) — after the pipeline opens
#                               a draft PR, the AI reviews it (review-model
#                               input, default claude-opus-5, independent of
#                               the implementation model) and promotes draft
#                               to ready on approve. No auto-merge, ever — a
#                               HUMAN merges. Per-issue opt-in via the
#                               ai-review-human-merge label (not applied
#                               here).
#       --chain                 Also commit chain-dispatch.yml (ADR-003).
#       --no-stub               Skip the stub commit entirely; do secret +
#                               labels + settings only.
#       --no-settings           Skip repo-settings changes.
#       --pr                    Use the branch + PR flow instead of committing
#                               directly to the default branch (the default).
#                               Implied by --branch.
#       --branch <name>         Branch for the stub PR (implies --pr).
#                               Default 'chore/onboard-agent-workflow'.
#       --dry-run               Print what would happen; make no changes.
#
# SECURITY — "the token should be usable only by me, not my colleagues":
#   A GitHub Actions secret is usable by anyone who can cause a workflow with
#   access to it to run with content they control. Scoping an ORG secret to
#   `selected` repos limits *which repos'* workflows can read it — but on each
#   of those repos, anyone with push/merge rights to `.github/workflows/**` can
#   still exfiltrate it. So "only me" means: scope to selected repos AND lock
#   workflow changes on those repos (branch protection + CODEOWNERS on
#   `.github/workflows/**` requiring your review). This script sets the tight
#   scope; it cannot enforce the branch protection for you.
#
# Exit codes:
#   0   success
#   1   a step failed (gh/network/permission)
#   2   usage error
#   3   refused: unsafe combination (e.g. self-hosted runner on a public repo)
set -euo pipefail
IFS=$'\n\t'

# ---- defaults --------------------------------------------------------------
REPO=''
SECRET_CMD=''
SECRET_STDIN=false
NO_SECRET=false
OPENROUTER_CMD=''
SECRET_SCOPE='repo'
ORG=''
SECRET_VISIBILITY='selected'
SECRET_REPOS=''
REF=''
AGENT='claude'
MODEL='claude-sonnet-5'
RUNNER_LABELS='["ubuntu-latest"]'
AI_MERGE=false
HUMAN_MERGE=false
CHAIN=false
NO_STUB=false
DIRECT_TO_MAIN=true
NO_SETTINGS=false
BRANCH='chore/onboard-agent-workflow'
DRY_RUN=false

# (plan Task 4). Flip to freaxnx01/agent-workflow once the rename is verified.
PIPELINE_REPO='freaxnx01/agent-workflow'
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/milestone-stub.sh disable=SC1091
source "$SCRIPT_DIR/lib/milestone-stub.sh"

# ---- helpers ---------------------------------------------------------------
# Diagnostics go to stderr so they survive a caller's stdout redirect
# (e.g. `run gh api ... >/dev/null`) and never pollute data output.
err()  { printf 'error: %s\n' "$*" >&2; }
info() { printf '==> %s\n' "$*" >&2; }
usage_error() { err "$*"; printf 'run with --help for usage\n' >&2; exit 2; }

run() {
  # Echo + execute, honouring --dry-run. Never used for secret values.
  if [[ "$DRY_RUN" == true ]]; then
    local joined
    printf -v joined ' %s' "$@"   # space-join regardless of IFS=$'\n\t'
    printf '[dry-run]%s\n' "$joined" >&2
    return 0
  fi
  "$@"
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { err "required command not found: $1"; exit 1; }
}

# ---- arg parsing -----------------------------------------------------------
while [[ $# -gt 0 ]]; do
  case "$1" in
    -R|--repo)            REPO="${2:?}"; shift 2 ;;
    --secret-cmd)         SECRET_CMD="${2:?}"; shift 2 ;;
    --secret-stdin)       SECRET_STDIN=true; shift ;;
    --no-secret)          NO_SECRET=true; shift ;;
    --openrouter-cmd)     OPENROUTER_CMD="${2:?}"; shift 2 ;;
    --secret-scope)       SECRET_SCOPE="${2:?}"; shift 2 ;;
    --org)                ORG="${2:?}"; shift 2 ;;
    --secret-visibility)  SECRET_VISIBILITY="${2:?}"; shift 2 ;;
    --secret-repos)       SECRET_REPOS="${2:?}"; shift 2 ;;
    --ref)                REF="${2:?}"; shift 2 ;;
    --agent)              AGENT="${2:?}"; shift 2 ;;
    --model)              MODEL="${2:?}"; shift 2 ;;
    --runner-labels)      RUNNER_LABELS="${2:?}"; shift 2 ;;
    --ai-review-ai-merge)    AI_MERGE=true; shift ;;
    --ai-review-human-merge) HUMAN_MERGE=true; shift ;;
    --chain)              CHAIN=true; shift ;;
    --no-stub)            NO_STUB=true; shift ;;
    --no-settings)        NO_SETTINGS=true; shift ;;
    --pr)                 DIRECT_TO_MAIN=false; shift ;;
    --branch)             BRANCH="${2:?}"; DIRECT_TO_MAIN=false; shift 2 ;;
    --dry-run)            DRY_RUN=true; shift ;;
    -h|--help)            sed -n '2,90p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)                    usage_error "unknown argument: $1" ;;
  esac
done

# ---- validation (fail fast) ------------------------------------------------
require_cmd gh
require_cmd jq

# Resolve the ref to pin, rather than baking a major into this script. A
# hardcoded default is exactly what froze `v1`: it was correct the day it was
# written and silently wrong from the day v2 shipped, and every repo onboarded
# in between inherited a pin that would never receive another fix. Nobody
# noticed for six weeks, across 70 repos.
#
# Only a real vX.Y.Z release counts — a bare moving tag is the pointer, not
# evidence that a line exists — and pre-releases never win, so cutting a
# v3.0.0-rc.1 does not start pinning new repos to an unreleased line.
resolve_newest_major() {
  gh api "repos/${PIPELINE_REPO}/git/matching-refs/tags/v" \
      --jq '.[].ref | sub("^refs/tags/"; "")' 2>/dev/null \
    | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' \
    | sort -V | tail -1 | sed -E 's/^(v[0-9]+)\..*/\1/'
}

if [[ -z "$REF" ]]; then
  REF="$(resolve_newest_major)"
  # Fail rather than guess. A wrong pin produces green runs on stale code,
  # which is the failure mode this whole mechanism exists to prevent — far
  # worse than refusing to onboard until someone says what to pin.
  if [[ -z "$REF" ]]; then
    printf 'error: could not resolve the newest major tag from %s\n' "$PIPELINE_REPO" >&2
    printf '       Pass --ref <vN> explicitly (e.g. --ref v2).\n' >&2
    exit 2
  fi
  printf 'pinning %s (newest released major line in %s)\n' "$REF" "$PIPELINE_REPO"
fi

[[ -n "$REPO" ]]            || usage_error "--repo is required"
[[ "$REPO" == */* ]]       || usage_error "--repo must be owner/repo (got: $REPO)"
[[ "$AGENT" == claude || "$AGENT" == opencode ]] \
                           || usage_error "--agent must be claude|opencode (got: $AGENT)"
[[ "$SECRET_SCOPE" == repo || "$SECRET_SCOPE" == org ]] \
                           || usage_error "--secret-scope must be repo|org (got: $SECRET_SCOPE)"

if [[ "$NO_SECRET" == false ]]; then
  local_sources=0
  [[ -n "$SECRET_CMD" ]] && local_sources=$((local_sources + 1))
  [[ "$SECRET_STDIN" == true ]] && local_sources=$((local_sources + 1))
  [[ "$local_sources" -eq 1 ]] \
    || usage_error "provide exactly one of --secret-cmd / --secret-stdin (or --no-secret)"
fi

OWNER="${REPO%%/*}"
[[ -n "$ORG" ]] || ORG="$OWNER"
[[ -n "$SECRET_REPOS" ]] || SECRET_REPOS="$REPO"

# ===========================================================================
# 1. Pre-flight
# ===========================================================================
info "Pre-flight: inspecting $REPO"
repo_json="$(gh repo view "$REPO" --json visibility,defaultBranchRef,isPrivate 2>/dev/null)" \
  || { err "cannot read $REPO — check the name and your gh auth"; exit 1; }

VISIBILITY="$(jq -r '.visibility' <<<"$repo_json")"
DEFAULT_BRANCH="$(jq -r '.defaultBranchRef.name' <<<"$repo_json")"
info "visibility=$VISIBILITY default-branch=$DEFAULT_BRANCH"

# Guard: never wire self-hosted runners onto a public repo (DESIGN.md).
if [[ "$VISIBILITY" == "public" && "$RUNNER_LABELS" == *self-hosted* ]]; then
  err "refusing: self-hosted runner labels on a PUBLIC repo are a fork-PR attack surface"
  err "public repos must use GitHub-hosted runners (e.g. '[\"ubuntu-latest\"]')"
  exit 3
fi

# ===========================================================================
# 2. Auth secret(s)
# ===========================================================================
set_secret() {
  # set_secret <NAME> <value-on-stdin>. Value never appears in argv/logs.
  local name="$1"
  if [[ "$DRY_RUN" == true ]]; then
    cat >/dev/null   # drain the piped value
    printf '[dry-run] gh secret set %s (scope=%s)\n' "$name" "$SECRET_SCOPE" >&2
    return 0
  fi
  if [[ "$SECRET_SCOPE" == org ]]; then
    if [[ "$SECRET_VISIBILITY" == selected ]]; then
      gh secret set "$name" --org "$ORG" \
        --visibility selected --repos "$SECRET_REPOS"
    else
      gh secret set "$name" --org "$ORG" --visibility "$SECRET_VISIBILITY"
    fi
  else
    gh secret set "$name" --repo "$REPO"
  fi
}

if [[ "$NO_SECRET" == true ]]; then
  info "Skipping CLAUDE_CODE_OAUTH_TOKEN (--no-secret)"
else
  info "Setting CLAUDE_CODE_OAUTH_TOKEN (scope=$SECRET_SCOPE)"
  if [[ "$SECRET_STDIN" == true ]]; then
    info "reading token from stdin (paste, then Ctrl-D)"
    set_secret CLAUDE_CODE_OAUTH_TOKEN
  else
    # Run the source command in a subshell; its stdout pipes straight into gh.
    bash -c "$SECRET_CMD" | set_secret CLAUDE_CODE_OAUTH_TOKEN
  fi
fi

if [[ -n "$OPENROUTER_CMD" ]]; then
  info "Setting OPENROUTER_API_KEY (scope=$SECRET_SCOPE)"
  bash -c "$OPENROUTER_CMD" | set_secret OPENROUTER_API_KEY
fi

# ===========================================================================
# 3. Labels
# ===========================================================================
info "Ensuring pipeline labels on $REPO"
if [[ "$DRY_RUN" == true ]]; then
  printf '[dry-run] REPO=%s %s/ensure-issue-labels.sh\n' "$REPO" "$SCRIPT_DIR" >&2
else
  REPO="$REPO" bash "$SCRIPT_DIR/ensure-issue-labels.sh"
fi

# ===========================================================================
# 4. Repo settings
# ===========================================================================
if [[ "$NO_SETTINGS" == true ]]; then
  info "Skipping repo settings (--no-settings)"
else
  info "Enabling 'Allow GitHub Actions to create and approve pull requests'"
  run gh api -X PUT "repos/$REPO/actions/permissions/workflow" \
    -F can_approve_pull_request_reviews=true >/dev/null

  if [[ "$AI_MERGE" == true ]]; then
    info "Enabling allow-auto-merge + allow-squash-merge (ADR-002 gate 7)"
    run gh api -X PATCH "repos/$REPO" \
      -F allow_auto_merge=true -F allow_squash_merge=true >/dev/null
  fi
fi

# ===========================================================================
# 5. Consumer stub PR
# ===========================================================================
build_agent_yml() {
  local secrets_block with_block
  secrets_block=$'      CLAUDE_CODE_OAUTH_TOKEN: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}'
  if [[ "$AGENT" == opencode ]]; then
    secrets_block+=$'\n      OPENROUTER_API_KEY: ${{ secrets.OPENROUTER_API_KEY }}'
  fi
  # Always emitted, like `agent:` above and for the same reason: this stub does
  # not use `secrets: inherit`, so a token set on the repo but not listed here
  # never reaches the reusable workflow. The pipeline-paused alarm would then
  # raise its issue and silently never push (#517). Optional everywhere —
  # unset, the push is skipped and nothing fails.
  secrets_block+=$'\n      NTFY_TOKEN: ${{ secrets.NTFY_TOKEN }}'
  secrets_block+=$'\n      NTFY_URL: ${{ secrets.NTFY_URL }}'
  # Always emitted, same reasoning as NTFY_* (#540). Optional: unset, the value
  # is empty and the implement step stays on CLAUDE_CODE_OAUTH_TOKEN. Set, the
  # Claude implement step bills the API credit; review stays on the OAuth token.
  #
  # Like every other line here, this one is only valid against a $REF whose
  # agent-implement.yml declares the secret: a caller that passes an undeclared
  # secret fails workflow validation at startup. $REF defaults to the newest
  # released major, whose moving tag is only advanced when a release is cut, so
  # a new secret has to be released before onboarding pins repos to it — see
  # "Release ordering matters" in docs/CONSUMER-SETUP.md.
  secrets_block+=$'\n      ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}'
  # Always emitted, same reasoning as NTFY_* (#824). Optional: the pipeline
  # picks one by the issue's billing:team / billing:personal label and falls
  # back to CLAUDE_CODE_OAUTH_TOKEN when the label or the secret is absent.
  # Like ANTHROPIC_API_KEY above, only valid against a $REF whose
  # agent-implement.yml declares them — release ordering applies.
  secrets_block+=$'\n      CLAUDE_CODE_OAUTH_TOKEN_TEAM: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}'
  secrets_block+=$'\n      CLAUDE_CODE_OAUTH_TOKEN_PERSONAL: ${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL }}'
  # The pipeline App is emitted DISABLED: both secrets here and the allowlist at
  # the top of `with:` are one block the operator enables as a whole (#508).
  # Forwarding the secrets alone would activate the App on a repo that already
  # has them set, while the default allowlist does not match App-authored PRs —
  # find-pipeline-pr.sh then finds nothing and the review never runs. The bot
  # login is the operator's own, so it cannot be filled in here.
  #
  # The placeholders must not spell out a secrets expression: integration-status.sh
  # counts commented lines too and would report the secrets as forwarded.
  secrets_block+=$'\n      # Pipeline App, needed for unattended merges. These two lines and the'
  secrets_block+=$'\n      # allowlist just below belong together: enable all three or none. Replace each'
  secrets_block+=$'\n      # <...>; see step 7 of docs/PIPELINE-APP-SETUP.md in '"$PIPELINE_REPO."
  secrets_block+=$'\n      # PIPELINE_APP_ID: <expression for secrets.PIPELINE_APP_ID, as above>'
  secrets_block+=$'\n      # PIPELINE_APP_PRIVATE_KEY: <expression for secrets.PIPELINE_APP_PRIVATE_KEY, as above>'

  with_block=$'      # pipeline-author-allowlist: <app-name>[bot]'
  with_block+=$'\n      issue-number: ${{ github.event.issue.number }}'
  with_block+=$'\n      runner-labels: '"'$RUNNER_LABELS'"
  with_block+=$'\n      default-model: '"$MODEL"
  with_block+=$'\n      pipeline-ref: '"$REF"
  # Always emit this, never only for opencode. agent-implement.yml's own `agent`
  # input defaults to `opencode`, so a stub that omits the line silently runs the
  # opposite of this script's documented default (claude) -- and a repo can then
  # appear to run Claude purely because no OPENROUTER_API_KEY is present, flipping
  # the moment that secret is added for any reason.
  with_block+=$'\n      agent: '"$AGENT"
  [[ "$AI_MERGE" == true ]] && with_block+=$'\n      ai-review-ai-merge: true'
  [[ "$HUMAN_MERGE" == true ]] && with_block+=$'\n      ai-review-human-merge: true'

  cat <<YAML
name: Claude
on:
  issues:
    types: [labeled]

permissions:            # a reusable workflow can't be granted more than its
  contents: write       # caller; the repo's default GITHUB_TOKEN is read-only,
  pull-requests: write  # so omitting this fails the run at startup_failure.
  issues: write
  actions: write        # retry-dispatch.sh re-dispatches THIS workflow; without
                        # it every retry 403s and transient failures go hard

jobs:
  claude:
    if: github.event.label.name == 'ai-implement'
    uses: $PIPELINE_REPO/.github/workflows/agent-implement.yml@$REF
    secrets:
$secrets_block
    with:
$with_block
YAML
}

# The daily early warning (#517). A consumer gets it unconditionally: it costs
# one scheduled job a day, it is a no-op when the repo has no
# OPENROUTER_API_KEY, and the failure it prevents (a dry key burning every
# dispatch unnoticed) is repo-wide.
build_health_yml() {
  cat <<YAML
name: Pipeline health
on:
  schedule:
    # 06:17 UTC — off the hour, so it is not queued behind every other repo's
    # on-the-hour cron.
    - cron: '17 6 * * *'
  workflow_dispatch:

permissions:
  contents: read
  issues: write   # raises / comments on the pipeline-paused alarm

jobs:
  budget:
    uses: $PIPELINE_REPO/.github/workflows/pipeline-health.yml@$REF
    with:
      pipeline-ref: $REF
    secrets:
      OPENROUTER_API_KEY: \${{ secrets.OPENROUTER_API_KEY }}
      NTFY_TOKEN: \${{ secrets.NTFY_TOKEN }}
      NTFY_URL: \${{ secrets.NTFY_URL }}
YAML
}

# The intake stamp (#549). A consumer gets it unconditionally, like the health
# stub: /new and bridge already label every issue they file needs-enrichment,
# and this gives an issue opened in the GitHub UI the same start.
build_intake_yml() {
  cat <<YAML
name: Issue intake
on:
  issues:
    types: [opened]

permissions:
  contents: read
  issues: write   # applies needs-enrichment to the new issue

jobs:
  intake:
    uses: $PIPELINE_REPO/.github/workflows/issue-intake.yml@$REF
    with:
      issue-number: \${{ github.event.issue.number }}
      pipeline-ref: $REF
YAML
}

# The backlog milestone guard (#646) is unconditional, like the intake stub:
# every open issue carries a milestone (freaxnx01/ai-instructions#61). Its stub
# comes from lib/milestone-stub.sh, shared with the #653 rollout.

build_chain_yml() {
  cat <<YAML
name: Chain-dispatch on merged ai-implement PR
on:
  pull_request:
    types: [closed]

permissions:
  issues: read
  pull-requests: read
  actions: write

jobs:
  chain:
    if: |
      github.event.pull_request.merged == true
      && contains(github.event.pull_request.labels.*.name, 'ai-implement')
    uses: $PIPELINE_REPO/.github/workflows/chain-dispatch.yml@$REF
    with:
      closed-pr-number: \${{ github.event.pull_request.number }}
      pipeline-ref: $REF
    secrets:
      GH_TOKEN: \${{ secrets.GITHUB_TOKEN }}
YAML
}

# The review-only re-run (#739): reviews an existing pipeline PR's current head
# again, as the pipeline identity, without re-implementing. Only useful with a
# review lane, so it is emitted only when one is on.
build_review_yml() {
  local lanes=''
  [[ "$AI_MERGE" == true ]] && lanes+=$'\n      ai-review-ai-merge: true'
  [[ "$HUMAN_MERGE" == true ]] && lanes+=$'\n      ai-review-human-merge: true'
  cat <<YAML
name: Agent review
on:
  workflow_dispatch:
    inputs:
      pr-number:
        description: Pipeline PR to review again (its current head)
        required: true
        type: number

# The union of agent-review.yml's job permissions; less fails the run at
# startup_failure.
permissions:
  contents: write
  pull-requests: write
  issues: write

jobs:
  review:
    uses: $PIPELINE_REPO/.github/workflows/agent-review.yml@$REF
    secrets:
      CLAUDE_CODE_OAUTH_TOKEN: \${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}
      CLAUDE_CODE_OAUTH_TOKEN_TEAM: \${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_TEAM }}
      CLAUDE_CODE_OAUTH_TOKEN_PERSONAL: \${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_PERSONAL }}
      PIPELINE_APP_ID: \${{ secrets.PIPELINE_APP_ID }}
      PIPELINE_APP_PRIVATE_KEY: \${{ secrets.PIPELINE_APP_PRIVATE_KEY }}
    with:
      # A CLI/API dispatch delivers the number as a string; agent-review.yml's input is type: number (#851).
      pr-number: \${{ fromJSON(inputs.pr-number) }}
      runner-labels: '$RUNNER_LABELS'
      pipeline-ref: $REF$lanes
YAML
}

ensure_branch() {
  # Create $BRANCH off $DEFAULT_BRANCH if it doesn't already exist.
  if gh api "repos/$REPO/git/ref/heads/$BRANCH" >/dev/null 2>&1; then
    info "branch $BRANCH already exists — reusing"
    return 0
  fi
  local base_sha
  base_sha="$(gh api "repos/$REPO/git/ref/heads/$DEFAULT_BRANCH" --jq '.object.sha')"
  run gh api -X POST "repos/$REPO/git/refs" \
    -f "ref=refs/heads/$BRANCH" -f "sha=$base_sha" >/dev/null
}

put_file() {
  # put_file <path> <commit-message>; content on stdin. Create-or-update.
  local path="$1" message="$2" content_b64 existing_sha payload
  content_b64="$(base64 | tr -d '\n')"
  existing_sha="$(gh api "repos/$REPO/contents/$path?ref=$BRANCH" --jq '.sha' 2>/dev/null || true)"

  payload="$(jq -n \
    --arg message "$message" --arg content "$content_b64" \
    --arg branch "$BRANCH" --arg sha "$existing_sha" \
    'if $sha == "" then {message:$message, content:$content, branch:$branch}
     else {message:$message, content:$content, branch:$branch, sha:$sha} end')"

  if [[ "$DRY_RUN" == true ]]; then
    printf '[dry-run] PUT repos/%s/contents/%s on %s\n' "$REPO" "$path" "$BRANCH" >&2
    return 0
  fi
  printf '%s' "$payload" | gh api -X PUT "repos/$REPO/contents/$path" --input - >/dev/null
}

open_pr() {
  local title="$1"
  if gh pr view "$BRANCH" --repo "$REPO" >/dev/null 2>&1; then
    info "PR for $BRANCH already open — leaving as-is"
    return 0
  fi
  run gh pr create --repo "$REPO" --base "$DEFAULT_BRANCH" --head "$BRANCH" \
    --title "$title" \
    --body "Wires this repo onto \`$PIPELINE_REPO\` (\`$REF\`). Generated by \`scripts/onboard-consumer.sh\`. Review, then merge; label an issue \`ai-implement\` to start." \
    >/dev/null
}

if [[ "$NO_STUB" == true ]]; then
  info "Skipping consumer stub (--no-stub)"
elif [[ "$DIRECT_TO_MAIN" == true ]]; then
  info "Committing consumer stub directly to $DEFAULT_BRANCH"
  BRANCH="$DEFAULT_BRANCH"
  build_agent_yml | put_file ".github/workflows/agent.yml" \
    "ci(agent-workflow): add consumer stub"
  build_health_yml | put_file ".github/workflows/pipeline-health.yml" \
    "ci(agent-workflow): add pipeline health stub"
  build_intake_yml | put_file ".github/workflows/issue-intake.yml" \
    "ci(agent-workflow): add issue intake stub"
  build_milestone_yml "$PIPELINE_REPO" "$REF" | put_file ".github/workflows/issue-milestone.yml" \
    "ci(agent-workflow): add backlog milestone stub"
  if [[ "$CHAIN" == true ]]; then
    build_chain_yml | put_file ".github/workflows/chain-dispatch.yml" \
      "ci(agent-workflow): add chain-dispatch stub"
  fi
  if [[ "$AI_MERGE" == true || "$HUMAN_MERGE" == true ]]; then
    build_review_yml | put_file ".github/workflows/agent-review.yml" \
      "ci(agent-workflow): add review-only re-run stub"
  fi
else
  info "Committing consumer stub on branch $BRANCH"
  ensure_branch
  build_agent_yml | put_file ".github/workflows/agent.yml" \
    "ci(agent-workflow): add consumer stub"
  build_health_yml | put_file ".github/workflows/pipeline-health.yml" \
    "ci(agent-workflow): add pipeline health stub"
  build_intake_yml | put_file ".github/workflows/issue-intake.yml" \
    "ci(agent-workflow): add issue intake stub"
  build_milestone_yml "$PIPELINE_REPO" "$REF" | put_file ".github/workflows/issue-milestone.yml" \
    "ci(agent-workflow): add backlog milestone stub"
  if [[ "$CHAIN" == true ]]; then
    build_chain_yml | put_file ".github/workflows/chain-dispatch.yml" \
      "ci(agent-workflow): add chain-dispatch stub"
  fi
  if [[ "$AI_MERGE" == true || "$HUMAN_MERGE" == true ]]; then
    build_review_yml | put_file ".github/workflows/agent-review.yml" \
      "ci(agent-workflow): add review-only re-run stub"
  fi
  open_pr "ci: onboard onto agent-workflow"
fi

if [[ "$NO_STUB" == true ]]; then
  info "Done. Next: label a smoke-test issue 'ai-implement'."
elif [[ "$DIRECT_TO_MAIN" == true ]]; then
  info "Done. Consumer stub is live on $DEFAULT_BRANCH. Next: label a smoke-test issue 'ai-implement'."
else
  info "Done. Next: review the PR, merge it, then label a smoke-test issue 'ai-implement'."
fi
