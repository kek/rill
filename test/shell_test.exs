defmodule Slussen.ShellTest do
  use ExUnit.Case, async: true

  # Plays the terminal: gives IEx these lines, and returns what it printed.
  defp session(lines) do
    path = Path.join(System.tmp_dir!(), "slussen-shell-#{System.unique_integer([:positive])}")
    options = [:binary, ifaddr: {:local, path}, active: false, packet: 4]
    {:ok, l} = :gen_tcp.listen(0, options)
    on_exit(fn -> File.rm(path) end)

    {pid, ref} = spawn_monitor(fn -> receive(do: ({:serve, s} -> Slussen.Shell.serve(s, []))) end)

    {:ok, socket} = :gen_tcp.connect({:local, path}, 0, [:binary, active: false, packet: 4])
    {:ok, server} = :gen_tcp.accept(l)
    :ok = :gen_tcp.controlling_process(server, pid)
    send(pid, {:serve, server})
    printed = terminal(socket, lines, [])
    assert_receive {:DOWN, ^ref, _, _, :normal}, 2000
    printed
  end

  defp terminal(socket, lines, printed) do
    case :gen_tcp.recv(socket, 0, 10_000) do
      {:ok, data} ->
        case :erlang.binary_to_term(data) do
          {:io, id, {:put_chars, _, chars}} ->
            tell(socket, {:io, id, :ok})
            terminal(socket, lines, [printed, chars])

          {:io, id, {:get_until, _, _, m, f, a}} ->
            {answer, lines} = read(lines, m, f, a, [])
            tell(socket, {:io, id, answer})
            terminal(socket, lines, printed)

          {:io, id, _} ->
            tell(socket, {:io, id, {:error, :enotsup}})
            terminal(socket, lines, printed)
        end

      {:error, :closed} ->
        IO.chardata_to_string(printed)
    end
  end

  defp read(lines, m, f, a, state) do
    {line, lines} = List.pop_at(lines, 0, :eof)
    line = if is_binary(line), do: String.to_charlist(line <> "\n"), else: line

    case apply(m, f, [state, line | a]) do
      {:done, {:ok, code, rest}, _} -> {{:ok, {:forms, code.()}, rest}, lines}
      {:done, answer, _} -> {answer, lines}
      {:more, state} -> read(lines, m, f, a, state)
    end
  end

  defp tell(socket, term), do: :gen_tcp.send(socket, :erlang.term_to_binary(term))

  test "variables last, and code can take several lines" do
    assert session(["x = 5", "Enum.map(1..2,", "&(&1 * x))"]) =~ "[5, 10]"
  end

  test "shows errors and warnings from the compiler, once" do
    printed = session(["nope()", "1 + 1"])
    assert [_, _] = String.split(printed, "error: undefined function nope/0")
    assert printed =~ "\n2\n"
  end

  test "a crash does not end the session" do
    printed = session(["exit(:oops)", "1 + 1"])
    assert printed =~ "oops"
    assert printed =~ "2\n"
  end

  test "slussen's functions are there" do
    assert session(["is_function(&policy_state/0)", "is_function(&reload/0)"]) =~ "true\ntrue"
  end
end
