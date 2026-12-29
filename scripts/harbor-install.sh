#!/usr/bin/env bash
# harbor-install.sh - install Harbor from its offline installer (images included), HTTP on port 8085.
#   sudo HARBOR_ADMIN_PASSWORD='...' ./scripts/harbor-install.sh harbor.lab.local
# Lab setup: plain HTTP on a private network. In production, give Harbor a TLS certificate.
# Exit codes: 0 healthy, 2 failed, 3 usage error.
set -euo pipefail
# shellcheck source=scripts/lib.sh
. "$(dirname "$0")/lib.sh"
host=${1:?usage: harbor-install.sh HOSTNAME}
: "${HARBOR_ADMIN_PASSWORD:?set HARBOR_ADMIN_PASSWORD}"
[ "$(id -u)" -eq 0 ] || { echo "UNKNOWN - run as root"; exit 3; }

if [ ! -d /opt/harbor ]; then
  curl -sSfL "https://github.com/goharbor/harbor/releases/download/$HARBOR_VERSION/harbor-offline-installer-$HARBOR_VERSION.tgz" | tar -xz -C /opt
fi
python3 -c 'import yaml' 2> /dev/null || pip3 install -q --break-system-packages pyyaml
HOST=$host python3 - << 'PY'
import os, yaml
cfg = yaml.safe_load(open("/opt/harbor/harbor.yml.tmpl"))
cfg["hostname"] = os.environ["HOST"]
cfg["http"]["port"] = 8085
cfg.pop("https", None)                      # lab only: no certificate
cfg["harbor_admin_password"] = os.environ["HARBOR_ADMIN_PASSWORD"]
cfg["data_volume"] = "/data/harbor"
open("/opt/harbor/harbor.yml", "w").write(yaml.safe_dump(cfg, sort_keys=False))
PY
(cd /opt/harbor && ./install.sh > /tmp/harbor-install.log 2>&1) || { tail -n 30 /tmp/harbor-install.log; echo "FAILED - Harbor install"; exit 2; }
wait_for "Harbor healthy" 300 bash -c "curl -fs http://$host:8085/api/v2.0/health | grep -q '\"status\":\"healthy\"'"
echo "OK - Harbor $HARBOR_VERSION running at http://$host:8085"
