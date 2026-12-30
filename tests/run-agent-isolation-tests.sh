#!/usr/bin/env bash
#
# run-agent-isolation-tests.sh — structural guard for ADR-020 (#535) and the
# gate-isolation gaps closed in #592:
#   - in any job of agent-implement.yml, no step after the first agent step runs
#     a decision script; every job that runs a decision script after an agent
#     ran upstream has its own pipeline-ref checkout and no agent step; and no
#     run: block interpolates another job's outputs;
#   - the implement job refuses a shared self-hosted gate runner before the
#     agent starts (#592 F7);
#   - the shim forwards the inputs that refusal and its opt-out need.
#
# Structural assertions rot silently: a check that passes because it no longer
# looks at anything is indistinguishable from a check that passes. So every
# assertion added here is also driven against a deliberately broken copy of the
# workflow (the `mutate_*` functions), and the suite fails if the guard still
# reports that copy as clean.
set -euo pipefail
IFS=$'\n\t'

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WF="$ROOT/.github/workflows/agent-implement.yml"
SHIM="$ROOT/.github/workflows/claude-implement.yml"
# Jobs not yet split (none: both review jobs are split, #535).
PENDING_JOBS=()
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

PASS=0; FAIL=0; FAIL_NAMES=()
pass() { PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); FAIL_NAMES+=("$1"); printf '  ✗ %s\n' "$1"; [[ $# -gt 1 ]] && printf '%s\n' "$2" | sed 's/^/      /'; return 0; }

# check_workflow <path> — every structural problem found in one agent-implement.yml.
check_workflow() {
  python3 - "$1" "${PENDING_JOBS[@]}" <<'PY'
import sys, yaml
wf, pending = sys.argv[1], set(sys.argv[2:])
jobs = yaml.safe_load(open(wf))["jobs"]
AGENT = ("anthropics/claude-code-base-action", "opencode run", "review-pr.sh", "self-fix-loop.sh")
DECIDE = ("classify-failure.sh", "pipeline-pause.sh", "notify-ntfy.sh", "retry-dispatch.sh",
          "post-run-report.sh", "plan-coverage-step.sh", "check-pr-checks-runnable.sh",
          "ensure-issue-labels.sh", "check-merge-envelope.sh", "post-auto-review-block.sh",
          "check-verdict-binding.sh", "gh pr merge", "gh pr ready",
          "promote-human-merge.sh", "outcome=")
def text(step): return f'{step.get("uses","")}\n{step.get("run","")}'
problems = []
for name, job in jobs.items():
    steps = job.get("steps") or []
    agent_at = next((i for i, s in enumerate(steps) if any(m in text(s) for m in AGENT)), None)
    for s in steps:
        if "${{ needs." in (s.get("run") or ""):
            problems.append(f"{name}: run: interpolates needs.* in '{s.get('name')}'")
    if name in pending or agent_at is None:
        continue
    for s in steps[agent_at + 1:]:
        hit = [m for m in DECIDE if m in text(s)]
        if hit:
            problems.append(f"{name}: '{s.get('name')}' runs {hit[0]} after an agent step")
for name, job in jobs.items():
    steps = job.get("steps") or []
    if any(any(m in text(s) for m in AGENT) for s in steps):
        continue
    if any(any(m in text(s) for m in DECIDE) for s in steps):
        refs = [s for s in steps if (s.get("with") or {}).get("ref") == "${{ inputs.pipeline-ref }}"]
        if not refs:
            problems.append(f"{name}: decides but has no pipeline-ref checkout of its own")
# F5 (#571): the agent's job must not be able to cancel its own run.
perms = (jobs["implement"].get("permissions") or {})
if perms.get("actions"):
    problems.append("implement: holds actions: permission, the agent could cancel its own run")
# N2 (#571): the gate skips a cancelled run. With always(), a run superseded
# through the per-issue concurrency group (cancel-in-progress) would still be
# judged: empty evidence -> ai:failed stamped while the newer run is active,
# and a retryable class would dispatch a run that cancels the newer one.
gate_if = str(jobs["implement_gate"].get("if", ""))
if "!cancelled()" not in gate_if or "agent-eligible" not in gate_if or "always()" in gate_if:
    problems.append("implement_gate: if: must be !cancelled() keyed on agent-eligible, got: " + gate_if)

# F7 (#592): a self-hosted run whose gate would share the agent's machine is
# refused before the agent starts, so the check has to sit before the first
# agent step and read the three inputs the decision depends on. It also has to
# sit AFTER "Ensure toolchain": it parses its inputs with jq, and that step is
# what installs jq on a self-hosted runner that lacks it — the runners this
# check exists for.
impl_steps = jobs["implement"].get("steps") or []
impl_agent_at = next((i for i, s in enumerate(impl_steps)
                      if any(m in text(s) for m in AGENT)), None)
check_at = next((i for i, s in enumerate(impl_steps)
                 if "check-gate-runner-isolation.sh" in (s.get("run") or "")), None)
toolchain_at = next((i for i, s in enumerate(impl_steps)
                     if "ensure-toolchain.sh" in (s.get("run") or "")), None)
if check_at is None:
    problems.append("implement: no step runs check-gate-runner-isolation.sh (#592 F7)")
elif impl_agent_at is not None and check_at > impl_agent_at:
    problems.append("implement: check-gate-runner-isolation.sh runs after an agent step (#592 F7)")
elif toolchain_at is None or check_at < toolchain_at:
    problems.append("implement: check-gate-runner-isolation.sh must run after "
                    "ensure-toolchain.sh, which installs the jq it parses with (#592 F7)")
else:
    want_env = {"RUNNER_LABELS": "${{ inputs.runner-labels }}",
                "GATE_RUNNER_LABELS": "${{ inputs.gate-runner-labels }}",
                "ALLOW_SHARED_GATE_RUNNER": "${{ inputs.allow-shared-gate-runner }}"}
    got_env = impl_steps[check_at].get("env") or {}
    for key, value in want_env.items():
        if str(got_env.get(key, "")).strip() != value:
            problems.append(f"implement: F7 step env {key} is {got_env.get(key)!r}, want {value!r}")

# F8 (#592): each App token carries only what its job uses. An unscoped mint
# gives the agent's job every permission the installation holds — including
# Actions, which would let it cancel its own run and skip the gate's verdict.
#
# The SHA both mints pin, verified to SKIP empty `permission-*` inputs
# (lib/get-permissions-from-inputs.js) — which `permission-workflows: ''` on the
# default path depends on. Renovate bumping this SHA must fail here until a
# human has re-read that file in the new revision and updated the constant;
# a revision that forwarded the empty string would 422 every default mint.
#
# #638: every mint in the file is listed here, the review jobs' and their gates'
# included; a job that mints without being listed fails below.
VERIFIED_APP_TOKEN_SHA = "fee1f7d63c2ff003460e3d139729b119787bc349"
# The review jobs run agents, like implement, and self-fix pushes with this token.
REVIEW_MINT = {
    "permission-contents": "write",
    "permission-pull-requests": "write",
    "permission-issues": "write",
    "permission-workflows": "${{ inputs.app-token-workflows-write && 'write' || '' }}",
}
WANT_MINTS = {
    # Keyed by (job, step id): the implement job holds two mints (#1026), and a
    # lookup that took the first mint in a job would never look at the second.
    ("implement", "app_token"): {
        "permission-contents": "write",
        "permission-pull-requests": "write",
        "permission-issues": "write",
        "permission-workflows": "${{ inputs.app-token-workflows-write && 'write' || '' }}",
    },
    # #1026: minted after the agent, read by the push and verify steps only. No
    # issues: write — they push and open a draft PR, and forge_pr_create_draft
    # adds no labels.
    ("implement", "post_agent_token"): {
        "permission-contents": "write",
        "permission-pull-requests": "write",
        "permission-workflows": "${{ inputs.app-token-workflows-write && 'write' || '' }}",
    },
    ("implement_gate", "app_token"): {
        "permission-contents": "read",
        "permission-issues": "write",
        "permission-pull-requests": "read",
        "permission-checks": "read",
        "permission-statuses": "read",
    },
    ("ai_review_ai_merge", "app_token"): REVIEW_MINT,
    ("ai_review_human_merge", "app_token"): REVIEW_MINT,
    # issues: write, not read: this token arms the auto-merge, and the merge has
    # to close the PR's linked issue (#795). actions: read, because `gh pr checks`
    # reads each check's workflowRun: without it gate 5 sees no checks in a
    # private repo. No agent runs in this job, and read cannot cancel a run.
    ("ai_review_ai_merge_gate", "app_token"): {
        "permission-contents": "write",
        "permission-pull-requests": "write",
        "permission-issues": "write",
        "permission-actions": "read",
        "permission-checks": "read",
        "permission-statuses": "read",
    },
    # contents: write because markPullRequestReadyForReview needs it (#788).
    ("ai_review_human_merge_gate", "app_token"): {
        "permission-contents": "write",
        "permission-pull-requests": "write",
    },
}
def is_mint(step): return "create-github-app-token" in (step.get("uses") or "")
for (job_name, step_id), want in WANT_MINTS.items():
    label = f"{job_name}/{step_id}"
    steps = jobs[job_name].get("steps") or []
    mint = next((s for s in steps if is_mint(s) and s.get("id") == step_id), None)
    if mint is None:
        problems.append(f"{label}: no create-github-app-token step (#592 F8)")
        continue
    got = {key: str(value).strip() for key, value in (mint.get("with") or {}).items()
           if key.startswith("permission-")}
    if not got:
        problems.append(f"{label}: mint is unscoped (#592 F8)")
    elif got != want:
        problems.append(f"{label}: mint scope is {got}, want {want} (#592 F8)")
    # A scoped mint 422s on a permission the installation does not hold, so it
    # must never be fatal: in implement_gate that would end the run with no
    # verdict and no report, which is the #597 class. Readers fall back to
    # `github.token`.
    if mint.get("continue-on-error") is not True:
        problems.append(f"{label}: mint must be continue-on-error — a 422 from a "
                        "permission the installation lacks would otherwise kill the job (#592)")
    if VERIFIED_APP_TOKEN_SHA not in (mint.get("uses") or ""):
        problems.append(f"{label}: mint pins {mint.get('uses')!r}, not the verified "
                        f"{VERIFIED_APP_TOKEN_SHA}. `permission-workflows: ''` relies on the "
                        "action skipping empty permission-* inputs — re-read "
                        "lib/get-permissions-from-inputs.js in the new revision, then update "
                        "VERIFIED_APP_TOKEN_SHA in this file (#592 F8)")
# A mint nobody listed would escape every check above.
for job_name, job in jobs.items():
    for s in job.get("steps") or []:
        if is_mint(s) and (job_name, s.get("id")) not in WANT_MINTS:
            problems.append(f"{job_name}: unlisted mint {s.get('id')!r} (#592 F8, #638)")

# #638: a failed mint (a 422, an invalid private key) is a warning. The next
# step says so, and every reader of the token falls back to github.token.
import json
MINT_FAILED = "steps.app_token.outcome == 'failure'"
for job_name, step_id in WANT_MINTS:
    steps = jobs[job_name].get("steps") or []
    mint_at = next((i for i, s in enumerate(steps) if is_mint(s) and s.get("id") == step_id), None)
    if step_id != "app_token" or mint_at is None:
        continue
    warn = steps[mint_at + 1]
    if str(warn.get("if")).strip() != "${{ %s }}" % MINT_FAILED \
            or "::warning title=App token mint failed::" not in (warn.get("run") or ""):
        problems.append(f"{job_name}: no warning step right after the mint (#638)")
    for s in steps:
        for part in ("env", "with"):
            for key, value in (s.get(part) or {}).items():
                if "steps.app_token.outputs.token" in str(value) \
                        and not str(value).strip().endswith("|| github.token }}"):
                    problems.append(f"{job_name}: '{s.get('name')}' {key} has no github.token fallback (#638)")

# #638: after a failed mint the AI-merge gate must decide exactly as it does for
# a consumer without App secrets. So nothing but the mint and its warning may
# branch on the App, and a promotion still needs the bound verdict and a passing
# envelope, which in turn needs complete plan coverage.
merge_gate = jobs["ai_review_ai_merge_gate"].get("steps") or []
for s in merge_gate:
    rest = json.dumps(s).replace("${{ steps.app_token.outputs.token || github.token }}", "")
    if is_mint(s) or str(s.get("if")).strip() == "${{ %s }}" % MINT_FAILED:
        continue
    if "app_token" in rest or "PIPELINE_APP" in rest:
        problems.append(f"ai_review_ai_merge_gate: '{s.get('name')}' branches on the App token (#638)")
GATE_IFS = {
    "envelope": "steps.binding.outputs.bound == 'true' && (inputs.dry-run || steps.coverage.outputs.coverage == 'complete')",
    "promote": "steps.binding.outputs.bound == 'true' && steps.envelope.outputs.envelope == 'pass'",
}
for sid, want in GATE_IFS.items():
    s = next((s for s in merge_gate if s.get("id") == sid), {})
    if str(s.get("if")).strip() != want or s.get("continue-on-error"):
        problems.append(f"ai_review_ai_merge_gate: {sid} must run only if {want}, and be fatal (#638)")

# #638: without the App token the human-merge promotion fails loudly (#788). The
# job is red by then, so labelling the issue needs its own failure() step.
human_gate = jobs["ai_review_human_merge_gate"].get("steps") or []
promote_at = next((i for i, s in enumerate(human_gate) if s.get("id") == "promote"), -1)
if promote_at < 0 or human_gate[promote_at].get("continue-on-error"):
    problems.append("ai_review_human_merge_gate: the promote step must exist and be fatal (#638)")
held = [s for s in human_gate[promote_at + 1:]
        if "post-auto-review-block.sh" in (s.get("run") or "")
        and str(s.get("if")).strip() == "failure() && steps.promote.outcome == 'failure' && " + MINT_FAILED]
held_env = (held[0].get("env") or {}) if held else {}
if str(held_env.get("MINT_FAILED")) != "true" or held_env.get("GH_TOKEN") != "${{ github.token }}":
    problems.append("ai_review_human_merge_gate: no step labels the issue when the promotion "
                    "fails after a failed mint (#638)")

# #1026: the fresh token is minted strictly after the last agent step, and only
# the post-agent push and verify steps read it. An agent step that saw it would
# hold a credential that outlives its own. AGENT matches neither the Agent SDK
# runner nor the stub, so the agent steps are also named by id here: the order
# check must not pass only because OpenCode happens to sit last in the file.
IMPL_AGENT_IDS = {"claude_run", "claude_sdk_run", "opencode_run", "stub_run"}
POST_TOKEN_READERS = {"push_commits", "verify_pr"}
def is_impl_agent(step):
    return (step.get("id") in IMPL_AGENT_IDS or "run-agent-sdk.mjs" in text(step)
            or any(m in text(step) for m in AGENT))
impl_job = jobs["implement"]
missing_ids = IMPL_AGENT_IDS - {s.get("id") for s in impl_steps}
if missing_ids:
    problems.append(f"implement: agent step ids {sorted(missing_ids)} not found, "
                    "update IMPL_AGENT_IDS (#1026)")
last_agent_at = max((i for i, s in enumerate(impl_steps) if is_impl_agent(s)), default=None)
post_at = next((i for i, s in enumerate(impl_steps) if s.get("id") == "post_agent_token"), None)
if post_at is not None and last_agent_at is not None and post_at < last_agent_at:
    problems.append("implement: post_agent_token is minted before the agent step "
                    f"'{impl_steps[last_agent_at].get('name')}' (#1026)")
for i, s in enumerate(impl_steps):
    rest = {k: v for k, v in s.items() if k != "id"}
    if "post_agent_token" not in json.dumps(rest):
        continue
    if s.get("id") not in POST_TOKEN_READERS:
        problems.append(f"implement: '{s.get('name')}' mentions post_agent_token; only "
                        f"{sorted(POST_TOKEN_READERS)} may read it (#1026)")
    elif post_at is None or i < post_at:
        problems.append(f"implement: '{s.get('name')}' reads post_agent_token before it is minted (#1026)")
for key in ("env", "outputs"):
    if "post_agent_token" in json.dumps(impl_job.get(key) or {}):
        problems.append(f"implement: job-level {key} mentions post_agent_token (#1026)")
# The App private key reaches the agent's job only as a mint's `private-key`.
for s in impl_steps:
    rest = dict(s)
    if is_mint(s):
        rest["with"] = {k: v for k, v in (s.get("with") or {}).items() if k != "private-key"}
    if "PIPELINE_APP_PRIVATE_KEY" in json.dumps(rest):
        problems.append(f"implement: '{s.get('name')}' exposes PIPELINE_APP_PRIVATE_KEY "
                        "outside a mint's private-key (#592 F8, #1026)")
if "PIPELINE_APP_PRIVATE_KEY" in json.dumps({k: impl_job.get(k) for k in ("env", "outputs")}):
    problems.append("implement: job-level env/outputs expose PIPELINE_APP_PRIVATE_KEY (#592 F8, #1026)")

# #1026 hardening: the steps that hold the fresh token run the scripts packed
# BEFORE the agent (post_agent_snapshot), restored after it
# (post_agent_scripts); from the restore on, no step runs the checkout's
# .claude-pipeline/scripts/, which the agent can rewrite. The restore and the
# token readers run under a pinned shell with BASH_ENV and the loader variables
# blanked, as $GITHUB_ENV and $GITHUB_PATH are agent-writable.
def at(step_id): return next((i for i, s in enumerate(impl_steps) if s.get("id") == step_id), None)
first_agent_at = min((i for i, s in enumerate(impl_steps) if is_impl_agent(s)), default=None)
snap_at, restore_at = at("post_agent_snapshot"), at("post_agent_scripts")
if snap_at is None:
    problems.append("implement: no post_agent_snapshot step (#1026)")
elif first_agent_at is not None and snap_at > first_agent_at:
    problems.append("implement: post_agent_snapshot runs after the agent step "
                    f"'{impl_steps[first_agent_at].get('name')}' (#1026)")
if restore_at is None:
    problems.append("implement: no post_agent_scripts step (#1026)")
else:
    if last_agent_at is not None and restore_at < last_agent_at:
        problems.append("implement: post_agent_scripts restores before the agent step "
                        f"'{impl_steps[last_agent_at].get('name')}' (#1026)")
    if post_at is not None and restore_at > post_at:
        problems.append("implement: post_agent_scripts restores after the post_agent_token mint (#1026)")
    # The exceptions are the pre-#1026 fallback verify and the fallback of the
    # #743 default-branch check, and only while they run exactly when the restore did not vouch for the snapshot and did not
    # detect tampering either; they must never see the fresh token (the reader
    # check above).
    FALLBACKS = ("verify_pr_fallback", "default_branch_guard_fallback")
    FALLBACK_IF = ("steps.post_agent_scripts.outputs.mode != 'trusted'",
                   "steps.post_agent_scripts.outputs.mode != 'tampered'")
    for s in impl_steps[restore_at:]:
        if ".claude-pipeline/scripts" not in text(s):
            continue
        if s.get("id") in FALLBACKS and all(c in str(s.get("if")) for c in FALLBACK_IF):
            continue
        problems.append(f"implement: '{s.get('name')}' runs the checkout's "
                        ".claude-pipeline/scripts after the restore (#1026)")
    # The fresh token and the hardened steps run only on a vouched-for restore.
    for sid in ("post_agent_token", "push_commits", "default_branch_guard", "verify_pr"):
        i = at(sid)
        if i is not None and "steps.post_agent_scripts.outputs.mode == 'trusted'" not in str(impl_steps[i].get("if")):
            problems.append(f"implement: '{impl_steps[i].get('name')}' must be gated on "
                            "post_agent_scripts mode == 'trusted' (#1026)")
# #743: the default-branch check holds a token too (github.token, read by one
# ls-remote) and decides over the job, so it follows the token readers' rules.
RESTORED_RUNNERS = POST_TOKEN_READERS | {"default_branch_guard"}
PINNED = RESTORED_RUNNERS | {"post_agent_scripts", "default_branch_guard_tampered", "remove_pre_push_hook"}
BLANKED = ("BASH_ENV", "LD_PRELOAD", "LD_AUDIT", "LD_LIBRARY_PATH")
for s in impl_steps:
    sid = s.get("id")
    if sid not in PINNED | {"post_agent_token"}:
        continue
    env = s.get("env") or {}
    for key in BLANKED if sid != "post_agent_token" else BLANKED[1:]:
        if str(env.get(key, "<unset>")) != "":
            problems.append(f"implement: '{s.get('name')}' must blank {key} in its env (#1026)")
    if sid == "post_agent_token":
        continue
    if not str(s.get("shell") or "").startswith("/bin/bash -p "):
        problems.append(f"implement: '{s.get('name')}' must run under the pinned shell "
                        "'/bin/bash -p' (#1026)")
    if sid in RESTORED_RUNNERS and "PIPELINE_TRUSTED_DIR/scripts/" not in str(s.get("run")):
        problems.append(f"implement: '{s.get('name')}' must run the restored scripts (#1026)")
push_step = impl_steps[at("push_commits")] if at("push_commits") is not None else {}
if push_step and push_step.get("continue-on-error") is not True:
    problems.append("implement: push_commits must be continue-on-error — it must never fail the job (#1026)")

# #743: HEAD leaves the default branch before the prompt is built and before any
# agent step, but after ensure-toolchain.sh, which installs the jq and gh the PR
# lookup needs. After the agent, the default-branch check fails the job, and its
# failed result replaces the agent's own evidence: implement_gate judges that
# output, never the job's conclusion.
def running(script): return next((i for i, s in enumerate(impl_steps) if script in (s.get("run") or "")), None)
branch_at, prompt_at = running("scripts/prepare-agent-branch.sh"), running("scripts/build-agent-prompt.sh")
if branch_at is None or impl_steps[branch_at].get("id") != "agent_branch":
    problems.append("implement: no agent_branch step runs prepare-agent-branch.sh (#743)")
else:
    if prompt_at is None or branch_at > prompt_at or branch_at > first_agent_at:
        problems.append("implement: agent_branch must run before the prompt and every agent step (#743)")
    if toolchain_at is None or branch_at < toolchain_at:
        problems.append("implement: agent_branch must run after ensure-toolchain.sh (#743)")
    if impl_steps[branch_at].get("continue-on-error"):
        problems.append("implement: agent_branch must be fatal, or the agent starts on the default branch (#743)")
    if str(impl_steps[branch_at].get("if", "")).strip() != "${{ !inputs.stub-claude }}":
        problems.append("implement: agent_branch must run for every real agent run (#743)")
if prompt_at is not None:
    env = impl_steps[prompt_at].get("env") or {}
    for key, value in {"AGENT_BRANCH": "${{ steps.agent_branch.outputs.branch }}",
                       "AGENT_PR_NUMBER": "${{ steps.agent_branch.outputs.pr-number }}",
                       "DEFAULT_BRANCH": "${{ github.event.repository.default_branch }}"}.items():
        if env.get(key) != value:
            problems.append(f"implement: the prompt step's {key} is {env.get(key)!r}, want {value!r} (#743)")
GUARDS = ("default_branch_guard", "default_branch_guard_fallback", "default_branch_guard_tampered")
for sid in GUARDS:
    i = at(sid)
    if i is None:
        problems.append(f"implement: no {sid} step (#743)")
        continue
    s = impl_steps[i]
    if i < last_agent_at or i > at("verify_pr"):
        problems.append(f"implement: {sid} must run after the last agent step and before verify_pr (#743)")
    if "always()" not in str(s.get("if")):
        problems.append(f"implement: {sid} must run under always() (#743)")
    if s.get("continue-on-error"):
        problems.append(f"implement: {sid} must be able to fail the job (#743)")
    if sid != "default_branch_guard_tampered" and (s.get("env") or {}).get("DEFAULT_SHA_BEFORE") != "${{ steps.agent_branch.outputs.default-sha }}":
        problems.append(f"implement: {sid} must compare with agent_branch's default-sha (#743)")
want = ("${{ steps.default_branch_guard.outputs.result-json || "
        "steps.default_branch_guard_fallback.outputs.result-json || "
        "steps.default_branch_guard_tampered.outputs.result-json || "
        "steps.export_result.outputs.result-json }}")
if (impl_job.get("outputs") or {}).get("result-json") != want:
    problems.append("implement: the result-json output must prefer the default-branch check's failed result (#743)")
hook_at = at("remove_pre_push_hook")
if hook_at is None or hook_at < last_agent_at or "always()" not in str(impl_steps[hook_at].get("if")):
    problems.append("implement: remove_pre_push_hook must run after the agent under always() (#743)")
print("\n".join(problems))
PY
}

# check_shim <path> — the shim declares and forwards the #592 inputs verbatim.
check_shim() {
  python3 - "$1" <<'PY'
import sys, yaml
shim = yaml.safe_load(open(sys.argv[1]))
# PyYAML reads the bare `on:` key as the boolean True.
declared = shim[True]["workflow_call"]["inputs"]
forwarded = shim["jobs"]["forward"]["with"]
problems = []
for name in ("gate-runner-labels", "allow-shared-gate-runner", "app-token-workflows-write"):
    if name not in declared:
        problems.append(f"claude-implement.yml: input '{name}' is not declared (#592)")
    if str(forwarded.get(name, "")).strip() != "${{ inputs.%s }}" % name:
        problems.append(f"claude-implement.yml: input '{name}' is not forwarded verbatim (#592)")
print("\n".join(problems))
PY
}

# ─── positive: the real workflows are clean ──────────────────────────────────
out="$(check_workflow "$WF")"
if [[ -z "$out" ]]; then
  pass "agent-implement.yml: no decision after an agent step, gates own their checkout, F7 refuses a shared gate runner"
else
  fail "agent-implement.yml is structurally sound (ADR-020, #592)" "$out"
fi
out="$(check_shim "$SHIM")"
if [[ -z "$out" ]]; then
  pass "claude-implement.yml forwards the #592 inputs"
else
  fail "claude-implement.yml forwards the #592 inputs" "$out"
fi

# ─── negative: a broken copy must not pass ───────────────────────────────────
# Each mutator edits a copy at $1 to break exactly one assertion above.
mutate_drop_runner_check() {
  sed -i '/check-gate-runner-isolation\.sh/d' "$1"
}
mutate_unscope_gate_mint() {
  sed -i '/^  implement_gate:/,/^  ai_review_ai_merge:/{/permission-/d}' "$1"
}
mutate_implement_mint_actions() {
  # The implement mint is the first in the file, so bound the substitution to it.
  sed -i '0,/^ *permission-issues: write$/s//&\n          permission-actions: write/' "$1"
}
mutate_workflows_always() {
  sed -i 's|^\( *permission-workflows:\).*|\1 write|' "$1"
}
mutate_fatal_mint() {
  sed -i '/^ *continue-on-error: true$/d' "$1"
}
mutate_bump_app_token_sha() {
  sed -i 's|\(create-github-app-token@\)[0-9a-f]\{40\}|\1'"$(printf 'd%.0s' {1..40})"'|g' "$1"
}
mutate_check_before_toolchain() {
  # Reorder the implement job so the F7 check runs before "Ensure toolchain" —
  # the placement where a runner without jq reported valid labels as malformed.
  # Re-serializes the YAML, dropping comments; the guard reads structure only.
  python3 - "$1" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = wf["jobs"]["implement"]["steps"]
check = next(s for s in steps if "check-gate-runner-isolation.sh" in (s.get("run") or ""))
toolchain_at = next(i for i, s in enumerate(steps) if "ensure-toolchain.sh" in (s.get("run") or ""))
steps.remove(check)
steps.insert(toolchain_at - 1, check)
yaml.safe_dump(wf, open(sys.argv[1], "w"))
PY
}

for mutator in mutate_drop_runner_check mutate_unscope_gate_mint \
               mutate_implement_mint_actions mutate_workflows_always \
               mutate_fatal_mint mutate_bump_app_token_sha \
               mutate_check_before_toolchain; do
  cp "$WF" "$T/mutated.yml"
  "$mutator" "$T/mutated.yml"
  if out="$(check_workflow "$T/mutated.yml" 2>&1)" && [[ -z "$out" ]]; then
    fail "$mutator is caught by the guard" "the mutated workflow passed the check"
  else
    pass "$mutator is caught by the guard"
  fi
done

# ─── #1026: the post-agent mint ──────────────────────────────────────────────
# yaml_edit <path> <python> — runs <python> with `wf`, `steps` (the implement
# job's) and `step(id)` bound, then re-serializes the YAML. That drops the
# comments; the guard reads structure only.
yaml_edit() {
  python3 - "$1" "$2" <<'EDIT'
import sys, copy, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = wf["jobs"]["implement"]["steps"]
def step(step_id): return next(s for s in steps if s.get("id") == step_id)
exec(sys.argv[2])
yaml.safe_dump(wf, open(sys.argv[1], "w"))
EDIT
}
# move_post_mint_before <path> <step id>
move_post_mint_before() {
  yaml_edit "$1" "m = step('post_agent_token'); steps.remove(m); steps.insert(steps.index(step('$2')), m)"
}
# shellcheck disable=SC2016  # the ${{ }} below are workflow expressions, not shell
{
mutate_post_mint_issues() { yaml_edit "$1" 'step("post_agent_token")["with"]["permission-issues"] = "write"'; }
mutate_post_mint_fatal() { yaml_edit "$1" 'del step("post_agent_token")["continue-on-error"]'; }
mutate_post_mint_before_agent() { move_post_mint_before "$1" claude_run; }
mutate_post_mint_before_sdk() { move_post_mint_before "$1" claude_sdk_run; }
# Still after every step AGENT matches, but before the stub: the order check
# must not rest on OpenCode sitting last.
mutate_post_mint_before_stub() { move_post_mint_before "$1" stub_run; }
mutate_agent_reads_post_token() {
  yaml_edit "$1" 'step("claude_run")["env"]["GIT_PUSH_TOKEN"] = "${{ steps.post_agent_token.outputs.token }}"'
}
mutate_sdk_reads_post_token() {
  yaml_edit "$1" 'step("claude_sdk_run")["env"]["GH_TOKEN"] = "${{ steps.post_agent_token.outputs.token || github.token }}"'
}
mutate_agent_if_reads_post_token() {
  yaml_edit "$1" 'step("opencode_run")["if"] += " && steps.post_agent_token.outcome != \"x\""'
}
mutate_job_env_post_token() {
  yaml_edit "$1" 'wf["jobs"]["implement"].setdefault("env", {})["FRESH"] = "${{ steps.post_agent_token.outputs.token }}"'
}
mutate_agent_gets_private_key() {
  yaml_edit "$1" 'step("claude_sdk_run")["env"]["APP_KEY"] = "${{ secrets.PIPELINE_APP_PRIVATE_KEY }}"'
}
mutate_unlisted_mint() {
  yaml_edit "$1" 'm = copy.deepcopy(step("post_agent_token")); m["id"] = "extra_token"; steps.insert(steps.index(step("verify_pr")), m)'
}
# #788: the human-merge promotion moved into a script (#1006), out of reach of
# the "gh pr ready" marker.
mutate_promote_after_agent() {
  yaml_edit "$1" 'steps.append({"name": "Promote", "run": "bash .claude-pipeline/scripts/promote-human-merge.sh"})'
}
mutate_drop_post_mint() { yaml_edit "$1" 'steps.remove(step("post_agent_token"))'; }
# move_after <path> <step id> <anchor id> — moves the step to just after the anchor.
move_after() {
  yaml_edit "$1" "m = step('$2'); steps.remove(m); steps.insert(steps.index(step('$3')) + 1, m)"
}
mutate_drop_snapshot() { yaml_edit "$1" 'steps.remove(step("post_agent_snapshot"))'; }
mutate_snapshot_after_agent() { move_after "$1" post_agent_snapshot claude_run; }
mutate_restore_before_agent() {
  yaml_edit "$1" "m = step('post_agent_scripts'); steps.remove(m); steps.insert(steps.index(step('stub_run')), m)"
}
mutate_restore_after_mint() { move_after "$1" post_agent_scripts post_agent_token; }
mutate_export_after_restore() { move_after "$1" export_result post_agent_scripts; }
mutate_push_runs_checkout_script() {
  yaml_edit "$1" 'step("push_commits")["run"] = "bash .claude-pipeline/scripts/push-agent-commits.sh"'
}
mutate_verify_default_shell() { yaml_edit "$1" 'del step("verify_pr")["shell"]'; }
mutate_push_keeps_bash_env() { yaml_edit "$1" 'del step("push_commits")["env"]["BASH_ENV"]'; }
mutate_restore_keeps_ld_preload() { yaml_edit "$1" 'del step("post_agent_scripts")["env"]["LD_PRELOAD"]'; }
mutate_mint_keeps_ld_preload() { yaml_edit "$1" 'del step("post_agent_token")["env"]["LD_PRELOAD"]'; }
mutate_push_fatal() { yaml_edit "$1" 'del step("push_commits")["continue-on-error"]'; }
mutate_fallback_on_tamper() {
  yaml_edit "$1" 'step("verify_pr_fallback")["if"] = step("verify_pr_fallback")["if"].replace(" && steps.post_agent_scripts.outputs.mode != \"tampered\"", "").replace(" && steps.post_agent_scripts.outputs.mode != '"'"'tampered'"'"'", "")'
}
# #743
mutate_drop_agent_branch() { yaml_edit "$1" 'steps.remove(step("agent_branch"))'; }
mutate_agent_branch_after_prompt() { move_after "$1" agent_branch issue; }
mutate_agent_branch_before_toolchain() {
  yaml_edit "$1" 'm = step("agent_branch"); steps.remove(m); steps.insert(0, m)'
}
mutate_agent_branch_soft() { yaml_edit "$1" 'step("agent_branch")["continue-on-error"] = True'; }
mutate_prompt_without_branch() { yaml_edit "$1" 'del step("issue")["env"]["AGENT_BRANCH"]'; }
mutate_drop_guard() { yaml_edit "$1" 'steps.remove(step("default_branch_guard"))'; }
mutate_drop_tamper_guard() { yaml_edit "$1" 'steps.remove(step("default_branch_guard_tampered"))'; }
mutate_guard_soft() { yaml_edit "$1" 'step("default_branch_guard")["continue-on-error"] = True'; }
mutate_guard_after_verify() { move_after "$1" default_branch_guard verify_pr; }
mutate_guard_not_always() {
  yaml_edit "$1" 'step("default_branch_guard")["if"] = step("default_branch_guard")["if"].replace("always() && ", "")'
}
mutate_guard_runs_checkout_script() {
  yaml_edit "$1" 'step("default_branch_guard")["run"] = "bash .claude-pipeline/scripts/check-default-branch-untouched.sh"'
}
mutate_guard_default_shell() { yaml_edit "$1" 'del step("default_branch_guard")["shell"]'; }
mutate_guard_keeps_bash_env() { yaml_edit "$1" 'del step("default_branch_guard")["env"]["BASH_ENV"]'; }
mutate_guard_reads_fresh_token() {
  yaml_edit "$1" 'step("default_branch_guard")["env"]["GH_TOKEN"] = "${{ steps.post_agent_token.outputs.token }}"'
}
mutate_guard_fallback_on_tamper() {
  yaml_edit "$1" 'step("default_branch_guard_fallback")["if"] = "${{ always() }}"'
}
mutate_result_keeps_agent_evidence() {
  yaml_edit "$1" 'wf["jobs"]["implement"]["outputs"]["result-json"] = "${{ steps.export_result.outputs.result-json }}"'
}
mutate_hook_stays() { yaml_edit "$1" 'steps.remove(step("remove_pre_push_hook"))'; }
mutate_mint_ungated() {
  yaml_edit "$1" 'step("post_agent_token")["if"] = step("post_agent_token")["if"].replace("steps.post_agent_scripts.outputs.mode == '"'"'trusted'"'"'", "true")'
}
}

# ─── #638: the review jobs' and gates' mints ─────────────────────────────────
mutate_unscope_review_mint() {
  sed -i '/^  ai_review_human_merge:/,/^  ai_review_human_merge_gate:/{/permission-/d}' "$1"
}
# job_edit <path> <job> <python> — like yaml_edit, with `steps` and `step(id)`
# bound to <job>.
job_edit() {
  yaml_edit "$1" "steps = wf['jobs']['$2']['steps']
$3"
}
# shellcheck disable=SC2016  # the ${{ }} below are workflow expressions, not shell
{
mutate_merge_gate_mint_actions() {
  job_edit "$1" ai_review_ai_merge_gate 'step("app_token")["with"]["permission-actions"] = "write"'
}
mutate_merge_gate_no_actions() {
  job_edit "$1" ai_review_ai_merge_gate 'del step("app_token")["with"]["permission-actions"]'
}
mutate_human_gate_extra_scope() {
  job_edit "$1" ai_review_human_merge_gate 'step("app_token")["with"]["permission-actions"] = "read"'
}
mutate_merge_gate_issues_read() {
  job_edit "$1" ai_review_ai_merge_gate 'step("app_token")["with"]["permission-issues"] = "read"'
}
mutate_human_gate_contents_read() {
  job_edit "$1" ai_review_human_merge_gate 'step("app_token")["with"]["permission-contents"] = "read"'
}
mutate_add_unlisted_mint() {
  yaml_edit "$1" 'extra = copy.deepcopy(wf["jobs"]["ai_review_ai_merge_gate"])
mint = next(s for s in extra["steps"] if s.get("id") == "app_token")
mint["with"] = {k: v for k, v in mint["with"].items() if not k.startswith("permission-")}
wf["jobs"]["extra_mint"] = extra'
}
mutate_review_mint_fatal() { job_edit "$1" ai_review_ai_merge 'del step("app_token")["continue-on-error"]'; }
mutate_drop_mint_warning() {
  job_edit "$1" ai_review_human_merge_gate 'del steps[steps.index(step("app_token")) + 1]'
}
mutate_reader_without_fallback() {
  job_edit "$1" ai_review_human_merge 'step("self_fix")["env"]["GH_TOKEN"] = "${{ steps.app_token.outputs.token }}"'
}
mutate_merge_gate_skips_envelope() {
  job_edit "$1" ai_review_ai_merge_gate 'step("promote")["if"] = "steps.binding.outputs.bound == '"'true'"'"'
}
mutate_merge_gate_branches_on_mint() {
  job_edit "$1" ai_review_ai_merge_gate 'step("coverage")["if"] += " && steps.app_token.outcome == '"'success'"'"'
}
mutate_human_gate_no_label() {
  job_edit "$1" ai_review_human_merge_gate 'steps[:] = [s for s in steps if "MINT_FAILED" not in (s.get("env") or {})]'
}
}

# Each #1026 and #638 mutator must be caught for its own reason, not because the
# re-serialized copy broke some other check or the guard crashed.
POST_MINT_MUTATORS=(
  "mutate_post_mint_issues|implement/post_agent_token: mint scope is"
  "mutate_post_mint_fatal|implement/post_agent_token: mint must be continue-on-error"
  "mutate_post_mint_before_agent|post_agent_token is minted before the agent step"
  "mutate_post_mint_before_sdk|post_agent_token is minted before the agent step"
  "mutate_post_mint_before_stub|post_agent_token is minted before the agent step 'Stub Claude run"
  "mutate_agent_reads_post_token|'Run Claude Code' mentions post_agent_token"
  "mutate_sdk_reads_post_token|'Run Claude Agent SDK' mentions post_agent_token"
  "mutate_agent_if_reads_post_token|'Run OpenCode' mentions post_agent_token"
  "mutate_job_env_post_token|job-level env mentions post_agent_token"
  "mutate_agent_gets_private_key|'Run Claude Agent SDK' exposes PIPELINE_APP_PRIVATE_KEY"
  "mutate_unlisted_mint|unlisted mint 'extra_token'"
  "mutate_promote_after_agent|'Promote' runs promote-human-merge.sh after an agent step"
  "mutate_drop_post_mint|implement/post_agent_token: no create-github-app-token step"
  "mutate_drop_snapshot|no post_agent_snapshot step"
  "mutate_snapshot_after_agent|post_agent_snapshot runs after the agent step"
  "mutate_restore_before_agent|post_agent_scripts restores before the agent step"
  "mutate_restore_after_mint|post_agent_scripts restores after the post_agent_token mint"
  "mutate_export_after_restore|'Export result for the gate' runs the checkout's .claude-pipeline/scripts after the restore"
  "mutate_push_runs_checkout_script|'Push the agent's unpushed commits' runs the checkout's .claude-pipeline/scripts"
  "mutate_verify_default_shell|'Verify or recover PR' must run under the pinned shell"
  "mutate_push_keeps_bash_env|'Push the agent's unpushed commits' must blank BASH_ENV"
  "mutate_restore_keeps_ld_preload|'Restore the post-agent scripts from the snapshot' must blank LD_PRELOAD"
  "mutate_mint_keeps_ld_preload|'Mint a fresh App token for the post-agent steps' must blank LD_PRELOAD"
  "mutate_push_fatal|push_commits must be continue-on-error"
  "mutate_fallback_on_tamper|'Verify or recover PR (pre-#1026 fallback)' runs the checkout's .claude-pipeline/scripts after the restore"
  "mutate_mint_ungated|'Mint a fresh App token for the post-agent steps' must be gated on post_agent_scripts mode == 'trusted'"
  "mutate_drop_agent_branch|no agent_branch step"
  "mutate_agent_branch_after_prompt|agent_branch must run before the prompt"
  "mutate_agent_branch_before_toolchain|agent_branch must run after ensure-toolchain.sh"
  "mutate_agent_branch_soft|agent_branch must be fatal"
  "mutate_prompt_without_branch|the prompt step's AGENT_BRANCH is None"
  "mutate_drop_guard|no default_branch_guard step"
  "mutate_drop_tamper_guard|no default_branch_guard_tampered step"
  "mutate_guard_soft|default_branch_guard must be able to fail the job"
  "mutate_guard_after_verify|default_branch_guard must run after the last agent step and before verify_pr"
  "mutate_guard_not_always|default_branch_guard must run under always()"
  "mutate_guard_runs_checkout_script|'Fail if this run moved the default branch' runs the checkout's .claude-pipeline/scripts"
  "mutate_guard_default_shell|'Fail if this run moved the default branch' must run under the pinned shell"
  "mutate_guard_keeps_bash_env|'Fail if this run moved the default branch' must blank BASH_ENV"
  "mutate_guard_reads_fresh_token|'Fail if this run moved the default branch' mentions post_agent_token"
  "mutate_guard_fallback_on_tamper|'Fail if this run moved the default branch (pre-#1026 fallback)' runs the checkout's .claude-pipeline/scripts"
  "mutate_result_keeps_agent_evidence|the result-json output must prefer"
  "mutate_hook_stays|remove_pre_push_hook must run after the agent"
  "mutate_unscope_review_mint|ai_review_human_merge/app_token: mint is unscoped"
  "mutate_merge_gate_mint_actions|ai_review_ai_merge_gate/app_token: mint scope is"
  "mutate_merge_gate_no_actions|ai_review_ai_merge_gate/app_token: mint scope is"
  "mutate_human_gate_extra_scope|ai_review_human_merge_gate/app_token: mint scope is"
  "mutate_merge_gate_issues_read|ai_review_ai_merge_gate/app_token: mint scope is"
  "mutate_human_gate_contents_read|ai_review_human_merge_gate/app_token: mint scope is"
  "mutate_add_unlisted_mint|extra_mint: unlisted mint 'app_token'"
  "mutate_review_mint_fatal|ai_review_ai_merge/app_token: mint must be continue-on-error"
  "mutate_drop_mint_warning|ai_review_human_merge_gate: no warning step right after the mint"
  "mutate_reader_without_fallback|GH_TOKEN has no github.token fallback"
  "mutate_merge_gate_skips_envelope|ai_review_ai_merge_gate: promote must run only if"
  "mutate_merge_gate_branches_on_mint|'Recheck plan coverage on the final head' branches on the App token"
  "mutate_human_gate_no_label|no step labels the issue when the promotion fails after a failed mint"
)
for entry in "${POST_MINT_MUTATORS[@]}"; do
  mutator="${entry%%|*}"; want="${entry#*|}"
  cp "$WF" "$T/mutated.yml"
  "$mutator" "$T/mutated.yml"
  out="$(check_workflow "$T/mutated.yml" 2>&1 || true)"
  if [[ "$out" == *"$want"* ]]; then
    pass "$mutator is caught by the guard"
  else
    fail "$mutator is caught by the guard" "want a problem containing: $want | got: ${out:-<clean>}"
  fi
done

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if (( FAIL > 0 )); then printf '  - %s\n' "${FAIL_NAMES[@]}"; exit 1; fi
