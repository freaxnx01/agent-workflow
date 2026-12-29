#!/usr/bin/env bash
#
# autopilot-eligible.sh — sourced, not executed.
#   repo_eligible <owner/repo> <gate>
#
# Returns 0 if the repo may be auto-laned, 1 otherwise, and writes a one-line
# reason to stdout either way — the driver logs it verbatim, so the reason is
# the whole diagnostic.
#
# Three conditions, all required:
#   1. The consumer's .github/workflows/agent.yml declares
#      `ai-review-ai-merge: true`.
#   2. The <gate> workflow (passed in — named by the host's autopilot.conf,
#      not read from the consumer repo) exists, has at least one COMPLETED run
#      on the default branch, has at least one COMPLETED run for a
#      `pull_request`, and the default branch requires at least one status
#      check — through classic branch protection or, when there is no classic
#      rule at all, through an active ruleset (#512).
#   3. The agent.yml forwards the pipeline App secrets (either via `secrets:
#      inherit` or explicit PIPELINE_APP_ID and PIPELINE_APP_PRIVATE_KEY), and
#      a `pipeline-author-allowlist` exists naming an App bot (not just the
#      default `github-actions[bot]` or `app/github-actions`). Without this,
#      the PR is authored by github-actions[bot], and its required checks sit at
#      `action_required`, making gate 5 unreachable unattended (#508).
#
# Note: The agent.yml checks (conditions 1 and 3) are gate 1. Condition 2 and
# the driver-enforced repo allowlist (from autopilot.conf) are gates 2 and 4.
# This script checks conditions 1–3; the driver enforces the allowlist in
# scripts/autopilot.sh (condition 4, an outer gate that cannot be flipped from
# inside a consumer repo). The gate is named by the operator in autopilot.conf
# via the allowlist — see scripts/lib/autopilot-config.sh. The gate input
# cannot live in the consumer's agent.yml: the reusable workflow does not
# declare that input, and workflow_call hard-fails on an undeclared one.
#
# Condition 2 is #263: no auto-merge on a gate that has never run. The gate is
# named by the operator rather than this script guessing which workflow is
# "the tests" — a heuristic guarding auto-merge means a workflow rename
# silently changes eligibility.
#
# #381 strengthened it: "has completed a run" was satisfied by a
# workflow_dispatch-only workflow in a repo with no branch protection at all.
# The gate must now also have completed a run for a pull_request, and the
# default branch must require at least one status check.
#
# NOT checked: that the named gate IS one of those required checks.
# `required_status_checks.contexts` holds job/check names while the gate is a
# filename, and mapping one to the other means matching a recent run's job
# names — which breaks on a rename, on a multi-job workflow, and when no recent
# run exists. See docs/AUTOPILOT.md.
#
# Query-only. Requires: gh (authenticated), jq.
set -euo pipefail
IFS=$'\n\t'

# Number of DISTINCT status-check contexts the rulesets covering <branch>
# require. Prints the count and returns 0; returns 1, printing nothing, when the
# call fails — every failure here is "unreadable", never "absent" (#512): the
# endpoint is documented as answering 200 with [] when no rule applies, so a
# non-zero exit is an outage or a scope problem, not an answer.
#
# Rules in "evaluate" or "disabled" rulesets are not returned, so no filtering
# on enforcement is needed. Contexts are deduplicated: two rulesets both
# requiring `ci` are still one required check.
ruleset_required_check_count() {
  local repo="$1" branch="$2" rules_json
  rules_json="$(gh api "repos/$repo/rules/branches/$branch" 2>/dev/null)" || return 1
  printf '%s' "$rules_json" | jq -r '
    [.[]? | select(.type == "required_status_checks")
          | .parameters.required_status_checks[]?.context] | unique | length'
}

# Check if the agent.yml forwards the pipeline App secrets.
# Returns 0 if `secrets: inherit` is present, or both PIPELINE_APP_ID and
# PIPELINE_APP_PRIVATE_KEY are explicitly forwarded. Returns 1 otherwise.
# Prints nothing either way.
agent_yml_forwards_app_secrets() {
  local yaml="$1"
  if grep -E '^[[:space:]]*secrets:[[:space:]]*inherit[[:space:]]*(#|$)' <<< "$yaml" >/dev/null; then
    return 0
  fi
  local has_id has_key
  # shellcheck disable=SC2016  # $ is literal in the grep pattern
  has_id="$(grep -c '^[[:space:]]*PIPELINE_APP_ID:[[:space:]]*\${{[[:space:]]*secrets\.[A-Za-z0-9_]*[[:space:]]*}}' <<< "$yaml" || true)"
  # shellcheck disable=SC2016  # $ is literal in the grep pattern
  has_key="$(grep -c '^[[:space:]]*PIPELINE_APP_PRIVATE_KEY:[[:space:]]*\${{[[:space:]]*secrets\.[A-Za-z0-9_]*[[:space:]]*}}' <<< "$yaml" || true)"
  if (( has_id > 0 && has_key > 0 )); then
    return 0
  fi
  return 1
}

# Check if the agent.yml has a pipeline-author-allowlist naming an App bot.
# Returns 0 if the allowlist exists and contains at least one entry that is
# neither `github-actions[bot]` nor `app/github-actions`. Returns 1 otherwise.
# Prints nothing either way.
agent_yml_allowlists_app_bot() {
  local yaml="$1"
  local line
  local in_block=0 key_indent

  while IFS= read -r line; do
    if [[ "$line" =~ ^[[:space:]]*pipeline-author-allowlist: ]]; then
      key_indent=$(echo "$line" | sed -n 's/^\( *\).*/\1/p' | wc -c)
      key_indent=$((key_indent - 1))

      # Check if there's an inline value
      local value="${line#*pipeline-author-allowlist:}"

      # Remove leading/trailing whitespace
      value="${value#"${value%%[![:space:]]*}"}"  # Remove leading whitespace
      value="${value%"${value##*[![:space:]]}"}"  # Remove trailing whitespace

      # If value is empty, | or >, it's a block scalar
      if [[ -z "$value" ]] || [[ "$value" =~ ^[\|\>] ]]; then
        in_block=1
      else
        # Inline value: strip quotes and check each entry
        value="${value//\'/}"
        value="${value//\"/}"
        value="${value%%#*}"  # Remove comments
        value="${value%"${value##*[![:space:]]}"}"  # Remove trailing whitespace

        # Split on whitespace and check each entry
        local entry
        while read -r entry; do
          if [[ -n "$entry" ]] && [[ "$entry" != "github-actions[bot]" ]] && [[ "$entry" != "app/github-actions" ]]; then
            return 0
          fi
        done <<< "$(echo "$value" | tr -s '[:space:]' '\n')"
        return 1
      fi
    elif (( in_block )); then
      # Check if this line is indented more than the key
      local line_indent
      line_indent=$(echo "$line" | sed -n 's/^\( *\).*/\1/p' | wc -c)
      line_indent=$((line_indent - 1))

      # If we hit a non-indented line, stop
      if (( line_indent <= key_indent )) && [[ -n "${line//[[:space:]]/}" ]]; then
        return 1
      fi

      # Process indented lines
      if (( line_indent > key_indent )); then
        local entry="${line//[[:space:]]/}"
        entry="${entry%%#*}"  # Remove comments

        if [[ -n "$entry" ]] && [[ "$entry" != "github-actions[bot]" ]] && [[ "$entry" != "app/github-actions" ]]; then
          return 0
        fi
      fi
    fi
  done <<< "$yaml"

  return 1
}

repo_eligible() {
  local repo="$1" gate="$2" yaml default_branch runs runs_json
  local pr_runs pr_runs_json prot_json contexts
  local agent_yml_err runs_err pr_runs_err prot_err
  agent_yml_err="$(mktemp)"
  # shellcheck disable=SC2064  # expand agent_yml_err now, on function return
  trap "rm -f '$agent_yml_err'" RETURN

  # A failed `gh api` here is ambiguous by exit code alone: a genuine 404
  # (the repo really has no agent.yml) and a `gh` outage or auth failure both
  # exit non-zero. Reading only stdout and treating empty as "missing" (as
  # this used to) reports an outage as "no agent.yml" — indistinguishable
  # from a real absence in the log, and misleading to whoever reads it at
  # 3am. Check stderr for the 404 signature to tell the two apart.
  if ! yaml="$(gh api -H 'Accept: application/vnd.github.raw' \
            "repos/$repo/contents/.github/workflows/agent.yml" 2>"$agent_yml_err")"; then
    if grep -qiE 'HTTP 404|Not Found' "$agent_yml_err"; then
      printf 'no .github/workflows/agent.yml\n'
      return 1
    fi
    printf 'eligibility check failed (could not read agent.yml)\n'
    return 1
  fi
  if [[ -z "$yaml" ]]; then
    printf 'no .github/workflows/agent.yml\n'
    return 1
  fi

  if ! grep -Eq '^[[:space:]]*ai-review-ai-merge:[[:space:]]*true[[:space:]]*$' <<< "$yaml"; then
    printf 'agent.yml does not set ai-review-ai-merge: true\n'
    return 1
  fi

  if ! agent_yml_forwards_app_secrets "$yaml"; then
    printf 'no pipeline App — checks cannot run unattended (agent.yml does not forward PIPELINE_APP_ID and PIPELINE_APP_PRIVATE_KEY)\n'
    return 1
  fi

  if ! agent_yml_allowlists_app_bot "$yaml"; then
    printf 'no pipeline App — checks cannot run unattended (agent.yml has no pipeline-author-allowlist naming the App bot)\n'
    return 1
  fi

  # gh --jq is not applied by the test mock (it serves the whole fixture
  # regardless of --jq), so extract scalars with an explicit jq pipe instead
  # of the --jq flag — behaves identically against the real gh.
  default_branch="$(gh api "repos/$repo" 2>/dev/null | jq -r '.default_branch')" || default_branch=''
  if [[ -z "$default_branch" || "$default_branch" == "null" ]]; then
    printf 'could not read the default branch\n'
    return 1
  fi

  # Errors are read the same way as the agent.yml check above: an exit code
  # alone cannot separate a genuine 404 from a `gh` outage, and reporting an
  # outage as "gate not found" sends an operator hunting for a workflow that
  # exists. Capture stderr and look for the 404 signature (#381).
  runs_err="$(mktemp)"
  # shellcheck disable=SC2064  # expand runs_err now, on function return
  trap "rm -f '$agent_yml_err' '$runs_err'" RETURN

  if ! runs_json="$(gh api \
        "repos/$repo/actions/workflows/$gate/runs?branch=$default_branch&status=completed&per_page=1" \
        2>"$runs_err")"; then
    if grep -qiE 'HTTP 404|Not Found' "$runs_err"; then
      printf 'test gate %s not found\n' "$gate"
      return 1
    fi
    printf 'eligibility check failed (gate runs)\n'
    return 1
  fi
  runs="$(printf '%s' "$runs_json" | jq -r '.total_count')"
  if [[ -z "$runs" || "$runs" == "null" ]]; then
    printf 'test gate %s not found\n' "$gate"
    return 1
  fi
  if (( runs == 0 )); then
    printf 'test gate %s has never completed a run on %s\n' "$gate" "$default_branch"
    return 1
  fi

  # #381: "has completed a run" is not "gates anything". A workflow_dispatch-only
  # workflow satisfies the check above while gating nothing — observed on
  # agent-action-sandbox, whose gate declared itself "Not part of the agent
  # pipeline". Ask for evidence instead: has this workflow ever completed a run
  # for a pull_request?
  #
  # NO branch= filter here. Pull-request runs happen on feature branches, so
  # filtering on the default branch returns zero for every repo and refuses all
  # of them.
  pr_runs_err="$(mktemp)"
  # shellcheck disable=SC2064  # expand pr_runs_err now, on function return
  trap "rm -f '$agent_yml_err' '$runs_err' '$pr_runs_err'" RETURN

  if ! pr_runs_json="$(gh api \
        "repos/$repo/actions/workflows/$gate/runs?event=pull_request&status=completed&per_page=1" \
        2>"$pr_runs_err")"; then
    # Same absent-vs-unreadable split as the two neighbouring calls. The query
    # above already proved the workflow exists, so a 404 here means it was
    # deleted in between — rare, but it is a missing gate, not a failed check.
    if grep -qiE 'HTTP 404|Not Found' "$pr_runs_err"; then
      printf 'test gate %s not found\n' "$gate"
      return 1
    fi
    printf 'eligibility check failed (gate pull-request runs)\n'
    return 1
  fi
  pr_runs="$(printf '%s' "$pr_runs_json" | jq -r '.total_count')"
  if [[ -z "$pr_runs" || "$pr_runs" == "null" || "$pr_runs" == 0 ]]; then
    printf 'test gate %s has never run on a pull request\n' "$gate"
    return 1
  fi

  # #381: and the branch must actually require a check. Without this the lane
  # would merge into a branch nothing blocks.
  #
  # This endpoint 404s when there is no CLASSIC protection rule — which covers
  # a bare branch, a branch protected only by a ruleset (#512), and a token
  # without scope to read protection. So a 404 is not an answer on its own:
  # fall back to the rulesets endpoint before refusing. A non-404 failure is an
  # outage and refuses without asking the fallback.
  prot_err="$(mktemp)"
  # shellcheck disable=SC2064  # expand prot_err now, on function return
  trap "rm -f '$agent_yml_err' '$runs_err' '$pr_runs_err' '$prot_err'" RETURN

  if ! prot_json="$(gh api "repos/$repo/branches/$default_branch/protection" \
        2>"$prot_err")"; then
    if grep -qiE 'HTTP 404|Not Found' "$prot_err"; then
      local ruleset_contexts
      if ! ruleset_contexts="$(ruleset_required_check_count "$repo" "$default_branch")"; then
        printf 'eligibility check failed (rulesets)\n'
        return 1
      fi
      if [[ -z "$ruleset_contexts" || "$ruleset_contexts" == "null" ]] \
         || (( ruleset_contexts == 0 )); then
        printf 'no branch protection or ruleset requiring status checks on %s (or the token cannot read classic protection)\n' \
          "$default_branch"
        return 1
      fi
      printf 'eligible (gate %s ran on a pull request; %s requires %s check(s) via ruleset)\n' \
        "$gate" "$default_branch" "$ruleset_contexts"
      return 0
    fi
    printf 'eligibility check failed (protection)\n'
    return 1
  fi
  contexts="$(printf '%s' "$prot_json" \
    | jq -r '(.required_status_checks.contexts // []) | length')"
  if [[ -z "$contexts" || "$contexts" == "null" ]] || (( contexts == 0 )); then
    printf '%s has no required status checks\n' "$default_branch"
    return 1
  fi

  printf 'eligible (gate %s ran on a pull request; %s requires %s check(s))\n' \
    "$gate" "$default_branch" "$contexts"
  return 0
}
