#!/usr/bin/env bash
# flux_test.sh - on a running RKE2 node: install Flux, sync the shop app from git, prove drift is repaired.
# FLUX_BRANCH and FLUX_COMMIT pick what to sync (CI sets them to the commit under test).
set -euo pipefail
# shellcheck source=tests/common.sh
. "$(dirname "$0")/common.sh"
branch=${FLUX_BRANCH:-main}
commit=${FLUX_COMMIT:-}

step "Install Flux $FLUX_VERSION"
if ! command -v flux > /dev/null; then
  curl -sSfL "https://github.com/fluxcd/flux2/releases/download/v$FLUX_VERSION/flux_${FLUX_VERSION}_linux_amd64.tar.gz" | tar -xz -C /usr/local/bin flux
fi
flux check --pre > /dev/null
flux install --components=source-controller,kustomize-controller > /dev/null
wait_for "Flux controllers ready" 300 kubectl -n flux-system wait --for=condition=Available deploy --all --timeout=5s

step "Point Flux at this repository ($branch${commit:+ @ ${commit:0:7}})"
kubectl apply -f "$repo/platform/flux/platform-source.yaml" > /dev/null
patch="{\"spec\": {\"ref\": {\"branch\": \"$branch\"${commit:+, \"commit\": \"$commit\"}}}}"
kubectl -n flux-system patch gitrepository platform --type merge -p "$patch" > /dev/null
kubectl apply -f "$repo/platform/flux/shop.yaml" > /dev/null
wait_for "source fetched from GitHub" 180 kubectl -n flux-system wait gitrepository/platform --for=condition=Ready --timeout=5s
wait_for "shop applied and healthy" 300 kubectl -n flux-system wait kustomization/shop --for=condition=Ready --timeout=5s
echo "    revision: $(kubectl -n flux-system get gitrepository platform -o jsonpath='{.status.artifact.revision}')"
check "shop/web exists (created by Flux, not by hand)" kubectl -n shop get deploy web
equals "web is owned by the Flux Kustomization" shop \
  "$(kubectl -n shop get deploy web -o jsonpath='{.metadata.labels.kustomize\.toolkit\.fluxcd\.io/name}')"

step "Drift: someone deletes the web deployment by hand"
kubectl -n shop delete deploy web --wait > /dev/null
check "web is gone" bash -c "! kubectl -n shop get deploy web"
flux reconcile kustomization shop > /dev/null
wait_for "Flux recreated web from git" 180 kubectl -n shop rollout status deploy/web --timeout=5s

step "Drift: someone scales web to 3 replicas by hand"
kubectl -n shop scale deploy web --replicas=3 > /dev/null
flux reconcile kustomization shop > /dev/null
one_replica() { [ "$(kubectl -n shop get deploy web -o jsonpath='{.spec.replicas}')" = 1 ]; }
wait_for "Flux put replicas back to 1, as in git" 120 one_replica

finish FLUX
