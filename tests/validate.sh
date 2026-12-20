#!/bin/bash
# Checks the files in this repository.
# Usage: ./tests/validate.sh
#
# Docker is used for the checks that need nginx, Helm or Compose. They run in their own throwaway
# containers. Without Docker they are skipped, and skipped checks are listed at the end.
# NODELOOM_SOURCE: folder with the NodeLoom source code, to check that every setting really exists
# (default: ../agenthero, skipped if it is not there).
set -uo pipefail
cd "$(dirname "$0")/.."
REPO="$PWD"

HELM_IMAGE=alpine/helm:3.16.3
KUBECONFORM_IMAGE=ghcr.io/yannh/kubeconform:v0.6.7
SOURCE="${NODELOOM_SOURCE:-$REPO/../agenthero}"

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
GOOD='{"token":"a-token","username":"nodeloom","registry":"ghcr.io"}'
login 200 "$GOOD" >/dev/null && fail "Works without a license key" || pass "Refuses to run without a license key"
sed 's/^NODELOOM_LICENSE_KEY=.*/NODELOOM_LICENSE_KEY=NL-TEST0-TEST0-TEST0-TEST0/' "$WORK/env/.env" > "$WORK/next" && cp "$WORK/next" "$WORK/env/.env"
login 200 "$GOOD" >/dev/null && [ "$(cat "$WORK/seen/curl-body")" = '{"licenseKey":"NL-TEST0-TEST0-TEST0-TEST0"}' ] && [ "$(cat "$WORK/seen/docker-in")" = a-token ] \
    && pass "The license key signs Docker in" || fail "Docker was not signed in"
case "$(login 200 "$GOOD")" in *"from the file .env"*) true ;; *) false ;; esac && pass "It says which license key it uses" || fail "It does not say which license key it uses"
empty "Neither the key nor the access is in the process list" "$(grep -E 'TEST0|a-token' "$WORK/seen/curl-args" "$WORK/seen/docker-args")"
login 200 "$GOOD" --kubernetes >/dev/null
[ "$(sed 's/.*dockerconfigjson":"\([^"]*\)".*/\1/' "$WORK/seen/kubectl-in" | base64 -d | sed 's/.*"auth":"\([^"]*\)".*/\1/' | base64 -d)" = nodeloom:a-token ] \
    && pass "The license key makes the Kubernetes secret" || fail "The Kubernetes secret is wrong"
for code in 401 403 429 503; do
    if out=$(login "$code" '{"error":"no"}') || [ -e "$WORK/seen/docker-in" ]; then fail "Answer $code is taken for access"; else pass "Answer $code is explained: ${out##*ERROR: }"; fi
done
if command -v jq >/dev/null; then
    sed -n '/^registry_login() {/,/^}/p' updater/update.sh > "$WORK/login.sh"
    updater_login() { rm -f "$WORK/seen/"*; PATH="$WORK/bin:$PATH" SEEN="$WORK/seen" CODE="$1" ANSWER="$2" REGISTRY=ghcr.io/nodeloom ENV_FILE="$WORK/env/.env" bash -c "set -euo pipefail; . '$WORK/login.sh'; if registry_login; then exit 0; else exit 1; fi" 2>/dev/null; }
    updater_login 200 "$GOOD" && [ "$(cat "$WORK/seen/docker-in")" = a-token ] && grep -q TEST0 "$WORK/seen/curl-body" && pass "The updater unlocks the download too" || fail "The updater does not sign in"
    updater_login 403 '{}' && fail "The updater goes on without access" || pass "The updater stops without access"
else skip "The updater unlocks the download too (needs jq)"; fi
for f in k8s/backend.yaml k8s/frontend.yaml helm/nodeloom/values.yaml; do check "$f uses the secret nodeloom-registry" grep -q 'name: nodeloom-registry' "$f"; done
for f in backend frontend; do check "The Helm $f takes the secret" grep -q 'global.imagePullSecrets' "helm/nodeloom/templates/$f-deployment.yaml"; done
for f in README.md docs/installation.md docs/upgrading.md; do check "$f says how to unlock the download" grep -q 'scripts/registry-login.sh' "$f"; done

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
    [ "$name" = COMPOSE_PROFILES ] || grep -q "\${$name[:}]" docker-compose.yml || unused="$unused $name"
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
    check "HTTP configuration is valid" docker run --rm $files -v "$REPO/nginx/conf.d:/etc/nginx/conf.d:ro" nginx:alpine nginx -t
    check "HTTPS configuration is valid" docker run --rm $files -v "$WORK/https:/etc/nginx/conf.d:ro" nginx:alpine nginx -t

    docker network create "$ID" >/dev/null
    for s in "backend 8080" "frontend 3000"; do
        set -- $s
        docker run -d --name "$ID-$1" --network "$ID" --network-alias "$1" -v "$REPO/tests/upstream.py:/u.py:ro" python:3-alpine python /u.py "$1" "$2" >/dev/null
    done
    docker run -d --name "$ID-nginx" --network "$ID" -p 127.0.0.1::80 $files -v "$REPO/nginx/conf.d:/etc/nginx/conf.d:ro" nginx:alpine >/dev/null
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
if [ -n "$HAVE_DOCKER" ]; then
    helm() { docker run --rm -v "$REPO:/r:ro" "$HELM_IMAGE" "$@"; }
    check "Helm chart passes lint" helm lint /r/helm/nodeloom -f /r/tests/helm-values.yaml
    if helm template nodeloom /r/helm/nodeloom -f /r/tests/helm-values.yaml > "$WORK/helm.yaml" 2> "$WORK/err"; then RENDERED="$WORK/helm.yaml"; pass "Helm chart can be rendered"
    else fail "Helm chart can't be rendered" "$(cat "$WORK/err")"; fi
    if helm template nodeloom /r/helm/nodeloom >/dev/null 2>&1; then fail "Helm installs without secrets"; else pass "Helm refuses to install without secrets"; fi
    for f in k8s/*.yaml $RENDERED; do
if out=$(docker run --rm -i "$KUBECONFORM_IMAGE" -strict < "$f" 2>&1); then pass "${f##*/} follows the Kubernetes schema"
        else fail "${f##*/} does not follow the Kubernetes schema" "$out"; fi
    done
else skip "Kubernetes and Helm files are valid (need Docker)"; fi
for f in k8s/ingress.yaml $RENDERED; do
    for note in 'proxy-buffering: "off"' 'proxy-request-buffering: "off"' 'proxy-http-version: "1.1"' 'proxy-body-size: "?40m' 'proxy-read-timeout: "900"' 'proxy-send-timeout: "900"' 'path: /gw'; do
        grep -qE "$note" "$f" && pass "${f##*/} has $note" || fail "${f##*/} lacks $note"
    done
done
for f in k8s/backend.yaml helm/nodeloom/templates/backend-deployment.yaml; do
    grep -q 'terminationGracePeriodSeconds: 180' "$f" && pass "$f lets running answers finish" || fail "$f cuts off running answers"
done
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
empty "Workflows are only mentioned in the upgrade guide" "$(grep -rniE 'workflow|widget|marketplace|playbook' $FILES | grep -v '^docs/upgrading.md')"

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
