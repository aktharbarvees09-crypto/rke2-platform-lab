#!/usr/bin/env bash
# velero_test.sh - on a running RKE2 node: back up a namespace with its volume data, delete it,
# restore it and measure the recovery time.
set -euo pipefail
# shellcheck source=tests/common.sh
. "$(dirname "$0")/common.sh"
s3_user=velero s3_pass=lab-only-change-me-123
pf=""
trap '[ -n "$pf" ] && kill "$pf" 2> /dev/null || true' EXIT

data_sum() { kubectl -n orders exec deploy/orders-db -- sh -c 'cd /data && sha256sum payments.bin orders.csv'; }
phase() { kubectl -n velero get "$1" "$2" -o jsonpath='{.status.phase}'; }

step "Storage: local-path provisioner as the default storage class"
kubectl apply -f "https://raw.githubusercontent.com/rancher/local-path-provisioner/$LOCAL_PATH_VERSION/deploy/local-path-storage.yaml" > /dev/null
# Velero file-system backup cannot copy hostPath volumes, the provisioner's default type: use "local" volumes
kubectl patch storageclass local-path -p '{"metadata": {"annotations": {"storageclass.kubernetes.io/is-default-class": "true", "defaultVolumeType": "local"}}}' > /dev/null
wait_for "local-path provisioner ready" 180 kubectl -n local-path-storage rollout status deploy/local-path-provisioner --timeout=5s

step "Backup store (S3-compatible) and a bucket for Velero"
kubectl apply -f "$repo/platform/velero/backup-store.yaml" > /dev/null
wait_for "SeaweedFS ready" 300 kubectl -n backup-store rollout status deploy/seaweedfs --timeout=5s
kubectl -n backup-store port-forward svc/seaweedfs 8333:8333 > /dev/null 2>&1 &
pf=$!
make_bucket() {
  AWS_ACCESS_KEY_ID=$s3_user AWS_SECRET_ACCESS_KEY=$s3_pass AWS_REQUEST_CHECKSUM_CALCULATION=when_required \
    aws --endpoint-url http://127.0.0.1:8333 --region us-east-1 s3 mb s3://velero
}
wait_for "bucket velero created" 120 make_bucket
kill "$pf"; pf=""

step "Install Velero $VELERO_VERSION with file-system backup (node agent)"
if ! command -v velero > /dev/null; then
  curl -sSfL "https://github.com/vmware-tanzu/velero/releases/download/$VELERO_VERSION/velero-$VELERO_VERSION-linux-amd64.tar.gz" \
    | tar -xz -C /tmp && install -m 755 "/tmp/velero-$VELERO_VERSION-linux-amd64/velero" /usr/local/bin/velero
fi
creds=$(mktemp)
printf '[default]\naws_access_key_id=%s\naws_secret_access_key=%s\n' "$s3_user" "$s3_pass" > "$creds"
velero install --provider aws --image "velero/velero:$VELERO_VERSION" \
  --plugins "velero/velero-plugin-for-aws:$VELERO_AWS_PLUGIN_VERSION" \
  --bucket velero --secret-file "$creds" \
  --backup-location-config region=us-east-1,s3ForcePathStyle=true,s3Url=http://seaweedfs.backup-store.svc:8333,checksumAlgorithm= \
  --use-volume-snapshots=false --use-node-agent --default-volumes-to-fs-backup --wait > /dev/null
rm -f "$creds"
wait_for "backup location Available" 180 bash -c "[ \"\$(kubectl -n velero get backupstoragelocation default -o jsonpath='{.status.phase}')\" = Available ]"
kubectl apply -f "$repo/platform/velero/schedule.yaml" > /dev/null
check "nightly schedule exists" kubectl -n velero get schedule orders-nightly

step "The orders app, with 5 MB of data on its volume"
kubectl apply -k "$repo/platform/apps/orders" > /dev/null
wait_for "orders-db ready" 300 kubectl -n orders rollout status deploy/orders-db --timeout=5s
kubectl -n orders exec deploy/orders-db -- sh -c 'head -c 5000000 /dev/urandom > /data/payments.bin && seq 1 1000 | sed "s/^/order-/" > /data/orders.csv && sync'
before=$(data_sum)
while read -r line; do echo "    $line"; done <<< "$before"

step "Back up the orders namespace"
equals "orders volume type (must be local, not hostPath)" local \
  "$(kubectl get pv "$(kubectl -n orders get pvc orders-data -o jsonpath='{.spec.volumeName}')" -o jsonpath='{.spec.local.path}' | sed 's/.\+/local/')"
velero backup create orders-1 --include-namespaces orders --default-volumes-to-fs-backup --wait > /dev/null
equals "backup phase" Completed "$(phase backup orders-1)"
equals "volume data backed up" Completed \
  "$(kubectl -n velero get podvolumebackups -l velero.io/backup-name=orders-1 -o jsonpath='{.items[*].status.phase}')"
echo "    items in the backup: $(kubectl -n velero get backup orders-1 -o jsonpath='{.status.progress.itemsBackedUp}')"

step "Disaster: the whole orders namespace is deleted"
kubectl delete namespace orders --wait --timeout=180s > /dev/null
check "orders namespace is gone" bash -c "! kubectl get namespace orders"

step "Restore and time it"
start=$(date +%s)
velero restore create orders-restore-1 --from-backup orders-1 --wait > /dev/null
wait_for "orders-db running again" 300 kubectl -n orders rollout status deploy/orders-db --timeout=5s
rto=$(( $(date +%s) - start ))
equals "restore phase" Completed "$(phase restore orders-restore-1)"
equals "volume data restored" Completed \
  "$(kubectl -n velero get podvolumerestores -l velero.io/restore-name=orders-restore-1 -o jsonpath='{.items[*].status.phase}')"
equals "data checksums after restore" "$before" "$(data_sum)"
equals "ConfigMap value" uae-north "$(kubectl -n orders get configmap orders-config -o jsonpath='{.data.region}')"
equals "Secret value" lab-only-not-a-real-secret \
  "$(kubectl -n orders get secret orders-db-credentials -o jsonpath='{.data.password}' | base64 -d)"
echo "    recovery time (restore started -> app running with its data): ${rto}s"

finish VELERO
