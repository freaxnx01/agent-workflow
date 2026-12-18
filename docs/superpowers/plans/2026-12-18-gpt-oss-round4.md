# gpt-oss-120b Round 4 record — Implementation Plan

> **For agentic workers:** docs-only change, no tests to write. Implement task by task,
> run the verification task, commit, push. Steps use checkbox (`- [ ]`) syntax.

**Goal:** `docs/model-comparison.md` records the 2026-07-26 gpt-oss-120b vs minimax-m2.5
head-to-head as Round 4, names the "zero output / no edits" failure mode, and stops
pointing "below" at a section that sits above.

**Architecture:** three edits to one Markdown file. Nothing else changes: the
recommendation rows in `commands/route.md:87`, `docs/model-comparison.md:135` and
`docs/CONSUMER-SETUP.md:546` were already re-pointed away from gpt-oss-120b by #294.

**Tech Stack:** Markdown, linted by `markdownlint-cli2` via pre-commit
(`.pre-commit-config.yaml:73`, config `.markdownlint-cli2.yaml`).

**Spec:** `docs/superpowers/specs/2026-12-18-gpt-oss-round4-design.md`

## Global constraints

- Edit **only** `docs/model-comparison.md`. Do not touch `commands/route.md`,
  `docs/CONSUMER-SETUP.md`, `scripts/classify-task.sh`, `docs/TODO.md` or `CHANGELOG.md`.
- Keep the file's existing heading levels and the `---` separators between Rounds.
- Do not change the Bugfix row (`| Bugfix / small mechanical | ...`). It stays on the repo
  `default-model`.

### Task 1: Add the Round 4 section

**Files:** `docs/model-comparison.md`

- [ ] **Step 1: Insert the section above Round 3**

Insert this block directly **before** the line `## Round 3 — .NET authors endpoint (qwen3.6-27b debut)`,
right after the `---` that follows *How to run a round*:

```markdown
## Round 4 — single-file JS shortcut (gpt-oss-120b stops driving opencode)

**Date:** 2026-07-26 · **Stack:** static site, vanilla JS · **Provenance:** [`freaxnx01/freaxnx01.github.io`](https://github.com/freaxnx01/freaxnx01.github.io) issue #10, workflow runs [30218277684](https://github.com/freaxnx01/freaxnx01.github.io/actions/runs/30218277684) and [30218971014](https://github.com/freaxnx01/freaxnx01.github.io/actions/runs/30218971014) (`opencode-raw-output` artifacts) · agent-workflow #167

**Task:** add a `/` keyboard shortcut in `games/filter.js`.
Single file, explicit acceptance criteria, and a pointer at the existing helpers. This is
the first round that is not a .NET CRUD endpoint. Same issue body and same pipeline for
both models.

| Model | OpenRouter slug | Turns | Output tokens | Cost | Result |
|---|---|---|---|---|---|
| **minimax-m2** | `minimax/minimax-m2.5` | 13 | — | $0.01 | ✅ Correct implementation, draft PR opened, `ai:done` |
| **gpt-oss-120b** | `openai/gpt-oss-120b` | 2 | 0 (no text at all) | $0.0007 | ❌ One `glob **/*`, then `finish_reason: stop`. No edits, no PR. |

### Findings

1. **Not a credit problem.** gpt-oss-120b failed this way **twice**: once under an
   OpenRouter 402 credit ceiling, and once with credits available. Both times it emitted
   zero text tokens.
2. **Agent-loop incompatibility, not a capability gap.** A model that resolves and bills
   but returns no output never got as far as attempting the task. glm-flash's Round 2
   run (resolved the model, printed an intro, no edits, no PR) is a similar no-edit
   outcome, which points at a class of OpenRouter models that don't drive opencode's
   agent loop rather than a one-off.
3. **A regression, cause unknown.** gpt-oss-120b won Round 2 and ran (with defects) in
   Round 3. Nobody checked which of these changed: the opencode version, the model's
   OpenRouter serving, or the prompt shape.
4. **Since then:** the model was retired on fleet data. See
   [Retired models](#retired-models).

---

```

- [ ] **Step 2: Check placement**

Run: `grep -n '^## Round' docs/model-comparison.md`
Expected: `## Round 4` is listed before `## Round 3`, which is before `## Round 2`.

### Task 2: Name the zero-output failure mode and fix the pointer

**Files:** `docs/model-comparison.md`

- [ ] **Step 1: Add the failure-mode bullet**

In *Key findings* item 3 (**OpenCode requires tool-use.**), insert a new bullet directly
after the line `     \`ai:done\`) — e.g. \`codestral\`.` and before
`   - Always verify tool support before adding a model to the roster.`:

```markdown
   - Resolves the model and bills, then stops with zero output and no edits → an
     agent-loop incompatibility, not a capability gap — e.g. `gpt-oss-120b` in Round 4.
     Cheap models seem prone to it, and a model that once passed can start doing it, so
     one benchmark pass is not enough to keep a model on the roster.
```

- [ ] **Step 2: Fix the pointer in the CRUD row**

In the *Selection policy (derived)* table, change

```markdown
`model:gpt-oss-120b` won Round 2 but is **retired** — see the fleet note below
```

to

```markdown
`model:gpt-oss-120b` won Round 2 but is **retired** — see [Retired models](#retired-models) above
```

Leave the rest of the row unchanged.

### Task 3: Verify

**Files:** none (verification only)

- [ ] **Step 1: Lint**

Run: `pre-commit run markdownlint-cli2 --files docs/model-comparison.md`
(and `pre-commit run typos --files docs/model-comparison.md`)
Expected: both `Passed`. If pre-commit is missing, `just lint` gives install instructions.

- [ ] **Step 2: Scope check**

Run: `git diff --stat origin/main`
Expected: only `docs/model-comparison.md` changed.

- [ ] **Step 3: Content check**

Run: `grep -n 'fleet note below\|retired-models\|agent-loop incompatibility' docs/model-comparison.md`
Expected: no `fleet note below`. At least two `#retired-models` links (Round 4 and the
CRUD row). `agent-loop incompatibility` appears in both Round 4 and Key findings.

- [ ] **Step 4: Commit**

```bash
git add docs/model-comparison.md
git commit -m "docs(models): record gpt-oss-120b zero-output failure as Round 4" -m "Closes #167"
```
