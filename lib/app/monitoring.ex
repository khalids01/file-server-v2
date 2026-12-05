defmodule App.Monitoring do
  @moduledoc "Bounded, payload-free telemetry for storage and background work. No exporter or history store."

  @events [
    [:phoenix, :endpoint, :stop],
    [:phoenix, :router_dispatch, :exception],
    [:oban, :job, :stop],
    [:oban, :job, :exception],
    [:app, :repo, :query]
  ]
  @reasons ~w(quota_exceeded image_optimizer_busy image_optimization_failed unavailable timeout connection provider forbidden not_found output_too_large invalid_image source_unavailable variant_store_failed variant_failed update_failed image_too_large unsupported animation_not_supported)a
  @queues ~w(image_processing storage_cleanup)
  @states ~w(available scheduled executing retryable discarded)

  def attach do
    case :telemetry.attach_many(__MODULE__, @events, &__MODULE__.handle_event/4, nil) do
      :ok -> :ok
      {:error, :already_exists} -> :ok
    end
  end

  def measure(operation, fun) do
    started = System.monotonic_time()

    try do
      result = fun.()
      {outcome, reason} = outcome(result)
      emit(operation, started, outcome, reason, bytes(result))
      result
    catch
      kind, reason ->
        emit(operation, started, :exception, :exception, 0)
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp emit(operation, started, outcome, reason, bytes) do
    :telemetry.execute(
      [:app, :operation, :stop],
      %{duration: System.monotonic_time() - started, count: 1, bytes: bytes},
      %{operation: operation, outcome: outcome, reason: reason}
    )
  end

  # Reasons are a fixed vocabulary, never provider bodies, exception messages or identifiers.
  def safe_reason(reason) when reason in @reasons, do: reason

  def safe_reason(reason) when is_binary(reason) do
    Enum.find(@reasons, :other, &(Atom.to_string(&1) == reason))
  end

  def safe_reason(_), do: :other

  defp outcome({:error, reason}), do: {:error, safe_reason(reason)}
  defp outcome({:skip, reason}), do: {:skipped, safe_reason(reason)}
  defp outcome(:aborted), do: {:error, :image_optimizer_busy}
  defp outcome(_), do: {:ok, :none}

  defp bytes({:ok, %{size: size}}) when is_integer(size), do: size

  defp bytes({:ok, %{path: path}}) do
    case File.stat(path) do
      {:ok, %{size: size}} -> size
      _ -> 0
    end
  end

  defp bytes(_), do: 0

  # Measure the provider exchange (including bounded Req retries), before callers sanitize errors.
  def s3_request(options, operation) do
    started = System.monotonic_time()

    try do
      result = Req.request(options)
      {outcome, reason} = s3_outcome(result)
      emit(operation, started, outcome, reason, 0)
      result
    catch
      kind, reason ->
        emit(operation, started, :exception, :exception, 0)
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end

  defp s3_outcome({:ok, %{private: %{oversize: true}}}), do: {:error, :output_too_large}
  defp s3_outcome({:ok, %{status: status}}) when status in 200..299, do: {:ok, :none}
  defp s3_outcome({:ok, %{status: status}}) when status in [408, 504], do: {:error, :timeout}
  defp s3_outcome({:ok, %{status: status}}) when status in [401, 403], do: {:error, :forbidden}
  defp s3_outcome({:ok, %{status: 404}}), do: {:error, :not_found}
  defp s3_outcome({:ok, _}), do: {:error, :provider}
  defp s3_outcome({:error, %Req.TransportError{reason: :timeout}}), do: {:error, :timeout}
  defp s3_outcome({:error, %Req.TransportError{}}), do: {:error, :connection}
  defp s3_outcome(_), do: {:error, :other}

  def handle_event([:phoenix, :endpoint, :stop], measurements, %{conn: conn}, _) do
    route = route(conn)
    status = conn.status || 500

    :telemetry.execute(
      [:app, :http, :stop],
      %{duration: measurements.duration, count: 1},
      %{route: route, method: method(conn.method), status_class: div(status, 100)}
    )
  end

  def handle_event([:phoenix, :router_dispatch, :exception], measurements, %{conn: conn}, _) do
    :telemetry.execute(
      [:app, :http, :exception],
      %{duration: measurements.duration, count: 1},
      %{route: route(conn), method: method(conn.method)}
    )
  end

  def handle_event([:app, :repo, :query], measurements, metadata, _) do
    outcome = if match?({:error, _}, metadata[:result]), do: :error, else: :ok

    :telemetry.execute(
      [:app, :database, :query],
      %{count: 1, duration: measurements.total_time, queue_time: measurements[:queue_time] || 0},
      %{outcome: outcome}
    )
  end

  def handle_event([:oban, :job, event], measurements, metadata, _) do
    state =
      if metadata[:state] in [:success, :failure, :cancelled, :discard, :snoozed],
        do: metadata.state,
        else: :other

    :telemetry.execute(
      [:app, :job, :stop],
      %{duration: measurements.duration, queue_time: measurements[:queue_time] || 0, count: 1},
      %{
        queue: queue(metadata.job.queue),
        outcome: if(event == :exception, do: :error, else: :ok),
        state: state
      }
    )
  end

  defp route(conn) do
    case Phoenix.Router.route_info(AppWeb.Router, conn.method, conn.request_path, conn.host) do
      %{route: route} -> route
      _ -> "unmatched"
    end
  end

  defp method(method) when method in ~w(GET POST PUT PATCH DELETE HEAD OPTIONS), do: method
  defp method(_), do: "OTHER"
  defp queue(queue) when queue in @queues, do: queue
  defp queue(_), do: "other"

  def image_state(state, reason) do
    :telemetry.execute([:app, :image, :state], %{count: 1}, %{
      state: state,
      reason: if(is_nil(reason), do: :none, else: safe_reason(reason))
    })
  end

  @doc "One bounded aggregate query per node every 30s; no per-file or per-application scans."
  def poll_queues(query \\ &App.Repo.query/3) do
    result =
      query.(
        """
        SELECT queue, state, count(*),
          coalesce(max(EXTRACT(EPOCH FROM (now() - scheduled_at))) FILTER
            (WHERE state IN ('available','scheduled','retryable') AND scheduled_at <= now()), 0)
        FROM oban_jobs
        WHERE queue IN ('image_processing','storage_cleanup')
          AND state IN ('available','scheduled','executing','retryable','discarded')
        GROUP BY queue, state
        """,
        [],
        timeout: 1_000,
        pool_timeout: 250
      )

    case result do
      {:ok, %{rows: rows}} ->
        values =
          Map.new(rows, fn [queue, state, count, age] ->
            {{queue, state}, {count, Decimal.to_float(age)}}
          end)

        for queue <- @queues, state <- @states do
          {count, age} = Map.get(values, {queue, state}, {0, 0})

          :telemetry.execute(
            [:app, :queue, :sample],
            %{jobs: count, oldest_seconds: max(age, 0)},
            %{queue: queue, state: state}
          )
        end

        collection(1)

      _ ->
        collection(0)
    end
  rescue
    _ -> collection(0)
  catch
    :exit, _ -> collection(0)
  end

  defp collection(available) do
    :telemetry.execute([:app, :queue, :collection], %{available: available}, %{})
  end
end
