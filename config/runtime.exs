import Config

# Only development reads this project's .env. All Mix tasks that load app.config
# (including Phoenix and Ecto tasks) get it before any runtime settings are read.
if config_env() == :dev do
  env_file = Path.expand("../.env", __DIR__)

  case Dotenvy.source([System.get_env(), env_file, System.get_env()],
         require_files: true,
         sys_cmd_fn: fn _, _, _ -> {"", 1} end
       ) do
    {:ok, environment} ->
      System.put_env(environment)

    {:error, _} ->
      raise "Unable to load v2/.env. Check that it exists and uses valid dotenv syntax."
  end
end

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/app start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :app, AppWeb.Endpoint, server: true
end

config :app, AppWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# Use a persistent, private 32-byte key in production. The fallback is local-only.
email_settings =
  if config_env() == :test do
    %{sender: {"File Server", "noreply@example.test"}, smtp: nil}
  else
    App.MailerConfig.build(
      Map.take(
        System.get_env(),
        ~w(EMAIL EMAIL_PASSWORD EMAIL_FROM EMAIL_FROM_ADDRESS SMTP_HOST SMTP_PORT)
      )
    )
  end

config :app, :mail_sender, email_settings.sender
if email_settings.smtp, do: config(:app, App.Mailer, email_settings.smtp)

if config_env() == :prod and is_nil(email_settings.smtp),
  do: raise("SMTP requires EMAIL and EMAIL_PASSWORD in production")

environment = config_env()

vault_key =
  case System.get_env("CLOAK_KEY")
       |> then(fn v ->
         if v in [nil, ""], do: System.get_env("STORAGE_ENCRYPTION_KEY"), else: v
       end) do
    value when value in [nil, ""] and environment != :prod ->
      :crypto.hash(:sha256, "app-v2-local-vault-key")

    value when value in [nil, ""] ->
      raise "Set STORAGE_ENCRYPTION_KEY or CLOAK_KEY (base64-encoded 32 bytes)"

    encoded ->
      Base.decode64!(encoded)
  end

if byte_size(vault_key) != 32, do: raise("CLOAK_KEY must decode to exactly 32 bytes")

config :app, App.Vault, key: vault_key

if config_env() == :dev do
  config :app, App.Repo,
    username: System.get_env("DB_USER", "postgres"),
    password: System.get_env("DB_PASSWORD", "postgres"),
    hostname: System.get_env("DB_HOST", "localhost"),
    port: String.to_integer(System.get_env("DB_PORT", "5432")),
    database: System.get_env("DB_NAME", "file_server_v2")

  # A database URL takes precedence over individual DB_* settings.
  if database_url = System.get_env("DATABASE_URL") do
    config :app, App.Repo, url: database_url
  end

  # Reload browser tabs when matching files change.
  config :app, AppWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Gettext translations
        ~r"priv/gettext/.*\.po$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/app_web/router\.ex$"E,
        ~r"lib/app_web/(features|components|api|errors)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :app, App.Repo,
    # ssl: true,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  bind_ip =
    case :inet.parse_address(String.to_charlist(System.get_env("PHX_BIND_IP", "::"))) do
      {:ok, address} -> address
      {:error, _} -> raise "PHX_BIND_IP must be an IPv4 or IPv6 address"
    end

  config :app, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :app,
         :trusted_proxy_networks,
         AppWeb.TrustedProxy.parse_networks(System.get_env("TRUSTED_PROXY_CIDRS", ""))

  config :app, AppWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      ip: bind_ip
    ],
    secret_key_base: secret_key_base

  config :ash,
    keyset_signing_secret:
      :crypto.mac(
        :hmac,
        :sha256,
        System.get_env("SECRET_KEY_BASE") ||
          raise("environment variable SECRET_KEY_BASE is missing"),
        "ash keyset signing"
      )

  config :app,
    token_signing_secret:
      System.get_env("TOKEN_SIGNING_SECRET") ||
        raise("Missing environment variable `TOKEN_SIGNING_SECRET`!")

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :app, AppWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://plug.hexdocs.pm/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :app, AppWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # SMTP is configured above for both development and production.
end

# Local paths and custom S3 hosts are operator configuration, never browser-provided paths.
config :app,
  local_storage_path: Path.expand(System.get_env("LOCAL_STORAGE_PATH", "storage")),
  verify_local_storage_at_startup: environment == :prod,
  trash_retention_days:
    (case Integer.parse(System.get_env("TRASH_RETENTION_DAYS", "30")) do
       {n, ""} when n in 1..365 -> n
       _ -> raise "TRASH_RETENTION_DAYS must be an integer from 1 to 365"
     end),
  max_file_size:
    (case Integer.parse(System.get_env("MAX_FILE_SIZE_MB", "50")) do
       {n, ""} when n in 1..1024 -> n * 1024 * 1024
       _ -> raise "MAX_FILE_SIZE_MB must be an integer from 1 to 1024"
     end),
  storage_quota_bytes:
    (case Integer.parse(System.get_env("STORAGE_QUOTA_GB", "5")) do
       {n, ""} when n in 1..1024 -> n * 1024 * 1024 * 1024
       _ -> raise "STORAGE_QUOTA_GB must be an integer from 1 to 1024"
     end),
  image_processing_timeout_ms:
    (case Integer.parse(System.get_env("IMAGE_PROCESSING_TIMEOUT_MS", "10000")) do
       {n, ""} when n >= 1_000 and n <= 120_000 -> n
       _ -> 10_000
     end),
  image_max_input_pixels:
    (case Integer.parse(System.get_env("IMAGE_MAX_INPUT_PIXELS", "40000000")) do
       {n, ""} when n >= 1_000_000 and n <= 200_000_000 -> n
       _ -> 40_000_000
     end),
  image_max_output_bytes:
    (case Integer.parse(System.get_env("IMAGE_MAX_OUTPUT_BYTES", "5242880")) do
       {n, ""} when n >= 102_400 and n <= 52_428_800 -> n
       _ -> 5 * 1024 * 1024
     end),
  s3_allowed_hosts:
    System.get_env("S3_ALLOWED_HOSTS", "")
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)

# Opt-in outside development. The metrics listener always binds to IPv4 loopback.
if config_env() != :test do
  config :app, App.Monitoring.Exporter,
    enabled:
      System.get_env("METRICS_ENABLED", if(config_env() == :dev, do: "true", else: "false")) ==
        "true",
    port: String.to_integer(System.get_env("METRICS_PORT", "9568"))
end
