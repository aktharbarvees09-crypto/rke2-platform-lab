#!/usr/bin/env bash
# istio_test.sh - on a running RKE2 node: install Istio, then prove strict mTLS and identity-based access.
set -euo pipefail
# shellcheck source=tests/common.sh
. "$(dirname "$0")/common.sh"

http() {  # namespace, deployment, URL -> HTTP status code (000 when the connection is refused or reset)
  kubectl -n "$1" exec "deploy/$2" -c "$2" -- curl -s -o /dev/null -m 5 -w '%{http_code}' "$3" || true
}
has_sidecar() { grep -qw istio-proxy <<< "$(kubectl -n "$1" get pod -l "app=$2" -o jsonpath='{.items[0].spec.initContainers[*].name} {.items[0].spec.containers[*].name}')"; }

step "Install Istio $ISTIO_VERSION (control plane only)"
if ! command -v istioctl > /dev/null; then
  curl -sSfL "https://github.com/istio/istio/releases/download/$ISTIO_VERSION/istio-$ISTIO_VERSION-linux-amd64.tar.gz" | tar -xz -C /tmp
  install -m 755 "/tmp/istio-$ISTIO_VERSION/bin/istioctl" /usr/local/bin/istioctl
fi
istioctl install -y -f "$repo/platform/istio/istio.yaml" > /dev/null
wait_for "istiod ready" 300 kubectl -n istio-system rollout status deploy/istiod --timeout=5s

step "Deploy the shop (in the mesh) and legacy (outside it) namespaces"
kubectl apply -k "$repo/platform/apps/shop" > /dev/null
kubectl apply -k "$repo/platform/apps/legacy" > /dev/null
for d in web client intruder; do wait_for "shop/$d ready" 300 kubectl -n shop rollout status "deploy/$d" --timeout=5s; done
wait_for "legacy/curl ready" 300 kubectl -n legacy rollout status deploy/curl --timeout=5s
check "shop pods have an Istio sidecar" has_sidecar shop web
check "legacy pods have no sidecar" bash -c "! kubectl -n legacy get pod -l app=curl -o yaml | grep -q istio-proxy"

step "Before strict mode (Istio's default is permissive)"
plain_ok() { [ "$(http legacy curl http://web.shop:8080/hostname)" = 200 ]; }
wait_for "legacy (plain HTTP) -> web answers 200" 60 plain_ok || failures=$((failures + 1))

step "Strict mTLS: only sidecar-to-sidecar mutual TLS is accepted"
kubectl apply -f "$repo/platform/istio/mtls-strict.yaml" > /dev/null
wait_for "plain-text traffic is refused" 60 bash -c "[ \"\$(kubectl -n legacy exec deploy/curl -- curl -s -o /dev/null -m 5 -w '%{http_code}' http://web.shop:8080/hostname || true)\" = 000 ]"
equals "shop/client (mTLS) -> web" 200 "$(http shop client http://web:8080/hostname)"
xfcc=$(kubectl -n shop exec deploy/client -c client -- curl -s -m 5 'http://web:8080/header?key=X-Forwarded-Client-Cert' || true)
echo "    web saw the caller's certificate: ${xfcc:0:160}"
if [[ $xfcc == *"URI=spiffe://cluster.local/ns/shop/sa/client"* ]]; then ok "the caller's identity comes from its mTLS certificate"
else bad "no client certificate identity reached web"; fi

step "Authorization: only the client service account may call web"
equals "shop/intruder (in the mesh) -> web, before the policy" 200 "$(http shop intruder http://web:8080/hostname)"
kubectl apply -f "$repo/platform/istio/shop-authz.yaml" > /dev/null
# Connections opened before the policy keep the old rules until Envoy drains them (about 45 seconds),
# so wait until every request is denied, not just the first one on a new connection.
denied_every_time() {

  for _ in 1 2 3 4 5; do [ "$(http shop intruder http://web:8080/hostname)" = 403 ] || return 1; done
}
wait_for "intruder is denied on 5 requests in a row" 150 denied_every_time || failures=$((failures + 1))
equals "shop/intruder -> web" 403 "$(http shop intruder http://web:8080/hostname)"
equals "shop/client -> web" 200 "$(http shop client http://web:8080/hostname)"

finish ISTIO
