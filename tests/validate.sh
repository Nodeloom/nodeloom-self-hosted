#!/bin/bash
# Checks the files in this repository.
# Usage: ./tests/validate.sh
#
# Docker is used for the checks that need nginx, Helm or Compose. They run in their own throwaway
# containers. Without Docker they are skipped, and skipped checks are listed at the end.
# NODELOOM_SOURCE: folder with the NodeLoom source code, to check that every setting really exists
# (default: ../nodeloom, skipped if it is not there).
set -uo pipefail
cd "$(dirname "$0")/.."
REPO="$PWD"

HELM_IMAGE=alpine/helm:3.16.3
# The same nginx the customers run
NGINX_IMAGE="$(sed -n 's/^ *image: \(nginx:.*\)$/\1/p' docker-compose.yml)"
KUBECONFORM_IMAGE=ghcr.io/yannh/kubeconform:v0.6.7
SOURCE="${NODELOOM_SOURCE:-$REPO/../nodeloom}"

PASSED=0 FAILED=0 SKIPPED=0
pass() { PASSED=$((PASSED + 1)); echo "  ok    $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  FAIL  $1"; [ -z "${2:-}" ] || echo "$2" | head -20 | sed 's/^/        /'; }
skip() { SKIPPED=$((SKIPPED + 1)); echo "  skip  $1"; }
section() { echo; echo "$1"; }
# check <name> <command...>: passes if the command succeeds, otherwise shows its output
check() { local name="$1" out; shift; if out=$("$@" 2>&1); then pass "$name"; else fail "$name" "$out"; fi; }
# empty <name> <text>: passes if there is no text, otherwise shows it
empty() { if [ -z "$2" ]; then pass "$1"; else fail "$1" "$2"; fi; }

WORK="$(mktemp -d)"
ID="nodeloom-validate-$$"
HAVE_DOCKER=""
docker info >/dev/null 2>&1 && HAVE_DOCKER=1
cleanup() {
    if [ -n "$HAVE_DOCKER" ]; then
        docker rm -f "$ID-nginx" "$ID-backend" "$ID-frontend" >/dev/null 2>&1
        docker network rm "$ID" >/dev/null 2>&1
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

# -------------------------------------------------------------------------------------------------
section "Scripts"
for f in scripts/*.sh tests/*.sh updater/*.sh; do check "$f can be read by bash" bash -n "$f"; done
mkdir "$WORK/env" && cp -R scripts .env.example "$WORK/env/"
check "create-env.sh writes .env" "$WORK/env/scripts/create-env.sh"
for name in APP_ENCRYPTION_KEY JWT_SECRET APP_ADMIN_API_KEY POSTGRES_PASSWORD REDIS_PASSWORD; do
    # The backend refuses secrets with fewer different characters than 30% of their length
    value=$(sed -n "s/^$name=//p" "$WORK/env/.env"); kinds=$(printf %s "$value" | fold -w1 | sort -u | wc -l)
    if [ ${#value} -ge 32 ] && [ $((kinds * 10)) -ge $((${#value} * 3)) ]; then pass "$name is strong enough for the backend"
    else fail "$name would be refused by the backend"; fi
done
before=$(cat "$WORK/env/.env")
"$WORK/env/scripts/create-env.sh" >/dev/null 2>&1
[ "$before" = "$(cat "$WORK/env/.env")" ] && pass "create-env.sh leaves an existing .env alone" || fail "create-env.sh changed an existing .env"

# -------------------------------------------------------------------------------------------------
section "Unlocking the download"
# Stand-ins for curl, docker and kubectl write down what they are given
mkdir "$WORK/bin" "$WORK/seen"
cat > "$WORK/bin/curl" <<'STUB'
#!/bin/bash
echo "$*" > "$SEEN/curl-args"; cat > "$SEEN/curl-body"
case " $* " in *" -w "*) printf '%s\n%s' "$ANSWER" "$CODE" ;; *) [ "$CODE" = 200 ] || exit 22; printf %s "$ANSWER" ;; esac
STUB
printf '#!/bin/bash\necho "$*" >> "$SEEN/docker-args"; [ "$1" != login ] || cat > "$SEEN/docker-in"\n' > "$WORK/bin/docker"
printf '#!/bin/bash\necho "$*" >> "$SEEN/kubectl-args"; [ "$1" != apply ] || cat > "$SEEN/kubectl-in"\n' > "$WORK/bin/kubectl"
chmod +x "$WORK/bin/"*
login() { # login <status> <answer> [option]
    rm -f "$WORK/seen/"*
    env -u NODELOOM_LICENSE_KEY -u NODELOOM_NAMESPACE PATH="$WORK/bin:$PATH" SEEN="$WORK/seen" CODE="$1" ANSWER="$2" "$WORK/env/scripts/registry-login.sh" ${3:+"$3"} </dev/null 2>&1
}
GOOD='{"token":"nlr1.a.b","access_token":"nlr1.a.b","expires_in":300}'
login 200 "$GOOD" >/dev/null && fail "Works without a license key" || pass "Refuses to run without a license key"
sed 's/^NODELOOM_LICENSE_KEY=.*/NODELOOM_LICENSE_KEY=NL-TEST0-TEST0-TEST0-TEST0/' "$WORK/env/.env" > "$WORK/next" && cp "$WORK/next" "$WORK/env/.env"
login 200 "$GOOD" >/dev/null && [ "$(cat "$WORK/seen/curl-body")" = 'user = "license:NL-TEST0-TEST0-TEST0-TEST0"' ] && [ "$(cat "$WORK/seen/docker-in")" = NL-TEST0-TEST0-TEST0-TEST0 ] \
    && grep -q 'login registry.nodeloom.io -u license --password-stdin' "$WORK/seen/docker-args" \
    && grep -q 'https://registry.nodeloom.io/api/registry/token?service=registry.nodeloom.io' "$WORK/seen/curl-args" \
    && pass "The license key signs Docker in to registry.nodeloom.io" || fail "Docker was not signed in"
case "$(login 200 "$GOOD")" in *"from the file .env"*) true ;; *) false ;; esac && pass "It says which license key it uses" || fail "It does not say which license key it uses"
empty "The key is not in the process list" "$(grep -E 'TEST0' "$WORK/seen/curl-args" "$WORK/seen/docker-args")"
login 200 "$GOOD" --kubernetes >/dev/null
CONFIG="$(sed 's/.*dockerconfigjson":"\([^"]*\)".*/\1/' "$WORK/seen/kubectl-in" | base64 -d)"
case "$CONFIG" in *'"registry.nodeloom.io"'*) true ;; *) false ;; esac \
    && [ "$(printf %s "$CONFIG" | sed 's/.*"auth":"\([^"]*\)".*/\1/' | base64 -d)" = license:NL-TEST0-TEST0-TEST0-TEST0 ] \
    && pass "The license key makes the Kubernetes secret" || fail "The Kubernetes secret is wrong"
for code in 401 403 429 503; do
    if out=$(login "$code" '{"errors":[{"code":"DENIED","message":"License has been revoked"}]}') || [ -e "$WORK/seen/docker-in" ]; then fail "Answer $code is taken for access"; else pass "Answer $code is explained: ${out##*ERROR: }"; fi
done
case "$(login 403 '{"errors":[{"code":"DENIED","message":"License has expired"}]}')" in *"License has expired"*) true ;; *) false ;; esac \
    && pass "The reason for a refused license is shown" || fail "The reason for a refused license is not shown"
if command -v jq >/dev/null; then
    sed -n '/^registry_login() {/,/^}/p' updater/update.sh > "$WORK/login.sh"
    updater_login() { rm -f "$WORK/seen/"*; PATH="$WORK/bin:$PATH" SEEN="$WORK/seen" REGISTRY="${1:-registry.nodeloom.io/nodeloom}" ENV_FILE="$WORK/env/.env" bash -c "set -euo pipefail; . '$WORK/login.sh'; if registry_login; then exit 0; else exit 1; fi" 2>/dev/null; }
    updater_login && [ "$(cat "$WORK/seen/docker-in")" = NL-TEST0-TEST0-TEST0-TEST0 ] && grep -q 'login registry.nodeloom.io -u license' "$WORK/seen/docker-args" \
        && pass "The updater signs in with the license key too" || fail "The updater does not sign in"
    updater_login backoffice.nodeloom.io/nodeloom && grep -q 'login backoffice.nodeloom.io -u license' "$WORK/seen/docker-args" \
        && pass "The updater signs in to the address of older files too" || fail "The updater does not sign in to the address of older files"
    updater_login registry.example.com/mirror && [ ! -e "$WORK/seen/docker-args" ] && pass "The updater leaves your own copy of the images alone" || fail "The updater signs in to your own copy"
    cp "$WORK/env/.env" "$WORK/env.keep"; sed 's/^NODELOOM_LICENSE_KEY=.*/NODELOOM_LICENSE_KEY=/' "$WORK/env.keep" > "$WORK/env/.env"
    updater_login && fail "The updater signs in without a license key" || pass "The updater stops without a license key"
    cp "$WORK/env.keep" "$WORK/env/.env"
else skip "The updater signs in with the license key too (needs jq)"; fi
for f in k8s/backend.yaml k8s/frontend.yaml helm/nodeloom/values.yaml; do check "$f uses the secret nodeloom-registry" grep -q 'name: nodeloom-registry' "$f"; done
for f in backend frontend; do check "The Helm $f takes the secret" grep -q 'global.imagePullSecrets' "helm/nodeloom/templates/$f-deployment.yaml"; done
for f in README.md docs/installation.md docs/upgrading.md; do check "$f says how to unlock the download" grep -q 'scripts/registry-login.sh' "$f"; done

# -------------------------------------------------------------------------------------------------
section "Updater"
if command -v jq >/dev/null; then
    # The functions of update.sh, without its loop
    sed -n '/^readonly SIGNER_/p; /^write_status() {/,/^}/p; /^valid_version() {/,/^}/p; /^verify_image() {/,/^}/p; /^log() {/,/^}/p' updater/update.sh > "$WORK/updater.sh"
    updater() { bash -c "set -euo pipefail; STATUS_FILE='$WORK/status.json'; REGISTRY=registry.nodeloom.io/nodeloom; . '$WORK/updater.sh'; $1" 2>&1; }
    updater 'write_status FAILED "Version \"1.0\"
next line \\ end"' >/dev/null
    [ "$(jq -r .message "$WORK/status.json" 2>/dev/null)" = 'Version "1.0"
next line \ end' ] && pass "The status file stays valid JSON whatever the message" || fail "The status file breaks on quotes or new lines" "$(cat "$WORK/status.json")"
    for v in 3.6.4 10.0.12; do updater "valid_version '$v'" >/dev/null && pass "Version $v is taken" || fail "Version $v is refused"; done
    for v in '3.6' '3.6.4-rc1' 'latest' ' 3.6.4' '3.6.4 ' '3.6.4
x' '1.2.3
evil'; do
        updater "valid_version '$v'" >/dev/null && fail "Version $(printf %q "$v") is taken" || pass "Version $(printf %q "$v") is refused"
    done
    # Stand-ins for docker and cosign
    mkdir "$WORK/ubin"
    printf '#!/bin/bash\nprintf "%%s\\n" $DIGESTS\n' > "$WORK/ubin/docker"
    printf '#!/bin/bash\necho "$*" >> "$SEEN/cosign-args"; exit "${COSIGN_EXIT:-0}"\n' > "$WORK/ubin/cosign"
    chmod +x "$WORK/ubin/"*
    IMG=registry.nodeloom.io/nodeloom/nodeloom-backend-selfhosted
    verify() { rm -f "$WORK/seen/"*; PATH="$WORK/ubin:$PATH" SEEN="$WORK/seen" DIGESTS="$1" COSIGN_EXIT="$2" updater "verify_image $IMG 3.6.4" >/dev/null; }
    verify "$IMG@sha256:abc" 0 && grep -q "certificate-identity https://github.com/Nodeloom/nodeloom/.github/workflows/release.yml@refs/tags/v3.6.4 --certificate-oidc-issuer https://token.actions.githubusercontent.com $IMG@sha256:abc" "$WORK/seen/cosign-args" \
        && pass "The updater checks the signature of the pulled image for that very version" || fail "The updater does not check the signature as expected" "$(cat "$WORK/seen/cosign-args" 2>&1)"
    verify "$IMG@sha256:abc" 1 && fail "The updater takes an image with a wrong signature" || pass "The updater refuses an image with a wrong signature"
    verify "" 0 && fail "The updater takes an image without a digest" || pass "The updater refuses an image without a digest"
    verify "evil.example/$IMG@sha256:abc" 0 && fail "The updater takes the digest of another registry" || pass "The updater only checks digests from its own registry"
else skip "Updater functions (need jq)"; fi
grep -q 'verify_image "${BACKEND_IMAGE}"' updater/update.sh && grep -q 'verify_image "${FRONTEND_IMAGE}"' updater/update.sh \
    && [ "$(grep -n 'verify_image "${BACKEND_IMAGE}"' updater/update.sh | cut -d: -f1)" -lt "$(grep -n 'docker compose -f' updater/update.sh | cut -d: -f1)" ] \
    && pass "Both images are checked before anything restarts" || fail "The images are not checked before the restart"
# cosign is built from source: Go's checksum database must stay on, the Go image pinned, and cgo off
D=updater/Dockerfile
grep -q 'GOSUMDB=sum.golang.org' $D && ! grep -qE 'GONOSUMDB|GONOSUMCHECK|GOFLAGS=[^ ]*-mod=mod|GOSUMDB=off|GOINSECURE|GOPRIVATE' $D \
    && pass "cosign's source is checked against Go's checksum database" || fail "cosign's source is not checked against Go's checksum database"
grep -qE '^FROM .*golang:[0-9.]+-alpine[0-9.]*@sha256:[0-9a-f]{64} AS cosign' $D && pass "The Go image that builds cosign is pinned by digest" || fail "The Go image that builds cosign is not pinned by digest"
grep -qE 'github.com/sigstore/cosign/v[0-9]+/cmd/cosign@\$\{COSIGN_VERSION\}' $D && grep -qE '^ARG COSIGN_VERSION=v[0-9]+\.[0-9]+\.[0-9]+$' $D \
    && pass "cosign is built from a fixed release" || fail "cosign is not built from a fixed release"
grep -q 'CGO_ENABLED=0' $D && grep -q 'GOTOOLCHAIN=local' $D && pass "cosign is built with the pinned Go, without cgo" || fail "cosign may be built with another Go or with cgo"
version="$(cat updater/VERSION)"
check "docker-compose.yml starts updater $version" grep -q "image: registry.nodeloom.io/nodeloom/nodeloom-updater:$version\$" docker-compose.yml
empty "Every NodeLoom image comes from registry.nodeloom.io" "$(grep -hE '^[[:space:]]*(- )?image(Registry)?:' docker-compose.yml k8s/*.yaml helm/nodeloom/values.yaml | grep -i nodeloom | grep -v 'registry.nodeloom.io/nodeloom')"

# -------------------------------------------------------------------------------------------------
section "Supply chain"
empty "Every action is pinned to a commit" "$(grep -rhE '^[[:space:]]*(- )?uses:' .github/workflows | grep -vE '@[0-9a-f]{40} # v[0-9]+\.[0-9]+\.[0-9]+$')"
check "Dependabot keeps the actions current" grep -q 'package-ecosystem: github-actions' .github/dependabot.yml
check "The updater image is signed" grep -q 'cosign sign --yes' .github/workflows/updater-image.yml
empty "PostgreSQL, Redis, nginx and the updater have fixed versions" "$(grep -hE '^[[:space:]]*(- )?image:' docker-compose.yml k8s/*.yaml helm/nodeloom/values.yaml | grep -E 'image: (postgres|redis|nginx|registry.nodeloom.io/nodeloom/nodeloom-updater)' | grep -vE ':[0-9]+\.[0-9]+(\.[0-9]+)?(-alpine)?$')"

# -------------------------------------------------------------------------------------------------
section "Docker Compose"
if [ -n "$HAVE_DOCKER" ]; then
    cp "$WORK/env/.env" "$WORK/filled.env"
    for name in NODELOOM_LICENSE_KEY ADMIN_EMAIL ADMIN_PASSWORD; do
        sed "s/^$name=\$/$name=x/" "$WORK/filled.env" > "$WORK/next" && mv "$WORK/next" "$WORK/filled.env"
    done
    if docker compose --env-file "$WORK/filled.env" config > "$WORK/compose.yml" 2> "$WORK/err" && [ ! -s "$WORK/err" ]; then
        pass "docker-compose.yml is valid"
        services=$(docker compose --env-file "$WORK/filled.env" config --services | sort | tr '\n' ' ')
        [ "$services" = "backend frontend nginx postgres redis updater " ] && pass "nginx starts with the example settings" || fail "Unexpected services: $services"
    else fail "docker-compose.yml is not valid" "$(cat "$WORK/err")"; fi
    if docker compose --env-file .env.example config >/dev/null 2>&1; then fail "Compose starts without secrets"
    else pass "Compose refuses to start without secrets"; fi
else skip "docker-compose.yml is valid (needs Docker)"; fi
unused=""
for name in $(grep -oE '^(# )?[A-Z][A-Z0-9_]+=' .env.example | tr -d '# ='); do
    [ "$name" = COMPOSE_PROFILES ] || grep -q "\${${name}[:}]" docker-compose.yml || unused="$unused $name"
done
empty "Every setting in .env.example is used" "$unused"
missing=""
for name in $(grep -oE '[^$]\$\{[A-Z][A-Z0-9_]+' docker-compose.yml | sed 's/.*{//' | sort -u); do
    [ "$name" = COMPOSE_PROJECT_NAME ] || grep -qE "^(# )?$name=" .env.example || missing="$missing $name"
done
empty "Every setting Compose reads is in .env.example" "$missing"
empty "Only nginx can be reached from other computers" "$(grep -E '^ +- ".*:[0-9]+"$' docker-compose.yml | grep -vE '127\.0\.0\.1|HTTPS?_PORT')"
[ "$(grep -c docker.sock: docker-compose.yml)" = 1 ] && pass "Only the updater gets the Docker socket" || fail "The Docker socket is mounted more than once"

# -------------------------------------------------------------------------------------------------
section "nginx"
# With buffering on, small answers still pass, so the streaming test below would not notice
for line in 'proxy_buffering off;' 'proxy_request_buffering off;' 'proxy_http_version 1.1;' 'client_max_body_size 40m;' 'proxy_read_timeout 15m;' 'proxy_send_timeout 15m;'; do
    grep -q "$line" nginx/locations.conf && pass "locations.conf has $line" || fail "locations.conf lacks $line"
done
if [ -n "$HAVE_DOCKER" ] && command -v openssl >/dev/null && command -v curl >/dev/null; then
    mkdir "$WORK/ssl" "$WORK/https"
    cp nginx/conf.d/ssl.conf.example "$WORK/https/ssl.conf"
    openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj /CN=test -keyout "$WORK/ssl/key.pem" -out "$WORK/ssl/cert.pem" 2>/dev/null
    files="-v $REPO/nginx/nginx.conf:/etc/nginx/nginx.conf:ro -v $REPO/nginx/locations.conf:/etc/nginx/locations.conf:ro -v $WORK/ssl:/etc/nginx/ssl:ro"
    check "HTTP configuration is valid" docker run --rm $files -v "$REPO/nginx/conf.d:/etc/nginx/conf.d:ro" "$NGINX_IMAGE" nginx -t
    check "HTTPS configuration is valid" docker run --rm $files -v "$WORK/https:/etc/nginx/conf.d:ro" "$NGINX_IMAGE" nginx -t

    docker network create "$ID" >/dev/null
    for s in "backend 8080" "frontend 3000"; do
        set -- $s
        docker run -d --name "$ID-$1" --network "$ID" --network-alias "$1" -v "$REPO/tests/upstream.py:/u.py:ro" python:3-alpine python /u.py "$1" "$2" >/dev/null
    done
    docker run -d --name "$ID-nginx" --network "$ID" -p 127.0.0.1::80 $files -v "$REPO/nginx/conf.d:/etc/nginx/conf.d:ro" "$NGINX_IMAGE" >/dev/null
    URL="http://$(docker port "$ID-nginx" 80 | head -1)"
    for _ in $(seq 30); do curl -sf "$URL/api/x" >/dev/null && curl -sf "$URL/" >/dev/null && break; sleep 1; done
    goes_to() { curl -s "$URL$1" | grep -q "\"server\": \"$2\"" && pass "$1 goes to the $2" || fail "$1 does not go to the $2"; }
    goes_to /gw/openai/v1/models backend
    goes_to /api/teams backend
    goes_to /actuator/health backend
    goes_to /actuator/env frontend
    goes_to /ws frontend
    goes_to /login frontend
    seen=$(curl -s "$URL/gw/x" -H 'X-Forwarded-For: 6.6.6.6' -H 'X-Real-IP: 6.6.6.6' -H 'CF-Connecting-IP: 6.6.6.6' -H 'Forwarded: for=6.6.6.6' -H 'X-Forwarded-Host: evil' -H 'X-Forwarded-Proto: https')
    case "$seen" in
        *6.6.6.6*|*evil*|*'"x-forwarded-proto": "https"'*) fail "A caller can make up its address" "$seen" ;;
        *'"x-forwarded-for": "'*) pass "A caller can't make up its address" ;;
        *) fail "The backend gets no address" "$seen" ;;
    esac
    first=$(curl -sN --max-time 2 "$URL/gw/stream")
    [ "$first" = first ] && pass "Answers are passed on as they arrive" || fail "Answers are held back" "$first"
    size() { head -c "$2" /dev/zero | curl -s -o /dev/null -w '%{http_code}' --data-binary @- "$URL$1"; }
    [ "$(size /gw/x 39000000)" = 200 ] && pass "/gw takes 39 MB" || fail "/gw refuses 39 MB"
    [ "$(size /api/x 12000000)" = 413 ] && pass "/api refuses 12 MB" || fail "/api takes 12 MB"
else skip "nginx tests (need Docker, openssl and curl)"; fi

# -------------------------------------------------------------------------------------------------
section "Kubernetes and Helm"
RENDERED=""
# Helm and kubeconform installed here are used first. Otherwise they run in throwaway containers.
HAVE_K8S_TOOLS=""
if command -v helm >/dev/null && command -v kubeconform >/dev/null; then
    HAVE_K8S_TOOLS=1
    ln -s "$REPO" "$WORK/r"
    helm() { local args=() a; for a in "$@"; do args+=("${a/#\/r\//$WORK/r/}"); done; command helm "${args[@]}"; }
    kubeconform_() { kubeconform "$@"; }
elif [ -n "$HAVE_DOCKER" ]; then
    HAVE_K8S_TOOLS=1
    helm() { docker run --rm -v "$REPO:/r:ro" "$HELM_IMAGE" "$@"; }
    kubeconform_() { docker run --rm -i "$KUBECONFORM_IMAGE" "$@"; }
fi
if [ -n "$HAVE_K8S_TOOLS" ]; then
    check "Helm chart passes lint" helm lint /r/helm/nodeloom -f /r/tests/helm-values.yaml
    if helm template nodeloom /r/helm/nodeloom -f /r/tests/helm-values.yaml > "$WORK/helm.yaml" 2> "$WORK/err"; then RENDERED="$WORK/helm.yaml"; pass "Helm chart can be rendered"
    else fail "Helm chart can't be rendered" "$(cat "$WORK/err")"; fi
    if helm template nodeloom /r/helm/nodeloom >/dev/null 2>&1; then fail "Helm installs without secrets"; else pass "Helm refuses to install without secrets"; fi
    for f in k8s/*.yaml $RENDERED; do
        if out=$(kubeconform_ -strict < "$f" 2>&1); then pass "${f##*/} follows the Kubernetes schema"
        else fail "${f##*/} does not follow the Kubernetes schema" "$out"; fi
    done
else skip "Kubernetes and Helm files are valid (need helm and kubeconform, or Docker)"; fi
for f in k8s/ingress.yaml $RENDERED; do
    for note in 'proxy-buffering: "off"' 'proxy-request-buffering: "off"' 'proxy-http-version: "1.1"' 'proxy-body-size: "?40m' 'proxy-read-timeout: "900"' 'proxy-send-timeout: "900"' 'path: /gw'; do
        grep -qE "$note" "$f" && pass "${f##*/} has $note" || fail "${f##*/} lacks $note"
    done
done
for f in k8s/backend.yaml helm/nodeloom/templates/backend-deployment.yaml; do
    grep -q 'terminationGracePeriodSeconds: 180' "$f" && pass "$f lets running answers finish" || fail "$f cuts off running answers"
done
for f in k8s/postgres.yaml k8s/redis.yaml helm/nodeloom/templates/postgres.yaml helm/nodeloom/templates/redis.yaml k8s/frontend.yaml k8s/backend.yaml; do
    grep -q 'automountServiceAccountToken: false' "$f" && pass "$f has no access to the Kubernetes API" || fail "$f can use the Kubernetes API"
done
for f in k8s/postgres.yaml k8s/redis.yaml k8s/frontend.yaml k8s/backend.yaml; do
    grep -q 'allowPrivilegeEscalation: false' "$f" && grep -q 'drop: \["ALL"\]' "$f" && grep -q 'runAsNonRoot: true' "$f" && grep -q 'type: RuntimeDefault' "$f" \
        && pass "$f runs without privileges" || fail "$f runs with privileges"
done
grep -q 'runAsUser: 70$' k8s/postgres.yaml && grep -q 'fsGroup: 70$' k8s/postgres.yaml && pass "PostgreSQL runs as its own user" || fail "PostgreSQL does not run as its own user"
grep -q 'runAsUser: 999$' k8s/redis.yaml && pass "Redis runs as its own user" || fail "Redis does not run as its own user"
empty "k8s/secrets.yaml has no usable placeholder" "$(grep -n 'CHANGE_ME' k8s/secrets.yaml)"
grep -q '\[ -n "$REDIS_PASSWORD" \]' k8s/redis.yaml && pass "Redis refuses to start without a password" || fail "Redis starts without a password"
check "Kubernetes has network policies" grep -q 'kind: NetworkPolicy' k8s/networkpolicy.yaml
if [ -n "$RENDERED" ]; then
    [ "$(grep -c '^kind: NetworkPolicy' "$RENDERED")" = 5 ] && pass "Helm adds the network policies" || fail "Helm lacks network policies"
    grep -q 'fsGroup: 70$' "$RENDERED" && grep -q 'runAsUser: 999$' "$RENDERED" && pass "Helm runs PostgreSQL and Redis as their own users" || fail "Helm runs PostgreSQL or Redis as root"
    if helm template nodeloom /r/helm/nodeloom -f /r/tests/helm-values.yaml --set networkPolicy.enabled=false 2>/dev/null | grep -q '^kind: NetworkPolicy'; then fail "Helm network policies can't be turned off"
    else pass "Helm network policies can be turned off"; fi
    if helm template nodeloom /r/helm/nodeloom -f /r/tests/helm-values.yaml \
        --set-json 'networkPolicy.ingressController.podSelector={"matchLabels":{"app.kubernetes.io/name":"ingress-nginx"}}' \
        --set-json 'networkPolicy.extraBackendEgress=[{"to":[{"ipBlock":{"cidr":"10.1.2.3/32"}}],"ports":[{"port":8000,"protocol":"TCP"}]}]' \
        > "$WORK/helm-np.yaml" 2> "$WORK/err" && out=$(kubeconform_ -strict < "$WORK/helm-np.yaml" 2>&1) \
        && grep -q 'cidr: 10.1.2.3/32' "$WORK/helm-np.yaml" && grep -q 'app.kubernetes.io/name: ingress-nginx' "$WORK/helm-np.yaml"; then
        pass "Helm takes your own network policy rules"
    else fail "Helm does not take your own network policy rules" "$(cat "$WORK/err") ${out:-}"; fi
fi
grep -q 'add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;' nginx/conf.d/ssl.conf.example && pass "HTTPS tells browsers to stay on HTTPS" || fail "HTTPS lacks HSTS"
for f in k8s/redis.yaml helm/nodeloom/templates/redis.yaml; do
    grep -q 'REDISCLI_AUTH\|-a "\?\$' "$f" && pass "$f checks Redis with its password" || fail "$f checks Redis without its password"
done

# The same settings everywhere. Each list leaves out what the others set in their own way.
names() { grep -oE '^ +[A-Z][A-Z0-9_]+:' "$1" | tr -d ' :' | sort -u; }
common() { grep -vxE 'POSTGRES_.*|REDIS_PASSWORD|DATABASE_.*|SPRING_DATA_REDIS_.*|HOSTNAME|COMPOSE_PROJECT_NAME|ADMIN_(FIRST|LAST)_NAME|MANAGEMENT_ENDPOINT_HEALTH_PROBES_ENABLED'; }
names docker-compose.yml | common > "$WORK/a"
cat k8s/configmap.yaml k8s/secrets.yaml > "$WORK/k8s.yaml"; names "$WORK/k8s.yaml" | common > "$WORK/b"
names helm/nodeloom/values.yaml | common > "$WORK/c"
empty "Compose and Kubernetes set the same settings" "$(diff "$WORK/a" "$WORK/b")"
empty "Kubernetes and Helm set the same settings" "$(diff "$WORK/b" "$WORK/c")"
empty "The license public key is the same everywhere" "$(cat docker-compose.yml k8s/configmap.yaml helm/nodeloom/values.yaml | sed -n 's/.*LICENSE_SIGNING_PUBLIC_KEY: *//p' | sort -u | tail -n +2)"

# -------------------------------------------------------------------------------------------------
section "Settings exist in NodeLoom"
if [ -f "$SOURCE/backend/src/main/resources/application.yml" ]; then
    res="$SOURCE/backend/src/main/resources"
    {
        grep -ohE '\$\{[A-Z][A-Z0-9_]+' "$res"/application*.yml "$res"/logback*.xml | cut -c3-
        # A property such as app.smtp.from-email can be set as APP_SMTP_FROM_EMAIL
        grep -rhoE '\$\{[a-z][a-zA-Z0-9.-]+' "$SOURCE/backend/src/main/java" | cut -c3- | tr 'a-z.-' 'A-Z__'
    } | sort -u > "$WORK/known"
    unknown=""
    for name in $(cat "$WORK/a" "$WORK/b" "$WORK/c" | sort -u); do
        case "$name" in SPRING_*|JAVA_TOOL_OPTIONS) ;; *) grep -qx "$name" "$WORK/known" || unknown="$unknown $name" ;; esac
    done
    empty "Every setting given to the backend exists" "$unknown"
    unset_=""
    for name in $(grep -oE '\$\{GATEWAY_[A-Z_]+' "$res/application.yml" | cut -c3-); do grep -qx "$name" "$WORK/a" || unset_="$unset_ $name"; done
    empty "Every key firewall setting can be set here" "$unset_"
else skip "Every setting exists in NodeLoom (NODELOOM_SOURCE not found)"; fi

# -------------------------------------------------------------------------------------------------
section "Retired features are gone"
FILES="README.md docs .env.example docker-compose.yml nginx k8s helm scripts updater"
RETIRED='SANDBOX_|_CLIENT_ID|_CLIENT_SECRET|OPENAI_API_KEY|ANTHROPIC_API_KEY|GOOGLE_AI_API_KEY|AZURE_OPENAI|SHOPIFY|NEXT_PUBLIC_|PUBLIC_API_URL|STRIPE_|EBPF|/ws\b|/widget|upstream-hash-by|websocket|docker-compose (up|down|pull|logs|exec)'
empty "No retired settings or paths" "$(grep -rniE "$RETIRED" $FILES)"
empty "Only the NodeLoom name, never the old one" "$(grep -rniE 'agent[-_ ]?hero' --exclude-dir=.git --exclude=validate.sh .)"
empty "Workflows are only mentioned in the upgrade guide" "$(grep -rniE 'workflow|widget|marketplace|playbook' $FILES | grep -v '^docs/upgrading.md' | grep -vE '\.github/workflows/|SIGNER_WORKFLOW')"

# -------------------------------------------------------------------------------------------------
section "Documentation"
anchors() { grep -E '^#+ ' "$1" | sed -E 's/^#+ //' | tr 'A-Z' 'a-z' | sed -E 's/[^a-z0-9 _-]//g; s/ /-/g'; }
broken=""
for f in README.md docs/*.md; do
    for link in $(grep -oE '\]\([^)]+\)' "$f" | sed -E 's/^\]\(//; s/\)$//' | grep -v '^https\?:'); do
        target="${link%%#*}"; anchor=""; case "$link" in *#*) anchor="${link#*#}" ;; esac
        path="$f"; [ -z "$target" ] || path="$(dirname "$f")/$target"
        if [ ! -e "$path" ]; then broken="$broken $f:$link"
        elif [ -n "$anchor" ] && ! anchors "$path" | grep -qx -- "$anchor"; then broken="$broken $f:$link"; fi
    done
done
empty "Every link leads somewhere" "$broken"
cat .env.example docker-compose.yml k8s/*.yaml helm/nodeloom/values.yaml scripts/*.sh tests/validate.sh > "$WORK/all"
unknown=""
for name in $(grep -ohE '`[A-Z][A-Z0-9]*_[A-Z0-9_]+' README.md docs/*.md | tr -d '`' | sort -u); do
    grep -qE "(^|[^A-Z_])$name([^A-Z0-9_]|\$)" "$WORK/all" || unknown="$unknown $name"
done
empty "Every setting in the docs exists in these files" "$unknown"
undocumented=""
for name in $(grep -oE '^(# )?[A-Z][A-Z0-9_]+=' .env.example | tr -d '# ='); do grep -q "$name" docs/configuration.md docs/security.md || undocumented="$undocumented $name"; done
empty "Every setting in .env.example is explained" "$undocumented"
empty "No long dashes" "$(grep -rnE '—|–' $FILES)"
empty "The upgrade guide warns about deleted data" "$(grep -q 'deletes data for good' docs/upgrading.md || echo missing)"

# -------------------------------------------------------------------------------------------------
section "No real secrets"
empty "No secrets in these files" "$(grep -rnE 'nlp_[A-Za-z0-9_-]{20}|sk-[A-Za-z0-9_-]{20}|NL-([A-Z0-9]{5}-){3}[A-Z0-9]{5}|PRIVATE KEY' $FILES tests | grep -vE 'XXXXX|TEST0|validate.sh')"
check ".env is not in version control" git check-ignore -q .env
empty "No certificate or key files in version control" "$(git ls-files | grep -E '\.(pem|key|crt)$|^\.env$')"

echo
echo "$PASSED passed, $FAILED failed, $SKIPPED skipped"
[ "$FAILED" = 0 ]
