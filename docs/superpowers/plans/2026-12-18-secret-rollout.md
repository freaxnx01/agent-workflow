# Bulk secret rollout docs — Implementation Plan (#189)

**Goal:** Document how to roll `CLAUDE_CODE_OAUTH_TOKEN` and `OPENROUTER_API_KEY`
out to many consumer repos at once — org secret for Organization owners, a
scripted loop for personal accounts.

**Architecture:** Docs-only. One new `####` subsection in
`docs/CONSUMER-SETUP.md` §1 plus a one-sentence cross-link in §3. No scripts,
no workflow changes, no CHANGELOG edit (git-cliff generated).

**Spec:** `docs/superpowers/specs/2026-12-18-secret-rollout-design.md`

**Global constraints:**

- Never show a command that puts a secret value in argv, a file, or `echo`
  output — values flow secrets-manager → shell variable → `gh` stdin.
- Keep the doc's existing placeholders style: `<owner>`, `<org>`, `<repo>`,
  `<RESOURCE_ID>`.
- Markdown must pass the repo's markdownlint config (`.markdownlint-cli2.yaml`)
  via pre-commit.

---

### Task 1: Add the "Rolling the secrets out to many repos" subsection

**Files:** `docs/CONSUMER-SETUP.md`

- [ ] **Step 1: Locate the anchor.** Find the Secret-hygiene blockquote in §1
  that ends with `> through an agent's context anyway.` and is followed by
  `### 2. Commit the consumer stub`.

- [ ] **Step 2: Insert the subsection** between that blockquote and
  `### 2. Commit the consumer stub`, separated by one blank line on each side.
  Insert exactly this text:

````markdown
#### Rolling the secrets out to many repos

The commands above set a secret on one repo. To give many consumer repos the
same token — at onboarding or when rotating it, since `claude setup-token`
tokens last about a year — pick the path by the type of the repos' owner:

```bash
gh api users/<owner> --jq .type   # Organization → org secret, User → loop
```

**Organization owner: one org secret.** Set the value once and grant it to the
consumer repos:

```bash
passbolt get resource --id <RESOURCE_ID> --json \
  | jq -r '.password' \
  | gh secret set CLAUDE_CODE_OAUTH_TOKEN --org <org> \
      --visibility selected --repos repo-a,repo-b,repo-c
```

- `--repos` sets the **complete** list of repos that can read the secret — it
  does not append. Always pass every consumer repo. That also applies to
  `scripts/onboard-consumer.sh --secret-scope org`: its `--secret-repos`
  defaults to the one repo being onboarded, so running it repo by repo leaves
  only the last repo with access.
- To grant an existing org secret to one more repo without re-entering the
  value:

  ```bash
  repo_id=$(gh api repos/<org>/<repo> --jq .id)
  gh api -X PUT "orgs/<org>/actions/secrets/CLAUDE_CODE_OAUTH_TOKEN/repositories/$repo_id"
  ```

- `--visibility all` or `private` grants every (private) repo in the org
  instead of a list. `selected` keeps the token off repos that don't run the
  pipeline.
- A **repository** secret with the same name wins over the org secret. After
  moving to an org secret, delete old per-repo copies
  (`gh secret delete CLAUDE_CODE_OAUTH_TOKEN -R <org>/<repo>`), or a rotated
  org token never reaches those repos.

**Personal account: loop over the consumer repos.** Accounts of type `User`
have no org secrets — `gh secret set --org` returns 404. Set a repository
secret on each consumer, meaning each repo that has
`.github/workflows/agent.yml`:

```bash
owner=<owner>
token="$(passbolt get resource --id <RESOURCE_ID> --json | jq -r '.password')"

mapfile -t repos < <(
  gh repo list "$owner" --limit 500 --no-archived --json nameWithOwner \
      -q '.[].nameWithOwner' \
    | while read -r r; do
        gh api "repos/$r/contents/.github/workflows/agent.yml" --silent 2>/dev/null \
          && printf '%s\n' "$r"
      done
)
printf '%s\n' "${repos[@]}"   # check the list before writing anything

for r in "${repos[@]}"; do
  printf '%s' "$token" | gh secret set CLAUDE_CODE_OAUTH_TOKEN -R "$r"
done
unset token
```

`OPENROUTER_API_KEY` is only needed by repos that run the OpenCode backend
(§3). Set it the same way, with the repo list written out by hand instead of
discovered:

```bash
key="$(passbolt get resource --id <RESOURCE_ID> --json | jq -r '.password')"
for r in <owner>/repo-a <owner>/repo-b; do
  printf '%s' "$key" | gh secret set OPENROUTER_API_KEY -R "$r"
done
unset key
```

Verify — names and dates only, values are never shown:

```bash
for r in "${repos[@]}"; do
  printf '%s: ' "$r"
  gh secret list -R "$r" --json name -q '[.[].name] | join(", ")'
done
gh secret list --org <org>   # org secrets (Organization owners only)
```
````

- [ ] **Step 3: Commit.**

```bash
git add docs/CONSUMER-SETUP.md
git commit -m "docs(consumer-setup): document bulk secret rollout (#189)"
```

### Task 2: Cross-link from the OpenRouter key section

**Files:** `docs/CONSUMER-SETUP.md`

- [ ] **Step 1: Edit step 4 of `### Mint the OpenRouter key`** (§3). Replace

```markdown
4. **Repo secret**: Settings → Secrets and variables → Actions → New repository secret. Name: `OPENROUTER_API_KEY`. Paste the value.
```

with

```markdown
4. **Repo secret**: Settings → Secrets and variables → Actions → New repository secret. Name: `OPENROUTER_API_KEY`. Paste the value. For many repos at once, see [Rolling the secrets out to many repos](#rolling-the-secrets-out-to-many-repos).
```

- [ ] **Step 2: Commit.**

```bash
git add docs/CONSUMER-SETUP.md
git commit -m "docs(consumer-setup): link OpenRouter key setup to bulk rollout (#189)"
```

### Task 3: Verify

**Files:** none (verification only)

- [ ] **Step 1: Lint.** Run `pre-commit run --files docs/CONSUMER-SETUP.md`.
  Expected: all hooks pass (markdownlint, typos, gitleaks, hygiene). Fix any
  finding in the new text, not by adding suppressions.
- [ ] **Step 2: Structure check.**

```bash
grep -n '^#### Rolling the secrets out to many repos' docs/CONSUMER-SETUP.md
grep -n '#rolling-the-secrets-out-to-many-repos' docs/CONSUMER-SETUP.md
awk '/^#### Rolling the secrets out/{a=NR} /^### 2\. Commit the consumer stub/{b=NR} END{exit !(a && b && a<b)}' docs/CONSUMER-SETUP.md && echo order-ok
```

Expected: one heading match, one link match, `order-ok`.
- [ ] **Step 3: Secret-hygiene check.** In the new subsection, confirm no
  command uses `echo` with a secret, and every `gh secret set` reads its value
  from stdin (a pipe), never from `--body`/`-b`.
