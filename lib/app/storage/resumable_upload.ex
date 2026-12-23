defmodule App.Storage.ResumableUpload do
  @moduledoc "Application-scoped staged uploads with bounded disk use and recoverable finalization."
  alias App.{Repo, Storage}
  alias App.Storage.FileLock
  @chunk_size 8 * 1024 * 1024
  @staging_limit 2 * 1024 * 1024 * 1024

  def chunk_size, do: @chunk_size

  def create(actor, app_id, attrs) do
    with {:ok, _} <- Ash.get(App.Applications.Application, app_id, actor: actor),
         %{"filename" => name, "size" => size} <- attrs,
         true <-
           is_binary(name) and byte_size(name) in 1..255 and is_integer(size) and size > 0 and
             size <= Storage.max_file_size(),
         type when is_binary(type) <- Map.get(attrs, "contentType", "application/octet-stream"),
         true <- byte_size(type) in 1..255,
         {:ok, tags} <- Storage.validate_tags(Map.get(attrs, "tags", [])) do
      id = Ecto.UUID.generate()
      path = path(id)
      File.mkdir_p!(Path.dirname(path))
      File.chmod!(Path.dirname(path), 0o700)
      File.write!(path, "", [:exclusive])
      File.chmod!(path, 0o600)

      result =
        Repo.transaction(fn ->
          Repo.query!("SELECT pg_advisory_xact_lock(14846812)", [])

          %{rows: [[total]]} =
            Repo.query!(
              "SELECT coalesce(sum(size),0)::bigint FROM resumable_uploads WHERE file_id IS NULL",
              []
            )

          if total + size > @staging_limit, do: Repo.rollback(:staging_full)

          Repo.query!(
            "INSERT INTO resumable_uploads (id, application_id, user_id, filename, content_type, size, tags, expires_at) VALUES ($1,$2,$3,$4,$5,$6,$7,now()+interval '24 hours')",
            [dump(id), dump(app_id), dump(actor.id), name, type, size, tags]
          )

          fetch(actor, app_id, id)
        end)

      case result do
        {:ok, {:ok, upload}} ->
          {:ok, upload}

        {:error, reason} ->
          File.rm(path)
          {:error, reason}
      end
    else
      _ -> {:error, :invalid_upload}
    end
  rescue
    _ -> {:error, :unavailable}
  end

  def fetch(actor, app_id, id) do
    with {:ok, _} <- Ash.get(App.Applications.Application, app_id, actor: actor),
         {:ok, id} <- Ecto.UUID.cast(id),
         %{rows: [[name, type, size, tags, file_id, expires]]} <-
           Repo.query!(
             "SELECT filename, content_type, size, tags, file_id, expires_at FROM resumable_uploads WHERE id=$1 AND application_id=$2 AND user_id=$3 AND expires_at>now()",
             [dump(id), dump(app_id), dump(actor.id)]
           ) do
      offset = if file_id, do: size, else: File.stat!(path(id)).size

      {:ok,
       %{
         id: id,
         filename: name,
         contentType: type,
         size: size,
         tags: tags,
         offset: offset,
         fileId: if(file_id, do: Ecto.UUID.load!(file_id)),
         expiresAt: expires
       }}
    else
      _ -> {:error, :not_found}
    end
  rescue
    _ -> {:error, :unavailable}
  end

  def append(actor, app_id, id, offset, bytes) when byte_size(bytes) in 1..@chunk_size do
    FileLock.with_lock(id, fn ->
      with {:ok, %{fileId: nil} = upload} <- fetch(actor, app_id, id),
           true <- upload.offset == offset and offset + byte_size(bytes) <= upload.size do
        File.write!(path(id), bytes, [:append, :sync])
        fetch(actor, app_id, id)
      else
        {:ok, _} -> {:error, :offset_conflict}
        false -> {:error, :offset_conflict}
        error -> error
      end
    end)
  rescue
    _ -> {:error, :unavailable}
  end

  def append(_, _, _, _, _), do: {:error, :invalid_upload}

  def complete(actor, app_id, id) do
    FileLock.with_lock(id, fn ->
      case fetch(actor, app_id, id) do
        {:ok, %{fileId: file_id}} when not is_nil(file_id) ->
          {:ok, file_id}

        {:ok, %{offset: size, size: size} = upload} ->
          with {:ok, file} <-
                 Storage.idempotent_upload(
                   actor,
                   app_id,
                   path(id),
                   upload.filename,
                   upload.contentType,
                   upload.tags,
                   "resumable:" <> id
                 ) do
            Repo.query!("UPDATE resumable_uploads SET file_id=$1 WHERE id=$2", [
              dump(file.id),
              dump(id)
            ])

            File.rm(path(id))
            {:ok, file.id}
          end

        {:ok, _} ->
          {:error, :offset_conflict}

        error ->
          error
      end
    end)
  rescue
    _ -> {:error, :unavailable}
  end

  def cancel(actor, app_id, id) do
    FileLock.with_lock(id, fn ->
      with {:ok, %{fileId: nil}} <- fetch(actor, app_id, id) do
        Repo.query!("DELETE FROM resumable_uploads WHERE id=$1", [dump(id)])
        File.rm(path(id))
        :ok
      else
        {:ok, _} -> {:error, :offset_conflict}
        error -> error
      end
    end)
  rescue
    _ -> {:error, :unavailable}
  end

  def expire do
    Repo.query!("SELECT id FROM resumable_uploads WHERE expires_at <= now() LIMIT 100", []).rows
    |> Enum.each(fn [binary] ->
      id = Ecto.UUID.load!(binary)

      FileLock.with_lock(id, fn ->
        result =
          Repo.query!(
            "DELETE FROM resumable_uploads WHERE id=$1 AND expires_at<=now() RETURNING id",
            [binary]
          )

        if result.num_rows == 1, do: File.rm(path(id))
      end)
    end)
  end

  defp path(id),
    do:
      Path.join([
        Application.fetch_env!(:app, :local_storage_path),
        ".uploads",
        Ecto.UUID.cast!(id)
      ])

  defp dump(id), do: Ecto.UUID.dump!(id)
end
