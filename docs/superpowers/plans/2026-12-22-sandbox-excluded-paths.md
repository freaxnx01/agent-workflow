# Sandbox-excluded paths Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A new file on a sandbox-excluded path is staged on purpose or reported, and every file the sweep hides shows up in the run log.

**Architecture:** The exclude list stays as it is. Both agent prompts name it, the sweep logs to stderr, and the tests read the names from the exclude file the script really writes, so prompt, docs and script cannot drift apart. Three leftovers from the #1024 review ride along.

**Tech Stack:** Bash 5, git, Python 3 with PyYAML (existing test helper), Layer-1 bash tests.

**Spec:** `docs/superpowers/specs/2026-12-22-sandbox-excluded-paths-design.md`

## Global Constraints

- Do not edit anything under `.github/workflows/`.
- Do not change `PLACEHOLDER_FILES`, `PLACEHOLDER_DIRS` or the sweep's match rule.
- Existing assertions stay unmodified and green.
- Scripts and tests stay clean under `shellcheck -x -e SC1091`.
- Log line, exact: `sandbox placeholder excluded from git: <path>`, on stderr, path printed with `%q`.

## Review Focus

Each line is pinned by a test below.

- The log line must not land in `.git/info/exclude`: stdout of `swept_patterns` is written there (Task 2).
- A file name with a newline must not start a `::command::` line in the log (Task 2).
- A writable empty file such as `.gitkeep` is neither excluded nor logged (Task 2).
- A real file that the fix agent staged with `git add -f` reaches the fix commit (Task 1).
- Probe and setup swapped, both still before the Claude step (Task 3).

---

### Task 1: Name the excluded paths in both agent prompts

**Files:** `scripts/build-agent-prompt.sh`, `scripts/lib/self-fix-prompt.md`, `tests/run-build-agent-prompt-tests.sh`, `tests/run-sandbox-placeholder-tests.sh`

**Interfaces:**

- Consumes: `scripts/exclude-sandbox-placeholders.sh <repo-dir>`, which writes one `/<name>` line per excluded name to `.git/info/exclude`.
- Produces: nothing other tasks use.

- [ ] **Step 1: Write the failing prompt tests.** In `tests/run-build-agent-prompt-tests.sh`, insert before `section "auth failure — stop, do not hunt for credentials (#974)"`:

```bash
section "sandbox-excluded paths need git add -f (#1020)"

# The names come from the exclude file the script really writes, so a name added
# there and not here fails.
xrepo="$tmp/exclude-names"
git init --quiet "$xrepo"
bash "$HERE/../scripts/exclude-sandbox-placeholders.sh" "$xrepo" >/dev/null 2>&1
mapfile -t hidden < <(sed -n 's#^/##p' "$xrepo/.git/info/exclude")
assert_equals "$(( ${#hidden[@]} >= 17 ))" "1" "the exclude file yields the hidden names"

fix_prompt="$(cat "$HERE/../scripts/lib/self-fix-prompt.md")"
for name in "${hidden[@]}"; do
  assert_contains "$p"          "\`$name\`" "implement prompt names $name"
  assert_contains "$fix_prompt" "\`$name\`" "self-fix prompt names $name"
done
assert_contains "$p"          "git add -f <path>"     "implement prompt gives the staging command"
assert_contains "$fix_prompt" "git add -f <path>"     "self-fix prompt gives the staging command"
assert_contains "$p"          "not from the shell"    "implement prompt says not to write these from the shell"
assert_contains "$p"          "name it in the PR body" "implement prompt says to report a refused file"
```

- [ ] **Step 2: Run it and see it fail.**

Run: `bash tests/run-build-agent-prompt-tests.sh`
Expected: FAIL on the new `prompt names …` and `staging command` assertions, everything older passes.

- [ ] **Step 3: Add the paragraph to `scripts/build-agent-prompt.sh`.** Insert it in the GitHub `else` branch, directly after the `{ … }` block that ends with ``or `git config`.`` and before the `# #974.` comment. The heredoc body and its `EOF` start at column 0:

```bash
    # #1020: these names are in .git/info/exclude (exclude-sandbox-placeholders.sh),
    # so `git add -A` skips a real new file there without a word. The list is
    # duplicated here; tests/run-build-agent-prompt-tests.sh pins the two together.
    cat <<'EOF'

`git add -A` skips these paths when they are new, because the sandbox leaves
empty placeholder files there: `.bash_profile`, `.bashrc`, `.gitconfig`,
`.gitmodules`, `.mcp.json`, `.profile`, `.ripgreprc`, `.zprofile`, `.zshrc`,
`.claude/settings.json`, `.claude/settings.local.json`. Plain files named
`.claude`, `.claude/agents`, `.claude/commands`, `.idea`, `.vscode` or
`scripts` are skipped too; real directories of those names are not.
When the task creates one of these files, write it with your file-editing
tool, not from the shell, and then stage it by name in a separate command:
`git add -f <path>`. Never do this for an empty file you did not write.
If git refuses the file, name it in the PR body as missing.
EOF
```

- [ ] **Step 4: Add the short rule to `scripts/lib/self-fix-prompt.md`,** as a new paragraph between the `{{CONCERNS}}` line and `When done, stop.`:

```markdown
`git add -A` skips these paths when they are new, because the sandbox leaves
empty placeholder files there: `.bash_profile`, `.bashrc`, `.gitconfig`,
`.gitmodules`, `.mcp.json`, `.profile`, `.ripgreprc`, `.zprofile`, `.zshrc`,
`.claude/settings.json`, `.claude/settings.local.json`, and plain files named
`.claude`, `.claude/agents`, `.claude/commands`, `.idea`, `.vscode` or
`scripts`. When a concern needs you to create one of them, write it with your
file-editing tool and stage it with `git add -f <path>`; the calling script
commits what is staged. Never do this for an empty file you did not write.
```

- [ ] **Step 5: Pin that a force-staged file reaches the fix commit.** In `tests/run-sandbox-placeholder-tests.sh`, insert before `printf 'self-fix — placeholders alone are no change\n'`. This passes right away: it guards the behaviour the self-fix prompt relies on.

```bash
printf 'self-fix — a file staged with git add -f is committed\n'
R3F="$T/selffix-force"; git init --quiet -b main "$R3F"
git -C "$R3F" config user.email t@e.com; git -C "$R3F" config user.name t
printf 'hello\n' > "$R3F/file.txt"; git -C "$R3F" add -A; git -C "$R3F" commit --quiet -m init
{
  printf '#!%s\nset -euo pipefail\n' "$BASH"
  printf 'printf "{}\\n" > .mcp.json\ngit add -f .mcp.json\n'
} > "$T/agent-force"
chmod +x "$T/agent-force"
out="$(WORK_DIR="$R3F" SKIP_CLONE=1 SKIP_PUSH=1 REPO=o/r HEAD_REF=fix ITERATION=1 \
       FIX_AGENT_CMD="$T/agent-force" bash "$SELF_FIX_PR" 99 "$CONCERNS" 2>&1)" || true
assert_equals "$(git -C "$R3F" show --name-only --format= HEAD)" ".mcp.json" \
  "the fix commit holds the force-staged .mcp.json"
```

- [ ] **Step 6: Run both suites.**

Run: `bash tests/run-build-agent-prompt-tests.sh && bash tests/run-sandbox-placeholder-tests.sh`
Expected: both end with `0 failed`.

- [ ] **Step 7: Commit.**

```bash
git add scripts/build-agent-prompt.sh scripts/lib/self-fix-prompt.md tests/run-build-agent-prompt-tests.sh tests/run-sandbox-placeholder-tests.sh
git commit -m "fix(sandbox): tell the agent which new files need git add -f (#1020)"
```

### Task 2: Log every swept path and complete CONSUMER-SETUP

**Files:** `scripts/exclude-sandbox-placeholders.sh`, `docs/CONSUMER-SETUP.md`, `tests/run-sandbox-placeholder-tests.sh`

**Interfaces:**

- Consumes: nothing from other tasks.
- Produces: the log line from Global Constraints, on stderr.

- [ ] **Step 1: Write the failing tests.** In `tests/run-sandbox-placeholder-tests.sh`, insert before `printf 'exclude script — not a git repo\n'`:

```bash
printf 'exclude script — every swept path is logged\n'
R7="$T/log"; make_repo "$R7"
mkdir -p "$R7/pkg"
placeholder "$R7/pkg/ro.py"
placeholder "$R7/with"$'\n'"::error::newline"
: > "$R7/.gitkeep"
log="$(bash "$EXCLUDE" "$R7" 2>&1 >/dev/null)"
assert_line "$log" "sandbox placeholder excluded from git: pkg/ro.py" "a swept path is logged on stderr"
assert_equals "$(grep -c '^::' <<< "$log" || true)" "0" "a newline in a name starts no workflow command"
assert_equals "$(grep -c 'gitkeep' <<< "$log" || true)" "0" "a writable empty file is not logged"
excluded="$(cat "$R7/.git/info/exclude")"
assert_line "$excluded" "/pkg/ro.py" "the swept path is in the exclude file"
assert_equals "$(grep -c 'sandbox placeholder' <<< "$excluded" || true)" "0" "no log text in the exclude file"

printf 'docs — CONSUMER-SETUP item 8 lists every excluded path\n'
git init --quiet "$T/names"
bash "$EXCLUDE" "$T/names" >/dev/null 2>&1
item8="$(awk '/^8\. /{p=1} /^## /{p=0} p' "$ROOT/docs/CONSUMER-SETUP.md")"
while IFS= read -r name; do
  # shellcheck disable=SC2015  # the || branch is the intended failure report, not an if/else
  [[ "$item8" == *"\`$name\`"* ]] && pass "item 8 lists $name" || fail "item 8 lists $name"
done < <(sed -n 's#^/##p' "$T/names/.git/info/exclude")
```

- [ ] **Step 2: Run it and see it fail.**

Run: `bash tests/run-sandbox-placeholder-tests.sh`
Expected: FAIL on `a swept path is logged on stderr` and on several `item 8 lists …` lines, among them `.claude/settings.json`.

- [ ] **Step 3: Log in `swept_patterns`.** In `scripts/exclude-sandbox-placeholders.sh`, add directly before `printf '/%s\n' "$path"`:

```bash
    # stderr: stdout is the pattern list and goes into the exclude file.
    printf 'sandbox placeholder excluded from git: %q\n' "$path" >&2
```

In the file header, extend layer 2 with: `Each path it excludes is logged to stderr, so a real file dropped this way shows in the run log (#1020).`

- [ ] **Step 4: Complete item 8 in `docs/CONSUMER-SETUP.md`.** Replace the text from `bubblewrap also leaves empty read-only placeholder files` to the end of the item with (keep the 3-space indent):

```markdown
   bubblewrap also leaves empty read-only placeholder files in the checkout.
   `scripts/exclude-sandbox-placeholders.sh` lists them in `.git/info/exclude`,
   so no `git add` stages them:
   - files: `.bash_profile`, `.bashrc`, `.gitconfig`, `.gitmodules`, `.mcp.json`,
     `.profile`, `.ripgreprc`, `.zprofile`, `.zshrc`, `.claude/settings.json`,
     `.claude/settings.local.json`
   - only as a plain file, a real directory of that name is staged normally:
     `.claude`, `.claude/agents`, `.claude/commands`, `.idea`, `.vscode`, `scripts`
   - any other untracked, empty file without a write bit. Each one is printed to the
     run log as `sandbox placeholder excluded from git: <path>`.

   Trade-off: a genuinely new, untracked file on one of these paths is hidden from
   `git add -A` as well. The agent prompt says so and tells the agent to stage it by
   name with `git add -f`. A tracked file is never affected.
```

- [ ] **Step 5: Run it and see it pass.**

Run: `bash tests/run-sandbox-placeholder-tests.sh`
Expected: `0 failed`.

- [ ] **Step 6: Commit.**

```bash
git add scripts/exclude-sandbox-placeholders.sh docs/CONSUMER-SETUP.md tests/run-sandbox-placeholder-tests.sh
git commit -m "fix(sandbox): log every path the placeholder sweep excludes (#1020)"
```

### Task 3: Leftovers from the #1024 review

**Files:** `tests/run-subprocess-env-scrub-tests.sh`, `scripts/probe-subprocess-isolation.sh`, `docs/ai-notes/specs/2026-12-19-agent-secret-and-comment-hardening-design.md`

**Interfaces:**

- Consumes: nothing from other tasks.
- Produces: nothing other tasks use.

- [ ] **Step 1: Write the failing mutation.** In `tests/run-subprocess-env-scrub-tests.sh`, insert before the comment `# The ai_review_ai_merge probe gets`:

```bash
# Both steps stay before the Claude step, so only the order rule can catch this.
m="$(mutate "$IMPL" '
import yaml
d = yaml.safe_load(t)
s = d["jobs"]["implement"]["steps"]
i = [x.get("name") for x in s].index("Set up subprocess isolation")
j = [x.get("id") for x in s].index("scrub_probe")
s[i], s[j] = s[j], s[i]
t = yaml.safe_dump(d)')"
expect_delta "a probe that runs before the setup step is caught" "$(check "$m" "$REVIEW")" "implement:scrub_probe: no 'Set up subprocess isolation' step before the probe"
```

- [ ] **Step 2: Run it and see it fail.**

Run: `bash tests/run-subprocess-env-scrub-tests.sh`
Expected: FAIL on `a probe that runs before the setup step is caught` only.

- [ ] **Step 3: Add the rule to `check()`.** In the `if step.get("id") == PROBE:` branch, before `probe = step`:

```python
                if not seen_setup:
                    problems.append(f"{label}:{job_name}:{PROBE}: no '{SETUP}' step before the probe")
```

In the file header, extend the sentence about the two steps with: the probe itself must run after the setup step, or every GitHub-hosted run would decide scrub=0.

- [ ] **Step 4: Run it and see it pass.**

Run: `bash tests/run-subprocess-env-scrub-tests.sh`
Expected: `9 passed, 0 failed`.

- [ ] **Step 5: Correct the header of `scripts/probe-subprocess-isolation.sh`.** Replace `# Exit codes: always 0.` with:

```bash
# Exit codes: 0 for every decision. Non-zero only when writing $GITHUB_ENV or
# $GITHUB_OUTPUT fails; that is safe, because the step has continue-on-error and
# the Claude steps fall back to '0' when the scrub output is missing.
```

- [ ] **Step 6: Correct the old spec.** In `docs/ai-notes/specs/2026-12-19-agent-secret-and-comment-hardening-design.md`:

  - After the `Status:` paragraph, add: `**Corrected by #1024:** there is no env-only fallback. Without a usable bubblewrap and socat the CLI aborts or refuses every Bash call, so a probe step decides the value: '1' where the sandbox works, otherwise '0' with a warning that the token is exposed. Where this spec says the steps set a literal '1', read "the probed value".`
  - In the **2.1.98** bullet, replace `That needs bubblewrap; without it the scrub is best-effort env stripping only.` with `That needs bubblewrap; without it CLI 2.1.270 aborts at startup (#1024).` Keep the sentence about `/proc/<pid>/environ`.
  - In Design item 2, replace `A failed install leaves the scrub working best-effort, as upstream does.` with `After a failed install the probe turns the scrub off (#1024).`
  - In Consequences, rewrite the bullet that starts with ``On self-hosted runners without `bwrap`, the scrub is env-only.`` so that it says: without a usable `bwrap` and `socat` the scrub is off and the token is exposed to agent subprocesses; a warning says so on every run until the runner image gains both. Keep its last sentence about the runner toolchain contract.

Verify: `grep -nE 'env-only|best-effort' docs/ai-notes/specs/2026-12-19-agent-secret-and-comment-hardening-design.md`
Expected: only the new "there is no env-only fallback" line and the line about upstream's "best-effort step".

- [ ] **Step 7: Run the whole suite and the linter.**

Run: `just test && just lint`
Expected: both exit 0.

- [ ] **Step 8: Commit.**

```bash
git add tests/run-subprocess-env-scrub-tests.sh scripts/probe-subprocess-isolation.sh docs/ai-notes/specs/2026-12-19-agent-secret-and-comment-hardening-design.md
git commit -m "test(pipeline): pin that the scrub probe runs after the isolation setup (#1020)"
```
