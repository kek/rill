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

  defp accept(l) do
    {:ok, c} = :gen_tcp.accept(l)

    spawn(fn -> receive(do: (:go -> serve(c))) end)
    |> tap(&:gen_tcp.controlling_process(c, &1))
    |> send(:go)

    accept(l)
  end

  defp serve(c) do
    with {:ok, code} <- :gen_tcp.recv(c, 0, 5000), do: :gen_tcp.send(c, evaluate(code))
    :gen_tcp.close(c)
  end

  def evaluate(code) do
    {:ok, out} = StringIO.open("")
    Process.group_leader(self(), out)

    result =
      try do
        {value, _} =
          Code.eval_string(
            "import Slussen.WM; import Slussen.Reload, only: [reload: 0, rollback: 0]\n" <> code
          )

        inspect(value, pretty: true, limit: :infinity)
      catch
        kind, reason -> "** " <> Exception.format(kind, reason, __STACKTRACE__)
      end

    {_, printed} = StringIO.contents(out)
    printed <> result
  end
end
