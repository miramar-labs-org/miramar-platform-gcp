"""The bootstrap script must never open the WIF provider to the whole GitHub org."""

import re
import shutil
import subprocess
from pathlib import Path

import pytest

SCRIPT = Path(__file__).parents[1] / "gcp/bootstrap-miramar-platform.zsh"
LIVE = (
    "assertion.repository == 'miramar-labs-org/miramar-platform-gcp'"
    " && assertion.environment == 'gcp' && assertion.ref == 'refs/heads/main'"
)


def function(name):
    return re.search(rf"^{name}\(\) {{\n.*?^}}\n", SCRIPT.read_text(), re.S | re.M).group(0)


def run(projects, have):
    """Run ensure_wif_provider with a stub gcloud; return the gcloud calls that change things."""
    stub = f"""
GITHUB_OWNER=miramar-labs-org PLATFORM_REPO=miramar-platform-gcp PROJECT_ID=p
WIF_POOL_ID=github-actions WIF_PROVIDER_ID=github PROJECT_NAMES=({projects})
log() {{ : }}
gcloud() {{
  case "$*" in
    *" describe "*) [[ -n "$HAVE" ]] || return 1; print -r -- "$HAVE" ;;
    *) print -r -- "CHANGE $*" >&2 ;;
  esac
}}
"""
    code = stub + function("wif_attribute_condition") + function("ensure_wif_provider")
    result = subprocess.run(
        ["zsh", "-f", "-euc", code + "ensure_wif_provider"],
        env={"HAVE": have, "PATH": "/usr/bin:/bin"}, capture_output=True, text=True, check=True,
    )
    return result.stderr


def test_no_org_wide_condition():
    text = SCRIPT.read_text()
    assert "assertion.repository_owner ==" not in text
    assert "assertion.environment == 'gcp'" in function("wif_attribute_condition")
    assert text.count('--attribute-condition="$want"') == 2


@pytest.mark.skipif(not shutil.which("zsh"), reason="needs zsh")
def test_create_and_reconcile():
    created = run("", "")
    assert "create-oidc" in created and f"--attribute-condition={LIVE}" in created
    reset = run("", "assertion.repository_owner == 'miramar-labs-org'")
    assert "update-oidc" in reset and f"--attribute-condition={LIVE}" in reset
    assert run("", LIVE) == ""
    assert (
        f"({LIVE}) || (assertion.repository == 'miramar-labs-org/app' && assertion.ref == 'refs/heads/main')"
        in run("app", "")
    )
