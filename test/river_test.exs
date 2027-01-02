defmodule Slussen.RiverTest.Case do
  use ExUnit.CaseTemplate
  alias Slussen.Test.Screen

  using do
    quote do
      import Slussen.Test.Screen
      @moduletag :river
      @moduletag timeout: 60_000
    end
  end

  def screen(opts \\ []) do
    # Socket paths must be short.
    dir =
      Path.join(
        System.get_env("SLUSSEN_TEST_DIR") || System.tmp_dir!(),
        "slussen#{System.pid()}-#{System.unique_integer([:positive])}"
      )

    s = Screen.start(dir, opts)

    ExUnit.Callbacks.on_exit(fn ->
      Screen.stop(s)
      unless System.get_env("SLUSSEN_TEST_KEEP"), do: File.rm_rf!(dir)
    end)

    s
  end
end

defmodule Slussen.RiverMouseTest do
  use ExUnit.Case, async: true
  use Slussen.RiverTest.Case
  import Slussen.RiverTest.Case, only: [screen: 0]

  test "borders, menu and Super with the mouse" do
    s = screen()
    %{rect: {x, y, w, h}} = spawn_window(s, "one")

    # Programs start at home, not where slussen runs.
    ask(s, ~s|action({:spawn, "pwd > #{s.dir}/pwd.new; mv #{s.dir}/pwd.new #{s.dir}/pwd"})|)
    wait(fn -> File.exists?("#{s.dir}/pwd") end)
    assert File.read!("#{s.dir}/pwd") == System.user_home!() <> "\n"

    # Right button on the border moves it, left resizes.
    drag(s, {x + 100, y - 2}, {x + 160, y + 48}, :right)
    wait(fn -> window(s, "one").rect == {x + 60, y + 50, w, h} end)
    {x, y} = {x + 60, y + 50}
    drag(s, {x + w + 2, y + 80}, {x + w + 122, y + 80})
    wait(fn -> match?({^x, ^y, nw, ^h} when nw > w + 100, window(s, "one").rect) end)
    {_, _, w, _} = window(s, "one").rect
    drag(s, {x - 2, y - 2}, {x - 62, y - 42})
    wait(fn -> elem(window(s, "one").rect, 2) > w + 40 end)
    {nx, ny, nw, nh} = window(s, "one").rect
    assert {nx + nw, ny + nh} == {x + w, y + h}
    assert get(s, "policy_state().op") == nil

    # Super with the left button, inside the window.
    key(s, :super, true)
    drag(s, {nx + 50, ny + 50}, {nx + 20, ny + 90})
    key(s, :super, false)
    wait(fn -> window(s, "one").rect == {nx - 30, ny + 40, nw, nh} end)

    # A press on the border that is released at once must not leave a drag on.
    {x, y, _, _} = window(s, "one").rect

    s
    |> move({x + 50, y - 2})
    |> button(:left, true)
    |> button(:left, false)
    |> move({x + 90, y + 200})

    wait(fn -> get(s, "policy_state().op") == nil end)

    # Close through the desktop menu.
    s |> move({20, 20}) |> click(:right)
    %{rect: {mx, my, _, _}} = wait(fn -> get(s, "view().list") end)
    row = get(s, "policy_state().metrics.row")
    s |> move({mx + 20, my + 2 + 7 * row + 5}) |> click()
    wait(fn -> get(s, "policy_state().running[:program]") == {:on_window, [:close]} end)
    s |> move({x + 60, y + 60}) |> click()
    wait(fn -> get(s, "policy_state().windows") == %{} end)
  end
end

defmodule Slussen.RiverKeysTest do
  use ExUnit.Case, async: true
  use Slussen.RiverTest.Case
  import Slussen.RiverTest.Case, only: [screen: 1]

  test "alt-tab, maximize, and keys while locked" do
    s = screen(config: ~s|%{terminal: "env > $XDG_RUNTIME_DIR/ran", border: 6}|)
    %{id: one} = spawn_window(s, "one")
    %{id: two} = spawn_window(s, "two")
    %{id: three} = spawn_window(s, "three")
    focus = fn -> get(s, "policy_state().focus") end
    assert focus.() == three

    # Quick taps go back and forth.
    chord(s, [:alt, :tab])
    wait(fn -> focus.() == two end)
    chord(s, [:alt, :tab])
    wait(fn -> focus.() == three end)

    # Held, nothing is decided until alt is released.
    key(s, :alt, true)
    for _ <- 1..2, d <- [true, false], do: key(s, :tab, d)
    wait(fn -> get(s, "policy_state().switcher.index") == 2 end)
    assert focus.() == three
    # Held long enough, there are pictures, and the windows stay.
    state = fn code -> get(s, ":sys.get_state(Slussen.WM) |> then(& #{code})") end

    wait(fn ->
      state.(
        "(&1.thumbs != nil and map_size(&1.thumbs.boxes) == 3 and Enum.all?(&1.thumbs.t.shots, fn {_, x} -> x.state == :ready end))"
      )
    end)

    assert state.("Enum.count(&1.windows, fn {_, w} -> w.shown end)") == 3
    Process.sleep(100)
    shot(s, "switcher")
    key(s, :alt, false)
    wait(fn -> focus.() == one end)
    wait(fn -> state.("(&1.thumbs == nil and map_size(&1.ui) == 5)") end)
    assert get(s, "policy_state().mru") == [one, three, two]

    key(s, :alt, true)
    key(s, :shift, true)
    for d <- [true, false], do: key(s, :tab, d)
    wait(fn -> get(s, "policy_state().switcher.index") == 2 end)
    for n <- [:shift, :esc], d <- [n == :esc, false], do: key(s, n, d)
    wait(fn -> get(s, "policy_state().switcher") == nil end)
    key(s, :alt, false)
    assert focus.() == one

    # Only the windows of this program, forwards and backwards.
    ids =
      "Enum.map(policy_state().switcher.order, &policy_state().windows[&1].app_id) |> Enum.uniq()"

    key(s, :alt, true)
    for d <- [true, false], do: key(s, :grave, d)
    wait(fn -> get(s, "policy_state().switcher != nil") end)
    assert [_] = get(s, ids)
    before = get(s, "policy_state().switcher.index")
    key(s, :shift, true)
    for d <- [true, false], do: key(s, :grave, d)
    wait(fn -> get(s, "policy_state().switcher.index") != before or before == 0 end)
    for n <- [:shift, :esc], d <- [n == :esc, false], do: key(s, n, d)
    wait(fn -> get(s, "policy_state().switcher") == nil end)
    key(s, :alt, false)
    assert focus.() == one

    chord(s, [:super, :f])
    wait(fn -> window(s, "one").mode == :maximized end)
    assert window(s, "one").rect == {0, 0, 1280, 720}
    # Neither a border nor the strip around it that can be dragged.
    sent = fn ->
      get(
        s,
        "Slussen.WM |> :sys.get_state() |> then(& &1.windows[#{one}]) |> then(&{elem(&1.sent.border, 0), elem(&1.deco.sent, 2)})"
      )
    end

    wait(fn -> sent.() == {0, 0} end)
    wait(fn -> get(s, "is_tuple(:sys.get_state(Slussen.WM).windows[#{one}].box)") end)
    shot(s, "maximized")

    chord(s, [:super, :shift, :f])
    wait(fn -> window(s, "one").mode == :fullscreen end)
    chord(s, [:super, :shift, :f])
    wait(fn -> window(s, "one").mode == :normal end)
    wait(fn -> sent.() == {6, 14} end)

    # Snapping, focus by direction, and undo.
    was = window(s, "one").rect
    chord(s, [:super, :ctrl, :right])
    wait(fn -> match?({x, 6, w, _} when x >= 646 and w > 600, window(s, "one").rect) end)

    wait(fn ->
      get(
        s,
        "Enum.all?(Map.values(:sys.get_state(Slussen.WM).windows), &(&1.size == {elem(&1.rect, 2), elem(&1.rect, 3)} and is_tuple(&1.box)))"
      )
    end)

    shot(s, "snapped")
    {x, _, w, _} = window(s, "one").rect
    assert x + w == 1274
    # Only a window whose size we chose is told to keep to it.
    held = fn id -> get(s, "Map.get(:sys.get_state(Slussen.WM).windows[#{id}].sent, :tiled, 0)") end
    assert {held.(one), held.(three)} == {15, 0}
    chord(s, [:super, :left])
    wait(fn -> focus.() != one end)
    chord(s, [:super, :right])
    wait(fn -> focus.() == one end)
    chord(s, [:super, :z])
    wait(fn -> window(s, "one").rect == was end)
    assert {:error, _} = get(s, "plan([{:close, #{one}}])")
    assert :ok = get(s, "plan([{:place, #{two}, {700, 300, 400, 300}}, {:focus, #{one}}])")
    wait(fn -> elem(window(s, "two").rect, 0) == 700 end)

    # The overview: pictures in place of windows, and the windows back afterwards.
    chord(s, [:super, :h])
    wait(fn -> get(s, "Enum.count(policy_state().windows, fn {_, w} -> w.hidden end)") == 1 end)
    before = focus.()
    state = fn code -> get(s, ":sys.get_state(Slussen.WM) |> then(& #{code})") end

    still? = fn ->
      state.(
        "(&1.thumbs != nil and map_size(&1.thumbs.boxes) == 3 and Enum.all?(&1.thumbs.boxes, fn {_, b} -> is_tuple(b) end))"
      )
    end

    chord(s, [:super, :grave])
    wait(still?)

    assert state.("Enum.map(&1.thumbs.t.shots, fn {_, x} -> x.state end)") == [
             :ready,
             :ready,
             :ready
           ]

    assert state.("Enum.count(&1.windows, fn {_, w} -> w.shown end)") == 0
    Process.sleep(100)
    shot(s, "overview")
    chord(s, [:esc])
    wait(fn -> state.("(&1.thumbs == nil and map_size(&1.ui) == 5)") end)
    assert state.("Enum.count(&1.windows, fn {_, w} -> w.shown end)") == 2
    assert focus.() == before
    # By clicking on one: the hidden window comes back.
    chord(s, [:super, :grave])
    wait(still?)
    {x, y, w, h} = get(s, "view().overview.slots[#{one}]")
    s |> move({x + w / 2, y + h / 2}) |> click()
    wait(fn -> state.("(&1.thumbs == nil)") end)
    assert focus.() == one
    wait(fn -> state.("Enum.count(&1.windows, fn {_, w} -> w.shown end)") == 3 end)

    # Super+R: arrows, the pointer without a button, then a click.
    {_, _, w, h} = window(s, "one").rect
    move(s, {10, 700})
    chord(s, [:super, :r])
    wait(fn -> get(s, "policy_state().op != nil") end)
    chord(s, [:right])
    wait(fn -> window(s, "one").want == {w + 48, h} end)
    # Shift moves the left edge, and the right one stays. Also with Super down, which
    # else sends it to another monitor. A terminal's size is not exactly what was asked.
    wait(fn -> elem(window(s, "one").rect, 2) > w + 30 end)
    {x1, _, w1, _} = window(s, "one").rect
    chord(s, [:shift, :left])
    wait(fn -> match?({x2, _, _, _} when x2 < x1 - 30, window(s, "one").rect) end)
    {x2, _, w2, _} = window(s, "one").rect
    assert x2 + w2 == x1 + w1
    chord(s, [:super, :shift, :right])
    wait(fn -> match?({x3, _, _, _} when x3 > x2 + 30, window(s, "one").rect) end)
    {x3, _, w3, _} = window(s, "one").rect
    assert x3 + w3 == x1 + w1
    assert get(s, "policy_state().op != nil")
    move(s, {40, 710})
    wait(fn -> match?({ww, _} when ww > w + 60, window(s, "one").want) end)
    click(s)
    wait(fn -> get(s, "policy_state().op == nil") end)
    chord(s, [:super, :r])
    wait(fn -> get(s, "policy_state().op != nil") end)
    chord(s, [:left])
    chord(s, [:esc])
    wait(fn -> get(s, "policy_state().op == nil") end)
    assert focus.() == one

    # Super+M: the same for moving.
    {x, y, w, h} = window(s, "one").rect
    move(s, {10, 700})
    chord(s, [:super, :m])
    wait(fn -> get(s, "policy_state().op != nil") end)
    chord(s, [:left])
    wait(fn -> window(s, "one").rect == {x - 48, y, w, h} end)
    move(s, {30, 700})
    wait(fn -> window(s, "one").rect == {x - 28, y, w, h} end)
    chord(s, [:return])
    wait(fn -> get(s, "policy_state().op == nil") end)

    # Another program chooses the window: here the one used before this one.
    before = Enum.at(get(s, "policy_state().mru"), 1)
    second = ~S(printf %s "$SLUSSEN_WINDOWS" | sed -n 2p | cut -f1)
    get(s, "action(#{inspect({:pick_with, second})})")
    wait(fn -> focus.() == before end)
    get(s, "action({:activate, #{one}})")

    # The list of shortcuts, with / and ? where a Swedish keyboard has them.
    help? = fn -> get(s, "match?(%{help: true}, policy_state().menu)") end
    chord(s, [:super, :shift, :seven])
    wait(help?)
    Process.sleep(200)
    shot(s, "help")
    chord(s, [:esc])
    wait(fn -> not help?.() end)
    chord(s, [:super, :shift, :plus])
    wait(help?)
    chord(s, [:super, :shift, :plus])
    wait(fn -> not help?.() end)

    # Nothing may start or close behind the lock screen.
    locker = lock(s)
    chord(s, [:super, :return])
    chord(s, [:super, :q])
    chord(s, [:super, :x])
    Process.sleep(200)
    refute File.exists?("#{s.dir}/ran")
    assert get(s, "map_size(policy_state().windows)") == 3
    send(locker, :unlock)
    wait(fn -> not get(s, "policy_state().locked") end)
    chord(s, [:super, :return])
    wait(fn -> File.exists?("#{s.dir}/ran") and File.read!("#{s.dir}/ran") =~ "PATH=" end)
    refute File.read!("#{s.dir}/ran") =~ ~r/^(MIX_ENV|SLUSSEN_(RUN|SRC|PATH)|BINDIR)=/m
    chord(s, [:super, :q])
    wait(fn -> get(s, "map_size(policy_state().windows)") == 2 end)
  end
end

defmodule Slussen.RiverHideTest do
  use ExUnit.Case, async: true
  use Slussen.RiverTest.Case
  import Slussen.RiverTest.Case, only: [screen: 1]

  test "a hidden window's picture goes to the bottom of the screen, and comes back" do
    # Slow enough to look at on the way.
    s = screen(config: "%{animation: 1500}")
    %{id: one} = spawn_window(s, "one")
    %{id: two} = spawn_window(s, "two")
    state = fn code -> get(s, ":sys.get_state(Slussen.WM) |> then(& #{code})") end
    shown = fn id -> state.("&1.windows[#{id}].shown") end
    done = fn -> state.("(&1.thumbs == nil and map_size(&1.ui) == 5)") end
    # Where the picture is, once there is a real one.
    at = fn id ->
      state.("(case &1.ui[{:thumb, #{id}}] do %{sent: %{picture: _, rect: r}} -> r; _ -> nil end)")
    end

    wait(fn -> shown.(one) and shown.(two) end)
    Process.sleep(1600)
    {x, y, w, h} = window(s, "two").rect

    chord(s, [:super, :h])
    {_, y1, w1, _} = wait(fn -> at.(two) end)
    assert y1 >= y and w1 <= w
    refute shown.(two)
    assert shown.(one)
    # Only the window that needs one has its picture taken.
    assert state.("map_size(&1.thumbs.t.shots)") == 1
    shot(s, "hiding")
    wait(fn -> match?({_, y2, w2, _} when y2 > y1 and w2 < w / 2, at.(two)) end)

    # Turned around halfway, it goes back from where it is.
    chord(s, [:super, :shift, :h])
    wait(fn -> match?({_, _, w3, _} when w3 > w / 2, at.(two)) end)
    wait(done)
    assert shown.(two)
    assert window(s, "two").rect == {x, y, w, h}

    # Undo brings it back in front of the other one, where its picture ends.
    chord(s, [:super, :h])
    wait(fn -> at.(two) end)
    assert get(s, "policy_state().focus") == one
    chord(s, [:super, :z])
    wait(done)
    assert shown.(two)
    assert get(s, "policy_state().focus") == two
    assert state.("List.last(for {:window, id} <- &1.order, do: id)") == two

    # Until its picture is there all of it stays in front, though the other one was raised.
    seen =
      get(s, """
      action(:hide)
      for _ <- 1..200, w = :sys.get_state(Slussen.WM), w.thumbs[:pending][#{two}],
        do: {List.last(for {:window, id} <- w.order, do: id), w.windows[#{two}].sent.clip}
      """)

    assert Enum.uniq(seen) == [{two, {0, 0, 0, 0}}]
    wait(fn -> at.(two) end)
    chord(s, [:super, :shift, :h])
    wait(done)

    # Two at once, and then one of them back from nothing.
    chord(s, [:super, :h])
    chord(s, [:super, :h])
    wait(fn -> at.(one) && at.(two) end)
    wait(done)
    refute shown.(one) or shown.(two)
    get(s, "action({:activate, #{two}})")
    {_, _, w4, _} = wait(fn -> at.(two) end)
    assert w4 < w
    refute shown.(two)
    wait(done)
    assert shown.(two)

    # The overview takes over from a window on its way.
    chord(s, [:super, :h])
    wait(fn -> at.(two) end)
    chord(s, [:super, :grave])
    wait(fn -> state.("(&1.thumbs != nil and &1.thumbs.kind == :overview)") end)
    chord(s, [:esc])
    wait(done)
    refute shown.(two)

    # Without pictures, a plain card moves instead.
    globals = state.("&1.globals")

    set = fn globals ->
      get(
        s,
        ":sys.replace_state(Slussen.WM, &%{&1 | globals: #{inspect(globals, limit: :infinity)}}) && :ok"
      )
    end

    set.(Map.reject(globals, fn {_, {i, _}} -> i == "ext_foreign_toplevel_list_v1" end))
    get(s, "action({:activate, #{two}})")
    wait(fn -> state.("match?(%{sent: %{color: _}}, &1.ui[{:thumb, #{two}}])") end)
    wait(done)
    assert shown.(two)
    set.(globals)

    # One that is closed on its way leaves nothing behind.
    get(s, "action({:activate, #{one}})")
    wait(fn -> at.(one) end)
    get(s, "action(:close)")
    wait(fn -> get(s, "map_size(policy_state().windows)") == 1 end)
    wait(done)
  end
end

defmodule Slussen.RiverInteractionTest do
  use ExUnit.Case, async: true
  use Slussen.RiverTest.Case
  import Slussen.RiverTest.Case, only: [screen: 1]

  test "sweeping out a new window, and swapping two, from the menu" do
    # The terminal is one that the test knows the title of.
    s = screen(config: ~s|%{terminal: "foot --config=/dev/null --title=new sleep 1000"}|)

    choose = fn item ->
      get(s, "action(:menu)")
      list = wait(fn -> get(s, "view().list") end)
      row = get(s, "policy_state().metrics.row")
      {x, y, _, _} = list.rect
      i = Enum.find_index(list.items, &(&1 == item))
      s |> move({x + 20, y + 2 + i * row + 5}) |> click()
      wait(fn -> get(s, "policy_state().running != nil") end)
    end

    move(s, {600, 300})
    choose.("New")
    drag(s, {50, 60}, {450, 360})
    wait(fn -> window(s, "new")[:rect] end)
    assert {50, 60, w, h} = window(s, "new").rect
    assert w in 370..400 and h in 270..300

    get(s, "plan([{:place, #{window(s, "new").id}, {50, 60, 400, 300}}])")
    %{id: two} = spawn_window(s, "two")
    get(s, "plan([{:place, #{two}, {700, 100, 500, 400}}])")
    settled = fn title -> window(s, title).rect end
    wait(fn -> match?({700, 100, w, _} when w > 460, settled.("two")) end)

    choose.("Swap")
    s |> move({100, 100}) |> click()
    wait(fn -> get(s, "policy_state().running.answers") == [window(s, "new").id] end)
    s |> move({800, 200}) |> click()
    wait(fn -> get(s, "policy_state().running == nil") end)
    wait(fn -> match?({700, 100, w, _} when w > 460, settled.("new")) end)
    wait(fn -> match?({50, 60, w, _} when w in 370..400, settled.("two")) end)
  end
end

defmodule Slussen.RiverEygTest do
  use ExUnit.Case, async: true
  use Slussen.RiverTest.Case
  import Slussen.RiverTest.Case, only: [screen: 1]

  test "swapping two windows with a program in EYG" do
    s = screen(config: "%{}")
    %{id: one} = spawn_window(s, "one")
    %{id: two} = spawn_window(s, "two")
    get(s, "plan([{:place, #{one}, {50, 60, 400, 300}}, {:place, #{two}, {700, 100, 500, 400}}])")
    wait(fn -> match?({700, 100, w, _} when w > 460, window(s, "two").rect) end)
    wait(fn -> match?({50, 60, w, _} when w in 370..400, window(s, "one").rect) end)
    program = fn -> get(s, ":sys.get_state(Slussen.WM).program") end
    asks = fn -> get(s, "policy_state().running[:asks]") end
    swap = ~s|action({:eyg, "#{File.cwd!()}/priv/eyg/swap.eyg"})|

    get(s, swap)
    wait(fn -> asks.() == {:pick_window, []} end)
    chord(s, [:esc])
    wait(fn -> program.() == nil end)

    get(s, swap)
    wait(fn -> asks.() == {:pick_window, []} end)
    s |> move({100, 100}) |> click()
    wait(fn -> asks.() == {:pick_window, [one]} end)
    s |> move({800, 200}) |> click()
    wait(fn -> program.() == nil end)
    wait(fn -> match?({700, 100, w, _} when w > 460, window(s, "one").rect) end)
    wait(fn -> match?({50, 60, w, _} when w in 370..400, window(s, "two").rect) end)
  end
end

defmodule Slussen.RiverAskTest do
  use ExUnit.Case, async: true
  use Slussen.RiverTest.Case
  import Slussen.RiverTest.Case, only: [screen: 1]

  test "a model writes a program, and it is saved" do
    code = """
    match perform Desktop({}) {
      Error(reason) -> { reason }
      Ok({windows}) -> {
        let steps = !list_fold(windows, [], (w, steps) -> {
          match !equal(w.title, "one") {
            True(_) -> { [Place({window: w.window, rect: {x: 700, y: 100, width: 500, height: 400}}), ..steps] }
            False(_) -> { steps }
          }
        })
        match perform Plan(steps) { Ok(_) -> { "" } Error(reason) -> { reason } }
      }
    }
    """

    wide = String.replace(code, "width: 500", "width: 600")
    answers = ["To the right.\n```eyg\n#{code}```", "Wider.\n```eyg\n#{wide}```"]
    url = Slussen.Test.Model.start(answers)

    s =
      screen(
        config: """
        %{model: %{url: "#{url}", name: "m", key: {:command, "printf k3; echo y"}}, prompt: "not used any more",
          keys: %{"super+z" => :undo, "super+h" => :ask}}
        """
      )

    %{id: one} = spawn_window(s, "one")
    get(s, "plan([{:place, #{one}, {50, 60, 400, 300}}])")
    there = fn -> match?({700, 100, w, _} when w > 560, window(s, "one").rect) end
    wait(fn -> match?({50, 60, w, _} when w in 370..400, window(s, "one").rect) end)

    box = fn -> get(s, "view().box") end
    line = fn -> get(s, "{policy_state().box.before, policy_state().box.wait}") end
    chord(s, [:super, :h])

    wait(fn ->
      box.() && line.() == {"", :line} &&
        get(s, "Map.get(:sys.get_state(Slussen.WM), :keyboard, %{})[:map] != nil")
    end)

    # In the corner, and it has the keyboard.
    assert %{rect: {x, y, _, _}, focused: true} = box.()
    assert x in 0..30 and y in 0..30

    for keys <- [[:h], [:å], [:altgr, :two], [:altgr, :shift, :two], [:x], [:backspace]],
        do: chord(s, keys)

    wait(fn -> line.() == {"hå@~", :line} end)
    # Held down.
    key(s, :m, true)
    wait(fn -> elem(line.(), 0) =~ "mmm" end)
    key(s, :m, false)
    chord(s, [:ctrl, :w])
    for keys <- [[:h], [:å]], do: chord(s, keys)
    wait(fn -> line.() == {"hå", :line} end)
    chord(s, [:return])

    assert [%{rect: {700, 100, 500, 400}}] = wait(fn -> get(s, "view().preview") |> some() end)
    assert_receive {:asked, headers, %{"messages" => [_, %{"content" => "hå\n" <> _}]}}
    assert headers =~ "Bearer k3y"
    # The boxes are there, and the window has not moved.
    ui =
      "Map.keys(:sys.get_state(Slussen.WM).ui) -- [:desktop, :ghost, :outline, :list, :shade, :box]"

    wait(fn -> Enum.sort(get(s, ui)) == [plan: one, plan_title: one] end)
    assert {50, 60, _, _} = window(s, "one").rect
    # The box is above them.
    order = get(s, ":sys.get_state(Slussen.WM).order")
    assert [:box | below] = Enum.reverse(order)
    assert {:plan, one} in below and {:plan_title, one} in below
    wait(fn -> line.() == {"", :line} end)
    assert ["> hå", "To the right.", :separator | _] = box.().items
    if System.get_env("SLUSSEN_TEST_KEEP"), do: shot(s, "box")

    # The program can be read first.
    chord(s, [:tab])
    wait(fn -> line.() == {"", :line} and get(s, "policy_state().box.page") == code end)
    assert "match perform Desktop({}) {" == hd(box.().items)
    if System.get_env("SLUSSEN_TEST_KEEP"), do: shot(s, "source")
    chord(s, [:down])
    chord(s, [:tab])
    wait(fn -> line.() == {"", :line} and get(s, "policy_state().box.page") == nil end)
    assert ["> hå" | _] = box.().items

    # The window can be used meanwhile, and a click on the box gives it the keyboard again.
    s |> move({100, 300}) |> click()
    wait(fn -> box.().focused == false end)
    chord(s, [:x])
    s |> move({x + 50, y + 20}) |> click()
    wait(fn -> box.().focused end)
    assert line.() == {"", :line}

    chord(s, [:z])
    chord(s, [:return])
    wait(fn -> match?([%{rect: {700, 100, 600, 400}}], get(s, "view().preview")) end)
    assert_receive {:asked, _, %{"messages" => [_, first, model, second]}}
    refute first["content"] =~ "desktop"
    assert model["content"] =~ "To the right."
    assert "z\n" <> _ = second["content"]
    wait(fn -> line.() == {"", :line} end)

    chord(s, [:return])
    wait(there)
    wait(fn -> get(s, ui) == [] and box.() == nil end)
    code = wide

    # Opened again it goes on, until one starts over.
    wait(fn -> line.() == {"", :line} end)
    chord(s, [:super, :h])
    wait(fn -> box.() && box.().focused end)
    assert "Done." in box.().items and "> hå" in box.().items
    if System.get_env("SLUSSEN_TEST_KEEP"), do: shot(s, "again")
    chord(s, [:ctrl, :n])
    wait(fn -> line.() == {"", :line} and get(s, "policy_state().box.lines") == [] end)
    chord(s, [:esc])
    wait(fn -> box.() == nil end)

    # Save and Tell.
    chord(s, [:super, :s])
    wait(fn -> File.exists?("#{s.dir}/ha-z.eyg") end)
    get(s, "plan([{:place, #{one}, {50, 60, 400, 300}}])")
    wait(fn -> not there.() end)
    File.write!("#{s.dir}/hide.eyg", "// zebra\n\n\"\"")
    File.touch!("#{s.dir}/hide.eyg", 1)
    listed = fn rows -> fn -> box.() && Enum.slice(box.().items, 2, length(rows)) == rows end end
    chord(s, [:super, :t])
    wait(listed.(["hå, z", "zebra"]))
    # Write to find, and delete.
    chord(s, [:z])
    wait(fn -> "> z|" in box.().items end)
    if System.get_env("SLUSSEN_TEST_KEEP"), do: shot(s, "tell")
    wait(listed.(["hå, z", "zebra"]))
    chord(s, [:down])
    wait(fn -> box.().hover == 3 end)
    chord(s, [:delete])
    wait(fn -> box.() && "It is in the trash now." in box.().items end)
    assert File.exists?("#{s.dir}/data/Trash/files/hide.eyg")
    refute File.exists?("#{s.dir}/hide.eyg")
    wait(listed.(["hå, z", :separator]))
    chord(s, [:return])
    wait(there)
    wait(fn -> box.() == nil end)

    # And with a click.
    get(s, "plan([{:place, #{one}, {50, 60, 400, 300}}])")
    wait(fn -> not there.() end)
    chord(s, [:super, :t])
    wait(listed.(["hå, z"]))
    {x, y, _, _} = box.().rect
    s |> move({x + 50, y + 2 + 2 * 24 + 10}) |> click()
    wait(there)
    wait(fn -> box.() == nil end)
    File.rm!("#{s.dir}/ha-z.eyg")

    assert {:ok, {:eyg, file}} = get(s, ~s|save("right")|)
    assert file == "#{s.dir}/right.eyg"
    assert File.read!(file) == "// hå\n// z\n" <> "\n" <> code
    assert {:error, "there is one" <> _} = get(s, ~s|save("right")|)
    assert {:error, _} = get(s, ~s|save("../x")|)

    # It runs without a model.
    get(s, "plan([{:place, #{one}, {50, 60, 400, 300}}])")
    wait(fn -> not there.() end)
    get(s, "action({:eyg, \"#{file}\"})")
    wait(there)

    # The key is not where it could end up in the log.
    refute get(s, "inspect(:sys.get_state(Slussen.WM), limit: :infinity) =~ \"k3y\"")
    refute File.read!("#{s.dir}/slussen.log") =~ "k3y"
  end

  defp some([]), do: nil
  defp some(list), do: list
end

defmodule Slussen.RiverColorsTest do
  use ExUnit.Case, async: true
  use Slussen.RiverTest.Case
  import Slussen.RiverTest.Case, only: [screen: 1]

  test "the shade and the box for a new window, from the settings" do
    s =
      screen(
        config: """
        %{colors: %{light: %{shade: 0xFF0000, outline: 0x00FF00}},
          opacity: %{overview_shade: 0.6, switcher_shade: 0.2, outline: 0.4}}
        """
      )

    spawn_window(s, "one")
    spawn_window(s, "two")
    # Premultiplied.
    color = fn key -> get(s, ":sys.get_state(Slussen.WM).ui[#{inspect(key)}].sent[:color]") end

    get(s, "action(:overview)")
    wait(fn -> get(s, ":sys.get_state(Slussen.WM).ui[:shade][:sent] != nil") end)
    assert color.(:shade) == {153, 0, 0, 153}
    get(s, "action(:cancel)")
    wait(fn -> get(s, ":sys.get_state(Slussen.WM).thumbs == nil") end)

    key(s, :alt, true)
    for d <- [true, false], do: key(s, :tab, d)
    wait(fn -> get(s, "match?(%{kind: :switcher}, :sys.get_state(Slussen.WM).thumbs)") end)
    wait(fn -> color.(:shade) == {51, 0, 0, 51} end)
    key(s, :alt, false)

    # Sweeping out a new window.
    get(s, "action(:new)")
    s |> move({10, 10}) |> button(:left, true) |> move({300, 200})
    wait(fn -> color.(:outline) == {0, 102, 0, 102} end)

    # Dark and light, with a menu open meanwhile.
    get(s, "action(:cancel)")
    button(s, :left, false)

    border = fn title ->
      get(
        s,
        "Slussen.Anim.target(:sys.get_state(Slussen.WM).windows[#{window(s, title).id}].color)"
      )
    end

    colors = fn key -> get(s, ":sys.get_state(Slussen.WM).config.colors.#{key}") end

    [front, back] =
      if get(s, "policy_state().focus") == window(s, "one").id, do: ~w(one two), else: ~w(two one)

    assert {border.(front), border.(back)} == {{0x55, 0xAA, 0xAA}, {0x9E, 0xEE, 0xEE}}
    get(s, "action(:menu)")
    get(s, "send(Slussen.WM, {:desktop_mode, :dark}) && :ok")
    wait(fn -> border.(front) == {0x66, 0xBB, 0xBB} end)
    assert border.(back) == {0x2C, 0x50, 0x50}
    assert get(s, "policy_state().menu != nil")
    assert get(s, "elem(:sys.get_state(Slussen.WM).ui.list.sent.content, 4).menu_bg") == 0x182018
    Process.sleep(300)
    shot(s, "dark")
    # What is asked for goes before what the desktop says.
    get(s, "mode(:light)")
    wait(fn -> border.(front) == {0x55, 0xAA, 0xAA} end)
    get(s, "mode(:auto)")
    wait(fn -> border.(front) == {0x66, 0xBB, 0xBB} end)
    # And the file goes before that, with colors of its own.
    File.write!("#{s.dir}/config.exs", "%{mode: :light, colors: %{light: %{shade: 1}}}")
    wait(fn -> colors.(:shade) == 1 end)
    assert border.(front) == {0x55, 0xAA, 0xAA}

    File.write!(
      "#{s.dir}/config.exs",
      "%{mode: :dark, colors: %{light: %{shade: 1}, dark: %{menu_fg: 2}}}"
    )

    wait(fn -> colors.(:menu_fg) == 2 end)
    assert colors.(:shade) == 0
    get(s, "action(:cancel)")
    get(s, "action(:new)")
    s |> move({10, 10}) |> button(:left, true) |> move({300, 200})

    # With a config from before there were such settings.
    get(
      s,
      ":sys.replace_state(Slussen.WM, &%{&1 | config: Map.delete(&1.config, :opacity)}) && :ok"
    )

    move(s, {310, 200})
    wait(fn -> match?({a, _, _, a} when a in 76..77, color.(:outline)) end)
  end
end

defmodule Slussen.RiverReloadTest do
  use ExUnit.Case, async: true
  use Slussen.RiverTest.Case
  import Slussen.RiverTest.Case, only: [screen: 1]

  @tag timeout: 120_000
  test "code, config and crashes, with windows open" do
    src = Path.join(System.tmp_dir!(), "slussen-src-#{System.pid()}")
    File.mkdir_p!(src)

    for f <- ~w(lib priv mix.exs mix.lock deps _build/prod),
        do:
          (
            File.mkdir_p!(Path.dirname("#{src}/#{f}"))
            File.cp_r!(f, "#{src}/#{f}")
          )

    on_exit(fn -> File.rm_rf!(src) end)
    s = screen(source: src)
    spawn_window(s, "one")
    spawn_window(s, "two")
    chord(s, [:super, :h])
    os_pid = get(s, "System.pid()")
    policy = "#{src}/lib/slussen/policy.ex"
    original = File.read!(policy)

    open = fn ->
      get(s, "action(:menu)")
      wait(fn -> get(s, "view().list") end).items
    end

    assert hd(open.()) == "New"
    get(s, "action(:cancel)")

    # The copy is compiled in full once, since its files are in another place.
    assert {:ok, _} = get(s, "reload()")
    assert {:ok, []} = get(s, "reload()")

    # New code, same program, same windows.
    File.write!(policy, String.replace(original, ~s({"New", :new}), ~s({"Fresh", :new})))
    assert {:ok, [Slussen.Policy]} = get(s, "reload()")
    assert hd(open.()) == "Fresh"
    get(s, "action(:cancel)")
    assert get(s, "System.pid()") == os_pid
    assert window(s, "two").hidden

    # New defaults are used too, and the old ones after going back.
    config = "#{src}/lib/slussen/config.ex"
    defaults = File.read!(config)
    File.write!(config, String.replace(defaults, "border: 4,", "border: 7,"))
    assert {:ok, [Slussen.Config]} = get(s, "reload()")
    wait(fn -> get(s, "hd(view().windows).border") == 7 end)
    assert get(s, "rollback()") == :ok
    wait(fn -> get(s, "hd(view().windows).border") == 4 end)
    File.write!(config, defaults)
    assert {:ok, _} = get(s, "reload()")

    # Code that does not compile changes nothing.
    File.write!(policy, original <> "\nend")
    assert {:error, _} = get(s, "reload()")
    assert hd(open.()) == "Fresh"
    get(s, "action(:cancel)")

    # Code that crashes is taken out again.
    File.write!(
      policy,
      String.replace(
        original,
        "defp open_menu(s, {x, y} = at, held?) do",
        "defp open_menu(s, {x, y} = at, held?) do\n    raise \"oops\""
      )
    )

    assert {:ok, _} = get(s, "reload()")
    get(s, "action(:menu)")
    wait(fn -> File.read!("#{s.dir}/slussen.log") =~ "going back" end)
    Process.sleep(100)
    assert hd(open.()) == "Fresh"
    get(s, "action(:cancel)")

    # Config, on save.
    File.write!("#{s.dir}/config.exs", "%{border: 9}")
    wait(fn -> get(s, "hd(view().windows).border") == 9 end)
    File.write!("#{s.dir}/config.exs", "%{border: ")
    Process.sleep(1300)
    assert get(s, "hd(view().windows).border") == 9

    # A part that is missing, as after a reload that brought it, is started.
    get(s, """
    [sup | _] = Process.info(Process.whereis(Slussen.WM), :dictionary) |> elem(1) |> Keyword.get(:"$ancestors")
    Supervisor.terminate_child(sup, Slussen.Appearance)
    Supervisor.delete_child(sup, Slussen.Appearance)
    """)

    assert get(s, "Process.whereis(Slussen.Appearance) == nil")
    get(s, "send(Slussen.WM, :code_changed) && :ok")
    wait(fn -> get(s, "Process.whereis(Slussen.Appearance) != nil") end)

    # The window manager dies, in part and then entirely. Meanwhile river has the
    # windows draw title bars, which must be gone again: foot then needs less height.
    hints = window(s, "one").hints
    settled = fn -> wait(fn -> window(s, "one").hints == hints end) end
    before = {window(s, "one").rect, window(s, "two").rect}
    Process.sleep(400)
    ask(s, "Process.exit(Process.whereis(Slussen.WM), :kill)")
    wait(fn -> match?({:ok, "2"}, ask(s, "map_size(policy_state().windows)")) end)
    assert {window(s, "one").rect, window(s, "two").rect} == before
    assert window(s, "two").hidden
    settled.()
    Process.sleep(400)
    System.cmd("kill", ["-9", os_pid])
    wait(fn -> match?({:ok, "2"}, ask(s, "map_size(policy_state().windows)")) end)
    assert {window(s, "one").rect, window(s, "two").rect} == before
    assert window(s, "two").hidden
    settled.()
    refute get(s, "System.pid()") == os_pid
  end
end
