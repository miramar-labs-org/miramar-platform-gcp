# SSH Runbook: DGX, Orin, MSI, and WSL2

This runbook documents the current SSH topology for the lab.

For WSL2 lifecycle details, read [../wsl2/TECHNICAL.md](../wsl2/TECHNICAL.md).
For WSL2 operator commands, read [../wsl2/README.md](../wsl2/README.md).

## Current Model

Per-machine keys (since 2026-11-29). Every machine and every WSL2 distro has
its own `~/.ssh/id_ed25519` and its own local `~/.ssh/authorized_keys` listing
exactly the machines allowed to log in. Nothing SSH-related lives in a shared
or SMB folder: a leaked share must not hand out a private key or the ability to
add one to `authorized_keys`.

| Machine     | Key comment               | Its `authorized_keys` trusts                                |
| ----------- | ------------------------- | ----------------------------------------------------------- |
| MSI         | `aaron@MSI`               | — (Windows)                                                 |
| DGX / Spark | `aaron@spark-79b7-<date>` | MSI, MSI NVIDIA Sync, CI, Orin, each WSL2 distro            |
| Orin        | `aaron@agx-<date>`        | MSI, MSI NVIDIA Sync, DGX (add CI if workflows target Orin) |
| WSL2 distro | `aaron@wsl-<name>-<date>` | MSI, MSI NVIDIA Sync, CI, DGX                               |

GitHub Actions uses its own key, the `HOST_SSH_KEY` org secret
(`ci-runner-<date>`). Its public key must be in `authorized_keys` on every host a
workflow SSHes into. GitHub access from the DGX uses a separate
`~/.ssh/id_ed25519_github_spark_account` key.

Adding a machine:

1. Generate its key locally: `ssh-keygen -t ed25519 -C "aaron@<host>-$(date +%F)"`.
2. Append its `.pub` to `authorized_keys` on each machine it must reach.
3. Append the public keys of the machines that must reach it to its own
   `authorized_keys`.
4. Verify host keys out of band (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`
   on the console) before accepting them.

Retiring a machine: delete its line from every `authorized_keys`. No other key
needs to change.

## Machines

| Machine            | Hostname                       | DNS                       | SSH alias      |
| ------------------ | ------------------------------ | ------------------------- | -------------- |
| DGX / Spark        | `spark-79b7`                   | `spark-79b7.local`        | `spark`, `dgx` |
| Jetson Orin        | `orin`                         | `orin.local`              | `orin`         |
| MSI Windows laptop | `msi`                          | `msi.local`               | `msi`          |
| WSL2 distro on MSI | distro name, for example `dev` | on-demand through Windows | `wsl2-<name>`  |

## Supported Paths

```text
spark -> orin
orin  -> spark

spark -> wsl2-<name>
orin  -> wsl2-<name>

wsl2-<name> -> spark
wsl2-<name> -> orin
```

WSL2-to-WSL2 peer checks are intentionally not part of CI. The `wsl2-<name>`
aliases are on-demand endpoints reached through Windows OpenSSH and `wsl.exe`,
not a resident WSL2 peer mesh.

## Workflows

The WSL2 and shared-SSH workflows (Setup Shared SSH Store, WSL2 Provision,
WSL2 Verify SSH Topology, WSL2 Unprovision) were removed on 2026-11-17. They had
not run since May 2026 and wrote SSH keys to disk. Recover them from git history
(before the removal commit) if WSL2 distros are needed again. The scripts in
`wsl2/` remain for manual use.

## Orin One-Time Prerequisites

Run these on the Orin console as the default user. Orin keeps a local `~/.ssh`;
older setups symlinked it into a CIFS-mounted shared store, so remove any
leftover links first:

```bash
mkdir -p -m 700 ~/.ssh
find ~/.ssh -maxdepth 1 -type l -delete
[ -f ~/.ssh/id_ed25519 ] || ssh-keygen -t ed25519 -N '' -C "aaron@agx-$(date +%F)" -f ~/.ssh/id_ed25519
touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys
```

Then append the public keys of the MSI, the DGX, and (if workflows deploy to
Orin) the `HOST_SSH_KEY` CI key to `~/.ssh/authorized_keys`, and add Orin's
`~/.ssh/id_ed25519.pub` to the DGX's `authorized_keys`.

## Current Known-Good Commands

Replace `<name>` with the active WSL2 distro name, for example `dev`.

From DGX:

```bash
ssh orin hostname
ssh wsl2-<name> hostname
```

From Orin:

```bash
ssh spark hostname
ssh wsl2-<name> hostname
```

From WSL2:

```bash
ssh spark hostname
ssh orin hostname
```

From MSI Windows PowerShell:

```powershell
ssh wsl2-<name> hostname
```

BatchMode check:

```bash
ssh -o BatchMode=yes wsl2-<name> hostname
```

## Direct Ports

Each WSL2 distro still has a unique direct sshd port for provisioning readiness
checks and manual diagnostics:

```text
dev  -> 2222
test -> 2223
```

Do not use direct ports as the normal Spark/Orin access path. Normal access uses
the generated `wsl2-<name>` alias.

Probe candidate ports before adding a distro:

```powershell
cd path\to\miramar-platform-gcp\wsl2
.\probe-ssh-ports.ps1 -Distro dev -StartPort 2222 -EndPort 2299
```

## Bitvise Tunnel Configuration

Create one Bitvise SSH profile per machine. The SSH connection for both profiles uses port 22. The tunnel rows below go in the **C2S** (client-to-server) forwarding tab.

### DGX (spark-79b7.local — 192.168.1.200)

| Listen interface | Port    | Destination host | Port    | Comment       |
| ---------------- | ------- | ---------------- | ------- | ------------- |
| `127.0.0.1`      | `8001`  | `127.0.0.1`      | `8001`  | K8s dashboard |
| `127.0.0.1`      | `8888`  | `127.0.0.1`      | `8888`  | JupyterLab    |
| `127.0.0.1`      | `5000`  | `127.0.0.1`      | `5000`  | MLflow        |
| `127.0.0.1`      | `8080`  | `127.0.0.1`      | `8080`  | KFP UI        |
| `127.0.0.1`      | `8082`  | `127.0.0.1`      | `8082`  | NeMo / NIM    |
| `127.0.0.1`      | `8890`  | `127.0.0.1`      | `8890`  | KFP API       |
| `127.0.0.1`      | `11434` | `127.0.0.1`      | `11434` | Ollama        |
| `127.0.0.1`      | `6333`  | `127.0.0.1`      | `6333`  | Qdrant REST   |
| `127.0.0.1`      | `6334`  | `127.0.0.1`      | `6334`  | Qdrant gRPC   |
| `127.0.0.1`      | `8889`  | `127.0.0.1`      | `8889`  | Nsight UI     |
| `127.0.0.1`      | `8084`  | `127.0.0.1`      | `8084`  | Open WebUI    |

### AGX (orin.local — 192.168.1.202)

Local ports are offset so both profiles can run simultaneously without conflicts.

| Listen interface | Port    | Destination host | Port    | Comment       |
| ---------------- | ------- | ---------------- | ------- | ------------- |
| `127.0.0.1`      | `8002`  | `127.0.0.1`      | `8001`  | K8s dashboard |
| `127.0.0.1`      | `8887`  | `127.0.0.1`      | `8888`  | JupyterLab    |
| `127.0.0.1`      | `5001`  | `127.0.0.1`      | `5000`  | MLflow        |
| `127.0.0.1`      | `8081`  | `127.0.0.1`      | `8080`  | KFP UI        |
| `127.0.0.1`      | `8083`  | `127.0.0.1`      | `8082`  | NeMo / NIM    |
| `127.0.0.1`      | `8891`  | `127.0.0.1`      | `8890`  | KFP API       |
| `127.0.0.1`      | `11435` | `127.0.0.1`      | `11434` | Ollama        |
| `127.0.0.1`      | `6335`  | `127.0.0.1`      | `6333`  | Qdrant REST   |
| `127.0.0.1`      | `6336`  | `127.0.0.1`      | `6334`  | Qdrant gRPC   |
| `127.0.0.1`      | `8892`  | `127.0.0.1`      | `8889`  | Nsight UI     |
| `127.0.0.1`      | `8085`  | `127.0.0.1`      | `8084`  | Open WebUI    |

## Troubleshooting

### `ssh wsl2` Opens the MSI Windows Shell

Cause: `ssh wsl2` is hitting Windows OpenSSH on port `22`.

Fix: use the generated distro alias:

```bash
ssh wsl2-<name> hostname
```

Do not add a generic `Host wsl2` block for normal operation.

### `ssh wsl2-<name>` Asks for a Password

Likely causes:

- The client's public key is not in the distro's `~/.ssh/authorized_keys`, or
  in the MSI's Windows `authorized_keys` (the ProxyCommand logs in to Windows
  first with the same key).
- `~/.ssh` inside the distro still holds symlinks into an old shared store that
  no longer exists.
- The `wsl2-<name>` alias in the client's `~/.ssh/config` is stale.

Fix, inside the distro as root:

```bash
/usr/local/bin/setup-shared-ssh.sh <dgx_ip> aaron <name> <port> msi.local /path/to/trusted-keys.pub
```

It replaces old symlinks with local files, keeps or creates the distro's own
key, adds the listed public keys, and prints the distro's public key and the
`wsl2-<name>` alias to install on the client.

### WSL2 Distro Is `Stopped`

This is expected when no Windows-side `wsl.exe` client is attached. The next
supported SSH connection through `wsl2-<name>` should start the distro on
demand.

### `ssh: Could not resolve hostname orin.local`

Inside WSL2, verify mDNS support:

```bash
getent hosts orin.local
getent hosts spark-79b7.local
getent hosts msi.local
```

If missing, rerun WSL2 provisioning. For manual diagnostics inside the distro:

```bash
sudo apt update
sudo apt install -y avahi-daemon libnss-mdns
sudo systemctl enable --now avahi-daemon
sudo sed -i 's/^hosts:.*/hosts: files mdns4_minimal [NOTFOUND=return] dns/' /etc/nsswitch.conf
sudo systemctl restart avahi-daemon
sudo systemctl restart systemd-resolved 2>/dev/null || true
```

### Windows Firewall Command Fails

Cause: the command was not run from Administrator PowerShell.

For normal provisioning, let **WSL2 Provision** open the firewall rule. For
manual diagnostics, open Administrator PowerShell and rerun the firewall command
for the distro's direct sshd port.

### WSL2-to-WSL2 Peer Check Fails

That path is unsupported in CI. Do not add WSL2-to-WSL2 checks back to
`verify-ssh-topology.yaml`.

## End State

```text
DGX  -> ssh wsl2-<name> -> WSL2 distro Linux shell through on-demand wsl.exe
Orin -> ssh wsl2-<name> -> WSL2 distro Linux shell through on-demand wsl.exe
WSL2 -> ssh spark       -> DGX / Spark
WSL2 -> ssh orin        -> Jetson Orin
WSL2 -> ssh msi         -> MSI Windows shell on port 22
```

Each machine manages its own `~/.ssh/config`, `known_hosts`, `authorized_keys`,
and identity locally.
