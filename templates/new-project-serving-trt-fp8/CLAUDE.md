# CLAUDE.md

## What this repo is

{{PROJECT_NAME}} — serves an FP8-quantized model checkpoint via vLLM on the Miramar platform.

## Key files

| File                       | Purpose                                                    |
| -------------------------- | ---------------------------------------------------------- |
| `serving-config.yaml`      | Compression source project, run ID, vLLM settings |
| `smoke_test_prompts.jsonl` | Prompts to run after a deploy to confirm the model responds |

## GPU cost

On GKE, an L4 spot node pool (~$0.22/hr) exists only while a model is deployed. Always undeploy when done.

On K3s (DGX/AGX), there is no node pool cost, but the GPU is occupied while the pod runs. Undeploy when done to free GPU memory for other workloads.

## Deployment

This repo holds configuration only: no workflows, images, manifests or secrets. Deploys will
run from [miramar-platform-gcp](https://github.com/miramar-labs-org/miramar-platform-gcp),
which reads `serving-config.yaml` from this repo. **Serving deploys are paused until those
platform workflows exist.**

Never add a workflow, a GitHub App key or any other secret to this repo. Build and deploy logic
belongs in the platform repo.

## Model path (DGX/AGX)

The FP8 checkpoint is read from:
```
~/shared/huggingface-kfp/quantization/<compression_project>/<run_id>/
```
Set `compression.project` and `compression.run_id` in `serving-config.yaml`.
Use `run_id: latest` to automatically pick the most recent run directory.

## Port-forward access

```bash
kubectl port-forward svc/vllm 8000:8000 -n {{PROJECT_NAME}}
curl http://localhost:8000/v1/models
curl -X POST http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"{{SERVED_MODEL_NAME}}","messages":[{"role":"user","content":"Hello"}],"max_tokens":200}'
```
