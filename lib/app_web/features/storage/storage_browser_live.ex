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
       object_view: "list",
       object_search: "",
       object_sort: "name",
       show_storage: false,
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
    case Browser.drives(socket.assigns.current_user) do
      {:ok, drives} ->
        socket =
          assign(socket,
            object_view: if(params["view"] == "grid", do: "grid", else: "list"),
            object_search: search_param(params["search"]),
            object_sort: if(params["sort"] == "size", do: "size", else: "name"),
            refresh_pending: nil,
            drives: drives,
            drive_id: params["id"],
            selected_drive: Enum.find(drives, &(&1.id == params["id"])),
            prefix: if(is_binary(params["prefix"]), do: params["prefix"], else: ""),
            cursor: params["cursor"],
            page: nil,
            error: nil
          )

        {:noreply, load_page(socket)}

      _ ->
        {:noreply, assign(socket, error: "Storage is unavailable.")}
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

  def handle_event("close_storage", _, socket) do
    {:noreply,
     assign(socket,
       show_storage: false,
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

  def handle_event("filter_objects", params, socket) do
    query = [
      prefix: socket.assigns.prefix,
      view: if(params["view"] == "grid", do: "grid", else: "list"),
      search: search_param(params["search"]),
      sort: if(params["sort"] == "size", do: "size", else: "name")
    ]

    {:noreply,
     push_patch(socket,
       to:
         socket.assigns.browser_base <>
           "/" <> socket.assigns.drive_id <> "?" <> URI.encode_query(query)
     )}
  end

  def handle_event("refresh", _, socket), do: {:noreply, load_page(socket)}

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
            {:noreply, socket |> assign(current_user: user, drives: drives) |> load_page()}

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

          _ ->
            {:noreply,
             assign(socket,
               page: nil,
               loading: false,
               error:
                 "Unable to list this drive. For S3, check the endpoint, bucket, region and ListBucket permission."
             )}
        end

      true ->
        {:noreply, socket}
    end
  end

  def handle_async(:browse, {:exit, _}, socket),
    do: {:noreply, assign(socket, loading: false, error: "Unable to browse this drive.")}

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

  defp image_entry?(entry),
    do: String.downcase(Path.extname(entry.name)) in [".png", ".jpg", ".jpeg", ".gif", ".webp"]

  defp parent(prefix) do
    parts = prefix |> String.split("/", trim: true) |> Enum.drop(-1)
    if parts == [], do: "", else: Enum.join(parts, "/") <> "/"
  end
end
