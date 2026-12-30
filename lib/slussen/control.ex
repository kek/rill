defmodule Slussen.Control do
  @moduledoc """
  Runs Elixir code from `bin/slussenctl` inside slussen. The socket is in
  `$XDG_RUNTIME_DIR`, which only its owner can open; there is no network port.
  """

  use Task, restart: :permanent

  def start_link(_), do: Task.start_link(__MODULE__, :run, [])

  def path,
    do:
      Path.join(
        System.fetch_env!("XDG_RUNTIME_DIR"),
        "slussen-#{System.get_env("WAYLAND_DISPLAY")}.sock"
      )

  def run do
    File.rm(path())
    {:ok, l} = :gen_tcp.listen(0, [:binary, ifaddr: {:local, path()}, active: false, packet: 4])
    File.chmod!(path(), 0o600)
    accept(l)
  end

  @doc false
  def accept(l) do
    {:ok, c} = :gen_tcp.accept(l)

    # By full name, so that code loaded since then is used.
    spawn(fn -> receive(do: (:go -> __MODULE__.serve(c))) end)
    |> tap(&:gen_tcp.controlling_process(c, &1))
    |> send(:go)

    __MODULE__.accept(l)
  end

  @doc false
  def serve(c) do
    case :gen_tcp.recv(c, 0, 5000) do
      # No code starts with a zero.
      {:ok, <<0, opts::binary>>} -> Slussen.Shell.serve(c, :erlang.binary_to_term(opts))
      {:ok, code} -> :gen_tcp.send(c, evaluate(code))
      _ -> :ok
    end

    :gen_tcp.close(c)
  end

  def evaluate(code) do
    {:ok, out} = StringIO.open("")
    Process.group_leader(self(), out)

    # What the compiler says goes to slussen's log if nobody takes it.
    {{ok?, result}, said} =
      Code.with_diagnostics(fn ->
        try do
          {value, _} =
            Code.eval_string(
              "import Slussen.WM; import Slussen.Reload, only: [reload: 0, rollback: 0]\n" <> code
            )

          {true, inspect(value, pretty: true, limit: :infinity)}
        catch
          kind, reason -> {false, Exception.format(kind, reason, __STACKTRACE__)}
        end
      end)

    {_, printed} = StringIO.contents(out)
    said = for d <- said, do: "#{d.severity}: #{d.message}\n"
    # An answer that starts with "** " is a failure.
    if ok?, do: IO.iodata_to_binary([said, printed, result]), else: failure(result, printed, said)
  end

  defp failure(result, printed, said) do
    IO.iodata_to_binary([result, "\n", said, printed]) |> String.trim_trailing()
  end
end
