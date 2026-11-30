# AI interviewer (platform-deployed app)

Source code lives in the private repo `miramar-labs-org/ai-jobsearch` (`interviewer/`). That
repo holds no deploy credentials: on GitHub Free, org secrets don't reach private repos, and
under `docs/secrets.md` project repos hold code only. Everything privileged runs from here via
**Actions → App: AI Interviewer** (`.github/workflows/app-ai-interviewer.yaml`), behind the
`provision` environment (your approval, `main` only).

| Action     | What it does                                                                                                                                                                      |
| ---------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `build`    | Checks out `ai-jobsearch` (provisioner App token, contents read-only, that repo only), builds the app and/or STT image on the DGX, pushes to GHCR with this repo's `GITHUB_TOKEN` |
| `deploy`   | Refreshes the `ghcr-pull` secret from `MIRAMAR_ORG_GHCR_PAT` (read-only), applies the manifests in this directory, forces a rollout, smoke-tests `/api/metrics`                   |
| `init-db`  | Runs `python -m scripts.init_db` as an in-cluster Job (`init-db-job.yaml`) using the cluster secret `ai-interviewer-db`                                                           |
| `undeploy` | Deletes the namespace (frees the STT GPU slice), or scales to zero with `keep_secrets`                                                                                            |

## Cluster-only secrets

These live only in the `ai-interviewer` namespace; workflows never write them:

- `ai-interviewer-db` (key `url`): in-cluster DSN,
  `postgresql://ai_interviewer:<password>@postgres.postgres-system.svc.cluster.local:5432/ai_interviewer`.
- `ai-interviewer-llm` (key `anthropic_api_key`): optional; empty means the interviewer uses the
  model-router.

`undeploy` without `keep_secrets` deletes them with the namespace. To recreate on the DGX:

```sh
kubectl create namespace ai-interviewer
read -rs "p?ai_interviewer DB password: "; kubectl -n ai-interviewer create secret generic ai-interviewer-db \
  --from-literal=url="postgresql://ai_interviewer:${p}@postgres.postgres-system.svc.cluster.local:5432/ai_interviewer"; unset p
kubectl -n ai-interviewer create secret generic ai-interviewer-llm --from-literal=anthropic_api_key=""
```

## Packages

`ai-interviewer` and `ai-interviewer-stt` grant `miramar-platform-gcp` **Write** under
_Package settings → Manage Actions access_, so `build` can push with `GITHUB_TOKEN`.
