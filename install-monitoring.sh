#!/usr/bin/env bash
set -euo pipefail

DEPLOY_USER="${DEPLOY_USER:-deploy}"
INSTALL_DIR="/opt/monitoring"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="${SCRIPT_DIR}/monitoring"

if [[ "${EUID}" -ne 0 ]]; then
    echo "Error: run this script as root (use sudo)." >&2
    exit 1
fi

if [[ ! -f "${SRC_DIR}/docker-compose.yml" ]]; then
    echo "Error: ${SRC_DIR}/docker-compose.yml not found." >&2
    exit 1
fi

if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
    echo "Error: Docker and Compose plugin are required. Run setup-vps.sh first." >&2
    exit 1
fi

if ! command -v rsync >/dev/null 2>&1; then
    echo "Error: rsync is required. Run setup-vps.sh first." >&2
    exit 1
fi

echo "==> Ensuring Docker network 'monitoring' exists"
docker network inspect monitoring >/dev/null 2>&1 || docker network create monitoring

echo "==> Installing monitoring configuration into ${INSTALL_DIR}"
install -d -m 755 "${INSTALL_DIR}"
rsync -a --delete --exclude '.env' "${SRC_DIR}/" "${INSTALL_DIR}/"

ENV_FILE="${INSTALL_DIR}/.env"
if [[ ! -f "${ENV_FILE}" ]]; then
    if command -v openssl >/dev/null 2>&1; then
        GRAFANA_PASSWORD="$(openssl rand -hex 16)"
    else
        GRAFANA_PASSWORD="$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    fi
    cat > "${ENV_FILE}" <<EOF
GF_SECURITY_ADMIN_USER=admin
GF_SECURITY_ADMIN_PASSWORD=${GRAFANA_PASSWORD}
EOF
    echo "Created ${ENV_FILE} with generated Grafana admin password"
else
    echo "Existing ${ENV_FILE} preserved"
fi
chown root:root "${ENV_FILE}"
chmod 600 "${ENV_FILE}"

echo "==> Validating monitoring compose configuration"
(
    cd "${INSTALL_DIR}"
    docker compose config >/dev/null
)

echo "==> Starting monitoring stack"
(
    cd "${INSTALL_DIR}"
    docker compose up -d --force-recreate
)

echo "==> Monitoring stack status"
(
    cd "${INSTALL_DIR}"
    docker compose ps
)

cat <<EOF

==> Monitoring stack installed

Grafana is available only through an SSH tunnel:
  1. On your laptop:
     ssh -N -L 3000:127.0.0.1:3000 ${DEPLOY_USER}@<VPS_HOST>
     (add -p <PORT> if SSH port is not 22)
  2. Open http://127.0.0.1:3000
  3. Read Grafana admin credentials:
     sudo cat ${ENV_FILE}

Retention: metrics 7d, logs 48h.
Security: Grafana binds to 127.0.0.1; only SSH is public.
EOF
