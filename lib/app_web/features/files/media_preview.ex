defmodule AppWeb.MediaPreview do
  @moduledoc false

  import Plug.Conn

  @formats %{
    ".jpg" => "image/jpeg",
    ".jpeg" => "image/jpeg",
    ".jfif" => "image/jpeg",
    ".png" => "image/png",
    ".apng" => "image/png",
    ".gif" => "image/gif",
    ".webp" => "image/webp",
    ".avif" => "image/avif",
    ".bmp" => "image/bmp",
    ".ico" => "image/x-icon",
    ".mp4" => "video/mp4",
    ".m4v" => "video/mp4",
    ".mov" => "video/quicktime",
    ".webm" => "video/webm",
    ".ogv" => "video/ogg",
    ".mp3" => "audio/mpeg",
    ".wav" => "audio/wav",
    ".flac" => "audio/flac",
    ".m4a" => "audio/mp4",
    ".aac" => "audio/aac",
    ".ogg" => "audio/ogg",
    ".oga" => "audio/ogg",
    ".opus" => "audio/ogg",
    ".weba" => "audio/webm"
  }
  @types Map.values(@formats)
  @image_limit 10 * 1024 * 1024

  def kind(file) do
    case expected_type(file) do
      "image/" <> _ -> :image
      "video/" <> _ -> :video
      "audio/" <> _ -> :audio
      _ -> nil
    end
  end

  def image_previewable?(size), do: size <= @image_limit

  def serve(conn, actor, id) do
    with {:ok, file, connection} <- App.Storage.preview_source(actor, id) do
      case {connection, byte_range(conn, file.size)} do
        {%App.Storage.Connection{} = s3, {:ok, first, last}} ->
          send_s3_range(conn, file, s3, first, last)

        _ ->
          with {:ok, download} <- App.Storage.download(actor, id) do
            try do
              {:ok, send_preview(conn, download)}
            after
              if download.temporary?, do: File.rm(download.path)
            end
          end
      end
    end
  end

  defp send_s3_range(conn, file, connection, first, last) do
    prefix_path = Path.join(System.tmp_dir!(), "serve-media-prefix-" <> Ecto.UUID.generate())
    body_path = Path.join(System.tmp_dir!(), "serve-media-range-" <> Ecto.UUID.generate())

    try do
      with :ok <-
             App.Storage.S3.download_range(
               connection,
               file.object_key,
               prefix_path,
               0,
               min(file.size - 1, 4095),
               file.size
             ),
           {:ok, prefix} <- read_prefix(prefix_path),
           type when is_binary(type) <- detect(prefix, expected_type(file)),
           true <- not String.starts_with?(type, "image/") or image_previewable?(file.size),
           :ok <-
             App.Storage.S3.download_range(
               connection,
               file.object_key,
               body_path,
               first,
               last,
               file.size
             ) do
        response =
          conn
          |> preview_headers(type)
          |> put_resp_header("content-range", "bytes #{first}-#{last}/#{file.size}")
          |> send_file(206, body_path)

        {:ok, response}
      else
        nil -> {:ok, send_resp(conn, 415, "Media preview unavailable")}
        false -> {:ok, send_resp(conn, 415, "Media preview unavailable")}
        _ -> {:error, :unavailable}
      end
    after
      File.rm(prefix_path)
      File.rm(body_path)
    end
  end

  defp send_preview(conn, file) do
    with {:ok, %{size: size}} when size > 0 <- File.stat(file.path),
         {:ok, prefix} <- read_prefix(file.path),
         type when is_binary(type) <- detect(prefix, expected_type(file)),
         true <- not String.starts_with?(type, "image/") or image_previewable?(size) do
      conn
      |> preview_headers(type)
      |> send_range(file.path, size)
    else
      _ -> send_resp(conn, 415, "Media preview unavailable")
    end
  end

  defp preview_headers(conn, type) do
    conn
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("content-security-policy", "default-src 'none'; sandbox")
    |> put_resp_header("content-type", type)
    |> put_resp_header("content-disposition", "inline")
    |> put_resp_header("accept-ranges", "bytes")
  end

  defp expected_type(file) do
    extension = file.filename |> Path.extname() |> String.downcase()

    Map.get(@formats, extension) ||
      if(file.content_type in @types, do: file.content_type)
  end

  defp read_prefix(path) do
    with {:ok, io} <- File.open(path, [:read, :binary]) do
      try do
        case IO.binread(io, 4096) do
          prefix when is_binary(prefix) -> {:ok, prefix}
          _ -> {:error, :unavailable}
        end
      after
        File.close(io)
      end
    end
  end

  defp detect(<<137, "PNG", 13, 10, 26, 10, _::binary>>, _), do: "image/png"
  defp detect(<<255, 216, 255, _::binary>>, _), do: "image/jpeg"

  defp detect(<<gif::binary-size(6), _::binary>>, _) when gif in ["GIF87a", "GIF89a"],
    do: "image/gif"

  defp detect(<<"RIFF", _::32, "WEBP", _::binary>>, _), do: "image/webp"

  defp detect(<<"BM", _::binary-size(12), dib::32-little, _::binary>>, "image/bmp")
       when dib in [12, 40, 52, 56, 64, 108, 124], do: "image/bmp"

  defp detect(<<0, 0, 1, 0, count::16-little, _::binary>>, "image/x-icon") when count > 0,
    do: "image/x-icon"

  defp detect(<<size::32, "ftyp", brand::binary-size(4), _::32, rest::binary>>, type)
       when size >= 16 do
    compatible_bytes = min(byte_size(rest), size - 16)

    brands = [
      brand | for(<<entry::binary-size(4) <- binary_part(rest, 0, compatible_bytes)>>, do: entry)
    ]

    cond do
      Enum.any?(brands, &(&1 in ["avif", "avis"])) ->
        "image/avif"

      Enum.any?(brands, &(&1 in ["heic", "heix", "mif1", "msf1"])) ->
        nil

      type == "video/quicktime" and "qt  " in brands ->
        type

      type in ["video/mp4", "audio/mp4"] and
          Enum.any?(
            brands,
            &(&1 in [
                "isom",
                "iso2",
                "iso5",
                "iso6",
                "mp41",
                "mp42",
                "avc1",
                "M4V ",
                "M4A ",
                "dash"
              ])
          ) ->
        type

      true ->
        nil
    end
  end

  defp detect(<<0x1A, 0x45, 0xDF, 0xA3, rest::binary>>, type)
       when type in ["video/webm", "audio/webm"] do
    if :binary.match(rest, <<0x42, 0x82, 0x84, "webm">>) != :nomatch, do: type
  end

  defp detect(<<"OggS", 0, _::binary>>, type) when type in ["audio/ogg", "video/ogg"], do: type
  defp detect(<<"RIFF", _::32, "WAVE", _::binary>>, "audio/wav"), do: "audio/wav"
  defp detect(<<"fLaC", _::binary>>, "audio/flac"), do: "audio/flac"
  defp detect(<<"ID3", _::binary>>, "audio/mpeg"), do: "audio/mpeg"

  defp detect(<<255, 7::3, version::2, layer::2, _::1, _::binary>>, "audio/mpeg")
       when version != 1 and layer == 1, do: "audio/mpeg"

  defp detect(<<255, 15::4, _::1, 0::2, _::1, _::binary>>, "audio/aac"), do: "audio/aac"
  defp detect(_, _), do: nil

  defp send_range(conn, path, size) do
    case byte_range(conn, size) do
      {:ok, first, last} ->
        conn
        |> put_resp_header("content-range", "bytes #{first}-#{last}/#{size}")
        |> send_file(206, path, first, last - first + 1)

      :unsatisfiable ->
        conn
        |> put_resp_header("content-range", "bytes */#{size}")
        |> send_resp(416, "")

      :full ->
        send_file(conn, 200, path)
    end
  end

  defp byte_range(conn, size) do
    case {get_req_header(conn, "range"), get_req_header(conn, "if-range")} do
      {["bytes=" <> value], []} -> parse_range(value, size)
      _ -> :full
    end
  end

  defp parse_range(value, size) do
    case Regex.run(~r/\A([0-9]{0,20})-([0-9]{0,20})\z/, value) do
      [_, "", suffix] when suffix != "" ->
        case String.to_integer(suffix) do
          0 -> :unsatisfiable
          count -> {:ok, max(size - count, 0), size - 1}
        end

      [_, start, stop] when start != "" ->
        first = String.to_integer(start)
        last = if stop == "", do: size - 1, else: min(String.to_integer(stop), size - 1)
        if first <= last, do: {:ok, first, last}, else: :unsatisfiable

      _ ->
        :full
    end
  end
end
