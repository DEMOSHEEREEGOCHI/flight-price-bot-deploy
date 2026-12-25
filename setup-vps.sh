#!/usr/bin/env bash
set -euo pipefail

DEPLOY_USER="${DEPLOY_USER:-deploy}"
APP_DIR="${APP_DIR:-/opt/flight-price-bot}"
DATA_UID="${DATA_UID:-1000}"
SSH_PORT="${SSH_PORT:-22}"
PUBLIC_KEY="${1:-${DEPLOY_PUBKEY:-}}"

if [[ "${EUID}" -ne 0 ]]; then
    echo "Error: run this script as root (use sudo)." >&2
    exit 1
fi

if [[ -z "${PUBLIC_KEY}" ]]; then
    echo "Usage: sudo bash setup-vps.sh \"<public ssh key>\"" >&2
    echo "   or: DEPLOY_PUBKEY=\"<public ssh key>\" sudo -E bash setup-vps.sh" >&2
    exit 1
fi

if [[ ! "${PUBLIC_KEY}" =~ ^(ssh-|ecdsa-|sk-) ]]; then
    echo "Error: public key must start with ssh-, ecdsa-, or sk-." >&2
    exit 1
fi

if ! command -v apt-get >/dev/null 2>&1; then
    echo "Error: apt-get is required (Ubuntu/Debian expected)." >&2
    exit 1
fi

# shellcheck disable=SC1091
. /etc/os-release
if [[ "${ID:-}" != "ubuntu" && "${ID:-}" != "debian" ]]; then
    echo "Error: unsupported distribution '${ID:-unknown}' (Ubuntu/Debian expected)." >&2
    exit 1
fi

if ! [[ "${SSH_PORT}" =~ ^[0-9]+$ ]]; then
    echo "Error: SSH_PORT must be a number." >&2
    exit 1
fi

if ! [[ "${DATA_UID}" =~ ^[0-9]+$ ]]; then
    echo "Error: DATA_UID must be a number." >&2
    exit 1
fi

echo "==> Installing base packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl gnupg rsync ufw

echo "==> Ensuring user '${DEPLOY_USER}' exists"
if id -u "${DEPLOY_USER}" >/dev/null 2>&1; then
    echo "User '${DEPLOY_USER}' already exists"
else
    useradd --create-home --shell /bin/bash "${DEPLOY_USER}"
    echo "Created user '${DEPLOY_USER}'"
fi

DEPLOY_HOME="$(getent passwd "${DEPLOY_USER}" | cut -d: -f6)"
if [[ -z "${DEPLOY_HOME}" || ! -d "${DEPLOY_HOME}" ]]; then
    echo "Error: home directory for '${DEPLOY_USER}' not found." >&2
    exit 1
fi

echo "==> Setting up SSH access for '${DEPLOY_USER}'"
install -d -m 700 -o "${DEPLOY_USER}" -g "${DEPLOY_USER}" "${DEPLOY_HOME}/.ssh"
touch "${DEPLOY_HOME}/.ssh/authorized_keys"
if ! grep -qxF "${PUBLIC_KEY}" "${DEPLOY_HOME}/.ssh/authorized_keys"; then
    printf '%s\n' "${PUBLIC_KEY}" >> "${DEPLOY_HOME}/.ssh/authorized_keys"
    echo "Added public key to authorized_keys"
else
    echo "Public key already present in authorized_keys"
fi
chown "${DEPLOY_USER}:${DEPLOY_USER}" "${DEPLOY_HOME}/.ssh/authorized_keys"
chmod 600 "${DEPLOY_HOME}/.ssh/authorized_keys"

echo "==> Setting up SSH access for root"
install -d -m 700 -o root -g root /root/.ssh
touch /root/.ssh/authorized_keys
if ! grep -qxF "${PUBLIC_KEY}" /root/.ssh/authorized_keys; then
    printf '%s\n' "${PUBLIC_KEY}" >> /root/.ssh/authorized_keys
    echo "Added public key to /root/.ssh/authorized_keys"
else
    echo "Public key already present in /root/.ssh/authorized_keys"
fi
chown root:root /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys

echo "==> Enforcing key-only SSH authentication"
install -d -m 755 /etc/ssh/sshd_config.d
SSHD_HARDENING_FILE="/etc/ssh/sshd_config.d/00-flight-price-bot-hardening.conf"
cat > "${SSHD_HARDENING_FILE}" <<'EOF'
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin prohibit-password
EOF
chmod 600 "${SSHD_HARDENING_FILE}"

if ! sshd -t; then
    echo "Error: sshd configuration test failed; removing hardening drop-in." >&2
    rm -f "${SSHD_HARDENING_FILE}"
    exit 1
fi

SSHD_EFFECTIVE="$(sshd -T)"
for expected in \
    "pubkeyauthentication yes" \
    "passwordauthentication no" \
    "kbdinteractiveauthentication no" \
    "permitrootlogin prohibit-password"; do
    if ! grep -qx "${expected}" <<< "${SSHD_EFFECTIVE}"; then
        echo "Error: effective sshd config mismatch, expected: ${expected}" >&2
        rm -f "${SSHD_HARDENING_FILE}"
        exit 1
    fi
done

systemctl reload ssh 2>/dev/null || systemctl reload sshd

echo "==> Installing Docker Engine and Compose plugin"
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    echo "Docker and Compose plugin are already installed"
else
    install -m 0755 -d /etc/apt/keyrings
    curl -fsSL "https://download.docker.com/linux/${ID}/gpg" \
        -o /etc/apt/keyrings/docker.asc
    chmod a+r /etc/apt/keyrings/docker.asc

    ARCH="$(dpkg --print-architecture)"
    CODENAME="${VERSION_CODENAME:?VERSION_CODENAME is not set in /etc/os-release}"
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/%s %s stable\n' \
        "${ARCH}" "${ID}" "${CODENAME}" \
        > /etc/apt/sources.list.d/docker.list

    apt-get update
    apt-get install -y \
        docker-ce \
        docker-ce-cli \
        containerd.io \
        docker-buildx-plugin \
        docker-compose-plugin
fi

echo "==> Ensuring Docker service is enabled and running"
systemctl enable --now docker

echo "==> Ensuring Docker network 'monitoring' exists"
docker network inspect monitoring >/dev/null 2>&1 || docker network create monitoring

echo "==> Adding '${DEPLOY_USER}' to docker group"
usermod -aG docker "${DEPLOY_USER}"

echo "==> Preparing application directories"
install -d -m 755 -o "${DEPLOY_USER}" -g "${DEPLOY_USER}" "${APP_DIR}"
install -d -m 755 "${APP_DIR}/data"
chown -R "${DEPLOY_USER}:${DEPLOY_USER}" "${APP_DIR}"
chown -R "${DATA_UID}:${DATA_UID}" "${APP_DIR}/data"

ENV_FILE="${APP_DIR}/.env"
if [[ ! -f "${ENV_FILE}" ]]; then
    cat > "${ENV_FILE}" <<'EOF'
TELEGRAM_BOT_TOKEN=
AVIASALES_API_TOKEN=
EOF
    echo "Created .env template at ${ENV_FILE}"
else
    echo "Existing .env preserved at ${ENV_FILE}"
fi
chown "${DEPLOY_USER}:${DEPLOY_USER}" "${ENV_FILE}"
chmod 600 "${ENV_FILE}"

echo "==> Configuring firewall"
ufw allow "${SSH_PORT}/tcp"
ufw --force enable
ufw status

DOCKER_VERSION="$(docker --version 2>/dev/null || echo 'not available')"
COMPOSE_VERSION="$(docker compose version 2>/dev/null || echo 'not available')"

cat <<EOF

==> VPS setup complete

User:            ${DEPLOY_USER}
Home:            ${DEPLOY_HOME}
App directory:   ${APP_DIR}
Data directory:  ${APP_DIR}/data (owner uid ${DATA_UID})
SSH port:        ${SSH_PORT}
SSH access:      key-only (password authentication disabled, root login by key only)
Docker:          ${DOCKER_VERSION}
Compose:         ${COMPOSE_VERSION}

Keep your current SSH session open until you verify key-based login in a new terminal.

Manual next steps:
1. Edit ${APP_DIR}/.env and fill in TELEGRAM_BOT_TOKEN and AVIASALES_API_TOKEN:
   sudo -u deploy nano ${APP_DIR}/.env
   The file is created with empty token values and permissions 600.
   DB_PATH is configured by docker-compose.yml (/data/flight_prices.db).
2. Add SSH secrets to the app GitHub repository:
   VPS_HOST, VPS_PORT, VPS_USER, VPS_SSH_KEY, VPS_KNOWN_HOSTS.
3. Push to main in the app repository (or run the CI/CD workflow manually)
   to deploy the bot into ${APP_DIR}.
EOF
