defmodule ShellyHome.Desktop.LauncherWatchTest do
  use ExUnit.Case, async: true

  alias ShellyHome.Desktop.LauncherWatch

  defp start_watch(parent, ppid_agent) do
    test = self()

    start_supervised(
      {LauncherWatch,
       name: :"watch_#{System.unique_integer([:positive])}",
       os_pid: "500",
       parent: parent,
       interval: 10,
       ppid_fun: fn "500" -> Agent.get(ppid_agent, & &1) end,
       on_orphan: fn -> send(test, :orphaned) end}
    )
  end

  test "stops the server once the launcher is gone" do
    {:ok, ppid} = Agent.start_link(fn -> "400" end)
    assert {:ok, _pid} = start_watch("400", ppid)

    refute_receive :orphaned, 50

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        # the launcher died, launchd adopted us
        Agent.update(ppid, fn _ -> "1" end)
        assert_receive :orphaned, 500
      end)

    assert log =~ "launcher (pid 400) is gone"
  end

  test "does nothing when started without a launcher" do
    {:ok, ppid} = Agent.start_link(fn -> "1" end)
    assert {:ok, :undefined} = start_watch("1", ppid)
  end

  test "parent_pid/1 reads the real parent of this VM" do
    assert LauncherWatch.parent_pid(System.pid()) =~ ~r/^\d+$/
  end
end
