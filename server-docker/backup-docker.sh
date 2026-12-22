#!/usr/bin/env bash
set -euo pipefail

# Backup RustDesk Docker deployment (keys, hbbs DB, rustdesk-api DB, .env, compose file).
# Recommended cron (daily at 02:00):
#   0 2 * * * /opt/rustdesk-docker/backup-docker.sh

DEPLOY_DIR="/opt/rustdesk-docker"
BACKUP_DIR="${1:-/var/backups/rustdesk-docker}"
KEEP_DAYS="${KEEP_DAYS:-14}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Error: Run as root (sudo)." >&2
  exit 1
fi

if [[ ! -d "${DEPLOY_DIR}/data" ]]; then
  echo "Error: Data directory not found: ${DEPLOY_DIR}/data" >&2
  exit 1
fi

install -d -m 700 "${BACKUP_DIR}"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE="${BACKUP_DIR}/rustdesk-docker-${TIMESTAMP}.tar.gz"

tar -czf "${ARCHIVE}" -C "${DEPLOY_DIR}" data .env docker-compose.yml
chmod 600 "${ARCHIVE}"

find "${BACKUP_DIR}" -type f -name "rustdesk-docker-*.tar.gz" -mtime "+${KEEP_DAYS}" -delete

echo "Docker backup saved to: ${ARCHIVE}"
