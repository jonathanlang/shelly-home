defmodule ShellyHome.PreferencesTest do
  use ExUnit.Case, async: true

  alias ShellyHome.Preferences

  @moduletag :tmp_dir

  test "the :none store remembers nothing" do
    assert Preferences.put("subnet", "10.0.0.0/24", :none) == :ok
    assert Preferences.get("subnet", :none) == nil
    assert Preferences.delete("subnet", :none) == :ok
  end

  test "the file store round-trips values", %{tmp_dir: dir} do
    store = {:file, Path.join(dir, "nested/preferences.json")}

    assert Preferences.get("subnet", store) == nil
    assert Preferences.put("subnet", "10.0.0.0/24", store) == :ok
    assert Preferences.put("theme", "dark", store) == :ok
    assert Preferences.get("subnet", store) == "10.0.0.0/24"
    assert Preferences.delete("subnet", store) == :ok
    assert Preferences.get("subnet", store) == nil
    assert Preferences.get("theme", store) == "dark"
  end

  test "a corrupt file is treated as empty", %{tmp_dir: dir} do
    path = Path.join(dir, "preferences.json")
    File.write!(path, "not json")
    assert Preferences.get("subnet", {:file, path}) == nil
    assert Preferences.put("subnet", "10.0.0.0/24", {:file, path}) == :ok
    assert Preferences.get("subnet", {:file, path}) == "10.0.0.0/24"
  end

  test "tests never touch the real preferences" do
    assert Preferences.store() == :none
  end

  if :os.type() == {:unix, :darwin} do
    test "the defaults store writes a plist in the user's preferences" do
      domain = "de.jonathanlang.shelly-home.test-#{System.unique_integer([:positive])}"
      store = {:defaults, domain}
      on_exit(fn -> System.cmd("defaults", ["delete", domain], stderr_to_stdout: true) end)

      assert Preferences.get("subnet", store) == nil
      assert Preferences.put("subnet", "10.0.0.0/24", store) == :ok
      assert Preferences.get("subnet", store) == "10.0.0.0/24"
      assert Preferences.delete("subnet", store) == :ok
      assert Preferences.get("subnet", store) == nil
    end
  end
end
