defmodule AppWeb.Telemetry do
  use Supervisor
  import Telemetry.Metrics

  def start_link(arg) do
    Supervisor.start_link(__MODULE__, arg, name: __MODULE__)
  end

  @impl true
  def init(_arg) do
    :ok = App.Monitoring.attach()

    children = [
      # Telemetry poller will execute the given period measurements
      # every 30_000ms. Learn more here: https://telemetry-metrics.hexdocs.pm
      {:telemetry_poller, measurements: periodic_measurements(), period: 30_000}
      # Add reporters as children of your supervision tree.
      # {Telemetry.Metrics.ConsoleReporter, metrics: metrics()}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end

  def metrics do
    production_metrics() ++
      [
        # Phoenix Metrics
        summary("phoenix.endpoint.start.system_time",
          unit: {:native, :millisecond}
        ),
        summary("phoenix.endpoint.stop.duration",
          unit: {:native, :millisecond}
        ),
        summary("phoenix.router_dispatch.start.system_time",
          tags: [:route],
          unit: {:native, :millisecond}
        ),
        summary("phoenix.router_dispatch.exception.duration",
          tags: [:route],
          unit: {:native, :millisecond}
        ),
        summary("phoenix.router_dispatch.stop.duration",
          tags: [:route],
          unit: {:native, :millisecond}
        ),
        summary("phoenix.socket_connected.duration",
          unit: {:native, :millisecond}
        ),
        sum("phoenix.socket_drain.count"),
        summary("phoenix.channel_joined.duration",
          unit: {:native, :millisecond}
        ),
        summary("phoenix.channel_handled_in.duration",
          tags: [:event],
          unit: {:native, :millisecond}
        ),

        # Database Metrics
        summary("app.repo.query.total_time",
          unit: {:native, :millisecond},
          description: "The sum of the other measurements"
        ),
        summary("app.repo.query.decode_time",
          unit: {:native, :millisecond},
          description: "The time spent decoding the data received from the database"
        ),
        summary("app.repo.query.query_time",
          unit: {:native, :millisecond},
          description: "The time spent executing the query"
        ),
        summary("app.repo.query.queue_time",
          unit: {:native, :millisecond},
          description: "The time spent waiting for a database connection"
        ),
        summary("app.repo.query.idle_time",
          unit: {:native, :millisecond},
          description:
            "The time the connection spent waiting before being checked out for the query"
        ),

        # VM Metrics
        summary("vm.memory.total", unit: {:byte, :kilobyte}),
        summary("vm.total_run_queue_lengths.total"),
        summary("vm.total_run_queue_lengths.cpu"),
        summary("vm.total_run_queue_lengths.io")
      ]
  end

  defp production_metrics do
    buckets = [1, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10_000, 30_000, 60_000]

    [
      counter("app.http.stop.count", tags: [:route, :method, :status_class]),
      distribution("app.http.stop.duration",
        unit: {:native, :millisecond},
        tags: [:route, :method],
        reporter_options: [buckets: buckets]
      ),
      counter("app.http.exception.count", tags: [:route, :method]),
      counter("app.operation.stop.count", tags: [:operation, :outcome, :reason]),
      distribution("app.operation.stop.duration",
        unit: {:native, :millisecond},
        tags: [:operation, :outcome],
        reporter_options: [buckets: buckets]
      ),
      sum("app.operation.stop.bytes", tags: [:operation], unit: :byte),
      counter("app.database.query.count", tags: [:outcome]),
      distribution("app.database.query.duration",
        unit: {:native, :millisecond},
        tags: [:outcome],
        reporter_options: [buckets: buckets]
      ),
      distribution("app.database.query.queue_time",
        unit: {:native, :millisecond},
        reporter_options: [buckets: buckets]
      ),
      counter("app.image.state.count", tags: [:state, :reason]),
      counter("app.job.stop.count", tags: [:queue, :outcome, :state]),
      distribution("app.job.stop.duration",
        unit: {:native, :millisecond},
        tags: [:queue, :outcome],
        reporter_options: [buckets: buckets]
      ),
      distribution("app.job.stop.queue_time",
        unit: {:native, :millisecond},
        tags: [:queue],
        reporter_options: [buckets: buckets]
      ),
      last_value("app.queue.sample.jobs", tags: [:queue, :state]),
      last_value("app.queue.sample.oldest_seconds", tags: [:queue, :state]),
      last_value("app.queue.collection.available")
    ]
  end

  defp periodic_measurements do
    if Application.get_env(:app, :monitor_queue_polling, true),
      do: [{App.Monitoring, :poll_queues, []}],
      else: []
  end
end
