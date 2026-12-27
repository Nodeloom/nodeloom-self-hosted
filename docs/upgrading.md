# Upgrading

## From version 2 to the key firewall

> **This update deletes data for good, and there is no way back without a backup.**

NodeLoom is now a firewall for AI agents and keys. It no longer runs workflows. On its first start, the new version deletes from the database:

- workflows with their versions, schedules, environments and comments
- chats, agent memory, chat widgets and their history
- templates, the marketplace and prompt templates
- playbooks, red team scans, answer scoring, sentiment and drift results, and compliance reports
- links to other services made by signing in there (Google, Slack and the like), and stored keys that only held such a link
- workflow approvals, policies, token budgets, the old guardrail rules, and data from the process scanner

It keeps teams, users, roles, company login, stored API keys, agents connected with an SDK and their runs, your own content rules, and the audit log.

Anything that still runs as a NodeLoom workflow, widget, webhook or schedule stops working. Move it before you update.

You can't install an older version over the new database. Going back means restoring the backup, and losing everything that happened since.

### 1. Back up

Use the new scripts with the old version still running:

```bash
cd nodeloom-self-hosted
cp .env env-before-update                         # Docker Compose
cp docker-compose.yml compose-before-update.yml   # Docker Compose
git rev-parse HEAD > files-before-update.txt
git stash                                         # only if you changed files here
git pull
./scripts/backup.sh
```

Check that the backup file is there, and copy it to another computer together with `APP_ENCRYPTION_KEY`.

### 2. Find your machine ID

The license is tied to it, and it is now a fixed setting. Use the one you have:

```bash
docker logs nodeloom-backend 2>&1 | grep "Machine ID" | tail -1
kubectl logs -n nodeloom deployment/backend | grep "Machine ID" | tail -1      # Kubernetes
```

If you can't find it, choose a new value. The license server may then refuse the new version until it has not heard from the old one for 24 hours. Write to support@nodeloom.io if you can't wait.

### 3. Change your settings

**Do not run the updater from the web app for this step.** It only replaces the images. This version also needs the new files.

Docker Compose, in `.env`:

- add `MACHINE_ID` and `COMPOSE_PROFILES=with-nginx`
- set `NODELOOM_VERSION` to the new version
- the web app is now reached through nginx on port 80 or 443, no longer on port 3000. Change `APP_BASE_URL`, `APP_FRONTEND_URL` and `APP_CORS_ALLOWED_ORIGINS` to that one address
- remove the settings that are not in `.env.example` any more. They do nothing
- if you had your own nginx file, use the new `ssl.conf.example`. The paths `/gw/` are new

Kubernetes files: fill in the new `configmap.yaml`, `secrets.yaml` and `ingress.yaml` with your values. The secrets `POSTGRES_PASSWORD` and `REDIS_PASSWORD` are now called `DATABASE_PASSWORD` and `SPRING_DATA_REDIS_PASSWORD`. Set the new version in `backend.yaml` and `frontend.yaml`.

Helm: the names under `secrets`, `config` and `ingress` have changed. Write a new `my-values.yaml` from the [example](installation.md#helm) with your old secrets, and set `backend.image.tag` and `frontend.image.tag`.

Web app and API now share one host name. Change DNS and your apps if the API had its own.

### 4. Move the database to its new image

PostgreSQL now comes as `postgres:16.16-alpine`, which has far fewer known security holes than the image before. It sorts text differently, so the indexes have to be built again. Restoring the backup from step 1 does that. Do not skip this: searches could miss rows, and the same name could be saved twice. NodeLoom is down until step 5 is finished.

Docker Compose:

```bash
./scripts/registry-login.sh         # unlocks the download
docker compose pull
docker compose up -d --no-deps postgres
docker compose ps postgres          # wait until it says healthy
./scripts/restore.sh backups/<backup from step 1> --keep-stopped
```

Kubernetes, with the name that `kubectl get statefulsets -n nodeloom` shows for the database:

```bash
kubectl set image -n nodeloom statefulset/<name> postgres=postgres:16.16-alpine
kubectl rollout status -n nodeloom statefulset/<name>
./scripts/restore.sh backups/<backup from step 1> --keep-stopped
```

Lines that say `has no actual collation version` are expected. Changes made after the backup are lost, so make a new one first if people kept working.

If you use your own PostgreSQL server, skip this step.

### 5. Start the new version

```bash
docker compose up -d
docker compose logs -f backend
```

For Kubernetes and Helm, unlock the download first:

```bash
./scripts/registry-login.sh --kubernetes
```

```bash
kubectl apply -f k8s/
```

```bash
helm upgrade nodeloom ./helm/nodeloom -n nodeloom -f my-values.yaml
```

The first start changes the database. Do not stop it. Then log in, check your stored keys and create your first pass.

### Going back

The old database image goes back first, and the backup is restored into it. The order matters for the same reason as in step 4.

Docker Compose:

```bash
cp scripts/restore.sh scripts/common.sh /tmp/     # the old version does not have them
git checkout "$(cat files-before-update.txt)"
cp env-before-update .env
cp compose-before-update.yml docker-compose.yml
docker compose up -d --no-deps postgres
docker compose ps postgres                        # wait until it says healthy
bash /tmp/restore.sh backups/<backup from step 1> --keep-stopped
docker compose up -d
```

Kubernetes and Helm: put the old image back with `kubectl set image -n nodeloom statefulset/<name> postgres=pgvector/pgvector:pg16`, wait for it as in step 4, and restore with `--keep-stopped`. Then apply the old files with the old version, or run `helm rollback nodeloom -n nodeloom`.

## Images from registry.nodeloom.io

Since 27 December 2026 the images are downloaded from `registry.nodeloom.io` with your license key. Files from 26 December used `backoffice.nodeloom.io`, which still works; files from before that used `ghcr.io`, which can't download new versions. To move:

1. `git pull`, to get the new `docker-compose.yml`, Kubernetes files and Helm chart. Keep your `.env` or `my-values.yaml`.
2. Allow connections out to `registry.nodeloom.io` and `pkg-containers.githubusercontent.com`.
3. Run `./scripts/registry-login.sh`, with `--kubernetes` for a cluster.
4. Docker Compose: `docker compose pull && docker compose up -d`. This also starts updater 1.1.2 or later, which signs in the new way. Kubernetes files: `kubectl apply -f k8s/`. Helm: the `helm upgrade` command below.

The running version does not change, only where it comes from.

## Later updates

1. Read the notes of the new version.
2. Make a [backup](backup-restore.md).
3. Update:

| Installed with | How |
|---|---|
| Docker Compose, in the web app | Settings, Updates. The updater saves the database before it changes anything |
| Docker Compose, by hand | `git pull`, set `NODELOOM_VERSION`, then `docker compose pull && docker compose up -d` |
| Kubernetes files | `git pull`, set the version in `backend.yaml` and `frontend.yaml`, then `kubectl apply -f k8s/` |
| Helm | `git pull`, set both image tags, then the `helm upgrade` command above |

If a download is refused, run `./scripts/registry-login.sh` again, with `--kubernetes` for a cluster.

The updater only starts images that NodeLoom signed for that version (see [Signed images](security.md#signed-images)). If it says the images could not be confirmed, nothing was changed. Write to support@nodeloom.io before you try again by hand.

The updater does not update itself. After a `git pull`, run `docker compose up -d updater` to start the version that `docker-compose.yml` names.

The Kubernetes files and the Helm chart now include [network policies](security.md#network-policies-in-kubernetes). Check that they allow your ingress controller before you apply them.

The updater keeps its last three copies of the database on the same server:

```bash
docker compose exec updater ls /updates
docker compose cp updater:/updates/<name> backups/
```

While the backend stops, calls that are running get up to two minutes to finish. New calls fail for a short time with Docker Compose, so update when little is going on. In Kubernetes the new copy starts before the old one stops.

Updates only go forward. To return to an older version, restore the backup made with it.
