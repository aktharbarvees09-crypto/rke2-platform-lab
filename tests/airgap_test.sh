#!/usr/bin/env bash
# airgap_test.sh - prove an RKE2 install works with no access to public registries.
# Runs on a fresh machine (no RKE2 yet). While online: download the RKE2 bundle, install Harbor from its
# offline installer and copy one app image into it. Then cut off Docker Hub and the other public
# registries, install RKE2 from the bundle, and check that images come from Harbor only.
set -euo pipefail
# shellcheck source=tests/common.sh
. "$(dirname "$0")/common.sh"
export HARBOR_ADMIN_PASSWORD=Lab-only-Harbor-2026
harbor=harbor.lab.local:8085
crane_version=v0.22.1

pod_phase() { kubectl get pod "$1" -o jsonpath='{.status.phase}'; }
pull_error() { grep -qE 'ErrImagePull|ImagePullBackOff' <<< "$(kubectl get pod "$1" -o jsonpath='{.status.containerStatuses[0].state.waiting.reason}')"; }

step "Online preparation: RKE2 bundle, Harbor, and the app image"
"$repo/scripts/airgap-bundle.sh" /opt/rke2-artifacts
echo "127.0.0.1 harbor.lab.local" >> /etc/hosts
"$repo/scripts/harbor-install.sh" harbor.lab.local
curl -sSfL "https://github.com/google/go-containerregistry/releases/download/$crane_version/go-containerregistry_Linux_x86_64.tar.gz" | tar -xz -C /usr/local/bin crane
crane auth login "$harbor" -u admin -p "$HARBOR_ADMIN_PASSWORD" > /dev/null
crane copy --insecure --platform linux/amd64 docker.io/library/nginx:stable-alpine "$harbor/library/nginx:stable-alpine" > /dev/null
check "nginx:stable-alpine is in Harbor" crane digest --insecure "$harbor/library/nginx:stable-alpine"

step "Cut off the public registries"
for h in registry-1.docker.io index.docker.io auth.docker.io docker.io production.cloudflare.docker.com \
         registry.rancher.com quay.io ghcr.io registry.k8s.io; do
  printf '0.0.0.0 %s\n:: %s\n' "$h" "$h" >> /etc/hosts
done
check "Docker Hub is unreachable from this machine" bash -c "! curl -s -m 5 -o /dev/null https://registry-1.docker.io/v2/"

step "Install RKE2 $RKE2_VERSION from the bundle, with Harbor as the only registry"
"$repo/scripts/install-rke2.sh" -a /opt/rke2-artifacts -r "$repo/platform/airgap/registries.yaml" -x "$repo/platform/airgap/config-airgap.yaml"
wait_for "all system pods running (their images came from the bundle)" 300 \
  bash -c "! kubectl get pods -n kube-system --no-headers | grep -vE 'Running|Completed'"

step "An app image is pulled through Harbor"
kubectl run web --image=docker.io/library/nginx:stable-alpine --restart=Never > /dev/null
wait_for "web is Running" 180 bash -c "[ \"\$(kubectl get pod web -o jsonpath='{.status.phase}')\" = Running ]"
equals "web pod phase" Running "$(pod_phase web)"
# Harbor writes its logs to /var/log/harbor (through its own syslog container), not to docker logs
# containerd asks the mirror with HEAD or GET .../manifests/<tag or digest>?ns=docker.io
served() { grep -qsE '"(GET|HEAD) /v2/library/nginx/manifests/' /var/log/harbor/proxy.log; }
wait_for "Harbor's access log shows it served the nginx manifest" 60 served || failures=$((failures + 1))
grep -sE '"(GET|HEAD) /v2/library/nginx/manifests/' /var/log/harbor/proxy.log | tail -n 2 | cut -c1-200 | sed 's/^/    /' || true
pull_count() {
  curl -s -u "admin:$HARBOR_ADMIN_PASSWORD" "http://$harbor/api/v2.0/projects/library/repositories/nginx" \
    | python3 -c 'import json,sys; print(json.load(sys.stdin).get("pull_count", 0))'
}
counted() { [ "$(pull_count)" -ge 1 ]; }
wait_for "Harbor's pull counter for library/nginx went up (it updates in the background)" 120 counted || failures=$((failures + 1))

step "An image that is not in Harbor cannot be pulled"
kubectl run blocked --image=docker.io/library/redis:alpine --restart=Never > /dev/null
wait_for "redis fails to pull (it is not in Harbor and Docker Hub is cut off)" 120 pull_error blocked
check "blocked pod is not running" bash -c "[ \"\$(kubectl get pod blocked -o jsonpath='{.status.phase}')\" != Running ]"

finish AIRGAP
