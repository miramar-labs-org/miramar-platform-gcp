# CLAUDE.md

## What this repo is

{{PROJECT_NAME}} — model serving via NVIDIA Multi-LLM NIM on DGX Spark K3s.
Uses `nvcr.io/nim/nvidia/llm-nim` runtime. Two source modes, auto-detected from `model.model_path`:

- **local** (`/abs/path`) — model mounted from DGX host via hostPath volume; TRT-LLM engine compiled on first start (~30–60 min), cached in `~/shared/nim-cache`. **This is the only supported mode on DGX Spark (GB10).**
- **hf** (`hf://org/model` or `org/model`) — NIM downloads weights from HuggingFace. **Requires a pre-built NGC profile for the GPU. GB10 has no NGC profiles — HF mode fails on DGX Spark.** Use for non-GB10 hardware only.

## Key files

| File                       | Purpose                                                    |
| -------------------------- | ---------------------------------------------------------- |
| `serving-config.yaml`      | `model.model_path` (local or hf), `model.container_name`, `model.served_model_name`, `nim.image_tag` |
| `smoke_test_prompts.jsonl` | Prompts to run after a deploy to confirm the model responds |

## Deployment

This repo holds configuration only: no workflows, images, manifests or secrets. Deploys will
run from [miramar-platform-gcp](https://github.com/miramar-labs-org/miramar-platform-gcp),
which reads `serving-config.yaml` from this repo. **Serving deploys are paused until those
platform workflows exist.**

Never add a workflow, a GitHub App key or any other secret to this repo. Build and deploy logic
belongs in the platform repo.

## To update the model

Edit `model.model_path` (and optionally `model.served_model_name`) in `serving-config.yaml`. The next deploy uses the new values.

## DGX K3s only

This type has no GKE target. Do not add one.

## Serving a fine-tuned model

If this project serves a model produced by a KFP fine-tune pipeline, point `model_path` at the **merged full-weights** directory — not the LoRA adapter. Adapters live at:
```
/home/aaron/shared/huggingface-kfp/adapters/<pipeline-name>/chunk-N/
```
Merged weights live at:
```
/home/aaron/shared/huggingface-kfp/models/<pipeline-name>/
```
The NIM runtime requires full model weights. Merge the adapter first if needed.
