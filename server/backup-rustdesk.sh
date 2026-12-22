#!/usr/bin/env bash
set -euo pipefail

# Backup RustDesk Server keys (id_ed25519*), SQLite DB, and optional Web Admin/API data.
# Recommended cron (daily at 02:00):
#   0 2 * * * /opt/rustdesk/backup-rustdesk.sh

DATA_DIR="/var/lib/rustdesk-server"
API_DATA_DIR="/opt/rustdesk-api/data"
API_ENV_FILE="/etc/rustdesk-api.env"
BACKUP_DIR="${1:-/var/backups/rustdesk}"
KEEP_DAYS="${KEEP_DAYS:-14}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Error: Run as root (sudo)." >&2
  exit 1
fi

if [[ ! -d "${DATA_DIR}" ]]; then
  echo "Error: Data directory not found: ${DATA_DIR}" >&2
  exit 1
fi

install -d -m 700 "${BACKUP_DIR}"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE="${BACKUP_DIR}/rustdesk-data-${TIMESTAMP}.tar.gz"

BACKUP_PATHS=("${DATA_DIR}")
if [[ -d "${API_DATA_DIR}" ]]; then
  BACKUP_PATHS+=("${API_DATA_DIR}")
fi
if [[ -f "${API_ENV_FILE}" ]]; then
  BACKUP_PATHS+=("${API_ENV_FILE}")
fi

tar -czf "${ARCHIVE}" "${BACKUP_PATHS[@]}"
chmod 600 "${ARCHIVE}"

# Remove old backups older than KEEP_DAYS
find "${BACKUP_DIR}" -type f -name "rustdesk-data-*.tar.gz" -mtime "+${KEEP_DAYS}" -delete

echo "Backup saved to: ${ARCHIVE} (included: ${BACKUP_PATHS[*]})"
