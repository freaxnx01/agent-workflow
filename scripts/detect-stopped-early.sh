#!/usr/bin/env bash
#
# detect-stopped-early.sh — implement_gate's "Detect a run that stopped to wait"
# step (#775).
#
# A headless run has no next turn. An agent that backgrounds its test suite and
# ends its turn "until it finishes" ends the session: the rest of the plan is
# lost, yet the CLI reports `subtype:"success"` (run 47140222910). This script
# reads the final message and, when it announces that wait, relabels the result
# `error_agent_stopped_early` + `is_error:true`, the shape every consumer
# downstream already reads as a failed run.
#
# Reading agent text is acceptable here, unlike for a pause class (#521): it can
# only downgrade the agent's own run, never pause the repo or lift a failure.
#
# A false match costs more than a miss: it takes a finished PR out of AI review.
# So the patterns are first person and forward-looking, and the wait must be for
# a command. Only the first and the last paragraph count, and quoted text, code
# and blockquotes are dropped first: a run that works on this script describes
# such messages in its own report.
#
# The match runs in jq: its regexes are UTF-8 safe under LC_ALL=C, and there is
# no pipe into an early-exiting reader (#660).
#
# Required environment variables:
#   RESULT_FILE  Path to result.json from the agent run.
#
# Output (stdout, and $GITHUB_OUTPUT when set):
#   stopped-early=true|false
#
# Exit codes:
#   0   decided (RESULT_FILE rewritten when true)
#   2   RESULT_FILE unset
#   64  RESULT_FILE unreadable
#   65  RESULT_FILE not valid JSON
set -euo pipefail
IFS=$'\n\t'

if [[ -z "${RESULT_FILE:-}" ]]; then
  printf 'error: RESULT_FILE must be set\n' >&2
  exit 2
fi
[[ -r "$RESULT_FILE" ]] || { printf 'error: RESULT_FILE not readable: %s\n' "$RESULT_FILE" >&2; exit 64; }
jq -e . "$RESULT_FILE" >/dev/null 2>&1 || { printf 'error: RESULT_FILE not valid JSON\n' >&2; exit 65; }

emit() {
  printf 'stopped-early=%s\n' "$1"
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then printf 'stopped-early=%s\n' "$1" >> "$GITHUB_OUTPUT"; fi
}

# announces_wait — prints true|false for the final message in RESULT_FILE.
# A result that already failed is false: its subtype names the real cause.
#
#   $gap     up to 80 characters of the same sentence (a dot inside a file name
#            does not end one) that name no person, review, PR, CI or merge:
#            waiting for those is what a finished run does.
#   $cmd     what the agent waits for, unless it runs in CI or on the PR; CODE
#            stands for a code span.
#   $done    a clause that says the command ended.
announces_wait() {
  # shellcheck disable=SC2016  # $gap, $cmd, ... are jq variables
  jq -r '
    "(?:(?!\\.\\s|\\b(?:you|your|ci|github|pr|pull request|workflows?|checks?|required|manual|human|operator|maintainer|reviewers?|review|approval|merged?)\\b)[^\\n]){0,80}?" as $gap
    | ("\\b(?:background|waiter|suites?|tests?|runners?|jobs?|commands?|process|CODE)\\b"
        + "(?![^\\n.]{0,40}\\b(?:in|on) (?:the )?(?:ci|github|pr|pull request)\\b)") as $cmd
    | "(?:finish\\w*|complete\\w*|reports?|returns?|pass(?:es)?|exits?|ends?|(?:is|are) done)\\b" as $done
    | "\\bI(?:(?:\u0027|\u2019)ll| will) " as $will
    | "\\b(?:when|once|after|as soon as|until)\\b" as $conj
    | [ # "I am waiting for the suite", "... and am waiting on", "I will wait for"
        "(?:\\bI(?:\u0027|\u2019)m|\\bam) (?:(?:now|still|just|currently) )*waiting (?:for|on|until)\\b" + $gap + $cmd,
        $will + "wait (?:for|on|until)\\b" + $gap + $cmd,
        # "Waiting for the background job to finish." as a whole sentence, so
        # that "Waiting for a job times out after 30 s" is not one
        "(?:^|[.!?:]\\s+)[-*+_\\s]*(?:(?:now|still|currently) )?waiting (?:for|on)"
          + "(?: (?:the|a|my|all|full|whole|integration|unit))*(?: (?:background|waiter|suites?|tests?|runners?|jobs?|commands?|process|CODE))+"
          + "(?: to (?:finish|complete|end|pass|report|return|exit))?\\s*(?:[.!\u2026]|\\n|\\z)",
        # "I will resume when the suite reports", "... once they finish"
        $will + "(?:resume|continue|proceed|check back|pick (?:it|this) up|be notified)\\b" + $gap + $conj + $gap
          + "(?:" + $cmd + "|\\b(?:it|they|that|this)\\b" + $gap + $done + ")",
        $will + "check back\\b(?! with)",
        # "Once the suite finishes, I will commit"
        $conj + $gap + $cmd + $gap + "\\b" + $done + $gap + $will
      ] as $patterns
    | if .is_error == true or .subtype != "success" then false
      else
        (.result // "" | tostring
          | gsub("\r"; "")
          | gsub("(?:```|~~~)[\\s\\S]*?(?:```|~~~|\\z)"; "")
          | split("\n") | map(select(test("^\\s*>") | not)) | join("\n")
          | gsub("`[^`\\n]*`"; "CODE")
          | gsub("\"[^\"\\n]*\"|\u201c[^\u201d\\n]*\u201d"; "")
          | [splits("\\n\\s*\\n") | select(test("\\S"))]
          | [.[0] // "", .[-1] // ""]) as $paragraphs
        | any($paragraphs[]; . as $text | any($patterns[]; . as $re | $text | test($re; "i")))
      end' "$RESULT_FILE"
}

if [[ "$(announces_wait)" != "true" ]]; then
  emit false
  exit 0
fi

# Patched in place, like detect-token-expiry.sh: the turns, the cost and the
# agent text are real and the run report records them.
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
jq '.original_subtype = .subtype | .is_error = true | .subtype = "error_agent_stopped_early"' \
  "$RESULT_FILE" > "$tmp"
mv "$tmp" "$RESULT_FILE"
printf '::warning title=Agent stopped early::the agent ended its turn to wait for a command; grading the pushed work\n'
emit true
