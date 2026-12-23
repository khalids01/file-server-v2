defmodule AppWeb.StorageBrowserLive do
  use AppWeb, :live_view
  alias App.Storage.Browser
  on_mount {AppWeb.LiveUserAuth, :live_user_required}

  def mount(_, _, socket) do
    if connected?(socket), do: App.DashboardNotifier.subscribe(socket.assigns.current_user.id)

    {:ok,
     assign(socket,
       section: if(socket.assigns.live_action == :files_buckets, do: "Files", else: "Storage"),
       browser_base:
         if(socket.assigns.live_action == :files_buckets,
           do: "/dashboard/files/buckets",
           else: "/dashboard/storage"
         ),
       image_preview: nil,
       location: nil,
       object_view: "list",
       object_search: "",
       object_sort: "name",
       show_storage: false,
       rotating_storage: nil,
       storage_error: nil,
       storage_form: to_form(%{}, as: :storage),
       refresh_pending: nil,
       drives: [],
       page: nil,
       error: nil,
       loading: false,
       drive_id: nil,
       selected_drive: nil,
       prefix: "",
       cursor: nil
     )}
  end

  def handle_params(params, _, socket) do
    prefix = if is_binary(params["prefix"]), do: params["prefix"], else: ""
    location = {params["id"], prefix, params["cursor"]}

    socket =
      assign(socket,
        object_view: if(params["view"] == "grid", do: "grid", else: "list"),
        object_search: search_param(params["search"]),
        object_sort: if(params["sort"] == "size", do: "size", else: "name")
      )

    # Presentation changes use the already loaded page; only navigation fetches S3.
    if socket.assigns.location == location do
      {:noreply, socket}
    else
      case Browser.drives(socket.assigns.current_user) do
        {:ok, drives} ->
          socket =
            assign(socket,
              location: location,
              refresh_pending: nil,
              drives: drives,
              drive_id: params["id"],
              selected_drive: Enum.find(drives, &(&1.id == params["id"])),
              prefix: prefix,
              cursor: params["cursor"],
              page: nil,
              image_preview: nil,
              error: nil
            )

          {:noreply, load_page(socket)}

        _ ->
          {:noreply, assign(socket, error: "Storage is unavailable.")}
      end
    end
  end

  def handle_event("new_storage", _, socket) do
    {:noreply,
     assign(socket,
       show_storage: true,
       storage_error: nil,
       storage_form: to_form(%{}, as: :storage)
     )}
  end

  def handle_event("rotate_storage", %{"id" => id}, socket) do
    drive =
      Enum.find(socket.assigns.drives, &(&1.id == id and &1.type == :s3 and !&1.server_managed?))

    {:noreply, assign(socket, rotating_storage: drive, storage_error: nil)}
  end

  def handle_event("save_rotation", %{"storage" => attrs}, socket) do
    case socket.assigns.rotating_storage do
      %{id: id} ->
        case App.Storage.rotate_connection_credentials(socket.assigns.current_user, id, attrs) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign(rotating_storage: nil, storage_error: nil)
             |> put_flash(:info, "Storage credentials rotated")}

          {:error, message} ->
            {:noreply, assign(socket, storage_error: message)}
        end

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("close_rotation", _, socket),
    do: {:noreply, assign(socket, rotating_storage: nil, storage_error: nil)}

  def handle_event(event, _, socket) when event in ["close_storage", "close_dialog"] do
    {:noreply,
     assign(socket,
       show_storage: false,
       rotating_storage: nil,
       image_preview: nil,
       storage_error: nil,
       storage_form: to_form(%{}, as: :storage)
     )}
  end

  def handle_event("create_storage", %{"storage" => attrs}, socket) when is_map(attrs) do
    case App.Storage.create_connection(
           socket.assigns.current_user,
           attrs
         ) do
      {:ok, connection} ->
        {:noreply,
         socket
         |> assign(
           show_storage: false,
           storage_error: nil,
           storage_form: to_form(%{}, as: :storage)
         )
         |> put_flash(:info, "S3 connection saved. Opening its bucket files…")
         |> push_navigate(to: socket.assigns.browser_base <> "/" <> connection.id)}

      {:error, reason} ->
        values = Map.take(attrs, ~w(name endpoint bucket region))

        {:noreply,
         assign(socket,
           storage_form: to_form(values, as: :storage),
           storage_error:
             if(is_binary(reason),
               do: reason,
               else: "Unable to save the connection. Check its fields."
             )
         )}
    end
  end

  def handle_event("choose_drive", %{"drive" => id}, socket) do
    if Enum.any?(socket.assigns.drives, &(&1.id == id)),
      do: {:noreply, push_navigate(socket, to: browse_path(socket.assigns.browser_base, id, ""))},
      else: {:noreply, put_flash(socket, :error, "Choose one of your drives or buckets.")}
  end

  def handle_event("object_view", %{"view" => view}, socket) when view in ["list", "grid"] do
    {:noreply,
     patch_browser(socket, view, socket.assigns.object_search, socket.assigns.object_sort)}
  end

  def handle_event("filter_objects", params, socket) do
    {:noreply,
     patch_browser(
       socket,
       socket.assigns.object_view,
       search_param(params["search"]),
       if(params["sort"] == "size", do: "size", else: "name")
     )}
  end

  def handle_event("preview_image", %{"name" => name}, socket) do
    page = socket.assigns.page
    entry = if page, do: Enum.find(page.entries, &(&1.name == name))

    if page && page.drive.type == :s3 && entry && image_entry?(entry) do
      versions =
        Enum.map(image_versions(entry), fn version ->
          version
          |> Map.put(:preview_url, object_url(socket.assigns.current_user, page, version, true))
          |> Map.put(:download_url, object_url(socket.assigns.current_user, page, version))
        end)

      {:noreply,
       assign(socket, image_preview: %{entry: entry, active: hd(versions), versions: versions})}
    else
      {:noreply, socket}
    end
  end

  def handle_event("image_version", %{"name" => name}, socket) do
    preview = socket.assigns.image_preview
    version = if preview, do: Enum.find(preview.versions, &(&1.name == name))

    if version,
      do: {:noreply, assign(socket, image_preview: %{preview | active: version})},
      else: {:noreply, socket}
  end

  def handle_event("refresh", _, socket),
    do: {:noreply, socket |> assign(image_preview: nil) |> load_page()}

  def handle_info(:dashboard_changed, socket) do
    if socket.assigns.refresh_pending do
      {:noreply, socket}
    else
      token = make_ref()
      Process.send_after(self(), {:refresh_storage, token}, 25)
      {:noreply, assign(socket, refresh_pending: token)}
    end
  end

  def handle_info({:refresh_storage, token}, %{assigns: %{refresh_pending: token}} = socket) do
    socket = assign(socket, refresh_pending: nil)

    case App.Accounts.active_user(socket.assigns.current_user) do
      nil ->
        {:noreply, redirect(socket, to: ~p"/sign-in")}

      user ->
        case Browser.drives(user) do
          {:ok, drives} ->
            {:noreply,
             socket
             |> assign(
               current_user: user,
               drives: drives,
               selected_drive: Enum.find(drives, &(&1.id == socket.assigns.drive_id))
             )
             |> load_page()}

          _ ->
            {:noreply, assign(socket, error: "Storage is unavailable.")}
        end
    end
  end

  def handle_info({:refresh_storage, _}, socket), do: {:noreply, socket}

  def handle_async(:browse, {:ok, {id, prefix, cursor, result}}, socket) do
    cond do
      is_nil(App.Accounts.active_user(socket.assigns.current_user)) ->
        {:noreply, redirect(socket, to: ~p"/sign-in")}

      {id, prefix, cursor} ==
          {socket.assigns.drive_id, socket.assigns.prefix, socket.assigns.cursor} ->
        case result do
          {:ok, page} ->
            {:noreply, assign(socket, page: page, loading: false, error: nil)}

          {:error, reason} ->
            {:noreply, assign(socket, loading: false, error: browse_error(reason))}
        end

      true ->
        {:noreply, socket}
    end
  end

  def handle_async(:browse, {:exit, _}, socket),
    do: {:noreply, assign(socket, loading: false, error: "Unable to browse this drive.")}

  defp patch_browser(socket, view, search, sort) do
    push_patch(socket,
      to:
        browse_path(
          socket.assigns.browser_base,
          socket.assigns.drive_id,
          socket.assigns.prefix,
          socket.assigns.cursor,
          %{view: view, search: search, sort: sort}
        )
    )
  end

  defp browse_error(:timeout), do: "The storage provider timed out after a retry. Try refreshing."
  defp browse_error(:connection), do: "Unable to connect to the storage provider. Try refreshing."

  defp browse_error(:provider),
    do: "The storage provider is temporarily unavailable. Try refreshing."

  defp browse_error(:forbidden),
    do: "Storage access was denied. Check the keys, region and ListBucket permission."

  defp browse_error(:not_found), do: "Bucket not found. Check the bucket name and endpoint."

  defp browse_error(_),
    do: "Unable to list this drive. Check the storage configuration and try refreshing."

  defp breadcrumbs(prefix) do
    prefix
    |> String.split("/", trim: true)
    |> Enum.map_reduce("", fn part, parent ->
      path = parent <> part <> "/"
      {{part, path}, path}
    end)
    |> elem(0)
  end

  defp load_page(%{assigns: %{drive_id: nil}} = socket),
    do: assign(socket, page: nil, loading: false)

  defp load_page(socket) do
    actor = socket.assigns.current_user
    id = socket.assigns.drive_id
    prefix = socket.assigns.prefix
    cursor = socket.assigns.cursor

    socket
    |> cancel_async(:browse)
    |> assign(loading: true, error: nil)
    |> start_async(:browse, fn ->
      {id, prefix, cursor, Browser.browse(actor, id, prefix, cursor)}
    end)
  end

  defp browse_path(base, id, prefix, cursor \\ nil, opts \\ %{}) do
    base <>
      "/" <>
      URI.encode(id, &URI.char_unreserved?/1) <>
      "?" <>
      URI.encode_query(
        Enum.reject([prefix: prefix, cursor: cursor] ++ Map.to_list(opts), fn {_, v} ->
          v in [nil, ""]
        end)
      )
  end

  defp object_url(actor, page, entry, preview \\ false) do
    token = Browser.object_token(actor, page.drive.id, page.object_prefix, entry)

    ~p"/storage/#{page.drive.id}/object?#{[token: token, preview: if(preview, do: "1", else: "0")]}"
  end

  defp visible_entries(page, search, sort) do
    entries =
      Enum.filter(
        page.entries,
        &String.contains?(String.downcase(&1.name), String.downcase(search))
      )

    if sort == "size",
      do: Enum.sort_by(entries, & &1.size, :desc),
      else: Enum.sort_by(entries, &String.downcase(&1.name))
  end

  defp search_param(value) when is_binary(value), do: String.slice(value, 0, 200)
  defp search_param(_), do: ""

  defp image_versions(entry) do
    [
      Map.put_new(
        entry,
        :label,
        "Image · " <>
          (entry.name |> Path.extname() |> String.trim_leading(".") |> String.upcase())
      )
      | Map.get(entry, :variants, [])
    ]
  end

  defp previewable?(entry),
    do:
      image_entry?(entry) and String.downcase(Path.extname(entry.name)) != ".avif" and
        entry.size <= min(10 * 1024 * 1024, App.Storage.max_file_size())

  defp preview_notice(entry) do
    if String.downcase(Path.extname(entry.name)) == ".avif",
      do: "This format has no browser preview. Download it to view.",
      else: "This image exceeds the preview limit. Download it to view."
  end

  defp format_bytes(size) when size < 1024, do: "#{size} B"
  defp format_bytes(size) when size < 1024 * 1024, do: "#{Float.round(size / 1024, 1)} KB"
  defp format_bytes(size), do: "#{Float.round(size / (1024 * 1024), 1)} MB"

  defp image_entry?(entry),
    do:
      String.downcase(Path.extname(entry.name)) in [
        ".png",
        ".jpg",
        ".jpeg",
        ".gif",
        ".webp",
        ".avif"
      ]
end
