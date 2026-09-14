defmodule ShellyHome.Scanner do
  @moduledoc """
  Discovers Shelly devices by probing every host of a subnet with `GET /shelly`.
  """

  alias ShellyHome.Shelly.Client

  # Keep scans bounded: /20 is 4094 hosts, which already takes a few minutes.
  @min_prefix 20
  @max_prefix 30

  @doc """
  Normalize user input into a canonical CIDR string.

  Accepts `"192.168.2.0/24"`, `"192.168.2.x"`, `"192.168.2.*"`, `"192.168.2"`
  and plain addresses such as `"192.168.2.7"` (treated as /24). The result is
  the network address with its prefix, e.g. `{:ok, "192.168.2.0/24"}`.
  """
  @spec normalize(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def normalize(input) when is_binary(input) do
    with {:ok, {network, prefix}} <- parse(input) do
      {:ok, "#{int_to_ip(network)}/#{prefix}"}
    end
  end

  @doc """
  Expand a CIDR subnet (e.g. `"192.168.1.0/24"`) into host IP strings,
  excluding the network and broadcast addresses. Raises on invalid input.
  """
  @spec hosts(String.t()) :: [String.t()]
  def hosts(cidr) do
    case parse(cidr) do
      {:ok, {network, prefix}} ->
        size = Bitwise.bsl(1, 32 - prefix)
        for offset <- 1..(size - 2)//1, do: int_to_ip(network + offset)

      {:error, reason} ->
        raise ArgumentError, reason
    end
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

  # -- parsing ----------------------------------------------------------------

  # Returns the network address as an integer plus the prefix length.
  defp parse(input) do
    with {:ok, ip, prefix} <- split(String.trim(input)),
         {:ok, base} <- parse_ip(ip),
         :ok <- check_prefix(prefix) do
      size = Bitwise.bsl(1, 32 - prefix)
      {:ok, {Bitwise.band(base, Bitwise.bnot(size - 1)), prefix}}
    end
  end

  defp split(""), do: {:error, "enter a subnet, e.g. 192.168.1.0/24"}

  defp split(input) do
    case String.split(input, "/") do
      [ip] ->
        {:ok, expand(ip), 24}

      [ip, prefix] ->
        case Integer.parse(prefix) do
          {n, ""} -> {:ok, expand(ip), n}
          _ -> {:error, "\"/#{prefix}\" is not a valid prefix length"}
        end

      _ ->
        {:error, "\"#{input}\" is not a valid subnet"}
    end
  end

  # "192.168.2.x", "192.168.2.*", "192.168.2" and "192.168.2." all mean 192.168.2.0
  defp expand(ip) do
    case String.split(ip, ".") do
      [a, b, c] -> "#{a}.#{b}.#{c}.0"
      [a, b, c, last] when last in ["", "x", "X", "*"] -> "#{a}.#{b}.#{c}.0"
      _ -> ip
    end
  end

  defp parse_ip(ip) do
    case :inet.parse_ipv4strict_address(String.to_charlist(ip)) do
      {:ok, {a, b, c, d}} ->
        {:ok, Bitwise.bsl(a, 24) + Bitwise.bsl(b, 16) + Bitwise.bsl(c, 8) + d}

      {:error, _} ->
        {:error, "\"#{ip}\" is not a valid IPv4 address"}
    end
  end

  defp check_prefix(n) when n in @min_prefix..@max_prefix, do: :ok

  defp check_prefix(n),
    do: {:error, "/#{n} is out of range, use /#{@min_prefix} to /#{@max_prefix}"}

  defp int_to_ip(int) do
    a = Bitwise.bsr(int, 24) |> Bitwise.band(255)
    b = Bitwise.bsr(int, 16) |> Bitwise.band(255)
    c = Bitwise.bsr(int, 8) |> Bitwise.band(255)
    d = Bitwise.band(int, 255)
    "#{a}.#{b}.#{c}.#{d}"
  end
end
