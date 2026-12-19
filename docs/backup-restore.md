# Backup and restore

Keep three things:

1. **The database.** Everything except settings is in it.
2. **`APP_ENCRYPTION_KEY`.** Without it, nobody can read the provider keys in a backup, not even NodeLoom. Keep it apart from the backups: whoever has both has your keys.
3. **Your settings**: `.env` and the changes you made to the files in this repository, or `my-values.yaml`.

Redis only holds short-lived data and needs no backup.

## Make a backup

```bash
./scripts/backup.sh                 # into ./backups
./scripts/backup.sh /mnt/backups
```

This works with Docker Compose, the Kubernetes files and Helm. If your namespace is not `nodeloom`, put `NODELOOM_NAMESPACE=yours` in front. A failed backup leaves no file and ends with an error.

Backups older than 30 days in that folder are deleted. Change that with `BACKUP_RETENTION_DAYS`.

Every night at 2:

```cron
0 2 * * * cd /opt/nodeloom-self-hosted && ./scripts/backup.sh /mnt/backups || echo "NodeLoom backup failed" | mail -s "NodeLoom backup" you@yourcompany.com
```

Copy the backups to another place.

## Restore

```bash
./scripts/restore.sh backups/nodeloom_20270101_020000.sql.gz
```

This replaces everything in the database. The script first saves the current database, then reads the backup into a new one, and only swaps them if all of it could be read.

The backend must have the `APP_ENCRYPTION_KEY` the backup was made with. If you have changed it since, put the old key into `APP_ENCRYPTION_KEY_PREVIOUS` before you start (see [Change the encryption key](security.md#change-the-encryption-key)).

NodeLoom can read backups from the same or an older version, not from a newer one.

## On a new server

1. [Install](installation.md) the version you had, with your saved settings, including `APP_ENCRYPTION_KEY` and `MACHINE_ID`. Do not run two servers with one license at the same time.
2. Wait until the backend is healthy, then restore.
3. Log in, and make a test call with a pass.

Try this once before you need it.
