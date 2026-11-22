defmodule App.Storage.ImageGroupsTest do
  use ExUnit.Case, async: true
  alias App.Storage.ImageGroups
  @id "4c189e9c0f9267c1"

  defp file(name), do: %{name: name, type: :file, size: 100}

  test "generated original, WebP and placeholders form one image with labelled versions" do
    entries =
      Enum.map(["-placeholder.jpg", "-placeholder.webp", ".jpg", ".webp"], &file(@id <> &1))

    assert [image] = ImageGroups.group(entries)
    assert image.name == @id <> ".jpg"
    assert image.label == "Original · JPG"

    assert Enum.map(image.variants, & &1.label) == [
             "Placeholder · JPG",
             "Placeholder · WEBP",
             "Image · WEBP"
           ]

    assert length(image.variants) == 3
  end

  test "ordinary filenames, different IDs and ambiguous originals stay separate" do
    entries =
      Enum.map(
        [
          "photo.jpg",
          "photo.webp",
          "photo-placeholder.jpg",
          @id <> ".jpg",
          @id <> ".png",
          @id <> ".webp",
          "aaaaaaaaaaaaaaaa.jpg"
        ],
        &file/1
      )

    assert ImageGroups.group(entries) == entries
  end

  test "WebP-only originals and orphaned placeholders remain visible" do
    entries = [file(@id <> "-placeholder.webp"), file(@id <> ".webp")]
    assert [%{name: name, variants: [_]}] = ImageGroups.group(entries)
    assert name == @id <> ".webp"
    assert ImageGroups.group([hd(entries)]) == [hd(entries)]
  end

  test "family crossing provider pages is completed once without losing following files" do
    first = %{entries: [file(@id <> "-placeholder.jpg")], next_cursor: "page2"}

    second = %{
      entries: [file(@id <> ".jpg"), file(@id <> ".webp"), file("z.txt")],
      next_cursor: nil
    }

    fetch = fn cursor -> {:ok, if(cursor == nil, do: first, else: second)} end

    assert {:ok, %{entries: [image], next_cursor: cursor}} =
             ImageGroups.browse(fetch, nil, :scope)

    assert image.name == @id <> ".jpg"
    assert length(image.variants) == 2
    assert String.starts_with?(cursor, "images.")

    assert {:ok, %{entries: [%{name: "z.txt"}], next_cursor: nil}} =
             ImageGroups.browse(fetch, cursor, :scope)

    assert {:error, _} = ImageGroups.browse(fetch, cursor, :other_scope)
    assert {:error, _} = ImageGroups.browse(fetch, cursor <> "tampered", :scope)
  end

  test "pagination without a trailing family does not request another page" do
    fetch = fn cursor ->
      send(self(), {:fetch, cursor})
      {:ok, %{entries: [file("notes.txt")], next_cursor: "more"}}
    end

    assert {:ok, %{next_cursor: "more"}} = ImageGroups.browse(fetch, nil, :scope)
    assert_received {:fetch, nil}
    refute_received {:fetch, _}
  end

  test "lookahead is bounded even when a provider repeats an image page" do
    fetch = fn _ ->
      send(self(), :fetch)
      {:ok, %{entries: [file(@id <> ".jpg")], next_cursor: "again"}}
    end

    assert {:error, _} = ImageGroups.browse(fetch, nil, :scope)
    for _ <- 1..4, do: assert_received(:fetch)
    refute_received :fetch
  end
end
