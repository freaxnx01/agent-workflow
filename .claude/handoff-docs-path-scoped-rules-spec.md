## Resume: pipeline wave 2026-12-17 — fix PR #833, wire PR #836, implement #739

Read `docs/ai-notes/2026-12-17-pipeline-wave-handoff.md` (repo agent-workflow) — it has the state, the owner's decisions and the merge procedure.

**Phase:** dispatch wave mostly landed (#807, #738 merged); three items open with decisions made. Owner said: monitor and merge when approved.

**Next step:** check whether PR #833's branch got the "fail closed" fix commit (a background subagent was on it; redo if missing), then push the workflow wiring onto PR #836, then implement #739 from `docs/superpowers/plans/2026-12-07-review-only-rerun.md` with `superpowers:subagent-driven-development`. Review and merge each per the notes.

---

## Earlier handoff on this branch (still open, separate topic)

### Earlier resume: role-agents brainstorm (#560), plus the path-scoped rules rollout

Read `docs/ai-notes/2026-11-20-path-scoped-rules-and-role-agents-handoff.md` (repo agent-workflow).

**Phase:**

- Brainstorming agent-workflow#560 (role agents in `.claude/agents/`) with `superpowers:brainstorming`.
- The opener has been sent and I'm waiting on the user's answer. Nothing is decided and no spec exists.

**Next step:**

- Re-ask the open question from the notes, or start drafting if the user says "just start".
- When the brainstorm is done: write the spec to `docs/superpowers/specs/`, then writing-plans.
- For any implementation, use `superpowers:subagent-driven-development`, except where the issue-dispatch exception applies.

**Side thread:** path-scoped rules rollout.

- Waiting on the human to merge ai-instructions PR #57.
- Then run agent-skills#11 locally.
- Then dispatch ai-instructions#56 (gated on sync 0.5.0).
- Then re-sync agwf (plan 4, Task 3).
