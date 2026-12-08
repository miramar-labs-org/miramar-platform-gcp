# Self-Hosted Runners

The repo uses a Docker-based GitHub Actions runner image for WSL2, DGX Spark,
and Jetson Orin.

| Image                                          | Architectures                |
| ---------------------------------------------- | ---------------------------- |
| `ghcr.io/miramar-labs-org/mlabs-runner:latest` | `linux/amd64`, `linux/arm64` |

The image is built by
[build-mlabs-runner.yml](../.github/workflows/build-mlabs-runner.yml) when
`mlabs-runner/**` changes on `main`.

## Image Contents

Base image: `nvidia/cuda:12.6.3-cudnn-runtime-ubuntu22.04`.

Included tooling:

- CI/CD: `docker-cli`, `kubectl`, `gcloud`, `terraform`, `gh`, `helm`, `ngc`,
  `make`, `openssh-client`, `zstd`
- ML: PyTorch, Hugging Face tooling, MLflow, TensorBoard, ONNX, scikit-learn,
  common scientific Python packages
- Audio/video: `ffmpeg`, `libsndfile1`, `sox`

Terraform is installed directly through the Hashicorp apt repo. The
`hashicorp/setup-terraform` action is intentionally not used.

Verify GPU access:

```sh
docker run --rm --gpus all ghcr.io/miramar-labs-org/mlabs-runner:latest \
  python -c "import torch; print(torch.cuda.is_available(), torch.cuda.get_device_name(0))"
```

## Launch

The launcher pulls the correct image variant for the host architecture and is
idempotent.

```sh
./scripts/gha/launch-runner.sh
./scripts/gha/launch-runner.sh --repo miramar-platform-gcp --detach
./scripts/gha/launch-runner.sh --ephemeral
```

Key options:

| Flag          | Default       | Description                                  |
| ------------- | ------------- | -------------------------------------------- |
| `--token`     | auto-fetched  | Runner registration token                    |
| `--name`      | hostname      | Runner display name                          |
| `--labels`    | auto-detected | `wsl2`, `dgx`, or `agx` plus standard labels |
| `--repo`      | org-level     | Scope to a repo                              |
| `--group`     | `Default`     | Runner group                                 |
| `--ephemeral` | false         | Deregister after one job                     |
| `--detach`    | false         | Run container in background                  |

If jobs queue while a runner is idle, check org runner group access:
**Org Settings -> Actions -> Runner groups -> Default -> Repository access**.

## Runner Scripts

| Script                               | Purpose                                          |
| ------------------------------------ | ------------------------------------------------ |
| `scripts/gha/launch-runner.sh`       | Pull and start the runner container              |
| `scripts/gha/stop-runner.sh`         | Stop and deregister the runner container         |
| `scripts/gha/runners.sh`             | List org runners                                 |
| `scripts/gha/install-runner.sh`      | Install a native runner without Docker           |
| `scripts/gha/flush-queues.sh`        | Cancel in-progress, queued, and waiting runs     |
| `scripts/gha/unregister-runner.sh`   | Remove a runner through the GitHub API           |
| `scripts/gha/sync-github-tf-vars.sh` | Sync Terraform variables to GitHub org variables |
| `scripts/gha/get-github-secrets.sh`  | Print WIF/GCP secret values after bootstrap      |

## Credentials and the runner container

Any job on a self-hosted runner can read the container's environment, so `launch-runner.sh`
passes **no PAT or API key** into it — only the runner's name/labels and a registration token
(valid 1 h). Before the Nov 2026 incident the container env carried the org-admin PAT, the GHCR
PAT and `HF_TOKEN`; that was removed.

**This is not a host boundary.** The container mounts `/var/run/docker.sock` and `~/.kube`, and
jobs can SSH to the host as the host user with the `HOST_SSH_KEY` CI key, so any job can act as
the host user and read host files, including the registrar App key. (The host's own SSH
identity is no longer mounted.) Treat every job on these runners as fully trusted: never run
fork/`pull_request` jobs from public repos on them.

**Only reviewed code reaches the runner.** The `Default` runner group (DGX `spark-79b7`) has
*restricted to selected workflows* on: an explicit list of workflow files pinned to
`@refs/heads/main`, across the repos that use the runner (66 entries as of 2026-11-29). A
workflow on any other branch, or a file not on the list, waits forever instead of running.
When a new repo or workflow needs the runner, add `owner/repo/.github/workflows/<file>@refs/heads/main`
to the group's selected workflows (org owner; needs `admin:org`). Jobs that don't need the host
(tests, lint, plain builds) run on GitHub-hosted runners instead.

The host mints the registration token with the `miramar-runner-registrar` GitHub App
(`scripts/gha/runner-app-token.sh`; permission: Organization → Self-hosted runners RW only).
Workflows get everything else per job from secrets: `HF_TOKEN`, `MIRAMAR_ORG_GHCR_PAT`, and a
1-hour App token for GitHub API writes (`docs/configuration.md`).

## Hardened runner (DGX, in testing)

The replacement for the container runner above on the DGX. It runs beside the container runner with its own
label, `dgx-hardened-test`, and takes only the break-out test until the rest of the plan is done.

| File | Purpose |
| --- | --- |
| `dgx/hardened-runner/install.sh` | Install, register or upgrade. Run by hand with `sudo` |
| `dgx/hardened-runner/uninstall.sh` | Remove the service, files and account |
| `dgx/hardened-runner/gh-runner.service` | The sandboxed system service |
| `dgx/hardened-runner/breakout_test.py` | Tries every way out; used by the two workflows below |
| [runner-breakout-test.yaml](../.github/workflows/runner-breakout-test.yaml) | Runs the break-out test on the DGX runner |
| [hardened-runner-ci.yaml](../.github/workflows/hardened-runner-ci.yaml) | Runs it on a throwaway GitHub machine for each PR that changes these files |

What a job gets:

- The `gh-runner` account: no `sudo`, login shell, extra groups or root capabilities.
- A read-only system without home folders, cluster files or host sockets such as Docker's. It can
  read the runner program but not change it.
- The internet only. This machine, the LAN, the pod network and the tailnet are closed, because some
  local ports need no login: the `kubectl proxy` on `127.0.0.1:8001` is cluster admin.
  DNS goes to public servers (`dgx/hardened-runner/resolv.conf`), because the host's resolver is local too.
- A clean start. The runner takes one job, exits and restarts. The restart kills leftover processes
  and wipes the work folder, home folder, temp folders and runner logs.

Known limits:

- A job runs as the same account as the runner, so it can read the runner's own GitHub registration
  key. Only list reviewed workflows on `main` in the runner group. If a job is ever suspect,
  uninstall and register again.
- Self-update is off, because the program files are read-only. GitHub stops sending jobs to a runner
  that is more than 30 days behind a release, so update `VERSION` and `SHA256` in `install.sh` and
  run it again at least monthly.
- There is no cluster, GPU or image-build access yet.

Install:

```sh
gh api -X POST orgs/miramar-labs-org/actions/runners/registration-token --jq .token \
  | sudo dgx/hardened-runner/install.sh
```

That needs the `admin:org` scope (`gh auth refresh -s admin:org`). Add `--group <name>` to use a
runner group other than `Default`. Then add
`miramar-labs-org/miramar-platform-gcp/.github/workflows/runner-breakout-test.yaml@refs/heads/main`
to the group's selected workflows and run **Runner Breakout Test**.

Remove:

```sh
sudo dgx/hardened-runner/uninstall.sh   # prints the command that takes it off GitHub
```

## DGX volume mounts

`launch-runner.sh` adds these mounts when running on the DGX (`dgx` label):

| Host path                  | Container path             | Purpose                                                                                                                   |
| -------------------------- | -------------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `~/.kube`                  | `/home/runner/.kube`       | kubeconfig for k3s cluster access                                                                                         |
| `/usr/local/bin`           | `/host-bin`                | Workflows can install binaries to the host (e.g. kubectl, helm)                                                           |
| `/run/avahi-daemon/socket` | `/run/avahi-daemon/socket` | `.local` mDNS resolution via host avahi daemon                                                                            |

## AGX volume mounts

`launch-runner.sh` adds the same mounts when running on AGX (`agx` label):

| Host path                  | Container path             | Purpose                                    |
| -------------------------- | -------------------------- | ------------------------------------------ |
| `~/.kube`                  | `/home/runner/.kube`       | kubeconfig for k3s cluster access          |
| `/usr/local/bin`           | `/host-bin`                | Workflows can install binaries to the host |
| `/run/avahi-daemon/socket` | `/run/avahi-daemon/socket` | `.local` mDNS resolution                   |

After any change to volume mounts in `launch-runner.sh`, restart the runner to apply:

```sh
# If managed by systemd (DGX / AGX):
systemctl --user restart mlabs-runner

# If running manually:
./scripts/gha/stop-runner.sh && ./scripts/gha/launch-runner.sh
```

## Persistent runner via systemd (DGX and AGX)

`mlabs-runner.service` keeps the runner alive across reboots on DGX Spark and AGX Orin. It is installed by `dgx/systemd/install.sh` (AGX: `agx/systemd/install.sh`) as part of the standard user service stack.

```sh
# Status
systemctl --user status mlabs-runner

# Live logs (runner registration, job pickup, deregistration)
journalctl --user -u mlabs-runner -f

# Manual restart (e.g. after rotating the registrar key)
systemctl --user restart mlabs-runner
```

Host-side settings are loaded from `~/.config/systemd/user/mlabs-runner.env` (chmod 600), created by `install.sh`. None of them reach the container. Edit and restart if you rotate the key:

```sh
vi ~/.config/systemd/user/mlabs-runner.env
# RUNNER_APP_CLIENT_ID=Iv23...
# RUNNER_APP_KEY_FILE=/home/aaron/.config/mlabs-runner/registrar.pem   # chmod 600
# GITHUB_ORG_GHCR_PAT=ghp_...    # read:packages; host docker login only
systemctl --user restart mlabs-runner
```

`ExecStop` runs `stop-runner.sh` on service stop/reboot — the runner deregisters gracefully from GitHub before the container exits (`TimeoutStopSec=40`). `ExecStartPre` stops any stale container before launch, which means **`systemctl --user restart mlabs-runner` will interrupt any in-flight job** — avoid restarting while a workflow is running.

## Rebuild

```sh
gh workflow run build-mlabs-runner.yml \
  --field runner_version=2.334.0
```

Local multi-arch build:

```sh
docker buildx build \
  --platform linux/amd64,linux/arm64 \
  --build-arg RUNNER_VERSION=2.334.0 \
  -f mlabs-runner/Dockerfile \
  -t ghcr.io/miramar-labs-org/mlabs-runner:local \
  mlabs-runner/
```
