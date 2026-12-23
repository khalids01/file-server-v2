#!/usr/bin/env python3
"""Encrypted, change-detected PostgreSQL backups using Doltgres and Git refs."""
import argparse
import base64
import gzip
import hashlib
import http.server
import json
import os
import pathlib
import re
import subprocess
import tempfile
import threading
import shutil
import time
from urllib.parse import urlsplit, unquote

CHUNK_SIZE = 256 * 1024


def run(args, *, stdin=None, env=None):
    result = subprocess.run(args, input=stdin, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            env=env, check=False, timeout=600)
    if result.returncode:
        raise RuntimeError(f"{pathlib.Path(args[0]).name} failed (exit {result.returncode})")
    return result.stdout


def sql(database, statement, env):
    return run(["psql", "-X", "-qAt", "-v", "ON_ERROR_STOP=1", "-h", "127.0.0.1", "-p", "15453",
                "-U", "postgres", "-d", database, "-f", "-"], stdin=statement.encode(), env=env).decode().strip()


def literal(value):
    return "'" + value.replace("'", "''") + "'"


def prepare(settings, *, require_snapshot=False):
    data = pathlib.Path(settings["BACKUP_DATA_DIR"])
    data.mkdir(parents=True, exist_ok=True)
    ssh = data / "ssh"
    ssh.mkdir(mode=0o700, exist_ok=True)
    for filename, name in [("deploy_key", "BACKUP_SSH_KEY_B64"), ("known_hosts", "BACKUP_KNOWN_HOSTS_B64")]:
        path = ssh / filename
        path.write_bytes(base64.b64decode(settings[name]))
        path.chmod(0o600)
    env = dict(os.environ, PGPASSWORD=settings["DOLTGRES_PASSWORD"],
               GIT_SSH_COMMAND=f"ssh -i {ssh / 'deploy_key'} -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile={ssh / 'known_hosts'}")
    config = data / "config.yaml"
    config.write_text("\n".join([
        "log_level: error", "user:", "  name: postgres", "  password: " + json.dumps(settings["DOLTGRES_PASSWORD"]),
        "listener:", "  host: 127.0.0.1", "  port: 15453", "data_dir: " + str(data / "databases"),
        "cfg_dir: " + str(data / "cfg"), "auth_file: " + str(data / "auth.db"),
        "privilege_file: " + str(data / "privileges.db"), "branch_control_file: " + str(data / "branch_control.db")]))
    config.chmod(0o600)
    process = subprocess.Popen(["doltgres", "-chdir", str(data), "-config", str(config)], env=env,
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(30):
        try:
            sql("postgres", "SELECT 1;", env)
            break
        except RuntimeError:
            time.sleep(1)
    else:
        process.terminate()
        raise RuntimeError("Doltgres failed to start")
    try:
        name = settings["BACKUP_DATABASE_ID"]
        if not re.fullmatch(r"[a-z][a-z0-9_]{0,49}", name):
            raise ValueError("invalid database identifier")
        ref = "refs/dolt/" + name.replace("_", "-")
        remote = settings["BACKUP_GIT_REMOTE"]
        if not sql("postgres", f"SELECT datname FROM pg_database WHERE datname={literal(name)};", env):
            git_url = remote.removeprefix("git+")
            existing = run(["git", "ls-remote", git_url, ref], env=env)
            if existing:
                sql("postgres", f"SELECT dolt_clone('--ref', {literal(ref)}, {literal(remote)}, {literal(name)});", env)
            elif require_snapshot:
                raise RuntimeError("no remote database backup found")
            else:
                sql("postgres", f"CREATE DATABASE {name};", env)
                sql(name, f"SELECT dolt_remote('add', '--ref', {literal(ref)}, 'origin', {literal(remote)});", env)
        if not require_snapshot:
            sql(name, "CREATE TABLE IF NOT EXISTS backup_chunks (digest text PRIMARY KEY, ciphertext text NOT NULL); CREATE TABLE IF NOT EXISTS backup_snapshots (created_at timestamptz NOT NULL, digest text PRIMARY KEY, manifest text NOT NULL);", env)
    except Exception:
        process.terminate()
        process.wait(timeout=15)
        raise
    return process, env, name


def postgres_connection(settings):
    source = urlsplit(settings["DATABASE_URL"])
    env = dict(os.environ, PGHOST=source.hostname, PGPORT=str(source.port or 5432),
               PGUSER=unquote(source.username), PGPASSWORD=unquote(source.password))
    return unquote(source.path.lstrip("/")), env


def snapshot(settings, env, name):
    data = pathlib.Path(settings["BACKUP_DATA_DIR"])
    with tempfile.TemporaryDirectory(dir=data) as temp:
        path = pathlib.Path(temp) / "database.sql"
        # A stable, private restrict key keeps otherwise unchanged SQL dumps identical.
        restrict_key = hashlib.sha256(settings["DOLTGRES_PASSWORD"].encode()).hexdigest()
        database, pg_env = postgres_connection(settings)
        run(["pg_dump", "--no-owner", "--no-privileges", "--format=plain", "--restrict-key", restrict_key,
             "--file", str(path), "--dbname", database], env=pg_env)
        hasher = hashlib.sha256()
        with path.open("rb") as fp:
            for chunk in iter(lambda: fp.read(CHUNK_SIZE), b""):
                hasher.update(chunk)
        digest = hasher.hexdigest()
        previous = sql(name, "SELECT digest FROM backup_snapshots ORDER BY created_at DESC LIMIT 1;", env)
        if digest != previous:
            hashes = []
            with path.open("rb") as fp:
                for chunk in iter(lambda: fp.read(CHUNK_SIZE), b""):
                    chunk_hash = hashlib.sha256(chunk).hexdigest()
                    hashes.append(chunk_hash)
                    if sql(name, f"SELECT digest FROM backup_chunks WHERE digest={literal(chunk_hash)};", env):
                        continue
                    encrypted = run(["age", "-r", settings["BACKUP_AGE_RECIPIENT"]], stdin=gzip.compress(chunk, mtime=0))
                    encoded = base64.b64encode(encrypted).decode()
                    sql(name, f"INSERT INTO backup_chunks VALUES ({literal(chunk_hash)}, {literal(encoded)});", env)
            manifest = json.dumps(hashes, separators=(",", ":"))
            sql(name, f"INSERT INTO backup_snapshots VALUES (now(), {literal(digest)}, {literal(manifest)}) ON CONFLICT (digest) DO UPDATE SET created_at=now();", env)
        if sql(name, "SELECT table_name FROM dolt.status;", env):
            sql(name, "SELECT dolt_commit('-Am', 'Encrypted PostgreSQL backup');", env)
        # Keep Git hosting within a deliberately small repository budget.
        max_bytes = int(settings.get("BACKUP_MAX_LOCAL_BYTES", str(768 * 1024 * 1024)))
        size = sum(f.stat().st_size for f in (data / "databases").rglob("*") if f.is_file())
        if size > max_bytes:
            raise RuntimeError("database backup repository exceeds its configured size limit")
        # Always retry a previous failed remote push, even if the source is unchanged.
        result = sql(name, "SELECT dolt_push('origin','main');", env)
        if not result.startswith("(0,"):
            raise RuntimeError("Doltgres push did not report success")
        (data / "last-success").write_text(str(int(time.time())))
        print("Database backup verified and pushed", flush=True)


def restore(settings, env, name, target):
    identity = settings["BACKUP_AGE_IDENTITY_FILE"]
    digest = sql(name, "SELECT digest FROM backup_snapshots ORDER BY created_at DESC LIMIT 1;", env)
    manifest = json.loads(sql(name, f"SELECT manifest FROM backup_snapshots WHERE digest={literal(digest)};", env))
    target = pathlib.Path(target)
    if target.exists():
        raise RuntimeError("restore target already exists")
    with target.open("xb") as fp:
        hasher = hashlib.sha256()
        for chunk_hash in manifest:
            encoded = sql(name, f"SELECT ciphertext FROM backup_chunks WHERE digest={literal(chunk_hash)};", env)
            decrypted = gzip.decompress(run(["age", "-d", "-i", identity], stdin=base64.b64decode(encoded)))
            if hashlib.sha256(decrypted).hexdigest() != chunk_hash:
                raise RuntimeError("restored chunk checksum mismatch")
            fp.write(decrypted)
            hasher.update(decrypted)
        if hasher.hexdigest() != digest:
            raise RuntimeError("restored database checksum mismatch")
    print("Encrypted database backup restored and verified", flush=True)


def restore_on_start(settings):
    enabled = settings.get("RESTORE_DATABASE_ON_START", "false")
    if enabled == "false":
        print("Startup database restore disabled", flush=True)
        return
    if enabled != "true":
        raise ValueError("RESTORE_DATABASE_ON_START must be true or false")

    database, pg_env = postgres_connection(settings)
    psql = ["psql", "-X", "-v", "ON_ERROR_STOP=1", "--dbname", database]
    # A normal freshly initialized PostgreSQL database contains only system objects.
    empty = run(psql + ["-qAt", "-c", """
        SELECT NOT EXISTS (
          SELECT 1 FROM pg_namespace WHERE nspname NOT IN ('public', 'information_schema')
            AND nspname NOT LIKE 'pg_%'
          UNION ALL
          SELECT 1 FROM pg_class WHERE relnamespace = 'public'::regnamespace
          UNION ALL
          SELECT 1 FROM pg_proc WHERE pronamespace = 'public'::regnamespace
          UNION ALL
          SELECT 1 FROM pg_extension WHERE extname <> 'plpgsql'
          UNION ALL
          SELECT 1 FROM pg_type WHERE typnamespace = 'public'::regnamespace
        );
    """], env=pg_env).decode().strip()
    if empty != "t":
        raise RuntimeError("startup restore requires an empty database; disable restore for normal redeploys")

    # Always clone the latest remote ref into disposable state, with no write operation on GitHub.
    with tempfile.TemporaryDirectory(prefix="file-server-restore-") as temp:
        root = pathlib.Path(temp)
        identity = root / "identity.age"
        identity.write_bytes(base64.b64decode(settings["BACKUP_AGE_IDENTITY_B64"], validate=True))
        identity.chmod(0o600)
        restore_settings = dict(settings, BACKUP_DATA_DIR=str(root / "doltgres"),
                                BACKUP_AGE_IDENTITY_FILE=str(identity))
        process, env, name = prepare(restore_settings, require_snapshot=True)
        try:
            target = root / "restored.sql"
            restore(restore_settings, env, name, target)
            run(psql + ["--single-transaction", "--file", str(target)], env=pg_env)
            print("Startup database restore completed", flush=True)
        finally:
            process.terminate()
            process.wait(timeout=15)


def backup_files(settings):
    source = settings.get("BACKUP_LOCAL_FILES")
    if not source:
        return
    data = pathlib.Path(settings["BACKUP_DATA_DIR"])
    marker = data / "last-file-success"
    if marker.exists() and time.time() - int(marker.read_text()) < 86400:
        return
    repository = settings.get("RESTIC_REPOSITORY", str(data / "local-file-repository"))
    restic_env = dict(os.environ, RESTIC_REPOSITORY=repository)
    try:
        run(["restic", "snapshots", "--json"], env=restic_env)
    except RuntimeError:
        run(["restic", "init"], env=restic_env)
    run(["restic", "backup", source, "--exclude", ".uploads"], env=restic_env)
    run(["restic", "check"], env=restic_env)
    run(["restic", "forget", "--keep-daily", "7", "--keep-weekly", "4", "--keep-monthly", "6", "--prune"], env=restic_env)
    marker.write_text(str(int(time.time())))
    print("Encrypted local file backup verified", flush=True)


def serve_health(settings):
    data = pathlib.Path(settings["BACKUP_DATA_DIR"])
    class HealthHandler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            try:
                if self.path == "/health":
                    healthy = time.time() - int((data / "last-success").read_text()) < 1800
                    if settings.get("BACKUP_LOCAL_FILES"):
                        healthy = healthy and time.time() - int((data / "last-file-success").read_text()) < 108000
                elif self.path == "/disk":
                    disk = shutil.disk_usage(data)
                    healthy = disk.free >= 1024**3 and disk.free / disk.total >= 0.1
                else:
                    self.send_error(404)
                    return
            except (OSError, ValueError):
                healthy = False
            self.send_response(200 if healthy else 503)
            self.end_headers()
            self.wfile.write(b"ok" if healthy else b"unavailable")
        def log_message(self, *args):
            pass
    server = http.server.ThreadingHTTPServer(("0.0.0.0", 9101), HealthHandler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--restore", metavar="SQL_FILE")
    parser.add_argument("--restore-on-start", action="store_true")
    args = parser.parse_args()
    settings = dict(os.environ)
    settings.setdefault("BACKUP_DATA_DIR", "/backups")
    if args.restore_on_start:
        restore_on_start(settings)
        return
    process, env, name = prepare(settings)
    health = None if args.once or args.restore else serve_health(settings)
    try:
        if args.restore:
            restore(settings, env, name, args.restore)
            return
        while True:
            try:
                snapshot(settings, env, name)
                backup_files(settings)
            except Exception as exc:
                print(f"Backup failed: {type(exc).__name__}: {exc}", flush=True)
                if args.once:
                    raise
            if args.once:
                break
            time.sleep(int(settings.get("BACKUP_INTERVAL_SECONDS", "900")))
    finally:
        if health:
            health.shutdown()
        process.terminate()
        process.wait(timeout=15)


if __name__ == "__main__":
    main()
