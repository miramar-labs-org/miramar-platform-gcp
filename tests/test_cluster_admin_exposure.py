"""The `kubectl proxy` user service stays gone, and the Kubernetes web UI stays locked.

It listened on a loopback port and passed every request to the cluster with the host's admin
kubeconfig, so any local process was cluster admin without logging in. The old
Kubernetes dashboard gave the same access to anything that could reach its cluster address.
"""

import re
import subprocess
from pathlib import Path

import pytest
import yaml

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


def headlamp(kind):
    docs = yaml.safe_load_all((ROOT / "dgx" / "k3s" / "headlamp.yaml").read_text())
    return [d for d in docs if d["kind"] == kind]


def test_headlamp_only_grant_is_view_for_the_viewer_login():
    assert not headlamp("RoleBinding") + headlamp("ClusterRole") + headlamp("Role")
    (binding,) = headlamp("ClusterRoleBinding")
    assert binding["roleRef"]["name"] == "view"
    assert [s["name"] for s in binding["subjects"]] == ["headlamp-viewer"]


def test_headlamp_installs_off_with_tls_and_login():
    (deployment,) = headlamp("Deployment")
    assert deployment["spec"]["replicas"] == 0
    pod = deployment["spec"]["template"]["spec"]
    assert pod["serviceAccountName"] == "headlamp"
    args = " ".join(pod["containers"][0]["args"])
    assert "-tls-cert-path=" in args and "-tls-key-path=" in args
    assert "unsafe-use-service-account-token" not in args and "proxy-auth" not in args


def test_headlamp_is_not_exposed():
    (service,) = headlamp("Service")
    assert service["spec"]["type"] == "ClusterIP"
    assert not headlamp("Ingress")
    (policy,) = headlamp("NetworkPolicy")
    assert policy["spec"]["podSelector"] == {} and policy["spec"]["ingress"] == []
    assert set(policy["spec"]["policyTypes"]) == {"Ingress", "Egress"}


def test_install_removes_the_old_dashboard_and_copies_headlamp():
    script = (ROOT / "scripts" / "ubuntu" / "install-k3s.sh").read_text()
    assert "delete namespace kubernetes-dashboard" in script
    assert "kubernetes/dashboard/" not in script
    for workflow in ("install-k3s.yaml", "bootstrap-k3s.yaml"):
        assert "dgx/k3s/headlamp.yaml" in (ROOT / ".github" / "workflows" / workflow).read_text()
