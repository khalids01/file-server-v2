FROM elixir:1.20.5-otp-29 AS build
ENV MIX_ENV=prod ERL_FLAGS="+S 4:4"
WORKDIR /app

RUN mix local.hex --force && mix local.rebar --force

COPY mix.exs mix.lock ./
COPY config/config.exs config/prod.exs config/
RUN mix deps.get --only prod && mix deps.compile

COPY config config
COPY lib lib
COPY assets assets
COPY priv priv
COPY scripts scripts
RUN mix assets.setup && mix compile && mix assets.deploy

FROM elixir:1.20.5-otp-29-slim
ENV MIX_ENV=prod PHX_SERVER=true LOCAL_STORAGE_PATH=/data/files ERL_FLAGS="+S 2:2"
WORKDIR /app

RUN apt-get update && apt-get install -y --no-install-recommends python3 ca-certificates git curl \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 fileserver \
    && useradd --uid 10001 --gid fileserver --create-home fileserver \
    && install -d -m 0700 -o fileserver -g fileserver /data/files

COPY --from=build /root/.mix/archives /home/fileserver/.mix/archives
COPY --from=build --chown=fileserver:fileserver /app /app
USER fileserver

EXPOSE 4000
CMD ["mix", "phx.server"]
