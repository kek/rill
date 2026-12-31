defmodule Slussen.Appearance do
  @moduledoc """
  Follows the desktop's light or dark setting: `color-scheme` from the settings portal,
  which programs such as darkman provide. Tells `Slussen.WM` about it.

  Through busctl, which comes with systemd. Without that or without a portal there is
  only the `mode` setting and `Slussen.WM.mode/1`.
  """

  use GenServer

  @portal "org.freedesktop.portal.Settings"
  @path "/org/freedesktop/portal/desktop"
  @match "type='signal',interface='#{@portal}',member='SettingChanged',arg0='org.freedesktop.appearance'"
  # Ends busctl when slussen goes away, which it would else not notice, and ends itself
  # when busctl does.
  @script ~S"""
  exec 3<&0
  "$@" </dev/null 2>/dev/null & p=$!
  { read _ <&3; kill $p; } >/dev/null 2>&1 &
  wait $p
  """
  @retry 30_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: opts[:name] || __MODULE__)

  @doc "Tell the window manager once more, as when it has been started again."
  def again do
    if pid = Process.whereis(__MODULE__), do: send(pid, :tell)
    :ok
  end

  @impl true
  def init(opts) do
    case opts[:busctl] || System.find_executable("busctl") do
      nil ->
        :ignore

      busctl ->
        send(self(), :listen)
        {:ok, %{busctl: busctl, to: opts[:to] || Slussen.WM, port: nil, mode: nil}}
    end
  end

  @impl true
  def handle_info(:listen, s) do
    args = [s.busctl, "--user", "--match=#{@match}", "--json=short", "monitor"]

    port =
      Port.open({:spawn_executable, "/bin/sh"}, [
        :binary,
        :exit_status,
        args: ["-c", @script, "sh" | args]
      ])

    # Once more when it surely listens, for a change in between.
    Process.send_after(self(), :read, 2000)
    {:noreply, read(%{s | port: port})}
  end

  def handle_info(:read, s), do: {:noreply, read(s)}
  def handle_info(:tell, s), do: {:noreply, tell(s)}
  # What changed is not looked at, only that something did.
  def handle_info({port, {:data, _}}, %{port: port} = s), do: {:noreply, read(s)}

  def handle_info({port, {:exit_status, _}}, %{port: port} = s) do
    Process.send_after(self(), :listen, @retry)
    {:noreply, %{s | port: nil}}
  end

  def handle_info(_, s), do: {:noreply, s}

  defp read(s) do
    args = ["--user", "call", "org.freedesktop.portal.Desktop", @path, @portal, "Read", "ss"]
    args = args ++ ["org.freedesktop.appearance", "color-scheme"]
    {out, status} = System.cmd(s.busctl, args, stderr_to_stdout: true)

    # 1 is dark, 2 light and 0 no preference.
    case status == 0 && Regex.run(~r/u (\d+)\s*$/, out) do
      [_, "1"] -> changed(s, :dark)
      [_, _] -> changed(s, :light)
      _ -> s
    end
  end

  defp changed(%{mode: mode} = s, mode), do: s
  defp changed(s, mode), do: tell(%{s | mode: mode})

  defp tell(%{mode: nil} = s), do: s

  defp tell(s) do
    pid = if is_pid(s.to), do: s.to, else: Process.whereis(s.to)
    if pid, do: send(pid, {:desktop_mode, s.mode})
    s
  end
end
