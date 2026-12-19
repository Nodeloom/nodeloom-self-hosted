# Security

## Checklist

- [ ] HTTPS is on and `APP_COOKIE_SECURE=true`
- [ ] A copy of `APP_ENCRYPTION_KEY` is kept somewhere else
- [ ] `.env`, `k8s/secrets.yaml` and `my-values.yaml` are private and not in version control
- [ ] Apps no longer have the real provider keys, and the old keys are deleted at the provider
- [ ] Every pass has a spending limit
- [ ] Backups run and a restore was tried
- [ ] If you use address lists on passes, [client addresses](#client-addresses) are right

## HTTPS

Passes travel in every call. Without HTTPS, anyone on the way can read and use them.

With the included nginx:

1. Put the certificate with its chain at `nginx/ssl/cert.pem` and its key at `nginx/ssl/key.pem`.
2. In `nginx/conf.d/ssl.conf.example`, replace `nodeloom.yourdomain.com`.
3. Rename that file to `ssl.conf` and delete `default.conf`.
4. In `.env`, set `APP_COOKIE_SECURE=true` and use `https://` in the three addresses.
5. Run `docker compose up -d` and `docker compose restart nginx`.

After renewing the certificate, run `docker compose exec nginx nginx -s reload`.

In Kubernetes the ingress uses the certificate in the secret `nodeloom-tls`.

## Client addresses

A pass can have a list of addresses it may be used from. That only protects you if NodeLoom sees the real address and callers can't make one up.

NodeLoom takes the address from the `X-Forwarded-For` header of the proxy directly in front of it. The included nginx always replaces that header with the address that really connected, and removes similar ones. So nothing a caller sends has an effect.

To check, make a call with a pass from a known computer and compare the address shown for it under Activity.

**Another proxy or load balancer in front of nginx.** Then NodeLoom sees the address of that proxy. Tell nginx which proxy to believe, in `nginx/nginx.conf` inside `http { }`:

```nginx
set_real_ip_from 10.0.0.5;          # only your load balancer, never a wide range
real_ip_header X-Forwarded-For;
real_ip_recursive on;
```

Behind Cloudflare, use `real_ip_header CF-Connecting-IP;` and one `set_real_ip_from` line for each range on https://www.cloudflare.com/ips/. Let the firewall of the server accept connections from these ranges only.

If that load balancer also ends HTTPS, set `proxy_set_header X-Forwarded-Proto https;` in `nginx/locations.conf`.

**Docker Desktop and rootless Docker** hide the real address: every caller looks the same, because Docker itself passes the connection on. Address lists can't be used there. The same can happen to IPv6 callers on a server where Docker has no IPv6. Use Docker Engine on Linux.

**Kubernetes.** The NGINX ingress controller replaces the header by default. Do not set `use-forwarded-headers` or `compute-full-forwarded-for` unless a proxy of yours is always in front of it. The controller only sees the real address if its service has `externalTrafficPolicy: Local` or the load balancer passes the address on.

**Your own proxy.** It must replace the headers listed under [Your own reverse proxy](configuration.md#your-own-reverse-proxy).

Never let callers reach port 8080 of the backend directly. They could then make up any address. With Docker Compose the port is only open to the server itself. In Kubernetes, limit it with a network policy.

Leave `FORWARD_HEADERS_STRATEGY=NATIVE` and `APP_SECURITY_TRUSTED_PROXIES=127.0.0.1/32` as they are. Docker Compose sets them itself.

## What the firewall does and does not do

- An app never sees the real key. If a pass leaks, stop it or replace it. The key stays safe.
- Spending limits are checked before each call, with room set aside for the largest possible answer. Days and months follow UTC. A call that is cut off counts with its largest possible cost.
- If the database can't be reached, calls are refused. If Redis can't be reached, each backend counts requests per minute on its own.
- Rules that ask a person first only work for tools called through NodeLoom (`/gw/mcp/`). For tools that run inside your app, NodeLoom only sees which tools are offered to the model, and can block the call.
- Content checks look at what is sent to the model, not at its answers. They catch common cases, not everything.
- Prompts and answers are not stored. For each call NodeLoom keeps the time, pass, model, tools, result, cost and address. The arguments of a tool call that waits for approval are stored encrypted.

## Change the encryption key

1. Make a [backup](backup-restore.md).
2. Put the current `APP_ENCRYPTION_KEY` into `APP_ENCRYPTION_KEY_PREVIOUS`, and a new one into `APP_ENCRYPTION_KEY`.
3. Apply the change and wait for `Encryption key rotation complete` in the backend log.
4. Empty `APP_ENCRYPTION_KEY_PREVIOUS` and apply again. Keep the old key as long as you keep backups made with it.

Changing `JWT_SECRET` logs everyone out. To change the database password, first change it inside PostgreSQL (`ALTER USER`), then in the settings.

## The updater

The `updater` service installs updates that an administrator starts in the web app. It uses the Docker socket, so it has full control of the server. Remove the service from `docker-compose.yml` if you would rather update by hand. NodeLoom works without it. The backend has no access to the Docker socket.

## Secrets in Kubernetes

`k8s/secrets.yaml` is only a template. If you have a secrets manager, create a secret named `nodeloom-secrets` with the same names from there and do not apply that file.

## Report a problem

Please write to support@nodeloom.io and do not open a public issue.
