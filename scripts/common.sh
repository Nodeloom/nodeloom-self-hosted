# shellcheck shell=bash
# Shared by backup.sh and restore.sh. Finds the database, whichever way NodeLoom was installed.

NAMESPACE="${NODELOOM_NAMESPACE:-nodeloom}"

die() { echo "ERROR: $*" >&2; exit 1; }

if docker inspect nodeloom-postgres >/dev/null 2>&1; then
    INSTALLED_WITH=docker
elif command -v kubectl >/dev/null && kubectl get namespace "$NAMESPACE" >/dev/null 2>&1; then
    INSTALLED_WITH=kubernetes
    POD=$(kubectl get pods -n "$NAMESPACE" -l 'app=postgres' -o name | head -1)
    [ -n "$POD" ] || POD=$(kubectl get pods -n "$NAMESPACE" -l 'app.kubernetes.io/component=postgres' -o name | head -1)
    [ -n "$POD" ] || die "No PostgreSQL pod found in the namespace $NAMESPACE."
else
    die "NodeLoom was not found. Run this on the Docker server, or where kubectl reaches the cluster (set NODELOOM_NAMESPACE if it is not 'nodeloom')."
fi

# Runs a shell command inside the database container, where POSTGRES_USER and POSTGRES_DB are set
in_database() {
    if [ "$INSTALLED_WITH" = docker ]; then
        docker exec -i nodeloom-postgres sh -c "$1"
    else
        kubectl exec -i -n "$NAMESPACE" "$POD" -- sh -c "$1"
    fi
}

# Writes a complete backup to $1, or nothing at all
save_database() {
    (umask 077 && in_database 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' | gzip > "$1.part") \
        || { rm -f "$1.part"; die "The backup failed."; }
    gzip -t "$1.part" && mv "$1.part" "$1"
}
