#!/usr/bin/env bash
# shellcheck disable=SC2016  # check() evals its single-quoted expressions on purpose
# Regression test: generate-dashboard.sh must treat GitHub API values as untrusted.
#   1. HTML in repo descriptions / variables is escaped (public Pages page — stored XSS).
#   2. Numeric variables cannot run code via bash arithmetic (x='OUTPUT[$(cmd)]'; $((x))).
#   3. PROJECT_HOST is allowlisted (it lands in a class attribute).
#   4. The page is read-only unless --show-actions is passed: no workflow links, forms or scripts.
# Runs offline: a stub `gh` on PATH returns hostile values.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
marker="$work/PWNED"

cat >"$work/bin/gh" <<EOF
#!/usr/bin/env bash
jqf=""
for ((i = 1; i <= \$#; i++)); do
  [[ "\${!i}" == --jq ]] && { j=\$((i + 1)); jqf="\${!j}"; }
done
out() { if [[ -n "\$jqf" ]]; then jq -r "\$jqf" <<<"\$1"; else printf '%s' "\$1"; fi; }
case "\$*" in
  *"/repos?type=public"*)
    out '[{"name":"evil","html_url":"https://github.com/x/evil","description":"<script>alert(1)</script>","topics":["miramar-project","miramar-serving-vllm"]}]' ;;
  *variables/PROJECT_HOST*) out '{"value":"dgx\" onmouseover=\"alert(3)"}' ;;
  *variables/CURRENT_OLLAMA_MODEL) out '{"value":"<svg onload=alert(4)>"}' ;;
  *VRAM_GB* | *VRAM_USEABLE*) out '{"value":"OUTPUT[\$(touch $marker)]"}' ;;
  *_ACTIVE*) out '{"value":"true"}' ;;
  *variables/*) out '{"value":"v<i>x</i>"}' ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$work/bin/gh"

fail=0
check() {
  if eval "$2"; then echo "PASS: $1"; else
    echo "FAIL: $1"
    fail=1
  fi
}

PATH="$work/bin:$PATH" GH_TOKEN=fake \
  bash "$here/generate-dashboard.sh" --org x --output "$work/out.html" >/dev/null 2>&1 \
  || {
    echo "FAIL: generator exited non-zero"
    exit 1
  }

check "arithmetic on variable values runs no commands" '[[ ! -e "$marker" ]]'
check "no raw <script> from repo description" '! grep -q "<script>alert" "$work/out.html"'
check "description rendered escaped" 'grep -q "&lt;script&gt;alert(1)" "$work/out.html"'
check "no raw <svg> from model variable" '! grep -q "<svg onload" "$work/out.html"'
check "no attribute breakout from PROJECT_HOST" '! grep -q "onmouseover" "$work/out.html"'
check "no raw tags from generic variables" '! grep -q "<i>x</i>" "$work/out.html"'

PATH="$work/bin:$PATH" GH_TOKEN=fake \
  bash "$here/generate-dashboard.sh" --org x --output "$work/actions.html" --show-actions >/dev/null 2>&1 \
  || {
    echo "FAIL: generator exited non-zero with --show-actions"
    exit 1
  }
check "default page links to no workflow" '! grep -q "actions/workflows" "$work/out.html"'
check "default page has no buttons, forms or scripts" '! grep -qiE "<(button|form|input|script)" "$work/out.html"'
for wf in deploy-dashboard create-project delete-project; do
  check "--show-actions links to $wf" 'grep -q "actions/workflows/$wf.yaml" "$work/actions.html"'
done
check "published page never uses --show-actions" \
  '! grep -q -e "--show-actions" "$here/../../.github/workflows/deploy-dashboard.yaml"'
for page in out actions; do
  check "$page.html has a heading for every column" \
    '[[ $(grep -o "<th>" "$work/$page.html" | wc -l) -eq $(grep -o "<td>" "$work/$page.html" | wc -l) ]]'
done

exit "$fail"
