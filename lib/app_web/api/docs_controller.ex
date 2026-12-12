defmodule AppWeb.DocsController do
  use AppWeb, :controller

  def index(conn, _params) do
    conn
    |> put_view(html: AppWeb.DocsHTML)
    |> render(:index, page_title: "File Server API")
  end

  def openapi(conn, _params) do
    conn
    |> put_resp_content_type("application/yaml")
    |> send_file(200, Application.app_dir(:app, "priv/openapi/file-server.yaml"))
  end
end
