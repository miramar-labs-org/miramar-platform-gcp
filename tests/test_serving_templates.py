"""Serving project repos are config only, and the retired serving GitHub App stays gone.

A serving template that carries a workflow or a secret puts a credential in every project repo
created from it. Serving builds and deploys belong in this repo.
"""

import re
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
TEMPLATES = sorted((ROOT / "templates").glob("new-project-serving-*"))
ALLOWED_FILES = {"CLAUDE.md", "README.md", "serving-config.yaml", "smoke_test_prompts.jsonl"}
SECRET_REFERENCE = re.compile(
    r"secrets\.[A-Za-z_]|\b[A-Z][A-Z0-9_]*_(?:TOKEN|PAT|API_KEY|APP_KEY|SSH_KEY)\b|PRIVATE KEY"
)
# Split so this file does not match its own search.
RETIRED_APP = "miramar-serving" + "-app|SERVING" + "_APP_"


def tracked_files(path):
    out = subprocess.run(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "--", str(path)],
        cwd=ROOT, check=True, capture_output=True, text=True,
    ).stdout
    return [ROOT / line for line in out.splitlines() if (ROOT / line).is_file()]


def test_serving_templates_exist():
    assert TEMPLATES, "no serving templates found; the checks below would pass vacuously"


@pytest.mark.parametrize("template", TEMPLATES, ids=lambda p: p.name)
def test_template_is_config_only(template):
    files = {str(f.relative_to(template)) for f in tracked_files(template)}
    assert files == ALLOWED_FILES


@pytest.mark.parametrize("template", TEMPLATES, ids=lambda p: p.name)
def test_template_references_no_secret(template):
    hits = [
        f"{f.relative_to(ROOT)}: {m.group()}"
        for f in tracked_files(template)
        for m in SECRET_REFERENCE.finditer(f.read_text())
    ]
    assert hits == []


def test_retired_serving_app_is_not_referenced():
    result = subprocess.run(
        ["git", "grep", "--untracked", "-nE", RETIRED_APP], cwd=ROOT, capture_output=True, text=True
    )
    assert result.returncode in (0, 1), result.stderr
    assert result.stdout == ""
