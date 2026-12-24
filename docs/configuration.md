# Configuration

| Installed with | Where settings go | To apply a change |
|---|---|---|
| Docker Compose | `.env` | `docker compose up -d` |
| Kubernetes files | `k8s/configmap.yaml` and `k8s/secrets.yaml` | `kubectl apply -f k8s/`, then `kubectl rollout restart deployment/backend -n nodeloom` |
| Helm | `config` and `secrets` in `my-values.yaml` | `helm upgrade nodeloom ./helm/nodeloom -n nodeloom -f my-values.yaml` |

Names are the same everywhere, except the few marked "Docker Compose only" and the admin API key: it is `APP_ADMIN_API_KEY` in `.env` and `ADMIN_API_KEY` elsewhere.

Provider keys are not settings. You store them in the web app, where they are encrypted.

## Required

| Setting | Purpose |
|---|---|
| `NODELOOM_LICENSE_KEY` | From NodeLoom |
| `MACHINE_ID` | Any fixed value. Tells the license server that this is still the same installation. Never change it |
| `APP_ENCRYPTION_KEY` | Protects stored provider keys. At least 32 characters. [Keep a copy elsewhere](backup-restore.md) |
| `JWT_SECRET` | Signs logins. At least 32 characters |
| `APP_ADMIN_API_KEY` / `ADMIN_API_KEY` | Protects the admin API. At least 20 characters |
| `ADMIN_EMAIL`, `ADMIN_PASSWORD` | The first person who can log in. Only used while there are no users |
| `POSTGRES_PASSWORD`, `REDIS_PASSWORD` | Docker Compose only. In Kubernetes they are `DATABASE_PASSWORD` and `SPRING_DATA_REDIS_PASSWORD`, in Helm `postgresql.auth.password` and `redis.auth.password` |

Create secrets with `openssl rand -base64 32`. The backend refuses to start with secrets that are short, repetitive or look like an example.

Optional: `ADMIN_FIRST_NAME` and `ADMIN_LAST_NAME`.

## Address

| Setting | Purpose |
|---|---|
| `APP_BASE_URL`, `APP_FRONTEND_URL` | Your address, without a slash at the end. Used in emails and company login. Your identity provider sends people back to this address. If you approve in Slack, it sends its button presses to `/gw/slack/` there, so that path has to be reachable from the internet, and NodeLoom has to reach `slack.com` |
| `APP_CORS_ALLOWED_ORIGINS` | The same address |
| `APP_COOKIE_SECURE` | `true` with HTTPS. With plain HTTP, logging in only works with `false` |
| `APP_SECURITY_CLIENT_IP_HEADER` | Leave it empty. The included nginx and the NGINX ingress controller already find the caller's address, see [Client addresses](security.md#client-addresses). It is only for a backend that sits right behind a service such as Cloudflare, without nginx in between. Then it names the header that service always sets itself, such as `CF-Connecting-IP`, and `APP_SECURITY_TRUSTED_PROXIES` the addresses of that service |

## Key firewall

| Setting | Default | Purpose |
|---|---|---|
| `GATEWAY_OPENAI_URL` | `https://api.openai.com` | Where OpenAI calls go |
| `GATEWAY_ANTHROPIC_URL` | `https://api.anthropic.com` | Where Claude calls go |
| `GATEWAY_OPENROUTER_URL` | `https://openrouter.ai/api` | How NodeLoom recognizes OpenRouter, and where it reads OpenRouter's model prices. Used only when a team adds OpenRouter as a provider |
| `GATEWAY_MAX_REQUEST_MEGABYTES` | `32` | Larger requests are refused |
| `GATEWAY_RESPONSE_TIMEOUT` | `10m` | How long a provider may take to begin answering |
| `GATEWAY_IDLE_TIMEOUT` | `5m` | How long an answer may pause |
| `GATEWAY_APPROVAL_VALIDITY` | `24h` | How long a request waits for a decision, and how long an approval can be used |
| `GATEWAY_APPROVAL_WAIT` | `45s` | How long a tool call is held for a person before the agent is told to try again. Most agents give up after 60 seconds |
| `GATEWAY_PRIVATE_HOSTS` | empty | Hosts in your own network that tool servers and other AI providers may use: names, separated by commas. Other private addresses are refused. For example the host of a LiteLLM server or a model you run yourself. In Kubernetes it also needs a [network policy rule](security.md#network-policies-in-kubernetes) |
| `GATEWAY_EXTRA_OPENAI_FIELDS`, `GATEWAY_EXTRA_ANTHROPIC_FIELDS` | empty | Request fields that are newer than your NodeLoom version, separated by commas. Unknown fields are refused, because they could get around your limits. Only add fields you have checked |

If you raise the size or a timeout, raise it in the proxy as well: `nginx/locations.conf`, `k8s/ingress.yaml` or `ingress.gatewayAnnotations` in Helm.

## Email

Invitations, password resets and alerts need email. Set it here, or in the web app under Settings, SMTP.

| Setting | Default |
|---|---|
| `APP_EMAIL_ENABLED` | `false` |
| `APP_EMAIL_FROM` | `noreply@nodeloom.io`. Use an address of your own |
| `APP_SMTP_HOST` | empty |
| `APP_SMTP_PORT` | `587` |
| `APP_SMTP_USERNAME`, `APP_SMTP_PASSWORD` | empty |
| `APP_SMTP_ENCRYPTION` | `STARTTLS`, also `SSL` or `NONE` |
| `APP_SMTP_AUTH_ENABLED` | `true` |

`APP_EMAIL_ENABLED` must be `true` in both cases.

## Database, users and logs

| Setting | Default | Purpose |
|---|---|---|
| `POSTGRES_DB`, `POSTGRES_USER` | `nodeloom` | Docker Compose only. Do not change them after the first start |
| `HIKARI_MAX_POOL_SIZE` | `20` | Most database connections per backend |
| `HIKARI_MIN_IDLE` | `5` | Connections kept open |
| `SCIM_RATE_LIMIT_ENABLED` | `true` | Limits calls from your company directory |
| `SCIM_RATE_LIMIT_PER_MINUTE` | `60` | That limit |
| `LOG_LEVEL_APP` | `INFO` | `DEBUG` shows more |
| `LOG_LEVEL_SECURITY`, `LOG_LEVEL_WEB`, `LOG_LEVEL_SQL` | `WARN` | The same for parts of the backend |
| `AXIOM_TOKEN`, `AXIOM_DATASET` | empty, `nodeloom-production` | Also sends logs to Axiom |

Company login (SAML and OIDC) and automatic user setup (SCIM) are set up in the web app.

## Docker Compose only

| Setting | Default | Purpose |
|---|---|---|
| `NODELOOM_VERSION` | `latest` | Better an exact version |
| `COMPOSE_PROFILES` | `with-nginx` | Empty turns the included nginx off |
| `HTTP_PORT`, `HTTPS_PORT` | `80`, `443` | Ports of the included nginx |
| `BACKEND_PORT`, `FRONTEND_PORT` | `8080`, `3000` | Only reachable from the server itself |
| `BACKEND_MEMORY_LIMIT`, `FRONTEND_MEMORY_LIMIT`, `POSTGRES_MEMORY_LIMIT`, `REDIS_MEMORY_LIMIT` | `4G`, `512M`, `4G`, `1G` | Memory limits |

## Your own reverse proxy

With Docker Compose, set `COMPOSE_PROFILES=` and run your proxy on the same server. Send requests like this, all on one host name:

| Path | To |
|---|---|
| `/gw/` | Backend, port 8080 |
| `/api/` | Backend, port 8080 |
| `/actuator/health` (only exactly this) | Backend, port 8080 |
| everything else | Web app, port 3000 |

Your proxy must also:

- pass `/gw/` answers on as they arrive, without collecting them first (in nginx `proxy_buffering off`, `proxy_request_buffering off`, HTTP/1.1)
- wait at least 15 minutes on `/gw/`
- accept requests of 40 MB on `/gw/`
- **replace** the headers `X-Forwarded-For` and `X-Forwarded-Proto` with its own values, and remove `CF-Connecting-IP`, `X-Real-IP` and `Forwarded`. Otherwise callers can pretend to be at another address. See [Client addresses](security.md#client-addresses)

`nginx/locations.conf` does all of this and is a good starting point.
