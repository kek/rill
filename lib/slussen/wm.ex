defmodule Slussen.WM do
  @moduledoc """
  The river client. Feeds what happens to the policy as events, and makes river
  match the policy's view. Holds no opinions about window management itself.

  River's protocol alternates between manage sequences (sizes, focus, bindings)
  and render sequences (positions, stacking, borders); see `manage/1` and
  `render/1`. Everything is sent as a difference from what was sent before.
  """

  use GenServer
  require Logger
  import Bitwise
  alias Slussen.{Anim, Font, Keymap, Keys, Thumbs}
  alias Slussen.Wayland.Conn

  @pointer 1
  @shapes %{default: 1, crosshair: 8, move: 13}
          |> Map.merge(%{
            8 => 18,
            1 => 19,
            9 => 20,
            5 => 21,
            2 => 22,
            10 => 23,
            6 => 24,
            4 => 25
          })
  @globals %{
    "wl_compositor" => 4,
    "wl_shm" => 1,
    "wp_viewporter" => 1,
    "wp_fractional_scale_manager_v1" => 1,
    "wp_cursor_shape_manager_v1" => 1,
    "wp_single_pixel_buffer_manager_v1" => 1,
    "wp_alpha_modifier_v1" => 1,
    "river_window_manager_v1" => 4,
    "river_xkb_bindings_v1" => 3,
    "river_layer_shell_v1" => 1
  }
  # Only in a patched river: says when a program wants a window of its own in front.
  @activation "river_xdg_activation_v1"
  # Alt+Tab shows pictures only when Alt is held this long, in milliseconds.
  @hold 120
  # How long hiding or bringing back a window may wait for its picture. After that
  # a plain card moves instead.
  @patience 100
  @modal %{
    "escape" => :cancel,
    "return" => :accept,
    "up" => {:select, -1},
    "down" => {:select, 1},
    "left" => {:select_side, -1},
    "right" => {:select_side, 1}
  }
  @arrows ~w(up down left right)

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Do something as if a key was bound to it."
  def action(action), do: GenServer.call(__MODULE__, {:event, {:key, action}})
  def event(event), do: GenServer.call(__MODULE__, {:event, event})
  @doc "What a layout program gets to see."
  def desktop, do: GenServer.call(__MODULE__, :desktop)
  @doc "Place and focus windows, all in one go. See `Slussen.Policy.plan/2`."
  def plan(steps), do: GenServer.call(__MODULE__, {:plan, steps})

  @doc """
  Save the last program that a model wrote and you agreed to, next to the config. Gives the
  action to put on a key.
  """
  def save(name), do: Slussen.Ask.save(name, policy_state()[:agreed])
  def policy_state, do: GenServer.call(__MODULE__, :policy_state)
  def view, do: GenServer.call(__MODULE__, :view)

  @doc """
  Use the `:light` or the `:dark` colors, or `:auto` to follow the desktop. Until slussen
  starts again, or `mode` is changed in the config.
  """
  def mode(mode) when mode in [:auto, :light, :dark], do: GenServer.call(__MODULE__, {:mode, mode})
  @doc "Change the policy's state with a function. For experiments."
  def update(fun), do: GenServer.call(__MODULE__, {:update, fun})

  ## Start

  @impl true
  def init(opts) do
    Process.flag(:message_queue_data, :off_heap)
    settings = without_key(opts[:config] || Slussen.Config.defaults())
    config = Slussen.Config.in_mode(settings, first_mode(settings))
    Slussen.Appearance.again()
    {:ok, conn} = Conn.connect()
    {conn, registry} = Conn.create(conn, Conn.display(), :get_registry, [:new])
    {conn, _} = Conn.create(conn, Conn.display(), :sync, [:new])

    s = %{
      conn: conn,
      registry: registry,
      globals: %{},
      g: nil,
      # As in the file, and then with the colors of the mode as `colors`.
      settings: settings,
      config: config,
      mode: settings.mode,
      desktop_mode: :light,
      p: %{config.policy.new(config) | saved: load_snapshot()},
      view: nil,
      queue: [],
      fresh: %{},
      effects: [],
      dirty: false,
      signature: nil,
      ids: %{},
      next_id: 1,
      windows: %{},
      outputs: %{},
      seat: nil,
      focus_sent: 0,
      layer_focus: nil,
      op_sent: nil,
      mods_sent: 0,
      output_sent: nil,
      bindings: %{},
      cursor_sent: nil,
      ptr: nil,
      ui: %{},
      order: [],
      solid: %{},
      buffers: %{},
      scale: 1.0,
      refresh: 60.0,
      ghost: nil,
      list_alpha: 1.0,
      # The timer and the callback for the next step of an animation.
      frame: false,
      callback: nil,
      snapshot: nil,
      # The program in EYG that was last run: its id, code and how many answers it had.
      program: nil,
      # The pictures that are shown, and since when Alt+Tab has been held.
      thumbs: nil,
      held_since: nil
    }

    {:ok, s, {:continue, :read}}
  end

  @impl true
  def handle_continue(:read, s), do: {:noreply, read(s)}

  @impl true
  def handle_info({:"$socket", _, :select, _}, s), do: {:noreply, read(s)}
  def handle_info(:frame, s), do: {:noreply, %{s | frame: false} |> poke() |> flush()}

  def handle_info(:save, s) do
    save_snapshot(s.snapshot)
    {:noreply, s}
  end

  def handle_info({:config, settings}, s) do
    settings = without_key(settings)
    mode = if settings.mode == s[:settings][:mode], do: s.mode, else: settings.mode
    s = s |> Map.merge(%{settings: settings, mode: mode}) |> recolor()
    {:noreply, s |> metrics() |> poke() |> flush()}
  end

  def handle_info({:desktop_mode, mode}, s),
    do: {:noreply, s |> Map.put(:desktop_mode, mode) |> recolor() |> poke() |> flush()}

  # New code is loaded. The next call into any module already uses it.
  def handle_info(:code_changed, s) do
    # Not from here, since the supervisor could be waiting for this process.
    spawn(&Slussen.Application.start_new/0)
    {:noreply, %{s | p: s.config.policy.migrate(s.p)} |> poke() |> flush()}
  end

  # From `Slussen.Eyg` and `Slussen.Ask`.
  def handle_info({:program, _, {:say, text}}, s) do
    Slussen.Reload.notify(text)
    {:noreply, s}
  end

  def handle_info({:program, _, _} = event, s),
    do: {:noreply, s |> tell(event) |> poke() |> flush()}

  # A key that is held down in the box.
  def handle_info({:repeat, ref, input}, s) do
    case s[:keyboard] do
      %{repeat: ^ref, every: every} ->
        Process.send_after(self(), {:repeat, ref, input}, every)
        {:noreply, s |> tell({:box, input}) |> poke() |> flush()}

      _ ->
        {:noreply, s}
    end
  end

  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def handle_call({:event, event}, _, s), do: {:reply, :ok, s |> tell(event) |> poke() |> flush()}
  def handle_call(:desktop, _, s), do: {:reply, s.config.policy.desktop(s.p), s}

  def handle_call({:plan, steps}, _, s) do
    case s.config.policy.plan(s.p, steps) do
      {:ok, p} ->
        _ = s.config.policy.view(p)
        {:reply, :ok, %{s | p: p} |> poke() |> flush()}

      error ->
        {:reply, error, s}
    end
  rescue
    e -> {:reply, {:error, Exception.message(e)}, s}
  end

  def handle_call({:mode, mode}, _, s),
    do: {:reply, :ok, s |> Map.put(:mode, mode) |> recolor() |> poke() |> flush()}

  def handle_call(:policy_state, _, s), do: {:reply, s.p, s}
  def handle_call(:view, _, s), do: {:reply, s.view, s}

  def handle_call({:update, fun}, _, s) do
    p = fun.(s.p)
    _ = s.config.policy.view(p)
    {:reply, :ok, %{s | p: p} |> poke() |> flush()}
  rescue
    e -> {:reply, {:error, Exception.message(e)}, s}
  end

  # `Slussen.Ask` reads it when it needs it. The state here can end up in the log.
  defp without_key(settings), do: Map.delete(settings, :model)

  # Until the desktop's is known.
  defp first_mode(%{mode: :dark}), do: :dark
  defp first_mode(_), do: :light

  # Tells the policy, which chooses the colors of the borders.
  defp recolor(s) do
    mode = Map.get(s, :mode, :auto)
    mode = if mode == :auto, do: Map.get(s, :desktop_mode, :light), else: mode
    config = Slussen.Config.in_mode(Map.get(s, :settings, s.config), mode)
    s = %{s | config: config}
    tell(%{s | p: config.policy.migrate(s.p)}, {:config, config})
  end

  defp read(s) do
    {events, conn} = Conn.read(s.conn)
    s = Enum.reduce(events, %{s | conn: conn}, &wayland/2)
    s |> poke_if_changed() |> flush()
  end

  defp flush(s), do: %{s | conn: Conn.flush(s.conn)}
  defp req(s, id, name, args \\ []), do: %{s | conn: Conn.request(s.conn, id, name, args)}

  defp create(s, id, name, args) do
    {conn, new} = Conn.create(s.conn, id, name, args)
    {%{s | conn: conn}, new}
  end

  # Ask river for a manage sequence.
  defp poke(%{dirty: true} = s), do: s
  defp poke(%{g: nil} = s), do: s
  defp poke(s), do: %{req(s, s.g["river_window_manager_v1"], :manage_dirty) | dirty: true}

  defp poke_if_changed(s) do
    if s.g && (s.effects != [] or signature(s) != s.signature), do: poke(s), else: s
  end

  # Pointer motion over the desktop changes nothing unless a menu is open.
  defp signature(s), do: :erlang.phash2(Map.drop(view_of(s), [:output]))

  ## The policy, guarded: a mistake in it must not end the session

  defp tell(s, event) do
    {p, effects} = s.config.policy.handle(s.p, event)
    # Finds a state the policy cannot show now, while the old one still exists.
    _ = s.config.policy.view(p)
    %{s | p: p, effects: s.effects ++ effects}
  rescue
    e -> failed(s, event, Exception.format(:error, e, __STACKTRACE__))
  catch
    kind, reason -> failed(s, event, Exception.format(kind, reason, __STACKTRACE__))
  end

  defp failed(s, event, message) do
    Logger.error("policy failed on #{inspect(event)}: #{message}")
    Slussen.Reload.policy_failed()

    # Windows must stay known even so, or nothing could be done with them.
    case event do
      {:new, id, _} -> put_in(s.windows[id][:lost], true)
      _ -> s
    end
  end

  defp view_of(s) do
    s.config.policy.view(s.p)
  rescue
    e ->
      Logger.error("policy cannot show its state: #{Exception.message(e)}")
      Slussen.Reload.policy_failed()
      s.view || Slussen.Policy.view(Slussen.Policy.new(s.config))
  end

  ## Events from Wayland

  defp wayland({:closed, reason}, s) do
    Logger.info("river is gone (#{inspect(reason)})")
    if s.config[:halt] != false, do: System.halt(0)
    exit(:normal)
  end

  defp wayland({_, "wl_display", :error, [id, code, message]}, _),
    do: raise("Wayland protocol error #{code} on object #{inspect(id)}: #{message}")

  defp wayland({_, "wl_registry", :global, [name, interface, version]}, s),
    do: put_in(s.globals[name], {interface, version})

  defp wayland({_, "wl_registry", :global_remove, [name]}, s),
    do: %{s | globals: Map.delete(s.globals, name)}

  defp wayland({_, "wl_callback", :done, _}, %{g: nil} = s), do: setup(s)

  defp wayland({id, "wl_callback", :done, _}, %{callback: id} = s) do
    if is_reference(s.frame), do: Process.cancel_timer(s.frame)
    poke(%{s | frame: false, callback: nil})
  end

  defp wayland({_, "river_window_manager_v1", :unavailable, _}, _) do
    # Not through Logger, which would not get to write it.
    IO.puts(:stderr, "slussen: river already has a window manager")
    System.halt(2)
  end

  defp wayland({id, "river_window_manager_v1", :manage_start, _}, s),
    do: %{s | dirty: false} |> drain() |> manage() |> req(id, :manage_finish)

  defp wayland({id, "river_window_manager_v1", :render_start, _}, s),
    do: s |> drain() |> render() |> req(id, :render_finish)

  # The protocol sends state first and then says where the sequence starts.
  defp wayland({_, "river_" <> _, _, _} = event, s), do: %{s | queue: [event | s.queue]}

  defp wayland({_, "ext_" <> _, _, _} = event, %{thumbs: %{t: %{} = t} = o} = s) do
    {conn, t} = Thumbs.event(s.conn, t, event)
    {conn, t} = Thumbs.buffers(conn, t, &empty_buffer(&1, s.g["wl_shm"], &2, &3, &4))
    s = %{s | conn: conn, thumbs: %{o | t: t}}
    # A picture is there: river has to be asked for a turn to show it.
    if match?({_, _, e, _} when e in [:ready, :failed], event), do: poke(s), else: s
  end

  defp wayland({id, "wl_seat", :capabilities, [caps]}, s) do
    if (caps &&& @pointer) != 0 and s.seat.pointer == nil do
      {s, pointer} = create(s, id, :get_pointer, [:new])
      {s, shape} = create(s, s.g["wp_cursor_shape_manager_v1"], :get_pointer, [:new, pointer])
      %{s | seat: %{s.seat | pointer: pointer, shape: shape}}
    else
      s
    end
  end

  # The keyboard, which is only ours while the box has it.
  defp wayland({id, "wl_keyboard", name, args}, %{keyboard: %{obj: id} = k} = s) do
    case {name, args} do
      {:keymap, [format, fd, size]} ->
        text = keymap(fd, size)
        if format == 1 and text != nil, do: put_in(s.keyboard.map, Keymap.parse(text)), else: s

      {:repeat_info, [rate, delay]} ->
        every = if rate > 0, do: div(1000, rate)
        %{s | keyboard: %{k | every: every, delay: delay}}

      {:modifiers, [_, down, latched, locked, group]} ->
        %{s | keyboard: %{k | mods: down ||| latched ||| locked, group: group}}

      {:key, [_, _, key, 1]} ->
        input = k.map && Keymap.input(k.map, key, k.mods, k.group)
        ref = make_ref()

        if input && k.every && input not in [:return, :escape],
          do: Process.send_after(self(), {:repeat, ref, input}, k.delay)

        s = %{s | keyboard: %{k | repeat: ref, held: key}}
        if input, do: tell(s, {:box, input}), else: s

      {:key, [_, _, key, 0]} when key == k.held ->
        %{s | keyboard: %{k | repeat: nil}}

      {:leave, _} ->
        %{s | keyboard: %{k | repeat: nil}}

      _ ->
        s
    end
  rescue
    e ->
      Logger.error("keyboard: " <> Exception.format(:error, e, __STACKTRACE__))
      s
  end

  defp wayland({_, "wl_pointer", :enter, [serial, surface, x, y]}, s) do
    s = %{s | ptr: %{surface: surface, serial: serial, x: x, y: y}, cursor_sent: nil}
    s |> pointer_event(:motion, nil) |> cursor()
  end

  defp wayland({_, "wl_pointer", :leave, _}, s), do: %{s | ptr: nil, cursor_sent: nil}

  defp wayland({_, "wl_pointer", :motion, [_, x, y]}, %{ptr: %{}} = s),
    do: %{s | ptr: %{s.ptr | x: x, y: y}} |> pointer_event(:motion, nil) |> cursor()

  defp wayland({_, "wl_pointer", :button, [_, _, button, state]}, %{ptr: %{}} = s),
    do: pointer_event(s, if(state == 1, do: :press, else: :release), button)

  # The button was let go before river had started the drag.
  defp wayland({_, "wl_pointer", :button, [_, _, _, 0]}, s), do: tell(s, :op_release)

  defp wayland({_, "wp_fractional_scale_v1", :preferred_scale, [scale]}, s),
    do: metrics(%{s | scale: scale / 120})

  defp wayland({_, "wl_output", :mode, [flags, _, _, mhz]}, s) when (flags &&& 1) != 0 and mhz > 0,
    do: %{s | refresh: max(s.refresh, mhz / 1000)}

  defp wayland({id, "wl_buffer", :release, _}, s) do
    case Map.pop(s.buffers, id) do
      {nil, _} -> s
      {_, buffers} -> req(%{s | buffers: buffers}, id, :destroy)
    end
  end

  defp wayland(_, s), do: s

  defp pointer_event(s, kind, button) do
    %{surface: surface, x: x, y: y} = s.ptr
    desktop = s.ui.desktop

    cond do
      surface == desktop.surface ->
        {ox, oy, _, _} = desktop.sent.rect
        tell(s, {:desktop, kind, button, {x + ox, y + oy}})

      kind == :motion ->
        s

      true ->
        case Enum.find(s.windows, fn {_, w} -> w.deco && w.deco.surface == surface end) do
          {id, w} when kind == :press ->
            {bx, by, _, _} = Anim.value(w.box, now())
            m = reach(s)
            s = tell(s, {:pointer, round(bx + x - m), round(by + y - m)})
            tell(s, {:border_press, id, edges(s, w, x, y), button})

          {_, _} when kind == :release ->
            tell(s, :op_release)

          _ ->
            s
        end
    end
  end

  # When the box is first opened, also if slussen started before there was one.
  defp keyboard(%{keyboard: %{}} = s), do: s

  defp keyboard(s) do
    case Enum.find(s.conn.objects, &match?({_, {"wl_seat", _}}, &1)) do
      {seat, _} ->
        {s, obj} = create(s, seat, :get_keyboard, [:new])
        k = %{obj: obj, map: nil, mods: 0, group: 0, every: nil, delay: 0, repeat: nil, held: nil}
        Map.put(s, :keyboard, k)

      nil ->
        s
    end
  end

  # It cannot be opened again by its name, so it is read through the number itself. This
  # also closes it.
  defp keymap(nil, _), do: nil

  defp keymap(fd, size) do
    {:ok, file} = :prim_file.file_desc_to_ref(fd, [:read, :binary])

    try do
      {:ok, text} = :prim_file.pread(file, 0, size)
      String.trim_trailing(text, <<0>>)
    after
      :prim_file.close(file)
    end
  end

  ## Setup

  defp setup(s) do
    {s, g} =
      Enum.reduce(@globals, {s, %{}}, fn {interface, version}, {s, g} ->
        case Enum.find(s.globals, fn {_, {i, v}} -> i == interface and v >= version end) do
          {name, _} ->
            {conn, id} = Conn.bind(s.conn, s.registry, name, interface, version)
            {%{s | conn: conn}, Map.put(g, interface, id)}

          nil ->
            Logger.error(
              "slussen needs #{interface} version #{version}; is this river 0.5 or newer?"
            )

            System.halt(3)
        end
      end)

    s = %{s | g: g}

    s =
      Enum.reduce(s.globals, s, fn
        {name, {"wl_output", _}}, s ->
          {conn, _} = Conn.bind(s.conn, s.registry, name, "wl_output", 2)
          %{s | conn: conn}

        {name, {@activation, _}}, s ->
          {conn, id} = Conn.bind(s.conn, s.registry, name, @activation, 1)
          %{s | conn: conn, g: Map.put(s.g, @activation, id)}

        _, s ->
          s
      end)

    [:desktop, :ghost, :outline, :list] |> Enum.reduce(s, &ui_surface/2) |> metrics()
  end

  # A surface of our own: the desktop (invisible, takes clicks), the menu etc.
  defp ui_surface(key, s) do
    {s, surface} = create(s, s.g["wl_compositor"], :create_surface, [:new])
    {s, shell} = create(s, s.g["river_window_manager_v1"], :get_shell_surface, [:new, surface])
    {s, node} = create(s, shell, :get_node, [:new])
    {s, viewport} = create(s, s.g["wp_viewporter"], :get_viewport, [:new, surface])
    {s, alpha} = create(s, s.g["wp_alpha_modifier_v1"], :get_surface, [:new, surface])

    s =
      case key do
        :desktop ->
          fractional = s.g["wp_fractional_scale_manager_v1"]
          {s, _} = create(s, fractional, :get_fractional_scale, [:new, surface])
          s

        # Takes its own clicks.
        :box ->
          s

        # Clicks go through to the desktop surface.
        _ ->
          {s, region} = create(s, s.g["wl_compositor"], :create_region, [:new])
          s |> req(surface, :set_input_region, [region]) |> req(region, :destroy)
      end

    put_in(s.ui[key], %{
      surface: surface,
      shell: shell,
      node: node,
      viewport: viewport,
      alpha: alpha,
      sent: nil
    })
  end

  defp metrics(s) do
    {w, h} = Font.cell(s.config.font * s.scale)
    m = %{char: w / s.scale, row: ceil(h / s.scale) + 6, border: 2, font: s.config.font}
    tell(s, {:metrics, m})
  end

  ## Events from river, handled together at the start of a sequence

  defp drain(s) do
    {position, events} =
      s.queue |> Enum.reverse() |> Enum.split_with(&(elem(&1, 2) == :pointer_position))

    s = Enum.reduce(position ++ events, %{s | queue: []}, &river/2)

    s.fresh
    |> Enum.sort()
    |> Enum.reduce(%{s | fresh: %{}}, fn {id, attrs}, s -> tell(s, {:new, id, attrs}) end)
  end

  defp river({_, "river_window_manager_v1", :window, [obj]}, s) do
    id = s.next_id
    {s, node} = create(s, obj, :get_node, [:new])

    {s, activation} =
      if a = s.g[@activation], do: create(s, a, :get_window, [:new, obj]), else: {s, nil}

    s = if activation, do: put_in(s.ids[activation], id), else: s

    window = %{
      obj: obj,
      node: node,
      activation: activation,
      deco: nil,
      size: nil,
      proposed: nil,
      awaiting: false,
      setup: false,
      mode: :normal,
      box: nil,
      rect: nil,
      reveal: 0.0,
      shown: false,
      color: nil,
      sent: %{}
    }

    attrs = %{identifier: nil, title: nil, app_id: nil, parent: nil, hints: {0, 0, 0, 0}}

    %{
      s
      | next_id: id + 1,
        ids: Map.put(s.ids, obj, id),
        windows: Map.put(s.windows, id, window),
        fresh: Map.put(s.fresh, id, attrs)
    }
  end

  defp river({_, "river_window_manager_v1", :output, [obj]}, s) do
    {s, layer} = create(s, s.g["river_layer_shell_v1"], :get_output, [:new, obj])
    output = %{layer: layer, pos: {0, 0}, size: nil, usable: nil}
    %{s | ids: Map.put(s.ids, layer, obj), outputs: Map.put(s.outputs, obj, output)}
  end

  defp river({_, "river_window_manager_v1", :seat, [obj]}, %{seat: nil} = s) do
    {s, layer} = create(s, s.g["river_layer_shell_v1"], :get_seat, [:new, obj])
    {s, keys} = create(s, s.g["river_xkb_bindings_v1"], :get_seat, [:new, obj])
    %{s | seat: %{obj: obj, layer: layer, keys: keys, pointer: nil, shape: nil}}
  end

  # One seat is all a laptop has; others are left alone.
  defp river({_, "river_window_manager_v1", :seat, _}, s), do: s
  defp river({_, "river_window_manager_v1", :session_locked, _}, s), do: tell(s, {:locked, true})
  defp river({_, "river_window_manager_v1", :session_unlocked, _}, s), do: tell(s, {:locked, false})

  # Without a seat nothing was clicked or typed, and the focus stays where it is.
  defp river({_, "river_xdg_activation_window_v1", :activate_requested, [nil]}, s), do: s

  defp river({obj, "river_xdg_activation_window_v1", :activate_requested, [_]}, s),
    do: request(s, s.ids[obj], :activate)

  defp river({obj, "river_window_v1", :closed, _}, s) do
    {id, ids} = Map.pop(s.ids, obj)
    {w, windows} = Map.pop(s.windows, id)
    s = %{s | ids: ids, windows: windows, fresh: Map.delete(s.fresh, id)}
    s = if w.deco, do: destroy_deco(s, w.deco), else: s

    s =
      if a = w[:activation],
        do: req(%{s | ids: Map.delete(s.ids, a)}, a, :destroy),
        else: s

    # The content is gone at once, so what shrinks away is its shape.
    s =
      if w.shown and s.config.animation > 0,
        do: %{s | ghost: %{rect: Anim.value(w.box, now()), t: Anim.start(0.0, 1.0, now(), ms(s))}},
        else: s

    s |> req(w.node, :destroy) |> req(obj, :destroy) |> tell({:closed, id})
  end

  defp river({obj, "river_window_v1", :dimensions, [w, h]}, s) do
    id = s.ids[obj]
    s = update_in(s.windows[id], &%{&1 | size: {w, h}, awaiting: false})
    tell(s, {:size, id, w, h})
  end

  defp river({obj, "river_window_v1", name, args}, s) do
    id = s.ids[obj]

    attr =
      case {name, args} do
        {:title, [t]} -> {:title, t}
        {:app_id, [a]} -> {:app_id, a}
        {:identifier, [i]} -> {:identifier, i}
        {:parent, [p]} -> {:parent, s.ids[p]}
        {:dimensions_hint, hints} -> {:hints, List.to_tuple(hints)}
        _ -> nil
      end

    case {attr, s.fresh} do
      {{key, value}, %{^id => _}} -> put_in(s.fresh[id][key], value)
      {{:identifier, _}, _} -> s
      {{key, value}, _} -> tell(s, {key, id, value})
      {nil, _} -> s |> request_event(id, name, args)
    end
  end

  defp river({obj, "river_output_v1", :removed, _}, s) do
    {o, outputs} = Map.pop(s.outputs, obj)
    s = %{s | outputs: outputs, ids: Map.delete(s.ids, o.layer)}
    s |> req(o.layer, :destroy) |> req(obj, :destroy) |> tell({:output_gone, obj})
  end

  defp river({obj, "river_output_v1", :position, [x, y]}, s), do: output(s, obj, :pos, {x, y})
  defp river({obj, "river_output_v1", :dimensions, [w, h]}, s), do: output(s, obj, :size, {w, h})

  defp river({layer, "river_layer_shell_output_v1", :non_exclusive_area, area}, s),
    do: output(s, s.ids[layer], :usable, List.to_tuple(area))

  defp river({_, "river_layer_shell_seat_v1", name, _}, s) do
    case name do
      :focus_exclusive -> %{s | layer_focus: :exclusive}
      :focus_non_exclusive -> %{s | layer_focus: :shared, focus_sent: s.p[:focus_seq]}
      :focus_none -> %{s | layer_focus: nil, focus_sent: nil}
    end
  end

  defp river({obj, "river_seat_v1", :wl_seat, [name]}, %{seat: %{obj: obj}} = s) do
    {conn, _} = Conn.bind(s.conn, s.registry, name, "wl_seat", 5)
    %{s | conn: conn}
  end

  defp river({obj, "river_seat_v1", name, args}, %{seat: %{obj: obj}} = s) do
    case {name, args} do
      {:pointer_position, [x, y]} -> tell(s, {:pointer, x, y})
      {:window_interaction, [w]} -> tell(s, {:interact, s.ids[w]})
      {:op_delta, [dx, dy]} -> tell(s, {:op_delta, dx, dy})
      {:op_release, _} -> tell(s, :op_release)
      {:shell_surface_interaction, [shell]} -> box_clicked(s, shell)
      _ -> s
    end
  end

  defp river({_, "river_xkb_bindings_seat_v1", :modifiers_update, [_, new]}, s),
    do: tell(s, {:mods, new})

  defp river({obj, kind, :pressed, _}, s)
       when kind in ["river_xkb_binding_v1", "river_pointer_binding_v1"] do
    case Enum.find(s.bindings, fn {_, b} -> b.obj == obj end) do
      {{:key, _, _}, b} -> tell(s, {:key, b.action})
      {{:button, _, _}, b} -> tell(s, {:grab, b.action})
      nil -> s
    end
  end

  defp river(_, s), do: s

  defp box_clicked(s, shell),
    do: if(match?(%{shell: ^shell}, s.ui[:box]), do: tell(s, {:box, :focus}), else: s)

  defp request_event(s, id, name, args) do
    what =
      case {name, args} do
        {:maximize_requested, _} -> :maximize
        {:unmaximize_requested, _} -> :unmaximize
        {:minimize_requested, _} -> :minimize
        {:fullscreen_requested, [output]} -> {:fullscreen, output}
        {:exit_fullscreen_requested, _} -> :exit_fullscreen
        {:pointer_move_requested, _} -> :move
        {:pointer_resize_requested, [_, edges]} -> {:resize, edges}
        {:show_window_menu_requested, [x, y]} -> {:menu, x, y}
        _ -> nil
      end

    if what, do: request(s, id, what), else: s
  end

  defp request(s, id, what) do
    cond do
      not is_map_key(s.windows, id) -> s
      # Asked for before it was ever shown: tell the policy about it first.
      is_map_key(s.fresh, id) -> s |> tell_fresh(id) |> tell({:request, id, what})
      true -> tell(s, {:request, id, what})
    end
  end

  defp tell_fresh(s, id) do
    {attrs, fresh} = Map.pop(s.fresh, id)
    tell(%{s | fresh: fresh}, {:new, id, attrs})
  end

  defp output(s, obj, key, value) do
    s = put_in(s.outputs[obj][key], value)

    case s.outputs[obj] do
      %{pos: {x, y}, size: {w, h}} = o ->
        tell(s, {:output, obj, {x, y, w, h}, o.usable || {x, y, w, h}})

      _ ->
        s
    end
  end

  ## Manage sequence: sizes, modes, focus, bindings

  defp manage(s) do
    s = %{s | view: view_of(s)}
    s = if s.view[:box], do: s |> ensure_ui(:box) |> keyboard(), else: s
    now = now()
    s = s |> bindings() |> track(now)

    s = Enum.reduce(s.view.windows, s, &manage_window/2)
    s = s |> op() |> focus()

    s =
      if s.seat && s.view.watch_mods != s.mods_sent,
        do: %{
          req(s, s.seat.keys, :modifiers_watch, [s.view.watch_mods])
          | mods_sent: s.view.watch_mods
        },
        else: s

    s =
      if s.view.output != s.output_sent and is_map_key(s.outputs, s.view.output),
        do: %{req(s, s.outputs[s.view.output].layer, :set_default) | output_sent: s.view.output},
        else: s

    s = Enum.reduce(s.effects, %{s | effects: []}, &effect/2)
    s = programs(s, s.view[:programs] || [])
    %{s | signature: signature(s)} |> remember() |> cursor_size() |> cursor()
  end

  # Run again each time there is a new answer. The code is from when it started.
  defp programs(s, wanted) do
    {now, gone} = s |> Map.get(:programs, %{}) |> Map.split(for w <- wanted, do: w.id)
    for {_, %{work: pid}} <- gone, pid, do: send(pid, :stop)
    Map.put(s, :programs, Map.new(wanted, &{&1.id, program(now[&1.id], &1)}))
  end

  defp program(nil, %{id: id, file: file} = want) do
    file = if match?({:own, _}, file), do: own(file), else: Path.expand(file)

    case File.read(file) do
      {:ok, code} ->
        program(%{code: code, file: file, answers: nil, work: nil}, want)

      {:error, reason} ->
        send(self(), {:program, id, {:say, "#{file}: #{:file.format_error(reason)}"}})
        send(self(), {:program, id, :done})
        %{code: "", file: file, answers: length(want.answers), work: nil}
    end
  end

  defp program(now, %{id: id, answers: answers}) do
    n = length(answers)
    if n != now.answers, do: Slussen.Eyg.run(id, now.file, now.code, answers)
    %{now | answers: n}
  end

  defp own({:own, name}), do: Application.app_dir(:slussen, "priv/eyg/" <> name)

  defp effect({:spawn, command}, s) do
    spawn(fn -> launch(command) end)
    s
  end

  defp effect({:pick_with, command, windows}, s) do
    spawn(fn ->
      {out, _} =
        System.cmd("sh", ["-c", command],
          env: [{"SLUSSEN_WINDOWS", windows} | clean_env()],
          cd: home()
        )

      with {id, _} <- Integer.parse(out), do: action({:activate, id})
    end)

    s
  end

  defp effect({:work, id, n, request}, s) do
    pid = Slussen.Ask.run(id, n, request, s.config.policy, s.p)
    if s[:programs][id], do: put_in(s.programs[id].work, pid), else: s
  end

  defp effect({:stop, id}, s) do
    if pid = s[:programs][id][:work], do: send(pid, :stop)
    s
  end

  defp effect({:later, ms, event}, s) do
    Process.send_after(self(), event, ms)
    s
  end

  defp effect({:save, program}, s) do
    Slussen.Reload.notify(Slussen.Ask.save_last(program))
    s
  end

  defp effect({:say, text}, s) do
    Slussen.Reload.notify(text)
    s
  end

  defp effect({:close, id}, s),
    do: if(w = s.windows[id], do: req(s, w.obj, :close), else: s)

  defp effect(:exit, s), do: req(s, s.g["river_window_manager_v1"], :exit_session)

  defp effect(other, s) do
    Logger.warning("unknown effect #{inspect(other)}")
    s
  end

  # In its own session, so it outlives slussen, in the home folder rather than
  # where slussen runs, and without what bin/slussen and Erlang put in the
  # environment.
  defp launch(command) do
    System.cmd("setsid", ["-f", "sh", "-c", "exec >/dev/null 2>&1\n" <> command],
      env: clean_env(),
      cd: home()
    )
  end

  # Programs should still start when it is missing.
  defp home, do: Enum.find([System.user_home(), "/"], &(&1 && File.dir?(&1)))

  defp clean_env do
    ours = ~w(MIX_ENV SLUSSEN_RUN SLUSSEN_SRC SLUSSEN_PATH ROOTDIR BINDIR EMU PROGNAME)

    [
      {"PATH", System.get_env("SLUSSEN_PATH") || System.get_env("PATH")}
      | Enum.map(ours, &{&1, nil})
    ]
  end

  defp manage_window(v, s) do
    case s.windows[v.id] do
      nil ->
        s

      w ->
        s =
          if w.setup do
            s
          else
            # We draw the border; the window can ask for everything but a menu bar.
            s |> req(w.obj, :use_ssd) |> req(w.obj, :set_capabilities, [15])
          end

        s = mode(s, w, v)
        w = s.windows[v.id]

        # Told that its size is not its own choice, a window keeps to it. Ghostty
        # else goes back to its configured size a moment after it has opened.
        held = if v.want == {0, 0}, do: 0, else: 15

        {s, w} =
          if held != Map.get(w.sent, :tiled, 0),
            do: {req(s, w.obj, :set_tiled, [held]), put_in(w.sent[:tiled], held)},
            else: {s, w}

        # While a window shrinks into place it keeps its old content; it is told
        # its new size when it gets there.
        shrinking? =
          Anim.running?(w.box) and w.size != nil and v.want != {0, 0} and
            (elem(v.want, 0) < elem(w.size, 0) or elem(v.want, 1) < elem(w.size, 1))

        {s, w} =
          if v.want != w.proposed and v.mode != :fullscreen and not shrinking? do
            {pw, ph} = v.want
            {req(s, w.obj, :propose_dimensions, [pw, ph]), %{w | proposed: v.want, awaiting: true}}
          else
            {s, w}
          end

        put_in(s.windows[v.id], %{w | setup: true, mode: v.mode})
    end
  end

  defp mode(s, %{sent: sent} = w, v) do
    was = Map.get(sent, :mode, :normal)
    was_out = Map.get(sent, :output)

    if was == v.mode and was_out == v.output do
      s
    else
      s =
        cond do
          v.mode == :fullscreen and is_map_key(s.outputs, v.output) ->
            s |> req(w.obj, :fullscreen, [v.output]) |> req(w.obj, :inform_fullscreen)

          was == :fullscreen ->
            s = s |> req(w.obj, :exit_fullscreen) |> req(w.obj, :inform_not_fullscreen)
            {x, y, _, _} = v.rect || {0, 0, 0, 0}
            req(s, w.node, :set_position, [x, y])

          true ->
            s
        end

      s =
        cond do
          v.mode == :maximized -> req(s, w.obj, :inform_maximized)
          was == :maximized -> req(s, w.obj, :inform_unmaximized)
          true -> s
        end

      # Whatever it was told before, its size is unknown again now.
      proposed = if was == :fullscreen, do: nil, else: w.proposed
      sent = Map.merge(sent, %{mode: v.mode, output: v.output}) |> Map.delete(:pos)
      put_in(s.windows[v.id], %{w | sent: sent, proposed: proposed})
    end
  end

  defp op(%{seat: nil} = s), do: s

  defp op(s) do
    case {s.op_sent, s.view.op} do
      {same, same} ->
        s

      {was, now} ->
        s = if was, do: req(s, s.seat.obj, :op_end), else: s

        s =
          if was && was.kind == :resize && s.windows[was.id],
            do: req(s, s.windows[was.id].obj, :inform_resize_end),
            else: s

        s =
          if now do
            s = req(s, s.seat.obj, :op_start_pointer)
            if now.kind == :resize, do: req(s, s.windows[now.id].obj, :inform_resize_start), else: s
          else
            s
          end

        %{s | op_sent: now, cursor_sent: nil}
    end
  end

  defp focus(%{seat: nil} = s), do: s
  defp focus(%{layer_focus: :exclusive} = s), do: s
  defp focus(%{view: %{focus_seq: seq}, focus_sent: seq} = s), do: s

  defp focus(s) do
    s = %{s | focus_sent: s.view.focus_seq}

    case s.windows[s.view.focus] do
      _ when is_map_key(s.view, :box) and s.view.box != nil and s.view.box.focused ->
        req(s, s.seat.obj, :focus_shell_surface, [s.ui.box.shell])

      nil ->
        req(s, s.seat.obj, :clear_focus)

      w ->
        req(s, s.seat.obj, :focus_window, [w.obj])
    end
  end

  defp bindings(%{seat: nil} = s), do: s

  defp bindings(s) do
    keys =
      for {k, action} <- s.config.keys,
          {sym, mods} = Keys.parse(k),
          into: %{},
          do: {{:key, sym, mods}, action}

    # Alt is still down while the switcher is open.
    modal =
      for {k, action} <- @modal,
          mods <- [0, 8],
          {sym, _} = Keys.parse(k),
          into: %{},
          do: {{:key, sym, mods}, action}

    # Shift with the arrows, also with Alt or Super still down.
    shifted =
      for k <- @arrows,
          mods <- [1, 9, 65],
          {sym, _} = Keys.parse(k),
          into: %{},
          do: {{:key, sym, mods}, {:shift, @modal[k]}}

    buttons =
      for {b, action} <- s.config.pointer,
          {code, mods} = Slussen.Config.button(b),
          into: %{},
          do: {{:button, code, mods}, action}

    wanted = modal |> Map.merge(shifted) |> Map.merge(keys) |> Map.merge(buttons)

    s =
      Enum.reduce(s.bindings, s, fn {key, b}, s ->
        if is_map_key(wanted, key),
          do: s,
          else: %{req(s, b.obj, :destroy) | bindings: Map.delete(s.bindings, key)}
      end)

    Enum.reduce(wanted, s, fn {key, action}, s ->
      {s, b} =
        case s.bindings[key] do
          nil ->
            {s, obj} =
              case key do
                {:key, sym, mods} ->
                  create(s, s.g["river_xkb_bindings_v1"], :get_xkb_binding, [
                    s.seat.obj,
                    :new,
                    sym,
                    mods
                  ])

                {:button, code, mods} ->
                  create(s, s.seat.obj, :get_pointer_binding, [:new, code, mods])
              end

            {s, %{obj: obj, enabled: false}}

          b ->
            {s, b}
        end

      enabled =
        case s.view.keys do
          :locked -> match?({:locked, _}, action)
          :modal -> elem(key, 0) == :key
          :normal -> is_map_key(keys, key) or is_map_key(buttons, key)
        end

      s =
        if enabled != b.enabled,
          do: req(s, b.obj, if(enabled, do: :enable, else: :disable)),
          else: s

      put_in(s.bindings[key], Map.merge(b, %{enabled: enabled, action: action}))
    end)
  end

  ## Animation: where each window is heading

  defp track(s, now) do
    Enum.reduce(s.view.windows, s, fn v, s ->
      case s.windows[v.id] do
        w when w == nil or v.rect == nil -> s
        w -> put_in(s.windows[v.id], track_window(s, w, v, now))
      end
    end)
  end

  defp track_window(s, w, v, now) do
    box = Anim.settle(w.box, now)
    held? = s.view.op != nil and s.view.op.id == v.id
    {ox, oy, ow, oh} = w.rect || v.rect
    {x, y, bw, bh} = v.rect
    moved? = {ox, oy} != {x, y} and {ow, oh} == {bw, bh}

    box =
      cond do
        w.rect == nil or not w.shown or held? or v.mode == :fullscreen or w.mode == :fullscreen ->
          v.rect

        w.rect == v.rect ->
          box

        w.mode != v.mode or moved? or w[:glide] != v.glide ->
          Anim.start(Anim.value(box, now), v.rect, now, ms(s))

        true ->
          Anim.retarget(box, v.rect)
      end

    reveal = Anim.settle(w.reveal, now)
    goal = if v.hidden, do: 0.0, else: 1.0
    # Not known the first time a window is seen, when it is not hidden but new.
    turned? = Map.get(w, :hidden, v.hidden) != v.hidden

    reveal =
      cond do
        # Nothing to show before it has a size.
        w.size == nil or Anim.target(reveal) == goal -> reveal
        # Its picture moves instead, see `hiding/2`.
        turned? or v.hidden -> goal
        true -> Anim.start(Anim.value(reveal, now), goal, now, ms(s))
      end

    goal = rgb(v.color)
    color = Anim.settle(w.color || goal, now)

    color =
      if Anim.target(color) != goal,
        do: Anim.start(Anim.value(color, now), goal, now, ms(s)),
        else: color

    w
    |> Map.merge(%{box: box, rect: v.rect, glide: v.glide, reveal: reveal, color: color})
    |> Map.merge(%{hidden: v.hidden, turned: turned? or Map.get(w, :turned, false)})
  end

  defp ms(s), do: s.config.animation

  ## Render sequence: positions, clipping, borders, stacking, our own surfaces

  defp render(s) do
    s = %{s | view: view_of(s)}
    now = now()
    s = track(s, now)
    # First, so that a window goes in the same frame as its picture comes.
    s = s |> switching(now) |> overview(now) |> hiding(now)
    s = Enum.reduce(s.view.windows, s, &render_window(&1, &2, now))
    s = s |> render_ui(now) |> stacking() |> cursor()

    moving? =
      (Map.get(s, :thumbs) != nil and Enum.any?(s.thumbs.boxes, fn {_, b} -> Anim.running?(b) end)) or
        Enum.any?(s.windows, fn {_, w} ->
          Enum.any?([w.box, w.reveal, w.color], &Anim.running?/1)
        end) or
        s.ghost != nil or waiting?(s) or pending(s) != %{} or Anim.running?(s.list_alpha)

    if moving? and s.frame == false do
      next_frame(s)
    else
      s
    end
  end

  # River says when the screen has shown a frame, which keeps the steps even. The timer
  # is for when it does not, as when a window covers all of the desktop or the screen
  # is off, and leaves some room so as not to come before river.
  defp next_frame(s) do
    surface = s.ui.desktop.surface
    {s, callback} = create(s, surface, :frame, [:new])
    timer = Process.send_after(self(), :frame, ceil(1250 / s.refresh))
    s |> req(surface, :commit) |> Map.merge(%{frame: timer, callback: callback})
  end

  defp render_window(v, s, now) do
    w = s.windows[v.id]

    if w == nil or w.size == nil or v.rect == nil do
      s
    else
      {sw, sh} = w.size
      {bx, by, bw, bh} = Anim.value(w.box, now)
      reveal = Anim.value(w.reveal, now)

      shown =
        cond do
          # Its picture is shown instead.
          pictured?(s, v.id) -> false
          # Stays as it is until there is a picture.
          is_map_key(pending(s), v.id) -> w.shown
          true -> reveal > 0
        end

      # The part of the content to show: less of it while the window grows out
      # of its middle, or while its content does not fit its place yet.
      {cw, ch} =
        if Anim.running?(w.box) or w.proposed != v.want or w.awaiting,
          do: {min(bw, sw), min(bh, sh)},
          else: {sw, sh}

      # All of it while it waits for its picture, though it is already hidden.
      f = if is_map_key(pending(s), v.id), do: 1.0, else: 0.4 + 0.6 * reveal
      {fw, fh} = {max(cw * f, 1), max(ch * f, 1)}
      clip = {round((cw - fw) / 2), round((ch - fh) / 2), round(fw), round(fh)}
      clip = if clip == {0, 0, sw, sh}, do: {0, 0, 0, 0}, else: clip

      {s, w} = if shown and v.mode != :fullscreen, do: decorate(s, w, v), else: {s, w}
      m = v.border
      color = Anim.value(w.color, now)

      wanted = [
        shown: shown,
        pos: {round(bx), round(by)},
        clip: clip,
        border: {m, color |> Tuple.to_list() |> Enum.map(&round/1)}
      ]

      s =
        Enum.reduce(wanted, s, fn {key, value}, s ->
          if Map.get(w.sent, key) == value do
            s
          else
            case key do
              :shown ->
                req(s, w.obj, if(value, do: :show, else: :hide))

              :pos ->
                req(s, w.node, :set_position, Tuple.to_list(value))

              :clip ->
                req(s, w.obj, :set_content_clip_box, Tuple.to_list(value))

              :border ->
                req(
                  s,
                  w.obj,
                  :set_borders,
                  [15, m | Enum.map(elem(value, 1), &(&1 * 0x01010101))] ++ [0xFFFFFFFF]
                )
            end
          end
        end)

      put_in(s.windows[v.id], %{w | shown: shown, sent: Map.merge(w.sent, Map.new(wanted))})
    end
  end

  defp rgb(c), do: {c >>> 16 &&& 0xFF, c >>> 8 &&& 0xFF, c &&& 0xFF}

  # An invisible ring over the border, which gets the clicks and the cursor.
  defp reach(s), do: s.config.border + s.config.grab

  defp decorate(s, w, v) do
    {sw, sh} = w.size
    # Nothing to take hold of on a maximized window.
    m = if v.mode == :maximized, do: 0, else: reach(s)

    {s, deco} =
      if w.deco do
        {s, w.deco}
      else
        {s, surface} = create(s, s.g["wl_compositor"], :create_surface, [:new])
        {s, deco} = create(s, w.obj, :get_decoration_above, [:new, surface])
        {s, viewport} = create(s, s.g["wp_viewporter"], :get_viewport, [:new, surface])
        {s, %{surface: surface, deco: deco, viewport: viewport, sent: nil}}
      end

    if deco.sent == {sw, sh, m} do
      {s, %{w | deco: deco}}
    else
      {s, buffer} = solid(s, {0, 0, 0, 0})
      {s, region} = create(s, s.g["wl_compositor"], :create_region, [:new])
      {fw, fh} = {sw + 2 * m, sh + 2 * m}

      s =
        s
        |> req(region, :add, [0, 0, fw, fh])
        |> req(region, :subtract, [m, m, sw, sh])
        |> req(deco.deco, :set_offset, [-m, -m])
        |> req(deco.deco, :sync_next_commit)
        |> req(deco.surface, :set_input_region, [region])
        |> req(region, :destroy)
        |> req(deco.surface, :attach, [buffer, 0, 0])
        |> req(deco.viewport, :set_destination, [fw, fh])
        |> req(deco.surface, :damage_buffer, [0, 0, 1, 1])
        |> req(deco.surface, :commit)

      {s, %{w | deco: %{deco | sent: {sw, sh, m}}}}
    end
  end

  defp destroy_deco(s, d),
    do: s |> req(d.viewport, :destroy) |> req(d.deco, :destroy) |> req(d.surface, :destroy)

  # Which edges a point on the ring drags. Near a corner it is both.
  defp edges(s, w, x, y) do
    m = reach(s)
    {sw, sh} = w.size
    corner = 20
    v = if y < m, do: 1, else: if(y >= m + sh, do: 2, else: 0)
    h = if x < m, do: 4, else: if(x >= m + sw, do: 8, else: 0)

    v =
      if v == 0,
        do: if(y < m + corner, do: 1, else: if(y >= m + sh - corner, do: 2, else: 0)),
        else: v

    h =
      if h == 0,
        do: if(x < m + corner, do: 4, else: if(x >= m + sw - corner, do: 8, else: 0)),
        else: h

    v ||| h
  end

  defp stacking(s) do
    # One that waits to be hidden stays in front, where its picture will be. The next
    # window has already been raised, and would show for a moment before that.
    {leaving, rest} =
      s.view.windows
      |> Enum.filter(&is_map_key(s.windows, &1.id))
      |> Enum.split_with(&(&1.hidden and is_map_key(pending(s), &1.id)))

    windows = for v <- rest ++ leaving, do: {:window, v.id}

    parts = if switching?(s), do: [:edge, :thumb, :title], else: [:edge, :thumb]
    small = for id <- pictures(s), part <- parts, do: {part, id}
    back = if switching?(s), do: [:shade, :panel], else: [:shade]
    small = if small == [], do: [], else: back ++ small

    plan = for v <- previews(s), part <- [:plan, :plan_title], do: {part, v.id}

    order =
      if s.view.desktop == :top,
        do: windows ++ [:ghost, :outline] ++ plan ++ small ++ [:desktop, :list],
        else: [:desktop | windows] ++ [:ghost, :outline] ++ plan ++ small ++ [:list]

    order = if s.ui[:box], do: order ++ [:box], else: order

    if order == s.order do
      s
    else
      Enum.reduce(order, %{s | order: order}, fn
        {:window, id}, s -> req(s, s.windows[id].node, :place_top)
        key, s -> req(s, s.ui[key].node, :place_top)
      end)
    end
  end

  defp render_ui(s, now) do
    s = ui_solid(s, :desktop, desktop_rect(s), {0, 0, 0, 0}, 1.0)

    s =
      case s.view.outline do
        {_, _, w, h} = rect when w > 0 and h > 0 ->
          ui_solid(s, :outline, rect, rgba(s.config.colors.outline), opacity(s, :outline))

        _ ->
          ui_hide(s, :outline)
      end

    s = preview(s)

    s =
      case s.ghost do
        nil ->
          s

        %{rect: {x, y, w, h}, t: t} ->
          if Anim.running?(Anim.settle(t, now)) do
            t = Anim.value(t, now)
            d = 0.3 * t
            # In steps, to reuse buffers.
            fade = round(8 * (1 - t)) / 16

            rect =
              {round(x + w * d), round(y + h * d), max(round(w * (1 - 2 * d)), 1),
               max(round(h * (1 - 2 * d)), 1)}

            ui_solid(s, :ghost, rect, rgba(s.config.colors.unfocused), fade)
          else
            ui_hide(%{s | ghost: nil}, :ghost)
          end
      end

    s = ui_list(s, now)

    cond do
      box = s.view[:box] -> s |> ensure_ui(:box) |> ui_text(:box, box, 1.0)
      s.ui[:box] -> ui_hide(s, :box)
      true -> s
    end
  end

  defp previews(s), do: Map.get(s.view, :preview, [])

  # Where a plan would put windows.
  defp preview(s) do
    shown = for v <- previews(s), do: v.id
    gone = for {:plan, id} <- Map.keys(s.ui), id not in shown, do: id
    s = Enum.reduce(gone, s, &(&2 |> ui_destroy({:plan, &1}) |> ui_destroy({:plan_title, &1})))

    Enum.reduce(previews(s), s, fn v, s ->
      s
      |> ensure_ui({:plan, v.id})
      |> ensure_ui({:plan_title, v.id})
      |> ui_solid({:plan, v.id}, v.rect, rgba(s.config.colors.outline), opacity(s, :outline))
      |> ui_text({:plan_title, v.id}, v.title, 1.0)
    end)
  end

  defp desktop_rect(s) do
    case for {_, %{pos: {x, y}, size: {w, h}}} <- s.outputs, do: {x, y, x + w, y + h} do
      [] ->
        {0, 0, 1, 1}

      boxes ->
        {xs, ys, xe, ye} =
          Enum.reduce(boxes, fn {a, b, c, d}, {e, f, g, h} ->
            {min(a, e), min(b, f), max(c, g), max(d, h)}
          end)

        {xs, ys, xe - xs, ye - ys}
    end
  end

  defp ui_list(s, now) do
    case s.view.list do
      nil ->
        ui_hide(%{s | list_alpha: 0.0}, :list)

      list ->
        s =
          if s.ui.list.sent == nil,
            do: %{s | list_alpha: Anim.start(0.0, 1.0, now, div(ms(s), 2))},
            else: s

        s = %{s | list_alpha: Anim.settle(s.list_alpha, now)}
        ui_text(s, :list, list, Anim.value(s.list_alpha, now))
    end
  end

  # Drawn again only when what it says changes, not when it moves or fades.
  defp ui_text(s, key, list, alpha) do
    {_, _, w, h} = list.rect
    content = {list.items, list.hover, {w, h}, s.scale, s.config.colors}
    wanted = %{rect: list.rect, content: content, alpha: alpha}
    draw = &Slussen.Draw.menu(list, &1, &2, s.scale, s.config.colors, s.p.metrics)
    ui_drawn(s, key, wanted, draw)
  end

  defp ui_drawn(s, key, %{rect: {_, _, w, h}, content: content} = wanted, draw) do
    case s.ui[key].sent do
      ^wanted ->
        s

      %{content: ^content} ->
        ui_commit(s, key, wanted, nil, nil)

      _ ->
        {pw, ph} = {round(w * s.scale), round(h * s.scale)}
        {s, buffer} = shm_buffer(s, draw.(pw, ph), pw, ph)
        ui_commit(s, key, wanted, buffer, {pw, ph})
    end
  end

  ## The overview: pictures that move from the windows to their places and back

  # Lowest first, like the windows themselves.
  defp pictures(%{thumbs: %{boxes: boxes}} = s),
    do: for(v <- s.view.windows, is_map_key(boxes, v.id), do: v.id)

  defp pictures(_), do: []

  # While switching, the windows stay where they are behind the pictures.
  defp pictured?(%{thumbs: %{kind: :switcher}}, _), do: false
  defp pictured?(%{thumbs: %{boxes: boxes}}, id), do: is_map_key(boxes, id)
  defp pictured?(_, _), do: false

  defp overview(s, now) do
    want = Map.get(s.view, :overview)

    case {want, Map.get(s, :thumbs)} do
      {nil, nil} ->
        s

      {_, %{kind: :switcher}} ->
        s

      {nil, %{kind: :hiding}} ->
        s

      {%{}, %{kind: :hiding}} ->
        s |> end_overview() |> overview(now)

      {%{}, nil} ->
        s |> start_pictures(:overview) |> overview(now)

      {_, o} ->
        s = Enum.reduce(s.view.windows, s, &place_picture(&1, &2, want, now))
        s = drop_pictures(s, Map.keys(o.boxes) -- Enum.map(s.view.windows, & &1.id))

        if want == nil and not Enum.any?(s.thumbs.boxes, fn {_, b} -> Anim.running?(b) end),
          do: end_overview(s),
          else:
            s |> ensure_ui(:shade) |> ui_shade(if(want, do: opacity(s, :overview_shade), else: 0.0))
    end
  end

  defp start_pictures(s, kind, only \\ :all) do
    {conn, t} = Thumbs.start(s.conn, s.registry, s.globals, only)
    Map.put(%{s | conn: conn}, :thumbs, %{kind: kind, t: t, boxes: %{}})
  end

  ## Alt+Tab: a row of pictures over the windows

  defp switching?(s), do: match?(%{kind: :switcher}, Map.get(s, :thumbs))
  defp waiting?(s), do: Map.get(s, :held_since) != nil and not switching?(s)

  defp switching(s, now) do
    want = Map.get(s.view, :switcher)
    since = Map.get(s, :held_since)

    cond do
      want == nil ->
        s = Map.put(s, :held_since, nil)
        if switching?(s), do: end_overview(s), else: s

      since == nil ->
        Map.put(s, :held_since, now)

      switching?(s) ->
        s = drop_pictures(s, Map.keys(s.thumbs.boxes) -- Map.keys(want.slots))
        s = Enum.reduce(want.slots, s, &place_switch(&1, &2, want.selected, now))
        s = Enum.reduce([:shade, :panel], s, &ensure_ui(&2, &1))

        s
        |> ui_shade(opacity(s, :switcher_shade))
        |> ui_solid(:panel, want.rect, rgba(s.config.colors.switcher_bg), 0.75)

      now - since < @hold ->
        s

      true ->
        # The overview may still be on its way out.
        s = if Map.get(s, :thumbs), do: end_overview(s), else: s
        s |> start_pictures(:switcher) |> switching(now)
    end
  end

  defp place_switch({id, slot}, s, selected, now) do
    w = s.windows[id]
    old = Anim.settle(s.thumbs.boxes[id] || slot.rect, now)

    box =
      if Anim.target(old) == slot.rect,
        do: old,
        else: Anim.start(Anim.value(old, now), slot.rect, now, ms(s))

    s = put_in(s.thumbs.boxes[id], box)
    s = Enum.reduce([:edge, :thumb, :title], s, &ensure_ui(&2, {&1, id}))
    {x, y, bw, bh} = rect = rounded(Anim.value(box, now))
    c = s.config.colors
    m = s.config.border
    color = if id == selected, do: c.selected, else: c.switcher_edge
    s = ui_solid(s, {:edge, id}, {x - m, y - m, bw + 2 * m, bh + 2 * m}, rgba(color), 1.0)
    v = Enum.find(s.view.windows, &(&1.id == id))

    # A plain card until its picture is there.
    s =
      case v && w && w.size && Thumbs.picture(s.thumbs.t, v.identifier) do
        {buffer, size} -> ui_picture(s, {:thumb, id}, rect, buffer, size, w.size)
        _ -> ui_solid(s, {:thumb, id}, rect, rgba(c.switcher_bg), 1.0)
      end

    {tx, ty, tw, th} = slot.title_rect
    {gx, gy, _, _} = slot.rect
    # It follows its picture when the row moves.
    rect = {round(tx + x - gx), round(ty + y - gy), tw, th}
    size = 0.9 * s.config.font * s.scale
    content = {slot.title, {tw, th}, size, c.switcher_fg}
    wanted = %{rect: rect, content: content, alpha: if(id == selected, do: 1.0, else: 0.8)}

    ui_drawn(s, {:title, id}, wanted, fn w, h ->
      Slussen.Draw.title(slot.title, w, h, size, c.switcher_fg)
    end)
  end

  # Over the desktop and its windows, behind the pictures.
  defp ui_shade(s, alpha),
    do: ui_solid(s, :shade, desktop_rect(s), rgba(s.config.colors[:shade] || 0), alpha)

  # New code can meet a config from before there was such a setting.
  defp opacity(s, key),
    do: s.config[:opacity][key] || Slussen.Config.defaults().opacity[key]

  defp place_picture(v, s, want, now) do
    %{t: t, boxes: boxes} = s.thumbs
    w = s.windows[v.id]
    picture = Thumbs.picture(t, v.identifier)
    box = boxes[v.id]
    slot = want && want.slots[v.id]

    cond do
      w == nil or v.rect == nil or (box == nil and (slot == nil or picture == nil)) ->
        s

      true ->
        # A hidden window grows out of the middle of its place, and back into it.
        away = fn {x, y, w, h} -> {x + div(w, 2), y + div(h, 2), 1, 1} end
        old = Anim.settle(box || if(v.hidden, do: away.(slot), else: full_rect(s, v)), now)

        goal =
          cond do
            slot -> slot
            v.hidden -> away.(rounded(Anim.value(old, now)))
            true -> full_rect(s, v)
          end

        box =
          if Anim.target(old) == goal,
            do: old,
            else: Anim.start(Anim.value(old, now), goal, now, ms(s))

        s = put_in(s.thumbs.boxes[v.id], box)
        rect = rounded(Anim.value(box, now))
        selected? = want != nil and want.selected == v.id
        color = if selected?, do: s.config.colors.selected, else: v.color
        m = if want || v.border > 0, do: s.config.border, else: 0
        draw_picture(s, v.id, rect, m, color, picture)
    end
  end

  # With a border of `m` around it. A plain card if there is no picture.
  defp draw_picture(s, id, {x, y, w, h} = rect, m, color, picture) do
    s = s |> ensure_ui({:edge, id}) |> ensure_ui({:thumb, id})
    s = ui_solid(s, {:edge, id}, {x - m, y - m, w + 2 * m, h + 2 * m}, rgba(color), 1.0)

    case picture do
      {buffer, size} -> ui_picture(s, {:thumb, id}, rect, buffer, size, s.windows[id].size)
      _ -> ui_solid(s, {:thumb, id}, rect, rgba(s.config.colors.menu_bg), 1.0)
    end
  end

  ## Hiding: a picture shrinks towards the bottom of the screen, and grows from there

  # Windows that wait for their picture, and since when.
  defp pending(%{thumbs: %{kind: :hiding, pending: pending}}), do: pending
  defp pending(_), do: %{}

  defp hiding(s, now) do
    s =
      Enum.reduce(s.view.windows, s, fn v, s ->
        case s.windows[v.id] do
          %{turned: true} = w -> s |> put_in([:windows, v.id, :turned], false) |> turn(w, v, now)
          _ -> s
        end
      end)

    case Map.get(s, :thumbs) do
      %{kind: :hiding} = o ->
        ids = Enum.map(s.view.windows, & &1.id)
        s = drop_pictures(s, Map.keys(o.boxes) -- ids)
        s = update_in(s.thumbs.pending, &Map.take(&1, ids))
        s = Enum.reduce(s.view.windows, s, &hide_step(&1, &2, now))
        if s.thumbs.boxes == %{} and pending(s) == %{}, do: end_overview(s), else: s

      _ ->
        s
    end
  end

  # It was hidden or brought back.
  defp turn(s, w, v, now) do
    thumbs = Map.get(s, :thumbs)

    cond do
      ms(s) <= 0 or w.size == nil or v.rect == nil ->
        s

      # Already as it should be, so nothing would be seen to move.
      thumbs == nil and w.shown != v.hidden ->
        s

      thumbs == nil ->
        s = s |> ensure_ui(:shade) |> start_pictures(:hiding, [v.identifier])
        put_in(s.thumbs[:pending], %{v.id => now})

      # The overview moves its pictures itself.
      thumbs.kind != :hiding ->
        s

      # On its way: `hide_step/3` turns it around.
      is_map_key(thumbs.boxes, v.id) ->
        s

      # Changed back before anything was seen of it.
      w.shown != v.hidden ->
        {_, s} = pop_in(s.thumbs.pending[v.id])
        s

      true ->
        {conn, t} = Thumbs.add(s.conn, thumbs.t, v.identifier)
        put_in(%{s | conn: conn, thumbs: %{thumbs | t: t}}.thumbs.pending[v.id], now)
    end
  end

  defp hide_step(v, s, now) do
    w = s.windows[v.id]
    since = pending(s)[v.id]
    box = s.thumbs.boxes[v.id]
    picture = Thumbs.picture(s.thumbs.t, v.identifier)

    cond do
      box != nil ->
        old = Anim.settle(box, now)
        goal = if v.hidden, do: bottom(s, v), else: full_rect(s, v)

        cond do
          old == goal ->
            drop_pictures(s, [v.id])

          Anim.target(old) == goal ->
            hide_picture(s, v, old, picture, now)

          true ->
            hide_picture(s, v, glide(s, Anim.value(old, now), goal, now), picture, now)
        end

      since != nil and (picture != nil or now - since >= @patience) ->
        {_, s} = pop_in(s.thumbs.pending[v.id])
        full = if v.mode == :fullscreen, do: full_rect(s, v), else: Anim.value(w.box, now)
        {from, to} = if v.hidden, do: {full, bottom(s, v)}, else: {bottom(s, v), full}
        hide_picture(s, v, glide(s, from, to, now), picture, now)

      true ->
        s
    end
  end

  # Longer than other animations, since it goes further.
  defp glide(s, from, to, now), do: Anim.start(from, to, now, div(3 * ms(s), 2), :in_out)

  defp hide_picture(s, v, box, picture, now) do
    {_, _, w, _} = rect = rounded(Anim.value(box, now))
    {_, _, full, _} = full_rect(s, v)
    # The border shrinks with it.
    m = round(v.border * min(w / full, 1))
    draw_picture(put_in(s.thumbs.boxes[v.id], box), v.id, rect, m, v.color, picture)
  end

  # A point at the bottom of the window's monitor, straight below the window.
  defp bottom(s, v) do
    {x, y, w, h} = full_rect(s, v)
    {cx, cy} = {x + div(w, 2), y + div(h, 2)}
    outputs = for {_, %{pos: {ox, oy}, size: {ow, oh}}} <- s.outputs, do: {ox, oy, ow, oh}

    inside =
      Enum.find(outputs, fn {ox, oy, ow, oh} ->
        cx >= ox and cx < ox + ow and cy >= oy and cy < oy + oh
      end)

    case inside || List.first(outputs) do
      nil -> {cx, y + h, 1, 1}
      {ox, oy, ow, oh} -> {cx |> max(ox) |> min(ox + ow - 1), oy + oh - 1, 1, 1}
    end
  end

  defp full_rect(s, v) do
    case s.outputs[v.output] do
      %{pos: {x, y}, size: {w, h}} when v.mode == :fullscreen -> {x, y, w, h}
      _ -> v.rect
    end
  end

  defp rounded({x, y, w, h}), do: {round(x), round(y), max(round(w), 1), max(round(h), 1)}

  # River also counts invisible parts of a program above and to the left of its
  # window, as Firefox has, so the window is what is at the bottom right.
  defp ui_picture(s, key, rect, buffer, {pw, ph} = size, {ww, wh}) do
    {cw, ch} = {min(ww, pw), min(wh, ph)}

    s =
      if match?(%{picture: _}, s.ui[key].sent),
        do: s,
        else: req(s, s.ui[key].viewport, :set_source, [pw - cw, ph - ch, cw, ch])

    case s.ui[key].sent do
      %{rect: ^rect, picture: ^buffer} -> s
      %{picture: ^buffer} -> ui_commit(s, key, %{rect: rect, picture: buffer, alpha: 1.0}, nil, nil)
      _ -> ui_commit(s, key, %{rect: rect, picture: buffer, alpha: 1.0}, buffer, size)
    end
  end

  defp drop_pictures(s, ids) do
    Enum.reduce(ids, s, fn id, s ->
      {_, s} = pop_in(s.thumbs.boxes[id])
      Enum.reduce([:edge, :thumb, :title], s, &ui_destroy(&2, {&1, id}))
    end)
  end

  defp end_overview(s) do
    s = s |> drop_pictures(Map.keys(s.thumbs.boxes)) |> ensure_ui(:shade) |> ui_hide(:shade)
    s = s |> ui_destroy(:panel)
    %{s | conn: Thumbs.stop(s.conn, s.thumbs.t), thumbs: nil}
  end

  defp ensure_ui(s, key), do: if(s.ui[key], do: s, else: ui_surface(key, s))

  defp ui_destroy(s, key) do
    case pop_in(s.ui[key]) do
      {nil, s} ->
        s

      {ui, s} ->
        for(o <- [ui.alpha, ui.viewport, ui.node, ui.shell, ui.surface], do: o)
        |> Enum.reduce(s, &req(&2, &1, :destroy))
    end
  end

  # Memory for river to copy a window into.
  defp empty_buffer(conn, shm, w, h, format) do
    {file, size} = {shm_file(), w * h * 4}
    :ok = :file.pwrite(file, size - 1, <<0>>)
    {conn, pool} = Conn.create(conn, shm, :create_pool, [:new, :prim_file.get_handle(file), size])
    :ok = :file.close(file)
    {conn, buffer} = Conn.create(conn, pool, :create_buffer, [:new, 0, w, h, w * 4, format])
    {Conn.request(conn, pool, :destroy), buffer}
  end

  defp ui_solid(s, key, rect, color, alpha) do
    # Mixed into the colour (premultiplied), because the alpha modifier does not
    # work on single-pixel buffers in every renderer.
    color = color |> Tuple.to_list() |> Enum.map(&round(&1 * alpha)) |> List.to_tuple()
    wanted = %{rect: rect, color: color, alpha: 1.0}

    if s.ui[key].sent == wanted do
      s
    else
      {s, buffer} = solid(s, color)
      ui_commit(s, key, wanted, buffer, {1, 1})
    end
  end

  defp ui_commit(s, key, wanted, buffer, buffer_size) do
    ui = s.ui[key]
    {x, y, w, h} = wanted.rect

    s =
      s
      |> req(ui.node, :set_position, [x, y])
      |> req(ui.shell, :sync_next_commit)
      |> req(ui.alpha, :set_multiplier, [round(wanted.alpha * 0xFFFFFFFF)])
      |> req(ui.viewport, :set_destination, [w, h])

    s =
      if buffer do
        {bw, bh} = buffer_size

        s
        |> req(ui.surface, :attach, [buffer, 0, 0])
        |> req(ui.surface, :damage_buffer, [0, 0, bw, bh])
      else
        s
      end

    put_in(req(s, ui.surface, :commit).ui[key].sent, wanted)
  end

  defp ui_hide(s, key) do
    ui = s.ui[key]

    if ui.sent do
      s =
        s
        |> req(ui.shell, :sync_next_commit)
        |> req(ui.surface, :attach, [nil, 0, 0])
        |> req(ui.surface, :commit)

      put_in(s.ui[key].sent, nil)
    else
      s
    end
  end

  defp rgba(c) do
    {r, g, b} = rgb(c)
    {r, g, b, 255}
  end

  defp solid(s, {r, g, b, a} = color) do
    case s.solid do
      %{^color => buffer} ->
        {s, buffer}

      _ ->
        args = [:new | Enum.map([r, g, b, a], &(&1 * 0x01010101))]

        {s, buffer} =
          create(s, s.g["wp_single_pixel_buffer_manager_v1"], :create_u32_rgba_buffer, args)

        {put_in(s.solid[color], buffer), buffer}
    end
  end

  # Shared memory: an unlinked file in memory, whose descriptor river gets.
  defp shm_file do
    path =
      Path.join(
        System.fetch_env!("XDG_RUNTIME_DIR"),
        "slussen-shm-#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    {:ok, file} = :file.open(path, [:raw, :binary, :read, :write, :exclusive])
    :ok = :file.delete(path)
    file
  end

  defp shm_buffer(s, pixels, w, h) do
    file = shm_file()
    :ok = :file.pwrite(file, 0, pixels)

    {s, pool} =
      create(s, s.g["wl_shm"], :create_pool, [:new, :prim_file.get_handle(file), byte_size(pixels)])

    :ok = :file.close(file)
    # Format 0 is ARGB.
    {s, buffer} = create(s, pool, :create_buffer, [:new, 0, w, h, w * 4, 0])
    {req(put_in(s.buffers[buffer], true), pool, :destroy), buffer}
  end

  # River's own cursor, and through the environment that of the programs we start.
  defp cursor_size(%{seat: %{obj: obj}, config: %{cursor: size}} = s) do
    if Map.get(s, :cursor_size) == size do
      s
    else
      theme = System.get_env("XCURSOR_THEME", "default")
      System.put_env("XCURSOR_SIZE", to_string(size))
      s |> req(obj, :set_xcursor_theme, [theme, size]) |> Map.put(:cursor_size, size)
    end
  end

  defp cursor_size(s), do: s

  defp cursor(%{seat: %{shape: shape}} = s) when shape != nil do
    view = s.view

    wanted =
      cond do
        view == nil ->
          nil

        view.op && view.op.kind == :move ->
          :move

        view.op ->
          view.op.edges

        s.ptr == nil ->
          nil

        s.ptr.surface == s.ui.desktop.surface ->
          view.cursor

        true ->
          case Enum.find(s.windows, fn {_, w} -> w.deco && w.deco.surface == s.ptr.surface end) do
            {_, w} -> edges(s, w, s.ptr.x, s.ptr.y)
            nil -> nil
          end
      end

    if wanted == nil or wanted == s.cursor_sent do
      s
    else
      serial = if s.ptr, do: s.ptr.serial, else: 0
      %{req(s, shape, :set_shape, [serial, Map.get(@shapes, wanted, 1)]) | cursor_sent: wanted}
    end
  end

  defp cursor(s), do: s

  ## Remembering windows across a restart of slussen

  defp remember(s) do
    snapshot = s.config.policy.snapshot(s.p)

    if snapshot != s.snapshot do
      Process.send_after(self(), :save, 300)
      %{s | snapshot: snapshot}
    else
      s
    end
  rescue
    _ -> s
  end

  defp snapshot_path,
    do:
      Path.join(
        System.fetch_env!("XDG_RUNTIME_DIR"),
        "slussen-#{System.get_env("WAYLAND_DISPLAY")}.windows"
      )

  defp save_snapshot(snapshot) do
    path = snapshot_path()
    File.write!(path <> ".new", :erlang.term_to_binary(snapshot))
    File.rename!(path <> ".new", path)
  end

  defp load_snapshot do
    case File.read(snapshot_path()) do
      {:ok, bin} -> :erlang.binary_to_term(bin)
      _ -> %{}
    end
  end

  defp now, do: System.monotonic_time(:millisecond)
end
