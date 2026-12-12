defmodule App.Monitoring.Exporter do
  @moduledoc "Small Prometheus reporter served on a separate loopback-only listener."
  import Telemetry.Metrics

  def children do
    options = Application.get_env(:app, __MODULE__, [])

    if Keyword.get(options, :enabled, false) and Phoenix.Endpoint.server?(:app, AppWeb.Endpoint) do
      [
        {TelemetryMetricsPrometheus.Core,
         name: :file_server_metrics, metrics: metrics(), start_async: false},
        Supervisor.child_spec(
          {Bandit,
           plug: AppWeb.MetricsPlug, ip: {127, 0, 0, 1}, port: Keyword.get(options, :port, 9568)},
          id: :file_server_metrics_http
        )
      ]
    else
      []
    end
  end

  def metrics do
    [
      counter("file.server.http.requests.total",
        event_name: [:app, :http, :stop],
        measurement: :count,
        tags: [:route, :status_class],
        keep: &user_request?/1
      ),
      distribution("file.server.http.duration.seconds",
        event_name: [:app, :http, :stop],
        measurement: :duration,
        unit: {:native, :second},
        keep: &user_request?/1,
        reporter_options: [
          buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5, 10, 30, 60]
        ]
      ),
      counter("file.server.http.exceptions.total",
        event_name: [:app, :http, :exception],
        measurement: :count,
        tags: [:route],
        keep: &user_request?/1
      ),
      counter("file.server.image.failures.total",
        event_name: [:app, :image, :state],
        measurement: :count,
        tags: [:reason],
        keep: &(&1.state == "failed")
      )
    ]
  end

  defp user_request?(%{route: route}) do
    not (route == "/metrics" or String.starts_with?(route, "/dev") or
           String.starts_with?(route, "/health"))
  end
end
