defmodule AppWeb.FileApiController do
  use AppWeb, :controller
  require Ash.Query
  alias App.Storage
  alias App.Storage.StoredFile
  alias AppWeb.ApiError

  @index_params ~w(page limit search tags tags[])

  def index(conn, params) do
    with true <- Enum.all?(Map.keys(params), &(&1 in @index_params)),
         {:ok, page} <- integer(params["page"], 1, 100_000),
         {:ok, limit} <- integer(params["limit"], 20, 100),
         {:ok, search} <- parse_search(params["search"]),
         {:ok, tags} <- parse_filter_tags(params) do
      auth = conn.assigns.application_auth

      query =
        StoredFile
        |> Ash.Query.filter(application_id == ^auth.application.id and status == "ready")

      query =
        if search == "", do: query, else: Ash.Query.filter(query, contains(filename, ^search))

      query =
        Enum.reduce(tags, query, fn tag, acc ->
          Ash.Query.filter(
            acc,
            fragment(
              "EXISTS (SELECT 1 FROM unnest(?) AS t(value) WHERE lower(t.value) = lower(?))",
              tags,
              ^tag
            )
          )
        end)

      total = Ash.count!(query, actor: auth.user)
      pages = ceil(total / limit)

      files =
        query
        |> Ash.Query.sort(created_at: :desc, id: :desc)
        |> Ash.Query.offset((page - 1) * limit)
        |> Ash.Query.limit(limit)
        |> Ash.Query.load(:variants)
        |> Ash.read!(actor: auth.user)

      json(conn, %{
        data: Enum.map(files, &serialize/1),
        pagination: %{
          page: page,
          limit: limit,
          total: total,
          pages: pages,
          hasNext: page < pages,
          hasPrev: page > 1
        }
      })
    else
      _ ->
        ApiError.send(
          conn,
          400,
          "INVALID_QUERY",
          "Use page >= 1, limit 1-100, optional search up to 200 bytes, and optional tags[] filters."
        )
    end
  end

  def create(conn, params) do
    case {Enum.sort(Map.keys(params)), params["file"]} do
      {["file"], %Plug.Upload{} = upload} ->
        with_upload(conn, upload, nil)

      {["file", "tags"], %Plug.Upload{} = upload} ->
        with_upload(conn, upload, params["tags"])

      _ ->
        cleanup_upload(params)
        invalid_upload(conn)
    end
  end

  def show(conn, %{"id" => id}) do
    with {:ok, file} <- scoped_file(conn, id),
         do: json(conn, %{data: serialize(file)}),
         else: (_ -> not_found(conn))
  end

  def update(conn, %{"id" => id, "filename" => _} = params) do
    auth = conn.assigns.application_auth

    case Storage.update_metadata(auth.user, auth.application.id, id, Map.drop(params, ["id"])) do
      {:ok, file} ->
        json(conn, %{data: serialize(file)})

      {:error, :invalid_metadata} ->
        ApiError.send(
          conn,
          400,
          "INVALID_METADATA",
          "Provide a valid filename and optional tags."
        )

      {:error, :not_found} ->
        not_found(conn)

      _ ->
        storage_unavailable(conn)
    end
  end

  def update(conn, %{"id" => id} = params) do
    case {Map.keys(params) |> Enum.reject(&(&1 == "id")) |> Enum.sort(), params["tags"]} do
      {["tags"], tags} when is_list(tags) ->
        auth = conn.assigns.application_auth

        case Storage.update_tags(auth.user, auth.application.id, id, tags) do
          {:ok, file} ->
            json(conn, %{data: serialize(file)})

          {:error, {:invalid_tags, message}} ->
            ApiError.send(conn, 400, "INVALID_TAGS", message)

          {:error, :not_found} ->
            not_found(conn)

          _ ->
            ApiError.send(conn, 503, "STORAGE_UNAVAILABLE", "Unable to update file tags.")
        end

      _ ->
        ApiError.send(conn, 400, "INVALID_TAGS", "Provide a JSON object with a tags array.")
    end
  end

  def transfer(conn, %{"id" => id}) do
    auth = conn.assigns.application_auth

    with {:ok, body, conn} <- read_body(conn, length: 4096),
         {:ok, %{"mode" => mode} = attrs} when mode in ["copy", "move"] and map_size(attrs) == 1 <-
           Jason.decode(body) do
      if mode == "move" and "files:delete" not in auth.key.scopes do
        ApiError.send(conn, 403, "INSUFFICIENT_SCOPE", "A move also requires files:delete.")
      else
        case Storage.Transfer.enqueue(
               auth.user,
               auth.application.id,
               id,
               auth.application.id,
               mode
             ) do
          {:ok, transfer_id} ->
            conn
            |> put_status(202)
            |> json(%{data: %{id: transfer_id, status: "queued", mode: mode}})

          {:error, :not_found} ->
            not_found(conn)

          _ ->
            storage_unavailable(conn)
        end
      end
    else
      _ -> ApiError.send(conn, 400, "INVALID_TRANSFER", "Provide a mode of copy or move.")
    end
  end

  def trash(conn, %{"id" => id}) do
    auth = conn.assigns.application_auth

    case Storage.trash(auth.user, auth.application.id, id) do
      {:ok, file} -> json(conn, %{data: serialize(file)})
      _ -> not_found(conn)
    end
  end

  def restore(conn, %{"id" => id}) do
    auth = conn.assigns.application_auth

    case Storage.restore(auth.user, auth.application.id, id) do
      {:ok, file} -> json(conn, %{data: serialize(file)})
      _ -> not_found(conn)
    end
  end

  def list_trash(conn, params) do
    auth = conn.assigns.application_auth

    with true <- Enum.all?(Map.keys(params), &(&1 in ["page", "limit"])),
         {:ok, page} <- integer(params["page"], 1, 100_000),
         {:ok, limit} <- integer(params["limit"], 20, 100) do
      query =
        StoredFile
        |> Ash.Query.filter(application_id == ^auth.application.id and status == "trashed")

      total = Ash.count!(query, actor: auth.user)

      files =
        query
        |> Ash.Query.sort(trashed_at: :desc, id: :desc)
        |> Ash.Query.offset((page - 1) * limit)
        |> Ash.Query.limit(limit)
        |> Ash.read!(actor: auth.user)

      json(conn, %{
        data: Enum.map(files, &serialize/1),
        pagination: %{page: page, limit: limit, total: total, pages: ceil(total / limit)}
      })
    else
      _ -> ApiError.send(conn, 400, "INVALID_QUERY", "Use page >= 1 and limit 1-100.")
    end
  end

  def delete(conn, %{"id" => id}) do
    with {:ok, file} <- scoped_file(conn, id, true) do
      case Storage.delete(conn.assigns.application_auth.user, file.id) do
        :ok ->
          json(conn, %{data: %{id: file.id, deleted: true}})

        {:error, :not_found} ->
          not_found(conn)

        {:error, :delete_pending} ->
          ApiError.send(
            conn,
            503,
            "DELETE_PENDING",
            "File deletion is pending. Storage cleanup will be retried."
          )

        _ ->
          ApiError.send(
            conn,
            503,
            "STORAGE_UNAVAILABLE",
            "Unable to delete this file. Please try again later."
          )
      end
    else
      _ -> not_found(conn)
    end
  end

  def variant(conn, %{"id" => id, "name" => name}) do
    with {:ok, file} <- scoped_file(conn, id),
         true <- Enum.any?(file.variants || [], &(&1.name == name and &1.status == "ready")),
         {:ok, download} <-
           Storage.download_variant(conn.assigns.application_auth.user, file.id, name) do
      try do
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> send_download({:file, download.path},
          filename: "preview",
          content_type: download.content_type,
          disposition: :inline
        )
      after
        if download.temporary?, do: File.rm(download.path)
      end
    else
      {:error, :not_found} -> not_found(conn)
      false -> not_found(conn)
      _ -> storage_unavailable(conn)
    end
  end

  def preview(conn, %{"id" => id}) do
    with {:ok, file} <- scoped_file(conn, id),
         {:ok, response} <-
           AppWeb.MediaPreview.serve(conn, conn.assigns.application_auth.user, file.id) do
      response
    else
      {:error, :not_found} -> not_found(conn)
      _ -> storage_unavailable(conn)
    end
  end

  def content(conn, %{"id" => id}) do
    with {:ok, file} <- scoped_file(conn, id),
         {:ok, download} <- Storage.download(conn.assigns.application_auth.user, file.id) do
      try do
        conn
        |> put_resp_header("content-security-policy", "sandbox; default-src 'none'")
        |> send_download({:file, download.path},
          filename: download.filename,
          content_type: "application/octet-stream",
          disposition: :attachment
        )
      after
        if download.temporary?, do: File.rm(download.path)
      end
    else
      {:error, :not_found} -> not_found(conn)
      false -> not_found(conn)
      _ -> storage_unavailable(conn)
    end
  end

  defp with_upload(conn, upload, tags) do
    try do
      create_upload(conn, upload, tags)
    after
      File.rm(upload.path)
    end
  end

  defp create_upload(conn, upload, tags) do
    case File.stat(upload.path) do
      {:ok, %{size: size}} when size > 0 ->
        if size > Storage.max_file_size() do
          ApiError.send(conn, 413, "FILE_TOO_LARGE", "File exceeds the configured size limit.")
        else
          auth = conn.assigns.application_auth

          result =
            case get_req_header(conn, "idempotency-key") do
              [] ->
                Storage.upload(
                  auth.user,
                  auth.application.id,
                  upload.path,
                  upload.filename,
                  upload.content_type,
                  tags: tags
                )

              [key] when byte_size(key) in 1..128 ->
                if String.match?(key, ~r/\A[!-~]+\z/),
                  do:
                    Storage.idempotent_upload(
                      auth.user,
                      auth.application.id,
                      upload.path,
                      upload.filename,
                      upload.content_type,
                      tags,
                      key
                    ),
                  else: {:error, :invalid_idempotency_key}

              _ ->
                {:error, :invalid_idempotency_key}
            end

          case result do
            {:ok, file} ->
              conn |> put_status(201) |> json(%{data: serialize(file)})

            {:error, {:invalid_tags, message}} ->
              ApiError.send(conn, 400, "INVALID_TAGS", message)

            {:error, :invalid_idempotency_key} ->
              ApiError.send(
                conn,
                400,
                "INVALID_IDEMPOTENCY_KEY",
                "Use one Idempotency-Key of 1–128 printable ASCII characters."
              )

            {:error, :idempotency_conflict} ->
              ApiError.send(
                conn,
                409,
                "IDEMPOTENCY_CONFLICT",
                "This key was used for a different upload."
              )

            {:error, :idempotency_pending} ->
              conn
              |> put_resp_header("retry-after", "60")
              |> ApiError.send(
                409,
                "IDEMPOTENCY_PENDING",
                "The earlier upload is pending or no longer available. Check its status before starting a new upload."
              )

            {:error, :quota_exceeded} ->
              ApiError.send(
                conn,
                413,
                "QUOTA_EXCEEDED",
                "Account storage quota exceeded."
              )

            _ ->
              ApiError.send(
                conn,
                503,
                "STORAGE_UNAVAILABLE",
                "Unable to store this file. Check the application's storage connection."
              )
          end
        end

      _ ->
        ApiError.send(conn, 400, "INVALID_UPLOAD", "Send one non-empty file.")
    end
  end

  defp scoped_file(conn, id, include_trash \\ false) do
    auth = conn.assigns.application_auth

    case Ash.get(StoredFile, id, actor: auth.user, load: [:variants]) do
      {:ok, %StoredFile{application_id: app_id} = file} when app_id == auth.application.id ->
        if file.status == "trashed" and not include_trash,
          do: {:error, :not_found},
          else: {:ok, file}

      _ ->
        {:error, :not_found}
    end
  rescue
    _ in [Ash.Error.Invalid, Ash.Error.Query.NotFound, Ecto.Query.CastError, ArgumentError] ->
      {:error, :not_found}

    _ ->
      {:error, :not_found}
  end

  defp storage_unavailable(conn),
    do: ApiError.send(conn, 503, "STORAGE_UNAVAILABLE", "Stored file is temporarily unavailable.")

  defp not_found(conn), do: ApiError.send(conn, 404, "FILE_NOT_FOUND", "File not found.")

  defp cleanup_upload(params) do
    case params["file"] do
      %Plug.Upload{path: path} -> File.rm(path)
      _ -> :ok
    end
  end

  defp invalid_upload(conn),
    do:
      ApiError.send(
        conn,
        400,
        "INVALID_UPLOAD",
        "Send exactly one file field and optional tags JSON. Application and storage come from the credential's application."
      )

  defp serialize(file),
    do: %{
      id: file.id,
      applicationId: file.application_id,
      filename: file.filename,
      contentType: file.content_type,
      sizeBytes: file.size,
      trashedAt: file.trashed_at && DateTime.to_iso8601(file.trashed_at),
      processingState: file.processing_state,
      processingError: file.processing_error,
      variants: serialize_variants(file),
      tags: file.tags || [],
      createdAt: DateTime.to_iso8601(file.created_at),
      urls: %{content: "/api/v2/files/#{file.id}/content"}
    }

  defp serialize_variants(file) do
    variants = if is_list(file.variants), do: file.variants, else: []

    for variant <- variants, variant.status == "ready" do
      %{
        name: variant.name,
        width: variant.width,
        height: variant.height,
        contentType: variant.content_type,
        sizeBytes: variant.size,
        url: "/api/v2/files/#{file.id}/variants/#{variant.name}"
      }
    end
  end

  defp integer(nil, default, _), do: {:ok, default}

  defp integer(value, _, max) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n >= 1 and n <= max -> {:ok, n}
      _ -> :error
    end
  end

  defp integer(_, _, _), do: :error

  defp parse_search(nil), do: {:ok, ""}
  defp parse_search(value) when is_binary(value) and byte_size(value) <= 200, do: {:ok, value}
  defp parse_search(_), do: :error

  defp parse_filter_tags(params) do
    case {Map.get(params, "tags"), Map.get(params, "tags[]")} do
      {nil, nil} ->
        {:ok, []}

      {tags, nil} when is_list(tags) ->
        Storage.validate_tags_filter(tags)

      {nil, tag} when is_binary(tag) ->
        Storage.validate_tags_filter([tag])

      {nil, tags} when is_list(tags) ->
        Storage.validate_tags_filter(tags)

      _ ->
        :error
    end
  end
end
