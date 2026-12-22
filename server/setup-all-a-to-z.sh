#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# RustDesk Self-Host A-to-Z Installer for Linux (systemd, NO Docker)
# Installs:
#   1. OS dependencies (unzip, curl, git, Go >= 1.21, Node.js >= 18)
#   2. RustDesk Server OSS: hbbs + hbbr (with -k _ mandatory key encryption)
#   3. Optional Web Admin & API Server (lejianwen/rustdesk-api on port 21114)
#   4. Firewall rules restricted to LAN subnet (UFW / firewalld)
#   5. Daily automated backup cron (/opt/rustdesk/backup-rustdesk.sh)
#
# Interactive usage:
#   sudo bash setup-all-a-to-z.sh
#
# Non-interactive usage:
#   sudo bash setup-all-a-to-z.sh \
#     --server-ip 192.168.1.10 \
#     --lan-subnet 192.168.1.0/24 \
#     --admin-password "StrongAdminPass!2026"
# ==============================================================================

export PATH="/usr/local/go/bin:/usr/local/bin:${PATH}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

SERVER_IP=""
LAN_SUBNET=""
INSTALL_WEB_ADMIN="true"
ADMIN_PASSWORD=""
LANG_CODE="en"
ENABLE_WEB_CLIENT="false"
SETUP_BACKUP="true"
SKIP_FIREWALL="false"
LOCAL_ZIP=""
NON_INTERACTIVE="false"

usage() {
  cat <<EOF
Usage: sudo bash $0 [OPTIONS]

Run without options for interactive guided A-to-Z setup, or pass flags:
  --server-ip <IP>         Static LAN IP of this Linux server.
  --lan-subnet <CIDR>      LAN subnet allowed by firewall (e.g. 192.168.1.0/24).
  --no-web-admin           Install hbbs + hbbr only (skip Web Admin / API).
  --admin-password <PASS>  Initial password for Web Admin 'admin' account.
  --lang <CODE>            Web Admin language (default: en).
  --enable-web-client      Enable browser-based Web Client (opens TCP 21118-21119).
  --no-backup              Skip installing daily backup cron job.
  --zip <PATH>             Offline rustdesk-server-linux-*.zip archive for hbbs/hbbr.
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
    --no-web-admin)
      INSTALL_WEB_ADMIN="false"
      shift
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
    --zip)
      LOCAL_ZIP="${2:-}"
      shift 2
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
  echo "  RustDesk Self-Host A-to-Z Setup (Linux systemd - No Docker)"
  echo "=================================================================="
  read -r -p "1. IP tinh LAN cua Server [${DEFAULT_IP}]: " INPUT_IP
  SERVER_IP="${INPUT_IP:-${DEFAULT_IP}}"

  read -r -p "2. Dai mang LAN duoc phep qua Firewall (de trong = mo tat ca) [${DEFAULT_SUBNET}]: " INPUT_SUBNET
  LAN_SUBNET="${INPUT_SUBNET:-${DEFAULT_SUBNET}}"

  read -r -p "3. Cai dat them Web Quan ly (port 21114)? [Y/n]: " INPUT_WEB
  if [[ "${INPUT_WEB,,}" == "n" || "${INPUT_WEB,,}" == "no" ]]; then
    INSTALL_WEB_ADMIN="false"
  else
    INSTALL_WEB_ADMIN="true"
    read -r -s -p "4. Mat khau cho tai khoan 'admin' Web Quan ly (de trong = tu tao): " INPUT_PASS
    echo ""
    ADMIN_PASSWORD="${INPUT_PASS}"

    read -r -p "5. Bat Web Client dieu khien truc tiep tren trinh duyet? [y/N]: " INPUT_WC
    if [[ "${INPUT_WC,,}" == "y" || "${INPUT_WC,,}" == "yes" ]]; then
      ENABLE_WEB_CLIENT="true"
    fi
  fi

  read -r -p "6. Thiet lap backup tu dong hang ngay luc 02:00? [Y/n]: " INPUT_BK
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
# Step 1: Install base OS packages (and Go >= 1.21 + Node >= 18 if Web Admin)
# ------------------------------------------------------------------------------
echo ">>> [A-Z Step 1/4] Checking & installing prerequisites..."

install_pkg() {
  if command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@"
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y -q "$@"
  elif command -v yum >/dev/null 2>&1; then
    yum install -y -q "$@"
  else
    echo "Warning: Unsupported package manager. Please ensure required packages are installed: $*" >&2
  fi
}

BASE_PKGS=()
command -v unzip >/dev/null 2>&1 || BASE_PKGS+=(unzip)
command -v curl >/dev/null 2>&1 || BASE_PKGS+=(curl)
command -v tar >/dev/null 2>&1 || BASE_PKGS+=(tar)
if [[ "${INSTALL_WEB_ADMIN}" == "true" ]]; then
  command -v git >/dev/null 2>&1 || BASE_PKGS+=(git)
  command -v gcc >/dev/null 2>&1 || BASE_PKGS+=(gcc)
fi

if [[ ${#BASE_PKGS[@]} -gt 0 ]]; then
  echo "Installing base packages: ${BASE_PKGS[*]}"
  install_pkg "${BASE_PKGS[@]}"
fi

if [[ "${INSTALL_WEB_ADMIN}" == "true" ]]; then
  # Ensure Go >= 1.21
  NEED_GO="true"
  if command -v go >/dev/null 2>&1; then
    GO_VER="$(go version | awk '{print $3}' | sed 's/^go//')"
    GO_MAJOR="$(echo "${GO_VER}" | cut -d. -f1)"
    GO_MINOR="$(echo "${GO_VER}" | cut -d. -f2)"
    if [[ "${GO_MAJOR}" -gt 1 ]] || [[ "${GO_MAJOR}" -eq 1 && "${GO_MINOR}" -ge 21 ]]; then
      NEED_GO="false"
      echo "Go ${GO_VER} detected (OK)."
    fi
  fi

  if [[ "${NEED_GO}" == "true" ]]; then
    ARCH_RAW="$(uname -m)"
    case "${ARCH_RAW}" in
      x86_64|amd64) GO_ARCH="amd64" ;;
      aarch64|arm64) GO_ARCH="arm64" ;;
      *) echo "Error: Unsupported arch for Go auto-install: ${ARCH_RAW}" >&2; exit 1 ;;
    esac
    GO_VERSION="1.23.6"
    echo "Installing Go ${GO_VERSION} (${GO_ARCH}) to /usr/local/go..."
    curl -fL --retry 3 -o "/tmp/go${GO_VERSION}.linux-${GO_ARCH}.tar.gz" \
      "https://go.dev/dl/go${GO_VERSION}.linux-${GO_ARCH}.tar.gz"
    rm -rf /usr/local/go
    tar -C /usr/local -xzf "/tmp/go${GO_VERSION}.linux-${GO_ARCH}.tar.gz"
    rm -f "/tmp/go${GO_VERSION}.linux-${GO_ARCH}.tar.gz"
    export PATH="/usr/local/go/bin:${PATH}"
  fi

  # Ensure Node.js >= 18 + npm
  NEED_NODE="true"
  if command -v node >/dev/null 2>&1 && command -v npm >/dev/null 2>&1; then
    NODE_MAJOR="$(node -v | sed 's/^v//' | cut -d. -f1)"
    if [[ "${NODE_MAJOR}" -ge 18 ]]; then
      NEED_NODE="false"
      echo "Node.js $(node -v) detected (OK)."
    fi
  fi

  if [[ "${NEED_NODE}" == "true" ]]; then
    echo "Installing Node.js 20 LTS..."
    if command -v apt-get >/dev/null 2>&1; then
      curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
      DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nodejs
    elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
      curl -fsSL https://rpm.nodesource.com/setup_20.x | bash -
      install_pkg nodejs
    else
      echo "Error: Please install Node.js >= 18 and npm manually, then re-run." >&2
      exit 1
    fi
  fi
fi

# ------------------------------------------------------------------------------
# Step 2: Install RustDesk Server OSS (hbbs + hbbr)
# ------------------------------------------------------------------------------
echo ""
echo ">>> [A-Z Step 2/4] Installing RustDesk Server OSS (hbbs + hbbr)..."
SERVER_ARGS=()
[[ -n "${LAN_SUBNET}" ]] && SERVER_ARGS+=(--lan-subnet "${LAN_SUBNET}")
[[ -n "${LOCAL_ZIP}" ]] && SERVER_ARGS+=(--zip "${LOCAL_ZIP}")
[[ "${SKIP_FIREWALL}" == "true" ]] && SERVER_ARGS+=(--skip-firewall)

bash "${SCRIPT_DIR}/install-rustdesk-server.sh" "${SERVER_ARGS[@]}"

# ------------------------------------------------------------------------------
# Step 3: Install Web Admin & API Server (optional)
# ------------------------------------------------------------------------------
if [[ "${INSTALL_WEB_ADMIN}" == "true" ]]; then
  echo ""
  echo ">>> [A-Z Step 3/4] Installing Web Admin & API Server (lejianwen/rustdesk-api)..."
  API_ARGS=(--server-ip "${SERVER_IP}" --lang "${LANG_CODE}")
  [[ -n "${LAN_SUBNET}" ]] && API_ARGS+=(--lan-subnet "${LAN_SUBNET}")
  [[ -n "${ADMIN_PASSWORD}" ]] && API_ARGS+=(--admin-password "${ADMIN_PASSWORD}")
  [[ "${ENABLE_WEB_CLIENT}" == "true" ]] && API_ARGS+=(--enable-web-client)
  [[ "${SKIP_FIREWALL}" == "true" ]] && API_ARGS+=(--skip-firewall)

  bash "${SCRIPT_DIR}/install-rustdesk-api.sh" "${API_ARGS[@]}"
else
  echo ""
  echo ">>> [A-Z Step 3/4] Skipped Web Admin installation (--no-web-admin)."
fi

# ------------------------------------------------------------------------------
# Step 4: Configure daily backup & print final summary
# ------------------------------------------------------------------------------
if [[ "${SETUP_BACKUP}" == "true" ]]; then
  echo ""
  echo ">>> [A-Z Step 4/4] Setting up daily automated backup (02:00 AM)..."
  install -m 750 "${SCRIPT_DIR}/backup-rustdesk.sh" /opt/rustdesk/backup-rustdesk.sh
  cat >/etc/cron.d/rustdesk-backup <<'EOF'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
0 2 * * * root /opt/rustdesk/backup-rustdesk.sh >/dev/null 2>&1
EOF
  chmod 644 /etc/cron.d/rustdesk-backup
  /opt/rustdesk/backup-rustdesk.sh
else
  echo ""
  echo ">>> [A-Z Step 4/4] Skipped automated backup setup."
fi

PUB_KEY=""
if [[ -s "/var/lib/rustdesk-server/id_ed25519.pub" ]]; then
  PUB_KEY="$(cat /var/lib/rustdesk-server/id_ed25519.pub)"
fi

echo ""
echo "=================================================================="
echo "  HOAN TAT CAI DAT RUSTDESK SELF-HOST (SYSTEMD)"
echo "=================================================================="
echo "Trang thai dich vu:"
echo "  - rustdesk-hbbs : $(systemctl is-active rustdesk-hbbs.service || true)"
echo "  - rustdesk-hbbr : $(systemctl is-active rustdesk-hbbr.service || true)"
if [[ "${INSTALL_WEB_ADMIN}" == "true" ]]; then
  echo "  - rustdesk-api  : $(systemctl is-active rustdesk-api.service || true)"
fi
echo ""
echo "Thong so dien vao App RustDesk (PC Admin, Galaxy Tab A9, PC Nhan vien):"
echo "  ID Server    : ${SERVER_IP}"
echo "  Relay Server : (de trong, hoac ${SERVER_IP})"
if [[ "${INSTALL_WEB_ADMIN}" == "true" ]]; then
  echo "  API Server   : http://${SERVER_IP}:21114"
fi
echo "  Key          : ${PUB_KEY}"
echo ""
if [[ "${INSTALL_WEB_ADMIN}" == "true" ]]; then
  echo "Trang Web Quan ly:"
  echo "  URL          : http://${SERVER_IP}:21114/_admin/"
  echo "  Tai khoan    : admin"
  if [[ -z "${ADMIN_PASSWORD}" ]]; then
    echo "  Mat khau     : Xem log lan dau bang lenh:"
    echo "                 sudo journalctl -u rustdesk-api -n 50 --no-pager"
  fi
  echo ""
fi
echo "Lenh kiem tra nhanh:"
echo "  sudo ss -tulnp | grep -E '21114|21115|21116|21117'"
echo "  sudo journalctl -u rustdesk-hbbs -u rustdesk-hbbr -u rustdesk-api -f"
echo "=================================================================="
