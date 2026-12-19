#!/bin/bash
# Writes .env with new random secrets. Never changes a .env that exists.
set -euo pipefail
cd "$(dirname "$0")/.."

[ ! -e .env ] || { echo ".env already exists. Nothing was changed." >&2; exit 1; }

umask 077
cp .env.example .env.new
for NAME in APP_ENCRYPTION_KEY JWT_SECRET APP_ADMIN_API_KEY POSTGRES_PASSWORD REDIS_PASSWORD; do
    sed "s|^$NAME=\$|$NAME=$(openssl rand -base64 32)|" .env.new > .env.next
    mv .env.next .env.new
done
sed "s|^MACHINE_ID=\$|MACHINE_ID=$(openssl rand -hex 16)|" .env.new > .env.next
mv .env.next .env
rm -f .env.new

echo "Wrote .env. Now fill in NODELOOM_LICENSE_KEY, ADMIN_EMAIL and ADMIN_PASSWORD."
echo "Keep a copy of APP_ENCRYPTION_KEY outside this server."
