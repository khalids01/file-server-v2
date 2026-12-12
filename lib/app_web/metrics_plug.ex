defmodule AppWeb.MetricsPlug do
  @moduledoc false
  import Plug.Conn
  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, options) do
    case {conn.remote_ip, conn.method, conn.request_path} do
      {{127, _, _, _}, "GET", "/metrics"} ->
        scrape(conn, Keyword.get(options, :reporter, :file_server_metrics))

      {{127, _, _, _}, _, _} ->
        send_resp(conn, 404, "Not found")

      _ ->
        send_resp(conn, 403, "Local access only")
    end
  end

  defp scrape(conn, reporter) do
    text = TelemetryMetricsPrometheus.Core.scrape(reporter)

    conn
    |> put_resp_header("content-type", "text/plain; version=0.0.4; charset=utf-8")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(200, text)
  rescue
    _ -> send_resp(conn, 503, "Metrics unavailable")
  catch
    :exit, _ -> send_resp(conn, 503, "Metrics unavailable")
  end
end
