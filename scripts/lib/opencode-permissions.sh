#!/usr/bin/env bash
#
# opencode-permissions.sh — the opencode `permission` block a headless
# pipeline run needs (#525).
#
# opencode resolves some tool calls to the permission action `ask`. There is
# nobody to answer one in a pipeline run: the ask counts as rejected, opencode
# raises PermissionRejectedError, that sets `blocked`, and the session ends —
# two turns and six seconds into a run, with no PR. So every action a run can
# reach must be `allow` or `deny` before the run starts.
#
# `deny` is safe to use: in opencode 1.15.13 only PermissionRejectedError and
# QuestionRejectedError set `blocked`. A denied call comes back to the model as
# a tool error and the run continues.
#
# The keys are explicit, never a catch-all `{"*": "allow"}`: the user config is
# merged LAST and the rules are evaluated `findLast`, so a catch-all would also
# flip opencode's own `question` / `plan_*` / `repo_*` denies and defeat the
# `.env` protection below.
#
# Why each one:
#   doom_loop          allow — opencode treats chunked reads of one large file
#                      as a repeated identical call (game-rhyflitzer#249). Those
#                      reads are legitimate; a real loop is still bounded by the
#                      agent's wall-clock cap (#567, error_agent_timeout).
#   external_directory allow — the agent writes helpers to $RUNNER_TEMP and
#                      /tmp and has to read them back (game-rhyflitzer#226).
#                      opencode's default `"*": "allow"` leaves `bash`
#                      unrestricted anyway, so this is no containment boundary:
#                      runner containment is ADR-020's job (gate-runner-labels).
#   read *.env         deny — an allow would send the repo's secrets to the
#                      provider. Deny keeps opencode's intent and, unlike its
#                      default `ask`, does not end the run.
#   read *.env.example allow — it also matches `*.env.*`, so it must come LAST:
#                      the last matching rule wins.
#   question           deny — a rejected question raises QuestionRejectedError,
#                      which ends a headless run exactly as an ask does. The
#                      build agent sets this to `allow` in 1.15.13, so the
#                      pipeline has to override it.
#
# Sourced, not executed. Only defines a function; does not touch shell options.
# Exposes:
#   opencode_headless_permissions_json   prints the block as one line of JSON
#                                        (no arguments, no environment)

opencode_headless_permissions_json() {
  # jq -n with literal keys, so the key order above is the key order emitted —
  # `*.env.example` after `*.env.*` is load-bearing.
  jq -nc '{
    doom_loop: "allow",
    external_directory: "allow",
    read: {"*.env": "deny", "*.env.*": "deny", "*.env.example": "allow"},
    question: "deny"
  }'
}
