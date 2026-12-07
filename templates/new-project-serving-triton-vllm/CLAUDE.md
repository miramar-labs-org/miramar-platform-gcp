# CLAUDE.md

## What this repo is

{{PROJECT_NAME}} — a Triton Inference Server + vLLM backend serving project on the Miramar
platform (GKE or DGX K3s). The vLLM Python backend runs inside Triton, exposing the model via
Triton's HTTP API on port 8000, which LiteLLM's triton provider routes to the model router.

## Key files

| File                       | Purpose                                                    |
| -------------------------- | ---------------------------------------------------------- |
| `serving-config.yaml`      | Base model, stable alias, adapter source (`ft_project`), Triton image tag |
| `smoke_test_prompts.jsonl` | Prompts to run after a deploy to confirm the model responds |

## Platform compatibility

| Host | Supported | Notes |
|---|---|---|
| GKE (L4 spot) | ✅ | amd64, GAR image |
| DGX K3s (Grace+Blackwell) | ✅ | arm64, GHCR image |
| AGX K3s (Orin/Ampere) | ❌ | Triton vllm-python-py3 arm64 not validated for Orin; use serving-vllm |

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

## Adapter source

`adapter.ft_project` in `serving-config.yaml` names the ft-eval project. The adapter to serve is
the most recent run in `~/shared/huggingface-kfp/runs/<ft_project>/*/gate_result.json` where
`eval_passed == true` and `safety_passed == true`. If no run has passed the gate, there is
nothing to serve: run the ft-eval pipeline first.

## Model router integration

Unlike `serving-vllm` (which uses `openai/<name>`), this template uses LiteLLM's **triton provider**:

```yaml
# Router entry generated from this project's Service annotations
- model_name: {{SERVED_MODEL_NAME}}    # client-facing alias
  litellm_params:
    model: triton/model                # Triton model directory name (always "model")
    api_base: http://triton.{{PROJECT_NAME}}.svc.cluster.local:8000
    api_key: none
```

Clients call the model router with standard OpenAI format; LiteLLM translates to
Triton's `/v2/models/model/generate` HTTP API.

## Health and inference endpoints

| Endpoint | Purpose |
|---|---|
| `GET /v2/health/live` | Triton server liveness |
| `GET /v2/health/ready` | Triton server ready (model loaded) |
| `POST /v2/models/model/generate` | Triton inference (non-streaming) |

## Port-forward access (local testing)

```bash
kubectl port-forward svc/triton 8000:8000 -n {{PROJECT_NAME}}

# Health check
curl http://localhost:8000/v2/health/ready

# Inference
curl -X POST http://localhost:8000/v2/models/model/generate \
  -H "Content-Type: application/json" \
  -d '{
    "inputs": [
      {"name": "text_input", "shape": [1,1], "datatype": "BYTES", "data": ["Your prompt here"]},
      {"name": "sampling_parameters", "shape": [1,1], "datatype": "BYTES", "data": ["{\"max_tokens\": 200}"]}
    ]
  }'
```

Via LiteLLM model router (after deploy, model router running):
```bash
curl -X POST http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model": "{{SERVED_MODEL_NAME}}", "messages": [{"role": "user", "content": "Hello!"}], "max_tokens": 100}'
```

## Cold-start time

First deploy downloads the base model from HuggingFace Hub (~5–10 min for 7B models).
Allow for that in the readiness probe.

## Upgrading Triton image tag

Update `triton.image_tag` in `serving-config.yaml`. The current pinned version is `25.06-vllm-python-py3`.

## Namespace

The K8s namespace is `{{PROJECT_NAME}}`.

## Relation to `serving-triton-trtllm`

`serving-triton-trtllm` exposes the same health endpoints and uses the same LiteLLM triton
provider. It differs in base image (`trtllm-python-py3` vs `vllm-python-py3`) and backend, and it
serves a compiled engine from a compression project instead of a LoRA adapter.
