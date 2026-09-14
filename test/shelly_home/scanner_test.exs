defmodule ShellyHome.ScannerTest do
  use ExUnit.Case, async: true

  alias ShellyHome.Scanner

  describe "hosts/1" do
    test "expands a /24 into 254 hosts" do
      hosts = Scanner.hosts("192.168.1.0/24")
      assert length(hosts) == 254
      assert List.first(hosts) == "192.168.1.1"
      assert List.last(hosts) == "192.168.1.254"
    end

    test "normalises a host address inside the subnet" do
      assert Scanner.hosts("10.0.0.42/30") == ["10.0.0.41", "10.0.0.42"]
    end

    test "defaults to /24 when no prefix is given" do
      assert length(Scanner.hosts("192.168.5.0")) == 254
    end
  end

  describe "shelly?/1" do
    test "accepts gen2+ and gen1 info responses" do
      assert Scanner.shelly?(%{"mac" => "AA", "gen" => 3})
      assert Scanner.shelly?(%{"mac" => "AA", "type" => "SHDM-2"})
    end

    test "rejects other JSON" do
      refute Scanner.shelly?(%{"status" => "ok"})
      refute Scanner.shelly?(%{"mac" => nil, "gen" => 2})
    end
  end
end
