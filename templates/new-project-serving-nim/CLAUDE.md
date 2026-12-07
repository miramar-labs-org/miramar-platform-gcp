# CLAUDE.md

## What this repo is

{{PROJECT_NAME}} — a NIM model serving project on the Miramar platform (GKE or K3s on DGX).

## Key files

| File                       | Purpose                                                    |
| -------------------------- | ---------------------------------------------------------- |
| `serving-config.yaml`      | NIM org, model name, DGX image name, image tags per host |
| `smoke_test_prompts.jsonl` | Prompts to run after a deploy to confirm the model responds |

## serving-config.yaml fields

```yaml
nim:
  org: "..."            # NGC org (e.g. nvidia, meta, minimax-ai, mit)
  model_name: "..."     # base model name used for GKE (no -dgx-spark suffix)
  dgx_image_name: "..." # full DGX image name (e.g. llama-3.1-8b-instruct-dgx-spark)
  dgx_image_tag: "..."  # DGX image tag (e.g. 1.0.0-variant)
  gke_image_tag: "..."  # GKE image tag (e.g. 1.0.0)
```

`dgx_image_name` and `model_name` differ for NIMs that use the `-dgx-spark` suffix (e.g. `llama-3.1-8b-instruct-dgx-spark` vs `llama-3.1-8b-instruct`). For NIMs without a DGX-specific variant (boltz2, cosmos-reason2-8b, etc.) they are the same value.

## GPU cost

On GKE, an L4 spot node pool (~$0.22/hr) exists only while a model is deployed. Always undeploy when done.

On K3s (DGX), there is no node pool cost, but the GPU is occupied while the pod runs. Undeploy when done to free GPU memory for other workloads.

## Deployment

This repo holds configuration only: no workflows, images, manifests or secrets. Deploys will
run from [miramar-platform-gcp](https://github.com/miramar-labs-org/miramar-platform-gcp),
which reads `serving-config.yaml` from this repo. **Serving deploys are paused until those
platform workflows exist.**

Never add a workflow, a GitHub App key or any other secret to this repo. Build and deploy logic
belongs in the platform repo.

## AGX not supported

NIM LLM containers on NGC are `linux/amd64` only — no `linux/arm64` images exist. DGX Spark uses a special `-dgx-spark` image variant compiled for the GB10 Blackwell GPU.

## NIM cache

The NIM container caches model weights in `/opt/nim/.cache`. On DGX, this maps to `/home/aaron/shared/nim-cache` (hostPath). Model weights can be several GBs — first startup downloads them.

## Port-forward access

```bash
kubectl port-forward svc/nim 8000:8000 -n {{PROJECT_NAME}}
curl http://localhost:8000/v1/models
curl -X POST http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"{{SERVED_MODEL_NAME}}","messages":[{"role":"user","content":"Hello"}],"max_tokens":200}'
```
