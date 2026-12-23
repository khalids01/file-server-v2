defmodule AppWeb.TrustedProxy do
  @moduledoc "Resolve client addresses only through explicitly trusted reverse proxies."
  import Plug.Conn
  import Bitwise

  def init(opts), do: opts

  def call(conn, _opts) do
    networks = Application.get_env(:app, :trusted_proxy_networks, [])

    if trusted?(conn.remote_ip, networks) do
      addresses =
        conn
        |> get_req_header("x-forwarded-for")
        |> Enum.flat_map(&String.split(&1, ","))
        |> Enum.reverse()

      %{conn | remote_ip: client_address(addresses, conn.remote_ip, networks)}
    else
      conn
    end
  end

  def parse_networks(value) do
    value
    |> String.split(",", trim: true)
    |> Enum.map(fn entry ->
      [address, prefix] = String.split(String.trim(entry), "/", parts: 2)
      {:ok, ip} = :inet.parse_address(String.to_charlist(address))
      {bits, integer} = numeric(ip)
      {length, ""} = Integer.parse(prefix)

      if length not in 1..bits, do: raise(ArgumentError, "Invalid trusted proxy CIDR")
      {bits, integer >>> (bits - length), length}
    end)
  end

  defp client_address([], previous, _networks), do: previous

  defp client_address([header | rest], previous, networks) do
    case :inet.parse_address(String.to_charlist(String.trim(header))) do
      {:ok, ip} ->
        if trusted?(ip, networks), do: client_address(rest, ip, networks), else: ip

      _ ->
        previous
    end
  end

  defp trusted?(ip, networks) do
    {bits, integer} = numeric(ip)

    Enum.any?(networks, fn {width, prefix, length} ->
      width == bits and integer >>> (bits - length) == prefix
    end)
  end

  defp numeric(ip) do
    width = if tuple_size(ip) == 4, do: 8, else: 16
    values = Tuple.to_list(ip)
    {length(values) * width, Enum.reduce(values, 0, &((&2 <<< width) + &1))}
  end
end
