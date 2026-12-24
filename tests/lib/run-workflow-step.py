#!/usr/bin/env python3
"""run-workflow-step.py — run ONE step of a workflow job the way the runner would.

Layer-1 helper for tests/run-post-agent-hardening-tests.sh (#1026). Only the
parts of the runner that the post-agent hardening depends on are modelled:

  * env precedence: ambient env, then what earlier steps wrote to $GITHUB_ENV
    (the agent can write it), then the step's own `env:` (wins);
  * $GITHUB_PATH entries are prepended to PATH, and the step's shell is looked
    up on that PATH unless the `shell:` names an absolute path;
  * the default bash shell is `bash --noprofile --norc -eo pipefail {0}`;
  * `${{ }}` expressions in `env:` are resolved from a small context: step
    outputs, github.server_url/repository/token,
    github.event.repository.default_branch. `a || b` takes the first non-empty
    term; any other expression resolves to ''.
  * key=value lines the step writes to $GITHUB_OUTPUT become its outputs.

`if:` is evaluated only with SIM_EVAL_IF=1: always()/success() are true,
failure()/cancelled() false; `!`, `&&`, `||`, `==`, `!=`, parentheses, string
literals and the contexts above plus env.* (state "env", the job env). A false
`if:` exits 79 without running. A `uses:` step whose `if:` is true exits 0
without running (its outputs are whatever the state already holds).

Usage: run-workflow-step.py <workflow> <job> <step-id> <state.json> <cwd>
state.json: {"outputs": {step: {k: v}}, "github_env": {k: v},
             "github_path": [dir, ...], "github": {server_url, repository,
             token, default_branch}, "inputs": {name: value}}. Updated in
             place with the step's outputs.
Exit: the step's exit code (0 when continue-on-error), 78 when the step id is
absent from the job (or has no `run:` without SIM_EVAL_IF), 79 when its `if:`
is false, 2 on usage errors.
"""

import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

import yaml

EXPR = re.compile(r"\$\{\{\s*(.*?)\s*\}\}")


def resolve_term(term, state):
    term = term.strip()
    gh = state.get("github", {})
    m = re.fullmatch(r"steps\.([A-Za-z0-9_-]+)\.outputs\.([A-Za-z0-9_-]+)", term)
    if m:
        return state.get("outputs", {}).get(m.group(1), {}).get(m.group(2), "")
    fixed = {
        "github.server_url": gh.get("server_url", ""),
        "github.repository": gh.get("repository", ""),
        "github.token": gh.get("token", ""),
        "github.event.repository.default_branch": gh.get("default_branch", ""),
    }
    if term in fixed:
        return fixed[term]
    m = re.fullmatch(r"inputs\.([A-Za-z0-9_-]+)", term)
    if m:
        return str(state.get("inputs", {}).get(m.group(1), ""))
    m = re.fullmatch(r"'([^']*)'", term)
    if m:
        return m.group(1)
    return ""


TOKEN = re.compile(r"\s*(\|\||&&|==|!=|!|\(|\)|'[^']*'|[A-Za-z_][A-Za-z0-9_.-]*)")


def tokenize(text):
    pos, out = 0, []
    text = text.strip()
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m:
            raise ValueError(f"cannot parse if: {text!r} at {pos}")
        out.append(m.group(1))
        pos = m.end()
    return out


def truthy(value):
    return value not in (None, False, "", 0)


def evaluate_if(text, state):
    """Evaluates a workflow `if:` the way the runner does, for this subset."""
    text = text.strip()
    if text.startswith("${{") and text.endswith("}}"):
        text = text[3:-2]
    toks = tokenize(text)
    pos = [0]

    def peek():
        return toks[pos[0]] if pos[0] < len(toks) else None

    def take():
        pos[0] += 1
        return toks[pos[0] - 1]

    def primary():
        tok = take()
        if tok == "(":
            value = disjunction()
            take()
            return value
        if tok == "!":
            return not truthy(primary())
        if tok.startswith("'"):
            return tok[1:-1]
        if peek() == "(":
            take()
            take()
            return {
                "always": True,
                "success": True,
                "failure": False,
                "cancelled": False,
            }[tok]
        if tok.startswith("inputs."):
            return state.get("inputs", {}).get(tok[len("inputs.") :], "")
        if tok.startswith("env."):
            return state.get("env", {}).get(tok[len("env.") :], "")
        if tok in ("true", "false"):
            return tok == "true"
        return resolve_term(tok, state)

    def comparison():
        left = primary()
        while peek() in ("==", "!="):
            op = take()
            right = primary()
            same = (
                str(left if left is not None else "").lower()
                == str(right if right is not None else "").lower()
            )
            left = same if op == "==" else not same
        return left

    def conjunction():
        left = comparison()
        while peek() == "&&":
            take()
            right = comparison()
            left = right if truthy(left) else left
        return left

    def disjunction():
        left = conjunction()
        while peek() == "||":
            take()
            right = conjunction()
            left = left if truthy(left) else right
        return left

    return truthy(disjunction())


def resolve(value, state):
    def one(match):
        for term in match.group(1).split("||"):
            got = resolve_term(term, state)
            if got:
                return got
        return ""

    return EXPR.sub(one, str(value))


def main():
    if len(sys.argv) != 6:
        print(__doc__, file=sys.stderr)
        return 2
    wf_path, job, step_id, state_path, cwd = sys.argv[1:]
    wf = yaml.safe_load(open(wf_path))
    steps = wf["jobs"][job]["steps"]
    step = next((s for s in steps if s.get("id") == step_id), None)
    if step is None:
        return 78
    state = json.load(open(state_path))
    if os.environ.get("SIM_EVAL_IF") == "1":
        if "if" in step and not evaluate_if(str(step["if"]), state):
            return 79
        if "run" not in step:
            return 0
    if "run" not in step:
        return 78

    env = dict(os.environ)
    env.update(state.get("github_env", {}))
    env.update({k: resolve(v, state) for k, v in (step.get("env") or {}).items()})
    prepend = state.get("github_path", [])
    if prepend:
        env["PATH"] = os.pathsep.join(prepend + [env.get("PATH", "")])

    tmp = tempfile.mkdtemp()
    script = os.path.join(tmp, "step.sh")
    with open(script, "w") as f:
        f.write(step["run"])
    out_file = os.path.join(tmp, "output")
    open(out_file, "w").close()
    env["GITHUB_OUTPUT"] = out_file

    shell = step.get("shell") or "bash --noprofile --norc -eo pipefail {0}"
    if shell == "bash":
        shell = "bash --noprofile --norc -eo pipefail {0}"
    argv = [a.replace("{0}", script) for a in shlex.split(shell)]
    if not os.path.isabs(argv[0]):
        found = shutil.which(argv[0], path=env["PATH"])
        if not found:
            print(f"shell {argv[0]!r} not found on PATH", file=sys.stderr)
            return 127
        argv[0] = found

    proc = subprocess.Popen(argv, cwd=cwd, env=env)
    # SIM_ROOTPID_FILE: where a test's spies stop walking up their ancestors.
    rootpid_file = os.environ.get("SIM_ROOTPID_FILE")
    if rootpid_file:
        with open(rootpid_file, "w") as f:
            f.write(str(proc.pid))
    rc = proc.wait()
    outputs = {}
    for line in open(out_file):
        key, sep, value = line.rstrip("\n").partition("=")
        if sep:
            outputs[key] = value
    state.setdefault("outputs", {})[step_id] = outputs
    json.dump(state, open(state_path, "w"))
    shutil.rmtree(tmp, ignore_errors=True)
    if step.get("continue-on-error") is True:
        return 0
    return rc


if __name__ == "__main__":
    sys.exit(main())
