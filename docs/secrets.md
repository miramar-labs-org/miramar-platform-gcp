# Secrets and credentials pattern

The one pattern every repo in `miramar-labs-org` follows, adopted after the Nov 2026 incident
(a PAT leaked from public dashboard code was used to push workflows and mint GCP credentials).
The goal: each credential exists once, reaches only the repos that need it, can't be widened by
automation, and is never long-lived when it doesn't need to be.

## Rules

| #   | Rule                                                                                                                                                                                               | Why                                                                                                                                                                                                    |
| --- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| 1   | **Shared credentials are org secrets with `visibility: selected`.** Exactly one copy each. Repo-level copies of an org secret are not allowed.                                                     | One place to rotate. A repo secret shadows the org secret with the same name, so a stale copy silently wins.                                                                                           |
| 2   | **Only the org owner grants a repo access to an org secret.** No GitHub App or workflow manages org-secret access, and none copies secret values into repos.                                       | An App allowed to manage org-secret access could share every secret with a repo it controls, then read them all from a workflow there. Copying has the same blast radius and also leaves stale copies. |
| 3   | **Project-specific values stay in that repo** (repo secrets or variables), such as `GCP_SERVICE_ACCOUNT` (per-project deploy SA) or a project's own database URL.                                  | They aren't shared, so there's nothing to centralise.                                                                                                                                                  |
| 4   | **No PATs for pushing.** Image pushes log in with the job's `GITHUB_TOKEN` (`permissions: packages: write`). Each package grants its repo access under _Package settings → Manage Actions access_. | Nothing long-lived can write images.                                                                                                                                                                   |
| 5   | **Clusters hold only the read-only pull token** `MIRAMAR_ORG_GHCR_PAT` (`read:packages`), as the `ghcr-pull` / `ghcr-pull-secret` image-pull secret.                                               | kubelet needs a credential that outlives the job. Reading a cluster secret must not allow planting images.                                                                                             |
| 6   | **Cloud access is federated, never a stored key.** GCP is reached only through WIF, bound to `repo:…:environment:gcp` (reviewer required, `main` only).                                            | No static cloud keys to leak. See `docs/gcp.md`.                                                                                                                                                       |
| 7   | **Self-hosted runners run only reviewed code.** The DGX runner group allows only listed workflow files `@refs/heads/main`.                                                                         | A pushed branch can't run code on the host. See `docs/runners.md`.                                                                                                                                     |
| 8   | **Values that aren't secret go in variables, not secrets.**                                                                                                                                        | Keeps the secrets list down to what actually needs protecting.                                                                                                                                         |
| 9   | **No GitHub App private key outside this repo's protected environments.**                                                                                                                          | A key in a public project repo can mint tokens from any workflow run there. This is why `serving-*` project types are paused until serving deploys run from this repo.                                 |

## Secret scanning

PR Checks runs a pinned gitleaks (`scripts/security/gitleaks.sh`, rules in `.gitleaks.toml`) over
the PR's files and each of its commits, so a key added and then removed still fails. Findings are
redacted because the logs are public. A key that reached GitHub is leaked: revoke it, then remove it.
Put a confirmed false positive's fingerprint in `.gitleaksignore`; inline allow comments are ignored.

To stop a key before it is committed, install the pre-commit hook in any local clone:

```sh
scripts/security/install-secret-hook.sh [REPO_DIR...]   # default: this repo
```

`tests/test_workflow_secrets.py` fails if a workflow job uses a secret without a protected
environment (`gcp` or `provision`). Jobs that already did are listed in
`tests/unprotected_secret_jobs.txt`. Remove a line when its job is fixed; never add one.

## Direction

Project repos are moving to holding code and configuration only: the platform repo runs their
deploys (KFP, serving, and the first-party apps `ai-jobsearch` and `multi-agent-ai-trader`), so
they need no secrets, no cross-repo tokens and no self-hosted runner access. Until then, the
rules above apply to them as-is.

## Granting a repo access to an org secret (owner)

The secret must already exist as an org secret. To add a repo to its selected list without
touching the value:

```sh
id=$(gh api repos/miramar-labs-org/<repo> -q .id)
gh api -X PUT orgs/miramar-labs-org/actions/secrets/<SECRET>/repositories/$id
```

Or use _Org settings → Secrets and variables → Actions → \<secret\> → Repository access_.
Create Project prints the exact command for each secret a new project's template references.

## Rotating

Update the org secret once (`gh secret set <SECRET> --org miramar-labs-org --visibility selected
--repos <existing list>`, or edit it in the UI). Every repo with access picks up the new value on
its next run. For `MIRAMAR_ORG_GHCR_PAT`, also re-run the deploy workflows that write the cluster
pull secrets (bootstrap/Kubeflow/Nsight/serving/interviewer/trader deploys).

## Adding a new repo that needs a credential

1. Reference it in the workflow as `${{ secrets.NAME }}`.
2. If `NAME` is shared, the owner grants the repo access (above). Otherwise set it as a repo
   secret.
3. If the repo pushes images, grant it **Write** under each package's _Manage Actions access_
   (create the package once by hand: `GITHUB_TOKEN` can't create a new org package).
4. If it runs on the DGX, add its workflow files (`…@refs/heads/main`) to the runner group's
   selected workflows.
