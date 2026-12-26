# Troubleshooting

Start with the log of the backend:

```bash
docker compose ps
docker compose logs --tail 100 backend
```

```bash
kubectl get pods -n nodeloom
kubectl logs -n nodeloom deployment/backend --tail 100
```

With Helm, the deployment is called `nodeloom-backend`.

## The backend does not start

| In the log | What to do |
|---|---|
| `appears to be a weak/default value` | Create the named secret with `openssl rand -base64 32`. Long values made only of 0 to 9 and a to f are refused too. **Do not replace an `APP_ENCRYPTION_KEY` that is in use.** [Change it](security.md#change-the-encryption-key) instead |
| `No license key configured` or `License validation failed` | Check `NODELOOM_LICENSE_KEY`, and that the server can reach `https://backoffice.nodeloom.io` |
| The license is in use on too many machines | `MACHINE_ID` was changed or another server uses the same license. Set the old value, or stop the other server and wait 24 hours |
| `password authentication failed` | PostgreSQL keeps the password from its first start. Set the old password again, or change it inside PostgreSQL too |
| `Migration ... failed` | Do not try again and again. Save the log and write to support@nodeloom.io. Your [backup](backup-restore.md) has the state before |

`docker compose` itself says `Set MACHINE_ID in .env` or similar: fill in that setting. See [Upgrading](upgrading.md#2-find-your-machine-id) if you had no machine ID before.

## The images can't be downloaded

`denied` or `unauthorized` from Docker, or `ImagePullBackOff` in Kubernetes, means that the download is locked. Run `./scripts/registry-login.sh`, with `--kubernetes` for a cluster. It says what is wrong if the license key is not accepted.

`denied: License has expired` or `denied: License has been revoked` means just that. Write to support@nodeloom.io. Images you already downloaded keep running.

If the files are from before 26 December 2026, images still came from `ghcr.io`, and the script answers `410`. Get the new files with `git pull`, then follow [Images from backoffice.nodeloom.io](upgrading.md#images-from-backofficenodeloomio).

## Logging in does not work

- With plain HTTP, `APP_COOKIE_SECURE` must be `false`. With HTTPS it must be `true`.
- Open exactly the address in `APP_FRONTEND_URL`. Ports 3000 and 8080 are not meant for browsers.
- No user exists yet: `ADMIN_EMAIL` must be a valid address and `ADMIN_PASSWORD` must have at least 8 characters. Look for `Creating Initial Admin User` in the log.

## A call through the firewall is refused

The answer says why, and the header `X-NodeLoom-Reason` holds a short code. The same is shown under Activity.

| Status | Where it comes from | What to do |
|---|---|---|
| 401 `invalid_pass` | NodeLoom | The app sent no pass, an old one, or the provider key |
| 403 | NodeLoom | A limit or rule of the pass. `address_not_allowed` with an address you did not expect: see [Client addresses](security.md#client-addresses) |
| 403 `unknown_price` | NodeLoom | Add a price for the model. Without one, limits could not work |
| 400 `invalid_request` | NodeLoom | Often a request field NodeLoom does not know. See `GATEWAY_EXTRA_OPENAI_FIELDS` in [Configuration](configuration.md#key-firewall). Compressed requests are refused as well |
| 413 | Proxy or NodeLoom | The request is too large |
| 429 | NodeLoom or the provider | Too many calls per minute. With `X-NodeLoom-Reason` it is the limit of the pass |
| 502 `provider_failed` | NodeLoom | The provider or tool server did not answer, or refused your provider key. Check the stored key |
| 502, 504 without `X-NodeLoom-Reason` | Proxy | The backend is not running, or the proxy gives up too early |
| 503 | NodeLoom | The database can't be reached. Without it, limits can't be checked |

## Answers arrive all at once, or stop after a minute

A proxy in between collects the answer or gives up too early. The files in this repository are set up correctly, so look for another proxy, load balancer or company firewall. [Your own reverse proxy](configuration.md#your-own-reverse-proxy) lists what it must do.

## Email does not arrive

`APP_EMAIL_ENABLED` must be `true`. Use "Test" under Settings, SMTP, and look for `Failed to send email` or `SMTP not configured` in the log.

## Stored keys can't be read

`APP_ENCRYPTION_KEY` is not the one they were stored with. Put the right one back. If it is lost, create new keys at the provider and store those.

## Disk full

```bash
docker system df
docker compose exec postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -c "\dt+"'
docker image prune -a     # removes images no container uses
```

## Asking for help

Write to support@nodeloom.io with your version, how you installed it and the last 100 lines of the backend log. Never send your `.env`, passes or keys.
