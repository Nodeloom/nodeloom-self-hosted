# NodeLoom Self-Hosted

NodeLoom is a firewall for your AI agents and keys. Your real OpenAI and Claude keys stay in NodeLoom. Each app gets a pass instead, with its own spending limit, allowed models, tool rules and an off switch that works at once. Before something important, such as a payment, it asks a person.

This repository has everything needed to run NodeLoom on your own servers. You need a license key from NodeLoom.

## Choose how to run it

| Way | Good for |
|---|---|
| [Docker Compose](docs/installation.md#docker-compose) | One server |
| [Kubernetes files](docs/installation.md#kubernetes) | An existing cluster |
| [Helm chart](docs/installation.md#helm) | An existing cluster managed with Helm |

## Start with Docker Compose

```bash
git clone https://github.com/Nodeloom/nodeloom-self-hosted.git
cd nodeloom-self-hosted
./scripts/create-env.sh     # writes .env with new random secrets
```

Open `.env`, fill in `NODELOOM_LICENSE_KEY`, `ADMIN_EMAIL` and `ADMIN_PASSWORD`, then:

```bash
./scripts/registry-login.sh   # unlocks the download with your license key
docker compose up -d
```

The first start takes a few minutes. Then open http://localhost and log in. Use [HTTPS](docs/security.md#https) before any other computer connects, because passes and passwords would otherwise travel unprotected.

## Connect an app

1. In NodeLoom, store your provider key and create a pass.
2. In your app, replace the provider key with the pass and change the address:

| App uses | Address |
|---|---|
| OpenAI | `https://nodeloom.yourdomain.com/gw/openai/v1` |
| Claude | `https://nodeloom.yourdomain.com/gw/anthropic` |
| A tool server (MCP) | `https://nodeloom.yourdomain.com/gw/mcp/<its short name>` |

## What you need

- 4 processor cores, 8 GB of memory and 50 GB of disk. The images are built for Intel and AMD processors (linux/amd64).
- Docker 24 with Compose 2.20, or Kubernetes 1.28, or newer. Helm 3.12 or newer for the chart.
- Connections out to your AI providers, `backoffice.nodeloom.io` (license check), `registry.nodeloom.io` (images) and `pkg-containers.githubusercontent.com` (image layers). If a team adds OpenRouter, also `openrouter.ai` for its prices. For approvals in Slack, `slack.com` out and Slack in to `/gw/slack/`. For one-click updates, `rekor.sigstore.dev` and `tuf-repo-cdn.sigstore.dev`, to check the signatures.

## Documentation

- [Installation](docs/installation.md)
- [Configuration](docs/configuration.md)
- [Security](docs/security.md)
- [Backup and restore](docs/backup-restore.md)
- [Upgrading](docs/upgrading.md). **Coming from version 2? Read this first. The update deletes data.**
- [Troubleshooting](docs/troubleshooting.md)

Help: support@nodeloom.io
