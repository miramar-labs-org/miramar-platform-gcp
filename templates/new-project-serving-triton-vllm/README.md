# {{PROJECT_NAME}}

{{DESCRIPTION}}

## Deployment

This repo holds configuration only: no workflows, images, manifests or secrets. Deploys will
run from [miramar-platform-gcp](https://github.com/miramar-labs-org/miramar-platform-gcp),
which reads `serving-config.yaml` from this repo. **Serving deploys are paused until those
platform workflows exist.**

## Configure

Set `adapter.ft_project` in `serving-config.yaml` to the ft-eval project repo whose adapter you want to serve.

After a deploy, port-forward and test:

```bash
kubectl port-forward svc/triton 8000:8000 -n {{PROJECT_NAME}}
# Health check
curl http://localhost:8000/v2/health/ready
# Inference via Triton generate API
curl -X POST http://localhost:8000/v2/models/model/generate \
  -H "Content-Type: application/json" \
  -d '{"inputs":[{"name":"text_input","shape":[1,1],"datatype":"BYTES","data":["Hello!"]}]}'
```

See [CLAUDE.md](CLAUDE.md) for details.
