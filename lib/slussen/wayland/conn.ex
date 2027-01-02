defmodule Slussen.Wayland.Conn do
  @moduledoc """
  A Wayland client connection as a plain value: the wire protocol over a unix
  socket, including passing file descriptors. No C is involved.
  """

  alias Slussen.Wayland.Protocol
  import Bitwise

  defstruct [:sock, buf: "", out: [], objects: %{1 => {"wl_display", 1}}, next: 2, free: []]

  @display 1

  def connect(name \\ System.get_env("WAYLAND_DISPLAY") || "wayland-0") do
    path = Path.expand(name, System.fetch_env!("XDG_RUNTIME_DIR"))

    with {:ok, sock} <- :socket.open(:local, :stream, :default),
         :ok <- :socket.connect(sock, %{family: :local, path: path}) do
      {:ok, %__MODULE__{sock: sock}}
    end
  end

  def close(c), do: :socket.close(c.sock)

  @doc "Send a request. Unsent bytes stay queued until `flush/1`."
  def request(c, id, name, args \\ []) do
    {conn, _new} = create(c, id, name, args)
    conn
  end

  @doc "Send a request with one `:new` argument; returns the new object's id too."
  def create(c, id, name, args) do
    {interface, version} = Map.fetch!(c.objects, id)
    {opcode, sig, destructor?} = Protocol.request(interface, name)
    {c, body, new, fds} = encode(c, sig, args, version)
    body = IO.iodata_to_binary(body)
    msg = <<id::native-32, (byte_size(body) + 8) <<< 16 ||| opcode::native-32, body::binary>>
    c = if fds == [], do: %{c | out: [c.out, msg]}, else: send_fds(flush(c), msg, fds)
    c = if destructor?, do: %{c | objects: Map.delete(c.objects, id)}, else: c
    {c, new}
  end

  def bind(c, registry, name, interface, version) do
    {c, id} = alloc(c, interface, version)

    body =
      IO.iodata_to_binary([
        <<name::native-32>>,
        str(interface),
        <<version::native-32, id::native-32>>
      ])

    msg = <<registry::native-32, (byte_size(body) + 8) <<< 16::native-32, body::binary>>
    {%{c | out: [c.out, msg]}, id}
  end

  def display, do: @display

  def flush(%{out: []} = c), do: c

  def flush(c) do
    :ok = :socket.send(c.sock, c.out, 5000)
    %{c | out: []}
  end

  defp send_fds(c, msg, fds) do
    ctrl = [%{level: :socket, type: :rights, data: IO.iodata_to_binary(fds)}]
    :ok = :socket.sendmsg(c.sock, %{iov: [msg], ctrl: ctrl}, 5000)
    c
  end

  @doc """
  Read whatever has arrived. Returns `{events, conn}`, and arranges for a
  `{:"$socket", sock, :select, _}` message when there is more.
  """
  def read(c, events \\ []) do
    case :socket.recvmsg(c.sock, 0, 256, [], :nowait) do
      {:ok, %{iov: iov, ctrl: ctrl}} ->
        data = IO.iodata_to_binary(iov)

        if data == "" do
          {events ++ [{:closed, :closed}], c}
        else
          fds = for %{type: :rights, data: fds} <- ctrl, <<fd::native-32 <- fds>>, do: fd
          # Not in the struct, which may be from before there were any.
          c = Map.update(c, :fds, fds, &(&1 ++ fds))
          {new, c} = parse(%{c | buf: c.buf <> data}, [])
          read(c, events ++ new)
        end

      {:select, _} ->
        {events, c}

      {:error, reason} ->
        {events ++ [{:closed, reason}], c}
    end
  end

  defp parse(%{buf: <<id::native-32, head::native-32, rest::binary>>} = c, acc)
       when byte_size(rest) >= (head >>> 16) - 8 do
    len = (head >>> 16) - 8
    <<body::binary-size(^len), rest::binary>> = rest
    c = %{c | buf: rest}

    case c.objects do
      %{^id => {interface, version}} ->
        {name, sig} = Protocol.event(interface, head &&& 0xFFFF)
        {args, c} = decode(sig, body, version, c, [])
        parse(gone(c, id, name, args), [{id, interface, name, args} | acc])

      # An event for something we have already destroyed.
      _ ->
        parse(c, acc)
    end
  end

  defp parse(c, acc), do: {Enum.reverse(acc), c}

  defp gone(c, @display, :delete_id, [id]),
    do: %{c | objects: Map.delete(c.objects, id), free: [id | c.free]}

  defp gone(c, _, _, _), do: c

  defp alloc(%{free: [id | free]} = c, interface, version),
    do: {%{c | free: free, objects: Map.put(c.objects, id, {interface, version})}, id}

  defp alloc(%{next: id} = c, interface, version),
    do: {%{c | next: id + 1, objects: Map.put(c.objects, id, {interface, version})}, id}

  defp encode(c, sig, args, version) do
    {c, body, new, fds} =
      Enum.zip_reduce(sig, args, {c, [], nil, []}, fn
        {:new_id, interface}, :new, {c, body, _, fds} ->
          {c, id} = alloc(c, interface, version)
          {c, [body, <<id::native-32>>], id, fds}

        # A binary fd, as :prim_file.get_handle/1 gives it.
        {:fd, _}, fd, {c, body, new, fds} ->
          {c, body, new, fds ++ [fd]}

        {type, _}, value, {c, body, new, fds} ->
          {c, [body, value(type, value)], new, fds}
      end)

    true = length(sig) == length(args)
    {c, body, new, fds}
  end

  defp value(:int, v), do: <<round(v)::native-signed-32>>
  defp value(:uint, v), do: <<v::native-32>>
  defp value(:object, nil), do: <<0::32>>
  defp value(:object, v), do: <<v::native-32>>
  defp value(:fixed, v), do: <<round(v * 256)::native-signed-32>>
  defp value(:string, v), do: str(v)

  defp str(s) do
    len = byte_size(s) + 1
    [<<len::native-32>>, s, 0, :binary.copy(<<0>>, pad(len))]
  end

  defp pad(len), do: rem(4 - rem(len, 4), 4)

  defp decode([], _, _, c, acc), do: {Enum.reverse(acc), c}

  defp decode([{type, interface} | sig], body, version, c, acc) do
    case {type, body} do
      {:int, <<v::native-signed-32, r::binary>>} ->
        decode(sig, r, version, c, [v | acc])

      {:uint, <<v::native-32, r::binary>>} ->
        decode(sig, r, version, c, [v | acc])

      {:fixed, <<v::native-signed-32, r::binary>>} ->
        decode(sig, r, version, c, [v / 256 | acc])

      {:object, <<v::native-32, r::binary>>} ->
        decode(sig, r, version, c, [if(v == 0, do: nil, else: v) | acc])

      {:new_id, <<v::native-32, r::binary>>} ->
        c = %{c | objects: Map.put(c.objects, v, {interface, version})}
        decode(sig, r, version, c, [v | acc])

      # It stays open, since Erlang has no way to close it. Only keymaps come this way.
      {:fd, r} ->
        {fd, fds} = List.pop_at(Map.get(c, :fds, []), 0)
        decode(sig, r, version, Map.put(c, :fds, fds), [fd | acc])

      {t, <<0::32, r::binary>>} when t in [:string, :array] ->
        decode(sig, r, version, c, [if(t == :string, do: nil, else: "") | acc])

      {t, <<len::native-32, r::binary>>} ->
        padding = pad(len)
        n = if t == :string, do: len - 1, else: len
        skip = len - n + padding
        <<v::binary-size(^n), _::binary-size(^skip), r::binary>> = r
        decode(sig, r, version, c, [v | acc])
    end
  end
end
