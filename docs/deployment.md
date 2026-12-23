# Deploy File Server on a VPS

## Docker Compose

Supply a reachable PostgreSQL database and put the production values in a protected
`.env.production` file. Set `DATABASE_URL`, `PHX_HOST`, `SECRET_KEY_BASE`,
`TOKEN_SIGNING_SECRET`, `STORAGE_ENCRYPTION_KEY` (or `CLOAK_KEY`), and your SMTP
settings. The database host must be reachable from the container. For a database
in Docker, use its service hostname on a private network.

Create the shared Docker network once, then build, migrate, and start:

```sh
docker network create app-backend
docker compose -f compose.production.yaml build
docker compose -f compose.production.yaml run --rm file-server env -u PHX_SERVER mix ecto.migrate
docker compose -f compose.production.yaml up -d
curl --fail http://127.0.0.1:4000/health/ready
```

Compose mounts a persistent named volume at `/data/files`, which is the
container's `LOCAL_STORAGE_PATH`. Keep the same volume across deployments.
To use a specific host directory, create a dedicated directory owned by the
container's UID and GID `10001` and export `FILE_SERVER_STORAGE_SOURCE`:

```sh
sudo install -d -m 0700 -o 10001 -g 10001 /var/lib/file-server/storage
export FILE_SERVER_STORAGE_SOURCE=/var/lib/file-server/storage
```

Set that variable before each Compose invocation, or keep it in the Compose
environment file passed with `--env-file`. Compose's environment file configures
Compose substitutions. `.env.production` supplies the File Server process.
When changing storage sources for an existing installation, stop all writers
and copy the current storage tree before starting with the new mount.

The host port binds to loopback. Set `FILE_SERVER_HOST_PORT` if port 4000 is
occupied. Configure the public TLS reverse proxy for `PHX_HOST` to forward to
that loopback port. Preserve the public Host and forwarded HTTPS scheme and
support WebSocket upgrades. Configure the proxy's upload size and timeouts to
match the app's file limits. Forwarded headers must come from your trusted proxy.

## Run directly on the VPS

Set `LOCAL_STORAGE_PATH=/var/lib/file-server/storage` in the service
environment and create that directory for the service user:

```sh
sudo install -d -m 0700 -o fileserver -g fileserver /var/lib/file-server/storage
```

Set `PHX_BIND_IP=127.0.0.1` and terminate public HTTPS at your reverse proxy.
With the production environment loaded, run `mix deps.get --only prod`, then
`MIX_ENV=prod mix compile`, `MIX_ENV=prod mix assets.setup`, and
`MIX_ENV=prod mix assets.deploy`. Run `MIX_ENV=prod mix ecto.migrate` once,
and run `MIX_ENV=prod mix phx.server` under your service manager. The app checks
the storage directory on startup. Select **Local** as the storage destination
for any File Server application that should use that directory.

## Connect Ecommerce or another backend

Set a scoped key in the consuming app's server environment as
`FILE_SERVER_API_KEY`. Choose `FILE_SERVER_URL` based on placement:

| Placement | Base URL |
| --- | --- |
| Both processes run directly on the VPS | `http://127.0.0.1:4000` |
| Ecommerce container on the same VPS | `http://file-server:4000` |
| Ecommerce on another VPS | `https://files.example.com` |

For separate Compose projects on the same VPS, attach the Ecommerce backend
to the external `app-backend` network. For example, add this network alongside
the consuming backend's existing networks:

```yaml
services:
  ecommerce:
    networks:
      - default
      - app-backend

networks:
  app-backend:
    external: true
```

Only attach services that need the private connection. Keep the database and
File Server credentials private. Confirm the configuration from the consuming backend with
`GET /api/v2/application` and its bearer key. To proxy delivery, follow the
[agent integration guide](../priv/docs/agent-integration.md).

On staging, upload a test file through the consuming backend, recreate the
File Server container with the same storage mount, and download the file again
through the consuming app. Compare its checksum with the original. Select the
**Local** destination for this test. A volume mounted at a different path or
under a different Compose project can make existing files appear missing.

Keep PostgreSQL and the file volume in your backup and restore plan.
See [operations and recovery](operations.md).

## Dokploy

Use `compose.dokploy.yaml` for the Dokploy deployment. PostgreSQL has its own persistent volume and private backend network; the app migrates before serving. Configure the `file-server-v2` service domain against internal port 4000 with HTTPS. Set `TRUSTED_PROXY_CIDRS` to the actual Dokploy reverse proxy network, not a public range. The app verifies the storage root and has a readiness healthcheck. Local storage and backup data are persistent volumes; never enable fresh volumes during redeploy.

The backup container creates a change-detected PostgreSQL dump every 15 minutes, encrypts content-addressed chunks with age and commits/pushes through Doltgres to its own Git ref in the private database backup repository. PostgreSQL's `citext` extension prevents direct Doltgres schema import, so recovery uses encrypted full PostgreSQL dumps. The age identity stays off the VPS. Configure `BACKUP_GIT_REMOTE`, `BACKUP_SSH_KEY_B64`, `BACKUP_KNOWN_HOSTS_B64`, `BACKUP_AGE_RECIPIENT`, `DOLTGRES_PASSWORD` and `RESTIC_PASSWORD`. The Git SSH key is dedicated to the private backup repo. Backup failure or repository-size limit makes the backup healthcheck unhealthy. Local file storage is encrypted daily through restic; configure a separate off-host restic repository for host-loss recovery. Local file and database snapshots are independent and must be reconciled after restoration.

Restore database snapshots with `backup/backup.py --restore restored.sql` in a disposable environment with the original age identity. Import only into a new PostgreSQL database and compare counts, file bytes and authorization. Retain the age identity, restic password, vault key and application secrets securely off the VPS. S3 objects need a provider-side retention or separate backup strategy.

### Restore from GitHub on a new host

The same `compose.dokploy.yaml` can restore the latest committed database snapshot
before migrating or starting the app. On a fresh host, provide the normal production
application and database settings (including the original storage encryption key)
and the existing backup configuration. The PostgreSQL password can be new if the
new `DATABASE_URL` matches it.

Set these recovery-only environment variables in the new deployment:

```sh
RESTORE_DATABASE_ON_START=true
BACKUP_AGE_IDENTITY_B64=<base64-encoded-original-age-private-key-file>
```

Encode the original age identity file using `base64 -w0 /secure/path/backup-age.key`.
Use the existing `BACKUP_GIT_REMOTE`, `BACKUP_SSH_KEY_B64`,
`BACKUP_KNOWN_HOSTS_B64`, `DOLTGRES_PASSWORD`, `BACKUP_AGE_RECIPIENT`, and
`RESTIC_PASSWORD`. The SSH key authenticates the private GitHub repo and the age
identity decrypts the database. Restore clones the project's `refs/dolt/file-server-v2`
ref, verifies every decrypted chunk and the complete dump, and imports it into an
empty PostgreSQL database in a single transaction. Missing snapshots, invalid keys,
corrupt backups and nonempty databases prevent the app from starting. Restore is
disabled by default.

For migration, stop writers on the old deployment and confirm its final backup has
been pushed before starting the new one. Use only one active backup writer for this
Git ref. After the new app is healthy and its data is verified, set
`RESTORE_DATABASE_ON_START=false`, remove `BACKUP_AGE_IDENTITY_B64` from the
server environment, and recreate the compose services. Retain the age identity
securely off the server. For a host without Dokploy, create an external network named
`dokploy-network` and attach the reverse proxy to it, or use a Compose override to
publish the app port on loopback. PostgreSQL and backup storage remain private.

This restores database records. Restore local uploaded file bytes separately from
an off-host restic snapshot or the old file volume before accepting requests for those
files. Preserve S3 configuration and objects where applicable.
