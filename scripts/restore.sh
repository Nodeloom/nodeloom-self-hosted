#!/bin/bash
# Replaces the NodeLoom database with a backup.
# Usage: ./scripts/restore.sh <backup file> [--keep-stopped]
# NodeLoom starts again afterwards and brings an older backup up to its own version. To go back to an
# older version instead, use --keep-stopped and then start that version (see docs/upgrading.md).
set -euo pipefail
. "$(dirname "$0")/common.sh"

FILE="${1:-}"
[ -n "$FILE" ] || die "Usage: ./scripts/restore.sh <backup file>"
[ -f "$FILE" ] || die "There is no file $FILE."
gzip -t "$FILE" || die "$FILE is damaged."

echo "This replaces everything in the NodeLoom database with $FILE."
read -r -p "Type yes to continue: " ANSWER
[ "$ANSWER" = yes ] || { echo "Nothing was changed."; exit 0; }

mkdir -p backups
SAFETY="backups/before_restore_$(date +%Y%m%d_%H%M%S).sql.gz"
save_database "$SAFETY"
echo "Saved the current database to $SAFETY"

if [ "$INSTALLED_WITH" = docker ]; then
    docker stop nodeloom-backend >/dev/null
    start_app() { docker start nodeloom-backend >/dev/null; }
else
    BACKEND=$(kubectl get deployments -n "$NAMESPACE" -o name | grep -E '/(.*-)?backend$' | head -1)
    REPLICAS=$(kubectl get -n "$NAMESPACE" "$BACKEND" -o jsonpath='{.spec.replicas}')
    kubectl scale -n "$NAMESPACE" "$BACKEND" --replicas=0
    kubectl rollout status -n "$NAMESPACE" "$BACKEND" --timeout=180s
    start_app() { kubectl scale -n "$NAMESPACE" "$BACKEND" --replicas="$REPLICAS"; }
fi

# Into a new, empty database first. The old one is only replaced when everything was read.
if gunzip -c "$FILE" | in_database '
    set -e
    PGOPTIONS="-c client_min_messages=warning" dropdb -U "$POSTGRES_USER" --if-exists nodeloom_restore
    createdb -U "$POSTGRES_USER" -T template0 nodeloom_restore
    psql -q -v ON_ERROR_STOP=1 --single-transaction -U "$POSTGRES_USER" -d nodeloom_restore >/dev/null
    psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres >/dev/null <<SQL
DROP DATABASE "$POSTGRES_DB" WITH (FORCE);
ALTER DATABASE nodeloom_restore RENAME TO "$POSTGRES_DB";
SQL'; then
    if [ "${2:-}" = --keep-stopped ]; then
        echo "Restored. The backend is still stopped."
    else
        start_app
        echo "Restored. NodeLoom is starting."
    fi
else
    start_app
    die "The backup could not be read. The database is unchanged. If it is missing, restore $SAFETY."
fi
