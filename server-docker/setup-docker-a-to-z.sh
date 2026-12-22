#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# RustDesk Self-Host A-to-Z Installer for Linux (Docker Compose)
# Deploys:
#   1. Docker Engine + Docker Compose plugin (auto-installs if missing)
#   2. hbbs + hbbr (rustdesk/rustdesk-server:latest with -k _)
#   3. Web Admin & API Server (ghcr.io/lejianwen/rustdesk-api:latest on port 21114)
#   4. Firewall rules restricted to LAN subnet (UFW / firewalld)
#   5. Daily automated backup cron (/opt/rustdesk-docker/backup-docker.sh)
#
# Interactive usage:
#   sudo bash setup-docker-a-to-z.sh
#
# Non-interactive usage:
#   sudo bash setup-docker-a-to-z.sh \
#     --server-ip 192.168.1.10 \
#     --lan-subnet 192.168.1.0/24 \
#     --admin-password "StrongAdminPass!2026"
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEPLOY_DIR="/opt/rustdesk-docker"

SERVER_IP=""
LAN_SUBNET=""
ADMIN_PASSWORD=""
LANG_CODE="en"
ENABLE_WEB_CLIENT="false"
SETUP_BACKUP="true"
SKIP_FIREWALL="false"
NON_INTERACTIVE="false"

usage() {
  cat <<EOF
Usage: sudo bash $0 [OPTIONS]

Run without options for interactive guided A-to-Z Docker setup, or pass flags:
  --server-ip <IP>         Static LAN IP of this Linux server.
  --lan-subnet <CIDR>      LAN subnet allowed by firewall (e.g. 192.168.1.0/24).
  --admin-password <PASS>  Initial password for Web Admin 'admin' account.
  --lang <CODE>            Web Admin language (default: en).
  --enable-web-client      Enable browser-based Web Client (opens TCP 21118-21119).
  --no-backup              Skip installing daily backup cron job.
  --skip-firewall          Do not modify UFW / firewalld rules.
  --yes                    Non-interactive mode (use defaults for omitted values).
  -h, --help               Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --server-ip)
      SERVER_IP="${2:-}"
      NON_INTERACTIVE="true"
      shift 2
      ;;
    --lan-subnet)
      LAN_SUBNET="${2:-}"
      shift 2
      ;;
    --admin-password)
      ADMIN_PASSWORD="${2:-}"
      shift 2
      ;;
    --lang)
      LANG_CODE="${2:-en}"
      shift 2
      ;;
    --enable-web-client)
      ENABLE_WEB_CLIENT="true"
      shift
      ;;
    --no-backup)
      SETUP_BACKUP="false"
      shift
      ;;
    --skip-firewall)
      SKIP_FIREWALL="true"
      shift
      ;;
    --yes)
      NON_INTERACTIVE="true"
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

DEFAULT_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
DEFAULT_SUBNET=""
if [[ -n "${DEFAULT_IP}" ]]; then
  DEFAULT_SUBNET="$(echo "${DEFAULT_IP}" | awk -F. '{print $1"."$2"."$3".0/24"}')"
fi

if [[ "${NON_INTERACTIVE}" == "false" && -t 0 ]]; then
  echo "=================================================================="
  echo "  RustDesk Self-Host A-to-Z Setup (Docker Compose)"
  echo "=================================================================="
  read -r -p "1. IP tinh LAN cua Server [${DEFAULT_IP}]: " INPUT_IP
  SERVER_IP="${INPUT_IP:-${DEFAULT_IP}}"

  read -r -p "2. Dai mang LAN duoc phep qua Firewall (de trong = mo tat ca) [${DEFAULT_SUBNET}]: " INPUT_SUBNET
  LAN_SUBNET="${INPUT_SUBNET:-${DEFAULT_SUBNET}}"

  read -r -s -p "3. Mat khau cho tai khoan 'admin' Web Quan ly (de trong = tu tao): " INPUT_PASS
  echo ""
  ADMIN_PASSWORD="${INPUT_PASS}"

  read -r -p "4. Bat Web Client dieu khien truc tiep tren trinh duyet? [y/N]: " INPUT_WC
  if [[ "${INPUT_WC,,}" == "y" || "${INPUT_WC,,}" == "yes" ]]; then
    ENABLE_WEB_CLIENT="true"
  fi

  read -r -p "5. Thiet lap backup tu dong hang ngay luc 02:00? [Y/n]: " INPUT_BK
  if [[ "${INPUT_BK,,}" == "n" || "${INPUT_BK,,}" == "no" ]]; then
    SETUP_BACKUP="false"
  fi
  echo ""
else
  SERVER_IP="${SERVER_IP:-${DEFAULT_IP}}"
fi

if [[ -z "${SERVER_IP}" ]]; then
  echo "Error: Could not determine server IP. Pass --server-ip <LAN_IP>." >&2
  exit 1
fi

# ------------------------------------------------------------------------------
# Step 1: Ensure Docker Engine & Docker Compose plugin are installed
# ------------------------------------------------------------------------------
echo ">>> [Docker Step 1/5] Checking Docker & Docker Compose..."
if ! command -v docker >/dev/null 2>&1; then
  echo "Docker not found. Installing official Docker Engine..."
  if ! command -v curl >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
      DEBIAN_FRONTEND=noninteractive apt-get update -qq
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl ca-certificates
    elif command -v dnf >/dev/null 2>&1; then
      dnf install -y -q curl ca-certificates
    fi
  fi
  curl -fsSL https://get.docker.com | sh
  systemctl enable --now docker
fi

if ! docker compose version >/dev/null 2>&1; then
  echo "Error: 'docker compose' plugin is missing. Install 'docker-compose-plugin' and re-run." >&2
  exit 1
fi

systemctl enable --now docker >/dev/null 2>&1 || true

# ------------------------------------------------------------------------------
# Step 2: Prepare deployment directory & .env
# ------------------------------------------------------------------------------
echo ">>> [Docker Step 2/5] Preparing ${DEPLOY_DIR}..."
install -d -m 755 "${DEPLOY_DIR}"
install -d -m 700 "${DEPLOY_DIR}/data/server" "${DEPLOY_DIR}/data/api"
install -m 644 "${SCRIPT_DIR}/docker-compose.yml" "${DEPLOY_DIR}/docker-compose.yml"
install -m 750 "${SCRIPT_DIR}/backup-docker.sh" "${DEPLOY_DIR}/backup-docker.sh"

WEB_CLIENT_VAL="0"
[[ "${ENABLE_WEB_CLIENT}" == "true" ]] && WEB_CLIENT_VAL="1"

cat >"${DEPLOY_DIR}/.env" <<EOF
TZ=Asia/Ho_Chi_Minh
SERVER_IP=${SERVER_IP}
RUSTDESK_API_LANG=${LANG_CODE}
RUSTDESK_API_APP_WEB_CLIENT=${WEB_CLIENT_VAL}
EOF
chmod 600 "${DEPLOY_DIR}/.env"

# ------------------------------------------------------------------------------
# Step 3: Pull images & start containers in safe order (hbbs -> keys -> hbbr + api)
# ------------------------------------------------------------------------------
echo ">>> [Docker Step 3/5] Pulling Docker images & starting containers..."
pushd "${DEPLOY_DIR}" >/dev/null

docker compose pull
docker compose up -d hbbs

PUB_KEY_FILE="${DEPLOY_DIR}/data/server/id_ed25519.pub"
echo "Waiting for hbbs to generate encryption key pair..."
for _ in $(seq 1 20); do
  if [[ -s "${PUB_KEY_FILE}" ]]; then
    break
  fi
  sleep 1
done

if [[ ! -s "${PUB_KEY_FILE}" ]]; then
  echo "Warning: ${PUB_KEY_FILE} not found yet. Check logs: docker compose logs hbbs" >&2
fi

docker compose up -d hbbr rustdesk-api
sleep 4

if [[ -n "${ADMIN_PASSWORD}" ]]; then
  echo "Setting custom password for Web Admin 'admin'..."
  docker exec rustdesk-api ./apimain reset-admin-pwd "${ADMIN_PASSWORD}"
fi

popd >/dev/null

# ------------------------------------------------------------------------------
# Step 4: Configure Firewall (note: network_mode: host honors UFW/firewalld)
# ------------------------------------------------------------------------------
if [[ "${SKIP_FIREWALL}" == "false" ]]; then
  echo ">>> [Docker Step 4/5] Configuring firewall..."
  if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    if [[ -n "${LAN_SUBNET}" ]]; then
      ufw allow from "${LAN_SUBNET}" to any port 21114:21117 proto tcp comment "RustDesk LAN TCP"
      ufw allow from "${LAN_SUBNET}" to any port 21116 proto udp comment "RustDesk LAN UDP"
      if [[ "${ENABLE_WEB_CLIENT}" == "true" ]]; then
        ufw allow from "${LAN_SUBNET}" to any port 21118:21119 proto tcp comment "RustDesk Web Client LAN"
      fi
    else
      ufw allow 21114:21117/tcp comment "RustDesk TCP"
      ufw allow 21116/udp comment "RustDesk UDP"
      if [[ "${ENABLE_WEB_CLIENT}" == "true" ]]; then
        ufw allow 21118:21119/tcp comment "RustDesk Web Client"
      fi
    fi
    ufw reload
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
    if [[ -n "${LAN_SUBNET}" ]]; then
      firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"tcp\" port=\"21114-21117\" accept"
      firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"udp\" port=\"21116\" accept"
      if [[ "${ENABLE_WEB_CLIENT}" == "true" ]]; then
        firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"tcp\" port=\"21118-21119\" accept"
      fi
    else
      firewall-cmd --permanent --add-port=21114-21117/tcp
      firewall-cmd --permanent --add-port=21116/udp
      if [[ "${ENABLE_WEB_CLIENT}" == "true" ]]; then
        firewall-cmd --permanent --add-port=21118-21119/tcp
      fi
    fi
    firewall-cmd --reload
  else
    echo "No active UFW or firewalld detected. Allow TCP 21114-21117 and UDP 21116 on your firewall."
  fi
else
  echo ">>> [Docker Step 4/5] Skipped firewall configuration (--skip-firewall)."
fi

# ------------------------------------------------------------------------------
# Step 5: Configure daily backup & print summary
# ------------------------------------------------------------------------------
if [[ "${SETUP_BACKUP}" == "true" ]]; then
  echo ">>> [Docker Step 5/5] Setting up daily automated backup (02:00 AM)..."
  cat >/etc/cron.d/rustdesk-docker-backup <<'EOF'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 2 * * * root /opt/rustdesk-docker/backup-docker.sh >/dev/null 2>&1
EOF
  chmod 644 /etc/cron.d/rustdesk-docker-backup
  "${DEPLOY_DIR}/backup-docker.sh"
else
  echo ">>> [Docker Step 5/5] Skipped automated backup setup."
fi

PUB_KEY=""
[[ -s "${PUB_KEY_FILE}" ]] && PUB_KEY="$(cat "${PUB_KEY_FILE}")"

echo ""
echo "=================================================================="
echo "  HOAN TAT CAI DAT RUSTDESK SELF-HOST (DOCKER COMPOSE)"
echo "=================================================================="
docker compose -f "${DEPLOY_DIR}/docker-compose.yml" ps
echo ""
echo "Thong so dien vao App RustDesk (PC Admin, Galaxy Tab A9, PC Nhan vien):"
echo "  ID Server    : ${SERVER_IP}"
echo "  Relay Server : (de trong, hoac ${SERVER_IP})"
echo "  API Server   : http://${SERVER_IP}:21114"
echo "  Key          : ${PUB_KEY}"
echo ""
echo "Trang Web Quan ly:"
echo "  URL          : http://${SERVER_IP}:21114/_admin/"
echo "  Tai khoan    : admin"
if [[ -z "${ADMIN_PASSWORD}" ]]; then
  echo "  Mat khau     : Xem log lan dau bang lenh:"
  echo "                 docker compose -f ${DEPLOY_DIR}/docker-compose.yml logs rustdesk-api"
  echo "                 Hoac doi mat khau:"
  echo "                 docker exec rustdesk-api ./apimain reset-admin-pwd 'MatKhauMoi!'"
fi
echo ""
echo "Quan ly container sau nay:"
echo "  cd ${DEPLOY_DIR} && docker compose ps"
echo "  cd ${DEPLOY_DIR} && docker compose logs -f"
echo "  cd ${DEPLOY_DIR} && docker compose pull && docker compose up -d"
echo "=================================================================="
