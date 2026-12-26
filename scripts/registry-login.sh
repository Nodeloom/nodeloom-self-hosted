#!/bin/bash
# Unlocks the download of the NodeLoom images with your license key, from backoffice.nodeloom.io.
#   ./scripts/registry-login.sh                for Docker Compose, on this server
#   ./scripts/registry-login.sh --kubernetes   for Kubernetes and Helm, as the secret nodeloom-registry
# The key comes from NODELOOM_LICENSE_KEY, then from .env. If it is in neither, the script asks for it.
set -euo pipefail
cd "$(dirname "$0")/.."

die() { echo "ERROR: $*" >&2; exit 1; }

TARGET="${1:-docker}"
case "$TARGET" in docker|--kubernetes) ;; *) die "Unknown option $TARGET. Use --kubernetes or nothing." ;; esac
NAMESPACE="${NODELOOM_NAMESPACE:-nodeloom}"
if [ "$TARGET" = docker ]; then NEEDED=docker; else NEEDED=kubectl; fi
for TOOL in curl "$NEEDED"; do command -v "$TOOL" >/dev/null || die "$TOOL is not installed."; done

KEY="${NODELOOM_LICENSE_KEY:-}"; FROM="the setting NODELOOM_LICENSE_KEY"
if [ -z "$KEY" ] && [ -f .env ]; then FROM="the file .env"; KEY=$(sed -n 's/^NODELOOM_LICENSE_KEY=//p' .env | tail -1 | tr -d "\"' \r"); fi
if [ -z "$KEY" ] && [ -t 0 ]; then FROM="what you typed"; read -r -s -p "License key: " KEY; echo; fi
[ -n "$KEY" ] || die "No license key. Fill in NODELOOM_LICENSE_KEY in .env first."
[[ "$KEY" =~ ^[A-Za-z0-9-]+$ ]] || die "The license key has characters that do not belong there. It looks like NL-XXXXX-XXXXX-XXXXX-XXXXX."

echo "Using the license key from $FROM."

# NodeLoom's own registry. It checks the license at every download, so a license that ends stops downloading.
REGISTRY_URL="${NODELOOM_REGISTRY_URL:-https://backoffice.nodeloom.io}"   # only changed for tests
HOST="${REGISTRY_URL#*://}"

# Ask once for a token, to say what is wrong before Docker gives a short error.
# The key goes through standard input, so other users of this server can't see it in the process list.
ANSWER=$(printf 'user = "license:%s"\n' "$KEY" | curl -sS --max-time 30 -K - -w '\n%{http_code}' "$REGISTRY_URL/api/registry/token?service=$HOST") \
    || die "$HOST can't be reached from here."
CODE="${ANSWER##*$'\n'}"
REASON=$(printf %s "$ANSWER" | sed -n 's/.*"message" *: *"\([^"]*\)".*/\1/p' | head -1)
case "$CODE" in
    200) ;;
    401) die "The license key is not known. Check it for typing mistakes." ;;
    403) die "${REASON:-The license has ended or was withdrawn}. Write to support@nodeloom.io." ;;
    429) die "Too many tries. Wait 15 minutes and try again." ;;
    *) die "The license server answered $CODE. Try again later, or write to support@nodeloom.io." ;;
esac

if [ "$TARGET" = docker ]; then
    printf %s "$KEY" | docker login "$HOST" -u license --password-stdin >/dev/null || die "Docker could not sign in to $HOST. Write to support@nodeloom.io."
    echo "Done. This server can now download NodeLoom."
else
    kubectl get namespace "$NAMESPACE" >/dev/null 2>&1 || kubectl create namespace "$NAMESPACE" >/dev/null
    encode() { base64 | tr -d '\n'; }
    LOGIN=$(printf 'license:%s' "$KEY" | encode)
    CONFIG=$(printf '{"auths":{"%s":{"auth":"%s"}}}' "$HOST" "$LOGIN" | encode)
    printf '{"apiVersion":"v1","kind":"Secret","metadata":{"name":"nodeloom-registry","namespace":"%s"},"type":"kubernetes.io/dockerconfigjson","data":{".dockerconfigjson":"%s"}}' \
        "$NAMESPACE" "$CONFIG" | kubectl apply -f - >/dev/null || die "The secret could not be saved."
    echo "Done. The cluster can now download NodeLoom, with the secret nodeloom-registry."
fi
