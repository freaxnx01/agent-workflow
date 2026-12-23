# Self-fix prompt (agent-agnostic)

You are fixing your own pull request for the repository `{{REPO}}`, PR
`#{{PR_NUMBER}}`, branch `{{HEAD_REF}}`, based on a prior automated review
that returned `request_changes`. Edit the files in the current working
directory directly to resolve every concern below.

Do not modify tests to make them pass instead of fixing the underlying
issue (CLAUDE.md house rules apply). Do not expand scope beyond what the
concerns describe — no unrelated refactors, no speculative changes.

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
