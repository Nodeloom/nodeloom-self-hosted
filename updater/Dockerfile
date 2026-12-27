# cosign checks that new NodeLoom images were built by NodeLoom before they are started.
# Built from its source here, so it gets Go's security fixes without waiting for a cosign release.
# Go checks the source against its public checksum database (sum.golang.org), so it is exactly
# what cosign published for that version.
FROM --platform=$BUILDPLATFORM golang:1.27.5-alpine3.25@sha256:8a75a689dd0c842764e6df05ff6d8a06fd2c2824f3668352f747bef28e6b39fa AS cosign
ARG COSIGN_VERSION=v3.1.7
# Set by BuildKit for each platform
ARG TARGETOS
ARG TARGETARCH
ENV CGO_ENABLED=0 GOTOOLCHAIN=local GOFLAGS=-trimpath GOPROXY=https://proxy.golang.org GOSUMDB=sum.golang.org
RUN GOOS="${TARGETOS}" GOARCH="${TARGETARCH}" go install -ldflags "-s -w" \
        "github.com/sigstore/cosign/v3/cmd/cosign@${COSIGN_VERSION}" \
    && mkdir /out && cp "$(find /go/bin -type f -name cosign)" /out/cosign

# Plain Alpine with only what the script uses. The official Docker image also holds add-ons it never calls.
FROM alpine:3.25

RUN apk upgrade --no-cache && apk add --no-cache bash jq curl docker-cli docker-cli-compose

COPY --from=cosign /out/cosign /usr/local/bin/cosign
RUN cosign version >/dev/null

COPY update.sh /app/update.sh
RUN chmod +x /app/update.sh

WORKDIR /app

# Runs as root on purpose: it drives the Docker socket to replace the NodeLoom containers, and
# access to that socket is root on the host anyway. It has no ports and only the update API calls it.
# nosemgrep: dockerfile.security.missing-user-entrypoint.missing-user-entrypoint
ENTRYPOINT ["/app/update.sh"]
