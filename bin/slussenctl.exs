path =
  Path.join(
    System.fetch_env!("XDG_RUNTIME_DIR"),
    "slussen-#{System.get_env("WAYLAND_DISPLAY")}.sock"
  )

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
