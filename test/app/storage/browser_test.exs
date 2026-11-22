defmodule App.Storage.BrowserTest do
  use AppWeb.ConnCase, async: false
  import App.AuthHelpers
  import Phoenix.LiveViewTest
  alias App.Storage
  alias App.Storage.Browser

  setup %{conn: conn} do
    root = Path.join(System.tmp_dir!(), "serve-browser-#{Ecto.UUID.generate()}")
    previous = Application.get_env(:app, :local_storage_path)
    options = Application.get_env(:app, :storage_s3_request_options)
    Application.put_env(:app, :local_storage_path, root)
    Application.put_env(:app, :storage_s3_request_options, plug: {Req.Test, :browser_s3})
    File.mkdir_p!(root)
    source = Path.join(root, "source.txt")
    File.write!(source, "test bytes")
    owner = user("browser-#{Ecto.UUID.generate()}@example.com")

    app =
      Ash.create!(App.Applications.Application, %{name: "Browser app", slug: "browser"},
        actor: owner
      )

    {:ok, file} = Storage.upload(owner, app.id, source, "hello.txt", "text/plain")

    {:ok, connection} =
      Storage.create_connection(owner, app.id, %{
        "name" => "IDrive fixture",
        "endpoint" => "https://s3.ap-northeast-1.idrivee2.com",
        "region" => "ap-northeast-1",
        "bucket" => "browser-fixture",
        "access_key_id" => "fixture-key",
        "secret_access_key" => "fixture-secret"
      })

    login =
      conn |> init_test_session(%{}) |> AshAuthentication.Phoenix.Plug.store_in_session(owner)

    on_exit(fn ->
      Application.put_env(:app, :local_storage_path, previous)

      if options,
        do: Application.put_env(:app, :storage_s3_request_options, options),
        else: Application.delete_env(:app, :storage_s3_request_options)

      File.rm_rf!(root)
    end)

    %{root: root, owner: owner, app: app, stored_file: file, connection: connection, login: login}
  end

  defp connection_attrs do
    %{
      "name" => "New IDrive storage",
      "endpoint" => "s3.ap-northeast-1.idrivee2.com",
      "region" => "ap-northeast-1",
      "bucket" => "new-fixture",
      "access_key_id" => "new-fixture-key",
      "secret_access_key" => "new-fixture-secret"
    }
  end

  test "saving S3 while inside another drive opens the new bucket",
       c do
    Req.Test.stub(:browser_s3, fn conn ->
      assert [auth] = Plug.Conn.get_req_header(conn, "authorization")
      assert auth =~ "new-fixture-key/"
      assert URI.decode_query(conn.query_string)["prefix"] == ""

      Plug.Conn.send_resp(
        conn,
        200,
        "<ListBucketResult><Contents><Key>already-in-bucket.txt</Key><Size>4</Size></Contents></ListBucketResult>"
      )
    end)

    {:ok, view, _} = live(c.login, "/dashboard/storage/local-#{c.app.id}")
    render_async(view)
    view |> element("#storage-connect-s3") |> render_click()
    assert has_element?(view, "#storage-connect-form")
    result = view |> form("#storage-connect-form", storage: connection_attrs()) |> render_submit()
    connections = Storage.connections(c.owner, c.app.id)
    connection = Enum.find(connections, &(&1.name == "New IDrive storage"))
    assert connection
    assert connection.endpoint == "https://s3.ap-northeast-1.idrivee2.com"
    assert_redirect(view, "/dashboard/storage/#{connection.id}")
    {:ok, opened, _} = follow_redirect(result, c.login)
    render_async(opened)
    assert has_element?(opened, "#storage-objects", "already-in-bucket.txt")
    refute render(opened) =~ "new-fixture-secret"
    assert {:ok, plaintext} = App.Vault.decrypt(connection.credentials)
    assert Jason.decode!(plaintext)["secret_access_key"] == "new-fixture-secret"

    assert Ash.get!(App.Applications.Application, c.app.id, actor: c.owner).storage_connection_id ==
             nil
  end

  test "Storage connection errors preserve public fields without storing credentials", c do
    {:ok, view, _} = live(c.login, "/dashboard/storage")
    view |> element("#storage-connect-s3") |> render_click()
    attrs = Map.put(connection_attrs(), "endpoint", "http://127.0.0.1")
    view |> form("#storage-connect-form", storage: attrs) |> render_submit()
    assert has_element?(view, "#storage-connect-error")
    assert has_element?(view, "#storage-connect-dialog")

    # Native showModal() sets `open` on the client. Error patches must not remove it.
    mounted =
      view
      |> element("#storage-connect-dialog")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("dialog")
      |> LazyHTML.attribute("phx-mounted")
      |> hd()
      |> Jason.decode!()

    assert [["ignore_attrs", %{"attrs" => ["open"]}]] = mounted
    assert has_element?(view, "input[name='storage[name]'][value='New IDrive storage']")
    refute render(view) =~ "new-fixture-secret"
    assert length(Storage.connections(c.owner)) == 1
    view |> element("#storage-connect-dialog button[phx-click='close_storage']") |> render_click()
    refute has_element?(view, "#storage-connect-dialog")
  end

  test "Storage dialog close button and Escape event close without crashing", c do
    {:ok, view, _} = live(c.login, "/dashboard/storage")
    view |> element("#storage-connect-s3") |> render_click()
    view |> element("#storage-connect-dialog button[phx-click='close_dialog']") |> render_click()
    refute has_element?(view, "#storage-connect-dialog")
    view |> element("#storage-connect-s3") |> render_click()
    render_hook(view, "close_dialog", %{})
    refute has_element?(view, "#storage-connect-dialog")
    assert has_element?(view, "#storage-connect-s3")
  end

  test "S3 can be created before any application and is encrypted in the database" do
    owner = user("connect-empty-#{Ecto.UUID.generate()}@example.com")

    login =
      build_conn()
      |> init_test_session(%{})
      |> AshAuthentication.Phoenix.Plug.store_in_session(owner)

    {:ok, view, _} = live(login, "/dashboard/storage")
    view |> element("#storage-connect-s3") |> render_click()
    assert has_element?(view, "#storage-connect-form")
    refute has_element?(view, "[name='storage[application_id]']")
    view |> form("#storage-connect-form", storage: connection_attrs()) |> render_submit()
    [connection] = Storage.connections(owner)
    assert_redirect(view, "/dashboard/storage/#{connection.id}")

    [[ciphertext]] =
      App.Repo.query!("SELECT credentials FROM storage_connections WHERE id=$1", [
        Ecto.UUID.dump!(connection.id)
      ]).rows

    assert :binary.match(ciphertext, "new-fixture-secret") == :nomatch
    assert :binary.match(ciphertext, "new-fixture-key") == :nomatch

    assert Jason.decode!(App.Vault.decrypt!(ciphertext))["secret_access_key"] ==
             "new-fixture-secret"

    assert {:ok, [%{type: :s3}]} = Browser.drives(owner)
  end

  test "pending connection migration produces an actionable form error", c do
    App.Repo.query!("ALTER TABLE storage_connections ADD COLUMN application_id uuid")
    {:ok, view, _} = live(c.login, "/dashboard/storage")
    view |> element("#storage-connect-s3") |> render_click()
    view |> form("#storage-connect-form", storage: connection_attrs()) |> render_submit()
    assert has_element?(view, "#storage-connect-error", "mix ecto.migrate")
    refute render(view) =~ "new-fixture-secret"
  end

  test "Files has full bucket folder navigation, pagination and page filters", c do
    Req.Test.stub(:browser_s3, fn conn ->
      q = URI.decode_query(conn.query_string)

      body =
        case q["prefix"] do
          "" ->
            "<ListBucketResult><Contents><Key>existing.txt</Key><Size>4</Size></Contents><CommonPrefixes><Prefix>photos/</Prefix></CommonPrefixes><IsTruncated>true</IsTruncated><NextContinuationToken>page2</NextContinuationToken></ListBucketResult>"

          "photos/" ->
            "<ListBucketResult><Contents><Key>photos/old.jpg</Key><Size>4</Size></Contents></ListBucketResult>"
        end

      body =
        if q["continuation-token"] == "page2",
          do:
            "<ListBucketResult><Contents><Key>second-page.bin</Key><Size>4</Size></Contents></ListBucketResult>",
          else: body

      Plug.Conn.send_resp(conn, 200, body)
    end)

    {:ok, tracked, _} = live(c.login, "/dashboard/files")
    refute has_element?(tracked, "#files-browse-buckets")
    {:ok, view, _} = live(c.login, "/dashboard/files/buckets/#{c.connection.id}")
    render_async(view)
    assert has_element?(view, "#app-sidebar a[aria-label='Files'][aria-current='page']")
    assert has_element?(view, "#storage-objects", "existing.txt")
    assert has_element?(view, "#storage-next[href*='page2']")
    assert has_element?(view, "#storage-objects a[href*='photos']")
    view |> element("#storage-next") |> render_click()
    render_async(view)
    assert has_element?(view, "#storage-objects", "second-page.bin")
    refute has_element?(view, "#storage-objects", "existing.txt")
    render_patch(view, "/dashboard/files/buckets/#{c.connection.id}")
    render_async(view)
    view |> element("#storage-view-grid") |> render_click()
    render_hook(view, "filter_objects", %{search: "missing", sort: "name"})
    render_async(view)
    assert has_element?(view, "#bucket-filter-empty")
    render_patch(view, "/dashboard/files/buckets/#{c.connection.id}?prefix=photos%2F")
    render_async(view)
    assert has_element?(view, "#storage-objects", "old.jpg")
    assert has_element?(view, "nav[aria-label='Folder breadcrumbs'] a[title='photos']")
  end

  test "view and page filters do not refetch S3; folder navigation preserves grid", c do
    test_pid = self()

    Req.Test.stub(:browser_s3, fn conn ->
      send(test_pid, :listed)

      Plug.Conn.send_resp(
        conn,
        200,
        "<ListBucketResult><CommonPrefixes><Prefix>photos/</Prefix></CommonPrefixes><Contents><Key>note.txt</Key><Size>4</Size></Contents></ListBucketResult>"
      )
    end)

    {:ok, view, _} = live(c.login, "/dashboard/storage/#{c.connection.id}")
    render_async(view)
    assert_received :listed
    view |> element("#storage-view-grid") |> render_click()
    render_async(view)
    assert has_element?(view, "#storage-objects[data-view='grid']")
    refute_received :listed
    view |> form("#bucket-filters", %{search: "photo", sort: "name"}) |> render_change()
    render_async(view)
    refute has_element?(view, "#storage-objects", "note.txt")
    refute_received :listed
    assert has_element?(view, "#storage-objects a[href*='view=grid']", "photos/")
    assert has_element?(view, "#bucket-info-panel", c.connection.endpoint)
    assert has_element?(view, "#bucket-info-panel", c.connection.region)
    refute render(view) =~ "fixture-secret"
    refute has_element?(view, "#bucket-tracked-files")
    refute has_element?(view, "select[name='view']")
    view |> element("#storage-objects a", "photos/") |> render_click()
    render_async(view)
    assert_received :listed
    assert has_element?(view, "#storage-view-grid[aria-pressed='true']")
    assert has_element?(view, "nav[aria-label='Folder breadcrumbs'] a[title='photos']")
  end

  test "transient S3 failures retry once and discard the failed response body", c do
    attempts = start_supervised!({Agent, fn -> 0 end})

    for failure <- [:timeout, :closed, :server] do
      Agent.update(attempts, fn _ -> 0 end)

      Req.Test.stub(:browser_s3, fn conn ->
        count = Agent.get_and_update(attempts, fn count -> {count, count + 1} end)

        if count == 0 do
          if failure == :server,
            do: Plug.Conn.send_resp(conn, 503, "private failed response"),
            else: Req.Test.transport_error(conn, failure)
        else
          Plug.Conn.send_resp(
            conn,
            200,
            "<ListBucketResult><Contents><Key>recovered.txt</Key><Size>4</Size></Contents></ListBucketResult>"
          )
        end
      end)

      assert {:ok, %{entries: [%{name: "recovered.txt"}]}} =
               Browser.browse(c.owner, c.connection.id)

      assert Agent.get(attempts, & &1) == 2
    end
  end

  test "S3 retry is bounded and access denial is not retried", c do
    attempts = start_supervised!({Agent, fn -> 0 end})

    for {status, reason, count} <- [
          {503, :provider, 2},
          {403, :forbidden, 1},
          {404, :not_found, 1}
        ] do
      Agent.update(attempts, fn _ -> 0 end)

      Req.Test.stub(:browser_s3, fn conn ->
        Agent.update(attempts, &(&1 + 1))
        Plug.Conn.send_resp(conn, status, "private provider error")
      end)

      assert {:error, ^reason} = Browser.browse(c.owner, c.connection.id)
      assert Agent.get(attempts, & &1) == count
    end
  end

  test "timeouts show a retryable error without suggesting invalid credentials", c do
    Req.Test.stub(:browser_s3, &Req.Test.transport_error(&1, :timeout))
    {:ok, view, _} = live(c.login, "/dashboard/storage/#{c.connection.id}")
    render_async(view, 2000)
    assert has_element?(view, "#storage-browser-error", "timed out after a retry")
    refute has_element?(view, "#storage-browser-error", "ListBucket")

    Req.Test.stub(:browser_s3, fn conn ->
      Plug.Conn.send_resp(conn, 200, "<ListBucketResult/>")
    end)

    view |> element("#storage-refresh") |> render_click()
    render_async(view)
    refute has_element?(view, "#storage-browser-error")
    assert has_element?(view, "#storage-objects-empty", "empty")
  end

  test "bucket image family has one card and gallery switches between privately signed versions",
       c do
    names =
      Enum.map(
        ["-placeholder.jpg", "-placeholder.webp", ".jpg", ".webp"],
        &("4c189e9c0f9267c1" <> &1)
      )

    Req.Test.stub(:browser_s3, fn conn ->
      items =
        Enum.map_join(names, fn name ->
          "<Contents><Key>#{name}</Key><Size>12</Size></Contents>"
        end)

      Plug.Conn.send_resp(conn, 200, "<ListBucketResult>#{items}</ListBucketResult>")
    end)

    {:ok, view, _} = live(c.login, "/dashboard/storage/#{c.connection.id}?view=grid")
    render_async(view)

    assert has_element?(
             view,
             "#storage-objects [data-entry-name='4c189e9c0f9267c1.jpg']",
             "4 versions"
           )

    refute has_element?(view, "#storage-objects [data-entry-name$='-placeholder.jpg']")
    refute has_element?(view, "#storage-objects [data-entry-name='4c189e9c0f9267c1.webp']")
    view |> element("#storage-objects button[phx-click='preview_image']") |> render_click()
    assert has_element?(view, "#storage-image-gallery")

    assert has_element?(
             view,
             "#storage-gallery-versions button[aria-pressed='true']",
             "Original · JPG"
           )

    sources =
      view
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("#storage-gallery-versions img")
      |> LazyHTML.attribute("src")

    view
    |> element(
      "#storage-gallery-versions button[phx-value-name='4c189e9c0f9267c1-placeholder.webp']"
    )
    |> render_click()

    assert has_element?(view, "#storage-gallery-image[alt='4c189e9c0f9267c1-placeholder.webp']")

    assert sources ==
             view
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("#storage-gallery-versions img")
             |> LazyHTML.attribute("src")

    href =
      view
      |> element("#storage-gallery-download")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("a")
      |> LazyHTML.attribute("href")
      |> hd()

    token = href |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("token")

    assert {:ok, %{user_id: user_id, connection_id: id, key: "4c189e9c0f9267c1-placeholder.webp"}} =
             Phoenix.Token.verify(AppWeb.Endpoint, "bucket-object", token, max_age: 600)

    assert user_id == c.owner.id
    assert id == c.connection.id
    render_hook(view, "image_version", %{name: "../foreign.jpg"})
    assert has_element?(view, "#storage-gallery-image[alt='4c189e9c0f9267c1-placeholder.webp']")
    render_hook(view, "close_dialog", %{})
    refute has_element?(view, "#storage-image-gallery")
    render_hook(view, "preview_image", %{name: "foreign.jpg"})
    refute has_element?(view, "#storage-image-gallery")
    render_patch(view, "/dashboard/storage/#{c.connection.id}?view=list")

    assert has_element?(
             view,
             "#storage-objects[data-view='list'] [data-entry-name='4c189e9c0f9267c1.jpg']"
           )

    refute has_element?(view, "#storage-objects [data-entry-name$='-placeholder.jpg']")
  end

  test "AVIF stays grouped with download access when preview is unsupported", c do
    Req.Test.stub(:browser_s3, fn conn ->
      Plug.Conn.send_resp(
        conn,
        200,
        "<ListBucketResult><Contents><Key>aaaaaaaaaaaaaaaa.avif</Key><Size>12</Size></Contents><Contents><Key>aaaaaaaaaaaaaaaa.webp</Key><Size>12</Size></Contents></ListBucketResult>"
      )
    end)

    {:ok, view, _} = live(c.login, "/dashboard/storage/#{c.connection.id}")
    render_async(view)
    render_hook(view, "preview_image", %{name: "aaaaaaaaaaaaaaaa.avif"})
    assert has_element?(view, "#storage-image-gallery", "no browser preview")
    assert has_element?(view, "#storage-gallery-download")
    render_hook(view, "image_version", %{name: "aaaaaaaaaaaaaaaa.webp"})
    assert has_element?(view, "#storage-gallery-image[alt='aaaaaaaaaaaaaaaa.webp']")
  end

  test "gallery respects preview limits and navigation clears the selected image", c do
    Req.Test.stub(:browser_s3, fn conn ->
      Plug.Conn.send_resp(
        conn,
        200,
        "<ListBucketResult><Contents><Key>large.jpg</Key><Size>11000000</Size></Contents></ListBucketResult>"
      )
    end)

    {:ok, view, _} = live(c.login, "/dashboard/storage/#{c.connection.id}")
    render_async(view)
    render_hook(view, "preview_image", %{name: "large.jpg"})
    assert has_element?(view, "#storage-image-gallery", "exceeds the preview limit")
    refute has_element?(view, "#storage-gallery-image")
    assert has_element?(view, "#storage-gallery-download")
    render_patch(view, "/dashboard/storage")
    refute has_element?(view, "#storage-image-gallery")
  end

  test "raw bucket downloads reauthorize signed object tokens and force safe content types", c do
    Req.Test.stub(:browser_s3, fn conn ->
      assert conn.method == "GET"
      assert conn.request_path == "/browser-fixture/photos/old.txt"
      Plug.Conn.send_resp(conn, 200, "old!")
    end)

    entry = %{name: "old.txt", size: 4}
    token = Browser.object_token(c.owner, c.connection.id, "photos/", entry)
    url = "/storage/#{c.connection.id}/object?" <> URI.encode_query(token: token, preview: "1")
    conn = get(c.login, url)
    assert response(conn, 200) == "old!"
    assert get_resp_header(conn, "content-type") == ["application/octet-stream"]
    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "attachment"
    assert get_resp_header(conn, "cache-control") == ["private, no-store"]
    other = user("object-other-#{Ecto.UUID.generate()}@example.com")

    other_login =
      build_conn()
      |> init_test_session(%{})
      |> AshAuthentication.Phoenix.Plug.store_in_session(other)

    assert get(other_login, url) |> response(404)

    assert get(
             c.login,
             "/storage/#{Ecto.UUID.generate()}/object?" <> URI.encode_query(token: token)
           )
           |> response(404)

    assert get(c.login, "/storage/#{c.connection.id}/object?token=forged") |> response(404)
  end

  test "raw image preview verifies bytes and is never served as HTML", c do
    bytes = <<137, "PNG", 13, 10, 26, 10, 0, 0, 0, 0, 0, 0, 0, 0>>
    Req.Test.stub(:browser_s3, fn conn -> Plug.Conn.send_resp(conn, 200, bytes) end)

    token =
      Browser.object_token(c.owner, c.connection.id, "", %{
        name: "image.png",
        size: byte_size(bytes)
      })

    conn =
      get(
        c.login,
        "/storage/#{c.connection.id}/object?" <> URI.encode_query(token: token, preview: "1")
      )

    assert response(conn, 200) == bytes
    assert get_resp_header(conn, "content-type") == ["image/png"]
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
  end

  test "server-environment connections cannot browse or read another account namespace", c do
    previous = Application.get_env(:app, :storage_environment)
    attrs = connection_attrs()

    Application.put_env(:app, :storage_environment, %{
      "S3_ENDPOINT" => attrs["endpoint"],
      "S3_BUCKET" => attrs["bucket"],
      "S3_REGION" => attrs["region"],
      "S3_ACCESS_KEY_ID" => attrs["access_key_id"],
      "S3_SECRET_ACCESS_KEY" => attrs["secret_access_key"]
    })

    on_exit(fn ->
      if previous,
        do: Application.put_env(:app, :storage_environment, previous),
        else: Application.delete_env(:app, :storage_environment)
    end)

    {:ok, connection} = Storage.environment_connection(c.owner, c.app.id)
    calls = start_supervised!({Agent, fn -> 0 end})

    Req.Test.stub(:browser_s3, fn conn ->
      Agent.update(calls, &(&1 + 1))
      assert URI.decode_query(conn.query_string)["prefix"] == c.owner.id <> "/"

      Plug.Conn.send_resp(
        conn,
        200,
        "<ListBucketResult><Contents><Key>#{c.owner.id}/mine.txt</Key><Size>4</Size></Contents><Contents><Key>another-account/secret.txt</Key><Size>4</Size></Contents></ListBucketResult>"
      )
    end)

    assert {:ok, %{entries: [%{name: "mine.txt"}]}} = Browser.browse(c.owner, connection.id)

    token =
      Browser.object_token(c.owner, connection.id, "another-account/", %{
        name: "secret.txt",
        size: 4
      })

    assert {:error, _} = Browser.download_object(c.owner, connection.id, token)
    assert Agent.get(calls, & &1) == 1

    assert {:error, _} =
             Storage.create_connection(c.owner, Map.put(attrs, "name", "S3 from environment"))
  end

  test "provider list failure keeps the saved connection visible with a useful error", c do
    Req.Test.stub(:browser_s3, fn conn ->
      Plug.Conn.send_resp(conn, 403, "secret provider detail")
    end)

    {:ok, view, _} = live(c.login, "/dashboard/files/buckets/#{c.connection.id}")
    render_async(view)
    assert has_element?(view, "#bucket-drive-summary", "IDrive fixture")
    assert has_element?(view, "#bucket-drive-summary", "browser-fixture")
    assert has_element?(view, "#storage-browser-error", "ListBucket")
    refute render(view) =~ "secret provider detail"
    assert Enum.any?(Storage.connections(c.owner), &(&1.id == c.connection.id))
  end

  test "drive catalog and physical local listings stay owner scoped", c do
    {:ok, drives} = Browser.drives(c.owner)
    assert Enum.any?(drives, &(&1.id == c.connection.id))
    refute inspect(drives) =~ "fixture-secret"
    {:ok, page} = Browser.browse(c.owner, "local-" <> c.app.id)
    assert [%{name: name, size: 10, type: :file}] = page.entries
    assert name == c.stored_file.id
    outsider = user("outside-#{Ecto.UUID.generate()}@example.com")
    assert {:ok, []} = Browser.drives(outsider)
    assert {:error, _} = Browser.browse(outsider, c.connection.id)
    assert {:error, _} = Browser.browse(outsider, "local-" <> c.app.id)
    assert {:error, _} = Browser.browse(c.owner, "not-a-drive")
  end

  test "local browse rejects traversal and symlinks and pages actual entries", c do
    directory = Path.join([c.root, c.owner.id, c.app.id])
    File.ln_s!(System.tmp_dir!(), Path.join(directory, "escape"))

    for prefix <- ["../", "/", "x/../../", "escape/", "x\\y/", "x//"] do
      assert {:error, _} = Browser.browse(c.owner, "local-" <> c.app.id, prefix)
    end

    for i <- 1..101, do: File.write!(Path.join(directory, "object-#{i}"), "x")
    {:ok, first} = Browser.browse(c.owner, "local-" <> c.app.id)
    assert first.next_cursor == "100"
    refute Enum.any?(first.entries, &(&1.name == "escape/"))
    {:ok, second} = Browser.browse(c.owner, "local-" <> c.app.id, "", first.next_cursor)
    assert second.next_cursor == nil
    assert length(first.entries ++ second.entries) == 102
    File.mkdir_p!(Path.join(directory, "folder"))
    File.write!(Path.join(directory, "folder/nested"), "nested")

    assert {:ok, %{entries: [%{name: "nested"}]}} =
             Browser.browse(c.owner, "local-" <> c.app.id, "folder/")

    assert {:error, _} = Browser.browse(c.owner, "local-" <> c.app.id, "", "bad")
    held = c.root <> "-held"
    File.rename!(c.root, held)
    File.ln_s!(held, c.root)
    on_exit(fn -> File.rm_rf!(held) end)
    assert {:error, _} = Browser.browse(c.owner, "local-" <> c.app.id)
  end

  test "S3 lists the full connected bucket with decoded names, folders and cursor", c do
    prefix = ""

    Req.Test.stub(:browser_s3, fn conn ->
      query = URI.decode_query(conn.query_string)
      assert query["list-type"] == "2"
      assert query["prefix"] == prefix
      assert query["max-keys"] == "100"
      assert query["delimiter"] == "/"
      assert query["encoding-type"] == "url"
      assert query["continuation-token"] == "opaque=="
      assert [authorization] = Plug.Conn.get_req_header(conn, "authorization")
      assert authorization =~ "AWS4-HMAC-SHA256"

      body = """
      <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
      <Contents><Key>#{URI.encode(prefix <> "hello file.txt", &URI.char_unreserved?/1)}</Key><Size>4</Size></Contents>
      <Contents><Key>other-owner/private</Key><Size>9</Size></Contents>
      <Contents><Key>#{URI.encode(prefix <> "../escape", &URI.char_unreserved?/1)}</Key><Size>9</Size></Contents>
      <CommonPrefixes><Prefix>#{URI.encode(prefix <> "folder/", &URI.char_unreserved?/1)}</Prefix></CommonPrefixes>
      <IsTruncated>true</IsTruncated><NextContinuationToken>next==</NextContinuationToken>
      </ListBucketResult>
      """

      Plug.Conn.send_resp(conn, 200, body)
    end)

    assert {:ok, %{entries: entries, next_cursor: "next=="}} =
             Browser.browse(c.owner, c.connection.id, "", "opaque==")

    assert %{name: "hello file.txt", type: :file, size: 4} in entries
    assert %{name: "folder/", type: :folder, size: 0} in entries
    assert length(entries) == 2
  end

  test "S3 malformed, oversized, external entity and provider errors stay generic", c do
    for body <- [
          "<broken>",
          "<Other/>",
          "<!DOCTYPE x [<!ENTITY e SYSTEM 'file:///etc/passwd'>]><ListBucketResult>&e;</ListBucketResult>",
          String.duplicate("x", 1_048_577)
        ] do
      Req.Test.stub(:browser_s3, fn conn -> Plug.Conn.send_resp(conn, 200, body) end)
      assert {:error, :unavailable} = Browser.browse(c.owner, c.connection.id)
    end

    Req.Test.stub(:browser_s3, fn conn -> Plug.Conn.send_resp(conn, 403, "provider-secret") end)
    assert {:error, :forbidden} = Browser.browse(c.owner, c.connection.id)
    App.Repo.query!("UPDATE users SET banned=true WHERE id=$1", [Ecto.UUID.dump!(c.owner.id)])
    assert {:error, _} = Browser.browse(c.owner, c.connection.id)
  end

  test "Storage sidebar, cards, async local browsing and errors render safely", c do
    {:ok, view, _} = live(c.login, "/dashboard/storage")
    assert has_element?(view, "#app-sidebar a[href='/dashboard/files']")
    assert has_element?(view, "#app-sidebar a[href='/dashboard/storage']")
    assert has_element?(view, "#storage-drive-#{c.connection.id}", "IDrive fixture")
    {:ok, browser, _} = live(c.login, "/dashboard/storage/local-#{c.app.id}")
    render_async(browser)
    assert has_element?(browser, "#storage-objects", c.stored_file.id)
    refute render(browser) =~ c.root
    refute render(browser) =~ "fixture-secret"
    assert :ok = Storage.delete(c.owner, c.stored_file.id)

    case :sys.get_state(browser.pid).socket.assigns.refresh_pending do
      nil -> :ok
      token -> send(browser.pid, {:refresh_storage, token})
    end

    _ = render(browser)
    render_async(browser)
    refute has_element?(browser, "#storage-objects", c.stored_file.id)
    render_patch(browser, "/dashboard/storage/not-a-drive")
    render_async(browser)
    assert has_element?(browser, "#storage-browser-error")
  end
end
