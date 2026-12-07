# CLAUDE.md

## What this repo is

{{PROJECT_NAME}} — a vLLM LoRA adapter serving project on the Miramar platform (GKE or K3s on DGX/AGX).

## Key files

| File                       | Purpose                                                    |
| -------------------------- | ---------------------------------------------------------- |
| `serving-config.yaml`      | Base model, stable alias, adapter source (`ft_project`), vLLM settings |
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

## Adapter source

`adapter.ft_project` in `serving-config.yaml` names the ft-eval project. The adapter to serve is
the most recent run in `~/shared/huggingface-kfp/runs/<ft_project>/*/gate_result.json` where
`eval_passed == true` and `safety_passed == true`. If no run has passed the gate, there is
nothing to serve: run the ft-eval pipeline first.

## Stable model alias

Clients always use the stable `served_model_name` alias (e.g. `qwen25-arc`), never the raw model path.
This allows swapping adapters or base models without changing client code.

## Cold-start time

First deploy downloads the base model from HuggingFace Hub into the pod's `/tmp/hf-cache` volume.
This takes **5–10 minutes** depending on model size and network conditions.
Subsequent deploys within the same node lifecycle reuse the downloaded weights.

## Port-forward access (local testing)

```bash
kubectl port-forward svc/vllm 8000:8000 -n {{PROJECT_NAME}}

# Check available models
curl http://localhost:8000/v1/models

# Chat completion
curl -X POST http://localhost:8000/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{"model":"{{SERVED_MODEL_NAME}}","messages":[{"role":"user","content":"<your prompt>"}],"max_tokens":200}'
```

On GKE, run this from your laptop via SSH tunnel (DGX handles `kubectl` commands directly).
On K3s (DGX/AGX), run this on the DGX/AGX host or forward through an SSH tunnel.

## Namespace

The K8s namespace is `{{PROJECT_NAME}}`.
