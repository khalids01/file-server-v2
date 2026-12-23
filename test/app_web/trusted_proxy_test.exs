defmodule AppWeb.TrustedProxyTest do
  use ExUnit.Case, async: false
  import Plug.Conn

  setup do
    previous = Application.get_env(:app, :trusted_proxy_networks, [])

    Application.put_env(
      :app,
      :trusted_proxy_networks,
      AppWeb.TrustedProxy.parse_networks("172.18.0.0/16")
    )

    on_exit(fn -> Application.put_env(:app, :trusted_proxy_networks, previous) end)
    :ok
  end

  test "uses the first untrusted hop from right to left" do
    conn = %{Plug.Test.conn(:get, "/") | remote_ip: {172, 18, 0, 2}}
    conn = put_req_header(conn, "x-forwarded-for", "1.2.3.4, 203.0.113.7, 172.18.0.3")
    assert AppWeb.TrustedProxy.call(conn, []).remote_ip == {203, 0, 113, 7}
  end

  test "ignores forged addresses from an untrusted peer" do
    conn = %{Plug.Test.conn(:get, "/") | remote_ip: {203, 0, 113, 7}}
    conn = put_req_header(conn, "x-forwarded-for", "1.2.3.4")
    assert AppWeb.TrustedProxy.call(conn, []).remote_ip == {203, 0, 113, 7}
  end
end
