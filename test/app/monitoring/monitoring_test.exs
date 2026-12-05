defmodule App.MonitoringTest do
  use AppWeb.ConnCase, async: false
  import App.AuthHelpers
  alias App.{Monitoring, Storage}

  @events [
    [:app, :operation, :stop],
    [:app, :http, :stop],
    [:app, :http, :exception],
    [:app, :job, :stop],
    [:app, :queue, :sample],
    [:app, :queue, :collection],
    [:app, :image, :state],
    [:app, :database, :query]
  ]

  def capture(event, measurements, metadata, pid),
    do: send(pid, {:metric, event, measurements, metadata})

  setup do
    id = {__MODULE__, make_ref()}
    :ok = :telemetry.attach_many(id, @events, &__MODULE__.capture/4, self())
    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  test "operation instrumentation preserves errors, raises and throws without exposing payloads" do
    assert {:error, "secret-token"} =
             Monitoring.measure(:upload, fn -> {:error, "secret-token"} end)

    assert_receive {:metric, [:app, :operation, :stop], %{bytes: 0, count: 1, duration: duration},
                    %{operation: :upload, outcome: :error, reason: :other}}

    assert duration >= 0

    assert_raise RuntimeError, "private exception", fn ->
      Monitoring.measure(:upload, fn -> raise "private exception" end)
    end

    assert_receive {:metric, [:app, :operation, :stop], _,
                    %{outcome: :exception, reason: :exception}}

    assert catch_throw(Monitoring.measure(:delete, fn -> throw(:private) end)) == :private

    assert_receive {:metric, [:app, :operation, :stop], _,
                    %{outcome: :exception, reason: :exception}}

    assert {:error, :image_optimizer_busy} =
             Monitoring.measure(:upload, fn -> {:error, :image_optimizer_busy} end)

    assert_receive {:metric, [:app, :operation, :stop], _, %{reason: :image_optimizer_busy}}
  end

  test "real local lifecycle measures stored bytes, errors and database queries" do
    root = Path.join(System.tmp_dir!(), "monitor-#{Ecto.UUID.generate()}")
    old = Application.get_env(:app, :local_storage_path)
    Application.put_env(:app, :local_storage_path, root)
    File.mkdir_p!(root)
    source = Path.join(root, "private-source")
    File.write!(source, "test bytes")

    on_exit(fn ->
      Application.put_env(:app, :local_storage_path, old)
      File.rm_rf!(root)
    end)

    owner = user("monitor-#{Ecto.UUID.generate()}@example.com")

    app =
      Ash.create!(App.Applications.Application, %{name: "Monitor", slug: "monitor"}, actor: owner)

    assert {:ok, file} = Storage.upload(owner, app.id, source, "private-name.txt", "text/plain")

    assert_receive {:metric, [:app, :operation, :stop], %{bytes: 10},
                    %{operation: :upload, outcome: :ok} = metadata}

    assert Map.keys(metadata) |> Enum.sort() == [:operation, :outcome, :reason]
    assert {:ok, _} = Storage.download(owner, file.id)

    assert_receive {:metric, [:app, :operation, :stop], %{bytes: 10},
                    %{operation: :download, outcome: :ok}}

    assert {:error, _} = Storage.download(owner, Ecto.UUID.generate())

    assert_receive {:metric, [:app, :operation, :stop], %{bytes: 0},
                    %{operation: :download, outcome: :error}}

    {:ok, broken} = Storage.upload(owner, app.id, source, "broken.png", "image/png")
    assert :ok = Storage.process_image(broken.id)

    assert_receive {:metric, [:app, :image, :state], %{count: 1},
                    %{state: "failed", reason: :invalid_image}}

    assert :ok = Storage.delete(owner, file.id)
    assert_receive {:metric, [:app, :operation, :stop], _, %{operation: :delete, outcome: :ok}}
    assert_receive {:metric, [:app, :database, :query], %{count: 1}, %{outcome: :ok}}
    assert {:error, _} = App.Repo.query("SELECT missing_column_for_monitoring")
    assert_receive {:metric, [:app, :database, :query], _, %{outcome: :error}}
  end

  test "HTTP measurements use route templates and count unauthorized API responses", %{conn: conn} do
    id = Ecto.UUID.generate()
    response = conn |> get("/api/v2/files/#{id}?private=secret")
    assert response.status == 401

    assert_receive {:metric, [:app, :http, :stop], %{count: 1},
                    %{route: "/api/v2/files/:id", method: "GET", status_class: 4} = metadata}

    assert Map.keys(metadata) |> Enum.sort() == [:method, :route, :status_class]

    Monitoring.handle_event(
      [:phoenix, :router_dispatch, :exception],
      %{duration: 123},
      %{conn: build_conn(:get, "/api/v2/files/#{id}"), reason: "private exception"},
      nil
    )

    assert_receive {:metric, [:app, :http, :exception], %{count: 1, duration: 123},
                    %{route: "/api/v2/files/:id", method: "GET"}}
  end

  test "provider failures and timeouts preserve results but redact the provider payload" do
    opts = [
      url: "https://example.test/private-key",
      plug: {Req.Test, :monitor_provider},
      retry: false
    ]

    Req.Test.stub(:monitor_provider, fn conn ->
      Plug.Conn.send_resp(conn, 503, "secret-provider-body")
    end)

    assert {:ok, %{status: 503, body: "secret-provider-body"}} =
             Monitoring.s3_request(opts, :s3_list)

    assert_receive {:metric, [:app, :operation, :stop], _,
                    %{operation: :s3_list, outcome: :error, reason: :provider} = metadata}

    assert Map.keys(metadata) |> Enum.sort() == [:operation, :outcome, :reason]
    Req.Test.stub(:monitor_provider, fn conn -> Req.Test.transport_error(conn, :timeout) end)
    assert {:error, %Req.TransportError{reason: :timeout}} = Monitoring.s3_request(opts, :s3_get)

    assert_receive {:metric, [:app, :operation, :stop], _,
                    %{operation: :s3_get, reason: :timeout}}
  end

  test "queue sampling emits zeros, counts runnable work and ignores future schedules for oldest age" do
    App.Repo.delete_all(Oban.Job)

    App.Repo.query!("""
    INSERT INTO oban_jobs (state, queue, worker, args, scheduled_at)
    VALUES ('available', 'image_processing', 'Fixture', '{}', now()-interval '2 minutes'),
           ('retryable', 'image_processing', 'Fixture', '{}', now()-interval '1 minute'),
           ('scheduled', 'image_processing', 'Fixture', '{}', now()+interval '1 hour'),
           ('discarded', 'storage_cleanup', 'Fixture', '{}', now())
    """)

    Monitoring.poll_queues()

    assert_receive {:metric, [:app, :queue, :sample], %{jobs: 1, oldest_seconds: oldest},
                    %{queue: "image_processing", state: "available"}}

    assert oldest >= 119

    assert_receive {:metric, [:app, :queue, :sample], %{jobs: 1, oldest_seconds: +0.0},
                    %{queue: "image_processing", state: "scheduled"}}

    assert_receive {:metric, [:app, :queue, :sample], %{jobs: 0},
                    %{queue: "storage_cleanup", state: "available"}}

    assert_receive {:metric, [:app, :queue, :sample], %{jobs: 1},
                    %{queue: "storage_cleanup", state: "discarded"}}

    assert_receive {:metric, [:app, :queue, :collection], %{available: 1}, %{}}
    App.Repo.delete_all(Oban.Job)
    Monitoring.poll_queues()

    assert_receive {:metric, [:app, :queue, :sample], %{jobs: 0, oldest_seconds: 0},
                    %{queue: "image_processing", state: "available"}}

    Monitoring.poll_queues(fn _, [], _ -> {:error, :unavailable} end)
    assert_receive {:metric, [:app, :queue, :collection], %{available: 0}, %{}}
    Monitoring.poll_queues(fn _, [], _ -> exit(:database_unavailable) end)
    assert_receive {:metric, [:app, :queue, :collection], %{available: 0}, %{}}
  end

  test "job and image failures are distinguishable from successful bookkeeping" do
    Monitoring.handle_event(
      [:oban, :job, :exception],
      %{duration: 100, queue_time: 50},
      %{
        job: %Oban.Job{queue: "image_processing", args: %{"secret" => "private"}},
        state: :discard,
        reason: "secret"
      },
      nil
    )

    assert_receive {:metric, [:app, :job, :stop], %{count: 1, duration: 100, queue_time: 50},
                    %{queue: "image_processing", outcome: :error, state: :discard} = metadata}

    assert Map.keys(metadata) |> Enum.sort() == [:outcome, :queue, :state]
    Monitoring.image_state("failed", "invalid_image")

    assert_receive {:metric, [:app, :image, :state], %{count: 1},
                    %{state: "failed", reason: :invalid_image}}
  end

  test "histograms, counters and gauges are declared for future reporters" do
    metrics = AppWeb.Telemetry.metrics()

    assert Enum.any?(
             metrics,
             &match?(%Telemetry.Metrics.Distribution{name: [:app, :http, :stop, :duration]}, &1)
           )

    assert Enum.any?(
             metrics,
             &match?(
               %Telemetry.Metrics.LastValue{name: [:app, :queue, :sample, :oldest_seconds]},
               &1
             )
           )

    Monitoring.handle_event(
      [:app, :repo, :query],
      %{total_time: 10},
      %{result: {:ok, :ignored}},
      nil
    )

    assert_receive {:metric, [:app, :database, :query], %{queue_time: 0, duration: 10},
                    %{outcome: :ok}}

    assert :ok = Monitoring.attach()
  end
end
