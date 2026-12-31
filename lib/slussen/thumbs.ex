defmodule Slussen.Thumbs do
  @moduledoc """
  Pictures of windows, for the overview, Alt+Tab and hiding. River copies each window into memory
  that it then shows scaled down, so the pixels never pass through slussen.

  Kept in the runtime's state under `:thumbs`, only while one of them is open:
  `%{g, only, handles: %{obj => identifier}, shots: %{identifier => shot}}`.
  """

  alias Slussen.Wayland.Conn

  @list "ext_foreign_toplevel_list_v1"
  @sources "ext_foreign_toplevel_image_capture_source_manager_v1"
  @copies "ext_image_copy_capture_manager_v1"
  # XRGB, ARGB, XBGR and ABGR, all with four bytes for a pixel.
  @formats [1, 0, 0x34324258, 0x34324241]

  @doc """
  Ask for a picture of every window, or `only` of those in a list of identifiers.
  `nil` if river cannot do it.
  """
  def start(conn, registry, globals, only \\ :all) do
    names = for i <- [@list, @sources, @copies], do: {i, name(globals, i)}

    if Enum.all?(names, &elem(&1, 1)) do
      {conn, g} =
        Enum.reduce(names, {conn, %{}}, fn {i, name}, {conn, g} ->
          {conn, id} = Conn.bind(conn, registry, name, i, 1)
          {conn, Map.put(g, i, id)}
        end)

      {conn, %{g: g, only: only, handles: %{}, shots: %{}}}
    else
      {conn, nil}
    end
  end

  defp name(globals, interface),
    do: Enum.find_value(globals, fn {name, {i, _}} -> if i == interface, do: name end)

  @doc "The finished picture of a window: `{buffer, {w, h}}`, `:failed` or `nil`."
  def picture(%{shots: shots}, identifier) do
    case shots[identifier] do
      %{state: :ready} = shot -> {shot.buffer, shot.size}
      %{state: :failed} -> :failed
      _ -> nil
    end
  end

  def picture(_, _), do: :failed

  @doc "Ask for a picture of one more window, after `start/4` with a list."
  def add(conn, nil, _), do: {conn, nil}

  def add(conn, t, identifier) do
    t = %{t | only: Enum.uniq([identifier | t.only])}
    handle = Enum.find_value(t.handles, fn {obj, i} -> if i == identifier, do: obj end)

    # Without a handle it is asked for when river tells of the window.
    if handle && not is_map_key(t.shots, identifier),
      do: capture(conn, t, handle, identifier),
      else: {conn, t}
  end

  def event(conn, t, {obj, "ext_foreign_toplevel_handle_v1", :identifier, [i]}) do
    t = put_in(t.handles[obj], i)
    only = Map.get(t, :only, :all)
    if only == :all or i in only, do: capture(conn, t, obj, i), else: {conn, t}
  end

  def event(conn, t, {_, @list, :toplevel, [obj]}), do: {conn, put_in(t.handles[obj], true)}

  def event(conn, t, {obj, "ext_image_copy_capture_" <> _, name, args}) do
    case Enum.find(t.shots, fn {_, s} -> obj in [s.session, s.frame] end) do
      nil ->
        {conn, t}

      {i, shot} ->
        {conn, shot} = shot(conn, shot, name, args)
        {conn, put_in(t.shots[i], shot)}
    end
  end

  def event(conn, t, _), do: {conn, t}

  defp capture(conn, t, handle, i) do
    {conn, source} = Conn.create(conn, t.g[@sources], :create_source, [:new, handle])
    {conn, session} = Conn.create(conn, t.g[@copies], :create_session, [:new, source, 0])

    shot = %{
      source: source,
      session: session,
      frame: nil,
      buffer: nil,
      size: nil,
      formats: [],
      state: :waiting
    }

    {conn, put_in(t.shots[i], shot)}
  end

  defp shot(conn, %{state: :waiting} = s, :buffer_size, [w, h]), do: {conn, %{s | size: {w, h}}}

  defp shot(conn, %{state: :waiting} = s, :shm_format, [f]),
    do: {conn, %{s | formats: [f | s.formats]}}

  defp shot(conn, %{state: :waiting, size: {w, h}} = s, :done, _) when w > 0 and h > 0 do
    case Enum.find(@formats, &(&1 in s.formats)) do
      nil -> {conn, %{s | state: :failed}}
      format -> {conn, %{s | state: {:needs_buffer, format}}}
    end
  end

  defp shot(conn, s, :ready, _), do: {conn, %{s | state: :ready}}

  defp shot(conn, s, n, _) when n in [:failed, :stopped] and s.state != :ready,
    do: {conn, %{s | state: :failed}}

  defp shot(conn, s, _, _), do: {conn, s}

  @doc "Give river memory to copy into, where it is waiting for that."
  def buffers(conn, t, make) do
    Enum.reduce(t.shots, {conn, t}, fn
      {i, %{state: {:needs_buffer, format}, size: {w, h}} = s}, {conn, t} ->
        {conn, buffer} = make.(conn, w, h, format)
        {conn, frame} = Conn.create(conn, s.session, :create_frame, [:new])
        conn = Conn.request(conn, frame, :attach_buffer, [buffer])
        conn = Conn.request(conn, frame, :damage_buffer, [0, 0, w, h])
        conn = Conn.request(conn, frame, :capture)
        {conn, put_in(t.shots[i], %{s | buffer: buffer, frame: frame, state: :copying})}

      _, acc ->
        acc
    end)
  end

  @doc "Let go of everything."
  def stop(conn, nil), do: conn

  def stop(conn, t) do
    objects =
      Enum.flat_map(t.shots, fn {_, s} -> [s.frame, s.session, s.source, s.buffer] end) ++
        Map.keys(t.handles)

    conn = Conn.request(conn, t.g[@list], :stop)

    (Enum.reject(objects, &is_nil/1) ++ Map.values(t.g))
    |> Enum.reduce(conn, &Conn.request(&2, &1, :destroy))
  end
end
