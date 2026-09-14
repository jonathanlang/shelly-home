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

  describe "normalize/1" do
    test "accepts CIDR notation and returns the network address" do
      assert Scanner.normalize("192.168.2.0/24") == {:ok, "192.168.2.0/24"}
      assert Scanner.normalize("192.168.2.37/24") == {:ok, "192.168.2.0/24"}
      assert Scanner.normalize(" 10.0.0.0/22 ") == {:ok, "10.0.0.0/22"}
    end

    test "accepts shorthand for a /24" do
      assert Scanner.normalize("192.168.2.x") == {:ok, "192.168.2.0/24"}
      assert Scanner.normalize("192.168.2.*") == {:ok, "192.168.2.0/24"}
      assert Scanner.normalize("192.168.2") == {:ok, "192.168.2.0/24"}
      assert Scanner.normalize("192.168.2.") == {:ok, "192.168.2.0/24"}
      assert Scanner.normalize("192.168.2.7") == {:ok, "192.168.2.0/24"}
    end

    test "rejects garbage with a readable message" do
      assert {:error, msg} = Scanner.normalize("")
      assert msg =~ "enter a subnet"
      assert {:error, msg} = Scanner.normalize("nope")
      assert msg =~ "not a valid IPv4 address"
      assert {:error, msg} = Scanner.normalize("300.1.1.x")
      assert msg =~ "not a valid IPv4 address"
      assert {:error, msg} = Scanner.normalize("10.0.0.0/8")
      assert msg =~ "out of range"
      assert {:error, msg} = Scanner.normalize("10.0.0.0/ab")
      assert msg =~ "prefix"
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
