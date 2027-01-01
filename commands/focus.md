---
description: Keep to a few active projects — one screen with the main goal, what waits for me and the one next step; park ideas, switch or review projects
argument-hint: "[idea <text> | switch <project> | review]"
---

Help me keep focus across **all** my projects. `/queue` and `/triage` look inside one
repo; this looks across them. What is scarce is my attention, not build capacity.

Arguments: `$ARGUMENTS`

## The focus file

`FOCUS.md` in my private ideas-lab checkout
(`~/repos/github/freaxnx01/private/ideas-lab/FOCUS.md`, or `$FOCUS_FILE` when set). Read it
first, every time. It holds the **active** projects (at most 3: one main, up to two side),
each with its repo, next goal and "good enough when", and the **parked** ones.

- File missing: say so, offer to set it up by asking for the main project, its goal and the
  side projects, and stop.
- It is private. Never copy its text into a public repo, issue or PR; project names that are
  public anyway are fine.
- Change it only after I decided something. Then commit it in ideas-lab
  (`docs(focus): …`) and push.

## Parse the verb

No argument → the overview. `idea`, `switch` and `review` as below. Any other first word:
print these four forms and **stop**.

```text
/focus
/focus idea <text>
/focus switch <project>
/focus review
```

## /focus — the overview

Read-only. Collect, in parallel, for the repos of the active projects:

```bash
gh pr list -R <owner/repo> --state open --json number,title,isDraft,updatedAt,url
gh run list -R <owner/repo> --status in_progress --json name,displayTitle,createdAt
gh issue list -R <owner/repo> --milestone "<goal milestone>" --state open --json number,title,labels
```

and once across everything, to see where the work really went:

```bash
gh search prs --owner <owner> --merged-at ">=<7 days ago>" --limit 1000 --json repository \
  --jq '.[].repository.name' | sort | uniq -c | sort -rn
```

If the `context-usage` skill is installed, its `--json` gives the open Claude sessions.

Then answer on **one screen**, in this order:

1. **Main project**: its goal and how far it is (open of total in the milestone).
2. **Waits for me**: decisions, PRs to look at, tests only I can do. At most 5, oldest first;
   more than that → say how many more.
3. **Running**: pipeline runs and sessions at work, one line each.
4. **Drift**: work of the last 7 days outside the active projects, or a side project that got
   more than the main one. State it plainly, in one or two lines. Nothing drifted → leave it out.
5. **Next step**: exactly **one**, for the main project unless something is blocking. Small
   enough to start now, with the command or link that starts it.

Never a full backlog and never a second "next step". If a source cannot be read, name it
instead of showing the number as zero.

## /focus idea <text>

Park the idea, so it is out of my head and off my desk:

1. Append one line under `## Ideas` in FOCUS.md: `- <date> <text>`. No evaluation, no
   research, no issue, no questions.
2. Commit, push, confirm in one line, and name the next step I was on.

The same applies when I bring up a new project **during** `/focus`: offer to park it, don't
start it.

## /focus switch <project>

Makes a project active, and something else gives way for it:

1. A slot is free → ask only for its goal and "good enough when".
2. All 3 are taken → ask which active project gets parked (interview tool, with a
   recommendation). No fourth project, not even "just for today".
3. For the parked one, write down since when and what it takes to pick it up again. Name its
   open PRs and sessions, so nothing keeps running unnoticed; close nothing yourself.

## /focus review — once a week

1. Show per active project: what was finished this week, and how far its goal is.
2. Ask for each, with a recommendation: **continue**, **park** or **finished**. Goal reached →
   ask for the next goal; don't let a project stay active without one.
3. Parked projects and ideas: list the names only. Propose promoting one only if a slot is free.
4. Old Claude sessions: run the `reclaim-memory` skill if it is installed; it asks before it
   closes anything.
5. Hub with a Featured row (the `featured` skill exists in the games hub repo): say whether the
   active games still match it. Changing it stays that skill's job, with my OK.
6. Set `Last review:` in FOCUS.md.

If the last review is more than 10 days old, the overview says so in one line.

## Rules

- **Never start work from here**: no dispatch, no label, no issue, no code.
- Parked means "not now", never "deleted": close no issue and delete no branch because of it.
- Keep it short. If this command becomes a chore, it has failed.
