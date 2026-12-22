# Token-expiry marker: fences, trailing punctuation, retry comment (#1023)

**Status:** approved (quick mode, headless `/enrich`)

## Problem

`scripts/detect-token-expiry.sh` turns the agent's `PIPELINE-TOKEN-EXPIRED` stop
into a failed run. It reads the first non-blank line of the closing message only.

1. A marker inside a fenced code block, or followed by `.` or `,`, is missed. The
   run then counts as a success and a half-finished draft goes to review.
2. `` `PIPELINE-TOKEN-EXPIRED`: new marker… `` matches, though it is prose. Nobody
   has decided whether that is wanted.
3. The `token_expired` comment in `scripts/lib/retry-policy.sh` says the retry
   escalates the agent. On the GitHub path it does not.

## Goal and non-goals

Goal: accept the missed forms, pin the open case, correct the comment.

Non-goals: a change to the prompt, to retry behaviour, to the attempt cap, or to
the Azure DevOps driver, which does not run this detector.

## Approaches

1. **Extend the line choice and the trailer pattern (chosen).** Two small edits
   that keep the first-line anchor.
2. Search the whole message for the marker. Rejected: a run that edits this repo
   mentions the marker later in its text and would be failed.
3. Strip all markdown before matching. Rejected: much more code for the same cases.

## Design

**Fence.** If the first non-blank line is only an opening fence (three or more
backticks or tildes, optionally with a language tag of `a-z0-9`), the next
non-blank line is checked instead. One fence line is skipped, never more. The tag is
lowercase only, so a line such as `` ```PIPELINE-TOKEN-EXPIRED `` stays the marker
line it is today.

**Punctuation.** `.` or `,` is accepted after the marker, then optional closing
emphasis, then a space or the end of the line. So `**PIPELINE-TOKEN-EXPIRED.**`
matches and `PIPELINE-TOKEN-EXPIRED.md` does not.

**Backticked marker followed by prose: accepted.** It has the same syntax as a real
stop (`` `PIPELINE-TOKEN-EXPIRED`: git push failed ``). Telling them apart means
judging the prose. A miss sends unfinished work to review; a false match costs one
retry, booked as a non-start.

**Retry comment.** Two counters exist. `retry_policy` gets `inputs.attempt`, which
goes up on each redispatch, so a second expiry stops. `classify-agent.sh` gets the
attempt from `check-attempt-cap.sh`, which leaves out `token_expired` reports, so
the expiry does not escalate the agent. An earlier real attempt still does.

## Testing

Cases in `tests/run-token-expiry-tests.sh`, which builds its result files inline.
Existing cases stay unchanged. The comment change has no test of its own;
`tests/run-retry-policy-tests.sh` must still pass.
