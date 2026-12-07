# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

Infrastructure and CI/CD tooling for the Miramar platform on GCP. It provisions a single GCP project (`miramar-platform`) containing a shared GKE Standard cluster, Artifact Registry, Workload Identity Federation for keyless GitHub Actions auth, and supporting resources. It also contains Docker images and a launch script for self-hosted GitHub Actions runners.

## Platform topology

Runner labels: `wsl2` (amd64 laptop), `dgx` (arm64 DGX Spark), `agx` (arm64 AGX Orin). See global CLAUDE.md for hardware specs.

**GCP:** single project `miramar-platform` — GKE cluster (`miramar-shared-gke`), Artifact Registry (`apps`), WIF for keyless GitHub Actions auth.
**GHCR:** `ghcr.io/miramar-labs-org` — hosts `mlabs-runner` and app images.

## Directory layout

```
gcp/               # GCP provisioning scripts
  terraform/       # GKE cluster + node pool + Artifact Registry (Terraform)
  terraform-gpu/   # Transient GPU node pool (separate Terraform root module)
scripts/
  gcp/             # Utility GCP scripts
  gha/             # GHA runner launch script
  ubuntu/          # Host setup scripts
  security/        # scan-actions-risk.sh, repo-security-check.sh, gitleaks.sh (pinned secret scanner), install-secret-hook.sh
  dashboard/       # generate-dashboard.sh (GitHub Pages platform dashboard)
  nsight/          # export-report.sh (Nsight archive helper; ~/bin/nsight-export-report symlinks here) + gpu-bench.py
gke/               # GKE workload manifests/values (gateway, model-router, nsight, openwebui)
kfp-images/        # KFP base image Dockerfiles (cpu, gpu)
templates/         # new-project-* scaffolds used by Create Project (15 types)
mlabs-runner/      # Docker image for self-hosted GHA runners
nsight-ape-webhook/ # Mutating admission webhook: reconciles Nsight injection (privileged) with PSS-hardened KFP step pods
dgx/               # DGX Spark host config and local tooling
  k3s/             # k3s workload manifests + deploy/verify scripts (NeMo, NIM, MLflow, Qdrant, Kubeflow, Nsight)
  ollama/          # Ollama deploy/undeploy scripts and model catalog
  hardened-runner/ # Sandboxed GHA runner in testing: install/uninstall scripts, service, break-out test
  systemd/         # Systemd user service unit files + install/uninstall scripts
agx/               # AGX Orin host config (legacy — AGX is Ollama-only, see docs/agx.md)
  k3s/             # NeMo hosts file and AGX-specific configs (unused; kept for restore)
  ollama/          # Ollama deploy/undeploy scripts (NIM conflict check omitted — verify arm64 support per model)
wsl2/              # WSL2 host config and bootstrap scripts
  README.md           # Operator quickstart for WSL2 provisioning
  TECHNICAL.md        # Source of truth for template builds, lifecycle, on-demand SSH, and troubleshooting
win/               # Windows SSH tunnel profiles (Bitvise)
  README.md           # How to import and use the tunnel profiles
  dgx.tlp            # Bitvise profile: DGX Spark tunnels (ports 8001/8080/8082/8888/5000/8890/11434/6333/6334/8889/13001/8084/5432)
  agx.tlp            # Bitvise profile: AGX Orin tunnels (+1 offset ports)

docs/              # Architecture and runbooks
  index.md         # Source-of-truth map for docs and runbooks
  configuration.md # GitHub secrets, variables, and host env vars
  runners.md       # Self-hosted runner image and launch scripts
  gcp.md           # GCP bootstrap, Terraform, WIF, and state storage
  workflows.md     # Workflow catalog
  dgx.md           # DGX local AI stack operations
  nsight.md        # GPU profiling manual — Nsight Systems + Compute, flags, scenarios
  ssh-runbook.md   # Full SSH mesh topology and troubleshooting
.github/workflows/ # CI/CD workflows
```

## Key scripts

| Script                                            | Purpose                                                                                                                                       |
| ------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------- |
| `gcp/bootstrap-miramar-platform.zsh`              | One-time local setup — project creation, billing, APIs, WIF pool/provider, service accounts, IAM                                              |
| `gcp/create-miramar-platform.zsh`                 | K8s-only setup — AR IAM bindings, namespaces, resource quotas, RBAC                                                                           |
| `scripts/gha/sync-github-tf-vars.sh`              | Sync `gcp/terraform/terraform.tfvars` → GitHub org variables. Never edit GitHub vars directly — edit tfvars and re-sync.                      |
| `scripts/gha/launch-runner.sh` / `stop-runner.sh` | Start / gracefully stop+deregister the mlabs-runner container. Idempotent.                                                                    |
| `scripts/gha/flush-queues.sh`                     | Cancel all in-progress, queued, and waiting workflow runs                                                                                     |
| `scripts/nsight/export-report.sh`                 | Get an Nsight profile into `~/shared/nsight/`. `--tool systems` (default): drive an Nsight Operator coordinator session, pull the `.nsys-rep` from MinIO, verify. `--tool compute`: run host `ncu` (ad-hoc, no operator) → verified `.ncu-rep`. `~/bin/nsight-export-report` is a symlink to this. |
| `scripts/nsight/gpu-bench.py`                     | The committed GPU smoke workload for both Nsight paths. Bare invocation = short iteration-bounded run (the default `--tool compute` target); `--submit` runs the same function in-cluster as a labelled KFP stage for Nsight Systems. See `docs/nsight.md`. |
| `dgx/systemd/install.sh` / `uninstall.sh`         | Install or remove the ten systemd user services. DGX runs all of them; on AGX only `mlabs-runner` + `jupyterlab` are enabled (no k3s)         |
| `wsl2/bootstrap.sh`                               | One-time setup for a fresh WSL2 template base. Run inside the clean template before exporting.                                                |
| `wsl2/rebuild-template.ps1`                       | Rebuild the configured template tarball. Params: `-SmbPassword` (required). Run after changing `bootstrap.sh` or rotating the Samba password. |
| `wsl2/firstboot.sh`                               | One-shot provisioning inside a new distro via `wsl -d NAME --user root -- bash`. Sets hostname, sshd port, calls `setup-shared-ssh.sh`.       |
| `wsl2/setup-shared-ssh.sh`                        | Mounts `//DGX/shared` at `~/shared-dgx`; gives the distro its own SSH key and a local `~/.ssh` (no keys in the share). Idempotent.            |
| `wsl2/probe-ssh-ports.ps1`                        | Find a safe sshd port before provisioning. Usage: `.\probe-ssh-ports.ps1 -Distro dev -StartPort 2222 -EndPort 2299`                           |

GCP zsh scripts require `gcloud` on `$PATH` with an active authenticated session. `create-miramar-platform.zsh` additionally requires `kubectl`.

Run order for a fresh environment: `bootstrap-miramar-platform.zsh` → set GitHub secrets → run **GCP Platform Create** workflow.

## Terraform

Two root modules — keep them separate, they must never share state.

**`gcp/terraform/`** — manages the GKE cluster, node pool (`default-pool`), and Artifact Registry repo. IAM and WIF are handled by the bootstrap script and are intentionally outside Terraform.

**Source of truth: `gcp/terraform/terraform.tfvars`** — all platform config values live here. GitHub org variables are synced from this file via `scripts/gha/sync-github-tf-vars.sh`. Never edit GitHub vars directly; edit tfvars and re-sync.

```sh
# After editing terraform.tfvars:
./scripts/gha/sync-github-tf-vars.sh

# Local plan/apply (bucket must exist first):
cd gcp/terraform
terraform init -backend-config="bucket=miramar-platform-cluster-state"
terraform plan -var-file=terraform.tfvars
terraform apply -var-file=terraform.tfvars
```

State is stored in GCS at `gs://miramar-platform-cluster-state/terraform/state/`. `GKE_STATE_BUCKET` is the one GitHub variable not in tfvars (it is the backend config itself).

**`gcp/terraform-gpu/`** — manages the transient `gpu-pool` GPU node pool only. Separate state at `gs://miramar-platform-cluster-state/terraform/gpu-state/`. Config in `gcp/terraform-gpu/gpu.tfvars`.

**Note:** the mlabs-runner Docker image has Terraform pre-installed via the Hashicorp apt repo. The `hashicorp/setup-terraform` action is intentionally not used (requires Node.js).

## Platform lifecycle workflows

Bootstrap is run **locally** (not via workflow) — requires an active gcloud session:

```sh
zsh ./gcp/bootstrap-miramar-platform.zsh 2>&1 | tee /tmp/bootstrap.log
```

Output includes `WIF_PROVIDER` (org-level secret) and `GCP_SERVICE_ACCOUNT` (repo-level secret). All workflows use WIF from that point on.

Org-level variables synced from `terraform.tfvars`: `GCP_PROJECT_ID`, `GKE_CLUSTER_NAME`, `GKE_ZONE`, `GCP_REGION`, `GAR_REPO`. `GKE_STATE_BUCKET` is set manually.

`workflow_dispatch` workflows in `.github/workflows/` — full input/output details in `docs/workflows.md`:

| Workflow                     | File                                | Purpose                                                              |
| ---------------------------- | ----------------------------------- | -------------------------------------------------------------------- |
| GCP Platform Create          | `gcp-platform-create.yaml`          | `terraform apply` (GKE + AR), K8s namespaces + RBAC, Nsight Operator |
| GCP Platform Destroy         | `gcp-platform-destroy.yaml`         | `terraform destroy`, gcloud fallback, optionally delete project       |
| GKE Expand                   | `gke-expand.yaml`                   | Snapshot pool state to GCS, scale up node count                      |
| GKE Restore                  | `gke-restore.yaml`                  | Read saved state from GCS, restore node count                        |
| GKE Expand GPU               | `gke-expand-gpu.yaml`               | Add transient GPU node pool via `terraform-gpu/`                     |
| GKE Restore GPU              | `gke-restore-gpu.yaml`              | Remove GPU node pool via `terraform destroy` in `terraform-gpu/`     |
| Find GPU Capacity            | `find-gpu-capacity.yaml`            | Probe GPU availability; top 5 cheapest with [USE NOW] / [REQUEST QUOTA FIRST] |
| K3s Install                  | `install-k3s.yaml`                  | Install k3s + NVIDIA device plugin + nginx-ingress; sets `{MACHINE}_K3S_ACTIVE` |
| K3s Uninstall                | `uninstall-k3s.yaml`                | Run `k3s-uninstall.sh`, remove kubeconfig; clears `{MACHINE}_K3S_ACTIVE` |
| K3s Bootstrap                | `bootstrap-k3s.yaml`                | One-shot fresh-host bootstrap: k3s install → NeMo → MLflow → Qdrant → KFP; NIM/Ollama deployed separately |
| NeMo Deploy                  | `deploy-nemo.yaml`                  | Install NeMo + Volcano via Helm; sets `{MACHINE}_NEMO_ACTIVE`        |
| NeMo Undeploy                | `undeploy-nemo.yaml`                | Uninstall NeMo + Volcano; deletes postgres PVCs first                |
| NIM Deploy                   | `deploy-nim.yaml`                   | Deploy NIM via NeMo API; swaps existing; rollback on failure         |
| NIM Undeploy                 | `undeploy-nim.yaml`                 | Undeploy NIM; 404 is no-op; clears `CURRENT_NIM_MODEL`               |
| Qdrant Deploy                | `deploy-qdrant.yaml`                | Deploy Qdrant into k3s `qdrant-system`; sets `{MACHINE}_QDRANT_ACTIVE` |
| Qdrant Undeploy              | `undeploy-qdrant.yaml`              | Remove Qdrant namespace; clears `{MACHINE}_QDRANT_ACTIVE`            |
| Postgres Deploy              | `deploy-postgres.yaml`              | Deploy Postgres into k3s `postgres-system`; optionally provisions a consumer DB/role; sets `{MACHINE}_POSTGRES_ACTIVE` |
| Postgres Undeploy            | `undeploy-postgres.yaml`            | Remove Postgres Deployment/Service/PVC (namespace optional); clears `{MACHINE}_POSTGRES_ACTIVE` |
| Model Router Deploy          | `deploy-model-router.yaml`          | Deploy LiteLLM proxy into k3s `model-router` (dgx/agx) or GKE (gke); sets `{MACHINE}_OPENWEBUI_API_URL` or `GKE_MODEL_ROUTER_ACTIVE` |
| Model Router Undeploy        | `undeploy-model-router.yaml`        | Remove model-router namespace; clears `{MACHINE}_OPENWEBUI_API_URL` or `GKE_MODEL_ROUTER_ACTIVE` |
| GKE Gateway Deploy           | `deploy-gke-gateway.yaml`           | Apply Gateway + HTTPRoute on GKE; exposes `https://api.miramar-labs.com/v1`; sets `GKE_GATEWAY_ACTIVE` + `GKE_GATEWAY_URL`; called automatically by GKE serving deploy |
| GKE Gateway Undeploy         | `undeploy-gke-gateway.yaml`         | Remove Gateway + HTTPRoute; stops LB billing; clears `GKE_GATEWAY_ACTIVE` + `GKE_GATEWAY_URL`; called automatically by GKE serving undeploy |
| Open WebUI Deploy            | `deploy-openwebui.yaml`             | Deploy Open WebUI on DGX/AGX/GKE; wires active serving backend      |
| Open WebUI Undeploy          | `undeploy-openwebui.yaml`           | Remove Open WebUI; stops portfwd; clears `{MACHINE}_OPENWEBUI_ACTIVE` |
| Nsight Operator Deploy       | `deploy-nsight-operator.yaml`       | Install Nsight Operator via Helm; deploy `nsight-ape-webhook` + relax kubeflow PSA `enforce`→`privileged` (`relax_kubeflow_psa`) **only where `nsight-injector.privileged=true`** (AGX); skipped and torn down where `false` (DGX); sets `{MACHINE}_NSIGHT_OPERATOR_ACTIVE` |
| Nsight Operator Undeploy     | `undeploy-nsight-operator.yaml`     | Helm uninstall Nsight Operator; delete `nsight-ape-webhook` (cluster-scoped MWC); restore kubeflow PSA `enforce`→`baseline`; clears `{MACHINE}_NSIGHT_OPERATOR_ACTIVE` |
| Nsight Operator Deploy GKE   | `deploy-nsight-operator-gke.yaml`   | Install Nsight Operator on GKE; dynamic PVC; wsl2 runner             |
| Nsight Operator Undeploy GKE | `undeploy-nsight-operator-gke.yaml` | Helm uninstall Nsight Operator from GKE; clears `GKE_NSIGHT_OPERATOR_ACTIVE` |
| MLflow Deploy                | `deploy-mlflow.yaml`                | Deploy MLflow + MinIO into mlflow-system; sets `{MACHINE}_MLFLOW_ACTIVE` |
| MLflow Undeploy              | `undeploy-mlflow.yaml`              | Remove MLflow, MinIO, and mlflow-system namespace                    |
| Redeploy MLflow              | `redeploy-mlflow.yaml`              | Config-only MLflow update (`helm upgrade --reuse-values`); skips the NeMo integration in MLflow Deploy |
| Build KFP Base Images        | `build-kfp-base-images.yaml`        | Build kfp-base-cpu + kfp-base-gpu base images; push to GHCR; input: `image: cpu \| gpu \| both` |
| Build KFP arm64 Images       | `build-kfp-arm64.yaml`              | Build 13 KFP arm64 images on DGX; optional single-component rebuild  |
| Kubeflow Deploy              | `deploy-kubeflow.yaml`              | Deploy KFP standalone; patch 13 deployments with arm64 images        |
| Kubeflow Undeploy            | `undeploy-kubeflow.yaml`            | Remove KFP and cluster-scoped resources; clears `{MACHINE}_KFP_ACTIVE` |
| Create Project               | `create-project.yaml`               | Create platform repo (15 types: default/kfp/ft-eval/nemo-ft-eval/sequence-classify/serving-vllm/serving-nim/serving-llm-nim/serving-trt-fp8/serving-trt-engine/serving-triton-vllm/serving-triton-trtllm/kfp-rag/kfp-eval/kfp-nemo-curator); `serving-*` types are paused and refused; opens blog draft PR |
| Delete Project               | `delete-project.yaml`               | Permanently delete a platform repo; double-entry confirmation guard  |
| Deploy Platform Dashboard    | `deploy-dashboard.yaml`             | Build + deploy GitHub Pages dashboard; runs hourly + on workflow_run |
| List Blog Posts              | `list-blog-posts.yaml`              | List live posts and open draft PRs in the blog repo                  |
| Delete Blog Post             | `delete-blog-post.yaml`             | Delete a blog post by filename; close draft PR + branch              |
| Ollama Deploy                | `deploy-ollama.yaml`                | Pull + load Ollama model; rollback on failure; sets `{MACHINE}_OLLAMA_ACTIVE` |
| Ollama Undeploy              | `undeploy-ollama.yaml`              | Unload Ollama from GPU; clears `{MACHINE}_OLLAMA_ACTIVE`             |
| Ollama Update                | `update-ollama.yaml`                | Install/upgrade Ollama on target host; writes `OLLAMA_VERSION`       |
| Build MLABS Runner           | `build-mlabs-runner.yml`            | Build + push multi-arch mlabs-runner image to GHCR                   |
| Build Nsight APE Webhook Image | `build-nsight-ape-webhook.yml`    | Build + push multi-arch `nsight-ape-webhook` image to GHCR (mutating webhook that reconciles Nsight injection with PSS-hardened KFP pods) |
| Repo Code Quality            | `repo-quality-manual.yaml`          | Run formatters/linters in check mode (or `fix_mode=true`)            |
| PR Checks                    | `pr-checks.yaml`                    | Runs on every PR to `main`; fails on a feature-branch `push` trigger, a broken local doc link, a secret in the files or commits, or a failing test in `tests/` |
| Runner Breakout Test         | `runner-breakout-test.yaml`         | Try to break out of the hardened DGX runner (`dgx/hardened-runner/`, label `dgx-hardened-test`); fails if any attempt works |
| Hardened Runner CI           | `hardened-runner-ci.yaml`           | On PRs that change `dgx/hardened-runner/`: install it on a GitHub-hosted machine and run the break-out test in its sandbox |
| Org Traffic Report           | `org-traffic-report.yaml`           | Daily cron (13:00 UTC) + dispatch; runs `scripts/org-traffic-report.sh` (Slack traffic digest) |

**Platform state repo variables** (NIM/Ollama current model + VRAM, read by dashboard):

| Variable                     | Set by              | Cleared by                              | Default |
| ---------------------------- | ------------------- | --------------------------------------- | ------- |
| `CURRENT_NIM_MODEL`          | NIM Deploy (dgx)    | NIM Undeploy, NIM Deploy rollback       | `none`  |
| `CURRENT_OLLAMA_MODEL`       | Ollama Deploy (dgx) | Ollama Undeploy, Ollama Deploy rollback, serving-xxx deploy (dgx job) | `none`  |
| `CURRENT_NIM_VRAM_GB`        | NIM Deploy (dgx)    | NIM Undeploy, NIM Deploy rollback       | `0`     |
| `CURRENT_OLLAMA_VRAM_GB`     | Ollama Deploy (dgx) | Ollama Undeploy, Ollama Deploy rollback, serving-xxx deploy (dgx job) | `0`     |
| `CURRENT_OLLAMA_MODEL_AGX`   | Ollama Deploy (agx) | Ollama Undeploy (agx), rollback, serving-xxx deploy (agx job) | `none`  |
| `CURRENT_OLLAMA_VRAM_GB_AGX` | Ollama Deploy (agx) | Ollama Undeploy (agx), rollback, serving-xxx deploy (agx job) | `0`     |

**Active state org variables** (drive the green/red dashboard badges; seed with `gh api` on fresh install):

| Variable                     | Set to `true` by                                | Set to `false` by               |
| ---------------------------- | ----------------------------------------------- | ------------------------------- |
| `DGX_K3S_ACTIVE`             | K3s Install (dgx)                               | K3s Uninstall (dgx)             |
| `DGX_NEMO_ACTIVE`            | NeMo Deploy (dgx)                               | NeMo Undeploy (dgx)             |
| `DGX_MLFLOW_ACTIVE`          | MLflow Deploy (dgx)                             | MLflow Undeploy (dgx)           |
| `DGX_QDRANT_ACTIVE`          | Qdrant Deploy (dgx)                             | Qdrant Undeploy (dgx)           |
| `DGX_POSTGRES_ACTIVE`        | Postgres Deploy (dgx)                           | Postgres Undeploy (dgx)         |
| `DGX_KFP_ACTIVE`             | Kubeflow Deploy (dgx)                           | Kubeflow Undeploy (dgx)         |
| `DGX_NSIGHT_OPERATOR_ACTIVE` | Nsight Operator Deploy (dgx)                    | Nsight Operator Undeploy (dgx)  |
| `GKE_NSIGHT_OPERATOR_ACTIVE` | Nsight Operator Deploy GKE; GCP Platform Create | Nsight Operator Undeploy GKE    |
| `DGX_OLLAMA_ACTIVE`          | Ollama Deploy (dgx)                             | Ollama Undeploy (dgx), rollback, serving-xxx deploy (dgx job) |
| `AGX_OLLAMA_ACTIVE`          | Ollama Deploy (agx)                             | Ollama Undeploy (agx), rollback, serving-xxx deploy (agx job) |
| `DGX_OPENWEBUI_ACTIVE`       | Open WebUI Deploy (dgx)                         | Open WebUI Undeploy (dgx)       |
| `GKE_OPENWEBUI_ACTIVE`       | Open WebUI Deploy (gke)                         | Open WebUI Undeploy (gke)       |
| `GKE_GPU_POOL_ACTIVE`        | GKE Expand GPU                                  | GKE Restore GPU                 |
| `GKE_MODEL_ROUTER_ACTIVE`    | Model Router Deploy (gke)                       | Model Router Undeploy (gke), GCP Platform Destroy |
| `GKE_GATEWAY_ACTIVE`         | GKE Gateway Deploy                              | GKE Gateway Undeploy, GCP Platform Destroy |

`AGX_OLLAMA_ACTIVE` is the only AGX badge the dashboard reads — the AGX is an Ollama-only model runner (`docs/agx.md`). The `AGX_K3S_ACTIVE` / `AGX_NEMO_ACTIVE` / `AGX_MLFLOW_ACTIVE` / `AGX_QDRANT_ACTIVE` / `AGX_POSTGRES_ACTIVE` / `AGX_KFP_ACTIVE` / `AGX_NSIGHT_OPERATOR_ACTIVE` / `AGX_OPENWEBUI_ACTIVE` / `CURRENT_NIM_*_AGX` variables still exist and are still written if you point a workflow at `runner: agx`, but nothing renders them.

**GKE Gateway URL org variable** (set by Gateway deploy; read by external clients):

| Variable | Set by | Cleared by | Default |
|---|---|---|---|
| `GKE_GATEWAY_URL` | GKE Gateway Deploy (`https://api.miramar-labs.com/v1`) | GKE Gateway Undeploy, GCP Platform Destroy | `""` |

**Open WebUI backend URL org variables** (set by model router deploy/undeploy; the `serving-xxx` entries in these tables are paused until serving deploys run from this repo, see `docs/workflows.md`):

| Variable               | Set by                        | Cleared by                             | Default |
| ---------------------- | ----------------------------- | -------------------------------------- | ------- |
| `DGX_OPENWEBUI_API_URL` | serving-xxx deploy (dgx job); Model Router Deploy (dgx) | serving-xxx undeploy (dgx job) → `""`; Model Router Undeploy (dgx) → `""` | `""`    |
| `AGX_OPENWEBUI_API_URL` | serving-xxx deploy (agx job); Model Router Deploy (agx) | serving-xxx undeploy (agx job) → `""`; Model Router Undeploy (agx) → `""` | `""`    |
| `GKE_OPENWEBUI_API_URL` | serving-xxx deploy (gke job)                            | serving-xxx undeploy (gke job) → `""`                                     | `""`    |

When a serving project or the model router deploys, it sets `{MACHINE}_OPENWEBUI_API_URL` to the in-cluster backend URL and (if `{MACHINE}_OPENWEBUI_ACTIVE=true`) triggers `deploy-openwebui.yaml` to repoint the running UI. When undeployed, it clears the URL to `""` and triggers a redeploy, reverting Open WebUI to Ollama-only.

The model router (`deploy-model-router.yaml`) sets this URL to `http://model-router.model-router.svc.cluster.local:8000/v1` — a single stable endpoint that routes to all registered backends by `model` name. See `dgx/k3s/model-router/litellm-config.yaml` for the routing table.

**GCP pool org variables** (drive the CPU/GPU pool badges on the dashboard):

| Variable              | Set by                                                     | Cleared by                                        | Default |
| --------------------- | ---------------------------------------------------------- | ------------------------------------------------- | ------- |
| `GKE_CLUSTER_ACTIVE`  | GCP Platform Create                                        | GCP Platform Destroy (resets to `false`)          | `false` |
| `GKE_NODE_COUNT`      | GKE Expand (value: target node count)                      | GKE Restore (resets to `1`), GCP Platform Destroy | `1`     |
| `GKE_GPU_POOL_ACTIVE` | GKE Expand GPU                                             | GKE Restore GPU, GCP Platform Destroy             | `false` |
| `GKE_GPU_TYPE`        | GKE Expand GPU (value: accelerator type, e.g. `nvidia-l4`) | GKE Restore GPU, GCP Platform Destroy             | `none`  |

**Org-level variables required for AGX:**

| Variable           | Value       | Notes                       |
| ------------------ | ----------- | --------------------------- |
| `AGX_HOST_IP`      | `<orin IP>` | Parallel to `DGX_HOST_IP`   |
| `AGX_HOST_USER`    | `aaron`     | Parallel to `DGX_HOST_USER` |
| `AGX_VRAM_USEABLE` | `40`        | 64 GB total - 24 GB system  |

**Platform model defaults** (set manually; substituted into new projects by Create Project):

| Variable            | Value             | What it is                                                    |
| ------------------- | ----------------- | ------------------------------------------------------------- |
| `DGX_DEFAULT_MODEL` | `qwen3.6:35b-a3b` | primary LLM for a scaffolded project — an Ollama tag on the DGX |
| `AGX_DEFAULT_MODEL` | `phi4`            | the shared platform judge — an Ollama tag on the AGX            |

Templates reference these as `"{{DGX_DEFAULT_MODEL}}"` / `"{{AGX_DEFAULT_MODEL}}"` in
`config.yaml` rather than naming a model, so the platform default changes with a variable
edit instead of a template commit. Values are frozen into a project at scaffold time.
Both are *served* model names — never substitute them into a HuggingFace `model.id`, which
is the model a fine-tune project trains. See `docs/adding-a-project-template.md`.

**Secrets pattern (`docs/secrets.md`):** every shared credential is one org secret with selected-repo visibility; only the org owner grants access; nothing (Create Project included) copies secret values into repos; no push PATs (`GITHUB_TOKEN` + package Actions access); clusters hold only the read-only `MIRAMAR_ORG_GHCR_PAT`.

**Org secret used for all workflow SSH:** `HOST_SSH_KEY` — a dedicated CI key (`ci-runner-*`) listed in `authorized_keys` on each host; replaces the old `DGX_HOST_SSH_KEY` / `AGX_HOST_SSH_KEY` secrets. Machines use per-machine keys (`docs/ssh-runbook.md`); never put SSH keys in `~/shared`.

Variables must exist before the dashboard reads them. On a fresh install, create missing variables via the GitHub API (PATCH→POST upsert using your interactive `gh` login) or the GitHub UI (`Settings → Secrets and variables → Actions → Variables`).

Typical node-count sequence: **GKE Expand** → deploy workload → **GKE Restore**. Restore reads saved state automatically — no manual count needed.

Typical GPU sequence: **GKE Expand GPU** → deploy GPU workload → **GKE Restore GPU**.

## Cost-control constraints

The cluster is intentionally minimized. These constraints must be preserved:

- Node type: `e2-standard-4` (`machine_type` in `terraform.tfvars`), single node (`node_pool_count = 1`), 30 GB `pd-standard` disk
- No `LoadBalancer` Services — use `ClusterIP` + `kubectl port-forward` for testing. Exception: GKE Gateway Deploy provisions a Google LB for `api.miramar-labs.com`; undeploy it when not serving
- No Cloud NAT or regional clusters
- No PersistentVolumeClaims, except the Nsight Operator StatefulSet PVC on GKE (`gke/nsight/values.yaml`, default StorageClass)

## Self-hosted GHA runners

`mlabs-runner/` contains the Dockerfile and entrypoint for running GitHub Actions runners.

**Build:** triggered on push to `main`. Uses QEMU + buildx for a multi-arch manifest (`linux/amd64`, `linux/arm64`). Image: `ghcr.io/miramar-labs-org/mlabs-runner`.

**Launch:** `./scripts/gha/launch-runner.sh` — mints a single-use registration token via the `miramar-runner-registrar` GitHub App (`scripts/gha/runner-app-token.sh`). No PAT/API key enters the container env — but docker.sock, `~/.kube` and the host SSH key are mounted, so jobs are host-trusted. Idempotent.

**Network:** containers run with `--network=host` so `.local` mDNS names (`spark-79b7.local`, `orin.local`, `msi.local`) resolve correctly.

Host-side settings (`~/.config/systemd/user/mlabs-runner.env`, not passed into the container env): `RUNNER_APP_CLIENT_ID` + `RUNNER_APP_KEY_FILE` (registrar App) and `GITHUB_ORG_GHCR_PAT` (`read:packages`, host `docker login`). There is no org-admin PAT anywhere: workflows mint 1-hour tokens from the `miramar-automation` / `miramar-provisioner` Apps (`docs/configuration.md`).

To bump the runner version, update `RUNNER_VERSION` in `mlabs-runner/Dockerfile`.

## Local AI stack (DGX)

**The DGX and AGX are not symmetric.** The DGX Spark runs the eleven systemd
user services below on boot (via linger). The **AGX Orin runs only three** —
`mlabs-runner`, `jupyterlab`, and host-native Ollama — because it has no k3s and
is an Ollama-only secondary model runner. Everything else was torn down on
2026-09-07; see `docs/agx.md`. Platform workflows still accept `runner: agx`,
but pointing a k3s workflow at the AGX stands up a stack nothing consumes.
See `dgx/systemd/` and `agx/systemd/`.

| Service             | Host port   | Purpose                                                                      |
| ------------------- | ----------- | ---------------------------------------------------------------------------- |
| `mlabs-runner`      | —           | GHA runner container (persistent across reboots; PATs from `mlabs-runner.env`) |
| `dashboard`         | `8001`      | `kubectl proxy` for the Kubernetes dashboard                                 |
| `jupyterlab`        | `8888`      | JupyterLab in the pyJLab Python environment                                  |
| `mlflow-portfwd`    | `5000`      | `kubectl port-forward svc/mlflow-tracking`                                   |
| `kubeflow-portfwd`  | `8080`      | `kubectl port-forward svc/ml-pipeline-ui`                                    |
| `kfp-api-portfwd`   | `8890`      | `kubectl port-forward svc/ml-pipeline:8888` (KFP REST API)                   |
| `nemo-portfwd`      | `8082`      | `kubectl port-forward svc/ingress-nginx-controller:80` (NeMo/NIM/Data Store) |
| `qdrant-portfwd`    | `6333/6334` | `kubectl port-forward svc/qdrant 6333:6333 6334:6334` (REST + gRPC)          |
| `postgres-portfwd`  | `5432`      | `kubectl port-forward svc/postgres 5432:5432`                                |
| `nsight-portfwd`    | `8889` + `13001` | `8889`→`svc/nsight-operator-gateway:8888` (UI/SPA); `13001`→`svc/nsight-operator-coordinator:80` (REST API for `~/bin/nsight-export-report`) |
| `openwebui-portfwd` | `8084`      | `kubectl port-forward svc/openwebui:8080` (Open WebUI chat, model router only) |

**SSH tunnels** — DGX and AGX use offset local ports so both tunnels can run simultaneously from the laptop. Only the two AGX ports marked live have anything listening:

| Service            | DGX local port | AGX local port      |
| ------------------ | -------------- | ------------------- |
| K8s dashboard      | `8001`         | `8002` (dead)       |
| JupyterLab         | `8888`         | `8887` (live)       |
| MLflow             | `5000`         | `5001` (dead)       |
| KFP UI             | `8080`         | `8081` (dead)       |
| NeMo / NIM         | `8082`         | `8083` (dead)       |
| KFP API            | `8890`         | `8891` (dead)       |
| Ollama             | `11434`        | `11435` (live)      |
| Qdrant REST        | `6333`         | `6335` (dead)       |
| Qdrant gRPC        | `6334`         | `6336` (dead)       |
| Postgres           | `5432`         | `5433` (dead)       |
| Nsight Operator UI | `8889`         | `8892` (dead)       |
| Nsight coordinator | `13001`        | `13002` (dead)      |
| Open WebUI         | `8084`         | `8085` (dead)       |

```sh
# DGX Spark (spark-79b7.local)
ssh -L 8001:localhost:8001 -L 8888:localhost:8888 -L 5000:localhost:5000 \
    -L 8080:localhost:8080 -L 8082:localhost:8082 -L 8890:localhost:8890 \
    -L 11434:localhost:11434 -L 6333:localhost:6333 -L 6334:localhost:6334 \
    -L 5432:localhost:5432 \
    -L 8889:localhost:8889 -L 13001:localhost:13001 \
    -L 8084:localhost:8084 \
    aaron@spark-79b7.local

# AGX Orin (orin.local) — Ollama + JupyterLab only
ssh -L 11435:localhost:11434 -L 8887:localhost:8888 aaron@orin.local
```

**k3s** is managed exclusively via GHA workflows (K3s Install / Uninstall). Kubeconfig is written to `~/.kube/config` on the host and mounted into the runner container.

**Workload stack** (deployment order):
- DGX: K3s Install → NeMo Deploy → MLflow Deploy → Qdrant Deploy → Kubeflow Deploy → NIM Deploy (or Ollama Deploy)
- AGX: Ollama Deploy only. Its models are registered as `agx/<model>` upstreams in the DGX model router (DGX models as `dgx/<model>`), generated at deploy time from each host's live `/api/tags` by `scripts/gha/gen-ollama-upstreams.py` (not committed to `litellm-config.yaml`), reached by host IP — Ollama is host-native on both machines, so neither has a k3s Service or CoreDNS record.

**The platform judge** — every project that needs an LLM-as-judge uses the *same* model at the *same* endpoint: `AGX_DEFAULT_MODEL` (currently `phi4`) on the AGX Orin (`http://192.168.1.202:11434/v1`). It is not a per-project modelling choice; a fixed judge is what makes scores comparable across runs, projects, and time. Templates with a `judge:` block (`ft-eval`, `nemo-ft-eval`, `kfp-rag`, `kfp-eval`) all point there. `phi4` is kept in the AGX Ollama cache by a plain `ollama pull` — deliberately **not** `Ollama Deploy`, which would pin it and claim the machine's single deploy slot. It loads on demand and needs ~9.1 GB of the ~40 GB `AGX_VRAM_USEABLE` budget free. Candidate-under-test / serving endpoints are a different thing and stay on the DGX. Rationale + measurements: `docs/agx.md` → *The platform judge runs here*.

**NeMo Microservices** (`nemo-microservices` namespace) — exposes `nemo.test` and `nim.test` via ingress. Requires `NVIDIA_API_KEY` secret.

**NIM** — DGX only. Default: `nvidia/nvidia-nemotron-nano-9b-v2-dgx-spark` (Blackwell-optimized). See `dgx/k3s/nim/NIM.md` for catalog. NIM is **not** available on AGX: NGC publishes no `linux/arm64` NIM LLM images, and the AGX no longer runs k3s. `CURRENT_NIM_MODEL_AGX` / `CURRENT_NIM_VRAM_GB_AGX` are obsolete and unread.

**Ollama** — runs as a systemd service on the host (not in k3s).
- DGX: ~28 GB reserved for platform, **~100 GB for models** (`DGX_VRAM_USEABLE`)
- AGX: ~24 GB reserved for platform, **~40 GB for models** (`AGX_VRAM_USEABLE`)

**MLflow** (`mlflow-system` namespace) — `MLFLOW_TRACKING_URI=http://host.docker.internal:5000` works on both machines (resolves to the local host from inside the runner container).

**Qdrant** (`qdrant-system` namespace) — REST API at `http://localhost:6333`, gRPC at `localhost:6334`. Web UI at `http://localhost:6333/dashboard`. `QDRANT_URL=http://host.docker.internal:6333` works from inside the runner container.

**Kubeflow Pipelines** (`kubeflow` namespace) — independent of NeMo/MLflow; can deploy on a fresh k3s cluster.

**inotify limits (DGX + AGX)** — the default `fs.inotify.max_user_instances=128` is too low for k3s. Pods like `nvidia-device-plugin` and `volcano-scheduler` will `CrashLoopBackOff` with "too many open files" when the limit is exhausted. Applied on both machines: `/etc/sysctl.d/99-sysctl.conf` with `max_user_instances=1024`, `max_user_watches=1048576`.
