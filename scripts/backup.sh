#!/bin/bash
# Saves the NodeLoom database.
# Usage: ./scripts/backup.sh [folder]        (default: ./backups)
# BACKUP_RETENTION_DAYS: delete older backups in that folder (default: 30)
set -euo pipefail
. "$(dirname "$0")/common.sh"

FOLDER="${1:-./backups}"
FILE="$FOLDER/nodeloom_$(date +%Y%m%d_%H%M%S).sql.gz"
mkdir -p "$FOLDER"

save_database "$FILE"
find "$FOLDER" -name 'nodeloom_*.sql.gz' -mtime "+${BACKUP_RETENTION_DAYS:-30}" -delete

echo "Saved $FILE ($(du -h "$FILE" | cut -f1 | tr -d ' '))"
echo "The stored provider keys in it can only be read with APP_ENCRYPTION_KEY. Keep a copy of that key somewhere else."
