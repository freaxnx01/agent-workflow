#!/usr/bin/env bash
#
# build-agent-prompt.sh — Assemble the prompt handed to the implementing agent.
#
# WHY THIS EXISTS (#393). The prompt was built inline in agent-implement.yml as:
#
#     gh issue view "$N" --json title,body
#
# Comments were never fetched — and the implementation contract that
# /gh:implement posts (TDD discipline, "commit and push after every task",
# "open the draft PR after the first task passes") is a COMMENT. So the
# contract reached no agent, in any run, ever. Two measured consequences:
#
#   - A run exhausted its budget having pushed nothing and lost $7.28 of work,
#     because the push-per-task rule lives only in that comment.
#   - A re-dispatch told, by comment, to resume on an existing branch instead
#     opened a second PR and redid finished work.
#
# The plan was always followed closely, because /enrich inlines the plan into
# the issue BODY. Two channels; only one of them worked.
#
# Not every comment belongs in the prompt. Pipeline-generated chatter — run
# reports, enrichment locks, review-held notices — costs context and, in the
# case of a prior run's failure report, invites the agent to re-litigate a past
# run instead of doing this one. Those are dropped by pattern. On GitHub,
# comments by anyone who is not an OWNER, MEMBER or COLLABORATOR are dropped
# too (#468): the repo is public, and a comment here is read as an instruction.
#
# Required environment variables:
#   ISSUE_NUMBER  GitHub issue number.
#
# Optional environment variables:
#   REPO         owner/repo. Default: $GITHUB_REPOSITORY.
#   PROMPT_FILE  Where to write. Default: $RUNNER_TEMP/claude-prompt.md.
#   GH_TOKEN     (or ambient gh auth)
#   AGENT_BRANCH     GitHub only (#743): the work branch prepare-agent-branch.sh
#                    put HEAD on; the closing text names it. Unset: the text that
#                    asks the agent for a new branch.
#   AGENT_PR_NUMBER  With AGENT_BRANCH: the open draft PR that branch belongs to.
#                    The agent continues it instead of opening another.
#   DEFAULT_BRANCH   With AGENT_BRANCH: named as the branch never to push to.
#
# Output (to $GITHUB_OUTPUT when set):
#   prompt-file=<path>
#   has-plan=true|false   — whether the body carries an "## Implementation
#                           Plan" heading. /ai-stats correlates enrichment with
#                           whether a run ships, so it is derived here, from the
#                           same body the prompt is built from.
#   dropped-untrusted=<n> — how many human comments the author filter withheld
#                           (#468). Nonzero also raises a ::warning:: on the
#                           run: the implementation contract is a comment, so a
#                           trusted commenter who is not yet a collaborator
#                           costs the run that contract and reproduces #393.
#
# Exit codes:
#   0  prompt written
#   PROMPT_FORGE      "azdo" swaps the closing instructions for that forge:
#                     branch-and-push only, no PR and no "Closes #N", because
#                     implement-azdo.sh opens the PR itself. Default "github".
#   PROMPT_PUSH       "0" (azdo only) drops the push instruction: in a pipeline
#                     run the agent works behind the user boundary (#591), in a
#                     workspace with no remote, and the driver pushes for it.
#                     Default "1" — today's text, byte for byte.
#   ISSUE_JSON        Pre-fetched `gh issue view --json title,body,comments`
#                     output. When set, skips the gh call -- used by tests and by
#                     scripts/lib/forge.sh on a non-GitHub forge (#253).
#
#   2  required env missing
set -euo pipefail
IFS=$'\n\t'

if [[ -z "${ISSUE_NUMBER:-}" ]]; then
  printf 'error: ISSUE_NUMBER must be set\n' >&2
  exit 2
fi

REPO="${REPO:-${GITHUB_REPOSITORY:-}}"
PROMPT_FILE="${PROMPT_FILE:-${RUNNER_TEMP:-/tmp}/claude-prompt.md}"

# Prefer an injected payload, fall back to gh. This is the same seam
# classify-agent, classify-turns and check-attempt-cap already carry -- it lets a
# caller that has already read the issue (or read it from a forge gh does not
# speak) hand the result straight in. See scripts/lib/forge.sh and #253.
if [[ -n "${ISSUE_JSON:-}" ]]; then
  issue_json="$ISSUE_JSON"
else
  # shellcheck disable=SC2054  # the commas belong to gh's --json field list,
  # which is one argument; they are not array element separators.
  gh_args=(issue view "$ISSUE_NUMBER" --json title,body,comments)
  [[ -n "$REPO" ]] && gh_args+=(--repo "$REPO")
  issue_json="$(gh "${gh_args[@]}")"
fi

title="$(printf '%s' "$issue_json" | jq -r '.title // ""')"
body="$(printf '%s' "$issue_json" | jq -r '.body // ""')"

# Comments the agent should not see. Anchored at the start of the comment so a
# human quoting one of these phrases mid-discussion is not silently dropped.
#   ## ai-implement run     — a prior run's metrics report
#   ## ai-implement parked  — the attempt-cap notice
#   ## ai-implement paused  — the pipeline-pause notice
#   🔒 / 🔓 Enrichment lock — /enrich's mutual-exclusion bookkeeping
#   Review held / Auto-*    — post-auto-review-block.sh refusals
#   **Review did not run**  — post-runner-block.sh toolchain blocks
DROP_RE='^(## ai-implement (run|parked|paused)|🔒|🔓|Review held|Auto-merge held|Auto-review held|\*\*Review did not run\*\*)'

# Who may put instructions into the prompt (#468). agent-workflow is public, so
# anyone can comment on an ai-implement issue, and the heading below tells the
# agent a comment "governs". On GitHub only OWNER / MEMBER / COLLABORATOR
# comments pass. CONTRIBUTOR merely means "has a merged commit". A comment with
# no authorAssociation fails closed: a gh schema change must cost comments, not
# security. Azure DevOps comments carry no association (forge.sh normalises
# them to {body}) and need project membership to post, so they are not filtered.
#
# The check is association-only, by decision B1 in
# docs/ai-notes/specs/2026-12-19-agent-secret-and-comment-hardening-design.md:
# an account that must be trusted gets collaborator access on the consumer repo.
# There is deliberately no trusted-logins allowlist -- that would be a new
# public workflow_call input on v2, and the CI overlay forbids hardcoding the
# names. The cost is that a trusted account commenting as CONTRIBUTOR is
# dropped, which the counter below is there to make visible.
filter_authors=true
[[ "${PROMPT_FORGE:-github}" == "azdo" ]] && filter_authors=false

# Pattern first, author second. The order does not change which comments
# survive -- the two are independent selects -- but it is what makes the counter
# meaningful. Counted the other way round it tallies the pipeline's own chatter,
# which DROP_RE removes anyway, so a nonzero count becomes the normal case and
# buries the one thing it exists to report: a human comment was withheld.
#
# The empty-body select belongs here, ahead of the counter, for the same reason.
# A comment with no body carries no instruction and would never have reached the
# prompt, so withholding it costs the run nothing -- counting it would inflate a
# number whose whole meaning is "something the agent needed was withheld".
human_comments="$(printf '%s' "$issue_json" | jq -c --arg re "$DROP_RE" '
    (.comments // [])
    | map(select((.body // "") != ""))
    | map(select((.body | test($re)) | not))
  ')"
trusted_comments="$(printf '%s' "$human_comments" | jq -c --argjson filter "$filter_authors" '
    if $filter
    then map(select(.authorAssociation | IN("OWNER", "MEMBER", "COLLABORATOR")))
    else . end
  ')"
dropped_untrusted=$(( $(jq 'length' <<<"$human_comments") - $(jq 'length' <<<"$trusted_comments") ))

# Every surviving comment already has a non-empty body: the select above is
# what the counter is measured against, so it cannot be repeated here.
comments="$(printf '%s' "$trusted_comments" | jq -r 'map(.body) | join("\n\n---\n\n")')"

# --- GitHub closing text: which branch, which PR ------------------------------
# #835: the Claude sandbox masks .git/config, so `push -u` pushes and then errors
# on the upstream write; an agent that chases that error burns turns. Every
# variant therefore names the plain push form and this rule.
# shellcheck disable=SC2016  # the backticks are Markdown for the agent, not expansions
{
new_branch_text() {
  printf 'Implement the change on a new branch and open a DRAFT pull request.\n'
  closes_text
  printf '\n'
  printf 'Push with `git push origin HEAD:<branch>` and pass `--head <branch>`\n'
  printf 'to `gh pr create`. git config may be read-only in this sandbox, so do\n'
  read_only_config_text
}

# run_branch_text — HEAD is on a branch created for this run, no PR yet.
run_branch_text() {
  printf 'You are on branch `%s`, created for this run. Commit there,\n' "$AGENT_BRANCH"
  printf 'do not create another branch, and open a DRAFT pull request.\n'
  closes_text
  printf '\n'
  printf 'Push with `git push origin HEAD:%s` and pass\n' "$AGENT_BRANCH"
  printf '`--head %s` to `gh pr create`.\n' "$AGENT_BRANCH"
  never_default_text
  printf 'git config may be read-only in this sandbox, so do\n'
  read_only_config_text
}

# open_pr_text — HEAD is on the head branch of the issue's open draft PR.
open_pr_text() {
  printf 'You are on branch `%s`, the head of the open draft pull request #%s\n' \
    "$AGENT_BRANCH" "$AGENT_PR_NUMBER"
  printf 'for this issue. Look at what is already done there and continue: commit to\n'
  printf 'this branch. Do NOT open a new pull request, even where a comment above\n'
  printf 'asks for one -- update the description of #%s instead, and keep its\n' "$AGENT_PR_NUMBER"
  printf '"Closes #%s" line: the pipeline finds the PR by that exact phrase.\n' "$ISSUE_NUMBER"
  printf '\n'
  printf 'Push with `git push origin HEAD:%s`.\n' "$AGENT_BRANCH"
  never_default_text
  printf 'git config may be read-only in this sandbox, so do\n'
  read_only_config_text
}

never_default_text() {
  if [[ -n "${DEFAULT_BRANCH:-}" ]]; then
    printf 'Never push to the default branch `%s`.\n' "$DEFAULT_BRANCH"
  else
    printf 'Never push to the default branch.\n'
  fi
}

read_only_config_text() {
  printf 'not use `git push -u`, `git branch --set-upstream-to`, `git remote add`\n'
  printf 'or `git config`.\n'
}
}

closes_text() {
  printf 'The PR body MUST include "Closes #%s" on its own line so the\n' "$ISSUE_NUMBER"
  printf 'pipeline can link the PR back to this issue (find-pipeline-pr.sh\n'
  printf 'searches for that exact phrase).\n'
}

github_branch_text() {
  if [[ -z "${AGENT_BRANCH:-}" ]]; then
    new_branch_text
  elif [[ -n "${AGENT_PR_NUMBER:-}" ]]; then
    open_pr_text
  else
    run_branch_text
  fi
}

{
  printf '# Issue #%s\n\n# %s\n\n%s\n\n' "$ISSUE_NUMBER" "$title" "$body"

  if [[ -n "$comments" ]]; then
    # Framed as instructions rather than as a thread transcript: the contract
    # lives here, and it is binding, not commentary.
    printf -- '---\n\n## Issue comments — read these as part of the task\n\n'
    printf 'These were added after the issue was written. Where one of them\n'
    printf 'states how the work must be carried out, it governs.\n\n'
    printf '%s\n\n' "$comments"
  fi

  printf -- '---\n\n'
  printf 'Read CLAUDE.md and follow the house rules.\n'

  # #775: run 47140222910 started its test suite in the background, ended its
  # turn to wait for it, and lost the rest of the plan. Every forge runs the
  # agent headless, so this is not forge-specific.
  cat <<'RULE'

You run unattended: there is no next turn. When you stop replying, the session
ends and every unfinished task is lost. So:
- Never background a command (`run_in_background`, a trailing `&`, `nohup`) and
  never end your turn to wait for one.
- Run long test suites in the foreground. Set the Bash tool's `timeout`
  explicitly, up to its maximum, and split a suite that needs longer.
- Finish every plan task before your final message.

RULE

  # The closing instructions are forge-specific. On GitHub the agent opens its
  # own PR and the "Closes #N" phrase is what find-pipeline-pr.sh keys on. On
  # Azure DevOps neither applies: gh cannot reach that forge, there is no
  # Closes-# convention, and implement-azdo.sh opens the PR itself through the
  # adapter -- so telling the agent to open one would either fail or produce a
  # second, unlinked PR.
  if [[ "${PROMPT_FORGE:-github}" == "azdo" && "${PROMPT_PUSH:-1}" == 0 ]]; then
    # Pipeline mode: the agent works behind the user boundary (#591), in a
    # workspace seeded from a bundle. There is no remote there, so an
    # instruction to push would send it looking for a credential it must not
    # have; the driver collects its commits and pushes them itself.
    printf 'Implement the change on a NEW BRANCH and commit your work there.\n'
    printf 'Do NOT push, and do NOT open a pull request: this workspace has no\n'
    printf 'remote. The caller collects your commits, pushes them, and opens the\n'
    printf 'PR linked to work item #%s. There is no "Closes #N" convention on\n' "$ISSUE_NUMBER"
    printf 'this forge, so do not add one.\n'
  elif [[ "${PROMPT_FORGE:-github}" == "azdo" ]]; then
    printf 'Implement the change on a NEW BRANCH. Commit your work and push the\n'
    printf 'branch. Do NOT open a pull request yourself -- the caller opens it and\n'
    printf 'links it to work item #%s. There is no "Closes #N" convention on this\n' "$ISSUE_NUMBER"
    printf 'forge, so do not add one.\n'
  else
    github_branch_text

    # #1020: these names are in .git/info/exclude (exclude-sandbox-placeholders.sh),
    # so `git add -A` skips a real new file there without a word. The list is
    # duplicated here; tests/run-build-agent-prompt-tests.sh pins the two together.
    cat <<'EOF'

`git add -A` skips these paths when they are new, because the sandbox leaves
empty placeholder files there: `.bash_profile`, `.bashrc`, `.gitconfig`,
`.gitmodules`, `.mcp.json`, `.profile`, `.ripgreprc`, `.zprofile`, `.zshrc`,
`.claude/settings.json`, `.claude/settings.local.json`. Plain files named
`.claude`, `.claude/agents`, `.claude/commands`, `.idea`, `.vscode` or
`scripts` are skipped too; real directories of those names are not.
When the task creates one of these files, write it with your file-editing
tool, not from the shell, and then stage it by name in a separate command:
`git add -f <path>`. Never do this for an empty file you did not write.
If git refuses the file, name it in the PR body as missing.
EOF

    # #974. The App token minted at job start lives one hour; an agent step may
    # run longer (claude-timeout-minutes allows 100 min). Past the expiry push
    # and gh fail, and the agent goes hunting for a credential elsewhere --
    # ~/.git-credentials, ~/.config/gh, the environment. That reaches outside
    # the work dir, the external_directory ask is rejected (#525), and the run
    # ends as error_agent_cut_off — a class that buys three full-length
    # redispatches, each one blind to the cause and each one having to finish
    # inside the same one-hour token lifetime that just ran out.
    #
    # #1026: after the agent, the pipeline mints a fresh token and pushes the
    # commits the agent could not push (push-agent-commits.sh), then opens or
    # updates the draft PR with it. So on an auth error the agent keeps working
    # and committing locally and stops pushing; a run that finishes after the
    # expiry is a success.
    #
    # Only a task that cannot be finished without gh or a push still stops.
    # Stopping cleanly is not enough on its own: a run that ends without an
    # error reads as a success everywhere downstream, so the gate would look up
    # the half-finished draft PR and feed it to review and auto-merge. Hence the
    # marker on the first line of the closing message -- detect-token-expiry.sh
    # turns that line back into a failed run (class token_expired, retried once
    # against a freshly minted token). The literal is duplicated in that script;
    # tests/run-build-agent-prompt-tests.sh pins the two together.
    printf '\n'
    printf 'If git push or gh fails with an authentication error (HTTP 401,\n'
    printf '"Bad credentials", "could not read Username"), the pipeline token has\n'
    printf 'expired. Then do NOT look for other credentials (no reading of\n'
    # shellcheck disable=SC2088  # prose for the agent, not a path to expand:
    # the literal "~/.git-credentials" is what it must not go reading.
    printf '~/.git-credentials, ~/.config/gh, or the environment for tokens), and\n'
    printf 'make no further git push or gh calls. Instead,\n'
    printf 'keep working and commit each finished task locally.\n'
    printf 'After you finish, the pipeline pushes your commits with a fresh token\n'
    printf 'and opens or updates the draft PR.\n'
    printf '\n'
    printf 'Only if the task cannot be finished without gh or a push, end the run\n'
    printf 'with a closing message whose FIRST line is exactly:\n'
    printf '\n'
    printf 'PIPELINE-TOKEN-EXPIRED\n'
    printf '\n'
    printf 'Then name the failed command and its error. The pipeline reads that\n'
    printf 'first line to tell this stop apart from a finished run; without it the\n'
    printf 'run counts as a success and its unfinished branch is reviewed as\n'
    printf 'finished work.\n'
  fi

  # Azure DevOps only, and both branches of it: the driver builds the PR
  # description from this run's closing message (#821), which is the only
  # agent-authored text that crosses the user boundary. On GitHub the agent
  # writes the PR body itself, so there is nothing to ask for here.
  if [[ "${PROMPT_FORGE:-github}" == "azdo" ]]; then
    printf '\n'
    printf 'End the run with a closing message under the headings "## Summary",\n'
    printf '"## Changes" and "## Testing". That message becomes the PR description,\n'
    printf 'so it is what a reviewer reads first. Keep it under 3500 characters:\n'
    printf 'anything beyond that is cut off.\n'
  fi
} > "$PROMPT_FILE"

# Enrichment marker, read by /ai-stats. Derived from the body alone: a plan
# quoted in a comment is not an enriched issue.
#
# This MUST be a here-string, never `printf '%s' "$body" | grep -q`. With a
# pipe, grep exits the moment it matches while printf is still writing the
# rest of a large body; printf dies of SIGPIPE (141) and `pipefail` hands that
# to the `if`, so a genuinely enriched issue reports has-plan=false. Bodies
# past the 64KB pipe buffer lose the race nearly every time -- #532 saw 25/25
# on a 57KB body, which is why run reports said "Plan: none" for issues that
# clearly had one. classify-turns.sh was fixed the same way in #280.
has_plan=false
if grep -qi '^## Implementation Plan' <<< "$body"; then
  has_plan=true
fi

printf 'prompt written to %s (%s bytes, has-plan=%s, dropped-untrusted=%s)\n' \
  "$PROMPT_FILE" "$(wc -c < "$PROMPT_FILE" | tr -d ' ')" "$has_plan" "$dropped_untrusted"

# A withheld comment is #393 coming back: the implementation contract IS a
# comment, so on a consumer where the account that posts it is trusted but not
# yet a collaborator (the B1 -> (c) grant, which nothing here can verify), the
# run loses the contract. Buried in a summary line that is one of hundreds in a
# step log, that failure is invisible until the budget is gone. An annotation
# surfaces on the run itself, where it is actionable.
if (( dropped_untrusted > 0 )); then
  printf '::warning::%s issue comment(s) withheld from the agent prompt: author is not OWNER, MEMBER or COLLABORATOR (#468). If one was the implementation contract, grant that account collaborator access on this repo.\n' \
    "$dropped_untrusted"
fi

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  {
    printf 'prompt-file=%s\n' "$PROMPT_FILE"
    printf 'has-plan=%s\n' "$has_plan"
    printf 'dropped-untrusted=%s\n' "$dropped_untrusted"
  } >> "$GITHUB_OUTPUT"
fi
