defmodule App.Storage.Transfer do
  @moduledoc "Durable owner-scoped copy and move with verified stored bytes."
  alias App.{Repo, Storage}
  alias App.Storage.{StoredFile, FileLock}
  alias App.Applications.Application

  def enqueue(actor, source_app, source_id, target_app, mode) when mode in ["copy", "move"] do
    with {:ok, %StoredFile{status: "ready", application_id: ^source_app}} <-
           Ash.get(StoredFile, source_id, actor: actor),
         {:ok, %Application{} = target} <- Ash.get(Application, target_app, actor: actor) do
      id = Ecto.UUID.generate()

      Repo.transaction(fn ->
        Repo.query!(
          "INSERT INTO file_transfers (id,user_id,source_id,source_application_id,target_application_id,target_connection_id,mode,created_at) VALUES ($1,$2,$3,$4,$5,$6,$7,now())",
          [
            dump(id),
            dump(actor.id),
            dump(source_id),
            dump(source_app),
            dump(target_app),
            dump(target.storage_connection_id),
            mode
          ]
        )

        case Oban.insert(App.Storage.Workers.TransferWorker.new(%{id: id})) do
          {:ok, _} -> id
          _ -> Repo.rollback(:enqueue_failed)
        end
      end)
    else
      _ -> {:error, :not_found}
    end
  rescue
    _ -> {:error, :unavailable}
  end

  def enqueue(_, _, _, _, _), do: {:error, :invalid_transfer}

  def list(actor, app_id, same_application_only? \\ false) do
    with {:ok, _} <- Ash.get(Application, app_id, actor: actor) do
      Repo.query!(
        "SELECT id, mode, status, result_file_id, created_at FROM file_transfers WHERE user_id=$1 AND source_application_id=$2 AND (NOT $3 OR target_application_id=$2) ORDER BY created_at DESC LIMIT 100",
        [dump(actor.id), dump(app_id), same_application_only?]
      ).rows
      |> Enum.map(fn [id, mode, status, file, created] ->
        %{id: load(id), mode: mode, status: status, fileId: load(file), createdAt: created}
      end)
    else
      _ -> []
    end
  end

  def perform(id) do
    FileLock.with_lock(id, fn ->
      case Repo.query!(
             "SELECT user_id, source_id, source_application_id, target_application_id, target_connection_id, mode, status, result_file_id FROM file_transfers WHERE id=$1",
             [dump(id)]
           ).rows do
        [[_, _, _, _, _, _, "completed", _]] ->
          :ok

        [[user, source, source_app, target, destination, mode, _, result]] ->
          with actor when not is_nil(actor) <-
                 App.Accounts.active_user(%App.Accounts.User{id: load(user)}),
               {:ok, _} <- Ash.get(Application, load(source_app), actor: actor),
               {:ok, _} <- Ash.get(Application, load(target), actor: actor),
               {:ok, file_id} <-
                 copy(actor, id, load(source), load(target), load(destination), load(result)),
               :ok <- finish(actor, load(source), mode) do
            Repo.query!(
              "UPDATE file_transfers SET status='completed',result_file_id=$1 WHERE id=$2",
              [dump(file_id), dump(id)]
            )

            :ok
          else
            _ ->
              Repo.query!("UPDATE file_transfers SET status='failed' WHERE id=$1", [dump(id)])
              {:error, :transfer_failed}
          end

        [] ->
          :ok
      end
    end)
  end

  defp copy(_actor, _id, _source, _target, _destination, result) when not is_nil(result),
    do: {:ok, result}

  defp copy(actor, id, source, target, destination, nil) do
    FileLock.with_lock(source, fn ->
      with {:ok, %StoredFile{status: "ready"} = file} <- Ash.get(StoredFile, source, actor: actor),
           {:ok, original} <- Storage.download(actor, source) do
        try do
          with {:ok, copied} <-
                 Storage.idempotent_upload(
                   actor,
                   target,
                   original.path,
                   file.filename,
                   file.content_type,
                   file.tags,
                   "transfer:" <> id,
                   preserve_bytes: true,
                   destination: destination
                 ),
               {:ok, download} <- Storage.download(actor, copied.id) do
            try do
              if digest(original.path) == digest(download.path) do
                Repo.query!(
                  "UPDATE file_transfers SET result_file_id=$1,status='copied' WHERE id=$2",
                  [dump(copied.id), dump(id)]
                )

                {:ok, copied.id}
              else
                {:error, :checksum_mismatch}
              end
            after
              if download.temporary?, do: File.rm(download.path)
            end
          end
        after
          if original.temporary?, do: File.rm(original.path)
        end
      end
    end)
  end

  defp finish(_, _, "copy"), do: :ok

  defp finish(actor, source, "move") do
    case Storage.delete(actor, source) do
      :ok -> :ok
      {:error, :not_found} -> :ok
      error -> error
    end
  end

  defp digest(path) do
    path
    |> File.stream!(65_536)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
  end

  defp dump(nil), do: nil
  defp dump(id), do: Ecto.UUID.dump!(id)
  defp load(nil), do: nil
  defp load(id), do: Ecto.UUID.load!(id)
end
