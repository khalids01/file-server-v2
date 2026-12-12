defmodule App.Monitoring.ExporterTest do
  use ExUnit.Case, async: false
  import Plug.Test
  alias App.Monitoring.Exporter

  setup do
    start_supervised!(
      {TelemetryMetricsPrometheus.Core,
       name: :monitoring_exporter_test, metrics: Exporter.metrics(), start_async: false}
    )

    :ok
  end

  defp scrape, do: TelemetryMetricsPrometheus.Core.scrape(:monitoring_exporter_test)

  defp request(route, status_class, ms) do
    :telemetry.execute(
      [:app, :http, :stop],
      %{count: 1, duration: System.convert_time_unit(ms, :millisecond, :native)},
      %{route: route, method: "GET", status_class: status_class}
    )
  end

  test "exports cumulative requests and seconds histograms while excluding monitoring traffic" do
    request("/api/v2/files/:id", 2, 250)
    request("/api/v2/files/:id", 5, 1500)
    request("/health/ready", 2, 10)
    request("/dev/dashboard/metrics", 2, 10)
    text = scrape()

    assert text =~
             ~s(file_server_http_requests_total{route="/api/v2/files/:id",status_class="2"} 1)

    assert text =~
             ~s(file_server_http_requests_total{route="/api/v2/files/:id",status_class="5"} 1)

    assert text =~ "file_server_http_duration_seconds_count 2"
    assert text =~ "file_server_http_duration_seconds_sum 1.75"
    refute text =~ "/health"
    refute text =~ "/dev"
    # Scraping doesn't consume/reset counters or histogram observations.
    assert scrape() =~ "file_server_http_duration_seconds_count 2"
  end

  test "separates server exceptions and failed images without exporting raw exception payloads" do
    :telemetry.execute([:app, :http, :exception], %{duration: 1, count: 1}, %{
      route: "/api/v2/files/:id",
      method: "GET",
      reason: "secret-body"
    })

    App.Monitoring.image_state("failed", "invalid_image")
    App.Monitoring.image_state("ready", nil)
    text = scrape()
    assert text =~ "file_server_http_exceptions_total"
    assert text =~ ~s(file_server_image_failures_total{reason="invalid_image"} 1)
    refute text =~ "secret-body"
    refute text =~ "ready"
  end

  test "only the dedicated loopback listener serves GET metrics" do
    opts = [reporter: :monitoring_exporter_test]
    response = conn(:get, "/metrics") |> AppWeb.MetricsPlug.call(opts)
    assert response.status == 200
    assert Plug.Conn.get_resp_header(response, "cache-control") == ["no-store"]

    assert Plug.Conn.get_resp_header(response, "content-type") == [
             "text/plain; version=0.0.4; charset=utf-8"
           ]

    assert conn(:post, "/metrics") |> AppWeb.MetricsPlug.call(opts) |> Map.get(:status) == 404
    assert conn(:get, "/anything") |> AppWeb.MetricsPlug.call(opts) |> Map.get(:status) == 404
    remote = %{conn(:get, "/metrics") | remote_ip: {192, 0, 2, 1}}
    assert AppWeb.MetricsPlug.call(remote, opts).status == 403

    assert conn(:get, "/metrics")
           |> AppWeb.MetricsPlug.call(reporter: :missing_reporter)
           |> Map.get(:status) == 503
  end

  test "test mode opens no listener; enabling cannot expose it beyond loopback" do
    assert Exporter.children() == []
    old = Application.get_env(:app, Exporter)

    on_exit(fn ->
      if old,
        do: Application.put_env(:app, Exporter, old),
        else: Application.delete_env(:app, Exporter)
    end)

    Application.put_env(:app, Exporter, enabled: true, port: 0)
    # Auxiliary Mix tasks must not contend with the running Phoenix metrics port.
    assert Exporter.children() == []
    endpoint = Application.fetch_env!(:app, AppWeb.Endpoint)
    on_exit(fn -> Application.put_env(:app, AppWeb.Endpoint, endpoint) end)
    Application.put_env(:app, AppWeb.Endpoint, Keyword.put(endpoint, :server, true))
    [_, child] = Exporter.children()
    {Bandit, :start_link, [options]} = child.start
    assert options[:ip] == {127, 0, 0, 1}
    assert options[:port] == 0
  end
end
