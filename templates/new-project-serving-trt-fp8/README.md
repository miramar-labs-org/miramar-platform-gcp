# {{PROJECT_NAME}}

{{DESCRIPTION}}

## Deployment

This repo holds configuration only: no workflows, images, manifests or secrets. Deploys will
run from [miramar-platform-gcp](https://github.com/miramar-labs-org/miramar-platform-gcp),
which reads `serving-config.yaml` from this repo. **Serving deploys are paused until those
platform workflows exist.**

## Configure

1. Set `compression.project` and `compression.run_id` in `serving-config.yaml`
2. Check that the FP8 checkpoint exists at `~/shared/huggingface-kfp/quantization/<project>/<run_id>/`

After a deploy, port-forward and test:

```bash
kubectl port-forward svc/vllm 8000:8000 -n {{PROJECT_NAME}}
curl http://localhost:8000/v1/models
```

See [CLAUDE.md](CLAUDE.md) for details.
