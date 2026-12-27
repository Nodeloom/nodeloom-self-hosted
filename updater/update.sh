#!/bin/bash
set -euo pipefail

# NodeLoom Self-Hosted Updater
# Watches for update requests from the backend and orchestrates container updates.
#
# Communication:
#   Backend writes /updates/update-request.json → updater acts on it
#   Updater writes /updates/update-status.json → backend reads it
#
# This container requires:
#   - Docker socket mounted at /var/run/docker.sock
#   - Shared volume at /updates
#   - Compose file mounted at /compose/docker-compose.yml
#   - .env file mounted at /compose/.env
#   - COMPOSE_PROJECT_NAME, so that it updates the running containers instead of creating new ones
#   - Access to registry.nodeloom.io and pkg-containers.githubusercontent.com, to download the images
#   - Access to the Sigstore servers (rekor.sigstore.dev, tuf-repo-cdn.sigstore.dev), to check signatures

UPDATES_DIR="/updates"
REQUEST_FILE="${UPDATES_DIR}/update-request.json"
STATUS_FILE="${UPDATES_DIR}/update-status.json"
COMPOSE_FILE="/compose/docker-compose.yml"
ENV_FILE="/compose/.env"

REGISTRY="${REGISTRY:-registry.nodeloom.io/nodeloom}"
BACKEND_IMAGE="${REGISTRY}/nodeloom-backend-selfhosted"
FRONTEND_IMAGE="${REGISTRY}/nodeloom-frontend-selfhosted"

# Only images signed by the NodeLoom release build, for the very version asked for, are started.
# The signature is made in GitHub Actions without a stored key (Sigstore). Do not loosen these two.
readonly SIGNER_WORKFLOW="https://github.com/Nodeloom/nodeloom/.github/workflows/release.yml"
readonly SIGNER_ISSUER="https://token.actions.githubusercontent.com"

write_status() {
    local status="$1"
    local message="$2"
    local timestamp
    timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    jq -n --arg status "${status}" --arg message "${message}" --arg timestamp "${timestamp}" \
        '{status: $status, message: $message, timestamp: $timestamp}' > "${STATUS_FILE}"
}

# Only X.Y.Z. The whole value must match, so a second line can't slip through.
valid_version() {
    [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

# verify_image <image> <version>: checks the signature of the image that was just pulled, by its
# digest, so the image that is checked is the one that will be started.
verify_image() {
    local image="$1" version="$2" digest checked=0
    while IFS= read -r digest; do
        case "${digest}" in "${image}@sha256:"*) ;; *) continue ;; esac
        checked=1
        log "Checking the signature of ${digest}"
        if ! cosign verify \
            --certificate-identity "${SIGNER_WORKFLOW}@refs/tags/v${version}" \
            --certificate-oidc-issuer "${SIGNER_ISSUER}" \
            "${digest}" >/dev/null; then
            log "ERROR: ${digest} is not signed by the NodeLoom release of version ${version}"
            return 1
        fi
    done < <(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "${image}:${version}" 2>/dev/null || true)
    if [ "${checked}" -eq 0 ]; then
        log "ERROR: ${image}:${version} has no digest from ${REGISTRY}"
        return 1
    fi
}

# The images are only for customers. Docker signs in to NodeLoom's registry with the license key in .env, and the
# license is checked again at every download.
registry_login() {
    # NodeLoom's registry; backoffice.nodeloom.io is its address in files from before 27 December 2026
    case "${REGISTRY}" in registry.nodeloom.io/nodeloom|backoffice.nodeloom.io/nodeloom) ;; *) return 0 ;; esac   # Your own copy of the images
    local key
    key="$(sed -n 's/^NODELOOM_LICENSE_KEY=//p' "${ENV_FILE}" | tail -1 | tr -d "\"' \r")"
    [[ "${key}" =~ ^[A-Za-z0-9-]+$ ]] || return 1
    printf %s "${key}" | docker login "${REGISTRY%%/*}" -u license --password-stdin >/dev/null
}

log() {
    echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"
}

# Ensure updates directory exists
mkdir -p "${UPDATES_DIR}"

log "NodeLoom Updater started"
log "Watching for update requests at ${REQUEST_FILE}"

write_status "IDLE" "Waiting for update requests"

while true; do
    if [ -f "${REQUEST_FILE}" ]; then
        TARGET_VERSION=$(jq -r '.targetVersion // empty' "${REQUEST_FILE}" 2>/dev/null || true)

        if [ -z "${TARGET_VERSION}" ]; then
            log "ERROR: Invalid request file, missing targetVersion"
            write_status "FAILED" "Invalid update request"
            rm -f "${REQUEST_FILE}"
            sleep 5
            continue
        fi

        if ! valid_version "${TARGET_VERSION}"; then
            log "ERROR: Invalid version format: $(printf %q "${TARGET_VERSION}")"
            write_status "FAILED" "Invalid version format"
            rm -f "${REQUEST_FILE}"
            sleep 5
            continue
        fi

        log "Update requested: ${TARGET_VERSION}"
        write_status "PULLING" "Pulling images for version ${TARGET_VERSION}"

        if ! registry_login; then
            log "ERROR: The license key did not unlock the images"
            write_status "FAILED" "The license key did not unlock the download. Nothing was changed"
            rm -f "${REQUEST_FILE}"
            sleep 5
            continue
        fi

        # Pull new images
        PULL_FAILED=0
        log "Pulling ${BACKEND_IMAGE}:${TARGET_VERSION}"
        if ! docker pull "${BACKEND_IMAGE}:${TARGET_VERSION}"; then
            log "ERROR: Failed to pull backend image"
            PULL_FAILED=1
        fi

        if [ "${PULL_FAILED}" -eq 0 ]; then
            log "Pulling ${FRONTEND_IMAGE}:${TARGET_VERSION}"
            if ! docker pull "${FRONTEND_IMAGE}:${TARGET_VERSION}"; then
                log "ERROR: Failed to pull frontend image"
                PULL_FAILED=1
            fi
        fi

        if [ "${PULL_FAILED}" -ne 0 ]; then
            write_status "FAILED" "Failed to pull images for version ${TARGET_VERSION}"
            rm -f "${REQUEST_FILE}"
            sleep 5
            continue
        fi

        log "Images pulled successfully"
        write_status "PULLING" "Checking that the images for version ${TARGET_VERSION} were made by NodeLoom"

        if ! verify_image "${BACKEND_IMAGE}" "${TARGET_VERSION}" || ! verify_image "${FRONTEND_IMAGE}" "${TARGET_VERSION}"; then
            # Remove them, so a later start can't pick them up by accident
            docker image rm "${BACKEND_IMAGE}:${TARGET_VERSION}" "${FRONTEND_IMAGE}:${TARGET_VERSION}" >/dev/null 2>&1 || true
            write_status "FAILED" "The images for version ${TARGET_VERSION} could not be confirmed as made by NodeLoom. Nothing was changed"
            rm -f "${REQUEST_FILE}"
            sleep 5
            continue
        fi
        log "Signatures checked"

        write_status "RESTARTING" "Restarting services with version ${TARGET_VERSION}"

        # Keep a copy of the database: an update can change it in a way that can't be undone
        BACKUP_FILE="${UPDATES_DIR}/before-${TARGET_VERSION}-$(date -u +%Y%m%d%H%M%S).sql.gz"
        log "Saving a copy of the database to ${BACKUP_FILE}"
        if ! docker exec nodeloom-postgres sh -c 'pg_dump -U "$POSTGRES_USER" "$POSTGRES_DB"' | gzip > "${BACKUP_FILE}"; then
            log "ERROR: Could not save the database, so nothing was changed"
            rm -f "${BACKUP_FILE}"
            write_status "FAILED" "Could not save the database before the update. Nothing was changed"
            rm -f "${REQUEST_FILE}"
            sleep 5
            continue
        fi
        chmod 600 "${BACKUP_FILE}"
        # Keep the last three
        ls -1t "${UPDATES_DIR}"/before-*.sql.gz | tail -n +4 | xargs -r rm -f

        # .env is mounted as a single file, so it has to be written in place
        if [ -f "${ENV_FILE}" ]; then
            NEW_ENV=$(sed "s/^NODELOOM_VERSION=.*/NODELOOM_VERSION=${TARGET_VERSION}/" "${ENV_FILE}")
            if ! grep -q '^NODELOOM_VERSION=' "${ENV_FILE}"; then
                NEW_ENV="${NEW_ENV}"$'\n'"NODELOOM_VERSION=${TARGET_VERSION}"
            fi
            printf '%s\n' "${NEW_ENV}" > "${ENV_FILE}"
        fi

        # Recreate backend and frontend containers with new images
        # --no-deps ensures postgres, redis, nginx are not touched
        if docker compose -f "${COMPOSE_FILE}" --env-file "${ENV_FILE}" up -d --no-deps backend frontend 2>&1; then
            log "Services restarted successfully with version ${TARGET_VERSION}"
            write_status "COMPLETED" "Successfully updated to version ${TARGET_VERSION}"
        else
            log "ERROR: Failed to restart services"
            write_status "FAILED" "Failed to restart services for version ${TARGET_VERSION}"
        fi

        rm -f "${REQUEST_FILE}"
    fi

    sleep 5
done
