# Plain Alpine with only what the script uses. The official Docker image also holds add-ons it never calls.
FROM alpine:3.25

# cosign checks that new NodeLoom images were built by NodeLoom before they are started.
# Official release, checked against the checksums published with it (cosign_checksums.txt).
ARG COSIGN_VERSION=v3.1.7
ARG COSIGN_SHA256_AMD64=51c91de4d1a42872db0067b48518175e8cb08f6c1d53c21bdc8cb1c552f53afe
ARG COSIGN_SHA256_ARM64=c84ae4e7cf6e53144927a255cc74f160d737d916332d2e78eec681ec33b90977
# Set by BuildKit for each platform
ARG TARGETARCH

RUN apk upgrade --no-cache && apk add --no-cache bash jq curl docker-cli docker-cli-compose \
    && case "${TARGETARCH}" in \
         amd64) sum="${COSIGN_SHA256_AMD64}" ;; \
         arm64) sum="${COSIGN_SHA256_ARM64}" ;; \
         *) echo "No cosign checksum for architecture '${TARGETARCH}'" >&2; exit 1 ;; \
       esac \
    && curl -fsSL --proto '=https' --tlsv1.2 -o /usr/local/bin/cosign \
         "https://github.com/sigstore/cosign/releases/download/${COSIGN_VERSION}/cosign-linux-${TARGETARCH}" \
    && echo "${sum}  /usr/local/bin/cosign" | sha256sum -c - \
    && chmod 0755 /usr/local/bin/cosign \
    && cosign version >/dev/null

COPY update.sh /app/update.sh
RUN chmod +x /app/update.sh

WORKDIR /app

# Runs as root on purpose: it drives the Docker socket to replace the NodeLoom containers, and
# access to that socket is root on the host anyway. It has no ports and only the update API calls it.
# nosemgrep: dockerfile.security.missing-user-entrypoint.missing-user-entrypoint
ENTRYPOINT ["/app/update.sh"]
