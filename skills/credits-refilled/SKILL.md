---
name: credits-refilled
description: Use when the user says OpenRouter credits were topped up ("credits aufgeladen", "Guthaben wieder da", "OpenRouter refilled, continue") or asks to get everything moving again after an out-of-credits pause. Verifies the balance, resumes paused agent-workflow pipelines, and, after confirmation, tells the herdr sessions that stopped because of the credits to continue.
---

# Credits refilled: get everything moving again

When OpenRouter credits run out, agent-workflow pauses the pipeline per repo: one open
alarm issue labelled `pipeline-paused`, and the stopped issues labelled `ai:paused`.
Interactive Claude sessions run on the subscription, so they don't stop by themselves.
But some of them stop to wait for the pipeline and tell the user so. This skill undoes
both. Scripts live in `~/.claude/skills/credits-refilled/scripts/`.

## 1. Balance

`scripts/balance.sh` prints `{"account_left", "key_limit", "key_remaining"}`. The key
comes from Passbolt (`OpenRouter API Key 'OpenCode'`) and is never printed. If the
account is still near 0, or the key's `key_remaining` is 0, stop. Say what is missing:
credits at <https://openrouter.ai/settings/credits>, or the key limit at
<https://openrouter.ai/settings/keys>.

## 2. Resume the pipelines

Find open alarms across the user's repos:

```bash
gh search issues --owner freaxnx01 --label pipeline-paused --state open --json repository,number,title
```

For each repo, run agent-workflow's resume script, first dry, then for real. Prefix
`gh`/`git` with `direnv exec <repo dir>` so the PAT is used; there is no fallback auth.

```bash
REPO=<owner/repo> DRY_RUN=1 ~/repos/github/freaxnx01/public/agent-workflow/scripts/pipeline-resume.sh
REPO=<owner/repo>           ~/repos/github/freaxnx01/public/agent-workflow/scripts/pipeline-resume.sh
```

It closes the alarm first, then re-dispatches every `ai:paused` issue as a fresh
attempt. Invoking this skill is the go-ahead for that. Report what was re-dispatched,
and warn if the script reports the repo variable `AGENT_PAUSED`: it can't clear that.

No open alarm is normal: someone may have resumed already. Go on with step 3 anyway.

## 3. Wake the waiting sessions (with confirmation)

```bash
python3 -I ~/.claude/skills/credits-refilled/scripts/waiting_panes.py <alarm numbers…>
```

Pass the alarm numbers from step 2, plus alarms closed in the last two days
(`--state closed`, check `closedAt`). It lists idle/done claude panes whose last 60
lines mention OpenRouter, Guthaben, credits, a pause, or one of those issue numbers,
with the matching line and any unsent draft.

- Show the list (pane, session, matching line). Ask in an interview, multi-select,
  which panes to prompt. **Never prompt without that answer.** A blanket "continue"
  to every idle session would restart work that was waiting on the user, not on credits.
- Skip panes with a draft and report them: a prompt would be glued onto the user's text.
- Prompt each confirmed pane once:
  `herdr agent prompt <pane> "OpenRouter-Guthaben wurde aufgeladen, die Pipeline läuft wieder (<repo>#<alarm> geschlossen). Mach dort weiter, wo Du wegen des Guthabens angehalten hast."`
  If a session had asked how to proceed with options, name the option it is now free
  to take instead (e.g. "lass #862 wieder über die Pipeline laufen").

## 4. Report

Balance, alarms closed and issues re-dispatched per repo, sessions prompted, and what
was skipped and why.

If you run into blockers, find a solution and update this skill for the future.
