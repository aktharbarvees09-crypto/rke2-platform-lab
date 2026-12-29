# rke2-platform-lab

[![CI](https://github.com/aktharbarvees09-crypto/rke2-platform-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/aktharbarvees09-crypto/rke2-platform-lab/actions/workflows/ci.yml)

A Kubernetes platform on **RKE2**: Rancher, Istio strict mTLS, Flux GitOps, Velero backups and an air-gapped install with Harbor. Every part is installed and tested on a real RKE2 cluster in GitHub Actions on every change: six jobs, each on a fresh machine.

| Part | What CI proves |
|---|---|
| **RKE2** | A pinned RKE2 version installs and the node becomes Ready. 3-server HA configs are in `cluster/ha/` |
| **Istio** | Plain-text traffic from outside the mesh is refused under strict mTLS. Callers carry a verified identity from their certificate. An `AuthorizationPolicy` lets only one service account call the web app: the "intruder" gets 403 |
| **Flux** | The cluster pulls the shop app from this repository. A deployment deleted by hand is recreated from git, and a deployment scaled by hand is put back |
| **Velero** | Back up a namespace with 5 MB of volume data, delete the whole namespace, restore it. The data checksums, ConfigMap and Secret all match. Recovery time is printed |
| **Air-gapped install** | Download the RKE2 bundle and install Harbor from its offline installer, then cut off Docker Hub and every other public registry. RKE2 installs and runs from the bundle. An app image is pulled through Harbor, and an image that is not in Harbor fails to pull |
| **Rancher** | cert-manager and Rancher install on RKE2. Login through the Rancher API works, and Rancher reports the cluster as active |

All versions are pinned in [`versions.env`](versions.env): RKE2 v1.36.8, Rancher 2.16.0, Istio 1.32.2, Flux 2.10.2, Velero 1.19.0, Harbor 2.15.5 and cert-manager 1.22.0. RKE2 is one minor version behind the newest, inside the range that both Rancher 2.16 and Istio 1.32 support. Harbor is 2.15.5 because 2.16.0 is tagged but has no offline installer published yet.

## Results from CI

All six jobs pass on the same commit (each on a fresh GitHub Actions machine):

```
RKE2     OK - RKE2 v1.36.8+rke2r1 is Ready                       node Ready in 26-40s
Istio    ok: legacy (no sidecar) -> web refused under strict mTLS
         ok: the caller's identity comes from its mTLS certificate (spiffe://cluster.local/ns/shop/sa/client)
         ok: intruder is denied on 5 requests in a row; shop/intruder -> web = 403, shop/client -> web = 200
Flux     ok: Flux recreated web from git; ok: Flux put replicas back to 1, as in git
Velero   ok: volume data backed up = Completed; ok: data checksums after restore match
         recovery time (restore started -> app running with its data): 8s
Air-gap  OK - air-gap bundle (863M), checksums verified; ok: Docker Hub is unreachable from this machine
         ok: all system pods running (their images came from the bundle)
         ok: Harbor served the nginx manifest; ok: redis fails to pull (not in Harbor, Docker Hub cut off)
Rancher  ok: logged in as admin; ok: Rancher shows this RKE2 cluster as active (v1.36.8+rke2r1)
```

Two lessons the tests caught on the way, now handled in the scripts:
- **Velero skipped the volume data** at first: file-system backup cannot copy `hostPath` volumes, the local-path provisioner's default. The storage class now creates `local` volumes, and the test checks the PV type.
- **An Istio policy is not instant for existing connections.** Right after the AuthorizationPolicy was applied, a request on an already-open connection still got 200, because Envoy keeps old connections on the old rules until they drain. The test waits until every request is denied, not just the first one.

## Layout

```
versions.env                  every version in one place
cluster/config.yaml           RKE2 server config (etcd snapshots every 6 hours, 10 kept)
cluster/ha/                   3-server HA control plane and agent configs
scripts/install-rke2.sh       install online, or air-gapped from a bundle (-a), with a registry mirror (-r)
scripts/airgap-bundle.sh      download the RKE2 binaries and images, verify the release checksums
scripts/harbor-install.sh     Harbor from its offline installer
platform/apps/shop/           demo app in the mesh (web, client, intruder)
platform/apps/legacy/         a namespace outside the mesh
platform/apps/orders/         stateful app used for backup and restore
platform/istio/               control plane, mesh-wide strict mTLS, authorization policy
platform/flux/                GitRepository and Kustomization: this repo -> cluster
platform/velero/              S3 backup store for the lab and a nightly backup schedule
platform/airgap/              registry mirror (docker.io -> Harbor) and air-gap settings
platform/rancher/values.yaml  Rancher Helm values
tests/                        one test per part; CI runs each on its own RKE2 machine
```

## Run it on a Linux VM

Ubuntu 24.04 or Rocky Linux 9, 4 CPUs and 8 GB of memory (16 GB for Rancher), as root:

```bash
git clone https://github.com/aktharbarvees09-crypto/rke2-platform-lab && cd rke2-platform-lab
./scripts/install-rke2.sh
export KUBECONFIG=/etc/rancher/rke2/rke2.yaml PATH=/var/lib/rancher/rke2/bin:$PATH
kubectl get nodes

./tests/istio_test.sh        # or flux_test.sh, velero_test.sh, rancher_test.sh
```

`tests/airgap_test.sh` needs a fresh machine without RKE2, because it installs RKE2 itself after cutting off the public registries.

## How each part works

**Air-gapped install.** `airgap-bundle.sh` runs on a machine with internet access. It downloads the RKE2 binaries and the image bundle for the pinned version and checks them against the release checksums. The folder is then copied to the offline server. `install-rke2.sh -a` installs from it, so system images load from the bundle and are never pulled. Application images come from Harbor. In `platform/airgap/registries.yaml`, every `docker.io` image is redirected to Harbor, and `disable-default-registry-endpoint` stops RKE2 falling back to the internet. A missing image fails to pull instead of quietly coming from Docker Hub.

**Istio.** `PeerAuthentication` in `istio-system` sets mesh-wide STRICT mTLS. Pods with a sidecar talk over mutual TLS, and anything without a sidecar is refused. Each workload's identity (`spiffe://cluster.local/ns/shop/sa/client`) comes from its certificate, so the `AuthorizationPolicy` can allow one caller and deny the rest. No IP addresses or headers are involved, and nothing that can be faked.

**Flux.** Flux polls this repository every minute and applies `platform/apps/shop`. Changes reach the cluster through a merged pull request, not through `kubectl`. With `prune: true`, anything removed from git is removed from the cluster too.

**Velero.** File-system backup with the node agent copies the volume data, not just the Kubernetes objects. It needs `local` volumes: Velero cannot copy `hostPath` volumes, which are the local-path provisioner's default. The test switches the storage class to `local` and checks the PV type before backing up. The lab keeps backups in SeaweedFS inside the cluster. In production, send them to AWS S3, Azure Blob or another managed store, so that losing the cluster doesn't also lose its backups.

**Rancher HA.** CI runs one Rancher replica on one node. For HA, run three RKE2 servers (`cluster/ha/`) behind a load balancer or kube-vip address on ports 9345 and 6443, and set `replicas: 3` in `platform/rancher/values.yaml`. Three servers keep etcd quorum when any one is down.

## Notes

- `etcd-snapshot-schedule-cron` takes an etcd snapshot every 6 hours and keeps 10, for recovering the control plane itself. Velero covers workloads and their data.
- The lab uses plain HTTP for Harbor and lab-only passwords in the manifests. In production, Harbor needs a TLS certificate, and secrets belong in a vault or a sealed/external secret, not in git.
- The RKE2 CIS profile (`profile: cis`) is not enabled here. It needs an `etcd` user and kernel parameters set on the host first.

## Licence

MIT
