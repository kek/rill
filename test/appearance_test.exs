defmodule Slussen.AppearanceTest do
  use ExUnit.Case, async: true

  # Stands in for busctl: the setting is in one file, and a change is a line in another.
  setup do
    dir = Path.join(System.tmp_dir!(), "slussen-appearance-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    File.write!("#{dir}/busctl", """
    #!/bin/sh
    case "$*" in
      *monitor) echo $$ > #{dir}/pid; touch #{dir}/signals; exec tail -n 0 -s 0.05 -f #{dir}/signals ;;
      *" Read "*) cat #{dir}/value ;;
    esac
    """)

    File.chmod!("#{dir}/busctl", 0o755)
    %{dir: dir}
  end

  defp follow(dir),
    do:
      start_supervised!({Slussen.Appearance, busctl: "#{dir}/busctl", to: self(), name: :follower})

  defp change(dir, value) do
    File.write!("#{dir}/value", value)
    File.write!("#{dir}/signals", "{}\n", [:append])
  end

  defp wait(fun, tries \\ 100) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("waited too long")
      true -> Process.sleep(20) && wait(fun, tries - 1)
    end
  end

  test "the setting at the start, its changes, and nothing left running", %{dir: dir} do
    File.write!("#{dir}/value", "v v u 1\n")
    pid = follow(dir)
    assert_receive {:desktop_mode, :dark}, 2000
    wait(fn -> File.exists?("#{dir}/signals") end)
    Process.sleep(200)
    change(dir, "v v u 2\n")
    assert_receive {:desktop_mode, :light}, 2000
    change(dir, "v v u 1\n")
    assert_receive {:desktop_mode, :dark}, 2000
    # Told again when asked, but not for a change to the same.
    change(dir, "v v u 1\n")
    refute_receive {:desktop_mode, _}, 300
    send(pid, :tell)
    assert_receive {:desktop_mode, :dark}

    os_pid = dir |> Path.join("pid") |> File.read!() |> String.trim()
    assert File.exists?("/proc/#{os_pid}")
    stop_supervised!(Slussen.Appearance)
    wait(fn -> not File.exists?("/proc/#{os_pid}") end)
  end

  test "without a portal it says nothing", %{dir: dir} do
    File.write!("#{dir}/value", "Call failed: no such name\n")
    pid = follow(dir)
    refute_receive {:desktop_mode, _}, 300
    assert Process.alive?(pid)
  end
end
