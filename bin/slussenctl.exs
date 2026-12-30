path =
  Path.join(
    System.fetch_env!("XDG_RUNTIME_DIR"),
    "slussen-#{System.get_env("WAYLAND_DISPLAY")}.sock"
  )

defmodule Terminal do
  @moduledoc """
  The terminal for IEx inside slussen; see `Slussen.Shell`. Erlang's own shell does
  the line editing, history and prompt, and thinks this process is the program.
  """

  def start(path) do
    # As in `iex`, but the lines are kept for next time.
    state = System.get_env("XDG_STATE_HOME") || Path.expand("~/.local/state")
    Application.put_env(:kernel, :shell_history, :enabled)
    history = Path.join(state, "slussen/history")
    Application.put_env(:kernel, :shell_history_path, String.to_charlist(history))
    welcome = "IEx inside slussen. Ctrl+C stops what runs, twice leaves. h() for help."
    Application.put_env(:stdlib, :shell_slogan, String.to_charlist(welcome))
    # It reads the code here.
    {:ok, _} = Application.ensure_all_started(:iex)

    case :gen_tcp.connect({:local, path}, 0, [:binary, active: false, packet: 4]) do
      {:ok, socket} ->
        :ok = :shell.start_interactive({__MODULE__, :spawn, [socket, self()]})

        receive do
          {:terminal, pid} ->
            :ok = :gen_tcp.controlling_process(socket, pid)
            send(pid, :go)
        end

        Process.sleep(:infinity)

      {:error, reason} ->
        IO.puts(:stderr, "slussenctl: cannot reach slussen at #{path}: #{inspect(reason)}")
        System.halt(1)
    end
  end

  def spawn(socket, parent) do
    pid =
      Kernel.spawn(fn ->
        Process.flag(:trap_exit, true)
        receive(do: (:go -> :ok))
        me = self()
        ansi = IO.ANSI.enabled?() or System.get_env("NO_COLOR") in [nil, ""]
        :ok = :io.setopts(binary: true, encoding: :unicode, expand_fun: &expand(me, &1))
        :ok = :gen_tcp.send(socket, <<0, :erlang.term_to_binary(%{ansi: ansi})::binary>>)
        :ok = :inet.setopts(socket, active: true)
        loop(socket, nil)
      end)

    send(parent, {:terminal, pid})
    pid
  end

  # `stopped` is when Ctrl+C was last pressed.
  defp loop(socket, stopped) do
    receive do
      {:tcp, _, data} ->
        case :erlang.binary_to_term(data) do
          {:io, id, request} ->
            send(Process.group_leader(), {:io_request, self(), {:io, id}, request})

          {:expanded, {pid, ref}, answer} ->
            send(pid, {ref, answer})
        end

        loop(socket, stopped)

      {:io_reply, {:io, id}, answer} ->
        tell(socket, {:io, id, answer(answer)})
        loop(socket, if(answer == {:error, :interrupted}, do: stop(stopped), else: stopped))

      {:expand, pid, ref, text} ->
        tell(socket, {:expand, {pid, ref}, text})
        loop(socket, stopped)

      # Ctrl+C while something runs.
      {:EXIT, _, :interrupt} ->
        tell(socket, :interrupt)
        loop(socket, stop(stopped))

      {:tcp_closed, _} ->
        leave()

      {:EXIT, _, _} ->
        leave()

      _ ->
        loop(socket, stopped)
    end
  end

  defp stop(before) do
    now = System.monotonic_time(:millisecond)
    if before && now - before < 1000, do: leave(), else: now
  end

  defp leave do
    IO.write("\n")
    System.halt(0)
  end

  # Functions stay on their own side.
  defp answer({:ok, code, rest}) when is_function(code, 0), do: {:ok, {:forms, code.()}, rest}
  defp answer(answer), do: answer

  defp tell(socket, term), do: :gen_tcp.send(socket, :erlang.term_to_binary(term))

  # Tab; called by the shell, which gives the line up to the cursor, backwards.
  defp expand(terminal, text) do
    ref = make_ref()
    send(terminal, {:expand, self(), ref, text})

    receive do
      {^ref, answer} -> answer
    after
      2000 -> {:no, [], []}
    end
  end
end

send_code = fn code ->
  with {:ok, s} <- :gen_tcp.connect({:local, path}, 0, [:binary, active: false, packet: 4]),
       :ok <- :gen_tcp.send(s, code),
       {:ok, reply} <- :gen_tcp.recv(s, 0) do
    IO.puts(reply)
    not String.starts_with?(reply, ["** ", "{:error"])
  else
    {:error, reason} ->
      IO.puts(:stderr, "slussenctl: cannot reach slussen at #{path}: #{inspect(reason)}")
      false
  end
end

case System.argv() do
  [] ->
    Stream.repeatedly(fn -> IO.gets("slussen> ") end)
    |> Stream.take_while(&is_binary/1)
    |> Enum.each(&if(String.trim(&1) != "", do: send_code.(&1)))

  # From `slussenctl` in a terminal.
  ["--iex"] ->
    Terminal.start(path)

  ["reload"] ->
    case send_code.(
           "case reload() do {:error, out} when is_binary(out) -> IO.puts(out); :error; other -> other end"
         ) do
      true -> :ok
      false -> System.halt(1)
    end

  args ->
    unless send_code.(Enum.join(args, " ")), do: System.halt(1)
end
