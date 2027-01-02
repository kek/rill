defmodule Slussen.Policy do
  @moduledoc """
  Decides everything the window manager does, and touches nothing.

      handle(state, event) -> {state, effects}
      view(state)          -> what the screen should look like

  State, events, effects and the view are plain data. `Slussen.WM` turns Wayland
  events into events, and makes the screen match the view. So this module can be
  replaced while running (config key `policy`), by another module or by something
  that interprets programs in another language.

  Rectangles are `{x, y, w, h}` of a window's content, without its border.
  """

  import Bitwise
  alias Slussen.{Box, Interaction}

  @left 0x110
  @right 0x111
  @top 1
  @bottom 2
  @west 4
  @east 8
  @alt 8
  @min 60
  @undo 30
  @nudge 48

  # `snap` is the half or quarter it fills, as {side, side}. `glide` goes up when
  # it should move there smoothly rather than at once.
  @window %{snap: {nil, nil}, glide: 0}

  def new(config) do
    migrate(%{config: config})
  end

  @doc "Fill in fields that newer code expects; called after every code change."
  def migrate(state) do
    state =
      Map.merge(
        %{
          windows: %{},
          # Topmost first.
          stack: [],
          # Most recently used first.
          mru: [],
          focus: nil,
          # Goes up every time focus is given, even to the same window.
          focus_seq: 0,
          outputs: %{},
          pointer: {0, 0},
          op: nil,
          menu: nil,
          # The program that waits for the user, see `Slussen.Interaction`: what it is,
          # its answers so far, what it asks for now, and where a sweep started.
          running: nil,
          # A program in EYG with a box in the corner, see `Slussen.Eyg`, and what is written
          # there. It has the keyboard as long as `seq` is `focus_seq`.
          box: nil,
          # Hidden ones, by the number of their programs, while another is in its place.
          parked: %{},
          # The last program from a model that was agreed to.
          agreed: nil,
          # How many in EYG have been started, to tell them apart.
          programs: 0,
          switcher: nil,
          # All windows at once, small: `%{selected: id}`.
          overview: nil,
          pending_rect: nil,
          # Where windows were before each change, newest first.
          history: [],
          locked: false,
          saved: %{},
          metrics: %{char: 9, row: 24, border: 2, font: 18}
        },
        state
      )

    # One that is open, from before it had all of this.
    box = state.box && Map.merge(Box.new(state.box.program, state.box.spot), state.box)
    running = state.running
    running = if running && running.version == Interaction.version(), do: running

    %{
      state
      | running: running,
        box: box,
        windows: Map.new(state.windows, fn {id, w} -> {id, Map.merge(@window, w)} end)
    }
  end

  ## Events

  @tell {:own, "tell.eyg"}

  def handle(s, {:config, config}), do: {%{s | config: config}, []}
  def handle(s, {:metrics, m}), do: {%{s | metrics: m, menu: nil}, []}
  def handle(s, {:pointer, x, y}), do: {%{s | pointer: {x, y}}, []}

  def handle(s, {:locked, true}),
    do: {%{idle(s) | locked: true}, []}

  def handle(s, {:locked, false}), do: {refocus(%{s | locked: false}), []}

  ## Windows

  def handle(s, {:new, id, attrs}) do
    saved = s.saved[attrs.identifier]

    {pending, s} =
      if attrs.parent || saved, do: {nil, s}, else: Map.get_and_update(s, :pending_rect, &{&1, nil})

    win = %{
      id: id,
      identifier: attrs.identifier,
      title: attrs.title || "",
      app_id: attrs.app_id || "",
      parent: attrs.parent,
      hints: attrs.hints,
      rect: pending,
      restore: nil,
      mode: :normal,
      output: nil,
      hidden: false,
      # The size to ask the window for; {0, 0} lets it choose.
      want: if(pending, do: size(pending), else: {0, 0}),
      # Edges that stay put when the window's size changes.
      anchor: 0
    }

    win = Map.merge(@window, win)

    win = if saved, do: win |> Map.merge(saved) |> Map.put(:want, size(saved.rect)), else: win
    s = %{s | windows: Map.put(s.windows, id, win), saved: Map.delete(s.saved, attrs.identifier)}

    if saved do
      # After a restart: put back what was there, in the same order.
      {%{s | stack: s.stack ++ [id], mru: s.mru ++ [id]} |> resort() |> refocus(), []}
    else
      {s |> end_switch() |> activate(id), []}
    end
  end

  def handle(s, {:closed, id}) do
    s = %{
      s
      | windows:
          Map.new(Map.delete(s.windows, id), fn {k, w} ->
            {k, if(w.parent == id, do: %{w | parent: nil}, else: w)}
          end),
        stack: List.delete(s.stack, id),
        mru: List.delete(s.mru, id),
        op: if(s.op && s.op.id == id, do: nil, else: s.op),
        focus: if(s.focus == id, do: nil, else: s.focus)
    }

    {s |> switch_without(id) |> refocus(), []}
  end

  def handle(s, {:title, id, t}), do: {update(s, id, &%{&1 | title: t || ""}), []}
  def handle(s, {:app_id, id, a}), do: {update(s, id, &%{&1 | app_id: a || ""}), []}
  def handle(s, {:parent, id, p}), do: {update(s, id, &%{&1 | parent: p}), []}
  def handle(s, {:hints, id, h}), do: {update(s, id, &%{&1 | hints: h}), []}

  # The window took this size, because we asked or by itself.
  def handle(s, {:size, id, w, h}) do
    case s.windows[id] do
      nil ->
        {s, []}

      %{rect: nil} = win ->
        {rw, rh} = size = own_size(s, win, s.pointer, w, h)
        {put(s, keep_to(%{win | rect: place(s, win, rw, rh)}, size, {w, h})), []}

      # It grew by itself, as mpv does once it knows the video. One that was wholly
      # on the screen stays there; one that was moved partly off is left alone.
      %{mode: :normal, want: {0, 0}, rect: {x, y, ow, oh}} = win when w > ow or h > oh ->
        area = inner(s, center(win.rect))

        if s.op == nil and fit(win.rect, area) == win.rect do
          {rw, rh} = size = own_size(s, win, center(win.rect), w, h)
          {put(s, keep_to(%{win | rect: fit({x, y, rw, rh}, area)}, size, {w, h})), []}
        else
          {put(s, %{win | rect: {x, y, w, h}}), []}
        end

      %{mode: :normal, rect: {x, y, ow, oh}} = win ->
        x = if (win.anchor &&& @east) != 0, do: x + ow - w, else: x
        y = if (win.anchor &&& @bottom) != 0, do: y + oh - h, else: y
        {put(s, %{win | rect: {x, y, w, h}}), []}

      _ ->
        {s, []}
    end
  end

  def handle(s, {:interact, id}), do: {if(s.windows[id], do: activate(s, id), else: s), []}

  def handle(s, {:request, id, what}) do
    case {s.windows[id], what} do
      {nil, _} -> {s, []}
      {%{mode: :normal}, :maximize} -> {maximize(s, id), []}
      {%{mode: :maximized}, :unmaximize} -> {restore(s, id), []}
      {_, {:fullscreen, out}} -> {fullscreen(s, id, out), []}
      {%{mode: :fullscreen}, :exit_fullscreen} -> {restore(s, id), []}
      {_, :minimize} -> {hide(s, id), []}
      {_, :activate} -> {s |> end_switch() |> activate(id), []}
      {_, :move} -> {start_move(s, id), []}
      {_, {:resize, edges}} -> {start_resize(s, id, edges), []}
      {_, {:menu, _, _}} -> {open_menu(activate(s, id), s.pointer, false), []}
      _ -> {s, []}
    end
  end

  ## Outputs

  def handle(s, {:output, id, rect, usable}),
    do: {reflow(%{s | outputs: Map.put(s.outputs, id, %{rect: rect, usable: usable})}), []}

  def handle(s, {:output_gone, id}),
    do: {reflow(%{s | outputs: Map.delete(s.outputs, id)}), []}

  ## Moving and resizing

  def handle(%{op: %{kind: :move} = op} = s, {:op_delta, dx, dy}) do
    {x, y, w, h} = op.start
    s = %{s | op: Map.put(op, :delta, {dx, dy})}

    if op.moved or abs(dx) + abs(dy) > 3 do
      s = if op.moved, do: s, else: unmaximize_under_pointer(s, op)
      {x, y, w, h} = if op.moved, do: {x, y, w, h}, else: s.op.start
      {%{update(s, op.id, &%{&1 | rect: {x + dx, y + dy, w, h}}) | op: %{s.op | moved: true}}, []}
    else
      {s, []}
    end
  end

  def handle(%{op: %{kind: :resize} = op} = s, {:op_delta, dx, dy}) do
    # The arrow keys have already used what the pointer had moved until then.
    {fx, fy} = Map.get(op, :from, {0, 0})
    goal = stretch(op.start, op.edges, {dx - fx, dy - fy}, s.windows[op.id].hints)

    cond do
      not is_map_key(op, :was) -> {update(s, op.id, &%{&1 | want: size(goal)}), []}
      op.delta == {dx, dy} -> {s, []}
      true -> {head_for(%{s | op: Map.put(op, :delta, {dx, dy})}, goal, op.edges), []}
    end
  end

  def handle(s, {:op_delta, _, _}), do: {s, []}
  def handle(s, :op_release), do: {%{s | op: nil}, []}

  def handle(s, {:border_press, id, edges, button}) do
    s = activate(s, id)

    case button do
      @left -> {start_resize(s, id, edges), []}
      @right -> {start_move(s, id), []}
      _ -> {s, []}
    end
  end

  # A pointer binding, such as Super with the left button.
  def handle(%{locked: true} = s, {:grab, _}), do: {s, []}

  def handle(s, {:grab, kind}) do
    case window_at(s, s.pointer) do
      nil -> {s, []}
      id when kind == :move -> {s |> activate(id) |> start_move(id), []}
      id -> {s |> activate(id) |> start_resize(id, nearest_edges(s, id)), []}
    end
  end

  ## The desktop: menu, picking a window, sweeping out a new one

  def handle(%{overview: %{selected: was}} = s, {:desktop, :motion, _, at}),
    do: {%{s | pointer: at, overview: %{selected: slot_at(s, at) || was}}, []}

  def handle(%{overview: %{}} = s, {:desktop, :press, button, at}) do
    s = %{s | pointer: at}
    id = slot_at(s, at)
    {if(id && button == @left, do: activate(s, id), else: %{s | overview: nil}), []}
  end

  def handle(s, {:desktop, :motion, _, {x, y} = at}) do
    s = %{s | pointer: at}

    cond do
      s.menu ->
        hover = menu_item(s, at)
        {ox, oy} = s.menu.opened
        far? = abs(x - ox) + abs(y - oy) > 6
        {%{s | menu: %{s.menu | hover: hover, dragged: s.menu.dragged or far?}}, []}

      true ->
        {s, []}
    end
  end

  # The list of shortcuts goes away on any click.
  def handle(%{menu: %{help: true}} = s, {:desktop, :press, _, at}),
    do: {%{s | pointer: at, menu: nil}, []}

  def handle(%{menu: %{help: true}} = s, {:desktop, :release, _, at}),
    do: {%{s | pointer: at}, []}

  def handle(s, {:desktop, :press, button, at}) do
    s = %{s | pointer: at}

    cond do
      s.menu ->
        # Outside closes it; inside waits for the release.
        if menu_item(s, at) || inside?(at, s.menu.rect), do: {s, []}, else: {%{s | menu: nil}, []}

      s.running && button != @left ->
        {%{s | running: nil}, []}

      # One in EYG that is thinking.
      s.running && s.running.asks == nil ->
        {s, []}

      s.running && s.running.asks == :sweep ->
        {%{s | running: %{s.running | from: at}}, []}

      s.running ->
        if id = window_at(s, at), do: answer(s, id), else: {%{s | running: nil}, []}

      button == @right ->
        {open_menu(s, at, true), []}

      true ->
        {s, []}
    end
  end

  def handle(s, {:desktop, :release, _, at}) do
    s = %{s | pointer: at}

    case s do
      # Released where it opened: it stays, and the next click chooses. The menu
      # can open under the pointer, near an edge of the screen.
      %{menu: %{held: true, dragged: false} = menu} ->
        {%{s | menu: %{menu | held: false}}, []}

      %{menu: %{} = menu} ->
        case menu_item(s, at) do
          nil when menu.held -> {%{s | menu: nil}, []}
          nil -> {s, []}
          i -> choose(%{s | menu: nil}, elem(Enum.at(menu.items, i), 1))
        end

      %{running: %{asks: :sweep, from: from}} when from != nil ->
        {_, _, w, h} = rect = sweep(from, at)
        answer(s, if(w >= @min and h >= @min, do: rect))

      _ ->
        {s, []}
    end
  end

  ## Keys

  # River reports bindings while the screen is locked too.
  def handle(%{locked: true} = s, {:key, {:locked, action}}), do: action(s, action)
  def handle(%{locked: true} = s, {:key, _}), do: {s, []}

  # Shift with an arrow means something of its own only while resizing. With Super still
  # down it is the key for another monitor.
  def handle(%{op: %{was: _, kind: :resize}} = s, {:key, {:shift, {:select, d}}}),
    do: {nudge(s, 0, d, true), []}

  def handle(%{op: %{was: _, kind: :resize}} = s, {:key, {:shift, {:select_side, d}}}),
    do: {nudge(s, d, 0, true), []}

  def handle(%{op: %{was: _, kind: :resize}} = s, {:key, {:to_output, side}}) do
    {dx, dy} = %{left: {-1, 0}, right: {1, 0}, up: {0, -1}, down: {0, 1}}[side]
    {nudge(s, dx, dy, true), []}
  end

  def handle(s, {:key, {:shift, action}}), do: handle(s, {:key, action})

  # And on any key, which does what it always does.
  def handle(%{menu: %{help: true}} = s, {:key, action}) do
    if action in [:help, :cancel, :accept] or match?({:select, _}, action),
      do: {%{s | menu: nil}, []},
      else: handle(%{s | menu: nil}, {:key, action})
  end

  # The overview: arrows, also with Super still down, then Return.
  def handle(%{overview: %{selected: id}} = s, {:key, action}) do
    case action do
      {:select, d} -> {select_slot(s, if(d < 0, do: :up, else: :down)), []}
      {:select_side, d} -> {select_slot(s, if(d < 0, do: :left, else: :right)), []}
      {:focus, side} -> {select_slot(s, side), []}
      :accept when is_map_key(s.windows, id) -> {activate(s, id), []}
      done when done in [:accept, :cancel, :overview] -> {%{s | overview: nil}, []}
      other -> handle(%{s | overview: nil}, {:key, other})
    end
  end

  # Moving or resizing with the keyboard: arrows, also with Super still down, or the pointer.
  # Return, a click or the same key again keeps the change, Escape does not. Any
  # other shortcut keeps it and does its work.
  def handle(%{op: %{was: was} = op} = s, {:key, action}) do
    case action do
      {:select, d} -> {nudge(s, 0, d), []}
      {:select_side, d} -> {nudge(s, d, 0), []}
      {:focus, :left} -> {nudge(s, -1, 0), []}
      {:focus, :right} -> {nudge(s, 1, 0), []}
      {:focus, :up} -> {nudge(s, 0, -1), []}
      {:focus, :down} -> {nudge(s, 0, 1), []}
      :cancel -> {back_to(%{s | op: nil, history: Enum.drop(s.history, 1)}, %{op.id => was}), []}
      :accept -> {%{s | op: nil}, []}
      :resize_mode when op.kind == :resize -> {%{s | op: nil}, []}
      :move_mode when op.kind == :move -> {%{s | op: nil}, []}
      other -> handle(%{s | op: nil}, {:key, other})
    end
  end

  def handle(s, {:key, {:locked, action}}), do: action(s, action)
  def handle(s, {:key, action}), do: action(s, action)

  def handle(%{switcher: %{}} = s, {:mods, mods}) when (mods &&& @alt) == 0, do: {commit(s), []}
  def handle(s, {:mods, _}), do: {s, []}

  # From a program in EYG, see `Slussen.Eyg`. Not from one that has been given up.
  def handle(%{running: %{program: {:eyg, _, id}} = running} = s, {:program, id, event}) do
    case event do
      :done -> {%{s | running: nil}, []}
      {:ask, n, request} when n == length(running.answers) + 1 -> asked(s, request)
      _ -> {s, []}
    end
  end

  def handle(%{parked: parked} = s, {:program, id, _} = event) when is_map_key(parked, id) do
    {box, others} = Map.pop!(parked, id)
    {after_it, effects} = handle(%{s | box: box, parked: others}, event)
    others = if after_it.box, do: Map.put(others, id, after_it.box), else: others
    {%{after_it | box: s.box, parked: others}, effects}
  end

  def handle(%{box: %{program: {:eyg, _, id}} = box} = s, {:program, id, event}) do
    n = length(box.answers) + 1

    case event do
      :done -> {close_box(s), []}
      {:ask, ^n, request} -> box_asked(s, request)
      {:answer, ^n, answer} when box.wait == :work -> {box_answer(s, answer), []}
      # It has been hidden since, and not opened again.
      {:forget, hidden} when hidden == box.hidden and not box.open -> {%{s | box: nil}, []}
      _ -> {s, []}
    end
  end

  def handle(%{box: box} = s, {:box, _}) when box == nil or not box.open, do: {s, []}

  def handle(s, {:box, :focus}) do
    s = focus_box(s)

    # Clicked on, which in a list chooses.
    case Box.click(s.box, s.pointer, usable_at(s, s.box.spot), s.metrics) do
      nil -> {s, []}
      answer -> {box_answer(s, answer), []}
    end
  end

  def handle(s, {:box, :escape}),
    do: if(fleeting?(s.box), do: {close_box(s), []}, else: hide_box(s))

  def handle(s, {:box, input}) do
    case Box.input(s.box, input, usable_at(s, s.box.spot), s.metrics) do
      {:line, answer, box} -> {box_answer(%{s | box: box}, answer), []}
      box -> {%{s | box: box}, []}
    end
  end

  # From an older or newer runtime.
  def handle(s, _unknown), do: {s, []}

  ## Actions, for keys, the menu and `slussenctl`

  def action(s, {:cycle, step}), do: cycle(s, step, s.mru)
  def action(s, {:cycle_app, step}), do: cycle(s, step, same_app(s))

  def action(s, :cancel), do: {%{s | menu: nil, running: nil, switcher: nil}, []}

  def action(%{menu: %{}} = s, {:select, step}) do
    n = length(s.menu.items)
    start = s.menu.hover || if(step > 0, do: -1, else: n)

    hover =
      Enum.find_value(1..n, fn k ->
        i = Integer.mod(start + k * step, n)
        if elem(Enum.at(s.menu.items, i), 1), do: i
      end)

    {%{s | menu: %{s.menu | hover: hover}}, []}
  end

  def action(%{menu: %{hover: i}} = s, :accept) when i != nil,
    do: choose(%{s | menu: nil}, elem(Enum.at(s.menu.items, i), 1))

  def action(%{switcher: %{}} = s, {:select_side, d}), do: action(s, {:cycle, d})
  def action(s, {:select, _}), do: {s, []}
  def action(s, {:select_side, _}), do: {s, []}
  def action(s, :accept), do: {if(s.switcher, do: commit(s), else: s), []}
  def action(%{locked: true} = s, program) when program in [:new, :swap], do: {s, []}

  def action(s, program) when program in [:new, :swap],
    do: start(%{s | menu: nil, switcher: nil, op: nil, overview: nil}, {program, []})

  def action(%{locked: true} = s, :ask), do: {s, []}

  def action(s, :ask) do
    file = {:own, "ask.eyg"}
    s = idle(s)
    with nil <- show_again(s, file), s = new_program(s), do: open_box(s, {:eyg, file, s.programs})
  end

  def action(%{locked: true} = s, {:eyg, _}), do: {s, []}

  def action(s, {:eyg, file}) do
    with nil <- show_again(idle(s), file) do
      s = new_program(%{s | menu: nil, switcher: nil, op: nil, overview: nil})
      start(s, {:eyg, file, s.programs})
    end
  end

  # What Ask did last, to do it again with Tell.
  def action(%{locked: true} = s, what) when what in [:save, :tell], do: {s, []}
  def action(%{agreed: nil} = s, :save), do: {s, [{:say, "Ask has done nothing yet to save."}]}
  def action(s, :save), do: {s, [{:save, s.agreed}]}

  def action(s, :tell) do
    case s.box do
      %{program: {:eyg, @tell, _}} ->
        {if(box_focused?(s), do: close_box(s), else: focus_box(s)), []}

      _ ->
        s |> idle() |> new_program() |> then(&open_box(&1, {:eyg, @tell, &1.programs}))
    end
  end

  def action(s, :terminal), do: {s, [{:spawn, s.config.terminal}]}
  def action(s, {:spawn, command}), do: {s, [{:spawn, command}]}
  def action(s, :exit), do: {s, [:exit]}

  def action(s, :menu) do
    if s.menu, do: {%{s | menu: nil}, []}, else: {open_menu(end_switch(s), s.pointer, false), []}
  end

  def action(%{menu: %{help: true}} = s, :help), do: {%{s | menu: nil}, []}
  def action(%{locked: true} = s, :help), do: {s, []}
  def action(%{outputs: outs} = s, :help) when map_size(outs) == 0, do: {s, []}

  def action(s, :help) do
    s = end_switch(s)
    {ox, oy, ow, oh} = usable_at(s, s.pointer)
    rows = div(oh - 2 * s.metrics.border, s.metrics.row)
    items = for line <- Slussen.Help.lines(s.config, rows), do: {line, nil}
    {w, h} = menu_size(s, items)
    rect = {ox + max(div(ow - w, 2), 0), oy + max(div(oh - h, 2), 0), w, h}

    menu = %{help: true, items: items, hover: nil, rect: rect, held: false, dragged: false}
    {%{s | menu: Map.put(menu, :opened, s.pointer), running: nil}, []}
  end

  def action(%{overview: %{}} = s, :overview), do: {%{s | overview: nil}, []}
  def action(%{locked: true} = s, :overview), do: {s, []}

  def action(s, :overview) do
    s = %{s | menu: nil, running: nil, switcher: nil, op: nil}
    selected = s.focus || List.first(s.mru)
    {if(slots(s) == %{}, do: s, else: %{s | overview: %{selected: selected}}), []}
  end

  def action(s, :unhide) do
    case Enum.find(s.mru, &s.windows[&1].hidden) do
      nil -> {s, []}
      id -> {activate(s, id), []}
    end
  end

  def action(s, :undo) do
    now = places(s)

    case Enum.drop_while(s.history, &same?(&1, now)) do
      [] -> {%{s | history: []}, []}
      [was | older] -> {back_to(%{s | history: older, op: nil}, was), []}
    end
  end

  def action(s, {:focus, side}) when side in [:left, :right, :up, :down] do
    case neighbour(s, side) do
      nil -> {s, []}
      id -> {activate(s, id), []}
    end
  end

  # By part of the app id or title, the most recently used first. Again goes to
  # the next one that matches. The command starts the program if there is none.
  def action(s, {:find, text}), do: action(s, {:find, text, nil})

  def action(s, {:find, text, command}) do
    text = String.downcase(text)
    has? = &String.contains?(String.downcase(&1), text)
    found = for id <- s.mru, w = s.windows[id], has?.(w.app_id) or has?.(w.title), do: id

    case {found, command} do
      {[], nil} -> {s, []}
      {[], command} -> {s, [{:spawn, command}]}
      {[id | _] = ids, _} -> {activate(s, if(id == s.focus, do: List.last(ids), else: id)), []}
    end
  end

  # The command gets the windows, most recently used first, in $SLUSSEN_WINDOWS as
  # lines of id, app id and title with tabs between, and prints the id to go to.
  def action(s, {:pick_with, command}) do
    clean = &String.replace(&1, ~r/[\t\n\r\0]/, " ")

    lines =
      for id <- s.mru, w = s.windows[id], do: "#{id}\t#{clean.(w.app_id)}\t#{clean.(w.title)}"

    {s, if(lines == [], do: [], else: [{:pick_with, command, Enum.join(lines, "\n")}])}
  end

  def action(s, {:activate, id}), do: {if(s.windows[id], do: activate(s, id), else: s), []}
  def action(%{focus: nil} = s, _), do: {s, []}
  def action(s, action), do: window_action(s, action, s.focus)

  defp window_action(s, :close, id), do: {s, [{:close, id}]}
  defp window_action(s, :hide, id), do: {s |> note() |> hide(id), []}

  defp window_action(s, {:snap, side}, id), do: {s |> note() |> activate(id) |> snap(id, side), []}

  defp window_action(s, :maximize, id) do
    s = s |> note() |> activate(id)
    if s.windows[id].mode == :normal, do: {maximize(s, id), []}, else: {restore(s, id), []}
  end

  defp window_action(s, :fullscreen, id) do
    s = activate(s, id)

    if s.windows[id].mode == :fullscreen,
      do: {restore(s, id), []},
      else: {fullscreen(s, id, nil), []}
  end

  # A maximized or snapped window gets its old size back, below the same edge.
  defp window_action(s, :move_mode, id) do
    win = s.windows[id]

    if win.rect == nil or win.mode == :fullscreen do
      {s, []}
    else
      was = places(s)[id]
      s = s |> activate(id) |> start_move(id)
      {x, y, w, _} = win.rect
      {_, _, rw, rh} = win.restore || win.rect
      rect = {x + div(w - rw, 2), y, rw, rh}

      s =
        if win.restore do
          free = %{mode: :normal, snap: {nil, nil}, restore: nil, rect: rect, want: {rw, rh}}
          update(s, id, &Map.merge(%{&1 | glide: &1.glide + 1}, free))
        else
          s
        end

      {%{s | op: Map.merge(s.op, %{was: was, delta: {0, 0}, start: rect, moved: true})}, []}
    end
  end

  # The arrows move the right and bottom edges, and with Shift the other two. The pointer
  # moves the corner it is nearest to, if it is in the window.
  defp window_action(s, :resize_mode, id) do
    win = s.windows[id]

    if win.rect == nil or win.mode == :fullscreen do
      {s, []}
    else
      {px, py} = s.pointer
      {mx, my} = center(win.rect)
      inside? = inside?(s.pointer, win.rect)

      edges =
        if(inside? and px < mx, do: @west, else: @east) |||
          if(inside? and py < my, do: @top, else: @bottom)

      # Against the right side or the bottom, only the edge towards the middle can move.
      {h, v} = win.snap
      keys = if(h == :right, do: @west, else: @east) ||| if(v == :down, do: @top, else: @bottom)
      was = places(s)[id]
      s = s |> activate(id) |> start_resize(id, edges)
      more = %{was: was, delta: {0, 0}, from: {0, 0}, goal: win.rect, keys: keys}
      {%{s | op: Map.merge(s.op, more)}, []}
    end
  end

  defp window_action(s, {:to_output, side}, id), do: {s |> note() |> to_output(id, side), []}
  defp window_action(s, _, _), do: {s, []}

  # A menu item was chosen: some act at once, the others need a window.
  defp choose(s, nil), do: {s, []}
  defp choose(s, {:unhide, id}), do: action(s, {:activate, id})
  defp choose(s, program) when program in [:new, :swap], do: start(s, {program, []})
  defp choose(s, action), do: start(s, {:on_window, [action]})

  # Nothing that has begun and waits for the user.
  defp idle(s), do: %{s | menu: nil, running: nil, switcher: nil, op: nil, overview: nil}

  ## The box of a program in EYG

  # How long a hidden box is kept.
  @forget 600_000

  defp open_box(s, program) do
    {s, effects} = park(s)
    {focus_box(%{s | box: Box.new(program, spot(s))}), effects}
  end

  # There is one box on the screen. The one before waits, as if hidden.
  defp park(%{box: nil} = s), do: {s, []}

  defp park(s) do
    cond do
      fleeting?(s.box) -> {close_box(s), []}
      s.box.open -> s |> hide_box() |> then(fn {s, effects} -> {put_away(s), effects} end)
      true -> {put_away(s), []}
    end
  end

  # A list is made again when it is needed.
  defp fleeting?(box), do: box.choose != nil or match?({:eyg, @tell, _}, box.program)

  defp put_away(%{box: %{program: {:eyg, _, id}} = box} = s),
    do: %{s | box: nil, parked: Map.put(s.parked, id, box)}

  # The box of the program in this file, if it has one that waits.
  defp show_again(%{box: %{program: {:eyg, file, _}}} = s, file), do: {show_box(s), []}

  defp show_again(s, file) do
    with {id, box} <- Enum.find(s.parked, &match?({_, %{program: {:eyg, ^file, _}}}, &1)) do
      {s, effects} = park(s)
      {show_box(%{s | box: box, parked: Map.delete(s.parked, id)}), effects}
    end
  end

  defp new_program(s), do: %{s | programs: s.programs + 1}

  # On the monitor that is used now, unless it is already on one.
  defp show_box(%{box: %{open: true}} = s), do: focus_box(s)
  defp show_box(s), do: focus_box(%{s | box: %{s.box | open: true, spot: spot(s)}})

  defp spot(s),
    do: if(win = s.windows[s.focus], do: center(win.rect || {0, 0, 0, 0}), else: s.pointer)

  defp hide_box(%{box: %{program: {:eyg, _, id}} = box} = s) do
    hidden = box.hidden + 1
    gone = %{s | box: %{box | open: false, hidden: hidden}}
    gone = if box_focused?(s), do: refocus(gone), else: gone
    later = {:later, @forget, {:program, id, {:forget, hidden}}}

    # The server of the model may do one thing at a time.
    if match?({:model, _}, box.work) and box.wait == :work,
      do: {box_answer(gone, {:error, "Stopped."}), [{:stop, id}, later]},
      else: {gone, [later]}
  end

  defp focus_box(s) do
    seq = s.focus_seq + 1
    %{s | focus_seq: seq, box: %{s.box | seq: seq}}
  end

  # Anything else that gets focus takes it from the box.
  defp box_focused?(s),
    do: s.box != nil and s.box.open and not s.locked and s.box.seq == s.focus_seq

  defp close_box(s) do
    gone = %{s | box: nil}
    if box_focused?(s), do: refocus(gone), else: gone
  end

  defp box_answer(s, answer),
    do: %{s | box: %{s.box | answers: s.box.answers ++ [answer], wait: nil}}

  defp box_asked(s, {:box, lines}),
    do: {box_answer(%{s | box: %{s.box | lines: lines, page: nil}}, :ok), []}

  defp box_asked(s, {:page, text}),
    do: {box_answer(%{s | box: %{s.box | page: text, top: 0, choose: nil}}, :ok), []}

  defp box_asked(s, {:line, %{empty: empty, tab: tab, new: new}}),
    do: {%{s | box: %{s.box | wait: :line, choose: nil, hint: empty, tab: tab, new: new}}, []}

  defp box_asked(s, {:choose, choose}),
    do: {%{s | box: Box.choose(s.box, choose)}, []}

  # Only what it has been told of. It ends, and that one runs instead.
  defp box_asked(s, {kind, file} = request) when kind in [:run, :trash] do
    known =
      for list when is_list(list) <- s.box.answers, %{name: name} <- list, do: name

    cond do
      file not in known -> {box_answer(s, {:error, "it is not one of those that are saved"}), []}
      kind == :trash -> box_work(s, request)
      true -> s |> close_box() |> action({:eyg, file})
    end
  end

  defp box_asked(s, {:close, _}) do
    {s, effects} = if s.box.open, do: hide_box(s), else: {s, []}
    {box_answer(s, :ok), effects}
  end

  defp box_asked(%{box: %{open: false}} = s, {:model, _}),
    do: {box_answer(s, {:error, "Stopped."}), []}

  defp box_asked(s, {:preview, steps}) do
    case if(steps == [], do: {:ok, s}, else: plan(s, steps)) do
      {:ok, _} -> {box_answer(%{s | box: %{s.box | steps: steps}}, others(s, steps)), []}
      error -> {box_answer(s, error), []}
    end
  end

  defp box_asked(s, {kind, _} = request) when kind in [:model, :rehearse, :saved],
    do: box_work(s, request)

  defp box_asked(s, {:keep, program}), do: {box_answer(%{s | agreed: program}, :ok), []}

  defp box_asked(s, request) when request == :sweep or elem(request, 0) == :pick_window,
    do: {box_answer(s, {:error, "not while the box is open"}), []}

  defp box_asked(s, request) do
    {answer, s, effects} = perform(s, request)
    {box_answer(s, answer), effects}
  end

  defp box_work(%{box: %{program: {:eyg, _, id}}} = s, request) do
    n = length(s.box.answers) + 1
    {%{s | box: %{s.box | wait: :work, work: request}}, [{:work, id, n, request}]}
  end

  ## Running a `Slussen.Interaction`

  defp start(s, program) do
    running = %{program: program, version: Interaction.version(), answers: [], asks: nil, from: nil}
    go_on(%{s | running: running})
  end

  defp answer(s, answer) do
    running = %{s.running | answers: s.running.answers ++ [answer], from: nil}
    go_on(%{s | running: running})
  end

  # It is told the answers through the view, and says what it asks for next.
  defp go_on(%{running: %{program: {:eyg, _, _}}} = s),
    do: {%{s | running: %{s.running | asks: nil}}, []}

  # Until it is done or has to wait for the user.
  defp go_on(%{running: %{program: program, answers: answers}} = s) do
    case Interaction.next(program, answers) do
      :done -> {%{s | running: nil}, []}
      {:ask, request} -> asked(s, request)
    end
  end

  defp asked(s, request)
       when request == :sweep or (is_tuple(request) and elem(request, 0) == :pick_window),
       do: {%{s | running: %{s.running | asks: request}}, []}

  # Its first use of the box. The windows are free again.
  defp asked(
         %{running: %{program: {:eyg, _, _} = program, answers: answers}} = s,
         {kind, _} = request
       )
       when kind in [
              :box,
              :page,
              :line,
              :preview,
              :model,
              :rehearse,
              :keep,
              :close,
              :saved,
              :choose,
              :run,
              :trash
            ] do
    {s, hidden} = open_box(%{s | running: nil}, program)
    {s, effects} = box_asked(%{s | box: %{s.box | answers: answers}}, request)
    {s, hidden ++ effects}
  end

  defp asked(s, request) do
    {answer, s, effects} = perform(s, request)
    {s, more} = answer(s, answer)
    {s, effects ++ more}
  end

  defp perform(s, {:rect, id}), do: {s.windows[id][:rect], s, []}

  defp perform(s, :desktop), do: {desktop(s), s, []}

  defp perform(s, {:terminal, rect}),
    do: {:ok, %{s | pending_rect: rect}, [{:spawn, s.config.terminal}]}

  defp perform(s, {:plan, steps}) do
    case plan(s, steps) do
      {:ok, s} -> {:ok, s, []}
      error -> {error, s, []}
    end
  end

  defp perform(s, {:act, action, id}) do
    {s, effects} = act(s, action, id)
    {:ok, s, effects}
  end

  defp act(s, :move, id), do: {s |> activate(id) |> start_move(id), []}

  defp act(s, :resize, id),
    do: {s |> activate(id) |> start_resize(id, nearest_edges(s, id)), []}

  defp act(s, action, id), do: window_action(s, action, id)

  ## Menu

  defp open_menu(%{locked: true} = s, _, _), do: s

  defp open_menu(s, {x, y} = at, held?) do
    hidden = for id <- s.mru, s.windows[id].hidden, do: {label(s.windows[id]), {:unhide, id}}

    items =
      [
        {"New", :new},
        {"Move", :move},
        {"Resize", :resize},
        {"Swap", :swap},
        {"Maximize", :maximize},
        {"Fullscreen", :fullscreen},
        {"Hide", :hide},
        {"Close", :close}
      ] ++ if(hidden == [], do: [], else: [{:separator, nil} | hidden])

    {w, h} = menu_size(s, items)
    {ox, oy, ow, oh} = usable_at(s, at)

    rect =
      {x |> min(ox + ow - w) |> max(ox) |> round(), y |> min(oy + oh - h) |> max(oy) |> round(), w,
       h}

    %{
      s
      | menu: %{items: items, hover: nil, rect: rect, held: held?, dragged: false, opened: at},
        running: nil
    }
  end

  defp menu_size(s, items) do
    m = s.metrics

    chars =
      items
      |> Enum.map(fn {l, _} -> if is_binary(l), do: String.length(l), else: 0 end)
      |> Enum.max()

    {ceil((chars + 2) * m.char) + 2 * m.border, length(items) * m.row + 2 * m.border}
  end

  defp menu_item(%{menu: %{rect: {x, y, w, _}} = menu, metrics: m}, {px, py}) do
    i = floor((py - y - m.border) / m.row)

    if px >= x and px < x + w and i >= 0 and i < length(menu.items) and
         elem(Enum.at(menu.items, i), 1),
       do: i
  end

  defp label(win) do
    win |> title() |> shorten(48)
  end

  defp title(%{title: "", app_id: ""}), do: "(untitled)"
  defp title(%{title: "", app_id: app_id}), do: app_id
  defp title(%{title: title}), do: title

  defp shorten(text, n),
    do: if(String.length(text) > n, do: String.slice(text, 0, n - 1) <> "…", else: text)

  ## Focus, stacking and the switcher

  defp activate(s, id) do
    s = update(s, id, &%{&1 | hidden: false})

    %{
      raise_window(s, id)
      | mru: [id | List.delete(s.mru, id)],
        focus: id,
        overview: nil,
        focus_seq: s.focus_seq + 1
    }
  end

  # Raises its parents and their other dialogs with it, so dialogs stay on top.
  defp raise_window(s, id) do
    family = family(s, root(s, id))
    rest = Enum.reject(s.stack, &(&1 in family))
    ancestors = ancestors(s, id)
    below = Enum.reject(s.stack, &(&1 not in family or &1 == id or &1 in ancestors))
    {children, others} = Enum.split_with(below, &(id in ancestors(s, &1)))
    %{s | stack: Enum.uniq(children ++ [id] ++ others ++ ancestors ++ rest)}
  end

  defp ancestors(s, id, seen \\ []) do
    case s.windows[id] do
      %{parent: p} when p != nil ->
        if p in seen or not is_map_key(s.windows, p),
          do: [],
          else: [p | ancestors(s, p, [p | seen])]

      _ ->
        []
    end
  end

  defp root(s, id), do: List.last([id | ancestors(s, id)])
  defp family(s, root), do: for({id, _} <- s.windows, root(s, id) == root, do: id)

  defp refocus(%{focus: id} = s) when id != nil, do: %{s | focus_seq: s.focus_seq + 1}

  defp refocus(s) do
    case Enum.find(s.mru, &(not s.windows[&1].hidden)) do
      nil -> %{s | focus: nil, focus_seq: s.focus_seq + 1}
      id -> activate(s, id)
    end
  end

  # Starts switching among these windows. Once started, every key that switches
  # goes through the same ones, until Alt is released.
  defp cycle(s, step, ids) do
    s = %{s | menu: nil, running: nil}

    case s.switcher || %{order: ids, index: if(s.focus, do: 0, else: -1)} do
      %{order: []} ->
        {s, []}

      %{order: order, index: index} = sw ->
        index = if index == -1 and step < 0, do: 0, else: index
        {%{s | switcher: %{sw | index: Integer.mod(index + step, length(order))}}, []}
    end
  end

  # The focused window and the others of its program, most recently used first.
  defp same_app(s) do
    case s.windows[s.focus] do
      nil -> []
      # It does not say which program it is, so nothing is known to belong with it.
      %{app_id: ""} -> [s.focus]
      %{app_id: app_id} -> Enum.filter(s.mru, &(s.windows[&1].app_id == app_id))
    end
  end

  # The order only changes when the choice is made, so a quick Alt+Tab always
  # goes back to the previous window.
  defp commit(%{switcher: %{order: order, index: i}} = s),
    do: activate(%{s | switcher: nil}, Enum.at(order, i))

  defp end_switch(s), do: %{s | switcher: nil}

  defp switch_without(%{switcher: nil} = s, _), do: s

  defp switch_without(%{switcher: sw} = s, id) do
    at = Enum.find_index(sw.order, &(&1 == id))
    order = List.delete(sw.order, id)

    cond do
      at == nil -> s
      order == [] -> %{s | switcher: nil}
      at < sw.index -> %{s | switcher: %{sw | order: order, index: sw.index - 1}}
      true -> %{s | switcher: %{sw | order: order, index: min(sw.index, length(order) - 1)}}
    end
  end

  # Behind the visible windows, so that Alt+Tab goes to one of those, but before the
  # other hidden ones, so that the last one hidden is the first to come back.
  defp hide(s, id) do
    {hidden, visible} = s.mru |> List.delete(id) |> Enum.split_with(&s.windows[&1].hidden)
    s = update(s, id, &%{&1 | hidden: true})
    s = %{s | mru: visible ++ [id | hidden], op: nil}
    if s.focus == id, do: refocus(%{s | focus: nil}), else: s
  end

  # The closest window in a direction, preferring one straight ahead.
  defp neighbour(s, side) do
    from = if win = s.windows[s.focus], do: win.rect && center(win.rect)
    others = for {id, w} <- s.windows, id != s.focus, not w.hidden, w.rect, do: {id, w.rect}
    nearest(others, from || s.pointer, side)
  end

  defp nearest(rects, {fx, fy}, side) do
    rects
    |> Enum.flat_map(fn {id, rect} ->
      {x, y} = center(rect)
      {dx, dy} = {x - fx, y - fy}

      {ahead, aside} =
        case side do
          :left -> {-dx, dy}
          :right -> {dx, dy}
          :up -> {-dy, dx}
          :down -> {dy, dx}
        end

      if ahead > 0, do: [{ahead + 2 * abs(aside), id}], else: []
    end)
    |> Enum.min(fn -> {nil, nil} end)
    |> elem(1)
  end

  ## The overview

  defp full_rect(s, win) do
    full = if win.mode == :fullscreen, do: s.outputs[win.output]
    # One that has just opened may not have a size yet.
    if full, do: full.rect, else: win.rect || {0, 0, 800, 600}
  end

  # While switching with Alt+Tab: a row of pictures, each with its title below.
  defp row(%{switcher: %{order: order, index: index}} = s) do
    m = s.metrics
    space = s.config.border + div(m.row, 3)
    {_, high} = menu_size(s, [{"", nil}])
    windows = for id <- order, do: {id, full_rect(s, s.windows[id])}
    area = usable_at(s, s.pointer)
    {rect, row} = Slussen.Overview.row(windows, index, area, 2 * m.row, space + high)

    slots =
      Map.new(row, fn {id, {rect, {x, y, wide}}} ->
        # Made to fit when it is drawn, with a font whose letters differ in width.
        text = shorten(title(s.windows[id]), 200)
        {id, %{rect: rect, title: text, title_rect: {x, y + space, wide, high}}}
      end)

    %{rect: grow(rect, m.row), slots: slots, selected: Enum.at(order, index)}
  end

  # Each window on its own monitor, about where it is, and the hidden ones in a row
  # at the bottom, starting with the one that `:unhide` brings back.
  defp slots(s) do
    for(id <- s.mru, w = s.windows[id], w.rect, do: {id, w})
    |> Enum.group_by(
      fn {_, w} -> if w.mode == :fullscreen, do: w.output, else: output_at(s, center(w.rect)) end,
      fn {id, w} ->
        {id, full_rect(s, w)}
      end
    )
    |> Enum.reduce(%{}, fn {out, windows}, slots ->
      case s.outputs[out] do
        nil ->
          slots

        o ->
          {hidden, visible} = Enum.split_with(windows, fn {id, _} -> s.windows[id].hidden end)
          gap = 2 * s.metrics.row
          Map.merge(slots, Slussen.Overview.layout(visible, hidden, o.usable, gap))
      end
    end)
  end

  defp slot_at(s, at) do
    Enum.find_value(slots(s), fn {id, rect} -> if inside?(at, rect), do: id end)
  end

  defp select_slot(s, side) do
    slots = slots(s)
    from = slots[s.overview.selected]
    id = from && nearest(Map.delete(slots, s.overview.selected), center(from), side)
    if id, do: %{s | overview: %{selected: id}}, else: s
  end

  ## Undo

  defp places(s) do
    for {id, w} <- s.windows,
        w.rect,
        into: %{},
        do: {id, Map.take(w, [:rect, :restore, :mode, :output, :hidden, :snap])}
  end

  # Remember where everything is, before changing it.
  defp note(s) do
    now = places(s)
    order = Map.take(s, [:stack, :mru, :focus])

    # The order may be another although nothing has moved.
    older = if s.history != [] and same?(hd(s.history), now), do: tl(s.history), else: s.history
    %{s | history: Enum.take([Map.put(now, :order, order) | older], @undo)}
  end

  # Windows opened or closed since then do not count.
  defp same?(was, now) do
    was |> Map.delete(:order) |> Enum.all?(fn {id, place} -> Map.get(now, id, place) == place end)
  end

  defp back_to(s, was) do
    {order, was} = Map.pop(was, :order)
    back = for {id, %{hidden: false}} <- was, s.windows[id][:hidden], do: id

    s =
      Enum.reduce(was, s, fn {id, place}, s ->
        update(s, id, fn w ->
          if Map.take(w, Map.keys(place)) == place,
            do: w,
            else:
              w
              |> Map.merge(place)
              |> Map.merge(%{want: size(place.rect), glide: w.glide + 1, anchor: 0})
        end)
      end)

    s = if order && back != [], do: reorder(s, order, back), else: s
    s = if s.focus && s.windows[s.focus].hidden, do: %{s | focus: nil}, else: s
    s |> reflow() |> refocus()
  end

  # Windows that come `back` go where they were among the others. If one of them had the
  # focus, another window was raised when it was hidden, so then all of the order is put back.
  defp reorder(s, order, back) do
    if order.focus in back do
      again = fn was, now -> Enum.reject(now, &(&1 in was)) ++ Enum.filter(was, &(&1 in now)) end
      s = %{s | stack: again.(order.stack, s.stack), mru: again.(order.mru, s.mru)}
      activate(s, order.focus)
    else
      # Right below those it was below, and not above one that has been used since. From
      # the top, so that those above are already there.
      order.stack
      |> Enum.filter(&(&1 in back))
      |> Enum.reduce(s, fn id, s ->
        above = Enum.take_while(order.stack, &(&1 != id))
        rest = List.delete(s.stack, id)
        {under, over} = rest |> Enum.reverse() |> Enum.split_while(&(&1 not in above))
        %{s | stack: Enum.reverse(over) ++ [id | Enum.reverse(under)]}
      end)
    end
  end

  ## Plans: what a program may do to the desktop

  @doc "What a layout program gets to see."
  def desktop(s) do
    %{
      windows:
        for id <- s.mru, w = s.windows[id], w.rect != nil do
          w |> Map.take([:id, :app_id, :title, :rect, :hidden]) |> Map.put(:focused, id == s.focus)
        end,
      outputs: for({id, o} <- Enum.sort(s.outputs), do: %{id: id, area: o.usable}),
      border: s.config.border
    }
  end

  @doc """
  Apply a list of `{:place, id, {x, y, w, h}}`, `{:focus, id}`, `{:hide, id}` and
  `{:show, id}` in one go, as one step for undo. If anything in it is wrong nothing happens. There is no way
  to close a window or start a program from here.
  """
  def plan(s, steps) when is_list(steps) do
    case Enum.find_value(steps, &wrong(s, &1)) do
      nil -> {:ok, Enum.reduce(steps, note(%{s | op: nil}), &step/2)}
      reason -> {:error, reason}
    end
  end

  def plan(_, _), do: {:error, "a plan is a list"}

  defp wrong(s, {:place, id, {x, y, w, h}} = step)
       when is_integer(x) and is_integer(y) and is_integer(w) and is_integer(h) do
    cond do
      not is_map_key(s.windows, id) -> "no such window: #{inspect(step)}"
      w < @min or h < @min or w > 20_000 or h > 20_000 -> "bad size: #{inspect(step)}"
      Enum.any?(s.outputs, fn {_, o} -> visible?({x, y, w, h}, o.usable) end) -> nil
      true -> "off the screen: #{inspect(step)}"
    end
  end

  defp wrong(s, {kind, id} = step) when kind in [:focus, :hide, :show],
    do: if(is_map_key(s.windows, id), do: nil, else: "no such window: #{inspect(step)}")

  defp wrong(_, step), do: "not allowed in a plan: #{inspect(step)}"

  defp step({:focus, id}, s), do: activate(s, id)
  defp step({:hide, id}, s), do: hide(s, id)
  defp step({:show, id}, s), do: update(s, id, &%{&1 | hidden: false})

  defp step({:place, id, rect}, s) do
    update(s, id, fn w ->
      %{w | rect: rect, want: size(rect), mode: :normal, output: nil, restore: nil}
      |> Map.merge(%{snap: {nil, nil}, hidden: false, anchor: 0, glide: w.glide + 1})
    end)
  end

  ## Geometry

  defp start_move(s, id) do
    case s.windows[id] do
      %{mode: :fullscreen} ->
        s

      %{rect: nil} ->
        s

      win ->
        %{
          put(note(s), %{win | anchor: 0})
          | op: %{kind: :move, id: id, start: win.rect, edges: 0, moved: false}
        }
    end
  end

  defp start_resize(s, id, edges) do
    case s.windows[id] do
      %{mode: :fullscreen} ->
        s

      %{rect: nil} ->
        s

      win ->
        # The side opposite the one being dragged stays where it is.
        anchor =
          if((edges &&& @west) != 0, do: @east, else: 0) |||
            if((edges &&& @top) != 0, do: @bottom, else: 0)

        win = %{
          win
          | mode: :normal,
            restore: nil,
            snap: {nil, nil},
            anchor: anchor,
            want: size(win.rect)
        }

        s = note(s)
        %{put(s, win) | op: %{kind: :resize, id: id, start: win.rect, edges: edges, moved: true}}
    end
  end

  defp nudge(s, dx, dy, other? \\ false)

  # One arrow key further, but never off every screen.
  defp nudge(%{op: %{kind: :move} = op} = s, dx, dy, _) do
    {x, y, w, h} = op.start
    {ox, oy} = op.delta
    start = {x + dx * @nudge, y + dy * @nudge, w, h}
    to = {elem(start, 0) + ox, elem(start, 1) + oy, w, h}

    if Enum.any?(s.outputs, fn {_, o} -> visible?(to, o.usable) end),
      do: elem(handle(%{s | op: %{op | start: start}}, {:op_delta, ox, oy}), 0),
      else: s
  end

  # An edge goes one arrow key in the direction of the arrow.
  defp nudge(%{op: %{keys: keys} = op} = s, dx, dy, other?) do
    win = s.windows[op.id]
    keys = if other?, do: bxor(keys, @west ||| @east ||| @top ||| @bottom), else: keys
    edges = keys &&& if(dx != 0, do: @west ||| @east, else: @top ||| @bottom)
    from = if turns?(win.anchor, edges), do: actual(op.goal, win.rect, edges), else: op.goal
    goal = stretch(from, edges, {dx * @nudge, dy * @nudge}, win.hints)
    head_for(%{s | op: %{op | start: goal, from: op.delta}}, goal, edges)
  end

  # Started by an older runtime.
  defp nudge(s, _, _, _), do: s

  # Whether the side that has stayed in place until now is the one to move.
  defp turns?(anchor, edges),
    do:
      ((anchor &&& @east) != 0 != ((edges &&& @west) != 0) and (edges &&& (@west ||| @east)) != 0) or
        ((anchor &&& @bottom) != 0 != ((edges &&& @top) != 0) and
           (edges &&& (@top ||| @bottom)) != 0)

  # A terminal takes whole rows and columns, so it can be a little smaller than asked.
  # What stays in place is then the edge one sees. One that is far off is on its way.
  defp actual({x, y, w, h}, {rx, ry, rw, rh}, edges) do
    near? = fn a, b -> abs(a - b) < div(@nudge, 2) end

    cond do
      (edges &&& (@west ||| @east)) != 0 and near?.(w, rw) -> {rx, y, rw, h}
      (edges &&& (@top ||| @bottom)) != 0 and near?.(h, rh) -> {x, ry, w, rh}
      true -> {x, y, w, h}
    end
  end

  # Ask for the size of `goal`, with the sides opposite `edges` where they are in it. The
  # window goes the rest of the way when it has taken the size.
  defp head_for(s, {gx, gy, gw, gh} = goal, edges) do
    s =
      update(s, s.op.id, fn %{rect: {x, y, w, h}} = win ->
        {x, across} =
          cond do
            (edges &&& @west) != 0 -> {gx + gw - w, @east}
            (edges &&& @east) != 0 -> {gx, 0}
            true -> {x, win.anchor &&& @east}
          end

        {y, down} =
          cond do
            (edges &&& @top) != 0 -> {gy + gh - h, @bottom}
            (edges &&& @bottom) != 0 -> {gy, 0}
            true -> {y, win.anchor &&& @bottom}
          end

        %{win | rect: {x, y, w, h}, want: {gw, gh}, anchor: across ||| down}
      end)

    %{s | op: Map.put(s.op, :goal, goal)}
  end

  # A rect with some of its edges moved, within the sizes the window allows.
  defp stretch({x, y, w, h}, edges, {dx, dy}, {minw, minh, maxw, maxh}) do
    nw = limit(w + axis(edges, @west, @east, dx), minw, maxw)
    nh = limit(h + axis(edges, @top, @bottom, dy), minh, maxh)
    x = if (edges &&& @west) != 0, do: x + w - nw, else: x
    y = if (edges &&& @top) != 0, do: y + h - nh, else: y
    {x, y, nw, nh}
  end

  # Dragging a maximized or snapped window gives it its old size back, under the pointer.
  defp unmaximize_under_pointer(s, op) do
    case s.windows[op.id] do
      %{restore: {_, _, w, h}} = win ->
        {x, y, mw, _} = win.rect
        {px, py} = s.pointer
        rect = {round(px - (px - x) / mw * w), round(min(py - 1, y)), w, h}
        s = put(s, %{win | mode: :normal, snap: {nil, nil}, restore: nil, rect: rect, want: {w, h}})
        %{s | op: %{op | start: rect}}

      _ ->
        s
    end
  end

  defp axis(edges, minus, plus, d) do
    cond do
      (edges &&& minus) != 0 -> -d
      (edges &&& plus) != 0 -> d
      true -> 0
    end
  end

  defp limit(v, lo, hi) do
    v = max(v, max(lo, @min))
    if hi > 0, do: min(v, max(hi, @min)), else: v
  end

  defp nearest_edges(s, id) do
    {x, y, w, h} = s.windows[id].rect
    {px, py} = s.pointer

    third = fn p, start, len, a, b ->
      cond do
        p < start + len / 3 -> a
        p > start + 2 * len / 3 -> b
        true -> 0
      end
    end

    case third.(px, x, w, @west, @east) ||| third.(py, y, h, @top, @bottom) do
      0 -> @bottom ||| @east
      edges -> edges
    end
  end

  defp maximize(s, id) do
    win = s.windows[id]

    if win.rect do
      # Edge to edge: it has no border then.
      rect = usable_at(s, center(win.rect))
      restore = win.restore || win.rect

      put(s, %{
        win
        | mode: :maximized,
          snap: {nil, nil},
          restore: restore,
          rect: rect,
          want: size(rect),
          anchor: 0
      })
    else
      s
    end
  end

  # Left then up makes the top left quarter. Going back the other way widens it
  # again, and past that it returns to where it was before.
  defp snap(s, id, side) do
    win = s.windows[id]
    {h, v} = win.snap

    snap =
      case side do
        :left -> {if(h != :right, do: :left), v}
        :right -> {if(h != :left, do: :right), v}
        :up -> {h, if(v != :down, do: :up)}
        :down -> {h, if(v != :up, do: :down)}
      end

    cond do
      win.rect == nil or win.mode == :fullscreen ->
        s

      snap == {nil, nil} ->
        restore(s, id)

      true ->
        s |> put(%{win | mode: :normal, snap: snap, restore: win.restore || win.rect}) |> resnap(id)
    end
  end

  defp resnap(s, id) do
    win = s.windows[id]
    {h, v} = win.snap
    {ox, oy, ow, oh} = usable_at(s, center(win.rect))
    b = s.config.border
    {x, w} = part(ox, ow, h, :left, :right)
    {y, h2} = part(oy, oh, v, :up, :down)
    rect = {x + b, y + b, w - 2 * b, h2 - 2 * b}
    # A terminal may come out a little smaller; it stays against its edge.
    anchor = if(h == :right, do: @east, else: 0) ||| if(v == :down, do: @bottom, else: 0)
    put(s, %{win | rect: rect, want: size(rect), anchor: anchor, glide: win.glide + 1})
  end

  defp part(start, len, side, first, last) do
    half = div(len, 2)

    case side do
      ^first -> {start, half}
      ^last -> {start + half, len - half}
      nil -> {start, len}
    end
  end

  defp fullscreen(s, id, out) do
    win = s.windows[id]

    out =
      if is_map_key(s.outputs, out), do: out, else: output_at(s, center(win.rect || {0, 0, 1, 1}))

    if out do
      restore = win.restore || win.rect
      put(s, %{win | mode: :fullscreen, output: out, restore: restore, anchor: 0})
    else
      s
    end
  end

  defp restore(s, id) do
    win = s.windows[id]
    # One that opened fullscreen has never had a place of its own.
    want = if win.restore, do: size(win.restore), else: {0, 0}

    win = %{
      win
      | mode: :normal,
        snap: {nil, nil},
        glide: win.glide + 1,
        output: nil,
        rect: win.restore,
        restore: nil,
        want: want,
        anchor: 0
    }

    # Its old monitor may be gone.
    s |> put(win) |> reflow_one(id)
  end

  defp to_output(s, id, side) do
    win = s.windows[id]
    from = win.rect && output_at(s, center(win.rect))
    order = s.outputs |> Enum.sort_by(fn {_, o} -> o.rect end) |> Enum.map(&elem(&1, 0))
    at = Enum.find_index(order, &(&1 == from))

    to =
      at &&
        Enum.at(order, if(side == :left, do: max(at - 1, 0), else: min(at + 1, length(order) - 1)))

    if to && to != from && win.mode != :fullscreen do
      {fx, fy, _, _} = s.outputs[from].usable
      area = {tx, ty, _, _} = s.outputs[to].usable
      {x, y, w, h} = win.restore || win.rect
      rect = fit({x - fx + tx, y - fy + ty, w, h}, area)
      s = put(s, %{win | rect: rect, restore: win.restore && rect, glide: win.glide + 1})

      cond do
        win.mode == :maximized -> maximize(s, id)
        win.snap != {nil, nil} -> resnap(s, id)
        true -> s
      end
    else
      s
    end
  end

  # After a monitor or the bar changed: nothing may be left out of reach.
  defp reflow(%{outputs: outs} = s) when map_size(outs) == 0, do: s

  defp reflow(s) do
    Enum.reduce(s.windows, s, fn {id, win}, s ->
      cond do
        win.rect == nil ->
          s

        win.mode == :fullscreen and not is_map_key(s.outputs, win.output) ->
          reflow_one(restore(s, id), id)

        win.mode == :maximized ->
          maximize(s, id)

        win.snap != {nil, nil} and win.mode == :normal ->
          resnap(s, id)

        true ->
          reflow_one(s, id)
      end
    end)
  end

  defp reflow_one(%{outputs: outs} = s, _) when map_size(outs) == 0, do: s

  defp reflow_one(s, id) do
    win = s.windows[id]

    if win.rect == nil or Enum.any?(s.outputs, fn {_, o} -> visible?(win.rect, o.usable) end),
      do: s,
      else: put(s, %{win | rect: fit(win.rect, usable_at(s, center(win.rect)))})
  end

  defp visible?({x, y, w, h}, {ox, oy, ow, oh}),
    do: min(x + w, ox + ow) - max(x, ox) >= 40 and min(y + h, oy + oh) - max(y, oy) >= 40

  defp fit({x, y, w, h}, {ox, oy, ow, oh}),
    do: {x |> min(ox + ow - w) |> max(ox), y |> min(oy + oh - h) |> max(oy), w, h}

  # The usable part of the screen at a point, inside the borders of a window there.
  defp inner(s, at) do
    b = s.config.border
    {x, y, w, h} = usable_at(s, at)
    {x + b, y + b, w - 2 * b, h - 2 * b}
  end

  # The size a window chose, or what there is room for.
  defp own_size(s, win, at, w, h) do
    {_, _, aw, ah} = inner(s, at)
    {minw, minh, _, _} = win.hints

    if win.want == {0, 0} and aw > 0 and ah > 0,
      do: {min(w, max(aw, minw)), min(h, max(ah, minh))},
      else: {w, h}
  end

  # Asks for the size only when it is not what the window chose.
  defp keep_to(win, size, chosen), do: if(size == chosen, do: win, else: %{win | want: size})

  # Dialogs go over their window, others where they cover the least.
  defp place(s, win, w, h) do
    parent = win.parent && s.windows[win.parent]

    if parent && parent.rect do
      {x, y, pw, ph} = parent.rect
      fit({x + div(pw - w, 2), y + div(ph - h, 2), w, h}, usable_at(s, center(parent.rect)))
    else
      {ax, ay, aw, ah} = inner(s, s.pointer)
      others = for {id, o} <- s.windows, id != win.id, o.rect, not o.hidden, do: o.rect
      {fx, fy} = {max(aw - w, 0), max(ah - h, 0)}

      spots =
        for j <- [4, 2, 6, 0, 8],
            i <- [4, 2, 6, 0, 8],
            do: {ax + div(fx * i, 8), ay + div(fy * j, 8), w, h}

      Enum.min_by(spots, fn spot -> others |> Enum.map(&overlap(spot, &1)) |> Enum.sum() end)
    end
  end

  defp overlap({ax, ay, aw, ah}, {bx, by, bw, bh}),
    do: max(min(ax + aw, bx + bw) - max(ax, bx), 0) * max(min(ay + ah, by + bh) - max(ay, by), 0)

  defp window_at(s, at) do
    b = s.config.border

    Enum.find(s.stack, fn id ->
      win = s.windows[id]
      not win.hidden and win.rect != nil and inside?(at, grow(win.rect, b))
    end)
  end

  defp output_at(s, {px, py}) do
    s.outputs
    |> Enum.sort()
    |> Enum.min_by(
      fn {_, %{rect: {x, y, w, h}}} ->
        max(max(x - px, px - x - w), 0) + max(max(y - py, py - y - h), 0)
      end,
      fn -> {nil, nil} end
    )
    |> elem(0)
  end

  defp usable_at(s, at) do
    case output_at(s, at) do
      nil -> {0, 0, 1280, 720}
      id -> s.outputs[id].usable
    end
  end

  defp sweep({x1, y1}, {x2, y2}),
    do: {round(min(x1, x2)), round(min(y1, y2)), round(abs(x1 - x2)), round(abs(y1 - y2))}

  defp center({x, y, w, h}), do: {x + w / 2, y + h / 2}
  defp size({_, _, w, h}), do: {w, h}
  defp grow({x, y, w, h}, b), do: {x - b, y - b, w + 2 * b, h + 2 * b}
  defp inside?({px, py}, {x, y, w, h}), do: px >= x and px < x + w and py >= y and py < y + h
  defp put(s, win), do: %{s | windows: Map.put(s.windows, win.id, win)}

  defp update(s, id, fun),
    do: if(win = s.windows[id], do: put(s, fun.(win)), else: s)

  ## What the screen should look like

  def view(s) do
    c = s.config.colors
    marked = with %{asks: {:pick_window, ids}} <- s.running, do: ids, else: (_ -> [])

    windows =
      for id <- Enum.reverse(s.stack), win = s.windows[id] do
        color =
          cond do
            match?(%{op: %{was: _, id: ^id}}, s) -> c.selected
            id in marked -> c.selected
            id == s.focus -> c.focused
            true -> c.unfocused
          end

        %{
          id: id,
          rect: win.rect,
          want: win.want,
          mode: win.mode,
          glide: win.glide,
          output: win.output,
          identifier: win.identifier,
          hidden: win.hidden,
          border: if(win.mode == :maximized, do: 0, else: s.config.border),
          color: color
        }
      end

    %{
      windows: windows,
      focus: s.focus,
      focus_seq: s.focus_seq,
      op: s.op && Map.take(s.op, [:kind, :id, :edges]),
      # Takes every click while a menu is open or a window is being picked.
      desktop: if(s.menu || s.running || s.overview, do: :top, else: :bottom),
      preview: preview(s),
      box:
        if(s.box && s.box.open && !s.locked,
          do: Box.view(s.box, box_focused?(s), usable_at(s, s.box.spot), s.metrics)
        ),
      overview: if(s.overview, do: %{slots: slots(s), selected: s.overview.selected}),
      switcher: if(s.switcher, do: row(s)),
      cursor: if(s.running, do: :crosshair, else: :default),
      list: list(s),
      # Each runs as long as it is here.
      programs:
        for %{program: {:eyg, file, id}, answers: answers} <- [
              s.running,
              s.box | Map.values(s.parked)
            ] do
          %{id: id, file: file, answers: answers}
        end,
      outline: if(s.running && s.running.from, do: sweep(s.running.from, s.pointer)),
      keys:
        cond do
          s.locked -> :locked
          s.menu || s.running || s.switcher || s.overview -> :modal
          match?(%{was: _}, s.op) -> :modal
          true -> :normal
        end,
      watch_mods: if(s.switcher, do: @alt, else: 0),
      output: output_at(s, s.pointer)
    }
  end

  # Where the windows that would move, or come back, would be, with their titles.
  defp preview(%{box: %{open: true, steps: [_ | _] = steps}, locked: false} = s) do
    with {:ok, after_it} <- plan(s, steps) do
      for id <- Enum.reverse(after_it.stack),
          %{hidden: false, rect: {x, y, w, _} = rect} = win <- [after_it.windows[id]],
          was = s.windows[id],
          was.hidden or was.rect != rect do
        text = label(win)
        {lw, lh} = menu_size(s, [{text, nil}])
        title = %{kind: :title, items: [text], hover: nil, rect: {x + 8, y + 8, min(lw, w), lh}}
        %{id: id, rect: rect, title: title}
      end
    else
      _ -> []
    end
  end

  defp preview(_), do: []

  # What a plan does that does not show as a place.
  defp others(s, steps) do
    for {kind, id} <- steps, kind in [:hide, :focus], win = s.windows[id] do
      if(kind == :hide, do: "Hide ", else: "Focus ") <> label(win)
    end
  end

  defp list(%{menu: %{} = m}),
    do: %{kind: :menu, items: Enum.map(m.items, &elem(&1, 0)), hover: m.hover, rect: m.rect}

  # The title of the chosen window in the overview, below it.
  defp list(%{overview: %{selected: id}} = s) do
    with %{} = win <- s.windows[id], {x, y, w, h} = slot <- slots(s)[id] do
      text = label(win)
      {lw, lh} = menu_size(s, [{text, nil}])
      {ox, oy, ow, oh} = usable_at(s, center(slot))
      left = (x + div(w - lw, 2)) |> min(ox + ow - lw) |> max(ox)
      rect = {left, min(y + h + 8, oy + oh - lh), lw, lh}
      %{kind: :title, items: [text], hover: nil, rect: rect}
    else
      _ -> nil
    end
  end

  defp list(_), do: nil

  @doc "What to remember about windows, for when the window manager restarts."
  def snapshot(s) do
    for {id, w} <- s.windows, w.identifier, w.rect, into: %{} do
      {w.identifier,
       w
       |> Map.take([:rect, :restore, :mode, :hidden, :snap])
       |> Map.merge(%{
         rank: Enum.find_index(s.stack, &(&1 == id)),
         used: Enum.find_index(s.mru, &(&1 == id))
       })
       |> then(
         &if &1.mode == :fullscreen,
           do: %{&1 | mode: :normal, rect: w.restore || w.rect, restore: nil, snap: {nil, nil}},
           else: &1
       )}
    end
  end

  defp resort(s) do
    by = fn ids, key -> Enum.sort_by(ids, &Map.get(s.windows[&1], key, 1_000_000)) end
    s = %{s | stack: by.(s.stack, :rank), mru: by.(s.mru, :used), focus: nil}

    s
  end
end
