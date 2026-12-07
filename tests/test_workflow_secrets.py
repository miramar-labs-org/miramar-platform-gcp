"""Every workflow job that reads a secret must name a protected environment.

Repo and org secrets can be read by a workflow pushed to any branch. Environment secrets limited to
main can't. Jobs that predate this rule are listed in unprotected_secret_jobs.txt, which may only
shrink.
"""

import os
import re
import subprocess
from pathlib import Path

import pytest
import yaml

ROOT = Path(__file__).resolve().parent.parent
BASELINE = Path(__file__).with_name("unprotected_secret_jobs.txt")
# Environments that accept only main and need a reviewer.
PROTECTED = {"gcp", "provision"}
NOT_SECRET = re.compile(r"GITHUB_TOKEN|\w+_CLIENT_ID")
# A quoted string inside an expression may contain "}}".
EXPRESSION = re.compile(r"\$\{\{((?:'[^']*'|[^'])*?)\}\}")
SECRET = re.compile(r"\bsecrets\s*\.\s*(\w+)", re.IGNORECASE)
# Any other use of the secrets context hides which secret is read.
OPAQUE = re.compile(r"\bsecrets\b(?!\s*\.\s*\w)", re.IGNORECASE)


def strings(node):
    if isinstance(node, dict):
        for key, value in node.items():
            yield from strings(key)
            yield from strings(value)
    elif isinstance(node, list):
        for value in node:
            yield from strings(value)
    elif isinstance(node, str):
        yield node


def secrets_in(node):
    found = set()
    for text in (e for s in strings(node) for e in EXPRESSION.findall(s)):
        found |= {s.upper() for s in SECRET.findall(text) if not NOT_SECRET.fullmatch(s.upper())}
        if OPAQUE.search(text):
            found.add("*")
    return found


def unprotected(name, workflow):
    """Return 'file job SECRET' for each secret a job reads without a protected environment."""
    shared = secrets_in({k: v for k, v in workflow.items() if k != "jobs"})
    hits = {f"{name} (workflow) {s}" for s in shared}
    for job_id, job in workflow["jobs"].items():
        environment = job.get("environment")
        if isinstance(environment, dict):
            environment = environment.get("name")
        if environment in PROTECTED:
            continue
        found = secrets_in(job)
        if job.get("secrets") == "inherit":
            found.add("*")
        hits |= {f"{name} {job_id} {s}" for s in found}
    return hits


def entries(text):
    return {line for line in text.splitlines() if line and not line.startswith("#")}


def test_no_new_job_reads_a_secret_outside_a_protected_environment():
    files = sorted((ROOT / ".github/workflows").glob("*.y*ml"))
    assert files
    actual = set().union(*(unprotected(f.name, yaml.safe_load(f.read_text())) for f in files))
    known = entries(BASELINE.read_text())
    assert sorted(actual - known) == [], "give these jobs a protected environment"
    assert sorted(known - actual) == [], f"fixed: delete these lines from {BASELINE.name}"


def test_baseline_only_shrinks():
    base = os.environ.get("BASE_SHA")
    if not base:
        pytest.skip("BASE_SHA is set only in PR checks")
    path = BASELINE.relative_to(ROOT)
    listed = subprocess.run(
        ["git", "ls-tree", "--name-only", base, "--", str(path)],
        cwd=ROOT, check=True, capture_output=True, text=True,
    ).stdout
    if not listed:
        pytest.skip("the base branch has no baseline yet")
    before = subprocess.run(
        ["git", "show", f"{base}:{path}"], cwd=ROOT, check=True, capture_output=True, text=True
    ).stdout
    assert sorted(entries(BASELINE.read_text()) - entries(before)) == []


@pytest.mark.parametrize(
    "job, expected",
    [
        ({"steps": [{"run": "x", "env": {"K": "${{ secrets.HF_TOKEN }}"}}]}, {"w.yaml j HF_TOKEN"}),
        ({"env": {"K": "${{ secrets.hf_token }}"}}, {"w.yaml j HF_TOKEN"}),
        ({"env": {"K": "${{ secrets['HF_TOKEN'] }}"}}, {"w.yaml j *"}),
        ({"env": {"K": "${{ toJSON(secrets) }}"}}, {"w.yaml j *"}),
        ({"env": {"K": "${{ toJSON(secrets.*) }}"}}, {"w.yaml j *"}),
        ({"env": {"K": "${{ join(secrets.*, ',') }}"}}, {"w.yaml j *"}),
        ({"env": {"K": "${{ format('{0}}}', secrets) }}"}}, {"w.yaml j *"}),
        ({"env": {"K": "${{ secrets . HF_TOKEN }}"}}, {"w.yaml j HF_TOKEN"}),
        ({"steps": [{"run": "echo 'needs secrets (see docs)'"}]}, set()),
        ({"uses": "./.github/workflows/x.yaml", "secrets": "inherit"}, {"w.yaml j *"}),
        ({"environment": "github-pages", "env": {"K": "${{ secrets.A_KEY }}"}}, {"w.yaml j A_KEY"}),
        ({"environment": "${{ inputs.env }}", "env": {"K": "${{ secrets.A_KEY }}"}}, {"w.yaml j A_KEY"}),
        ({"environment": "gcp", "env": {"K": "${{ secrets.A_KEY }}"}}, set()),
        ({"environment": {"name": "gcp"}, "env": {"K": "${{ secrets.A_KEY }}"}}, set()),
        ({"env": {"K": "${{ secrets.GITHUB_TOKEN }}", "I": "${{ secrets.X_CLIENT_ID }}"}}, set()),
    ],
)
def test_detection(job, expected):
    assert unprotected("w.yaml", {"jobs": {"j": job}}) == expected


def test_workflow_level_secret_is_always_flagged():
    workflow = {"env": {"K": "${{ secrets.A_KEY }}"}, "jobs": {"j": {"environment": "gcp"}}}
    assert unprotected("w.yaml", workflow) == {"w.yaml (workflow) A_KEY"}
