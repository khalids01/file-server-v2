defmodule App.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    if Application.get_env(:app, :verify_local_storage_at_startup, false) do
      App.Storage.Local.prepare_root!()
    end

    children =
      [
        AppWeb.Telemetry
      ] ++
        App.Monitoring.Exporter.children() ++
        [
          App.Repo,
          {DNSCluster, query: Application.get_env(:app, :dns_cluster_query) || :ignore},
          {Phoenix.PubSub, name: App.PubSub},
          {Oban, Application.fetch_env!(:app, Oban)},
          # Start a worker by calling: App.Worker.start_link(arg)
          # {App.Worker, arg},
          # Start to serve requests, typically the last entry
          AppWeb.Endpoint,
          {AshAuthentication.Supervisor, [otp_app: :app]}
        ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: App.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    AppWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
