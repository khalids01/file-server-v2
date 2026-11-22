defmodule App.Storage.Browser do
  @moduledoc "Owner-authorized local storage and full connected-bucket browsing."
  alias App.Applications.Application
  alias App.Storage.Connection

  def drives(actor) do
    with user when not is_nil(user) <- App.Accounts.active_user(actor) do
      apps = Application |> Ash.Query.sort(name: :asc) |> Ash.read!(actor: user)
      connections = Ash.read!(Connection, actor: user)

      local =
        Enum.map(
          apps,
          &%{
            id: "local-" <> &1.id,
            name: "Local disk",
            application_id: &1.id,
            application_name: &1.name,
            type: :local
          }
        )

      s3 =
        Enum.map(
          connections,
          &%{
            id: &1.id,
            name: &1.name,
            bucket: &1.bucket,
            endpoint: &1.endpoint,
            region: &1.region,
            server_managed?: Connection.server_managed?(&1),
            application_id: nil,
            application_name: "Reusable S3 connection",
            type: :s3
          }
        )

      {:ok, local ++ s3}
    else
      _ -> {:error, :forbidden}
    end
  rescue
    _ -> {:error, :unavailable}
  end

  def browse(actor, id, prefix \\ "", cursor \\ nil) do
    with {:ok, prefix} <- validate_prefix(prefix),
         {:ok, drives} <- drives(actor),
         %{} = drive <- Enum.find(drives, &(&1.id == id)) do
      object_prefix =
        if drive.type == :s3 and drive.server_managed?,
          do: actor.id <> "/" <> prefix,
          else: prefix

      result =
        case drive.type do
          :local ->
            local_page(actor.id, drive.application_id, prefix, cursor)

          :s3 ->
            with {:ok, %Connection{} = conn} <- Ash.get(Connection, drive.id, actor: actor) do
              App.Storage.ImageGroups.browse(
                &App.Storage.S3.list(conn, object_prefix, &1),
                cursor,
                {actor.id, drive.id, object_prefix}
              )
            end
        end

      case result do
        {:ok, page} ->
          {:ok, Map.merge(page, %{drive: drive, prefix: prefix, object_prefix: object_prefix})}

        {:error, reason}
        when reason in [:timeout, :connection, :provider, :forbidden, :not_found] ->
          {:error, reason}

        _ ->
          {:error, :unavailable}
      end
    else
      _ -> {:error, :unavailable}
    end
  rescue
    _ -> {:error, :unavailable}
  end

  def object_token(actor, connection_id, prefix, entry) do
    Phoenix.Token.sign(AppWeb.Endpoint, "bucket-object", %{
      user_id: actor.id,
      connection_id: connection_id,
      key: prefix <> entry.name,
      size: entry.size
    })
  end

  def download_object(actor, connection_id, token) do
    with user when not is_nil(user) <- App.Accounts.active_user(actor),
         {:ok, %{user_id: user_id, connection_id: ^connection_id, key: key, size: size}} <-
           Phoenix.Token.verify(AppWeb.Endpoint, "bucket-object", token, max_age: 600),
         true <-
           user_id == user.id and is_integer(size) and size >= 0 and
             size <= App.Storage.max_file_size(),
         {:ok, %Connection{} = connection} <- Ash.get(Connection, connection_id, actor: user),
         true <-
           not Connection.server_managed?(connection) or String.starts_with?(key, user.id <> "/") do
      path = Path.join(System.tmp_dir!(), "serve-bucket-" <> Ecto.UUID.generate())

      try do
        case App.Storage.S3.download(connection, key, path, size) do
          :ok ->
            {:ok, %{path: path, filename: Path.basename(key), size: size}}

          _ ->
            File.rm(path)
            {:error, :unavailable}
        end
      rescue
        _ ->
          File.rm(path)
          {:error, :unavailable}
      end
    else
      _ -> {:error, :unavailable}
    end
  rescue
    _ -> {:error, :unavailable}
  end

  defp validate_prefix(""), do: {:ok, ""}

  defp validate_prefix(prefix) when is_binary(prefix) and byte_size(prefix) <= 1024 do
    parts = String.split(prefix, "/", trim: true)

    if String.ends_with?(prefix, "/") and not String.starts_with?(prefix, "/") and
         Enum.all?(parts, &safe_segment?/1) and Enum.join(parts, "/") <> "/" == prefix,
       do: {:ok, prefix},
       else: {:error, :invalid}
  end

  defp validate_prefix(_), do: {:error, :invalid}

  defp safe_segment?(s),
    do:
      s not in ["", ".", ".."] and not String.contains?(s, ["/", "\\", <<0>>]) and
        not Regex.match?(~r/[\x00-\x1f\x7f]/u, s)

  defp local_page(user_id, app_id, prefix, cursor) do
    root = Elixir.Application.fetch_env!(:app, :local_storage_path) |> Path.expand()
    # Every ancestor is checked without following symlinks. No user path is joined
    # until its individual segments have passed validation.
    parts = [user_id, app_id] ++ String.split(prefix, "/", trim: true)

    with {:ok, offset} <- offset(cursor),
         {:ok, directory} <- directory(root, parts),
         {:ok, names} <- File.ls(directory) do
      names = Enum.sort(names)
      slice = names |> Enum.drop(offset) |> Enum.take(100)

      entries =
        Enum.flat_map(slice, fn name ->
          if safe_segment?(name) do
            case File.lstat(Path.join(directory, name)) do
              {:ok, %{type: :regular, size: size}} -> [%{name: name, size: size, type: :file}]
              {:ok, %{type: :directory}} -> [%{name: name <> "/", size: 0, type: :folder}]
              _ -> []
            end
          else
            []
          end
        end)

      {:ok,
       %{
         entries: entries,
         next_cursor: if(length(names) > offset + 100, do: to_string(offset + 100))
       }}
    else
      {:error, :enoent} when prefix == "" -> {:ok, %{entries: [], next_cursor: nil}}
      _ -> {:error, :unavailable}
    end
  end

  defp directory(path, parts) do
    case File.lstat(path) do
      {:ok, %{type: :directory}} ->
        case parts do
          [] -> {:ok, path}
          [part | rest] -> directory(Path.join(path, part), rest)
        end

      {:error, :enoent} ->
        {:error, :enoent}

      _ ->
        {:error, :unavailable}
    end
  end

  defp offset(nil), do: {:ok, 0}
  defp offset(""), do: {:ok, 0}

  defp offset(value) when is_binary(value) and byte_size(value) <= 7 do
    case Integer.parse(value) do
      {n, ""} when n >= 0 and n <= 1_000_000 -> {:ok, n}
      _ -> {:error, :invalid}
    end
  end

  defp offset(_), do: {:error, :invalid}
end
