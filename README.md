# rke2-platform-lab

[![CI](https://github.com/aktharbarvees09-crypto/rke2-platform-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/aktharbarvees09-crypto/rke2-platform-lab/actions/workflows/ci.yml)

A Kubernetes platform on **RKE2**, built and tested on a real RKE2 cluster in GitHub Actions on every change.

| Part | Status |
|---|---|
| RKE2 install (pinned version, single server; 3-server HA configs in `cluster/ha/`) | tested in CI |
| Istio: strict mTLS and identity-based authorization | tested in CI |
| Flux: GitOps sync from this repository, drift repaired | tested in CI |
| Velero backup and restore | in progress |
| Air-gapped install with Harbor | in progress |
| Rancher | in progress |

Versions are pinned in [`versions.env`](versions.env).
