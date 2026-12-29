#!/usr/bin/env bash
# lib.sh - shared helpers, sourced by the other scripts.
# shellcheck disable=SC2034  # variables are used by the scripts that source this file
repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=/dev/null
. "$repo/versions.env"
export KUBECONFIG=${KUBECONFIG:-/etc/rancher/rke2/rke2.yaml}
export PATH=/var/lib/rancher/rke2/bin:/usr/local/bin:$PATH   # kubectl, crictl and ctr ship with RKE2

wait_for() {  # description, timeout seconds, command...
  local desc=$1 limit=$2 start; shift 2
  start=$(date +%s)
  until "$@" > /dev/null 2>&1; do
    if [ $(( $(date +%s) - start )) -ge "$limit" ]; then echo "FAILED - $desc (gave up after ${limit}s)"; return 1; fi
    sleep 3
  done
  echo "ok  $desc ($(( $(date +%s) - start ))s)"
}
