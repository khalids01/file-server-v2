defmodule AppWeb.ResumableUploadController do
  use AppWeb, :controller
  alias App.Storage.ResumableUpload, as: Upload
  alias AppWeb.ApiError

  def create(conn, _) do
    with {:ok, body, conn} <- read_body(conn, length: 65_536),
         {:ok, attrs} when is_map(attrs) <- Jason.decode(body) do
      auth = conn.assigns.application_auth
      respond(conn, Upload.create(auth.user, auth.application.id, attrs), 201)
    else
      _ -> ApiError.send(conn, 400, "INVALID_UPLOAD", "Provide upload metadata as JSON.")
    end
  end

  def show(conn, %{"id" => id}) do
    auth = conn.assigns.application_auth
    respond(conn, Upload.fetch(auth.user, auth.application.id, id), 200)
  end

  def append(conn, %{"id" => id}) do
    auth = conn.assigns.application_auth

    with [offset] <- get_req_header(conn, "upload-offset"),
         {offset, ""} when offset >= 0 <- Integer.parse(offset),
         {:ok, bytes, conn} <- read_body(conn, length: Upload.chunk_size() + 1),
         true <- byte_size(bytes) <= Upload.chunk_size() do
      respond(conn, Upload.append(auth.user, auth.application.id, id, offset, bytes), 200)
    else
      _ ->
        ApiError.send(
          conn,
          400,
          "INVALID_UPLOAD",
          "Provide Upload-Offset and one chunk up to 8 MiB."
        )
    end
  end

  def complete(conn, %{"id" => id}) do
    auth = conn.assigns.application_auth

    case Upload.complete(auth.user, auth.application.id, id) do
      {:ok, file_id} -> json(conn, %{data: %{fileId: file_id, url: "/api/v2/files/#{file_id}"}})
      error -> respond(conn, error, 200)
    end
  end

  def cancel(conn, %{"id" => id}) do
    auth = conn.assigns.application_auth

    case Upload.cancel(auth.user, auth.application.id, id) do
      :ok -> send_resp(conn, 204, "")
      error -> respond(conn, error, 200)
    end
  end

  defp respond(conn, {:ok, result}, status),
    do: conn |> put_status(status) |> json(%{data: result})

  defp respond(conn, {:error, :not_found}, _),
    do: ApiError.send(conn, 404, "UPLOAD_NOT_FOUND", "Upload session not found.")

  defp respond(conn, {:error, :offset_conflict}, _),
    do:
      ApiError.send(
        conn,
        409,
        "OFFSET_CONFLICT",
        "Retrieve the current upload offset before retrying."
      )

  defp respond(conn, {:error, :invalid_upload}, _),
    do: ApiError.send(conn, 400, "INVALID_UPLOAD", "Invalid upload metadata or chunk.")

  defp respond(conn, {:error, :quota_exceeded}, _),
    do: ApiError.send(conn, 413, "QUOTA_EXCEEDED", "Account storage quota exceeded.")

  defp respond(conn, _, _),
    do: ApiError.send(conn, 503, "STORAGE_UNAVAILABLE", "Upload is temporarily unavailable.")
end
