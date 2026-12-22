#!/usr/bin/env bash
set -euo pipefail

# RustDesk Server OSS (hbbs + hbbr) installer for Linux systemd (No Docker)
# Designed for internal LAN deployments with static IPs.
#
# Usage:
#   sudo bash install-rustdesk-server.sh --lan-subnet 192.168.1.0/24
#   sudo bash install-rustdesk-server.sh --lan-subnet 10.0.0.0/16 --zip ./rustdesk-server-linux-amd64.zip
#   sudo bash install-rustdesk-server.sh --skip-firewall

LAN_SUBNET=""
LOCAL_ZIP=""
SKIP_FIREWALL=false

INSTALL_DIR="/opt/rustdesk"
DATA_DIR="/var/lib/rustdesk-server"
SERVICE_USER="rustdesk"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<EOF
Usage: sudo bash $0 [OPTIONS]

Options:
  --lan-subnet <CIDR>   Restrict firewall rules to a specific LAN subnet (e.g. 192.168.1.0/24).
                        Recommended for internal company networks.
  --zip <PATH>          Use a pre-downloaded rustdesk-server-linux-*.zip archive (offline install).
  --skip-firewall       Do not modify UFW / firewalld rules.
  -h, --help            Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --lan-subnet)
      LAN_SUBNET="${2:-}"
      shift 2
      ;;
    --zip)
      LOCAL_ZIP="${2:-}"
      shift 2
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

ARCH_RAW="$(uname -m)"
case "${ARCH_RAW}" in
  x86_64|amd64)
    ARCH="amd64"
    ;;
  aarch64|arm64)
    ARCH="arm64"
    ;;
  *)
    echo "Error: Unsupported CPU architecture: ${ARCH_RAW}" >&2
    exit 1
    ;;
esac

if ! command -v unzip >/dev/null 2>&1; then
  echo "Error: 'unzip' is required. Install it first (e.g. sudo apt install -y unzip)." >&2
  exit 1
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TMP_DIR}"' EXIT

if [[ -n "${LOCAL_ZIP}" ]]; then
  if [[ ! -f "${LOCAL_ZIP}" ]]; then
    echo "Error: Zip file not found: ${LOCAL_ZIP}" >&2
    exit 1
  fi
  ZIP_PATH="${LOCAL_ZIP}"
  echo "[1/6] Using local archive: ${ZIP_PATH}"
else
  ZIP_PATH="${TMP_DIR}/rustdesk-server-linux-${ARCH}.zip"
  DOWNLOAD_URL="https://github.com/rustdesk/rustdesk-server/releases/latest/download/rustdesk-server-linux-${ARCH}.zip"
  echo "[1/6] Downloading RustDesk Server (${ARCH}) from GitHub..."
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 -o "${ZIP_PATH}" "${DOWNLOAD_URL}"
  elif command -v wget >/dev/null 2>&1; then
    wget -O "${ZIP_PATH}" "${DOWNLOAD_URL}"
  else
    echo "Error: Neither 'curl' nor 'wget' is installed. Install one or pass --zip for offline install." >&2
    exit 1
  fi
fi

echo "[2/6] Extracting binaries to ${INSTALL_DIR}..."
unzip -q "${ZIP_PATH}" -d "${TMP_DIR}/extracted"

HBBS_BIN="$(find "${TMP_DIR}/extracted" -type f -name "hbbs" | head -n 1 || true)"
HBBR_BIN="$(find "${TMP_DIR}/extracted" -type f -name "hbbr" | head -n 1 || true)"
UTILS_BIN="$(find "${TMP_DIR}/extracted" -type f -name "rustdesk-utils" | head -n 1 || true)"

if [[ -z "${HBBS_BIN}" || -z "${HBBR_BIN}" ]]; then
  echo "Error: Could not locate 'hbbs' or 'hbbr' inside archive." >&2
  exit 1
fi

# Stop existing services if upgrading
systemctl stop rustdesk-hbbr.service 2>/dev/null || true
systemctl stop rustdesk-hbbs.service 2>/dev/null || true

install -d -m 755 "${INSTALL_DIR}"
install -m 755 "${HBBS_BIN}" "${INSTALL_DIR}/hbbs"
install -m 755 "${HBBR_BIN}" "${INSTALL_DIR}/hbbr"
if [[ -n "${UTILS_BIN}" ]]; then
  install -m 755 "${UTILS_BIN}" "${INSTALL_DIR}/rustdesk-utils"
fi

echo "[3/6] Creating dedicated system user '${SERVICE_USER}' and data directory '${DATA_DIR}'..."
if ! id -u "${SERVICE_USER}" >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin "${SERVICE_USER}"
fi

install -d -m 700 -o "${SERVICE_USER}" -g "${SERVICE_USER}" "${DATA_DIR}"
chown -R "${SERVICE_USER}:${SERVICE_USER}" "${DATA_DIR}"

echo "[4/6] Installing systemd unit files..."
if [[ -f "${SCRIPT_DIR}/systemd/rustdesk-hbbs.service" && -f "${SCRIPT_DIR}/systemd/rustdesk-hbbr.service" ]]; then
  install -m 644 "${SCRIPT_DIR}/systemd/rustdesk-hbbs.service" /etc/systemd/system/rustdesk-hbbs.service
  install -m 644 "${SCRIPT_DIR}/systemd/rustdesk-hbbr.service" /etc/systemd/system/rustdesk-hbbr.service
else
  cat >/etc/systemd/system/rustdesk-hbbs.service <<'EOF'
[Unit]
Description=RustDesk ID/Rendezvous Server (hbbs)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=rustdesk
Group=rustdesk
WorkingDirectory=/var/lib/rustdesk-server
ExecStart=/opt/rustdesk/hbbs -k _
Restart=always
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF

  cat >/etc/systemd/system/rustdesk-hbbr.service <<'EOF'
[Unit]
Description=RustDesk Relay Server (hbbr)
After=network-online.target rustdesk-hbbs.service
Wants=network-online.target

[Service]
Type=simple
User=rustdesk
Group=rustdesk
WorkingDirectory=/var/lib/rustdesk-server
ExecStart=/opt/rustdesk/hbbr -k _
Restart=always
RestartSec=5
LimitNOFILE=65536

[Install]
WantedBy=multi-user.target
EOF
fi

systemctl daemon-reload
systemctl enable rustdesk-hbbs.service rustdesk-hbbr.service

echo "[5/6] Starting hbbs first to generate key pair, then starting hbbr..."
systemctl start rustdesk-hbbs.service

PUB_KEY_FILE="${DATA_DIR}/id_ed25519.pub"
for _ in $(seq 1 15); do
  if [[ -s "${PUB_KEY_FILE}" ]]; then
    break
  fi
  sleep 1
done

if [[ ! -s "${PUB_KEY_FILE}" ]]; then
  echo "Warning: ${PUB_KEY_FILE} was not created within 15 seconds. Check logs: journalctl -u rustdesk-hbbs -n 50" >&2
fi

systemctl start rustdesk-hbbr.service

if [[ "${SKIP_FIREWALL}" == "false" ]]; then
  echo "[6/6] Configuring firewall..."
  if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    if [[ -n "${LAN_SUBNET}" ]]; then
      ufw allow from "${LAN_SUBNET}" to any port 21115:21117 proto tcp comment "RustDesk LAN TCP"
      ufw allow from "${LAN_SUBNET}" to any port 21116 proto udp comment "RustDesk LAN UDP"
    else
      ufw allow 21115:21117/tcp comment "RustDesk TCP"
      ufw allow 21116/udp comment "RustDesk UDP"
    fi
    ufw reload
  elif command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
    if [[ -n "${LAN_SUBNET}" ]]; then
      firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"tcp\" port=\"21115-21117\" accept"
      firewall-cmd --permanent --add-rich-rule="rule family=\"ipv4\" source address=\"${LAN_SUBNET}\" port protocol=\"udp\" port=\"21116\" accept"
    else
      firewall-cmd --permanent --add-port=21115-21117/tcp
      firewall-cmd --permanent --add-port=21116/udp
    fi
    firewall-cmd --reload
  else
    echo "No active UFW or firewalld detected. Remember to allow TCP 21115-21117 and UDP 21116 on your firewall."
  fi
else
  echo "[6/6] Skipped firewall configuration (--skip-firewall)."
fi

SERVER_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
echo ""
echo "=================================================================="
echo "RustDesk Server OSS installed and started!"
echo "=================================================================="
echo "Service status:"
systemctl is-active rustdesk-hbbs.service && echo "  rustdesk-hbbs: active"
systemctl is-active rustdesk-hbbr.service && echo "  rustdesk-hbbr: active"
echo ""
echo "Client configuration values:"
echo "  ID Server    : ${SERVER_IP:-<YOUR_SERVER_STATIC_IP>}"
echo "  Relay Server : (leave blank, or same as ID Server)"
if [[ -s "${PUB_KEY_FILE}" ]]; then
  echo "  Key          : $(cat "${PUB_KEY_FILE}")"
else
  echo "  Key          : (pending - check ${PUB_KEY_FILE})"
fi
echo ""
echo "IMPORTANT: Back up ${DATA_DIR} (especially id_ed25519 and id_ed25519.pub)."
echo "=================================================================="
