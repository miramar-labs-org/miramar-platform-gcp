# Windows laptop tooling

Bitvise SSH Client profiles for forwarding local ports on the Windows laptop to the on-prem machines. Load a profile in Bitvise via **Profiles → Open profile**, then click **Log in** to bring up all tunnels at once.

## Profiles

| File      | Target    | Host                                 |
| --------- | --------- | ------------------------------------ |
| `dgx.tlp` | DGX Spark | `spark-79b7.local` / `192.168.1.200` |
| `agx.tlp` | AGX Orin  | `orin.local` / `192.168.1.202`       |

Both profiles connect as user `aaron` using the MSI's own SSH key (`aaron@MSI`), which is in `authorized_keys` on the DGX and the AGX.

## Tunnel mappings

| Service              | dgx.tlp (local) | agx.tlp (local) | Remote port |
| -------------------- | --------------- | --------------- | ----------- |
| MLflow               | `5000`          | `5001`          | `5000`      |
| JupyterLab           | `8888`          | `8887`          | `8888`      |
| Ollama               | `11434`         | `11435`         | `11434`     |
| KFP UI               | `8080`          | `8081`          | `8080`      |
| NeMo / NIM           | `8082`          | `8083`          | `8082`      |
| KFP API              | `8890`          | `8891`          | `8890`      |
| Qdrant REST          | `6333`          | `6335`          | `6333`      |
| Qdrant gRPC          | `6334`          | `6336`          | `6334`      |
| Postgres             | `5432`          | `5433`          | `5432`      |
| Nsight coordinator   | `13001`         | `13002`         | `13001`     |

AGX ports are offset by +1 (or -1 for JupyterLab) so both profiles can run simultaneously without conflicts. Qdrant uses +2 offset on AGX since it occupies two consecutive ports.

**Note:** `.tlp` files are Bitvise's binary profile format, not plain text/XML — this table
is the source of truth for what forwarding rules *should* exist, but a new row here doesn't
update the `.tlp` files automatically. The Postgres and Nsight coordinator rows above (and
the pre-existing Nsight UI / Open WebUI gap) still need the forwarding rule added manually
in the Bitvise client (**Profile settings → New port forwarding rule**), then re-saved.
Both profiles may also still carry the retired Kubernetes dashboard rule (local `8001` on the DGX,
`8002` on the AGX). Nothing listens behind it any more, so delete it.
