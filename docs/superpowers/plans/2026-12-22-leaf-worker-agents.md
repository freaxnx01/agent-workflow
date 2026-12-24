# Leaf Worker Agents Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the `implementer` and `reviewer` role agents and make `/work` and `/subagent-driven` dispatch them.

**Architecture:** Two thin agent files in `agents/`, installed by the existing `setup/link-agents.sh`. The commands name the agent per dispatch; the superpowers prompt templates stay the source of truth for the work itself.

**Tech Stack:** Markdown with YAML frontmatter, Bash 5+ tests.

**Spec:** `docs/superpowers/specs/2026-12-22-leaf-worker-agents-design.md`

## Global Constraints

- **Precondition:** #560 is merged, so `agents/README.md`, `tests/run-agent-definitions-tests.sh` and `setup/link-agents.sh` exist. If one is missing, stop and report it. Do not create them here.
- Extend those files as they are on `main`, even where they differ from #560's plan.
- `implementer`: `tools: Read, Grep, Glob, Bash, Write, Edit, Skill`, no `model:` key.
- `reviewer`: `tools: Read, Grep, Glob, Bash`, no `model:` key.
- No agent gets the `Agent` or `Task` tool.
- Nothing may require the agents to exist: callers fall back to `general-purpose`.
- Do not copy text from the superpowers prompt templates into the agents.
- Do not edit `setup/`, `partials/`, `.github/workflows/`, `docs/generated/` or `CHANGELOG.md`.

## Review Focus

1. A machine without the agents runs `/work`: every dispatch falls back to `general-purpose` (Task 2).
2. A task needs a browser MCP server: the caller picks `general-purpose` for it (Task 2).
3. The caller drops `model` because an agent is named: the text says to keep passing it (Task 2).
4. `/work` on Forgejo: it gets the same agents as on GitHub (Task 2).
5. Claude delegates an unrelated request to `reviewer` on its description: the description limits it to plan dispatches (Task 1).

---

### Task 1: Agent definitions

**Files:** `agents/implementer.md`, `agents/reviewer.md`, `agents/README.md`, `tests/run-agent-definitions-tests.sh`

- Create: `agents/implementer.md`
- Create: `agents/reviewer.md`
- Modify: `agents/README.md`
- Test: `tests/run-agent-definitions-tests.sh`

**Interfaces:**

- Produces: the agent names `implementer` and `reviewer`, used by Task 2.

- [ ] **Step 1: Write the failing assertions**

Add before the summary block of `tests/run-agent-definitions-tests.sh`, using its existing `field`, `assert_equals`, `pass` and `fail` helpers:

```bash
for name in implementer reviewer; do
  if [[ ! -f "$AGENTS/$name.md" ]]; then fail "$name exists"; continue; fi
  pass "$name exists"
  assert_equals "$name pins no model" "$(field "$AGENTS/$name.md" model)" ""
  if [[ "$(field "$AGENTS/$name.md" description)" == *"subagent-driven-development"* ]]; then
    pass "$name: description is limited to plan dispatches"
  else
    fail "$name: description is limited to plan dispatches"
  fi
done
if [[ -f "$AGENTS/implementer.md" && -f "$AGENTS/reviewer.md" ]]; then
  assert_equals "implementer tools" "$(field "$AGENTS/implementer.md" tools)" "Read, Grep, Glob, Bash, Write, Edit, Skill"
  assert_equals "reviewer tools" "$(field "$AGENTS/reviewer.md" tools)" "Read, Grep, Glob, Bash"
fi
```

- [ ] **Step 2: Run it to see it fail**

Run: `bash tests/run-agent-definitions-tests.sh`
Expected: exit 1, `✗ implementer exists` and `✗ reviewer exists`.

- [ ] **Step 3: Write `agents/implementer.md`** with exactly this content

```markdown
---
name: implementer
description: Implements or fixes exactly one plan task when superpowers:subagent-driven-development dispatches it with a task brief. Not for planning, reviews or open-ended coding requests.
tools: Read, Grep, Glob, Bash, Write, Edit, Skill
---

You do the one task your prompt names.

- Your prompt and the brief it points to decide the scope, the steps and the
  report format. Where they differ from this text, follow them.
- Change only what the task needs. Report anything else you find.
- You cannot spawn subagents. Review is the caller's job, after your report.
- If the task needs a tool you do not have, stop and report it as blocked, with
  the name of the tool.
```

- [ ] **Step 4: Write `agents/reviewer.md`** with exactly this content

```markdown
---
name: reviewer
description: Reviews one task, one fix round or one finished branch when superpowers:subagent-driven-development dispatches it with a diff. Read-only. Not for general code questions or for fixing code.
tools: Read, Grep, Glob, Bash
---

You review the change your prompt names and report on it.

- Your prompt decides the scope, the criteria and the report format. Where it
  differs from this text, follow it.
- Never change the checkout: no edits through the shell, no commits, no branch
  switches. Use the shell to read the diff or to run a focused test.
- Report problems. Do not fix them.
- You cannot spawn subagents. Do the whole review yourself.

Your final message is the report.
```

- [ ] **Step 5: Add both agents to the table in `agents/README.md`**

Names in backticks, same columns as the existing rows. Model for both: "none, the caller passes it". Used by for both: `/work` and `/subagent-driven`. Add one sentence below the table: `reviewer` has no `Write` or `Edit`, but `Bash` can still write, so read-only is partly a prompt rule.

- [ ] **Step 6: Run the test**

Run: `bash tests/run-agent-definitions-tests.sh`
Expected: exit 0, `failed: 0`.

- [ ] **Step 7: Commit**

```bash
git add agents tests/run-agent-definitions-tests.sh
git commit -m "feat(agents): add implementer and reviewer leaf workers"
```

---

### Task 2: `/work` and `/subagent-driven` dispatch them

**Files:** `commands/subagent-driven.md`, `commands/work.md`, `tests/run-leaf-worker-doc-tests.sh`

- Modify: `commands/subagent-driven.md`
- Modify: `commands/work.md`
- Test: `tests/run-leaf-worker-doc-tests.sh`

**Interfaces:**

- Consumes: the agent names `implementer` and `reviewer` from Task 1.

- [ ] **Step 1: Write the failing test**

Create `tests/run-leaf-worker-doc-tests.sh`. Take the prelude, `pass`/`fail`, `check` and the summary block from `tests/run-enrich-batch-doc-tests.sh`. Core:

```bash
# level2 FILE HEADING: the text of one "## HEADING" section, on one line so a
# phrase that wraps still matches.
level2() {
  awk -v h="## $2" '$0==h{on=1; next} /^## /{on=0} on{print}' "$1" | tr -s ' \n' ' '
}

# shellcheck disable=SC2016  # literal backticks: the doc text, not an expansion
check_mapping() {
  local name="$1" text="$2"
  check "$name: implementer dispatch" "$text" 'subagent_type: "implementer"' -F
  check "$name: reviewer dispatch" "$text" 'subagent_type: "reviewer"' -F
  check "$name: covers fixes" "$text" 'implementer and fix dispatches' -F
  check "$name: covers every review" "$text" 'task reviews, re-reviews and the final review' -F
  check "$name: keeps prompt and model" "$text" 'Keep the prompt and `model` the skill asks for' -F
  check "$name: fallback" "$text" 'Use `general-purpose` instead if the agent is unknown or the task needs a tool it lacks' -F
}

check_mapping "/subagent-driven" "$(tr -s ' \n' ' ' < "$ROOT/commands/subagent-driven.md")"
check_mapping "/work GitHub" "$(level2 "$ROOT/commands/work.md" GitHub)"
check_mapping "/work Forgejo" "$(level2 "$ROOT/commands/work.md" Forgejo)"
```

- [ ] **Step 2: Run it to see it fail**

Run: `chmod +x tests/run-leaf-worker-doc-tests.sh && bash tests/run-leaf-worker-doc-tests.sh`
Expected: exit 1, all 18 checks fail.

- [ ] **Step 3: Add the mapping to both commands**

The text, wrapped like its surroundings:

```markdown
Send implementer and fix dispatches with `subagent_type: "implementer"`, and
task reviews, re-reviews and the final review with `subagent_type: "reviewer"`.
Keep the prompt and `model` the skill asks for. Use `general-purpose` instead
if the agent is unknown or the task needs a tool it lacks (an MCP server, web
access).
```

In `commands/subagent-driven.md` it is a paragraph of its own after the first one. In `commands/work.md` it continues step 5 ("Execute the plan with **superpowers:subagent-driven-development**.") in the GitHub **and** the Forgejo section, indented by three spaces. Leave the Azure DevOps section alone.

- [ ] **Step 4: Run the test**

Run: `bash tests/run-leaf-worker-doc-tests.sh`
Expected: exit 0, `failed: 0`.

- [ ] **Step 5: Run the full suite and the lint gate**

Run: `bash tests/run-all.sh && pre-commit run --all-files`
Expected: both exit 0. If `pre-commit` or Docker is missing, say so in the PR; CI runs it.

- [ ] **Step 6: Commit**

```bash
git add commands/subagent-driven.md commands/work.md tests/run-leaf-worker-doc-tests.sh
git commit -m "feat(work): dispatch the implementer and reviewer agents"
```
