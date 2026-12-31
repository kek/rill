defmodule Slussen.Reload do
  @moduledoc """
  Replaces slussen's code, and its config, while it runs.

  `mix compile` runs in another process, so code that does not compile changes
  nothing. The modules that did change are then loaded in one step. When the
  policy crashes soon after that, the previous code is put back.
  """

  use GenServer
  require Logger

  @trial 60_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Compile and load changed code. `{:ok, modules}` or `{:error, output}`."
  def reload, do: GenServer.call(__MODULE__, :reload, 120_000)
  @doc "Go back to the code from before the last reload."
  def rollback, do: GenServer.call(__MODULE__, :rollback)
  def policy_failed, do: GenServer.cast(__MODULE__, :policy_failed)

  @impl true
  def init(_) do
    Process.send_after(self(), :watch, 1000)
    {:ok, %{current: beams(), previous: nil, at: nil, config: stamp()}}
  end

  @impl true
  def handle_call(:reload, _, s) do
    case System.cmd("mix", ["compile"],
           cd: source(),
           env: [{"MIX_ENV", "prod"}],
           stderr_to_stdout: true
         ) do
      {_, 0} ->
        new = beams()
        changed = for {mod, bin} <- new, s.current[mod] != bin, do: {mod, bin}

        case load(changed) do
          :ok ->
            s = if changed == [], do: s, else: %{s | previous: s.current, current: new, at: now()}
            {:reply, {:ok, Enum.map(changed, &elem(&1, 0))}, s}

          error ->
            {:reply, error, s}
        end

      {output, _} ->
        {:reply, {:error, output}, s}
    end
  end

  def handle_call(:rollback, _, s) do
    {result, s} = back(s)
    {:reply, result, s}
  end

  @impl true
  def handle_cast(:policy_failed, s) do
    if s.previous && now() - s.at < @trial do
      Logger.error("the new code crashed; going back to the previous code")
      notify("The new code crashed, so slussen went back to the previous code.")
      {:noreply, elem(back(s), 1)}
    else
      {:noreply, s}
    end
  end

  @impl true
  def handle_info(:watch, s) do
    Process.send_after(self(), :watch, 1000)
    now = stamp()

    if now != s.config, do: load_config()

    {:noreply, %{s | config: now}}
  end

  def handle_info(_, s), do: {:noreply, s}

  defp load_config do
    case Slussen.Config.load() do
      {:ok, config} ->
        send(Slussen.WM, {:config, config})
        Logger.info("config loaded")

      {:error, message} ->
        Logger.error("config not used: #{message}")
        notify("Config not used: " <> message)
    end
  end

  defp back(%{previous: nil} = s), do: {{:error, "nothing to go back to"}, s}

  defp back(s) do
    changed = for {mod, bin} <- s.previous, s.current[mod] != bin, do: {mod, bin}
    {load(changed), %{s | current: s.previous, previous: nil}}
  end

  defp load([]), do: :ok

  defp load(changed) do
    for {mod, _} <- changed, do: :code.purge(mod)

    case :code.atomic_load(for {mod, bin} <- changed, do: {mod, ~c"#{mod}.beam", bin}) do
      :ok ->
        if pid = Process.whereis(Slussen.WM), do: send(pid, :code_changed)
        # The defaults are in there, such as which keys do what.
        if List.keymember?(changed, Slussen.Config, 0), do: load_config()
        :ok

      error ->
        error
    end
  end

  @doc "Where the code is, that of the dependencies too."
  def paths, do: Path.wildcard(Path.join(source(), "_build/prod/lib/*/ebin"))

  defp source, do: System.get_env("SLUSSEN_SRC") || File.cwd!()

  # Compared as files, since that is what the next compile writes.
  defp beams do
    for file <- Path.wildcard(Path.join(source(), "_build/prod/lib/*/ebin/*.beam")),
        into: %{},
        do: {file |> Path.basename(".beam") |> String.to_atom(), File.read!(file)}
  end

  defp stamp do
    case File.stat(Slussen.Config.path()) do
      {:ok, st} -> {st.mtime, st.size, st.inode}
      _ -> nil
    end
  end

  # With busctl, which comes with systemd; notify-send is often not installed.
  @doc "Shows it to the user."
  def notify(text) do
    to = ~w(org.freedesktop.Notifications /org/freedesktop/Notifications)
    call = to ++ ~w(org.freedesktop.Notifications Notify susssasa{sv}i)

    args =
      ["--user", "call", "--"] ++ call ++ ["slussen", "0", "", "slussen", text, "0", "0", "8000"]

    if path = System.find_executable("busctl"),
      do: spawn(fn -> System.cmd(path, args, stderr_to_stdout: true) end)
  end

  defp now, do: System.monotonic_time(:millisecond)
end
