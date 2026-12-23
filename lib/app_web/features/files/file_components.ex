defmodule AppWeb.FileComponents do
  @moduledoc "Reusable private file previews and download-link controls."
  use Phoenix.Component
  import AppWeb.UI.Button
  import AppWeb.UI.Icon
  alias AppWeb.MediaPreview

  attr :file, :map, required: true
  attr :view, :string, default: "list"

  def file_media(assigns) do
    assigns =
      assign(
        assigns,
        :thumbnail?,
        Enum.any?(assigns.file.variants, &(&1.name == "thumbnail" and &1.status == "ready"))
      )

    ~H"""
    <button
      type="button"
      phx-click="file_details"
      phx-value-id={@file.id}
      aria-label={"View " <> @file.filename}
      class={
        if @view == "grid",
          do: "block w-full rounded-lg focus-visible:outline-2 focus-visible:outline-ring",
          else: "shrink-0 rounded-md focus-visible:outline-2 focus-visible:outline-ring"
      }
    >
      <img
        :if={@thumbnail?}
        src={"/files/#{@file.id}/variants/thumbnail"}
        alt={@file.filename}
        loading="lazy"
        class={
          if @view == "grid",
            do: "h-40 w-full rounded-lg border border-border bg-muted/20 object-contain",
            else: "h-12 w-12 shrink-0 rounded-md border border-border object-cover"
        }
      />
      <div
        :if={!@thumbnail?}
        class={
          if @view == "grid",
            do: "flex h-40 w-full items-center justify-center rounded-lg bg-muted/50",
            else: "flex size-12 shrink-0 items-center justify-center rounded-md bg-muted"
        }
        aria-hidden="true"
      >
        <.icon
          name={
            case MediaPreview.kind(@file) do
              :image -> "hero-photo"
              :video -> "hero-film"
              :audio -> "hero-musical-note"
              _ -> "hero-document"
            end
          }
          class="size-8 text-muted-foreground"
        />
      </div>
    </button>
    """
  end

  attr :file, :map, required: true
  attr :selected, :string, default: "display_webp"

  def file_gallery(assigns) do
    versions = file_versions(assigns.file)
    active = Enum.find(versions, &(&1.name == assigns.selected)) || List.first(versions)

    assigns =
      assign(assigns,
        versions: versions,
        active: active,
        media_kind: MediaPreview.kind(assigns.file)
      )

    ~H"""
    <div :if={@active} id="file-image-gallery" class="mb-5 space-y-4">
      <img
        :if={@active.preview?}
        src={@active.url}
        alt={@file.filename}
        class="max-h-[45dvh] w-full rounded-lg bg-muted/30 object-contain"
      />
      <p
        :if={!@active.preview?}
        class="rounded-lg bg-muted/30 p-8 text-center text-sm text-muted-foreground"
      >
        Preview unavailable for this version. Choose an optimized version below or download it.
      </p>
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div>
          <p class="text-sm font-medium">{@active.label}</p><p class="text-xs text-muted-foreground">
            {file_bytes(@active.size)}{if @active.width,
              do: " · #{@active.width} × #{@active.height} px"}
          </p>
        </div>
        <.button href={@active.download} variant="outline" aria-label={"Download " <> @active.label}><.icon name="hero-arrow-down-tray" />Download version</.button>
      </div>
      <div
        id="file-image-versions"
        class="grid grid-cols-2 gap-2 sm:grid-cols-5"
        role="group"
        aria-label="Image versions"
      >
        <button
          :for={version <- @versions}
          type="button"
          phx-click="file_variant"
          phx-value-name={version.name}
          aria-pressed={to_string(@active.name == version.name)}
          class={[
            "min-w-0 rounded-lg border p-2 text-left hover:bg-muted/40 focus-visible:outline-2 focus-visible:outline-ring",
            if(@active.name == version.name, do: "border-primary bg-primary/5", else: "border-border")
          ]}
        >
          <span class="block truncate text-xs font-medium">{version.label}</span>
          <span class="block text-xs text-muted-foreground">{file_bytes(version.size)}</span>
          <span
            :if={version.name != "original" && version.size < @file.size}
            class="block text-xs text-primary"
          >{round((1 - version.size / @file.size) * 100)}% smaller</span>
        </button>
      </div>
    </div>
    <div :if={@media_kind in [:video, :audio]} id="file-playback" class="mb-5 space-y-2">
      <video
        :if={@media_kind == :video}
        src={"/files/#{@file.id}/preview"}
        controls
        playsinline
        preload="metadata"
        class="max-h-[45dvh] w-full rounded-lg bg-black"
        aria-label={@file.filename}
      />
      <audio
        :if={@media_kind == :audio}
        src={"/files/#{@file.id}/preview"}
        controls
        preload="metadata"
        class="w-full"
        aria-label={@file.filename}
      />
      <p class="text-xs text-muted-foreground">
        If your browser cannot play this file, download the original.
      </p>
    </div>
    <div
      :if={!@active && @media_kind not in [:video, :audio]}
      class="mb-5 flex h-32 items-center justify-center rounded-lg bg-muted"
    >
      <.icon name="hero-document" class="size-12 text-muted-foreground" />
    </div>
    """
  end

  def file_versions(file) do
    if MediaPreview.kind(file) == :image do
      original = %{
        name: "original",
        label: "Primary",
        size: file.size,
        width: file.width,
        height: file.height,
        preview?: MediaPreview.image_previewable?(file.size),
        url: "/files/#{file.id}/preview",
        download: "/files/#{file.id}/download"
      }

      variants =
        file.variants
        |> Enum.filter(&(&1.status == "ready"))
        |> Enum.map(fn variant ->
          %{
            name: variant.name,
            label:
              %{
                "thumbnail" => "Thumbnail WebP",
                "thumbnail_original" => "Thumbnail",
                "display" => "Display",
                "display_webp" => "Display WebP",
                "display_jpeg" => "Display JPEG"
              }[variant.name] || variant.name,
            size: variant.size,
            width: variant.width,
            height: variant.height,
            preview?: true,
            url: "/files/#{file.id}/variants/#{variant.name}",
            download: "/files/#{file.id}/variants/#{variant.name}?download=1"
          }
        end)

      order = %{
        "display" => 0,
        "display_jpeg" => 0,
        "display_webp" => 1,
        "thumbnail_original" => 2,
        "thumbnail" => 3
      }

      [original | Enum.sort_by(variants, &Map.get(order, &1.name, 4))]
    else
      []
    end
  end

  defp file_bytes(size) when size < 1024, do: "#{size} B"
  defp file_bytes(size) when size < 1024 * 1024, do: "#{Float.round(size / 1024, 1)} KiB"
  defp file_bytes(size), do: "#{Float.round(size / (1024 * 1024), 1)} MiB"

  attr :file, :map, required: true

  def private_download_link(assigns) do
    ~H"""
    <.button
      id={"copy-download-#{@file.id}"}
      type="button"
      variant="outline"
      phx-hook="Clipboard"
      phx-update="ignore"
      data-download-path={"/files/#{@file.id}/download"}
      title="Private link: recipient must sign in with access to this file"
    >
      <span role="status" aria-live="polite">Copy private link</span>
    </.button>
    """
  end
end
