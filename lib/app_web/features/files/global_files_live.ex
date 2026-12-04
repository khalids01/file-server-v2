defmodule AppWeb.GlobalFilesLive do
  @moduledoc "Owner-scoped files across every application, with search, filters and mutations."
  use AppWeb, :live_view
  import AppWeb.FileComponents
  alias App.Applications.Application
  alias App.Storage
  alias App.Storage.StoredFile
  on_mount {AppWeb.LiveUserAuth, :live_user_required}

  def mount(_, _, socket) do
    if connected?(socket), do: App.DashboardNotifier.subscribe(socket.assigns.current_user.id)

    {:ok,
     assign(socket,
       selected_files: MapSet.new(),
       bulk_dialog: nil,
       show_upload: false,
       upload_app: "",
       upload_notice: nil,
       upload_results: [],
       refresh_pending: nil,
       applications: [],
       app_labels: %{},
       files: [],
       file_view: "list",
       file_search: "",
       file_sort: "newest",
       file_page: 1,
       file_tags: [],
       file_app: "",
       file_total: 0,
       file_pages: 1,
       file_prev: nil,
       file_next: nil,
       file_variant: "display_webp",
       file_details: nil,
       deleting_file: nil,
       editing_file: nil,
       file_tags_input: ""
     )
     |> allow_upload(:documents,
       accept: :any,
       max_entries: 5,
       max_file_size: Storage.max_file_size()
     )}
  end

  def handle_params(params, _, socket) do
    # Navigation params always win. Invalidate any debounced refresh token so its
    # scheduled message cannot later clobber the freshly applied navigation state.
    {:noreply,
     socket
     |> assign(
       selected_files: MapSet.new(),
       bulk_dialog: nil,
       refresh_pending: nil,
       file_view: if(params["view"] == "grid", do: "grid", else: "list"),
       file_search: file_param(params["search"], 200),
       file_sort: if(params["sort"] in Storage.file_sorts(), do: params["sort"], else: "newest"),
       file_page: page_param(params["page"]),
       file_tags: file_tags_param(params),
       file_app: app_param(params["app"])
     )
     |> load_applications()
     |> load_files()}
  end

  def handle_info(:dashboard_changed, socket) do
    if socket.assigns.refresh_pending do
      {:noreply, socket}
    else
      token = make_ref()
      Process.send_after(self(), {:refresh_files, token}, 25)
      {:noreply, assign(socket, refresh_pending: token)}
    end
  end

  def handle_info({:refresh_files, token}, socket) do
    if socket.assigns.refresh_pending == token do
      socket = assign(socket, refresh_pending: nil)

      case App.Accounts.active_user(socket.assigns.current_user) do
        nil ->
          {:noreply, redirect(socket, to: ~p"/sign-in")}

        user ->
          {:noreply,
           socket
           |> assign(current_user: user)
           |> load_applications()
           |> load_files()
           |> refresh_open_details()}
      end
    else
      {:noreply, socket}
    end
  end

  def handle_event("open_upload", _, socket),
    do: {:noreply, assign(socket, show_upload: true, upload_results: [], upload_notice: nil)}

  def handle_event("validate_files", params, socket),
    do:
      {:noreply,
       assign(socket,
         upload_app: app_param(Map.get(params, "application_id", socket.assigns.upload_app)),
         upload_notice: nil
       )}

  def handle_event("cancel_upload", %{"ref" => ref}, socket) do
    if Enum.any?(socket.assigns.uploads.documents.entries, &(&1.ref == ref)),
      do:
        {:noreply, socket |> cancel_upload(:documents, ref) |> AppWeb.UploadHelpers.discard(ref)},
      else: {:noreply, socket}
  end

  def handle_event("upload_files", params, socket) do
    {_done, pending} = uploaded_entries(socket, :documents)

    with true <- pending == [],
         {:ok, id} <- Ecto.UUID.cast(Map.get(params, "application_id", socket.assigns.upload_app)),
         {:ok, %Application{} = app} <-
           Ash.get(Application, id, actor: socket.assigns.current_user) do
      {socket, _results} =
        AppWeb.UploadHelpers.store(socket, fn path, entry ->
          Storage.upload(
            socket.assigns.current_user,
            app.id,
            path,
            entry.client_name,
            entry.client_type
          )
        end)

      {:noreply, socket |> assign(upload_app: app.id) |> load_files()}
    else
      _ ->
        {:noreply,
         put_flash(
           socket,
           :error,
           "Choose one of your applications and wait for uploads to finish."
         )}
    end
  end

  def handle_event("file_variant", %{"name" => name}, socket) do
    file = socket.assigns.file_details

    if file && Enum.any?(AppWeb.FileComponents.file_versions(file), &(&1.name == name)),
      do: {:noreply, assign(socket, file_variant: name)},
      else: {:noreply, socket}
  end

  def handle_event("toggle_file", %{"id" => id}, socket) do
    if Enum.any?(socket.assigns.files, &(&1.id == id)) do
      selected = socket.assigns.selected_files

      selected =
        if MapSet.member?(selected, id),
          do: MapSet.delete(selected, id),
          else: MapSet.put(selected, id)

      {:noreply,
       socket
       |> assign(selected_files: selected)
       |> stream(:files, socket.assigns.files, reset: true)}
    else
      {:noreply, socket}
    end
  end

  def handle_event("select_page", _, socket),
    do:
      {:noreply,
       socket
       |> assign(selected_files: MapSet.new(Enum.map(socket.assigns.files, & &1.id)))
       |> stream(:files, socket.assigns.files, reset: true)}

  def handle_event("clear_selection", _, socket),
    do:
      {:noreply,
       socket
       |> assign(selected_files: MapSet.new())
       |> stream(:files, socket.assigns.files, reset: true)}

  def handle_event("open_bulk", %{"action" => action}, socket)
      when action in ["delete", "tags"] do
    {:noreply,
     assign(socket, bulk_dialog: if(MapSet.size(socket.assigns.selected_files) > 0, do: action))}
  end

  def handle_event("confirm_bulk_delete", _, %{assigns: %{bulk_dialog: "delete"}} = socket),
    do: run_global_bulk(socket, :delete)

  def handle_event(
        "bulk_tags",
        %{"mode" => mode, "tags" => tags},
        %{assigns: %{bulk_dialog: "tags"}} = socket
      )
      when mode in ["add", "remove", "replace"] do
    case parse_tags_input(tags) do
      {:ok, tags} ->
        run_global_bulk(
          socket,
          {%{"add" => :add, "remove" => :remove, "replace" => :replace}[mode], tags}
        )

      _ ->
        {:noreply, put_flash(socket, :error, "Invalid tags.")}
    end
  end

  def handle_event("filter_files", params, socket) do
    search = file_param(params["search"], 200)
    sort = if params["sort"] in Storage.file_sorts(), do: params["sort"], else: "newest"

    case parse_filter_tags(params["tags"]) do
      {:ok, tags} ->
        {:noreply,
         push_patch(socket,
           to:
             files_path(
               socket.assigns.file_view,
               search,
               sort,
               app_param(params["app"]),
               1,
               tags
             )
         )}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("file_view", %{"view" => view}, socket) when view in ["grid", "list"] do
    a = socket.assigns

    {:noreply,
     push_patch(socket,
       to: files_path(view, a.file_search, a.file_sort, a.file_app, a.file_page, a.file_tags)
     )}
  end

  def handle_event("file_details", %{"id" => id}, socket) do
    case authorized_file(socket.assigns.current_user, id) do
      {:ok, file} -> {:noreply, assign(socket, file_details: file, file_variant: "display_webp")}
      _ -> {:noreply, put_flash(socket, :error, "File unavailable")}
    end
  end

  def handle_event("delete_file", %{"id" => id}, socket) do
    case authorized_file(socket.assigns.current_user, id) do
      {:ok, file} -> {:noreply, assign(socket, deleting_file: file)}
      _ -> {:noreply, put_flash(socket, :error, "File unavailable")}
    end
  end

  def handle_event("confirm_delete_file", _, %{assigns: %{deleting_file: file}} = socket)
      when not is_nil(file) do
    case Storage.delete(socket.assigns.current_user, file.id) do
      :ok ->
        {:noreply,
         socket
         |> assign(deleting_file: nil)
         |> put_flash(:info, "File deleted")
         |> load_files()}

      _ ->
        {:noreply,
         socket
         |> assign(deleting_file: nil)
         |> put_flash(:error, "Unable to delete file. Check the storage connection.")}
    end
  end

  def handle_event("edit_file_tags", %{"id" => id}, socket) do
    case authorized_file(socket.assigns.current_user, id) do
      {:ok, file} ->
        {:noreply,
         assign(socket,
           editing_file: file,
           file_tags_input: Enum.join(file.tags || [], "\n")
         )}

      _ ->
        {:noreply, put_flash(socket, :error, "File unavailable")}
    end
  end

  def handle_event("save_file_tags", params, %{assigns: %{editing_file: file}} = socket)
      when not is_nil(file) do
    case parse_tags_input(params["tags"]) do
      {:ok, tags} ->
        case Storage.change_tags(
               socket.assigns.current_user,
               file.application_id,
               file.id,
               :replace,
               tags
             ) do
          {:ok, _updated} ->
            {:noreply,
             socket
             |> assign(editing_file: nil, file_tags_input: "")
             |> put_flash(:info, "File tags updated")
             |> load_files()}

          {:error, {:invalid_tags, message}} ->
            {:noreply, put_flash(socket, :error, message)}

          _ ->
            {:noreply, put_flash(socket, :error, "Unable to update file tags.")}
        end

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("close_dialog", _, socket) do
    socket =
      if socket.assigns.show_upload do
        Enum.reduce(socket.assigns.uploads.documents.entries, socket, fn entry, acc ->
          cancel_upload(acc, :documents, entry.ref)
        end)
      else
        socket
      end

    {:noreply,
     assign(socket,
       show_upload: false,
       bulk_dialog: nil,
       file_details: nil,
       deleting_file: nil,
       editing_file: nil,
       file_tags_input: ""
     )}
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp run_global_bulk(socket, action) do
    ids = MapSet.to_list(socket.assigns.selected_files)

    if length(ids) in 1..25 do
      results =
        Enum.map(ids, fn id ->
          result =
            with {:ok, file} <- authorized_file(socket.assigns.current_user, id) do
              case action do
                :delete ->
                  Storage.delete(socket.assigns.current_user, file.id)

                {mode, tags} ->
                  case Storage.change_tags(
                         socket.assigns.current_user,
                         file.application_id,
                         file.id,
                         mode,
                         tags
                       ) do
                    {:ok, _} -> :ok
                    _ -> {:error, :unavailable}
                  end
              end
            end

          {id, result}
        end)

      failed = for {id, result} <- results, result != :ok, do: id

      {:noreply,
       socket
       |> assign(bulk_dialog: nil, selected_files: MapSet.new(failed))
       |> put_flash(
         :info,
         "#{length(ids) - length(failed)} files updated; #{length(failed)} failed."
       )
       |> load_files()
       |> refresh_open_details()}
    else
      {:noreply, put_flash(socket, :error, "Select up to 25 files on this page.")}
    end
  end

  defp load_files(socket) do
    actor = socket.assigns.current_user

    opts = [
      search: socket.assigns.file_search,
      sort: socket.assigns.file_sort,
      page: socket.assigns.file_page,
      tags: socket.assigns.file_tags
    ]

    opts =
      if socket.assigns.file_app == "",
        do: opts,
        else: Keyword.put(opts, :application_id, socket.assigns.file_app)

    case Storage.global_files_page(actor, opts) do
      %{files: _} = result ->
        clamped? = result.page != socket.assigns.file_page

        socket =
          socket
          |> assign(
            selected_files:
              MapSet.intersection(
                socket.assigns.selected_files,
                MapSet.new(Enum.map(result.files, & &1.id))
              ),
            files: result.files,
            file_total: result.total,
            file_page: result.page,
            file_pages: result.pages,
            file_search: result.search,
            file_sort: result.sort,
            file_tags: result.tags,
            file_prev:
              if(result.page > 1,
                do:
                  files_path(
                    socket.assigns.file_view,
                    result.search,
                    result.sort,
                    socket.assigns.file_app,
                    result.page - 1,
                    result.tags
                  )
              ),
            file_next:
              if(result.page < result.pages,
                do:
                  files_path(
                    socket.assigns.file_view,
                    result.search,
                    result.sort,
                    socket.assigns.file_app,
                    result.page + 1,
                    result.tags
                  )
              )
          )
          |> stream(:files, result.files, reset: true)

        if clamped? and connected?(socket) do
          push_patch(socket,
            to:
              files_path(
                socket.assigns.file_view,
                result.search,
                result.sort,
                socket.assigns.file_app,
                result.page,
                result.tags
              )
          )
        else
          socket
        end

      {:error, _} ->
        socket
        |> assign(file_tags: [], file_search: "", file_sort: "newest", file_page: 1)
        |> put_flash(:error, "Invalid file filters.")
        |> load_files()
    end
  end

  defp refresh_open_details(%{assigns: %{file_details: nil}} = socket), do: socket

  defp refresh_open_details(%{assigns: %{file_details: %{id: id}}} = socket) do
    case authorized_file(socket.assigns.current_user, id) do
      {:ok, file} -> assign(socket, file_details: file)
      _ -> assign(socket, file_details: nil)
    end
  end

  defp load_applications(socket) do
    apps =
      Application
      |> Ash.Query.sort(name: :asc)
      |> Ash.Query.limit(100)
      |> Ash.read!(actor: socket.assigns.current_user)

    assign(socket, applications: apps, app_labels: Map.new(apps, &{&1.id, &1.name}))
  end

  defp authorized_file(actor, id) when is_binary(id) do
    with {:ok, uuid} <- Ecto.UUID.cast(id),
         {:ok, %StoredFile{status: "ready"} = file} <-
           Ash.get(StoredFile, uuid, actor: actor, load: [:variants, :application]) do
      {:ok, file}
    else
      _ -> {:error, :not_found}
    end
  end

  defp authorized_file(_, _), do: {:error, :not_found}

  defp format_bytes(size) when size < 1024, do: "#{size} B"
  defp format_bytes(size) when size < 1024 * 1024, do: "#{Float.round(size / 1024, 1)} KiB"
  defp format_bytes(size), do: "#{Float.round(size / (1024 * 1024), 1)} MiB"

  defp file_param(value, max) when is_binary(value),
    do: String.trim(value) |> String.slice(0, max)

  defp file_param(_, _), do: ""

  defp page_param(value) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} when n >= 1 -> Kernel.min(n, 100_000)
      _ -> 1
    end
  end

  defp page_param(value) when is_integer(value) and value >= 1, do: Kernel.min(value, 100_000)
  defp page_param(_), do: 1

  defp app_param(value) when is_binary(value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> id
      :error -> ""
    end
  end

  defp app_param(_), do: ""

  defp file_tags_param(%{"tags[]" => tags}) when is_list(tags),
    do: Enum.filter(tags, &is_binary/1)

  defp file_tags_param(%{"tags[]" => tag}) when is_binary(tag), do: [tag]
  defp file_tags_param(%{"tags" => tags}) when is_list(tags), do: Enum.filter(tags, &is_binary/1)
  defp file_tags_param(%{"tags" => tag}) when is_binary(tag), do: [tag]
  defp file_tags_param(_), do: []

  defp parse_filter_tags(value) when is_binary(value) do
    value
    |> String.split(~r/[,\r\n]+/, trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Storage.validate_tags_filter()
  end

  defp parse_filter_tags(value), do: parse_tags_input(value)

  defp parse_tags_input(nil), do: {:ok, []}
  defp parse_tags_input(""), do: {:ok, []}

  defp parse_tags_input(value) when is_binary(value) do
    tags =
      value
      |> String.split(~r/\r?\n/, trim: false)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    Storage.validate_tags_filter(tags)
  end

  defp parse_tags_input(tags) when is_list(tags), do: Storage.validate_tags_filter(tags)
  defp parse_tags_input(_), do: {:error, "Tags must be one per line."}

  defp files_path(view, search, sort, app, page, tags) do
    params = if view == "grid", do: [{"view", "grid"}], else: []
    params = if sort != "newest", do: params ++ [{"sort", sort}], else: params
    params = if search != "", do: params ++ [{"search", search}], else: params
    params = if app != "", do: params ++ [{"app", app}], else: params
    params = if page != 1, do: params ++ [{"page", to_string(page)}], else: params
    params = params ++ Enum.map(tags, &{"tags[]", &1})

    "/dashboard/files?#{URI.encode_query(params)}"
  end
end
