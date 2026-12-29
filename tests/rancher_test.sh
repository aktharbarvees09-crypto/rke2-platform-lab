#!/usr/bin/env bash
# rancher_test.sh - on a running RKE2 node: install cert-manager and Rancher, log in through the API and
# check that Rancher sees this cluster as active.
set -euo pipefail
# shellcheck source=tests/common.sh
. "$(dirname "$0")/common.sh"
bootstrap=Lab-only-Rancher-2026
pf=""
trap '[ -n "$pf" ] && kill "$pf" 2> /dev/null || true' EXIT
api() { curl -sk -m 10 "$@"; }

step "cert-manager $CERT_MANAGER_VERSION"
helm repo add jetstack https://charts.jetstack.io > /dev/null
helm repo add rancher-latest https://releases.rancher.com/server-charts/latest > /dev/null
helm repo update > /dev/null
helm upgrade --install cert-manager jetstack/cert-manager -n cert-manager --create-namespace \
  --version "$CERT_MANAGER_VERSION" --set crds.enabled=true --wait --timeout 10m > /dev/null
ok "cert-manager installed"

step "Rancher $RANCHER_VERSION"
helm upgrade --install rancher rancher-latest/rancher -n cattle-system --create-namespace \
  --version "$RANCHER_VERSION" -f "$repo/platform/rancher/values.yaml" --set bootstrapPassword="$bootstrap" \
  --wait --timeout 15m > /dev/null
wait_for "Rancher deployment ready" 900 kubectl -n cattle-system rollout status deploy/rancher --timeout=5s

step "Rancher API"
kubectl -n cattle-system port-forward svc/rancher 8443:443 > /dev/null 2>&1 &
pf=$!
pong() { [ "$(api https://127.0.0.1:8443/ping)" = pong ]; }
wait_for "Rancher answers /ping" 120 pong
token=$(api -X POST -H 'Content-Type: application/json' \
  -d "{\"username\": \"admin\", \"password\": \"$bootstrap\", \"responseType\": \"json\"}" \
  'https://127.0.0.1:8443/v3-public/localProviders/local?action=login' \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("token", ""))')
if [ -n "$token" ]; then ok "logged in as admin with the bootstrap password"; else bad "login failed"; fi
local_state() {
  api -H "Authorization: Bearer $token" https://127.0.0.1:8443/v3/clusters/local \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("state", ""))'
}
active() { [ "$(local_state)" = active ]; }
wait_for "Rancher shows this RKE2 cluster as active" 600 active
equals "local cluster state" active "$(local_state)"
echo "    Kubernetes version Rancher reports: $(api -H "Authorization: Bearer $token" https://127.0.0.1:8443/v3/clusters/local \
  | python3 -c 'import json,sys; print(json.load(sys.stdin).get("version", {}).get("gitVersion", "?"))')"

finish RANCHER
