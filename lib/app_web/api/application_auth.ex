defmodule AppWeb.ApplicationAuth do
  @moduledoc "Server-side application credentials, revalidated for every request before body parsing."
  import Plug.Conn
  alias AppWeb.ApiError
  def init(opts), do: opts

  def call(conn, _) do
    conn =
      conn
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("x-content-type-options", "nosniff")

    cond do
      not allowed_request?(conn) ->
        ApiError.send(
          conn,
          403,
          "SERVER_CREDENTIAL_REQUIRED",
          "Use a trusted server or the same-origin File Server docs."
        )

      not App.Accounts.RateLimit.allow_api_ip?(to_string(:inet.ntoa(conn.remote_ip))) ->
        limited(conn)

      true ->
        case App.Applications.authenticate_key(credential(conn), nil) do
          {:ok, %{key: key} = auth} ->
            scope =
              case {Enum.take(conn.path_info, 3), conn.method, List.last(conn.path_info)} do
                {["api", "v2", "uploads"], _, _} -> "files:write"
                {_, "POST", "trash"} -> "files:delete"
                {_, method, _} when method in ["POST", "PATCH"] -> "files:write"
                {_, "DELETE", _} -> "files:delete"
                _ -> "files:read"
              end

            cond do
              scope not in key.scopes ->
                ApiError.send(
                  conn,
                  403,
                  "INSUFFICIENT_SCOPE",
                  "This key does not grant the required file permission."
                )

              not App.Accounts.RateLimit.allow_api_key?(key.id) ->
                limited(conn)

              true ->
                assign(conn, :application_auth, auth)
            end

          _ ->
            ApiError.send(
              conn,
              401,
              "INVALID_API_KEY",
              "Invalid, expired, or revoked application key."
            )
        end
    end
  end

  defp allowed_request?(conn) do
    origins = get_req_header(conn, "origin")

    case {get_req_header(conn, "sec-fetch-site"), origins} do
      {[], []} ->
        true

      {["same-origin"], origins} ->
        origin = conn |> request_url() |> URI.parse()

        get_req_header(conn, "x-file-server-docs") == ["scalar"] and
          (origins == [] or origins == [URI.to_string(%{origin | path: nil, query: nil})])

      _ ->
        false
    end
  end

  defp credential(conn) do
    case {get_req_header(conn, "authorization"), get_req_header(conn, "x-api-key")} do
      {["Bearer " <> token], []} -> token
      {[], [token]} -> token
      _ -> nil
    end
  end

  defp limited(conn),
    do:
      conn
      |> put_resp_header("retry-after", "60")
      |> ApiError.send(429, "RATE_LIMITED", "Too many API requests. Try again later.")
end
