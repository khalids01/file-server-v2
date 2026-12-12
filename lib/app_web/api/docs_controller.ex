defmodule AppWeb.DocsController do
  use AppWeb, :controller

  def index(conn, _params) do
    conn
    |> put_view(html: AppWeb.DocsHTML)
    |> render(:index, page_title: "File Server API")
  end

  def agent_guide(conn, _params) do
    conn
    |> put_resp_content_type("text/plain")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> send_file(200, Application.app_dir(:app, "priv/docs/agent-integration.md"))
  end

  def openapi(conn, _params) do
    conn
    |> put_resp_content_type("application/yaml")
    |> send_file(200, Application.app_dir(:app, "priv/openapi/file-server.yaml"))
  end
end
