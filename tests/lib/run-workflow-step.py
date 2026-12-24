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

`if:` is NOT evaluated: the caller picks the steps to run.

Usage: run-workflow-step.py <workflow> <job> <step-id> <state.json> <cwd>
state.json: {"outputs": {step: {k: v}}, "github_env": {k: v},
             "github_path": [dir, ...], "github": {server_url, repository,
             token, default_branch}, "inputs": {name: value}}. Updated in
             place with the step's outputs.
Exit: the step's exit code (0 when continue-on-error), 78 when the step id is
absent from the job, 2 on usage errors.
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
    if step is None or "run" not in step:
        return 78
    state = json.load(open(state_path))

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
