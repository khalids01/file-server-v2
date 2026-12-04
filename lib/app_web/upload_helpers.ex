defmodule AppWeb.UploadHelpers do
  @moduledoc false
  import Phoenix.LiveView, only: [consume_uploaded_entries: 3]
  import Phoenix.Component, only: [assign: 2]

  def store(socket, store_entry) do
    results =
      consume_uploaded_entries(socket, :documents, fn meta, entry ->
        result = store_entry.(meta.path, entry)

        row = %{
          ref: entry.ref,
          name: entry.client_name,
          result: result,
          success?: match?({:ok, _}, result),
          source_size: entry.client_size,
          stored_size:
            case result do
              {:ok, file} -> file.size
              _ -> 0
            end
        }

        if row.success?, do: {:ok, row}, else: {:postpone, row}
      end)

    refs = Enum.map(results, & &1.ref)
    previous = Enum.reject(socket.assigns.upload_results, &(&1.ref in refs))
    history = Enum.take(previous ++ results, -10)
    failed? = Enum.any?(history, &(!&1.success?))

    saved =
      Enum.reduce(history, 0, fn row, bytes ->
        bytes + max(row.source_size - row.stored_size, 0)
      end)

    saving =
      if saved > 0,
        do: " Saved #{Float.round(saved / (1024 * 1024), 2)} MiB through image optimization.",
        else: ""

    notice =
      if results != [] and !failed?,
        do: "Uploaded #{length(history)} file(s)." <> saving,
        else: nil

    {assign(socket, upload_results: if(failed?, do: history, else: []), upload_notice: notice),
     results}
  end

  def discard(socket, ref) do
    results = Enum.reject(socket.assigns.upload_results, &(&1.ref == ref))
    assign(socket, upload_results: if(Enum.any?(results, &(!&1.success?)), do: results, else: []))
  end
end
