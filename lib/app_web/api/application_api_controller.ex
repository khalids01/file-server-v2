defmodule AppWeb.ApplicationApiController do
  use AppWeb, :controller

  def usage(conn, params) when map_size(params) == 0 do
    auth = conn.assigns.application_auth

    case App.Storage.Insights.application(auth.user, auth.application.id) do
      {:ok, %{metrics: metrics}} ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> json(%{
          data: %{
            applicationId: auth.application.id,
            files: metrics.files,
            originalBytes: metrics.original_bytes,
            previewBytes: metrics.variant_bytes,
            reservedBytes: metrics.reserved_bytes,
            imagePending: metrics.image_pending,
            imageFailed: metrics.image_failed,
            cleanupPending: metrics.cleanup_pending,
            pendingUploads: metrics.upload_pending
          }
        })

      _ ->
        AppWeb.ApiError.send(conn, 503, "USAGE_UNAVAILABLE", "Usage is temporarily unavailable.")
    end
  end

  def usage(conn, _),
    do:
      AppWeb.ApiError.send(conn, 400, "INVALID_QUERY", "This route accepts no query parameters.")

  def transfers(conn, params) when map_size(params) == 0 do
    auth = conn.assigns.application_auth
    json(conn, %{data: App.Storage.Transfer.list(auth.user, auth.application.id, true)})
  end

  def transfers(conn, _),
    do:
      AppWeb.ApiError.send(conn, 400, "INVALID_QUERY", "This route accepts no query parameters.")

  def activity(conn, params) do
    auth = conn.assigns.application_auth

    with true <- Enum.all?(Map.keys(params), &(&1 in ["page", "limit"])),
         {page, ""} when page in 1..100_000 <- Integer.parse(Map.get(params, "page", "1")),
         {limit, ""} when limit in 1..100 <- Integer.parse(Map.get(params, "limit", "50")) do
      json(conn, %{
        data: App.Storage.Activity.list(auth.user, auth.application.id, page, limit),
        pagination: %{page: page, limit: limit}
      })
    else
      _ -> AppWeb.ApiError.send(conn, 400, "INVALID_QUERY", "Use page >= 1 and limit 1-100.")
    end
  end

  def show(conn, _) do
    %{application: app, key: key, user: user} = conn.assigns.application_auth

    json(conn, %{
      data: %{
        id: app.id,
        name: app.name,
        scopes: key.scopes,
        keyExpiresAt: DateTime.to_iso8601(key.expires_at)
      },
      storage_ready: App.Storage.storage_ready?(user, app),
      api_version: "v2",
      sdk_v1_compatible: false
    })
  end
end
