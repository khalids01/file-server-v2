defmodule AppWeb.FileController do
  use AppWeb, :controller

  def bucket_object(conn, %{"id" => id, "token" => token} = params) do
    with actor when not is_nil(actor) <- App.Accounts.active_user(conn.assigns[:current_user]),
         {:ok, file} <- App.Storage.Browser.download_object(actor, id, token) do
      try do
        type =
          if params["preview"] == "1" and file.size <= 10 * 1024 * 1024, do: image_type(file.path)

        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
        |> send_download({:file, file.path},
          filename: file.filename,
          content_type: type || "application/octet-stream",
          disposition: if(type, do: :inline, else: :attachment)
        )
      after
        File.rm(file.path)
      end
    else
      _ -> send_resp(conn, 404, "Object unavailable. Refresh the folder and try again.")
    end
  end

  def bucket_object(conn, _), do: send_resp(conn, 404, "Object unavailable")

  defp image_type(path) do
    {:ok, io} = File.open(path, [:read, :binary])

    try do
      case IO.binread(io, 16) do
        <<137, "PNG", 13, 10, 26, 10, _::binary>> -> "image/png"
        <<255, 216, 255, _::binary>> -> "image/jpeg"
        <<"GIF8", _::binary>> -> "image/gif"
        <<"RIFF", _::binary-size(4), "WEBP", _::binary>> -> "image/webp"
        _ -> nil
      end
    after
      File.close(io)
    end
  end

  def variant(conn, %{"id" => id, "name" => name} = params) do
    with actor when not is_nil(actor) <- App.Accounts.active_user(conn.assigns[:current_user]),
         {:ok, file} <- App.Storage.download_variant(actor, id, name) do
      try do
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> send_download({:file, file.path},
          filename: "preview",
          content_type: file.content_type,
          disposition: if(params["download"] == "1", do: :attachment, else: :inline)
        )
      after
        if file.temporary?, do: File.rm(file.path)
      end
    else
      _ -> send_resp(conn, 404, "Preview unavailable")
    end
  end

  def preview(conn, %{"id" => id}) do
    with actor when not is_nil(actor) <- App.Accounts.active_user(conn.assigns[:current_user]),
         {:ok, file} <- App.Storage.download(actor, id) do
      try do
        type = if File.stat!(file.path).size <= 10 * 1024 * 1024, do: image_type(file.path)

        if type do
          conn
          |> put_resp_header("cache-control", "private, no-store")
          |> put_resp_header("x-content-type-options", "nosniff")
          |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
          |> send_download({:file, file.path},
            filename: file.filename,
            content_type: type,
            disposition: :inline
          )
        else
          send_resp(conn, 415, "Image preview unavailable")
        end
      after
        if file.temporary?, do: File.rm(file.path)
      end
    else
      _ -> send_resp(conn, 404, "Preview unavailable")
    end
  end

  def download(conn, %{"id" => id}) do
    case App.Accounts.active_user(conn.assigns[:current_user]) do
      nil ->
        redirect(conn, to: ~p"/sign-in")

      actor ->
        case App.Storage.download(actor, id) do
          {:ok, file} ->
            try do
              conn
              |> put_resp_header("cache-control", "private, no-store")
              |> put_resp_header("x-content-type-options", "nosniff")
              |> send_download({:file, file.path},
                filename: file.filename,
                content_type: "application/octet-stream",
                disposition: :attachment
              )
            after
              if file.temporary?, do: File.rm(file.path)
            end

          _ ->
            send_resp(conn, 404, "File unavailable")
        end
    end
  end
end
