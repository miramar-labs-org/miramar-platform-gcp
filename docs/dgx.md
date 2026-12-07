# DGX Operations

DGX Spark runs the local AI stack: k3s, NeMo Microservices, MLflow, Qdrant, NIM,
and Ollama. The runner label is `dgx`.

AGX Orin does **not** run this stack. It is an Ollama-only secondary model
runner — no k3s, no NeMo/KFP/MLflow/Qdrant/Nsight/NIM — reached through the DGX
model router. See [agx.md](agx.md).

## Host prerequisites

These tools must be present on the host before any deploy workflow runs:

- **kubectl** — installed automatically by k3s at `/usr/local/bin/kubectl`
- **helm** — installed automatically by `scripts/ubuntu/install-k3s.sh`

Run `K3s Install` workflow (or `K3s Bootstrap`) to set up both. The mlabs-runner
container is a thin SSH proxy — it does not mount host paths and expects kubectl/helm
to be on the host.

## Access

```sh
ssh -L 8001:localhost:8001 \
    -L 8888:localhost:8888 \
    -L 5000:localhost:5000 \
    -L 8080:localhost:8080 \
    -L 8082:localhost:8082 \
    -L 8890:localhost:8890 \
    -L 11434:localhost:11434 \
    -L 6333:localhost:6333 \
    -L 6334:localhost:6334 \
    -L 8889:localhost:8889 \
    -L 8084:localhost:8084 \
    -L 8095:localhost:31740 \
    $USER@spark-79b7.local
```

| Local port | Service                                 |
| ---------- | --------------------------------------- |
| `8001`     | Kubernetes dashboard proxy              |
| `8888`     | JupyterLab                              |
| `5000`     | MLflow                                  |
| `8080`     | Kubeflow Pipelines UI                   |
| `8082`     | NeMo / NIM / Data Store ingress         |
| `8890`     | KFP REST API                            |
| `11434`    | Ollama API                              |
| `6333`     | Qdrant REST API + web UI (`/dashboard`) |
| `6334`     | Qdrant gRPC                             |
| `8889`     | Nsight Operator UI / SPA (not the REST API) |
| `13001`    | Nsight Operator coordinator REST API   |
| `8084`     | Open WebUI chat (Ollama / NIM / vLLM)   |
| `8095`     | AI mock interviewer (k3s NodePort `31740`) |

See [../dgx/README.md](../dgx/README.md) and
[../dgx/systemd/README.md](../dgx/systemd/README.md).

## JupyterLab

JupyterLab runs on the DGX at port `8888` via the `jupyterlab.service` systemd unit. Access it through the SSH tunnel at [http://localhost:8888](http://localhost:8888).

Full environment details, installed packages, and project workflow tips: [../dgx/jupyterlab/README.md](../dgx/jupyterlab/README.md).

Project repos live at `~/git-miramar-labs-org/projects/<name>` on the DGX. Each project README has an **Open in JupyterLab** badge that links directly to `http://localhost:8888/lab/tree/git-miramar-labs-org/projects/<name>/notebook.ipynb` — click it with an SSH tunnel active.

### Git integration

`jupyterlab-git` (v0.53.0) is installed and active. It adds a **Git panel** in the left sidebar with full branch switching, staging, committing, and diff viewing — no terminal needed for routine git operations.

To switch branches from JupyterLab without the extension, open a terminal (`File → New → Terminal`) and run:

```sh
cd ~/git-miramar-labs-org/projects/<project-name>
git checkout <branch-name>
```

JupyterLab sees the filesystem live — files update immediately after a branch switch.

### Working on a project

1. Click the **Open in JupyterLab** badge in the project README
2. The notebook opens at `http://localhost:8888/lab/tree/git-miramar-labs-org/projects/<name>/notebook.ipynb`
3. Use the Git panel or terminal to switch to the relevant branch if needed
4. Edit and run cells — MLflow at `http://localhost:5000` tracks experiments automatically; Qdrant at `http://localhost:6333` is available as a vector store

## k3s

DGX k3s hosts NeMo Microservices, MLflow, MinIO, Qdrant, KFP, and NIM deployments.

Lifecycle workflows:

```text
Actions -> K3s Install
Actions -> K3s Uninstall
```

Stack deployment order:

```text
K3s Install -> NeMo Deploy -> MLflow Deploy -> Qdrant Deploy -> Kubeflow Deploy -> NIM Deploy (or Ollama Deploy)
```

See [../dgx/k3s/](../dgx/k3s/) for the per-workload manifests and deploy/verify scripts.

## MLflow

MLflow runs in k3s namespace `mlflow-system` behind
`svc/mlflow-tracking`. The `mlflow-portfwd.service` forwards port `5000`.

```text
Actions -> MLflow Deploy
Actions -> MLflow Undeploy
```

NeMo must be deployed before MLflow because MLflow uses NeMo's postgres backend.

The deploy workflow runs a smoke test after deployment (`dgx/k3s/mlflow/verify-mlflow-endpoints.sh`):
- `GET /health` — tracking server up
- `GET /api/2.0/mlflow/experiments/list` — PostgreSQL backend reachable

## Kubeflow Pipelines

Kubeflow Pipelines runs in k3s namespace `kubeflow`. Two systemd services
expose it over SSH tunnels:

- `kubeflow-portfwd.service` (port `8080`) — KFP UI (`svc/ml-pipeline-ui:80`)
- `kfp-api-portfwd.service` (port `8890`) — KFP REST API (`svc/ml-pipeline:8888`)

After deploying, restart both services and open `http://localhost:8080` (UI) or
hit `http://localhost:8890/apis/v2beta1/healthz` (API) through the SSH tunnel.

```text
Actions -> Build KFP arm64 Images    (once per version; covers all 13 arm64 images including MLMD)
Actions -> Kubeflow Undeploy         (clean slate before deploy)
Actions -> Kubeflow Deploy
```

Kubeflow is independent of NeMo and MLflow — it can be deployed on a fresh
k3s cluster without any other workloads.

The deploy workflow runs a smoke test after deployment (`dgx/k3s/kubeflow/verify-kfp-endpoints.sh`):
- `GET /` on `svc/ml-pipeline-ui:80` — UI serving
- `GET /apis/v2beta1/healthz` on `svc/ml-pipeline:8888` — API server healthy

### arm64 images (GHCR)

All 13 KFP images are built natively on the DGX. Full image catalog and patch
details: [../dgx/k3s/kubeflow/arm64/README.md](../dgx/k3s/kubeflow/arm64/README.md)

## Qdrant

Qdrant vector database runs in k3s namespace `qdrant-system` behind
`svc/qdrant`. The `qdrant-portfwd.service` forwards REST (port `6333`) and
gRPC (port `6334`) simultaneously. No auth configured — local dev only.

```text
Actions -> Qdrant Deploy
Actions -> Qdrant Undeploy
```

Qdrant is independent of NeMo and MLflow — it can be deployed on a fresh k3s cluster. Conventional position: after MLflow Deploy, before Kubeflow Deploy.

The deploy workflow runs a smoke test after deployment (`dgx/k3s/qdrant/verify-qdrant-endpoints.sh`):
- `GET /health` — server up
- `GET /collections` — API reachable

Web UI (with SSH tunnel active): [http://localhost:6333/dashboard](http://localhost:6333/dashboard)

Python client:

```python
from qdrant_client import QdrantClient
client = QdrantClient(url="http://localhost:6333")
```

## Postgres

Postgres 16 runs in k3s namespace `postgres-system` behind `svc/postgres`
(`postgres.postgres-system.svc.cluster.local:5432`). The `postgres-portfwd.service`
forwards port `5432`, same pattern as Qdrant/MLflow — connect a GUI client
(psql, pgAdmin, DBeaver, TablePlus, etc.) to `localhost:5432` (DGX) or
`localhost:5433` (AGX) over the laptop SSH tunnel. `kubectl exec -it
deploy/postgres -- psql -U postgres` still works for ad hoc in-cluster access.

```text
Actions -> Postgres Deploy
Actions -> Postgres Undeploy
```

Postgres is a shared platform service: any project needing durable
relational storage gets its own database + role provisioned in the same
namespace, rather than standing up a private instance. Provision (or
re-provision) a consumer by passing `consumer_db` / `consumer_user` to
**Postgres Deploy** — the run prints the resulting `DATABASE_URL` to the
step summary for pasting into the consumer app's own secret. Re-running is
safe: database/role/grants are idempotent and an existing role's password is
never reset.

**Known gotcha:** GitHub Actions' automatic secret-masking heuristics can
redact the generated password inside the `DATABASE_URL` line in both the
raw log and the step summary (observed live during the
`multi-agent-ai-trader` rollout), even though it was never registered via
`secrets.*` or `::add-mask::` — it just looks enough like a secret to trip
the heuristic. If the printed value comes back as `***`, don't try to
recover it from the run output; instead set a known password directly and
build `DATABASE_URL` from it yourself:
```sh
kubectl -n postgres-system exec -it deploy/postgres -- \
  psql -U postgres -c "ALTER ROLE <consumer_user> PASSWORD '<new-password>';"
```
then assemble `postgresql://<consumer_user>:<new-password>@postgres.postgres-system.svc.cluster.local:5432/<consumer_db>`
and patch it into the consumer's secret directly.

**Known gotcha:** the auto-generated consumer password can contain
URL-reserved characters (observed: a literal `/`), which breaks `psql`'s URI
parsing — it misreads part of the password+host as the port and fails with
`invalid integer value "..." for connection option "port"`. Don't treat this
as just a log-masking-recovery fallback; pin a fresh alphanumeric-only
password immediately after any consumer provisioning, regardless of whether
the printed value was masked:
```sh
openssl rand -base64 24 | tr -dc 'a-zA-Z0-9' | head -c 24
```
then apply it with the same `ALTER ROLE` command above.

**Known gotcha:** a consumer reached via a GHA-workflow-side
`kubectl port-forward svc/postgres 5432:5432` (SSH + kubeconfig + port-forward
from within a workflow step, as opposed to a pod running inside the cluster)
must use `localhost` as the host in its `DATABASE_URL`, **not**
`postgres.postgres-system.svc.cluster.local`. That in-cluster DNS name only
resolves for pods running inside the cluster — the runner container reaching
Postgres through a locally-forwarded port cannot resolve it, and fails with
`could not translate host name ... Temporary failure in name resolution`.

The deploy workflow runs a smoke test after deployment
(`dgx/k3s/postgres/verify-postgres-endpoints.sh`): Deployment rollout
status, Service has endpoints, and `pg_isready`.

Storage: hostPath PV (`persistentVolumeReclaimPolicy: Retain`) — data
survives `Postgres Undeploy` unless the namespace is explicitly deleted too.
See `dgx/k3s/postgres/README.md` for full script usage.

## Model Router

The model router is a [LiteLLM](https://github.com/BerriAI/litellm) proxy running in k3s namespace
`model-router` that exposes a single OpenAI-compatible `/v1` endpoint and dispatches to multiple
active serving backends by the `model` field in the request. Open WebUI is wired to this URL so
it sees all registered models at once rather than a single backend.

```text
Actions -> Model Router Deploy    (upserts ConfigMap, restarts pod, sets {MACHINE}_OPENWEBUI_API_URL)
Actions -> Model Router Undeploy  (deletes namespace, clears {MACHINE}_OPENWEBUI_API_URL)
```

The routing table lives in the platform repo at `dgx/k3s/model-router/litellm-config.yaml`.
The deploy appends both hosts' Ollama upstreams to it at run time as `dgx/<model>`
and `agx/<model>` (see
[AGX: reached from the DGX model router](agx.md#reached-from-the-dgx-model-router));
the ConfigMap therefore holds far more entries than the committed file. Open WebUI
has its direct Ollama connector disabled and sees Ollama only through these, so the
router is the whole picker.

**Serving projects register through Service labels.** (Serving deploys are [paused](workflows.md#model-serving-serving--projects); the router side below still works.) A serving deploy labels its Service `miramar.ai/router=true`, annotates it (`miramar.ai/router-model`, `miramar.ai/router-litellm-model`, `miramar.ai/router-api-base`) and triggers a router redeploy; `scripts/gha/gen-serving-upstreams.py` turns every labelled Service into an upstream. Undeploy deletes the Service and redeploys the router. Nothing is committed to this repo (until Nov 2026 deploys committed `litellm-config.yaml` via the Contents API, which needed a repo-write token in every serving repo).

To manually add or remove a non-serving-project upstream:

1. Edit `dgx/k3s/model-router/litellm-config.yaml`:
   ```yaml
   model_list:
     - model_name: "my-model"
       litellm_params:
         model: "openai/my-model"
         api_base: "http://{service}.{namespace}.svc.cluster.local:8000/v1"
         api_key: "none"
   ```
2. `git commit && git push`
3. Run **Model Router Deploy** — the ConfigMap is upserted and the pod restarts.

**URL convention:** `http://{service}.{namespace}.svc.cluster.local:8000/v1`  
where `namespace` = the serving project repo name (that is the K8s namespace used by all serving templates).

The router is CPU-only — no GPU required. It is independent of NeMo and can be deployed any time after K3s Install.

```bash
# Local access (with kubectl access)
kubectl port-forward svc/model-router 8000:8000 -n model-router

curl http://localhost:8000/v1/models
curl -X POST http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"qwen25-7b-arc","messages":[{"role":"user","content":"hello"}],"max_tokens":100}'
```

When the model router is deployed, `{MACHINE}_OPENWEBUI_API_URL` is set to
`http://model-router.model-router.svc.cluster.local:8000/v1` and Open WebUI is redeployed automatically
(if active) to pick up the new backend. When undeployed, the URL is cleared and Open WebUI reverts to
Ollama-only.

## Ollama

Ollama runs natively on the DGX host, not inside k3s. The platform
reserves ~28 GB for OS/services, leaving ~100 GB for models; no deployed model
may exceed this budget.

```text
Actions -> Ollama Update      (installs/upgrades binary; writes OLLAMA_VERSION)
Actions -> Ollama Deploy      (auto-undeploys existing model first; rollback on failure)
Actions -> Ollama Undeploy
```

Deploy auto-undeploys any currently loaded Ollama model before pulling the new
one, so you never need to manually undeploy first. If the deploy fails
(OOM, pull error, etc.) the workflow rolls back: unloads any partial load and
clears `CURRENT_OLLAMA_MODEL`. Fails if a NIM is still loaded.

See [../dgx/ollama/README.md](../dgx/ollama/README.md) for the local model
catalog. Browse available models: [ollama.com/library](https://ollama.com/library).

### Known issue: Xid 31 / "CUDA illegal memory access" on schema-constrained calls

Found 2026-09-16 via the `ai-jobsearch` poller. Any Ollama chat call using the
schema-constrained `format` option (grammar-constrained JSON decoding) against
a DGX-hosted model can fail with `CUDA error: an illegal memory access was
encountered (status code: 500)`. `dmesg` shows a matching `NVRM: Xid 31`
(`ENGINE GRAPHICS GPC*, FAULT_PDE ACCESS_TYPE_VIRT_READ`) at the *same fixed
virtual address* every time, from the `llama-server` process — deterministic,
not flaky hardware. Plain (non-`format`) generate calls are unaffected; a full
`systemctl restart ollama` alone did not fix it.

Root cause: a llama.cpp/CUDA flash-attention kernel bug specific to this
platform's GB10 (Blackwell, SBSA/aarch64) chip, triggered by grammar-constrained
decoding. Immature stack — driver 580.173.02 / Ollama 0.33.1 at time of writing.

**Fix:** disable flash attention for the Ollama service:

```
# /etc/systemd/system/ollama.service.d/30-no-flash-attn.conf
[Service]
Environment="OLLAMA_FLASH_ATTENTION=false"
```

`sudo systemctl daemon-reload && sudo systemctl restart ollama.service`.
`dgx/ollama/deploy_ollama.sh` (Ollama Deploy) now writes this drop-in
idempotently alongside `10-context.conf`, so a rebuilt host picks it up.
Verified fix by round-tripping a `format`-constrained `/api/chat` call and by
a full `ai-jobsearch` poll cycle reprocessing previously-failed messages
cleanly, no faults in `dmesg` after.

This only affects DGX's Ollama (GB10). AGX Orin's Ollama is a different
architecture (Ampere sm_87) and has not shown this fault — don't assume the
two hosts need matching Ollama config; see the asymmetric-hosts note at the
top of this file.

## NeMo Microservices

NeMo runs in namespace `nemo-microservices` and provides the deployment API used
by NIM. It requires `NVIDIA_API_KEY`.

```text
Actions -> NeMo Deploy
Actions -> NeMo Undeploy
```

Deploy installs NeMo and Volcano. Undeploy removes NeMo, Volcano, DNS entries,
and postgres PVCs to avoid password drift on redeploy.

## NIM

NIMs are deployed through the NeMo deployment API and serve at
`http://nim.test/v1`. NIM Deploy swaps any currently running NIM first and
rolls back (undeploys + clears `CURRENT_NIM_MODEL`) on failure.

```text
Actions -> NIM Deploy
Actions -> NIM Undeploy
```

Common DGX Spark models:

| Model                 | org      | nim_name                               |
| --------------------- | -------- | -------------------------------------- |
| Nemotron Nano 9B v2   | `nvidia` | `nvidia-nemotron-nano-9b-v2-dgx-spark` |
| Llama 3.1 8B Instruct | `meta`   | `llama-3.1-8b-instruct-dgx-spark`      |

After deployment:

```sh
curl http://nim.test/v1/models
```

Available DGX Spark NIMs: [NVIDIA NIM supported models](https://docs.nvidia.com/nim/large-language-models/latest/supported-models.html) · [NGC DGX Spark containers](https://catalog.ngc.nvidia.com/orgs/nim/containers?filters=&orderBy=scoreDESC&query=dgx-spark).

## GPU Profiling

> **Full documentation: [nsight.md](nsight.md)** — quickstart, both tools, all flags, scenarios,
> troubleshooting, and links to the official NVIDIA docs. This section covers only the
> DGX-operational parts.

KFP pipeline stages are profiled with the **NVIDIA Nsight Operator**, which injects `nsys` at pod
creation time via a mutating webhook. No specialised images and no `nsys` wrappers — profiling is
controlled entirely by pod labels. Deploy it with the **Nsight Operator Deploy** workflow, then
add `kubernetes.add_pod_label(task, "nvidia-nsight-profile", "enabled")` to any stage you want
profiled (the ft-eval / kfp templates drive this from a `profiling:` block in `config.yaml`).

Host-side **Nsight Compute** (`ncu`) is a separate, operator-free path — see
[nsight.md § The two tools](nsight.md#the-two-tools) for why they cannot be interchanged.

**Smoke test.** `scripts/nsight/gpu-bench.py` is the committed workload for both paths:

```bash
python3 scripts/nsight/gpu-bench.py --submit          # in-cluster, for Nsight Systems
~/bin/nsight-export-report --project gpu-bench --run-id run-001 --stage main \
  --duration 90 --adhoc                               # capture it
~/bin/nsight-export-report --project gpu-bench --run-id run-001 --stage main \
  --adhoc --tool compute                              # host ncu, no cluster involved
```

**Where reports live.** The operator writes every `.nsys-rep` **only to its own MinIO** (namespace
`nsight-operator`, bucket `nsight-reports`). Nothing lands on the host automatically. The durable
archive at `~/shared/nsight/` is populated by **`~/bin/nsight-export-report`** — a symlink to
`scripts/nsight/export-report.sh` — usually via the **`/nsight-export`** skill, which also
auto-runs `/nsight-interpret`.

The coordinator REST API is at `http://localhost:13001/api/v1/` (`nsight-portfwd.service`);
`:8889` serves the web UI only. Do not `pkill -f port-forward` — it would also kill the KFP,
MLflow, and Postgres forwards.

**Two settings that fail silently if changed.** Both are documented in full in
[nsight.md](nsight.md), noted here so a DGX-side edit does not undo them:

- the operator must collect with `--trace=cuda-sw`, not `--trace=cuda`
  ([why](nsight.md#--tracecuda-sw-is-load-bearing));
- `nsight-injector.privileged` must match whichever driver serves CUDA on the host — `false` on
  DGX (`nvidia.ko` RM, where non-root profiling can be enabled), `true` on a JetPack 6.x AGX
  (`nvgpu`, where it cannot)
  ([why](nsight.md#privileged-mode-is-decided-by-the-host-driver)).

**Host prerequisite.** Non-root CUPTI access must be enabled once per install
(`NVreg_RestrictProfilingToAdminUsers=0`, reboot required) — see
[nsight.md § Host prerequisites](nsight.md#host-prerequisites). This applies to the DGX; it is
inert on a `nvgpu` Orin, and `scripts/ubuntu/preflight-host.sh` decides which case a host is.
There is no `nsight-reports` PV or PVC and no k3s storage setup for profiling.

## AI mock interviewer

The [`ai-interviewer`](https://github.com/miramar-labs-org/ai-interviewer) project
serves an AI-assisted mock interviewer (system-design track) from k3s namespace
`ai-interviewer`: a CPU FastAPI + React SPA app pod and a GPU STT pod
(VAD-gated faster-whisper). It is a **consumer** of the model router, not a
served model — it does not register in `litellm-config.yaml`.

Deploy/undeploy is driven from that repo's own workflows (`build-push.yaml`,
`init-db.yaml`, `deploy.yaml`, `undeploy.yaml`), all on the `dgx` runner.
`undeploy.yaml` deletes the namespace and frees the STT GPU slice.

Unlike the other services, access is a **k3s NodePort** (`31740`), which binds
directly on the host — no `*-portfwd.service` unit is needed. Tunnel it with
`ssh -L 8095:localhost:31740 $USER@spark-79b7.local` (included in the block
above) and open <http://localhost:8095/>. The deploy job summary prints the same
command.
