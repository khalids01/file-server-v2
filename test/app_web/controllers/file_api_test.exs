defmodule AppWeb.FileApiTest do
  use AppWeb.ConnCase, async: false
  require Phoenix.LiveViewTest
  import App.AuthHelpers
  alias App.Applications
  alias App.Storage

  setup do
    root = Path.join(System.tmp_dir!(), "serve-api-test-" <> Ecto.UUID.generate())
    previous = Application.get_env(:app, :local_storage_path)
    Application.put_env(:app, :local_storage_path, root)

    on_exit(fn ->
      Application.put_env(:app, :local_storage_path, previous)
      File.rm_rf!(root)
    end)

    owner = user("api-#{Ecto.UUID.generate()}@example.com")

    app =
      Ash.create!(Applications.Application, %{name: "API project", slug: "api-project"},
        actor: owner
      )

    {key, token} =
      Applications.issue_key!(owner, app.id, "Manage key", [
        "files:read",
        "files:write",
        "files:delete"
      ])

    %{owner: owner, app: app, key: key, token: token}
  end

  defp authorized(token), do: build_conn() |> put_req_header("authorization", "Bearer " <> token)

  defp multipart(parts) do
    Enum.map_join(parts, "", fn {field, filename, bytes} ->
      "--serve-boundary\r\nContent-Disposition: form-data; name=\"#{field}\"" <>
        if(filename, do: "; filename=\"#{filename}\"\r\nContent-Type: text/plain", else: "") <>
        "\r\n\r\n#{bytes}\r\n"
    end) <> "--serve-boundary--\r\n"
  end

  defp upload(token, parts \\ [{"file", "hello-api.txt", "hello private API"}]) do
    authorized(token)
    |> put_req_header("content-type", "multipart/form-data; boundary=serve-boundary")
    |> post("/api/v2/files", multipart(parts))
  end

  defp upload_with_tags(token, filename, content, tags) do
    upload(token, [
      {"file", filename, content},
      {"tags", nil, Jason.encode!(tags)}
    ])
  end

  test "authenticated multipart upload, paginated list, metadata, content and delete", %{
    token: token,
    owner: owner,
    app: app
  } do
    created = upload(token) |> json_response(201)
    file = created["data"]
    id = file["id"]
    assert file["applicationId"] == app.id
    assert file["sizeBytes"] == byte_size("hello private API")
    assert file["urls"]["content"] == "/api/v2/files/#{id}/content"
    assert file["tags"] == []
    refute Map.has_key?(file, "object_key")
    refute Map.has_key?(file, "credentials")
    listing = authorized(token) |> get("/api/v2/files?limit=1&search=hello") |> json_response(200)
    assert [^file] = listing["data"]

    assert listing["pagination"] == %{
             "page" => 1,
             "limit" => 1,
             "total" => 1,
             "pages" => 1,
             "hasNext" => false,
             "hasPrev" => false
           }

    assert authorized(token) |> get("/api/v2/files/#{id}") |> json_response(200) == created
    download = authorized(token) |> get(file["urls"]["content"])
    assert response(download, 200) == "hello private API"
    assert get_resp_header(download, "cache-control") == ["private, no-store"]
    assert get_resp_header(download, "content-type") == ["application/octet-stream"]
    assert get_resp_header(download, "content-security-policy") == ["sandbox; default-src 'none'"]
    deleted = authorized(token) |> delete("/api/v2/files/#{id}") |> json_response(200)
    assert deleted == %{"data" => %{"id" => id, "deleted" => true}}
    authorized(token) |> get(file["urls"]["content"]) |> json_response(404)
    assert Storage.files(owner, app.id) == []
  end

  test "idempotency survives retries and rejects changed requests", %{
    token: token,
    owner: owner,
    app: app
  } do
    upload_request = fn bytes ->
      authorized(token)
      |> put_req_header("idempotency-key", "retry-upload-1")
      |> put_req_header("content-type", "multipart/form-data; boundary=serve-boundary")
      |> post("/api/v2/files", multipart([{"file", "idempotent.txt", bytes}]))
    end

    first = upload_request.("same bytes") |> json_response(201)
    second = upload_request.("same bytes") |> json_response(201)
    assert first["data"]["id"] == second["data"]["id"]

    assert upload_request.("changed") |> json_response(409) |> get_in(["error", "code"]) ==
             "IDEMPOTENCY_CONFLICT"

    assert length(Storage.files(owner, app.id)) == 1
    assert :ok = Storage.delete(owner, first["data"]["id"])

    assert upload_request.("same bytes") |> json_response(409) |> get_in(["error", "code"]) ==
             "IDEMPOTENCY_PENDING"
  end

  test "rename, trash and restore preserve file identity and quota", %{token: token, owner: owner} do
    file = upload(token) |> json_response(201) |> Map.fetch!("data")
    id = file["id"]

    renamed =
      authorized(token)
      |> put_req_header("content-type", "application/json")
      |> patch("/api/v2/files/#{id}", Jason.encode!(%{filename: "renamed.txt"}))
      |> json_response(200)

    assert renamed["data"]["filename"] == "renamed.txt"
    quota = App.Storage.Quota.status_for_user(owner.id)

    assert authorized(token)
           |> post("/api/v2/files/#{id}/trash")
           |> json_response(200)
           |> get_in(["data", "trashedAt"])

    assert authorized(token) |> get("/api/v2/files/#{id}") |> json_response(404)

    assert [trashed] =
             authorized(token)
             |> get("/api/v2/files/trash")
             |> json_response(200)
             |> Map.fetch!("data")

    assert trashed["id"] == id
    assert App.Storage.Quota.status_for_user(owner.id) == quota

    assert authorized(token)
           |> post("/api/v2/files/#{id}/restore")
           |> json_response(200)
           |> get_in(["data", "id"]) == id

    assert authorized(token) |> get("/api/v2/files/#{id}/content") |> response(200) ==
             "hello private API"
  end

  test "resumable upload accepts ordered chunks and finalizes once", %{token: token} do
    create =
      authorized(token)
      |> put_req_header("content-type", "application/json")
      |> post("/api/v2/uploads", Jason.encode!(%{filename: "resume.txt", size: 6}))
      |> json_response(201)

    id = create["data"]["id"]

    chunk = fn offset, bytes ->
      authorized(token)
      |> put_req_header("upload-offset", to_string(offset))
      |> put_req_header("content-type", "application/octet-stream")
      |> patch("/api/v2/uploads/#{id}", bytes)
    end

    assert chunk.(0, "abc") |> json_response(200) |> get_in(["data", "offset"]) == 3
    assert chunk.(0, "abc") |> json_response(409)
    assert chunk.(3, "def") |> json_response(200) |> get_in(["data", "offset"]) == 6
    result = authorized(token) |> post("/api/v2/uploads/#{id}/complete") |> json_response(200)
    file_id = result["data"]["fileId"]

    assert authorized(token) |> post("/api/v2/uploads/#{id}/complete") |> json_response(200) ==
             result

    assert authorized(token) |> get("/api/v2/files/#{file_id}/content") |> response(200) ==
             "abcdef"
  end

  test "file activity records completed uploads and excludes unrelated application events", %{
    token: token
  } do
    file = upload(token) |> json_response(201) |> Map.fetch!("data")
    events = authorized(token) |> get("/api/v2/application/activity") |> json_response(200)

    assert Enum.any?(
             events["data"],
             &(&1["resourceId"] == file["id"] and &1["action"] == "uploaded")
           )

    assert Enum.all?(events["data"], &(&1["resourceType"] == "file"))
  end

  test "same-owner applications cannot list, read, download or delete each other's files", %{
    token: token,
    owner: owner
  } do
    id = (upload(token) |> json_response(201))["data"]["id"]

    other_app =
      Ash.create!(Applications.Application, %{name: "Other project", slug: "other-project"},
        actor: owner
      )

    {_, other_token} =
      Applications.issue_key!(owner, other_app.id, "Other key", ["files:read", "files:delete"])

    assert (authorized(other_token) |> get("/api/v2/files") |> json_response(200))["data"] == []

    for suffix <- ["", "/content"] do
      assert (authorized(other_token)
              |> get("/api/v2/files/#{id}#{suffix}")
              |> json_response(404))["error"]["code"] == "FILE_NOT_FOUND"
    end

    authorized(other_token) |> delete("/api/v2/files/#{id}") |> json_response(404)

    assert (authorized(token) |> get("/api/v2/files/#{id}") |> json_response(200))["data"]["id"] ==
             id

    assert upload(token, [{"file", "bad.txt", "data"}, {"applicationId", nil, other_app.id}])
           |> json_response(400)
  end

  test "scopes are enforced independently and credentials stay server-side", %{
    token: token,
    owner: owner,
    app: app
  } do
    {_, read} = Applications.issue_key!(owner, app.id, "Read key", ["files:read"])
    {_, write} = Applications.issue_key!(owner, app.id, "Write key", ["files:write"])
    assert (upload(read) |> json_response(403))["error"]["code"] == "INSUFFICIENT_SCOPE"
    id = (upload(write) |> json_response(201))["data"]["id"]
    authorized(write) |> get("/api/v2/files") |> json_response(403)
    authorized(read) |> delete("/api/v2/files/#{id}") |> json_response(403)

    authorized(token)
    |> put_req_header("origin", "https://example.com")
    |> get("/api/v2/files")
    |> json_response(403)

    authorized(token)
    |> put_req_header("sec-fetch-site", "same-origin")
    |> get("/api/v2/files")
    |> json_response(403)

    authorized(read)
    |> put_req_header("sec-fetch-site", "same-origin")
    |> put_req_header("x-file-server-docs", "scalar")
    |> get("/api/v2/files")
    |> json_response(200)

    authorized(read)
    |> put_req_header("origin", "https://example.com")
    |> put_req_header("sec-fetch-site", "same-origin")
    |> put_req_header("x-file-server-docs", "scalar")
    |> get("/api/v2/files")
    |> json_response(403)

    build_conn()
    |> put_req_header("sec-fetch-site", "same-origin")
    |> put_req_header("x-file-server-docs", "scalar")
    |> get("/api/v2/files")
    |> json_response(401)

    build_conn() |> get("/api/v2/files?api_key=#{token}") |> json_response(401)

    assert build_conn()
           |> put_req_header("x-api-key", read)
           |> get("/api/v2/files")
           |> json_response(200)

    assert authorized(token) |> get("/files/#{id}/download") |> redirected_to() == "/sign-in"
  end

  test "revoked, expired and banned credentials stop working immediately", %{
    owner: owner,
    app: app,
    key: key,
    token: token
  } do
    Ash.update!(key, %{}, action: :revoke, actor: owner)
    authorized(token) |> get("/api/v2/files") |> json_response(401)

    {expired, expired_token} =
      Applications.issue_key!(owner, app.id, "Expired key", ["files:read"])

    App.Repo.query!(
      "UPDATE application_keys SET expires_at=now()-interval '1 minute' WHERE id=$1",
      [Ecto.UUID.dump!(expired.id)]
    )

    authorized(expired_token) |> get("/api/v2/files") |> json_response(401)
    {_, valid} = Applications.issue_key!(owner, app.id, "Active key", ["files:read"])
    authorized(valid) |> get("/api/v2/files") |> json_response(200)
    Ash.update!(owner, %{}, action: :ban, authorize?: false)
    authorized(valid) |> get("/api/v2/files") |> json_response(401)
  end

  test "authentication runs before malformed or oversized bodies are parsed", %{token: token} do
    build_conn()
    |> put_req_header("content-type", "multipart/form-data; boundary=bad")
    |> put_req_header("content-length", "999999999")
    |> post("/api/v2/files", "malformed")
    |> json_response(401)

    authorized(token)
    |> put_req_header("content-type", "multipart/form-data; boundary=bad")
    |> put_req_header("content-length", "999999999")
    |> post("/api/v2/files", "malformed")
    |> json_response(413)

    authorized(token)
    |> put_req_header("content-type", "application/json")
    |> post("/api/v2/files", "{}")
    |> json_response(415)
  end

  test "pagination has stable boundaries and accurate totals", %{token: token} do
    for name <- ["alpha.txt", "bravo.txt", "charlie.txt"],
        do: upload(token, [{"file", name, name}]) |> json_response(201)

    first = authorized(token) |> get("/api/v2/files?limit=2") |> json_response(200)
    second = authorized(token) |> get("/api/v2/files?limit=2&page=2") |> json_response(200)
    assert length(first["data"]) == 2
    assert length(second["data"]) == 1
    assert first["pagination"]["total"] == 3
    assert first["pagination"]["hasNext"]
    assert second["pagination"]["hasPrev"]
    refute second["pagination"]["hasNext"]

    assert MapSet.disjoint?(
             MapSet.new(first["data"], & &1["id"]),
             MapSet.new(second["data"], & &1["id"])
           )
  end

  test "key request limits return JSON and a retry header", %{token: token, key: key} do
    for _ <- 1..120, do: assert(App.Accounts.RateLimit.allow_api_key?(key.id))
    conn = authorized(token) |> get("/api/v2/files")
    assert json_response(conn, 429)["error"]["code"] == "RATE_LIMITED"
    assert get_resp_header(conn, "retry-after") == ["60"]
  end

  test "invalid input, duplicate files and size limits return JSON without storing metadata", %{
    token: token,
    owner: owner,
    app: app
  } do
    previous = Application.get_env(:app, :max_file_size)
    Application.put_env(:app, :max_file_size, 4)
    on_exit(fn -> Application.put_env(:app, :max_file_size, previous) end)
    assert upload(token, [{"file", "large.txt", "12345"}]) |> json_response(413)
    assert upload(token, [{"file", "empty.txt", ""}]) |> json_response(400)

    assert upload(token, [{"file", "one.txt", "1"}, {"file", "two.txt", "2"}])
           |> json_response(400)

    for query <- [
          "page=0",
          "limit=101",
          "page[]=1",
          "applicationId=#{app.id}",
          "tags=bad",
          "tags[]="
        ] do
      authorized(token) |> get("/api/v2/files?#{query}") |> json_response(400)
    end

    authorized(token) |> get("/api/v2/files/invalid-id") |> json_response(404)
    assert Storage.files(owner, app.id) == []
  end

  test "upload accepts optional tags, serializes tags and supports AND tag filters", %{
    token: token
  } do
    one = upload_with_tags(token, "a.txt", "a", ["alpha", "beta"]) |> json_response(201)
    two = upload_with_tags(token, "b.txt", "b", ["alpha"]) |> json_response(201)
    _three = upload_with_tags(token, "c.txt", "c", ["beta"]) |> json_response(201)

    assert one["data"]["tags"] == ["alpha", "beta"]
    assert two["data"]["tags"] == ["alpha"]

    filtered =
      authorized(token)
      |> get("/api/v2/files?tags[]=alpha&tags[]=beta")
      |> json_response(200)

    assert Enum.map(filtered["data"], & &1["id"]) == [one["data"]["id"]]

    assert (authorized(token) |> get("/api/v2/files?tags[]=gamma") |> json_response(200))["data"] ==
             []
  end

  test "invalid upload tags are rejected without storing files", %{
    token: token,
    owner: owner,
    app: app
  } do
    assert upload_with_tags(token, "bad.txt", "x", [""]) |> json_response(400)
    assert upload_with_tags(token, "bad2.txt", "x", ["bad\nline"]) |> json_response(400)

    assert upload(token, [
             {"file", "bad3.txt", "x"},
             {"file", "tags", Jason.encode!(["a"])}
           ])
           |> json_response(400)

    assert upload(token, [{"file", "bad4.txt", "x"}, {"tags", nil, "not-json"}])
           |> json_response(400)

    assert upload(token, [
             {"file", "bad5.txt", "x"},
             {"tags", nil, Jason.encode!(["a"])},
             {"tags", nil, Jason.encode!(["b"])}
           ])
           |> json_response(400)

    assert Storage.files(owner, app.id) == []
  end

  test "PATCH /api/v2/files/:id updates tags with files:write and isolation", %{
    token: token,
    owner: owner,
    app: app
  } do
    {_, read} = Applications.issue_key!(owner, app.id, "Read key", ["files:read"])
    {_, write} = Applications.issue_key!(owner, app.id, "Write key", ["files:write"])

    id =
      (upload_with_tags(token, "tagged.txt", "body", ["old"]) |> json_response(201))["data"]["id"]

    read_resp =
      read
      |> authorized()
      |> put_req_header("content-type", "application/json")
      |> patch("/api/v2/files/#{id}", Jason.encode!(%{tags: ["x"]}))

    assert json_response(read_resp, 403)["error"]["code"] == "INSUFFICIENT_SCOPE"

    updated =
      write
      |> authorized()
      |> put_req_header("content-type", "application/json")
      |> patch("/api/v2/files/#{id}", Jason.encode!(%{tags: [" one ", "one", "two"]}))

    assert json_response(updated, 200)["data"]["tags"] == ["one", "two"]

    cleared =
      token
      |> authorized()
      |> put_req_header("content-type", "application/json")
      |> patch("/api/v2/files/#{id}", Jason.encode!(%{tags: []}))

    assert json_response(cleared, 200)["data"]["tags"] == []

    bad =
      token
      |> authorized()
      |> put_req_header("content-type", "application/json")
      |> patch("/api/v2/files/#{id}", Jason.encode!(%{tags: ["bad\nline"]}))

    assert json_response(bad, 400)["error"]["code"] == "INVALID_TAGS"

    missing =
      token
      |> authorized()
      |> put_req_header("content-type", "application/json")
      |> patch("/api/v2/files/#{id}", Jason.encode!(%{other: 1}))

    assert json_response(missing, 400)["error"]["code"] == "INVALID_TAGS"

    other_app =
      Ash.create!(Applications.Application, %{name: "Other project", slug: "other-project-2"},
        actor: owner
      )

    {_, other_write} =
      Applications.issue_key!(owner, other_app.id, "Other write", ["files:write"])

    cross =
      other_write
      |> authorized()
      |> put_req_header("content-type", "application/json")
      |> patch("/api/v2/files/#{id}", Jason.encode!(%{tags: ["x"]}))

    assert json_response(cross, 404)["error"]["code"] == "FILE_NOT_FOUND"

    assert (authorized(token) |> get("/api/v2/files/#{id}") |> json_response(200))["data"]["tags"] ==
             []
  end

  test "mixed-case tag filtering matches normalized labels without widening results", %{
    token: token,
    owner: owner,
    app: app
  } do
    created =
      upload_with_tags(token, "finance.txt", "finance bytes", ["Finance", "finance", "Quarter 1"])
      |> json_response(201)

    assert created["data"]["tags"] == ["Finance", "Quarter 1"]
    upload_with_tags(token, "other.txt", "other bytes", ["Quarter 1"]) |> json_response(201)

    filtered =
      authorized(token)
      |> get("/api/v2/files?tags[]=FINANCE&tags[]=quarter+1")
      |> json_response(200)

    assert Enum.map(filtered["data"], & &1["id"]) == [created["data"]["id"]]
    page = Storage.files_page(owner, app.id, tags: ["finance", "QUARTER 1"])
    assert page.total == 1
    assert Enum.map(page.files, & &1.id) == [created["data"]["id"]]
    query = URI.encode_query([{"tags[]", "Finance' OR 1=1 --"}, {"page", "9"}])
    empty = authorized(token) |> get("/api/v2/files?" <> query) |> json_response(200)
    assert empty["data"] == []
    assert empty["pagination"]["pages"] == 0
    assert empty["pagination"]["page"] == 9
  end

  test "PATCH tag updates authenticate before bounded JSON parsing", %{token: token} do
    build_conn()
    |> put_req_header("content-type", "application/json")
    |> put_req_header("content-length", "999999999")
    |> patch("/api/v2/files/#{Ecto.UUID.generate()}", "malformed")
    |> json_response(401)

    conn =
      token
      |> authorized()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("content-length", "999999999")
      |> patch("/api/v2/files/#{Ecto.UUID.generate()}", "malformed")

    assert json_response(conn, 413)["error"]["code"] == "FILE_TOO_LARGE"

    bad_type =
      token
      |> authorized()
      |> put_req_header("content-type", "text/plain")
      |> patch("/api/v2/files/#{Ecto.UUID.generate()}", "tags")

    assert json_response(bad_type, 415)["error"]["code"] == "INVALID_BODY"

    authorized(token)
    |> put_req_header("content-type", "application/json-invalid")
    |> patch("/api/v2/files/#{Ecto.UUID.generate()}", Jason.encode!(%{tags: []}))
    |> json_response(415)

    authorized(token)
    |> put_req_header("content-type", "application/json; charset=utf-8")
    |> patch("/api/v2/files/not-a-uuid", Jason.encode!(%{tags: []}))
    |> json_response(404)

    unknown =
      token
      |> authorized()
      |> put_req_header("content-type", "application/json")
      |> patch("/api/v2/files/#{Ecto.UUID.generate()}", Jason.encode!(%{tags: [], extra: 1}))

    assert json_response(unknown, 400)["error"]["code"] == "INVALID_TAGS"

    oversized =
      token
      |> authorized()
      |> put_req_header("content-type", "application/json")
      |> patch(
        "/api/v2/files/#{Ecto.UUID.generate()}",
        ~s({"tags":["#{String.duplicate("a", 70000)}"]})
      )

    assert json_response(oversized, 413)["error"]["code"] == "FILE_TOO_LARGE"
  end

  test "media preview supports playback ranges and checks authorization and file signatures",
       ctx do
    samples = :binary.copy(<<128>>, 80)
    bytes = byte_size(samples)

    wave =
      <<"RIFF", 36 + bytes::32-little, "WAVEfmt ", 16::32-little, 1::16-little, 1::16-little,
        8000::32-little, 8000::32-little, 1::16-little, 8::16-little, "data", bytes::32-little,
        samples::binary>>

    file = upload(ctx.token, [{"file", "clip.wav", wave}]) |> json_response(201)
    id = file["data"]["id"]
    url = "/api/v2/files/#{id}/preview"
    size = byte_size(wave)

    partial = authorized(ctx.token) |> put_req_header("range", "bytes=0-15") |> get(url)
    assert response(partial, 206) == binary_part(wave, 0, 16)
    assert get_resp_header(partial, "content-type") == ["audio/wav"]
    assert get_resp_header(partial, "content-range") == ["bytes 0-15/#{size}"]
    assert get_resp_header(partial, "accept-ranges") == ["bytes"]

    browser =
      build_conn()
      |> init_test_session(%{})
      |> AshAuthentication.Phoenix.Plug.store_in_session(ctx.owner)
      |> put_req_header("range", "bytes=-2")
      |> get("/files/#{id}/preview")

    assert response(browser, 206) == <<128, 128>>

    video = <<24::32, "ftyp", "isom", 0::32, "isom", "mp42", 8::32, "mdat">>
    clip = upload(ctx.token, [{"file", "clip.mp4", video}]) |> json_response(201)
    video_id = clip["data"]["id"]
    video_response = authorized(ctx.token) |> get("/api/v2/files/#{video_id}/preview")
    assert response(video_response, 200) == video
    assert get_resp_header(video_response, "content-type") == ["video/mp4"]

    signed_in =
      build_conn()
      |> init_test_session(%{})
      |> AshAuthentication.Phoenix.Plug.store_in_session(ctx.owner)

    assert {:ok, view, _} =
             Phoenix.LiveViewTest.live(
               signed_in,
               "/dashboard/applications/#{ctx.app.id}?tab=files"
             )

    for {file_id, element} <- [{id, "audio"}, {video_id, "video"}] do
      view
      |> Phoenix.LiveViewTest.element("#file-details-#{file_id}")
      |> Phoenix.LiveViewTest.render_click()

      assert Phoenix.LiveViewTest.has_element?(
               view,
               "#file-playback #{element}[controls][src='/files/#{file_id}/preview']"
             )
    end

    rejected = authorized(ctx.token) |> put_req_header("range", "bytes=#{size}-") |> get(url)
    assert response(rejected, 416) == ""
    assert get_resp_header(rejected, "content-range") == ["bytes */#{size}"]
    assert build_conn() |> get(url) |> response(401)
    assert build_conn() |> get("/files/#{id}/preview") |> response(404)

    spoofed =
      upload(ctx.token, [{"file", "spoof.mp4", "<html>not video</html>"}]) |> json_response(201)

    assert authorized(ctx.token)
           |> get("/api/v2/files/#{spoofed["data"]["id"]}/preview")
           |> response(415)
  end

  test "image preview routes enforce key scopes, application and session ownership", ctx do
    source = Path.join(System.tmp_dir!(), "api-image-#{Ecto.UUID.generate()}.png")
    on_exit(fn -> File.rm(source) end)
    {:ok, image} = Image.new(40, 20, color: :green)
    {:ok, _} = Image.write(image, source)
    {:ok, file} = Storage.upload(ctx.owner, ctx.app.id, source, "preview.png", "image/png")
    assert :ok = Storage.process_image(file.id)
    url = "/api/v2/files/#{file.id}/variants/thumbnail"
    preview = authorized(ctx.token) |> get(url)
    assert response(preview, 200) =~ "RIFF"
    assert get_resp_header(preview, "content-type") == ["image/webp"]
    assert get_resp_header(preview, "cache-control") == ["private, no-store"]
    assert get_resp_header(preview, "content-disposition") |> hd() =~ "inline"
    metadata = authorized(ctx.token) |> get("/api/v2/files/#{file.id}") |> json_response(200)
    assert metadata["data"]["processingState"] == "ready"
    assert length(metadata["data"]["variants"]) == 4

    original_format =
      authorized(ctx.token) |> get("/api/v2/files/#{file.id}/variants/thumbnail_original")

    assert response(original_format, 200) != ""
    assert get_resp_header(original_format, "content-type") == ["image/png"]

    other =
      Ash.create!(Applications.Application, %{name: "Other", slug: "other"}, actor: ctx.owner)

    {_, wrong_app} = Applications.issue_key!(ctx.owner, other.id, "Wrong app", ["files:read"])
    authorized(wrong_app) |> get(url) |> response(404)

    {_, write_only} =
      Applications.issue_key!(ctx.owner, ctx.app.id, "Write only", ["files:write"])

    authorized(write_only) |> get(url) |> response(403)
    build_conn() |> get(url) |> response(401)
    browser_url = "/files/#{file.id}/variants/thumbnail"

    browser =
      build_conn()
      |> init_test_session(%{})
      |> AshAuthentication.Phoenix.Plug.store_in_session(ctx.owner)

    assert get(browser, browser_url) |> response(200) =~ "RIFF"
    outsider = user("preview-outside@example.com")

    build_conn()
    |> init_test_session(%{})
    |> AshAuthentication.Phoenix.Plug.store_in_session(outsider)
    |> get(browser_url)
    |> response(404)

    {:ok, view, _} =
      Phoenix.LiveViewTest.live(browser, "/dashboard/applications/#{ctx.app.id}?tab=files")

    assert Phoenix.LiveViewTest.has_element?(view, "#account-storage-usage")

    assert Phoenix.LiveViewTest.has_element?(
             view,
             "img[src='/files/#{file.id}/variants/thumbnail']"
           )
  end
end
