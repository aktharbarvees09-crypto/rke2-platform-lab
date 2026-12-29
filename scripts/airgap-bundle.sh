#!/usr/bin/env bash
# airgap-bundle.sh - on a machine WITH internet: download everything RKE2 needs to install offline,
# and check it against the release checksums. Copy the folder to the air-gapped server afterwards.
#   ./scripts/airgap-bundle.sh /opt/rke2-artifacts
# Exit codes: 0 done, 2 failed, 3 usage error.
set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
dir=${1:?usage: airgap-bundle.sh DIRECTORY}
mkdir -p "$dir"
base="https://github.com/rancher/rke2/releases/download/${RKE2_VERSION//+/%2B}"
for f in rke2-images.linux-amd64.tar.zst rke2.linux-amd64.tar.gz sha256sum-amd64.txt; do
  curl -sSfL -o "$dir/$f" "$base/$f"
done
curl -sSfL -o "$dir/install.sh" https://get.rke2.io
(cd "$dir" && grep -E ' (rke2-images\.linux-amd64\.tar\.zst|rke2\.linux-amd64\.tar\.gz)$' sha256sum-amd64.txt | sha256sum -c --quiet -) \
  || { echo "FAILED - checksum mismatch in $dir"; exit 2; }
echo "OK - RKE2 $RKE2_VERSION air-gap bundle in $dir ($(du -sh "$dir" | cut -f1)), checksums verified"
