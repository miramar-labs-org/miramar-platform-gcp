# Developer Notes

## Branch workflow

```sh
# 1. Create a branch off main
git checkout -b my-feature

# 2. Make changes, commit
git add <files>
git commit -m "..."

# 3. Push and open a PR
git push -u origin my-feature
gh pr create --title "..." --body "..."

# 4. Merge and clean up
gh pr merge --squash --delete-branch

# 5. Sync local main
git checkout main
git pull
git branch -d my-feature
```

`gh pr merge --squash` merges and deletes the remote branch in one shot.

## Branch protection

`main` requires a pull request before merging (0 approvals — self-merge is allowed). Direct pushes and force pushes are blocked. Stale review dismissal is on.

`enforce_admins` is **off** — org admins and Claude Code (which runs as the org owner) can push directly to `main` and merge without a PR.

### Remove protection

```sh
gh api repos/miramar-labs-org/miramar-platform-gcp/branches/main/protection --method DELETE
```

### Re-apply protection

```sh
gh api repos/miramar-labs-org/miramar-platform-gcp/branches/main/protection \
  --method PUT \
  --header "Content-Type: application/json" \
  --input - <<'EOF'
{
  "required_status_checks": null,
  "enforce_admins": false,
  "required_pull_request_reviews": {
    "required_approving_review_count": 0,
    "dismiss_stale_reviews": true,
    "require_code_owner_reviews": false
  },
  "restrictions": null,
  "allow_force_pushes": false,
  "allow_deletions": false
}
EOF
```

## Testing workflows before merging a PR

### Changes to an existing workflow

The workflow already exists on `main`, so GitHub can find it. Run it from your branch via CLI or UI:

```sh
gh workflow run deploy-ollama.yaml --ref my-feature --field model=llama3.3:70b-instruct-q4_K_M
gh run watch
```

Or via the GitHub UI: **Actions → [Workflow] → Run workflow → select branch → Run**.

### New workflow files

GitHub only discovers `workflow_dispatch` workflows that exist on the **default branch**. A workflow file that only exists on a feature branch cannot be triggered via the UI or `gh workflow run` — the API returns 404.

Workarounds:

**1. Add a `push` trigger on the feature branch** (recommended)

Add a `push` trigger scoped to the feature branch alongside `workflow_dispatch`. Every push to the branch fires the workflow with default inputs. Use `|| 'default'` fallbacks for all inputs since `push` events carry no `inputs`:

```yaml
on:
  push:
    branches:
      - my-feature
    paths:
      - '.github/workflows/my-workflow.yaml'  # scope to own file — without this, every push triggers every workflow on the branch
  workflow_dispatch:
    inputs:
      distro_name:
        default: dev

jobs:
  my-job:
    runs-on: ${{ inputs.runner || 'dgx' }}   # fallback required — push trigger carries no inputs
    steps:
      - run: echo "${{ inputs.distro_name || 'test' }}"  # fallback required
```

Push a commit to trigger it. **Remove the `push` trigger before merging** — a PR check (`pr-checks.yaml`) runs on every PR to `main` and fails if it finds push triggers on non-main branches.

**2. Run the underlying script directly**

For workflows whose core logic lives in a shell script (e.g. `scripts/dashboard/generate-dashboard.sh`), test the script independently without touching GHA at all. This validates everything except the Pages upload / artifact steps:

```sh
GH_TOKEN="$(gh auth token)" \
bash scripts/dashboard/generate-dashboard.sh \
  --org miramar-labs-org --output /tmp/preview/index.html
```

The DGX is **headless** — copy output files to `~/shared/` to open them from the laptop:

```sh
cp /tmp/preview/index.html ~/shared/dashboard-preview.html
# Open from Windows: \\spark-79b7\shared\dashboard-preview.html
# Open from WSL2:    /mnt/spark-shared/dashboard-preview.html
```

**3. `gh` CLI after merge to main**

Merge the PR first, then test on main. Revert with another PR if broken.

**4. `act` — run locally**

[`act`](https://github.com/nektos/act) runs GitHub Actions workflows locally using Docker. No push needed.

## PR checks

`pr-checks.yaml` runs automatically on every PR to `main` via a `pull_request` trigger. It currently checks:

- **No feature-branch push triggers** — fails if any workflow file has a `push` trigger scoped to a non-main branch
- **Local Markdown links** — fails if one points to a missing file
- **No secrets** — gitleaks scans the files and every commit in the PR; see [Secret scanning](secrets.md#secret-scanning)
- **Policy tests** — `tests/`: serving templates stay config only, the secret scan works, and workflow jobs that use a secret run in a protected environment

`pull_request` triggered workflows behave differently from `workflow_dispatch` — they run from the **PR branch HEAD**, not from `main`. This means a new `pull_request` workflow added on a feature branch will run correctly on that branch's own PR, without needing to be on `main` first.

> **PyYAML gotcha:** In YAML, bare `on` is parsed as the boolean `True` (not the string `"on"`). Any tooling that parses GitHub Actions workflow files with PyYAML must use `doc.get(True, doc.get('on', {}))` to read the trigger block.

## SSH argument passing gotcha

When a workflow passes positional args to a remote script via SSH, **SSH concatenates all command args with spaces into a single command string**. Empty string arguments are dropped in this concatenation:

```sh
# Local runner sends this:
ssh host bash -s -- "" "false" < script.sh

# Remote shell receives and parses:
bash -s -- false          # "" was dropped — $1="false", not $2
```

This causes silent arg-shifting. If the first arg is optional (e.g., `model`), the second arg (`delete_model`) lands in `$1`.

**Fix:** use `printf '%q'` on the caller side to produce a quoted empty string (`''`) that survives the concatenation:

```yaml
# In the workflow run: block
model=$(printf '%q' "${{ inputs.model }}")   # '' when blank
ssh ... "bash -s -- ${model} ${{ inputs.delete_model }}" < script.sh
```

The remote shell then sees `bash -s -- '' false` and correctly assigns $1="" and $2="false".

**Defence in the script:** guard against boolean bleed-through in case the workflow is called without the `printf '%q'` fix:

```bash
MODEL="${1:-}"
DELETE_MODEL="${2:-false}"
# Detect if SSH dropped the empty model arg and shifted delete_model into $1
if [[ ("$MODEL" == "true" || "$MODEL" == "false") && -z "${2:-}" ]]; then
  DELETE_MODEL="$MODEL"
  MODEL=""
fi
```

## Setting secrets

Workflows SSH with `HOST_SSH_KEY`, a dedicated CI key that no machine uses as
its own identity. To rotate it, generate a fresh key on a trusted machine, set
the secret, then swap the `ci-runner-*` line in `authorized_keys` on every host
workflows reach:

```sh
ssh-keygen -t ed25519 -N '' -C "ci-runner-$(date +%F)" -f /tmp/ci-runner
gh secret set HOST_SSH_KEY --org miramar-labs-org < /tmp/ci-runner
cat /tmp/ci-runner.pub   # add to each host's ~/.ssh/authorized_keys
shred -u /tmp/ci-runner
```

Never set `HOST_SSH_KEY` from a machine's own `~/.ssh/id_ed25519`.

API keys (never a GitHub PAT — workflows use GitHub App tokens, see `docs/configuration.md`):

```sh
gh secret set HF_TOKEN --body "hf_..."
gh secret set OPENAI_API_KEY --body "sk-..."
```

Or via **Settings → Secrets and variables → Actions → New repository secret**.

See [configuration.md](configuration.md) for the full list of org-level secrets and variables.

## ASCII box diagrams

Always use plain ASCII characters in box diagrams: `+` for corners, `-` for horizontal lines,
`|` for vertical lines, `->` for arrows, `v` for down arrows. Unicode box-drawing characters
(`┌─│└┐┘→▼`) have ambiguous display widths across fonts and terminals — they appear misaligned
for many readers even when `len()` reports equal lengths.

After creating or editing any box diagram, verify all box lines have equal `len()`:

```sh
python3 -c "
lines = open('docs/architecture.md').read().splitlines()
in_b = False
for i,l in enumerate(lines):
    if l.strip()==''\`\`\`': in_b = not in_b; continue
    if in_b and any(c in l for c in '+|'):
        print(f'L{i+1} len={len(l)}')"
```
