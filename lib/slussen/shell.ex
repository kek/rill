defmodule Slussen.Shell do
  @moduledoc """
  IEx inside slussen, for a terminal at the other end of the socket. No network
  port, unlike IEx on a remote node.

  A program asks for input and prints by sending messages to its group leader.
  Here that is a process that passes them on to `bin/slussenctl.exs`, which gives
  them to its terminal and sends back the answers.
  """

  # What both sides send, as Erlang terms:
  #
  #   to the terminal     {:io, id, request}   {:expanded, id, answer}
  #   from the terminal   {:io, id, answer}    {:expand, id, text}   :interrupt

  @doc "Runs until the session ends or the terminal goes away."
  def serve(socket, opts) do
    {:ok, _} = Application.ensure_all_started(:iex)
    IEx.configure(colors: [enabled: opts[:ansi] == true])
    Process.flag(:trap_exit, true)
    leader = self()
    rc = Application.app_dir(:slussen, "priv/iex.exs")

    server =
      spawn_link(fn ->
        Process.group_leader(self(), leader)
        IEx.Server.run(dot_iex: rc)
      end)

    :ok = :inet.setopts(socket, active: true)
    loop(%{socket: socket, server: server, asked: %{}, next: 0, expand?: false, said: nil})
  end

  @doc false
  def loop(s) do
    receive do
      {:io_request, from, ref, request} ->
        __MODULE__.loop(request(s, from, ref, request))

      {:tcp, _, data} ->
        __MODULE__.loop(from_terminal(s, :erlang.binary_to_term(data)))

      {:tcp_closed, _} ->
        stop(s)

      {:EXIT, pid, _} when pid == s.server ->
        stop(s)

      _ ->
        __MODULE__.loop(s)
    end
  end

  # Also what is still running, such as an endless loop.
  defp stop(s) do
    kill_evaluator(s.server)
    Process.exit(s.server, :kill)
    :gen_tcp.close(s.socket)
  end

  defp kill_evaluator(server) do
    if pid = evaluator(server), do: Process.exit(pid, :kill)
  end

  defp evaluator(server) do
    with {:dictionary, d} <- Process.info(server, :dictionary), do: d[:evaluator]
  end

  # Errors and warnings from the compiler since last time; see priv/iex.exs.
  # `said` is whose they were and how many we have shown.
  defp diagnostics(s) do
    with pid when is_pid(pid) <- evaluator(s.server),
         {_, {all, false}} <- Process.info(pid, {:dictionary, :elixir_code_diagnostics}) do
      shown = with {^pid, n} <- s.said, do: n, else: (_ -> 0)

      for d <- all |> Enum.take(max(length(all) - shown, 0)) |> Enum.reverse(),
          do: tell(s, {:io, nil, {:put_chars, :unicode, "#{d.severity}: #{d.message}\n"}})

      %{s | said: {pid, length(all)}}
    else
      _ -> s
    end
  end

  defp from_terminal(s, {:io, id, answer}) do
    case Map.pop(s.asked, id) do
      {{from, ref}, asked} ->
        send(from, {:io_reply, ref, answer(answer)})
        %{s | asked: asked}

      {nil, _} ->
        s
    end
  end

  defp from_terminal(s, :interrupt) do
    Process.exit(s.server, :interrupt)
    s
  end

  # Tab. In a process of its own, since it asks IEx what variables there are, and
  # IEx may be waiting for us.
  defp from_terminal(s, {:expand, id, text}) do
    spawn(fn ->
      answer =
        try do
          if s.expand?, do: IEx.Autocomplete.expand(text, s.server), else: {:yes, [], []}
        catch
          _, _ -> {:no, [], []}
        end

      tell(s, {:expanded, id, answer})
    end)

    s
  end

  # Functions stay on their own side: here the terminal has read the code already.
  defp answer({:ok, {:forms, forms}, rest}), do: {:ok, fn -> forms end, rest}
  defp answer(answer), do: answer

  defp request(s, from, ref, {:setopts, opts}) do
    send(from, {:io_reply, ref, :ok})

    case opts[:expand_fun] do
      nil -> s
      # IEx turns completion off while it runs something.
      fun -> %{s | expand?: Function.info(fun, :module) == {:module, IEx.Autocomplete}}
    end
  end

  defp request(s, from, ref, {:put_chars, encoding, m, f, a}) do
    chars = apply(m, f, a)
    request(s, from, ref, {:put_chars, encoding, chars})
  catch
    _, _ ->
      send(from, {:io_reply, ref, {:error, :put_chars}})
      s
  end

  # IEx says how to leave a shell of its own, which is not how to leave this one. The
  # terminal has its own welcome.
  defp request(s, from, ref, {:put_chars, _, "Interactive Elixir (" <> _}) do
    send(from, {:io_reply, ref, :ok})
    s
  end

  defp request(s, from, ref, {:requests, _}) do
    send(from, {:io_reply, ref, {:error, :enotsup}})
    s
  end

  defp request(s, from, ref, request), do: ask(s, from, ref, request)

  defp ask(s, from, ref, request) do
    s = diagnostics(s)
    tell(s, {:io, s.next, request})
    %{s | next: s.next + 1, asked: Map.put(s.asked, s.next, {from, ref})}
  end

  defp tell(s, term), do: :gen_tcp.send(s.socket, :erlang.term_to_binary(term))
end
