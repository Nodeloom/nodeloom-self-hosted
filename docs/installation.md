# Installation

You need a license key from NodeLoom, in the form `NL-XXXXX-XXXXX-XXXXX-XXXXX`. The [README](../README.md#what-you-need) lists the hardware and software.

Web app, API and key firewall share **one address**, such as `https://nodeloom.yourdomain.com`. Separate addresses for them do not work.

## Docker Compose

```bash
git clone https://github.com/Nodeloom/nodeloom-self-hosted.git
cd nodeloom-self-hosted
./scripts/create-env.sh
```

In `.env`, fill in `NODELOOM_LICENSE_KEY`, `ADMIN_EMAIL` and `ADMIN_PASSWORD`. If other computers will connect, also set the three addresses (`APP_BASE_URL`, `APP_FRONTEND_URL`, `APP_CORS_ALLOWED_ORIGINS`) and set up [HTTPS](security.md#https). Then:

```bash
./scripts/registry-login.sh   # unlocks the download with your license key
docker compose up -d
docker compose ps
```

The NodeLoom images are only for customers. The script checks your license key and signs Docker in to `backoffice.nodeloom.io` with it, where the images are downloaded from. The license is checked again at every download. Run the script again if you get a new license key.

Wait until the backend is `healthy`, then open your address. The included nginx answers on ports 80 and 443. The database, Redis, the backend and the web app can't be reached from other computers directly.

## Kubernetes

1. Get the files:
   ```bash
   git clone https://github.com/Nodeloom/nodeloom-self-hosted.git
   cd nodeloom-self-hosted
   ```
2. In `k8s/secrets.yaml`, fill in every empty value. The file shows a command that creates the generated ones.
3. In `k8s/configmap.yaml`, set the three addresses and `MACHINE_ID`.
4. In `k8s/ingress.yaml`, replace `nodeloom.yourdomain.com` in both parts, and provide the certificate as the secret `nodeloom-tls`.
5. Start it. The second line asks for your license key and unlocks the download:
   ```bash
   kubectl apply -f k8s/namespace.yaml
   ./scripts/registry-login.sh --kubernetes
   kubectl apply -f k8s/
   kubectl rollout status deployment/backend -n nodeloom
   ```

The ingress notes are for the NGINX ingress controller. For another one, see [Your own reverse proxy](configuration.md#your-own-reverse-proxy).

`k8s/networkpolicy.yaml` only lets the ingress controller in, and expects it in the namespace `ingress-nginx`. See [Network policies](security.md#network-policies-in-kubernetes) if yours runs elsewhere.

## Helm

Create `my-values.yaml`:

```yaml
ingress:
  host: nodeloom.yourdomain.com

postgresql:
  auth:
    password: ""            # openssl rand -base64 32
redis:
  auth:
    password: ""            # openssl rand -base64 32

secrets:
  NODELOOM_LICENSE_KEY: ""
  APP_ENCRYPTION_KEY: ""    # openssl rand -base64 32
  JWT_SECRET: ""            # openssl rand -base64 32
  ADMIN_API_KEY: ""         # openssl rand -base64 32
  ADMIN_EMAIL: ""
  ADMIN_PASSWORD: ""

config:
  MACHINE_ID: ""            # openssl rand -hex 16
  APP_BASE_URL: https://nodeloom.yourdomain.com
  APP_FRONTEND_URL: https://nodeloom.yourdomain.com
  APP_CORS_ALLOWED_ORIGINS: https://nodeloom.yourdomain.com
```

Fill in the empty values, provide the certificate as the secret `nodeloom-tls`, then run this. The first line asks for your license key and unlocks the download:

```bash
./scripts/registry-login.sh --kubernetes
helm install nodeloom ./helm/nodeloom --namespace nodeloom --create-namespace -f my-values.yaml
kubectl rollout status deployment/nodeloom-backend -n nodeloom
```

Keep `my-values.yaml` private. It contains your secrets.

The chart adds [network policies](security.md#network-policies-in-kubernetes) that expect the ingress controller in the namespace `ingress-nginx`.

## First steps

1. Log in with `ADMIN_EMAIL` and `ADMIN_PASSWORD`. Change the password under Settings, Security. The two settings are ignored once a user exists, but Docker Compose still needs them to be filled in.
2. Set up [email](configuration.md#email), so invitations, password resets and alerts can be sent.
3. Invite your team under Settings, Team. Nobody can sign up on their own.
4. Store a provider key, create a pass and make a test call:
   ```bash
   curl https://nodeloom.yourdomain.com/gw/openai/v1/models -H "Authorization: Bearer YOUR_PASS"
   ```
5. Set up [backups](backup-restore.md).
6. Once every app uses a pass, create a new key at the provider, store it in NodeLoom and delete the old one there. Only then is it certain that nothing goes around the firewall.
