defmodule App.Storage.ImageGroups do
  @moduledoc "Groups generated image families without merging ordinary filenames or scanning a bucket."
  @family ~r/\A([a-f0-9]{16}|[a-f0-9]{32}|[a-f0-9]{64})(?:-placeholder)?\.(?:png|jpe?g|webp|gif|avif)\z/i

  def browse(fetch, cursor, scope) do
    with {:ok, provider_cursor, offset} <- position(cursor, scope),
         {:ok, page} <- fetch.(provider_cursor),
         true <- offset <= length(page.entries),
         {:ok, entries, next_cursor} <-
           complete_tail(fetch, Enum.drop(page.entries, offset), page.next_cursor, scope, 3) do
      {:ok, %{entries: group(entries), next_cursor: next_cursor}}
    else
      {:error, _} = error -> error
      _ -> {:error, :unavailable}
    end
  end

  # One lookahead usually completes the last family. Keep the unread offset so
  # the next page neither repeats that family nor loses unrelated objects.
  defp complete_tail(fetch, entries, cursor, scope, budget) do
    family = entries |> List.last() |> family()

    cond do
      is_nil(cursor) or is_nil(family) ->
        {:ok, entries, cursor}

      budget == 0 ->
        {:error, :unavailable}

      true ->
        with {:ok, next} <- fetch.(cursor) do
          {tail, unread} = Enum.split_while(next.entries, &(family(&1) == family))

          if unread == [] do
            complete_tail(fetch, entries ++ tail, next.next_cursor, scope, budget - 1)
          else
            next_cursor =
              if tail == [], do: cursor, else: encode_position(cursor, length(tail), scope)

            {:ok, entries ++ tail, next_cursor}
          end
        end
    end
  end

  def group(entries) do
    families = Enum.group_by(entries, &family/1)

    {grouped, _} =
      Enum.reduce(entries, {[], MapSet.new()}, fn entry, {result, seen} ->
        key = family(entry)
        members = if is_nil(key), do: [], else: Map.fetch!(families, key)
        originals = Enum.filter(members, &original?/1)

        cond do
          is_nil(key) or length(members) < 2 or length(originals) > 1 ->
            {[entry | result], seen}

          MapSet.member?(seen, key) ->
            {result, seen}

          true ->
            primary =
              List.first(originals) || Enum.find(members, &(!placeholder?(&1))) || hd(members)

            label = if original?(primary), do: "Original", else: "Image"
            variants = members |> Enum.reject(&(&1.name == primary.name)) |> Enum.map(&label/1)

            image =
              primary
              |> Map.put(:label, label <> " · " <> extension(primary))
              |> Map.put(:variants, variants)

            {[image | result], MapSet.put(seen, key)}
        end
      end)

    Enum.reverse(grouped)
  end

  defp family(%{type: :file, name: name}) do
    case Regex.run(@family, name) do
      [_, id] -> id
      _ -> nil
    end
  end

  defp family(_), do: nil
  defp placeholder?(entry), do: String.contains?(String.downcase(entry.name), "-placeholder.")

  defp original?(entry),
    do: not placeholder?(entry) and String.downcase(Path.extname(entry.name)) != ".webp"

  defp extension(entry),
    do: entry.name |> Path.extname() |> String.trim_leading(".") |> String.upcase()

  defp label(entry),
    do:
      Map.put(
        entry,
        :label,
        if(placeholder?(entry), do: "Placeholder", else: "Image") <> " · " <> extension(entry)
      )

  defp encode_position(cursor, offset, scope),
    do:
      "images." <>
        Phoenix.Token.sign(AppWeb.Endpoint, "image-group-page", {scope, cursor, offset})

  defp position("images." <> token, scope) when byte_size(token) <= 8192 do
    case Phoenix.Token.verify(AppWeb.Endpoint, "image-group-page", token, max_age: 86_400) do
      {:ok, {^scope, cursor, offset}}
      when is_binary(cursor) and is_integer(offset) and offset in 0..100 ->
        {:ok, cursor, offset}

      _ ->
        {:error, :unavailable}
    end
  end

  defp position("images." <> _, _), do: {:error, :unavailable}
  defp position(cursor, _), do: {:ok, cursor, 0}
end
