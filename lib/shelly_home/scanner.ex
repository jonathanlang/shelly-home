defmodule ShellyHome.Scanner do
  @moduledoc """
  Discovers Shelly devices by probing every host of a subnet with `GET /shelly`.
  """

  alias ShellyHome.Shelly.Client

  @doc """
  Expand a CIDR subnet (e.g. `"192.168.1.0/24"`) into host IP strings,
  excluding the network and broadcast addresses.
  """
  @spec hosts(String.t()) :: [String.t()]
  def hosts(cidr) do
    {base, prefix} = parse_cidr(cidr)
    host_bits = 32 - prefix
    size = Bitwise.bsl(1, host_bits)
    network = Bitwise.band(base, Bitwise.bnot(size - 1))

    for offset <- 1..(size - 2)//1, do: int_to_ip(network + offset)
  end

  @doc """
  Probe all hosts in the subnet concurrently. Returns `[{ip, info}]` for every
  host that answered `/shelly` with something that looks like a Shelly.
  """
  @spec scan(String.t(), keyword()) :: [{String.t(), map()}]
  def scan(cidr, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, 2_500)
    concurrency = Keyword.get(opts, :concurrency, 64)

    cidr
    |> hosts()
    |> Task.async_stream(
      fn ip -> {ip, Client.info(ip, timeout: timeout)} end,
      max_concurrency: concurrency,
      ordered: false,
      timeout: timeout * 4,
      on_timeout: :kill_task
    )
    |> Enum.flat_map(fn
      {:ok, {ip, {:ok, info}}} -> if shelly?(info), do: [{ip, info}], else: []
      _ -> []
    end)
  end

  @doc "Does a `/shelly` response look like a Shelly device (any generation)?"
  def shelly?(%{"mac" => mac} = info) when is_binary(mac) do
    Map.has_key?(info, "gen") or Map.has_key?(info, "type")
  end

  def shelly?(_), do: false

  defp parse_cidr(cidr) do
    {ip_str, prefix} =
      case String.split(cidr, "/") do
        [ip, prefix] -> {ip, String.to_integer(prefix)}
        [ip] -> {ip, 24}
      end

    {:ok, {a, b, c, d}} = :inet.parse_ipv4_address(String.to_charlist(ip_str))

    if prefix < 8 or prefix > 30, do: raise(ArgumentError, "unsupported prefix /#{prefix}")

    {Bitwise.bsl(a, 24) + Bitwise.bsl(b, 16) + Bitwise.bsl(c, 8) + d, prefix}
  end

  defp int_to_ip(int) do
    a = Bitwise.bsr(int, 24) |> Bitwise.band(255)
    b = Bitwise.bsr(int, 16) |> Bitwise.band(255)
    c = Bitwise.bsr(int, 8) |> Bitwise.band(255)
    d = Bitwise.band(int, 255)
    "#{a}.#{b}.#{c}.#{d}"
  end
end
