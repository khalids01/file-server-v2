FROM postgres:18-bookworm
ARG DOLTGRES_VERSION=1.5.6
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl git openssh-client age python3 restic \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL "https://github.com/dolthub/doltgresql/releases/download/v${DOLTGRES_VERSION}/doltgresql-linux-amd64.tar.gz" -o /tmp/doltgres.tar.gz \
    && echo '9f0ac4b79a8dd7716a4061ec320474e6edbbac37a7a7a61bfaf58bde9bfac241  /tmp/doltgres.tar.gz' | sha256sum -c - \
    && tar -xzf /tmp/doltgres.tar.gz -C /tmp \
    && install -m 0755 /tmp/doltgresql-linux-amd64/bin/doltgres /usr/local/bin/doltgres
COPY backup/backup.py /usr/local/bin/database-backup.py
ENTRYPOINT ["python3", "/usr/local/bin/database-backup.py"]
