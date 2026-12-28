# Self-fix prompt (agent-agnostic)

You are fixing your own pull request for the repository `{{REPO}}`, PR
`#{{PR_NUMBER}}`, branch `{{HEAD_REF}}`, based on a prior automated review
that returned `request_changes`. Edit the files in the current working
directory directly to resolve the concerns below, within these limits:

- Work that implements a plan task or an acceptance criterion listed under
  "Required plan work" is in scope by definition.
  Never revert or delete it to satisfy a concern. When a concern calls such
  work out of scope, leave the work as it is and quote the task or criterion in
  your final message.
- A `low` concern on its own never justifies deleting or reverting
  implementation.
- Do not modify tests to make them pass instead of fixing the underlying issue
  (CLAUDE.md house rules apply).
- Do not expand scope beyond what the concerns describe: no unrelated refactors,
  no speculative changes.

The calling script compares the changed files before and after your fix. A fix
that removes every change to a file named by a plan task is not pushed.

## Required plan work

{{PLAN_SCOPE}}

## Concerns to resolve

{{CONCERNS}}

`git add -A` skips these paths when they are new, because the sandbox leaves
empty placeholder files there: `.bash_profile`, `.bashrc`, `.gitconfig`,
`.gitmodules`, `.mcp.json`, `.profile`, `.ripgreprc`, `.zprofile`, `.zshrc`,
`.claude/settings.json`, `.claude/settings.local.json`, and plain files named
`.claude`, `.claude/agents`, `.claude/commands`, `.idea`, `.vscode` or
`scripts`. When a concern needs you to create one of them, write it with your
file-editing tool and stage it with `git add -f <path>`; the calling script
commits what is staged. Never do this for an empty file you did not write.

When done, stop. Do not commit or push — the calling script handles that.
