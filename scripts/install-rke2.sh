#!/usr/bin/env bash
# install-rke2.sh - install a single RKE2 server at the version pinned in versions.env.
#   sudo ./scripts/install-rke2.sh                         # online
#   sudo ./scripts/install-rke2.sh -a /opt/rke2-artifacts  # air-gapped: binaries and images from a folder
#   sudo ./scripts/install-rke2.sh -r platform/airgap/registries.yaml   # pull images through a private registry
#   sudo ./scripts/install-rke2.sh -x platform/airgap/config-airgap.yaml  # extra settings added to config.yaml
# Exit codes: 0 node Ready, 2 failed, 3 usage error.
set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"

artifacts="" registries="" extra=""
while getopts "a:r:x:h" opt; do
  case $opt in
    a) artifacts=$OPTARG ;;
    r) registries=$OPTARG ;;
    x) extra=$OPTARG ;;
    h) sed -n '2,7p' "$0"; exit 0 ;;
    *) sed -n '2,7p' "$0"; exit 3 ;;
  esac
done
[ "$(id -u)" -eq 0 ] || { echo "UNKNOWN - run as root"; exit 3; }

install -d -m 755 /etc/rancher/rke2
install -m 600 "$repo/cluster/config.yaml" /etc/rancher/rke2/config.yaml
if [ -n "$extra" ]; then grep -v "^---" "$extra" >> /etc/rancher/rke2/config.yaml; fi
if [ -n "$registries" ]; then install -m 600 "$registries" /etc/rancher/rke2/registries.yaml; fi

if [ -n "$artifacts" ]; then
  for f in install.sh rke2.linux-amd64.tar.gz rke2-images.linux-amd64.tar.zst sha256sum-amd64.txt; do
    [ -f "$artifacts/$f" ] || { echo "FAILED - $artifacts/$f is missing (create it with scripts/airgap-bundle.sh)"; exit 2; }
  done
  INSTALL_RKE2_ARTIFACT_PATH="$artifacts" sh "$artifacts/install.sh"
else
  script=$(mktemp)
  curl -sfL https://get.rke2.io -o "$script"
  INSTALL_RKE2_VERSION="$RKE2_VERSION" sh "$script"
  rm -f "$script"
fi

systemctl enable --now rke2-server
wait_for "kubeconfig written" 300 test -s /etc/rancher/rke2/rke2.yaml
wait_for "node Ready" 300 bash -c 'kubectl get nodes --no-headers | grep -qw Ready'
wait_for "CoreDNS running" 300 kubectl -n kube-system rollout status deploy/rke2-coredns-rke2-coredns --timeout=5s
echo "OK - RKE2 $(kubectl version -o json | python3 -c 'import json,sys; print(json.load(sys.stdin)["serverVersion"]["gitVersion"])') is Ready"
