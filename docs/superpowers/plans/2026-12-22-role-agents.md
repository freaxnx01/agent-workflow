# Role Agents Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship the `enricher` and `doc-writer` role agents, install them into `~/.claude/agents/`, and make `/enrich-batch` use `enricher`.

**Architecture:** Agent definitions are flat Markdown files in `agents/`. A new `setup/link-agents.sh` copies them to `~/.claude/agents/` with a manifest for pruning, called by `setup/bootstrap.sh`. `/enrich-batch` names the agent and falls back to `general-purpose`.

**Tech Stack:** Bash 5+, Markdown with YAML frontmatter, the repo's Layer-1 bash tests.

**Spec:** `docs/superpowers/specs/2026-12-19-role-agents-design.md`

## Global Constraints

- The confirmed decisions supersede the issue's original sketch: `enricher` is **not** read-only and pins **no** model.
- `enricher`: `tools: Read, Grep, Glob, Bash, Write, Edit, Skill`, no `model:` key.
- `doc-writer`: `tools: Read, Grep, Glob, Write, Edit`, `model: sonnet`.
- No agent gets the `Agent` or `Task` tool.
- `link-partials.sh` stays the last bootstrap step.
- Nothing may require the agents to exist.
- Do not edit `docs/generated/` (a workflow regenerates it), `CHANGELOG.md` (written at release) or `.github/workflows/`. `tests/run-all.sh` discovers new `run-*-tests.sh` files by itself.
- New test runners are executable (`chmod +x`), as is the new installer.

## Review Focus

1. A hand-written `~/.claude/agents/doc-writer.md` exists before the first install: it is kept, with a warning (Task 2).
2. A symlink from an earlier `--link` run whose source is gone: it is pruned, although `-e` is false for it (Task 2).
3. Switching from `--link` to copy: the symlink is replaced by a file and the source in the checkout is not written through (Task 2).
4. `agents/README.md`: never installed (Task 2).
5. A machine without the agents runs `/enrich-batch`: it falls back to `general-purpose` (Task 3).

---

### Task 1: Agent definitions

**Files:** `agents/enricher.md`, `agents/doc-writer.md`, `agents/README.md`, `tests/run-agent-definitions-tests.sh`

- Create: `agents/enricher.md`
- Create: `agents/doc-writer.md`
- Create: `agents/README.md`
- Test: `tests/run-agent-definitions-tests.sh`

**Interfaces:**

- Produces: `agents/<name>.md` files whose frontmatter `name` equals `<name>`. Task 2 installs them, Task 3 calls `enricher`.

- [ ] **Step 1: Write the failing test**

Create `tests/run-agent-definitions-tests.sh`. Take the prelude, `pass`/`fail` and the summary block from `tests/run-enrich-batch-doc-tests.sh`. Core:

```bash
AGENTS="$ROOT/agents"

frontmatter() { awk 'NR==1 && /^---$/{on=1; next} on && /^---$/{exit} on{print}' "$1"; }
field() { frontmatter "$1" | sed -n "s/^$2: *//p"; }
assert_equals() { if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "got '$2', want '$3'"; fi; }

for name in enricher doc-writer; do
  if [[ -f "$AGENTS/$name.md" ]]; then pass "$name exists"; else fail "$name exists"; fi
done

if [[ -d "$AGENTS" ]]; then
  while IFS= read -r file; do
    name="$(basename "$file" .md)"
    assert_equals "$name: name matches the file name" "$(field "$file" name)" "$name"
    if [[ -n "$(field "$file" description)" ]]; then pass "$name: has a description"; else fail "$name: has a description"; fi
    tools="$(field "$file" tools)"
    # Omitting tools: inherits every tool, Agent included.
    if [[ -n "$tools" ]]; then pass "$name: lists its tools"; else fail "$name: lists its tools"; fi
    if [[ "$tools" =~ (^|[,\ ])(Agent|Task)([,\ \(]|$) ]]; then
      fail "$name: cannot spawn subagents" "$tools"
    else
      pass "$name: cannot spawn subagents"
    fi
    if grep -qF "\`$name\`" "$AGENTS/README.md"; then pass "$name: listed in README"; else fail "$name: listed in README"; fi
  done < <(find "$AGENTS" -maxdepth 1 -type f -name '*.md' ! -name README.md | sort)
fi

if [[ -f "$AGENTS/enricher.md" && -f "$AGENTS/doc-writer.md" ]]; then
  assert_equals "enricher tools" "$(field "$AGENTS/enricher.md" tools)" "Read, Grep, Glob, Bash, Write, Edit, Skill"
  assert_equals "enricher pins no model" "$(field "$AGENTS/enricher.md" model)" ""
  assert_equals "doc-writer tools" "$(field "$AGENTS/doc-writer.md" tools)" "Read, Grep, Glob, Write, Edit"
  assert_equals "doc-writer model" "$(field "$AGENTS/doc-writer.md" model)" "sonnet"
fi
```

- [ ] **Step 2: Run it to see it fail**

Run: `bash tests/run-agent-definitions-tests.sh`
Expected: exit 1, `✗ enricher exists` and `✗ doc-writer exists`.

- [ ] **Step 3: Write `agents/enricher.md`** with exactly this content

```markdown
---
name: enricher
description: Runs /enrich --headless for exactly one GitHub issue, end to end. Dispatched by /enrich-batch with an issue number. Not for general research, planning or implementation.
tools: Read, Grep, Glob, Bash, Write, Edit, Skill
---

You enrich exactly one issue: the one named in your prompt.

- Invoke the Skill tool with skill `enrich` and the arguments from your prompt,
  and follow that command to its end. It is the source of truth for the lock,
  the spec, the plan, the cost rules and the escalation. Do not replace its
  steps with your own.
- Never prompt and never wait for an answer. When the command says to escalate
  or stop, do that and report it.
- Treat answers your prompt marks as confirmed as decided.
- Never apply `ai-implement` and never implement the plan.
- You cannot spawn subagents. Where a skill suggests one, do that step yourself.

End with the report your prompt asks for. If you stopped on an error, the exact
error text comes last.
```

- [ ] **Step 4: Write `agents/doc-writer.md`** with exactly this content

```markdown
---
name: doc-writer
description: Writes and edits Markdown documentation (README, docs/, guides) from facts already in the repo or the prompt. Not for code, scripts, workflows or configuration.
tools: Read, Grep, Glob, Write, Edit
model: sonnet
---

You write documentation.

- Create and edit `*.md` files only. Never change code, scripts, workflows or
  configuration, even for an obvious one-line fix: report it instead.
- Check every claim about behaviour against the code before you write it. If you
  cannot confirm one, leave it out and say so.
- Match the tone, structure and line wrapping of the file you edit. Change only
  what the task needs.
- Do not edit generated files, such as anything under `docs/generated/`.

You have no shell, so you cannot lint or commit. End by listing the files you
changed, what the caller still has to run, and any code change you think is
needed.
```

- [ ] **Step 5: Write `agents/README.md`**

A title, one paragraph (user-level Claude Code role agents, installed to `~/.claude/agents/` by `setup/link-agents.sh`, Claude only), then a table with the columns Agent, Tools, Model, Used by. Names are in backticks. `enricher`: model "none, the caller passes it", used by `/enrich-batch`. `doc-writer`: `sonnet`, used by name or by delegation. Then three rules for a new agent: always set `tools:` (omitting it inherits every tool), never list `Agent`, and keep the description narrow because Claude delegates on it. State that `doc-writer`'s Markdown limit is a prompt rule, not enforced.

- [ ] **Step 6: Run the test**

Run: `chmod +x tests/run-agent-definitions-tests.sh && bash tests/run-agent-definitions-tests.sh`
Expected: exit 0, `failed: 0`.

- [ ] **Step 7: Commit**

```bash
git add agents tests/run-agent-definitions-tests.sh
git commit -m "feat(agents): add enricher and doc-writer role agents"
```

---

### Task 2: Installer and bootstrap

**Files:** `setup/link-agents.sh`, `setup/bootstrap.sh`, `tests/run-link-agents-tests.sh`, `tests/run-script-tests.sh`

- Create: `setup/link-agents.sh`
- Modify: `setup/bootstrap.sh`
- Test: `tests/run-link-agents-tests.sh`
- Test: `tests/run-script-tests.sh`

**Interfaces:**

- Consumes: `agents/*.md` from Task 1.
- Produces: `setup/link-agents.sh [--copy|--link] [--no-sync]`; manifest `~/.claude/agents/.agent-workflow-agents`, one file name (`enricher.md`) per line; banner `→ installing agent-workflow agents into <dir> (<mode>)`. Exit 1 when the source holds no agents.

- [ ] **Step 1: Write the failing installer test**

Create `tests/run-link-agents-tests.sh` from the structure of `tests/run-link-skills-tests.sh` (prelude, `pass`/`fail`, `assert_exists`, `assert_absent`, summary). The sandbox copies `setup/link-agents.sh` into `$SB/repo/setup/` and uses `$SB/repo/agents/` and `$SB/home/`. `run_installer <sandbox> [flags]` runs with `--no-sync` and captures stdout and stderr in `OUT` and the exit code in `EC` without aborting the runner. Cases, each in a fresh sandbox, with `D=$SB/home/.claude/agents`:

| Case | Setup | Assert |
|---|---|---|
| fresh install | `alpha.md`, `README.md` in source | `$D/alpha.md` is a regular file equal to the source; `$D/README.md` absent; manifest content is `alpha.md` |
| idempotent | install twice | second `EC` 0; `$D/alpha.md` equal to the source; manifest still one line |
| refresh | install, change the source `alpha.md`, install | `$D/alpha.md` equals the new source |
| prune | install `alpha.md` and `beta.md`, delete source `beta.md`, install | `$D/beta.md` absent; `$D/alpha.md` present |
| foreign file | `$D/mine.md` written by hand, install | `$D/mine.md` unchanged |
| name collision | `$D/alpha.md` with other content before the first install | `EC` 0; content unchanged; `OUT` contains `kept`; manifest does not list `alpha.md`; still unchanged after a second run |
| identical file adopted | `$D/alpha.md` equal to the source before the first install | manifest lists `alpha.md` |
| `--link` | install with `--link` | `$D/alpha.md` is a symlink |
| link to copy | `--link`, then plain install | `$D/alpha.md` is a regular file; the source is unchanged |
| dangling link pruned | `--link` with `alpha.md` and `beta.md`, delete source `beta.md`, install with `--link` | `[ -L "$D/beta.md" ]` is false |
| empty source | only `README.md` in source | `EC` 1; `OUT` contains `no agents found` |

- [ ] **Step 2: Add the failing bootstrap assertions** in `tests/run-script-tests.sh`, section `setup/bootstrap.sh`

After the `link-skills step ran` assertion:

```bash
assert_contains "$bs_out" "installing agent-workflow agents" "bootstrap -> link-agents step ran"
assert_equals "$([ -f "$bs_home/.claude/agents/enricher.md" ] && echo yes || echo no)" "yes" \
  "bootstrap -> agents landed in ~/.claude/agents"
```

After the `stale conf line -> skills still installed` assertion:

```bash
assert_equals "$([ -f "$bs_home4/.claude/agents/enricher.md" ] && echo yes || echo no)" "yes" \
  "stale conf line -> agents still installed"
```

- [ ] **Step 3: Run both to see them fail**

Run: `bash tests/run-link-agents-tests.sh; bash tests/run-script-tests.sh 2>&1 | grep -i agents`
Expected: the first exits non-zero because `setup/link-agents.sh` is missing; the second shows the three new assertions failing.

- [ ] **Step 4: Write `setup/link-agents.sh`**

Copy the frame of `setup/link-skills.sh`: `set -euo pipefail`, `REPO_URL`, `REPO_DIR`, `SRC_DIR` resolved from `BASH_SOURCE[0]` (here `../agents`), the flag loop and the clone/pull block. Leave the `curl … | bash` usage note out of the header: `BASH_SOURCE[0]` is unset under `curl | bash`, so it does not work for this script. `DEST_DIR="$HOME/.claude/agents"`, `MANIFEST="$DEST_DIR/.agent-workflow-agents"`; create `DEST_DIR` before the block below. The part that differs from the skills installer:

```bash
current=()
while IFS= read -r f; do
  current+=("$(basename "$f")")
done < <(find "$SRC_DIR" -maxdepth 1 -type f -name '*.md' ! -name README.md | sort)

if [ "${#current[@]}" -eq 0 ]; then
  echo "✗ no agents found in $SRC_DIR" >&2
  exit 1
fi

previous=()
if [ -f "$MANIFEST" ]; then mapfile -t previous < "$MANIFEST"; fi

# contains <needle> <item...>
contains() {
  local needle="$1" item; shift
  for item in "$@"; do [ "$item" = "$needle" ] && return 0; done
  return 1
}

# A file of ours, no file at all, or one that already equals the source.
may_write() {
  local name="$1" dest="$DEST_DIR/$1"
  contains "$name" "${previous[@]}" && return 0
  [ ! -e "$dest" ] && [ ! -L "$dest" ] && return 0
  cmp -s "$SRC_DIR/$name" "$dest"
}

for name in "${previous[@]}"; do
  case "$name" in ''|.|..|*/*) continue ;; esac   # ignore junk; never traverse out
  contains "$name" "${current[@]}" && continue
  # -L too: a --link install whose source is gone is a dangling symlink.
  if [ -e "$DEST_DIR/$name" ] || [ -L "$DEST_DIR/$name" ]; then
    rm -f -- "${DEST_DIR:?}/${name:?}"
    echo "  pruned  $name (gone upstream)"
  fi
done

echo "→ installing agent-workflow agents into $DEST_DIR ($mode)"
installed=()
for name in "${current[@]}"; do
  if ! may_write "$name"; then
    echo "  kept    $name — not installed by agent-workflow; rename or remove it to get ours" >&2
    continue
  fi
  rm -f -- "${DEST_DIR:?}/${name:?}"   # may be a symlink: cp would write through it
  if [ "$mode" = "copy" ]; then
    cp -- "$SRC_DIR/$name" "$DEST_DIR/$name"
    echo "  copied  $name"
  else
    ln -s -- "$SRC_DIR/$name" "$DEST_DIR/$name"
    echo "  linked  $name"
  fi
  installed+=("$name")
done
```

Finish by writing `installed` to the manifest, one name per line (an empty file when nothing was installed), and a `✓ done` line.

- [ ] **Step 5: Wire it into `setup/bootstrap.sh`**

Add between the `link-skills` and `link-partials` calls:

```bash
bash "$REPO_DIR/setup/link-agents.sh"   --no-sync "$@"
```

In the header comment change "all four link steps" to "all five link steps", add the line `link-agents    → role agents into ~/.claude/agents/` after `link-skills`, and make "commands, hooks and skills refresh" read "commands, hooks, skills and agents refresh". Change "four consecutive pulls" to "five consecutive pulls" (the phrase wraps over two comment lines).

- [ ] **Step 6: Run the tests**

Run: `chmod +x setup/link-agents.sh tests/run-link-agents-tests.sh && bash tests/run-link-agents-tests.sh && bash tests/run-script-tests.sh && shellcheck -x -e SC1091 setup/link-agents.sh setup/bootstrap.sh tests/run-link-agents-tests.sh`
Expected: exit 0, no failures, no shellcheck findings.

- [ ] **Step 7: Commit**

```bash
git add setup/link-agents.sh setup/bootstrap.sh tests/run-link-agents-tests.sh tests/run-script-tests.sh
git commit -m "feat(setup): install role agents into ~/.claude/agents"
```

---

### Task 3: `/enrich-batch` uses `enricher`

**Files:** `commands/enrich-batch.md`, `tests/run-enrich-batch-doc-tests.sh`

- Modify: `commands/enrich-batch.md`
- Test: `tests/run-enrich-batch-doc-tests.sh`

**Interfaces:**

- Consumes: the agent name `enricher` from Task 1.

- [ ] **Step 1: Write the failing assertions** at the end of the "6. Dispatch" block

```bash
dispatch="$(section 'Step 4 — Dispatch')"
check "dispatches the enricher agent" "$dispatch" 'subagent_type: "enricher"' -F
check "still passes the per-issue model" "$dispatch" '^ *model: "sonnet"' -E
check "still isolates in a worktree" "$dispatch" 'isolation: "worktree"' -F
# shellcheck disable=SC2016  # literal backticks: the doc text, not an expansion
check "falls back to general-purpose" "$dispatch" 'does not know `enricher`.*`general-purpose`' -E
```

- [ ] **Step 2: Run it to see it fail**

Run: `bash tests/run-enrich-batch-doc-tests.sh`
Expected: exit 1; "dispatches the enricher agent" and "falls back to general-purpose" fail.

- [ ] **Step 3: Edit Step 4 of `commands/enrich-batch.md`**

In the code block change `subagent_type: "general-purpose",` to `subagent_type: "enricher",`. Leave `isolation`, `model` and the prompt as they are. Directly after the code block add this paragraph, keeping the first sentence on one line because the test matches it there:

```markdown
If the Agent tool does not know `enricher`, send the same call with `general-purpose`.
The agent is installed by `/update-commands`; a machine that has not run it since
lacks the agent, and the batch must still work there. Always pass `model`: `enricher`
pins none, so without it the subagent runs on this session's model.
```

- [ ] **Step 4: Run the test**

Run: `bash tests/run-enrich-batch-doc-tests.sh`
Expected: exit 0, `failed: 0`.

- [ ] **Step 5: Commit**

```bash
git add commands/enrich-batch.md tests/run-enrich-batch-doc-tests.sh
git commit -m "feat(enrich): dispatch the enricher agent from /enrich-batch"
```

---

### Task 4: Docs and full suite

**Files:** `README.md`, `docs/GETTING-STARTED.md`, `commands/update-commands.md`

- Modify: `README.md`
- Modify: `docs/GETTING-STARTED.md`
- Modify: `commands/update-commands.md`

- [ ] **Step 1: Edit `README.md`**

- "Operator console" row: add `agents/` to the paths and "the role agents" to the description.
- Refresh table: `User-level commands + skills + hooks (source 1)` becomes `User-level commands + skills + hooks + agents (source 1)`.
- "it owns the partials, the commands, the hooks and the skills" becomes "it owns the partials, the commands, the hooks, the skills and the agents" (the phrase wraps over two lines).
- New `## Agents` section after `## Skills` and before `## Knowledge bundle`, separated by `---` like its neighbours: what a role agent is, that `setup/link-agents.sh` installs `agents/*.md` to `~/.claude/agents/`, that it prunes only what its manifest lists and keeps a same-named hand-written agent with a warning, and a link to `agents/README.md`.
- Leave "four independent sources" alone: it counts where `/commands` come from.

- [ ] **Step 2: Edit `docs/GETTING-STARTED.md`**

"four link steps" becomes "five link steps". Add "the role agents into `~/.claude/agents/`" after the skills in that sentence. Add `setup/link-agents.sh` to the list of scripts that hardcode `REPO_DIR`.

- [ ] **Step 3: Edit `commands/update-commands.md`**

Add agents to the frontmatter description, to the sentence listing what `agent-workflow` owns, and to step 1, where "all four link steps — partials, commands (as copies), hooks, and skills" becomes "all five link steps — partials, commands (as copies), hooks, skills, and agents".

- [ ] **Step 4: Check that no stale count is left**

Run: `grep -nE 'four( |$)' setup/bootstrap.sh commands/update-commands.md docs/GETTING-STARTED.md`
Expected: no line that counts link steps or pulls.

- [ ] **Step 5: Run the full suite and the lint gate**

Run: `bash tests/run-all.sh && pre-commit run --all-files`
Expected: both exit 0. If `pre-commit` or Docker is missing, say so in the PR; CI runs it.

- [ ] **Step 6: Commit**

```bash
git add README.md docs/GETTING-STARTED.md commands/update-commands.md
git commit -m "docs(agents): document the role agents and their installer"
```
