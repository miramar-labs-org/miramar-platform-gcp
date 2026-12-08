"""The `kubectl proxy` user service stays gone, and the Kubernetes dashboard stays locked.

It listened on a loopback port and passed every request to the cluster with the host's admin
kubeconfig, so any local process was cluster admin without logging in. The dashboard gave the same access to
anything that could reach its cluster address.
"""

import re
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
UNITS = ROOT / "dgx" / "systemd"  # shared by the DGX and the AGX
SCRIPTS = sorted(
    script
    for host in ("dgx", "agx")
    for script in (ROOT / host / "systemd").glob("*.sh")
    if "SERVICES=(" in script.read_text()
)
# Split so this file does not match its own search.
PROXY = r"kubectl[^|;&]*[[:space:]]pro" + r"xy([[:space:]]|$)|localhost:80" + "01/api"


def test_service_scripts_exist():
    assert len(SCRIPTS) >= 8, "service scripts not found; the check below would pass vacuously"


@pytest.mark.parametrize("script", SCRIPTS, ids=lambda p: str(p.relative_to(ROOT)))
def test_listed_services_have_a_unit(script):
    for services in re.findall(r"SERVICES=\(([^)]*)\)", script.read_text()):
        missing = [s for s in services.split() if not (UNITS / f"{s}.service").is_file()]
        assert not missing, f"{script.name} lists services with no unit file: {missing}"


def test_nothing_runs_or_links_to_kubectl_proxy():
    hits = subprocess.run(
        ["git", "grep", "--untracked", "-nIE", PROXY, "--", ":!docs/superpowers"],
        cwd=ROOT, capture_output=True, text=True,
    )
    assert hits.returncode == 1, hits.stdout or hits.stderr


def test_dashboard_installs_locked_and_switched_off():
    script = (ROOT / "scripts" / "ubuntu" / "install-k3s.sh").read_text()
    code = "\n".join(line for line in script.splitlines() if not line.lstrip().startswith("#"))
    assert "--enable-skip-login" not in code
    assert "cluster-admin" not in code
    assert "scale deployment kubernetes-dashboard --replicas=0" in code
