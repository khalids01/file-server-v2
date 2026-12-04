defmodule App.RuntimeEnvTest do
  use ExUnit.Case, async: true

  setup do
    root = Path.join(System.tmp_dir!(), "v2-env-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(root, "config"))
    runtime = Path.join(root, "config/runtime.exs")
    File.cp!(Path.expand("../../config/runtime.exs", __DIR__), runtime)
    on_exit(fn -> File.rm_rf!(root) end)
    %{root: root, runtime: runtime}
  end

  defp read_runtime(c, env, assertion, overrides \\ []) do
    # Evaluate the real runtime config in a fresh VM, with only a fixture .env.
    # No application/Repo is started and no real development file is read.
    paths = [:dotenvy, :app] |> Enum.flat_map(&["-pa", Application.app_dir(&1, "ebin")])

    script =
      "config = Config.Reader.read!(#{inspect(c.runtime)}, env: #{inspect(env)}); " <> assertion

    vars =
      ~w(DATABASE_URL DB_USER DB_PASSWORD DB_HOST DB_PORT DB_NAME EMAIL EMAIL_PASSWORD EMAIL_FROM EMAIL_FROM_ADDRESS SMTP_HOST SMTP_PORT CLOAK_KEY STORAGE_ENCRYPTION_KEY PORT PHX_SERVER)

    clean = Enum.map(vars, &{&1, nil})

    System.cmd(System.find_executable("elixir"), paths ++ ["-e", script],
      env: Map.merge(Map.new(clean), Map.new(overrides)) |> Map.to_list(),
      stderr_to_stdout: true,
      cd: "/"
    )
  end

  test "normal development runtime loads quoted DB credentials before configuring Repo", c do
    File.write!(Path.join(c.root, ".env"), """
    DB_USER=fixture_user
    DB_PASSWORD='fixture $password # with spaces'
    DB_HOST=fixture.invalid
    DB_PORT=6543
    DB_NAME=fixture_db
    """)

    {output, status} =
      read_runtime(c, :dev, """
      repo = config[:app][App.Repo]
      true = repo[:username] == "fixture_user"
      true = repo[:password] == "fixture $password # with spaces"
      true = repo[:hostname] == "fixture.invalid"
      true = repo[:port] == 6543
      true = repo[:database] == "fixture_db"
      true = System.get_env("DB_USER") == "fixture_user"
      IO.puts("PASS")
      """)

    assert status == 0, output
    assert output =~ "PASS"
  end

  test "DATABASE_URL is loaded and explicit shell values retain precedence", c do
    File.write!(
      Path.join(c.root, ".env"),
      "DATABASE_URL=postgresql://fixture:fixture@localhost:1/from_file\nDB_USER=from_file\n"
    )

    {output, status} =
      read_runtime(
        c,
        :dev,
        """
        true = config[:app][App.Repo][:url] == "postgresql://fixture:fixture@localhost:1/from_file"
        true = config[:app][App.Repo][:username] == "shell_fixture"
        IO.puts("PASS")
        """,
        [{"DB_USER", "shell_fixture"}]
      )

    assert status == 0, output
    assert output =~ "PASS"
  end

  test "test runtime never parses the development env file", c do
    File.write!(Path.join(c.root, ".env"), "INVALID ENV CONTENT $(never-execute)\n")

    {output, status} =
      read_runtime(c, :test, "true = is_nil(System.get_env(\"DB_USER\")); IO.puts(\"PASS\")")

    assert status == 0, output
    assert output =~ "PASS"
  end

  test "missing or invalid dotenv fails clearly without exposing its contents", c do
    for content <- [
          nil,
          "DB_PASSWORD='fixture-secret-that-must-not-leak\n",
          "DB_PASSWORD=$(echo fixture-secret-that-must-not-leak)\n"
        ] do
      path = Path.join(c.root, ".env")
      if content, do: File.write!(path, content), else: File.rm(path)
      {output, status} = read_runtime(c, :dev, "IO.puts(\"UNREACHABLE\")")
      assert status != 0
      assert output =~ "Unable to load v2/.env"
      refute output =~ "fixture-secret-that-must-not-leak"
      refute output =~ "UNREACHABLE"
    end
  end
end
