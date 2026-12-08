"""Run the dashboard generator's offline test in CI: escaping, and read-only by default."""

import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def test_dashboard_generator():
    result = subprocess.run(
        ["bash", "scripts/dashboard/generate-dashboard.test.sh"],
        cwd=ROOT, capture_output=True, text=True,
    )
    assert result.returncode == 0, result.stdout + result.stderr
