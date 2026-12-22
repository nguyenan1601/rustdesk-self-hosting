#!/usr/bin/env bash
set -euo pipefail
export PATH="/usr/local/go/bin:/usr/local/bin:${PATH}"

# RustDesk Web Admin & API Server installer (lejianwen/rustdesk-api) for Linux systemd (No Docker)
# Builds from official source repos (rustdesk-api + rustdesk-api-web) and integrates with hbbs/hbbr.
#
# Prerequisites on build host: git, go (>=1.21), node (>=18), npm
#
# Usage:
#   sudo bash install-rustdesk-api.sh --server-ip 192.168.1.10 --lan-subnet 192.168.1.0/24
#   sudo bash install-rustdesk-api.sh --server-ip 192.168.1.10 --lan-subnet 192.168.1.0/24 --enable-web-client

SERVER_IP=""
LAN_SUBNET=""
LANG_CODE="en"
ADMIN_PASSWORD=""
ENABLE_WEB_CLIENT=false
SKIP_FIREWALL=false

API_INSTALL_DIR="/opt/rustdesk-api"
ENV_FILE="/etc/rustdesk-api.env"
KEY_FILE="/var/lib/rustdesk-server/id_ed25519.pub"
SERVICE_USER="rustdesk"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<EOF
Usage: sudo bash $0 [OPTIONS]

Options:
  --server-ip <IP>         Static LAN IP of this Linux server (auto-detected if omitted).
  --lan-subnet <CIDR>      Restrict firewall rules to a specific LAN subnet (e.g. 192.168.1.0/24).
  --lang <CODE>            Default Web Admin language: en, zh-CN, etc. (default: en).
  --admin-password <PASS>  Set a specific initial password for the 'admin' account.
  --enable-web-client      Enable built-in Web Client (also opens TCP 21118-21119 on firewall).
  --skip-firewall          Do not modify UFW / firewalld rules.
  -h, --help               Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --server-ip)
      SERVER_IP="${2:-}"
      shift 2
      ;;
    --lan-subnet)
      LAN_SUBNET="${2:-}"
      shift 2
      ;;
    --lang)
      LANG_CODE="${2:-en}"
      shift 2
      ;;
    --admin-password)
      ADMIN_PASSWORD="${2:-}"
      shift 2
      ;;
    --enable-web-client)
      ENABLE_WEB_CLIENT=true
      shift
      ;;
    --skip-firewall)
      SKIP_FIREWALL=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

if [[ "${EUID}" -ne 0 ]]; then
  echo "Error: Please run this script with sudo or as root." >&2
  exit 1
fi

for cmd in git go node npm; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "Error: '${cmd}' is required to build rustdesk-api without Docker." >&2
    echo "Install prerequisites first (e.g. Ubuntu/Debian: sudo apt update && sudo apt install -y git golang-go nodejs npm)." >&2
    exit 1
  fi
done

if [[ -z "${SERVER_IP}" ]]; then
  SERVER_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
fi

if [[ -z "${SERVER_IP}" ]]; then
  echo "Error: Could not auto-detect server IP. Pass --server-ip <LAN_IP>." >&2
  exit 1
fi

if [[ ! -s "${KEY_FILE}" ]]; then
  echo "Warning: ${KEY_FILE} not found yet. Make sure you ran install-rustdesk-server.sh first." >&2
fi

if ! id -u "${SERVICE_USER}" >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin "${SERVICE_USER}"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

echo "[1/6] Cloning lejianwen/rustdesk-api and lejianwen/rustdesk-api-web..."
git clone --depth 1 https://github.com/lejianwen/rustdesk-api.git "${TMP_DIR}/rustdesk-api"
git clone --depth 1 https://github.com/lejianwen/rustdesk-api-web.git "${TMP_DIR}/rustdesk-api-web"

echo "[2/6] Building Web Admin frontend (Node.js/npm)..."
pushd "${TMP_DIR}/rustdesk-api-web" >/dev/null
npm install
npm run build
mkdir -p "${TMP_DIR}/rustdesk-api/resources/admin"
cp -a dist/. "${TMP_DIR}/rustdesk-api/resources/admin/"
popd >/dev/null

echo "[3/6] Building Go API server binary (apimain)..."
pushd "${TMP_DIR}/rustdesk-api" >/dev/null
go build -o "${TMP_DIR}/apimain" cmd/apimain.go
popd >/dev/null

echo "[4/6] Installing files to ${API_INSTALL_DIR} (preserving existing data/)..."
systemctl stop rustdesk-api.service 2>/dev/null || true

install -d -m 755 "${API_INSTALL_DIR}"
install -d -m 700 "${API_INSTALL_DIR}/data"
install -m 755 "${TMP_DIR}/apimain" "${API_INSTALL_DIR}/apimain"

rm -rf "${API_INSTALL_DIR}/resources" "${API_INSTALL_DIR}/docs"
cp -a "${TMP_DIR}/rustdesk-api/resources" "${API_INSTALL_DIR}/resources"
if [[ -d "${TMP_DIR}/rustdesk-api/docs" ]]; then
  cp -a "${TMP_DIR}/rustdesk-api/docs" "${API_INSTALL_DIR}/docs"
fi
if [[ ! -d "${API_INSTALL_DIR}/conf" ]]; then
  cp -a "${TMP_DIR}/rustdesk-api/conf" "${API_INSTALL_DIR}/conf"
fi

chown -R "${SERVICE_USER}:${SERVICE_USER}" "${API_INSTALL_DIR}"

WEB_CLIENT_VAL="0"
if [[ "${ENABLE_WEB_CLIENT}" == "true" ]]; then
  WEB_CLIENT_VAL="1"
fi

echo "[5/6] Writing ${ENV_FILE} and installing systemd unit..."
cat >"${ENV_FILE}" <<EOF
TZ=Asia/Ho_Chi_Minh
RUSTDESK_API_LANG=${LANG_CODE}
RUSTDESK_API_GIN_MODE=release
RUSTDESK_API_GIN_API_ADDR=0.0.0.0:21114
RUSTDESK_API_APP_REGISTER=false
RUSTDESK_API_APP_WEB_CLIENT=${WEB_CLIENT_VAL}
RUSTDESK_API_RUSTDESK_ID_SERVER=${SERVER_IP}:21116
RUSTDESK_API_RUSTDESK_RELAY_SERVER=${SERVER_IP}:21117
RUSTDESK_API_RUSTDESK_API_SERVER=http://${SERVER_IP}:21114
RUSTDESK_API_RUSTDESK_KEY_FILE=${KEY_FILE}
EOF
chown root:"${SERVICE_USER}" "${ENV_FILE}"
chmod 640 "${ENV_FILE}"

if [[ -f "${SCRIPT_DIR}/systemd/rustdesk-api.service" ]]; then
  install -m 644 "${SCRIPT_DIR}/systemd/rustdesk-api.service" /etc/systemd/system/rustdesk-api.service
else
  cat >/etc/systemd/system/rustdesk-api.service <<'EOF'
[Unit]
Description=RustDesk API & Web Admin Server (lejianwen/rustdesk-api)
After=network-online.target rustdesk-hbbs.service
Wants=network-online.target

[Service]
Type=simple
User=rustdesk
Group=rustdesk
WorkingDirectory=/opt/rustdesk-api
EnvironmentFile=/etc/rustdesk-api.env
ExecStart=/opt/rustdesk-api/apimain
Restart=always
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
fi

systemctl daemon-reload
systemctl enable rustdesk-api.service
systemctl start rustdesk-api.service
sleep 3

if [[ -n "${ADMIN_PASSWORD}" ]]; then
  echo "Setting custom password for 'admin'..."
  sudo -u "${SERVICE_USER}" bash -c "set -a; source '${ENV_FILE}'; set +a; cd '${API_INSTALL_DIR}' && ./apimain reset-admin-pwd '${ADMIN_PASSWORD}'"
fi

if [[ "${SKIP_FIREWALL}" == "false" ]]; then
  echo "[6/6] Configuring firewall for port 21114/TCP..."
  if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    if [[ -n "${LAN_SUBNET}" ]]; then
      ufw allow from "${LAN_SUBNET}" to any port 21114 proto tcp comment "RustDesk Web Admin/API LAN"
      if [[ "${ENABLE_WEB_CLIENT}" == "true" ]]; then
        ufw allow from "${LAN_SUBNET}" to any port 21118:21119 proto tcp comment "RustDesk Web Client LAN"
      fi
    else
      ufw allow 21114/tcp comment "RustDesk Web Admin/API"
      if [[ "${ENABLE_WEB_CLIENT}" == "true" ]]; then
        ufw allow 21118:21119/tcp comment "RustDesk Web Client"
      fi
    fi
    ufw reload
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
    if [[ -n "${LAN_SUBNET}" ]]; then
      firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"tcp\" port=\"21114\" accept"
      if [[ "${ENABLE_WEB_CLIENT}" == "true" ]]; then
        firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"tcp\" port=\"21118-21119\" accept"
      fi
    else
      firewall-cmd --permanent --add-port=21114/tcp
      if [[ "${ENABLE_WEB_CLIENT}" == "true" ]]; then
        firewall-cmd --permanent --add-port=21118-21119/tcp
      fi
    fi
    firewall-cmd --reload
  else
    echo "No active UFW or firewalld detected. Remember to allow TCP 21114 on your firewall."
  fi
else
  echo "[6/6] Skipped firewall configuration (--skip-firewall)."
fi

echo ""
echo "=================================================================="
echo "RustDesk Web Admin & API Server installed!"
echo "=================================================================="
systemctl is-active rustdesk-api.service && echo "  rustdesk-api: active"
echo ""
echo "Web Admin URL : http://${SERVER_IP}:21114/_admin/"
echo "API Server    : http://${SERVER_IP}:21114"
echo "Username      : admin"
if [[ -n "${ADMIN_PASSWORD}" ]]; then
  echo "Password      : (the custom password you passed via --admin-password)"
else
  echo "Initial Pass  : Check first-run logs with:"
  echo "                sudo journalctl -u rustdesk-api -n 50 --no-pager"
  echo "                Or reset anytime:"
  echo "                sudo -u rustdesk bash -c 'cd /opt/rustdesk-api && ./apimain reset-admin-pwd NewStrongPass!'"
fi
echo ""
echo "Next step on RustDesk Clients (PC & Tablet):"
echo "  Settings -> Network -> API Server = http://${SERVER_IP}:21114"
echo "  Then sign in with your account to sync Address Book & Devices."
echo "=================================================================="
