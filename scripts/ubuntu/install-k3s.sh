#!/usr/bin/env bash
set -euo pipefail

# Installs k3s on the host and configures it for GPU workloads:
#   - Disables Traefik (replaced by nginx-ingress) and built-in local-storage
#   - Deploys local-path-provisioner v0.0.36 explicitly and sets it as default StorageClass
#   - Configures NVIDIA container runtime for containerd
#   - Copies kubeconfig to ~/.kube/config
#   - Waits for node ready
#   - Leaves CoreDNS alone: pods reach host-native services by node IP (see below)
#   - Applies NVIDIA device plugin DaemonSet (pinned v0.18.0, arm64)
#   - Deploys nginx-ingress controller (matches existing NeMo/NIM ingress YAML)
#
# Idempotent: safe to re-run. Skips install if k3s binary already present.

log() { printf "\n\033[1;32m==> %s\033[0m\n" "$*"; }

# ---- Install k3s ----
if [[ -x /usr/local/bin/k3s ]]; then
  log "k3s already installed: $(k3s --version | head -1)"
else
  log "Installing k3s (disable Traefik + built-in local-storage; provisioner deployed explicitly below)..."
  curl -sfL https://get.k3s.io | INSTALL_K3S_EXEC="--disable=traefik --disable=local-storage" sh -
  log "k3s installed: $(k3s --version | head -1)"
fi

# ---- Install helm ----
if command -v helm &>/dev/null; then
  log "helm already installed: $(helm version --short)"
else
  log "Installing helm..."
  # Pinned + checksum-verified release tarball (same pin as mlabs-runner/Dockerfile).
  HELM_VERSION=v3.22.1
  case "$(uname -m)" in
  x86_64) helm_arch=amd64 helm_sha=896cf63684a42a723d61c980369d6e588330927deb13676ca0d85006dd6da0ea ;;
  aarch64 | arm64) helm_arch=arm64 helm_sha=4c29e286b279d170fa048ddfc3e4e83dcd069ca9c52102766ba672d7149e694d ;;
  *) echo "unsupported arch for helm: $(uname -m)" >&2 && exit 1 ;;
  esac
  helm_tmp="$(mktemp -d)"
  curl -fsSLo "${helm_tmp}/helm.tgz" "https://get.helm.sh/helm-${HELM_VERSION}-linux-${helm_arch}.tar.gz"
  echo "${helm_sha}  ${helm_tmp}/helm.tgz" | sha256sum -c -
  tar -xzf "${helm_tmp}/helm.tgz" -C "${helm_tmp}"
  sudo install -m 0755 "${helm_tmp}/linux-${helm_arch}/helm" /usr/local/bin/helm
  rm -rf "${helm_tmp}"
  log "helm installed: $(helm version --short)"
fi

# ---- Set nvidia as the default containerd runtime ----
# k3s auto-detects /usr/bin/nvidia-container-runtime at startup and adds it as
# a named runtimeclass in the generated config.toml. We just need to make it
# the default so GPU-requesting pods get driver injection without runtimeClassName.
# Must be v3 format; config-v3.toml.d/ is the only import path k3s reads.
log "Setting nvidia as default containerd runtime..."
sudo mkdir -p /var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d/
cat <<'EOF' | sudo tee /var/lib/rancher/k3s/agent/etc/containerd/config-v3.toml.d/nvidia-default-runtime.toml >/dev/null
version = 3

[plugins."io.containerd.cri.v1.runtime".containerd]
  default_runtime_name = "nvidia"
EOF
sudo systemctl restart k3s
log "nvidia set as default runtime; k3s restarted."

# ---- Kubeconfig ----
log "Setting up kubeconfig..."
mkdir -p "${HOME}/.kube"
sudo cp /etc/rancher/k3s/k3s.yaml "${HOME}/.kube/config"
sudo chown "$(id -u):$(id -g)" "${HOME}/.kube/config"
chmod 600 "${HOME}/.kube/config"
export KUBECONFIG="${HOME}/.kube/config"

# ---- Wait for node ready ----
log "Waiting for node to become Ready..."
kubectl wait node --all --for=condition=Ready --timeout=120s
kubectl get nodes -o wide

# ---- NVIDIA device plugin (v0.18.0, GB10 / Spark fix) ----
log "Applying NVIDIA device plugin v0.18.0..."
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# REPO_ROOT can be pre-set by the caller (e.g. bootstrap-k3s.yaml SSHes files to /tmp).
REPO_ROOT="${REPO_ROOT:-$(git -C "${SCRIPT_DIR}" rev-parse --show-toplevel 2>/dev/null || echo "${SCRIPT_DIR}/../..")}"
kubectl apply -f "${REPO_ROOT}/dgx/k3s/nvidia-device-plugin.yaml"

# ---- Label node for GPU scheduling ----
log "Labeling node for NVIDIA GPU scheduling..."
kubectl label node "$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')" \
  feature.node.kubernetes.io/pci-10de.present=true --overwrite

# ---- nginx-ingress controller ----
# Use baremetal NodePort manifest — right choice for k3s single-node (no cloud LB).
# Pinned to v1.10.1 (stable arm64 image exists at this tag).
NGINX_INGRESS_VERSION="v1.10.1"
NGINX_INGRESS_URL="https://raw.githubusercontent.com/kubernetes/ingress-nginx/controller-${NGINX_INGRESS_VERSION}/deploy/static/provider/baremetal/deploy.yaml"
log "Deploying nginx-ingress controller ${NGINX_INGRESS_VERSION} (baremetal NodePort)..."
kubectl apply -f "${NGINX_INGRESS_URL}"
log "Waiting for nginx-ingress controller to be ready (up to 3m)..."
kubectl rollout status deployment/ingress-nginx-controller \
  -n ingress-nginx --timeout=180s || log "nginx-ingress not yet ready — may still be pulling image"

# Patch nginx-ingress to bind hostPort 80/443 directly on the node.
# The baremetal NodePort manifest exposes 80→30398 and 443→30876, but NeMo/NIM
# workflows (and deploy_nim.sh) connect to nemo.test:80 with --network=host.
# hostPort binds port 80 on the physical node so runner containers reach it directly.
log "Patching nginx-ingress controller to add hostPort 80/443..."
kubectl patch deployment ingress-nginx-controller -n ingress-nginx --type=json -p='[
  {"op":"add","path":"/spec/template/spec/containers/0/ports/0/hostPort","value":80},
  {"op":"add","path":"/spec/template/spec/containers/0/ports/1/hostPort","value":443}
]'
kubectl rollout status deployment/ingress-nginx-controller \
  -n ingress-nginx --timeout=120s || log "nginx-ingress hostPort rollout still in progress"

# ---- local-path-provisioner (default StorageClass) ----
# Installed explicitly at a pinned version so dynamic PVC provisioning works for
# workloads that create PVCs without a storageClassName (e.g. NIM operator).
# k3s built-in local-storage is disabled above so these don't conflict.
LOCAL_PATH_VERSION="v0.0.36"
LOCAL_PATH_URL="https://raw.githubusercontent.com/rancher/local-path-provisioner/${LOCAL_PATH_VERSION}/deploy/local-path-storage.yaml"
log "Deploying local-path-provisioner ${LOCAL_PATH_VERSION}..."
kubectl apply -f "${LOCAL_PATH_URL}"
kubectl rollout status deployment/local-path-provisioner \
  -n local-path-storage --timeout=60s
log "Setting local-path as the default StorageClass..."
kubectl annotate storageclass local-path \
  storageclass.kubernetes.io/is-default-class=true --overwrite
kubectl get storageclass

# ---- Reaching host-native services from pods ----
# There is deliberately no host.k3s.internal record. k3s CoreDNS keeps its hosts
# entries in the `NodeHosts` key of the kube-system/coredns ConfigMap, which is
# owned by the k3s addon controller (objectset.rio.cattle.io/owner-gvk:
# k3s.cattle.io/v1, Kind=Addon). A `kubectl patch` there survives until the next
# k3s server restart and is then reconciled away — the name resolves right after
# install and silently stops resolving after a reboot, which is how Open WebUI
# lost every DGX Ollama model without an error anyone saw.
#
# Host-native services (Ollama on :11434) are therefore addressed by node IP,
# from the {MACHINE}_HOST_IP org variable, substituted at deploy time. That is
# the same way the model router already reaches the AGX.

# ---- Kubernetes Dashboard ----
K8S_DASHBOARD_VERSION="v2.7.0"
K8S_DASHBOARD_URL="https://raw.githubusercontent.com/kubernetes/dashboard/${K8S_DASHBOARD_VERSION}/aio/deploy/recommended.yaml"
log "Deploying Kubernetes Dashboard ${K8S_DASHBOARD_VERSION}..."
kubectl apply -f "${K8S_DASHBOARD_URL}"
# Grant cluster-admin to both the dashboard SA (for skip-login) and an explicit admin-user
kubectl apply -f - <<EOF
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: kubernetes-dashboard-admin
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: kubernetes-dashboard
    namespace: kubernetes-dashboard
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: admin-user
  namespace: kubernetes-dashboard
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRoleBinding
metadata:
  name: admin-user
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: ClusterRole
  name: cluster-admin
subjects:
  - kind: ServiceAccount
    name: admin-user
    namespace: kubernetes-dashboard
EOF
# Enable skip-login so the dashboard can be accessed without a token
kubectl -n kubernetes-dashboard patch deployment kubernetes-dashboard --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--enable-skip-login"}]'
log "Dashboard deployed at port 8001 (skip-login enabled)."
log "URL: http://localhost:8001/api/v1/namespaces/kubernetes-dashboard/services/https:kubernetes-dashboard:/proxy/"

log "k3s install complete."
NODE_IP=$(kubectl get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}' \
  | tr ' ' '\n' | grep '\.' | head -1)
log "Node IP: ${NODE_IP} — address host-native services (e.g. Ollama :11434) here from pods"
kubectl get nodes -o wide
