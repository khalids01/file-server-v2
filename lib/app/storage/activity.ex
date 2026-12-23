defmodule App.Storage.Activity do
  @moduledoc "Application-isolated audit history without credentials or file contents."

  def list(actor, app_id, page \\ 1, limit \\ 50, include_keys \\ false) do
    with {:ok, _} <- Ash.get(App.Applications.Application, app_id, actor: actor) do
      App.Repo.query!(
        "SELECT resource_id, resource_type, action, created_at FROM file_activity WHERE user_id=$1 AND application_id=$2 AND ($3 OR resource_type='file') ORDER BY id DESC LIMIT $4 OFFSET $5",
        [
          Ecto.UUID.dump!(actor.id),
          Ecto.UUID.dump!(app_id),
          include_keys,
          limit,
          (page - 1) * limit
        ]
      ).rows
      |> Enum.map(fn [id, kind, action, time] ->
        %{resourceId: Ecto.UUID.load!(id), resourceType: kind, action: action, createdAt: time}
      end)
    else
      _ -> []
    end
  end
end
