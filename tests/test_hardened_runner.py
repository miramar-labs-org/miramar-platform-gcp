"""Jobs on the hardened runner stay apart from the live one and off pull requests."""

from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
LABEL = "dgx-hardened-test"


def test_only_the_breakout_test_uses_the_test_runner():
    users = {
        path.name
        for path in (ROOT / ".github/workflows").glob("*.y*ml")
        for job in yaml.safe_load(path.read_text())["jobs"].values()
        if LABEL in str(job.get("runs-on"))
    }
    assert users == {"runner-breakout-test.yaml"}


def test_breakout_test_is_started_by_hand_only():
    workflow = yaml.safe_load((ROOT / ".github/workflows/runner-breakout-test.yaml").read_text())
    # PyYAML reads a bare "on" key as True.
    assert list(workflow[True]) == ["workflow_dispatch"]


def test_installer_uses_the_test_label_and_no_default_labels():
    script = (ROOT / "dgx/hardened-runner/install.sh").read_text()
    assert f"labels={LABEL}\n" in script
    assert "--no-default-labels" in script
