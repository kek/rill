defmodule Slussen.PolicyTest do
  use ExUnit.Case, async: true
  alias Slussen.Policy

  @left 0x110
  @right 0x111

  defp run(s, events) do
    Enum.reduce(events, {s, []}, fn e, {s, effects} ->
      {s, new} = Policy.handle(s, e)
      # Every state must be showable.
      Policy.view(s)
      {s, effects ++ new}
    end)
  end

  defp go(s, events), do: elem(run(s, List.wrap(events)), 0)

  defp desk,
    do:
      go(
        Policy.new(Slussen.Config.in_mode(Slussen.Config.defaults(), :light)),
        {:output, 1, {0, 0, 1000, 800}, {0, 30, 1000, 770}}
      )

  defp add(s, id, opts \\ []) do
    attrs =
      Map.merge(
        %{identifier: "w#{id}", title: "w#{id}", app_id: "x", parent: nil, hints: {0, 0, 0, 0}},
        Map.new(opts)
      )

    go(s, [{:new, id, attrs}, {:size, id, 200, 100}])
  end

  defp three, do: desk() |> add(1) |> add(2) |> add(3)
  defp key(s, a), do: go(s, {:key, a})

  test "a window that asks to come forward gets the focus, hidden or not" do
    s = three() |> go({:request, 1, :activate})
    assert {s.focus, hd(s.stack), hd(s.mru)} == {1, 1, 1}
    s = s |> go({:request, 2, :minimize}) |> go({:request, 2, :activate})
    assert {s.focus, s.windows[2].hidden} == {2, false}
    # While switching with alt-tab, as when a new window opens.
    s = s |> key({:cycle, 1}) |> go({:request, 3, :activate})
    assert {s.focus, s.switcher} == {3, nil}
    assert go(s, {:request, 99, :activate}) == s
  end

  test "alt-tab goes back and forth between the last two windows" do
    s = three()
    assert s.focus == 3
    s = s |> key({:cycle, 1}) |> go({:mods, 0})
    assert {s.focus, s.mru} == {2, [2, 3, 1]}
    s = s |> key({:cycle, 1}) |> go({:mods, 0})
    assert {s.focus, s.mru} == {3, [3, 2, 1]}
  end

  test "holding alt walks the order without changing it" do
    s = three() |> key({:cycle, 1}) |> key({:cycle, 1})
    assert {s.focus, s.mru, s.stack} == {3, [3, 2, 1], [3, 2, 1]}
    # Only the pictures show what is chosen; the windows stay as they are.
    assert Policy.view(s).switcher.selected == 1
    assert Enum.map(Policy.view(s).windows, & &1.id) == [1, 2, 3]
    # Another modifier changing is not letting go of alt.
    s = go(s, {:mods, 8})
    assert s.switcher
    s = go(s, {:mods, 0})
    assert {s.focus, s.mru} == {1, [1, 3, 2]}
  end

  test "alt-tab goes round, backwards too, and escape changes nothing" do
    s = three()
    assert (s |> key({:cycle, -1}) |> go({:mods, 0})).focus == 1

    assert (s |> key({:cycle, 1}) |> key({:cycle, 1}) |> key({:cycle, 1}) |> go({:mods, 0})).focus ==
             3

    s = s |> key({:cycle, 1}) |> key(:cancel) |> go({:mods, 0})
    assert {s.focus, s.mru, s.switcher} == {3, [3, 2, 1], nil}
  end

  test "a window that closes while switching is skipped" do
    s = three() |> key({:cycle, 1}) |> go({:closed, 2}) |> go({:mods, 0})
    assert s.focus == 1
    s = three() |> key({:cycle, 1}) |> key({:cycle, 1}) |> go({:closed, 3}) |> go({:mods, 0})
    assert s.focus == 1
    s = desk() |> add(1) |> key({:cycle, 1}) |> go({:closed, 1}) |> go({:mods, 0})
    assert {s.focus, s.switcher} == {nil, nil}
  end

  test "hidden windows come last in alt-tab, and come back when chosen" do
    s = three() |> key(:hide)
    assert {s.focus, s.mru} == {2, [2, 1, 3]}
    s = s |> key({:cycle, -1}) |> go({:mods, 0})
    assert {s.focus, s.windows[3].hidden} == {3, false}
  end

  test "going through the windows of the focused program only" do
    s = desk() |> add(1) |> add(2, app_id: "y") |> add(3) |> add(4, app_id: "y") |> add(5)
    a = key(s, {:cycle_app, 1})
    assert Map.keys(Policy.view(a).switcher.slots) == [1, 3, 5]
    a = go(a, {:mods, 0})
    assert {a.focus, a.mru} == {3, [3, 5, 4, 2, 1]}
    # A quick tap goes back again.
    assert (a |> key({:cycle_app, 1}) |> go({:mods, 0})).focus == 5
    assert (s |> key({:cycle_app, -1}) |> go({:mods, 0})).focus == 1
    # Alt+Tab, once started, keeps to the windows it started with.
    assert (s |> key({:cycle, 1}) |> key({:cycle_app, 1}) |> go({:mods, 0})).focus == 3
    assert (s |> key({:cycle_app, 1}) |> key({:cycle, 1}) |> go({:mods, 0})).focus == 1
  end

  test "a window alone in its program, of no known program, or none focused" do
    s = three() |> add(4, app_id: "y")
    assert (s |> key({:cycle_app, 1}) |> go({:mods, 0})).focus == 4
    s = desk() |> add(1, app_id: nil) |> add(2, app_id: nil)
    assert (s |> key({:cycle_app, 1}) |> go({:mods, 0})).focus == 2
    s = three() |> key(:hide) |> key(:hide) |> key(:hide)
    assert {s.focus, key(s, {:cycle_app, 1}).switcher} == {nil, nil}
  end

  test "with every window hidden, alt-tab brings back the last one hidden" do
    s = desk() |> add(1) |> add(2) |> key(:hide) |> key(:hide)
    assert s.focus == nil
    assert (s |> key({:cycle, 1}) |> go({:mods, 0})).focus == 1
  end

  test "hidden windows come back in the opposite order" do
    s = three() |> add(4) |> key(:hide) |> key(:hide)
    assert {s.focus, s.mru} == {2, [2, 1, 3, 4]}
    s = key(s, :unhide)
    assert {s.focus, s.windows[4].hidden} == {3, true}
    s = key(s, :unhide)
    assert {s.focus, s.mru} == {4, [4, 3, 2, 1]}
  end

  test "closing focuses the previously used window" do
    s = three() |> go({:interact, 1}) |> go({:closed, 1})
    assert s.focus == 3
  end

  test "dialogs stay above their window" do
    s = desk() |> add(1) |> add(2, parent: 1) |> add(3) |> go({:interact, 1})
    assert s.stack == [2, 1, 3]
    s = go(s, [{:interact, 3}, {:interact, 2}])
    assert s.stack == [2, 1, 3]
  end

  test "dragging the top left corner keeps the opposite one in place" do
    s = desk() |> add(1)
    {x, y, w, h} = s.windows[1].rect
    s = go(s, [{:border_press, 1, 1 + 4, @left}, {:op_delta, -50, -20}])
    assert s.windows[1].want == {w + 50, h + 20}
    # It rounds to whole characters, and may answer after the button is released.
    s = go(s, [:op_release, {:size, 1, w + 45, h + 15}])
    assert s.windows[1].rect == {x - 45, y - 15, w + 45, h + 15}
  end

  test "resizing respects the window's limits" do
    s =
      desk()
      |> add(1, hints: {150, 90, 300, 0})
      |> go([{:border_press, 1, 2 + 8, @left}, {:op_delta, -500, -500}])

    assert s.windows[1].want == {150, 90}
    assert go(s, {:op_delta, 500, 500}).windows[1].want == {300, 600}
  end

  test "right button on the border moves" do
    s = desk() |> add(1)
    {x, y, w, h} = s.windows[1].rect
    s = go(s, [{:border_press, 1, 1, @right}, {:op_delta, 30, 40}, :op_release])
    assert {s.windows[1].rect, s.op} == {{x + 30, y + 40, w, h}, nil}
  end

  test "maximize fills all but the bar, without a border, and goes back" do
    s = desk() |> add(1)
    was = s.windows[1].rect
    border = fn s -> hd(Policy.view(s).windows).border end
    assert border.(s) == 4
    s = key(s, :maximize)
    assert {s.windows[1].rect, border.(s)} == {{0, 30, 1000, 770}, 0}
    s = s |> go({:size, 1, 990, 760}) |> key(:fullscreen) |> key(:fullscreen)
    assert {s.windows[1].mode, s.windows[1].rect} == {:normal, was}
    assert border.(s) == 4
  end

  test "dragging a maximized window restores it under the pointer" do
    s =
      desk() |> add(1) |> key(:maximize) |> go([{:pointer, 500, 32}, {:border_press, 1, 1, @right}])

    s = go(s, [{:op_delta, 10, 10}, {:op_delta, 20, 20}])
    {x, _, w, _} = s.windows[1].rect
    assert s.windows[1].mode == :normal and w == 200 and 520 >= x and 520 <= x + w
  end

  test "Save" do
    s = desk()
    assert {^s, [{:say, _}]} = Policy.action(s, :save)
    program = %{text: "left", code: "x"}
    assert {_, [{:save, ^program}]} = Policy.action(%{s | agreed: program}, :save)
    locked = go(s, {:locked, true})
    for a <- [:save, :tell], do: assert({^locked, []} = Policy.action(locked, a))
  end

  test "Tell: a list to find in, choose from and delete in" do
    ask = fn s, request ->
      {:eyg, _, id} = s.box.program
      run(s, [{:program, id, {:ask, length(s.box.answers) + 1, request}}])
    end

    saved =
      for {n, t} <- [a: "Browser left", b: "Terminals", c: "Left half"],
          do: %{name: "#{n}", text: t}

    choose = {:choose, %{items: saved, choose: "do it", delete: "to the trash"}}

    s = key(three(), :tell)
    assert {:eyg, {:own, "tell.eyg"}, id} = s.box.program
    assert {s, [{:work, ^id, 1, {:saved, nil}}]} = ask.(s, {:saved, nil})
    # What is typed before the list is there counts.
    s = s |> go({:box, :return}) |> go({:program, id, {:answer, 1, saved}})
    {s, []} = ask.(s, choose)
    items = fn s -> Policy.view(s).box.items end
    marked = fn s -> Enum.at(items.(s), Policy.view(s).box.hover) end

    assert ["> |", :separator, "Browser left", "Terminals", "Left half", :separator, foot] =
             items.(s)

    assert foot == "Return: do it  Delete: to the trash  Escape: close"
    assert marked.(s) == "Browser left"

    down = go(s, {:box, :down})
    assert marked.(down) == "Terminals"
    assert marked.(Enum.reduce(1..9, s, fn _, s -> go(s, {:box, :down}) end)) == "Left half"
    assert marked.(go(down, {:box, :page_up})) == "Browser left"

    left = go(down, {:box, {:text, "lft"}})
    assert ["> lft|", :separator, one, two, :separator, _] = items.(left)
    assert {Enum.sort([one, two]), marked.(left)} == {["Browser left", "Left half"], one}
    none = go(left, {:box, {:text, "zz"}})
    assert ["> lftzz|", :separator, "Nothing like that", _] = items.(none)
    assert Policy.view(none).box.hover == nil
    for key <- [:return, :delete, :up, :down], do: assert(go(none, {:box, key}).box.wait == :choose)

    # Delete is also for what is written.
    back = left |> go({:box, :home}) |> go({:box, :delete})
    assert {back.box.after, back.box.wait} == {"ft", :choose}
    deleted = go(down, {:box, :delete})
    assert List.last(deleted.box.answers) == {:delete, "b"}
    assert {trash, [{:work, ^id, 3, {:trash, "b"}}]} = ask.(deleted, {:trash, "b"})
    trash = go(trash, {:program, id, {:answer, 3, :ok}})
    {fewer, []} = ask.(trash, {:choose, %{elem(choose, 1) | items: List.delete_at(saved, 1)}})
    assert marked.(fewer) == "Left half"

    # Return, or a click.
    chosen = go(down, {:box, :return})
    assert List.last(chosen.box.answers) == {:chosen, "b"}
    {x, y, _, _} = Policy.view(s).box.rect
    press = fn s, row -> s |> go({:pointer, x + 20, y + 2 + row * 24 + 9}) |> go({:box, :focus}) end
    assert List.last(press.(s, 4).box.answers) == {:chosen, "c"}
    for row <- [0, 1, 5, 6], do: assert(press.(s, row).box.wait == :choose)

    # Only what is in the list can be run or deleted.
    for kind <- [:run, :trash] do
      {no, []} = ask.(chosen, {kind, "/etc/passwd"})
      assert {:error, _} = List.last(no.box.answers)
    end

    {ran, []} = ask.(chosen, {:run, "b"})
    assert %{box: nil, running: %{program: {:eyg, "b", _}}} = ran

    # It is made anew each time.
    assert go(s, {:box, :escape}).box == nil
    assert key(s, :tell).box == nil

    # More than there is room for: the marked one is seen.
    many = for i <- 1..200, do: %{name: "#{i}", text: "number #{i} " <> String.duplicate("x", 100)}
    {long, []} = ask.(s, {:choose, %{items: many, choose: "do it", delete: ""}})
    long = Enum.reduce(1..120, long, fn _, s -> go(s, {:box, :down}) end)
    assert marked.(long) =~ "number 121 x"
    %{rect: {_, y, _, h}} = Policy.view(long).box
    assert y + h <= 800
    assert marked.(go(long, {:box, :page_down})) =~ ~r/number 1[3-9]/
  end

  test "what was said in Ask is still there after Tell" do
    s = key(three(), :ask)
    {:eyg, _, ask} = s.box.program
    s = s |> go({:program, ask, {:ask, 1, {:box, ["Hello"]}}})
    s = go(s, {:program, ask, {:ask, 2, {:model, []}}})

    {tell, [{:stop, ^ask}, {:later, _, {:program, ^ask, {:forget, 1}} = forget}]} =
      Policy.action(s, :tell)

    {:eyg, _, id} = tell.box.program
    assert Enum.sort(for p <- Policy.view(tell).programs, do: p.id) == Enum.sort([ask, id])

    # It goes on until it waits for the user, and does not show.
    tell = go(tell, {:program, ask, {:ask, 3, {:line, %{empty: "", tab: "", new: ""}}}})
    assert {:eyg, {:own, "tell.eyg"}, ^id} = tell.box.program
    refute "Hello" in Policy.view(tell).box.items

    for again <- [key(tell, :ask), tell |> go({:box, :escape}) |> key(:ask)] do
      assert "Hello" in Policy.view(again).box.items
      assert %{focused: true} = Policy.view(again).box
      assert {again.box.wait, again.parked} == {:line, %{}}
      assert go(again, forget) == again
    end

    assert %{parked: none, box: %{}} = go(tell, forget)
    assert none == %{}
  end

  test "menu: press, drag to an item, release; then click a window" do
    s = desk() |> add(1) |> go([{:desktop, :press, @right, {10, 40}}])
    {x, y, _, _} = s.menu.rect
    close = {x + 20, y + 2 + 7 * s.metrics.row + 5}
    s = go(s, [{:desktop, :motion, nil, close}, {:desktop, :release, @right, close}])

    assert {s.menu, s.running.program, Policy.view(s).desktop} ==
             {nil, {:on_window, [:close]}, :top}

    {wx, wy, _, _} = s.windows[1].rect
    assert {%{running: nil}, [{:close, 1}]} = run(s, [{:desktop, :press, @left, {wx + 5, wy + 5}}])
  end

  test "menu: a click keeps it open, even when it opens under the pointer" do
    s =
      desk()
      |> go([{:desktop, :press, @right, {500, 790}}, {:desktop, :release, @right, {500, 790}}])

    assert s.menu != nil and s.running == nil
    assert go(s, {:desktop, :press, @left, {10, 40}}).menu == nil
  end

  test "sweeping out a new window gives it that place" do
    s = key(desk(), :new)

    {s, effects} =
      run(s, [
        {:desktop, :press, @left, {600, 500}},
        {:desktop, :motion, nil, {300, 200}},
        {:desktop, :release, @left, {300, 200}}
      ])

    assert effects == [{:spawn, "foot"}]

    s =
      go(
        s,
        {:new, 1, %{identifier: "a", title: nil, app_id: nil, parent: nil, hints: {0, 0, 0, 0}}}
      )

    assert {s.windows[1].rect, s.windows[1].want} == {{300, 200, 300, 300}, {300, 300}}
  end

  test "while locked, only keys marked for it work" do
    s = desk() |> add(1) |> go({:locked, true})

    assert {_, []} =
             run(s, [
               {:key, :terminal},
               {:key, :close},
               {:key, {:spawn, "x"}},
               {:grab, :move},
               {:key, :menu}
             ])

    assert {_, [{:spawn, "louder"}]} = run(s, [{:key, {:locked, {:spawn, "louder"}}}])
    assert Policy.view(s).keys == :locked
  end

  test "windows come back when their monitor goes away" do
    s =
      desk()
      |> go({:output, 2, {1000, 0, 1000, 800}, {1000, 0, 1000, 800}})
      |> add(1)
      |> key({:to_output, :right})

    assert elem(s.windows[1].rect, 0) >= 1000
    assert elem((s |> go({:output_gone, 2})).windows[1].rect, 0) + 200 <= 1000
    f = s |> key(:fullscreen) |> go({:output_gone, 2})
    assert f.windows[1].mode == :normal and elem(f.windows[1].rect, 0) + 200 <= 1000
    m = s |> key(:maximize) |> go({:output_gone, 2})
    assert m.windows[1].rect == {0, 30, 1000, 770}
    r = key(m, :maximize)
    assert elem(r.windows[1].rect, 0) + 200 <= 1000
  end

  test "a restart puts windows back as they were" do
    s = three() |> go({:interact, 2}) |> key(:maximize) |> go({:interact, 1}) |> key(:hide)
    saved = Policy.snapshot(s)
    n = %{desk() | saved: saved}
    # They are announced in any order.
    n =
      Enum.reduce(
        [1, 3, 2],
        n,
        &go(
          &2,
          {:new, &1 + 10,
           %{identifier: "w#{&1}", title: "", app_id: "", parent: nil, hints: {0, 0, 0, 0}}}
        )
      )

    assert Enum.map(n.stack, &(&1 - 10)) == s.stack
    assert Enum.map(n.mru, &(&1 - 10)) == s.mru
    assert n.focus - 10 == s.focus

    for i <- 1..3,
        k <- [:rect, :mode, :hidden, :restore],
        do: assert(n.windows[i + 10][k] == s.windows[i][k])
  end

  defp at(s, id), do: s.windows[id].rect

  test "snapping: half, quarter, half again, and back" do
    s = desk() |> add(1)
    was = at(s, 1)
    s = key(s, {:snap, :left})
    assert at(s, 1) == {4, 34, 492, 762}
    s = key(s, {:snap, :up})
    assert at(s, 1) == {4, 34, 492, 377}
    s = key(s, {:snap, :right})
    assert at(s, 1) == {4, 34, 992, 377}
    s = key(s, {:snap, :down})
    assert {at(s, 1), s.windows[1].want} == {was, {200, 100}}
  end

  test "a snapped terminal that rounds its size stays against the edge" do
    s = desk() |> add(1) |> key({:snap, :right}) |> go({:size, 1, 480, 750})
    assert at(s, 1) == {516, 34, 480, 750}
    # The bar goes away: it fills the half again.
    s = go(s, {:output, 1, {0, 0, 1000, 800}, {0, 0, 1000, 800}})
    assert at(s, 1) == {504, 4, 492, 792}
  end

  test "dragging a snapped window gives it its old size back" do
    s =
      desk()
      |> add(1)
      |> key({:snap, :left})
      |> go([{:pointer, 100, 35}, {:grab, :move}, {:op_delta, 50, 50}])

    assert {_, _, 200, 100} = at(s, 1)
    assert s.windows[1].snap == {nil, nil}
  end

  test "focus by direction, and by name" do
    s = three()

    {:ok, s} =
      Policy.plan(s, [
        {:place, 1, {10, 40, 200, 100}},
        {:place, 2, {500, 40, 200, 100}},
        {:place, 3, {500, 500, 200, 100}},
        {:focus, 1}
      ])

    assert (s = key(s, {:focus, :right})).focus == 2
    assert (s = key(s, {:focus, :down})).focus == 3
    assert key(s, {:focus, :down}).focus == 3
    assert (s |> key({:focus, :up}) |> key({:focus, :left})).focus == 1

    s = s |> go([{:title, 1, "Firefox"}, {:title, 2, "firefox two"}])
    assert (s = key(s, {:find, "fireFOX"})).focus == 2
    assert (s = key(s, {:find, "firefox"})).focus == 1
    assert key(s, {:find, "firefox"}).focus == 2
    assert {_, [{:spawn, "emacs"}]} = run(s, [{:key, {:find, "emacs", "emacs"}}])
    assert {_, []} = run(s, [{:key, {:find, "emacs"}}])
  end

  test "undo goes back a step at a time, and skips clicks that moved nothing" do
    s = three()
    start = Map.new(s.windows, fn {id, w} -> {id, w.rect} end)
    s = s |> key({:snap, :left}) |> go([{:border_press, 3, 1, @right}, :op_release])

    {:ok, s} =
      Policy.plan(
        s,
        for({id, n} <- [{1, 0}, {2, 1}, {3, 2}], do: {:place, id, {n * 100, 40, 100, 100}})
      )

    s = key(s, :hide)
    s = key(s, :undo)
    refute s.windows[3].hidden
    s = key(s, :undo)
    assert at(s, 3) == {4, 34, 492, 762} and at(s, 1) == start[1]
    s = key(s, :undo)
    assert Map.new(s.windows, fn {id, w} -> {id, w.rect} end) == start
    assert key(s, :undo).windows == s.windows
    # A window closed in between is no trouble.
    s = s |> key(:maximize) |> go({:closed, 3}) |> key(:undo)
    assert at(s, 1) == start[1]
  end

  test "undo of hiding brings back the order and the focus" do
    order = &{&1.stack, &1.mru, &1.focus}
    # The one used before is not the next in the stack.
    s = three() |> key({:activate, 1}) |> key({:activate, 3})
    {:ok, s} = Policy.plan(s, [{:focus, 2}, {:focus, 3}])
    s = %{s | stack: [3, 1, 2]}
    hidden = key(s, :hide)
    assert hidden.focus == 2
    assert order.(key(hidden, :undo)) == order.(s)
    assert key(hidden, :undo).focus_seq > hidden.focus_seq

    # Also from a plan, after a click on another window, and with new and closed ones.
    {:ok, planned} = Policy.plan(s, [{:hide, 3}, {:hide, 1}])
    assert order.(key(planned, :undo)) == order.(s)
    assert order.(hidden |> go({:interact, 1}) |> key(:undo)) == order.(s)
    assert %{stack: [3, 2], focus: 3} = hidden |> go({:closed, 1}) |> key(:undo)

    # One that did not have the focus goes back under the others.
    back = s |> go({:request, 1, :minimize}) |> key(:undo)
    assert {back.stack, back.focus} == {[3, 1, 2], 3}
    back = s |> go({:request, 1, :minimize}) |> go({:interact, 2}) |> key(:undo)
    assert {back.stack, back.focus} == {[2, 3, 1], 2}

    # Undoing a move leaves the order as it is.
    {:ok, moved} = Policy.plan(s, [{:place, 3, {10, 40, 200, 100}}])
    back = moved |> go({:interact, 2}) |> key(:undo)
    assert {back.focus, hd(back.stack), at(back, 3)} == {2, 2, at(s, 3)}
    # From before there was an order to go back to.
    old = %{hidden | history: Enum.map(hidden.history, &Map.delete(&1, :order))}
    refute key(old, :undo).windows[3].hidden
  end

  test "a plan with anything wrong in it changes nothing" do
    s = three()
    good = {:place, 1, {10, 40, 200, 100}}

    for bad <- [
          {:close, 1},
          {:spawn, "x"},
          {:place, 9, {0, 40, 100, 100}},
          {:place, 1, {5000, 0, 100, 100}},
          {:place, 1, {0, 0, 1, 1}},
          {:place, 1, {0.5, 0, 100, 100}},
          {:focus, nil},
          :x
        ] do
      assert {:error, reason} = Policy.plan(s, [good, bad])
      assert is_binary(reason)
    end

    assert {:error, _} = Policy.plan(s, :x)
    assert [%{id: 3, focused: true}, %{id: 2}, %{id: 1}] = Policy.desktop(s).windows
  end

  test "resizing with the keyboard" do
    s = three() |> go({:pointer, 0, 0})
    {x, y, 200, 100} = at(s, 3)
    r = key(s, :resize_mode)
    assert Policy.view(r).keys == :modal
    r = r |> key({:select_side, 1}) |> key({:focus, :right}) |> key({:select, 1})
    assert r.windows[3].want == {296, 148}
    # The pointer adds to it, and there is a smallest size.
    r = go(r, {:op_delta, 10, 5})
    assert r.windows[3].want == {306, 153}
    small = Enum.reduce(1..20, r, fn _, r -> key(r, {:select, -1}) end)
    assert {_, 60} = go(small, {:op_delta, 0, 0}).windows[3].want
    r = go(r, {:size, 3, 306, 153})
    done = key(r, :accept)
    assert {done.op, at(done, 3)} == {nil, {x, y, 306, 153}}
    assert at(key(done, :undo), 3) == {x, y, 200, 100}
    # Escape puts it back, and leaves nothing to undo.
    back = key(r, :cancel)
    assert {back.op, at(back, 3), back.history} == {nil, {x, y, 200, 100}, s.history}
    # From the corner the pointer is in: here the opposite one stays.
    r =
      s
      |> go({:pointer, x + 5, y + 5})
      |> key(:resize_mode)
      |> go([{:op_delta, -20, -10}, {:size, 3, 220, 110}])

    assert at(r, 3) == {x - 20, y - 10, 220, 110}
    assert %{op: nil, focus: 2} = key(r, :hide)
    assert (r |> go({:closed, 3})).op == nil
  end

  test "resizing with the keyboard: an edge follows its arrow, wherever the pointer is" do
    s = three()
    {x, y, 200, 100} = at(s, 3)
    # The window takes every size it is asked for.
    press = fn s, action ->
      s = key(s, action)
      {w, h} = s.windows[3].want
      go(s, {:size, 3, w, h})
    end

    shift = &{:shift, &1}
    {left, right} = {{:select_side, -1}, {:select_side, 1}}
    {up, down} = {{:select, -1}, {:select, 1}}

    for pointer <- [{:pointer, 0, 0}, {:pointer, x + 5, y + 5}, {:pointer, x + 195, y + 95}] do
      r = s |> go(pointer) |> key(:resize_mode)
      assert at(press.(r, right), 3) == {x, y, 248, 100}
      assert at(press.(r, left), 3) == {x, y, 152, 100}
      assert at(press.(r, down), 3) == {x, y, 200, 148}
      assert at(press.(r, shift.(left)), 3) == {x - 48, y, 248, 100}
      assert at(press.(r, shift.(right)), 3) == {x + 48, y, 152, 100}
      assert at(press.(r, shift.(up)), 3) == {x, y - 48, 200, 148}
      # With Super still down.
      assert at(press.(r, {:to_output, :left}), 3) == {x - 48, y, 248, 100}
      # All four edges, one after the other, and then the pointer.
      all = [right, shift.(left), down, shift.(up), left] |> Enum.reduce(r, &press.(&2, &1))
      assert at(all, 3) == {x - 48, y - 48, 248, 196}
      assert at(key(all, :cancel), 3) == {x, y, 200, 100}
    end

    # The next key comes before the window has taken the first size.
    r = s |> key(:resize_mode) |> key(right) |> key(shift.(left)) |> key(:accept)
    r = r |> go({:size, 3, 248, 100}) |> go({:size, 3, 296, 100})
    assert at(r, 3) == {x - 48, y, 296, 100}

    # One that takes a little less than asked: its other edge stays where it is seen.
    r = s |> key(:resize_mode) |> key(right) |> go({:size, 3, 243, 100}) |> key(shift.(left))
    assert {at(r, 3), r.windows[3].want} == {{x, y, 243, 100}, {291, 100}}

    # The pointer goes on from what the keys did, with the corner it is in.
    r = s |> go({:pointer, x + 5, y + 5}) |> key(:resize_mode)
    r = r |> go([{:op_delta, -10, 0}, {:size, 3, 210, 100}]) |> press.(right)
    assert at(r, 3) == {x - 10, y, 258, 100}
    assert at(go(r, [{:op_delta, -30, 0}, {:size, 3, 278, 100}]), 3) == {x - 30, y, 278, 100}

    locked = s |> key(:resize_mode) |> go({:locked, true})
    assert key(locked, shift.(left)) == locked

    # Not smaller than allowed, and then the other edge does not move.
    small = Enum.reduce(1..9, key(s, :resize_mode), fn _, s -> press.(s, shift.(right)) end)
    {sx, _, sw, _} = at(small, 3)
    assert sx + sw == x + 200 and sw < 200
  end

  test "resizing a snapped window with the keyboard moves the edge towards the middle" do
    for {side, action, edge} <- [
          {:right, {:select_side, -1}, :left},
          {:left, {:select_side, 1}, :right},
          {:down, {:select, -1}, :top},
          {:up, {:select, 1}, :bottom}
        ] do
      s = three() |> key({:snap, side})
      {x, y, w, h} = at(s, 3)
      r = s |> key(:resize_mode) |> key(action)
      {ww, wh} = r.windows[3].want

      assert at(go(r, {:size, 3, ww, wh}), 3) ==
               %{
                 left: {x - 48, y, w + 48, h},
                 right: {x, y, w + 48, h},
                 top: {x, y - 48, w, h + 48},
                 bottom: {x, y, w, h + 48}
               }[edge]
    end
  end

  test "shift with an arrow is just an arrow elsewhere" do
    s = key(three(), :overview)
    assert key(s, {:shift, {:select_side, 1}}) == key(s, {:select_side, 1})
    m = key(three(), :move_mode)
    assert key(m, {:shift, {:select, 1}}) == key(m, {:select, 1})
  end

  test "every color and opacity is in the README, with its default" do
    defaults = Slussen.Config.defaults()

    readme = File.read!("README.md")
    value = fn text -> text |> Code.eval_string() |> elem(0) end

    colors =
      for [_, key, light, dark] <-
            Regex.scan(~r/^\| `(\w+)` \| `(0x\w+)` \| `(0x\w+)` \|/m, readme),
          do: {String.to_atom(key), value.(light), value.(dark)}

    opacity =
      for [_, key, number] <- Regex.scan(~r/^\| `(\w+)` \| `([\d.]+)` \|/m, readme),
          into: %{},
          do: {String.to_atom(key), value.(number)}

    assert Map.new(colors, fn {key, light, _} -> {key, light} end) == defaults.colors.light
    assert Map.new(colors, fn {key, _, dark} -> {key, dark} end) == defaults.colors.dark
    assert opacity == defaults.opacity
  end

  test "colors and opacity are added to the defaults, and must make sense" do
    merge = &Slussen.Config.merge(Slussen.Config.defaults(), &1)
    config = merge.(%{colors: %{light: %{shade: 0xFF0000}}, opacity: %{outline: 1}})
    assert {config.colors.light.shade, config.colors.light.outline} == {0xFF0000, 0xDD0000}
    assert config.colors.dark == Slussen.Config.defaults().colors.dark
    assert config.opacity == %{outline: 1, overview_shade: 0.5, switcher_shade: 0.3}

    for bad <- [
          %{colors: %{light: %{shade: 0x1000000}}},
          %{colors: %{light: %{shade: "red"}}},
          %{colors: %{dark: %{shade: -1}}},
          %{opacity: %{outline: 1.1}},
          %{opacity: %{outline: nil}}
        ],
        do: assert_raise(RuntimeError, ~r/(shade|outline) cannot be/, fn -> merge.(bad) end)

    assert_raise(RuntimeError, ~r/no such color: focussed/, fn ->
      merge.(%{colors: %{dark: %{focussed: 1}}})
    end)

    assert_raise(RuntimeError, ~r/`light` and `dark`, not :focused/, fn ->
      merge.(%{colors: %{focused: 1}})
    end)

    assert_raise(RuntimeError, ~r/mode cannot be/, fn -> merge.(%{mode: :night}) end)
  end

  test "the overview fits everything, and does not overlap" do
    :rand.seed(:exsss, {1, 2, 3})

    for n <- 1..25 do
      windows =
        for id <- 1..n,
            do:
              {id,
               {:rand.uniform(900), :rand.uniform(700), 60 + :rand.uniform(900),
                60 + :rand.uniform(700)}}

      slots = Slussen.Overview.layout(windows, {0, 30, 1000, 770}, 20)
      assert map_size(slots) == n

      for {_, {x, y, w, h}} <- slots,
          do: assert(x >= 0 and y >= 30 and x + w <= 1000 and y + h <= 800)

      for {a, {ax, ay, aw, ah}} <- slots, {b, {bx, by, bw, bh}} <- slots, a < b do
        assert ax + aw <= bx or bx + bw <= ax or ay + ah <= by or by + bh <= ay
      end
    end
  end

  test "the row of pictures fits, and always has the chosen one" do
    :rand.seed(:exsss, {1, 2, 3})
    {ax, ay, aw, ah} = area = {100, 30, 1000, 770}

    for n <- 1..25, chosen <- 0..(n - 1) do
      windows =
        for id <- 0..(n - 1), do: {id, {0, 0, 60 + :rand.uniform(1900), 60 + :rand.uniform(1200)}}

      {{rx, ry, rw, rh}, row} = Slussen.Overview.row(windows, chosen, area, 40, 30)
      assert rx >= ax + 39 and rx + rw <= ax + aw - 39 and ry >= ay and ry + rh <= ay + ah
      assert is_map_key(row, chosen)
      assert map_size(row) == min(n, 5)
      # In order, next to each other.
      assert Map.keys(row) == Enum.to_list(Enum.min(Map.keys(row))..Enum.max(Map.keys(row)))

      # All at one scale.
      sizes =
        for {id, {{_, _, w, h}, _}} <- row,
            {_, _, fw, fh} = elem(Enum.at(windows, id), 1),
            do: {w, h, fw, fh}

      scale = sizes |> Enum.map(fn {w, _, fw, _} -> w / fw end) |> Enum.max()

      for {w, h, fw, fh} <- sizes do
        assert abs(w - fw * scale) <= 1 + fw * 0.02 and abs(h - fh * scale) <= 1 + fh * 0.02
      end

      cells =
        for {_, {{x, y, w, h}, {tx, ty, wide}}} <- Enum.sort(row) do
          assert x >= tx - 1 and x + w <= tx + wide + 2 and y + h == ty
          assert tx >= ax and tx + wide <= ax + aw and y >= ay and ty + 30 <= ay + ah
          {tx, tx + wide}
        end

      for [{_, a}, {b, _}] <- Enum.chunk_every(cells, 2, 1, :discard), do: assert(a < b)
    end
  end

  test "a title is drawn whole at every scale" do
    colors = Slussen.Config.defaults().colors.light
    text = "README.md - slussen"

    for scale <- [1.0, 1.25, 1.5, 1.75, 2.0], border = 2 do
      {cw, ch} = Slussen.Font.cell(18 * scale)
      m = %{char: cw / scale, row: ceil(ch / scale) + 6, border: border, font: 18}
      {w, h} = {ceil((String.length(text) + 2) * m.char) + 2 * border, m.row + 2 * border}
      {pw, ph} = {round(w * scale), round(h * scale)}
      draw = &Slussen.Draw.menu(%{items: [&1], hover: nil}, pw, ph, scale, colors, m)
      assert byte_size(draw.(text)) == pw * ph * 4
      # So the last letter makes a difference.
      assert draw.(text) != draw.(String.slice(text, 0..-2//1))
    end
  end

  test "every outline in the fonts is closed" do
    for file <- Path.wildcard("priv/font/*.ttf"),
        font = Slussen.TTF.open(File.read!(file)),
        code <- [0 | Map.keys(font.map)] do
      {advance, lines} = Slussen.TTF.glyph(font, code)
      assert advance >= 0
      # As much up as down, or the rest of the row would be filled a little.
      assert abs(for {_, a, _, b} <- lines, reduce: 0, do: (sum -> sum + b - a)) < 1.0e-6
    end
  end

  test "a window that grows by itself stays on the screen" do
    # Usable, inside the borders: 4..996 and 34..796.
    s = desk() |> add(1) |> go({:size, 1, 900, 700})
    assert %{rect: {x, y, 900, 700}, want: {0, 0}} = s.windows[1]
    assert x >= 4 and x + 900 <= 996 and y >= 34 and y + 700 <= 796
    # Smaller again: it does not move.
    assert go(s, {:size, 1, 300, 300}).windows[1].rect == {x, y, 300, 300}

    # Too big for the screen, at once or later: it is asked for what fits.
    later = go(s, {:size, 1, 1646, 1029})
    assert %{rect: {4, 34, 992, 762}, want: {992, 762}} = later.windows[1]
    # What it answers is taken as it is.
    assert go(later, {:size, 1, 992, 620}).windows[1].rect == {4, 34, 992, 620}

    attrs = %{identifier: "b", title: "b", app_id: "x", parent: nil, hints: {0, 0, 0, 0}}
    big = go(desk(), [{:new, 2, attrs}, {:size, 2, 1646, 1029}])
    assert %{rect: {4, 34, 992, 762}, want: {992, 762}} = big.windows[2]
    # Not smaller than it can be.
    big = go(desk(), [{:new, 2, %{attrs | hints: {1200, 0, 0, 0}}}, {:size, 2, 1646, 1029}])
    assert %{want: {1200, 762}} = big.windows[2]

    # One that was moved partly off the screen is left where it is.
    off = desk() |> add(1)
    off = put_in(off.windows[1].rect, {900, 700, 200, 100})
    assert go(off, {:size, 1, 300, 300}).windows[1].rect == {900, 700, 300, 300}
  end

  test "titles in Noto Serif" do
    alias Slussen.Serif
    filled = fn rows -> for r <- rows, {n, c} <- r, reduce: 0, do: (sum -> sum + n * c / 255) end
    assert Serif.width("iiii", 28) < Serif.width("mmmm", 28) / 2
    # Letters, marks, other alphabets, and what terminals put in their titles.
    for text <- ["l", "Åå", "é", "Ж", "λ", "✳", "⠂", "●", "→"] do
      rows = Serif.rows(text, 28, 100, 49)
      assert length(rows) == 49
      assert Enum.all?(rows, fn r -> r |> Enum.map(&elem(&1, 0)) |> Enum.sum() == 100 end)
      assert filled.(rows) > 3, text
    end

    # Invisible.
    assert Serif.rows("\uFE0F", 28, 100, 49) == Serif.rows("", 28, 100, 49)
    # Too long: cut off with dots, inside its space.
    long = String.duplicate("long ", 30)

    assert Serif.rows(long, 28, 100, 49) !=
             Serif.rows(long, 28, 100, 49) |> Enum.map(fn _ -> [{100, 0}] end)

    assert Enum.all?(Serif.rows(long, 28, 100, 49), fn r -> elem(List.last(r), 1) == 0 end)
    pixels = Slussen.Draw.title(long, 100, 49, 28, 0xFFFFFF)
    assert byte_size(pixels) == 100 * 49 * 4
    # Never a colour stronger than its coverage.
    for <<p::native-32 <- pixels>>, <<a, r, g, b>> = <<p::32>>, do: assert(Enum.max([r, g, b]) <= a)
  end

  test "the row while switching: titles, hidden windows, arrows" do
    s = desk() |> add(1, title: String.duplicate("long ", 30)) |> add(2) |> add(3) |> key(:hide)
    assert Policy.view(s).switcher == nil
    s = key(s, {:cycle, 1})
    %{switcher: v, list: nil, keys: :modal} = Policy.view(s)
    assert v.selected == 1
    # The hidden one too.
    assert Map.keys(v.slots) == [1, 2, 3]
    assert v.slots[1].title =~ ~r/^long long/

    for {_, %{rect: {x, y, w, h}, title_rect: {tx, ty, tw, th}}} <- v.slots do
      assert ty >= y + h and ty + th <= 800
      assert abs(x + w / 2 - tx - tw / 2) <= 2
    end

    s = key(s, {:select_side, 1})
    assert Policy.view(s).switcher.selected == 3
    assert %{focus: 3, windows: %{3 => %{hidden: false}}} = go(s, {:mods, 0})
    assert Policy.view(key(s, {:select_side, -1})).switcher.selected == 1
    # One that has no size yet.
    n =
      go(
        desk() |> add(1),
        {:new, 2, %{identifier: "n", title: nil, app_id: nil, parent: nil, hints: {0, 0, 0, 0}}}
      )

    assert map_size(Policy.view(key(n, {:cycle, 1})).switcher.slots) == 2
  end

  test "hidden windows in the overview: one row at the bottom, all within reach" do
    for n <- [1, 2, 7, 40], visible <- [0, 1, 5] do
      size = fn i -> {0, 0, 100 + rem(i * 370, 900), 80 + rem(i * 230, 700)} end
      hidden = for i <- 1..n, do: {i, size.(i)}
      shown = for i <- 1..visible//1, do: {100 + i, size.(i)}
      slots = Slussen.Overview.layout(shown, hidden, {0, 30, 1000, 770}, 48)
      assert map_size(slots) == n + visible
      row = for {i, _} <- hidden, do: slots[i]

      for {_, {x, y, w, h}} <- slots,
          do: assert(x >= 0 and y >= 30 and x + w <= 1000 and y + h <= 800 and w > 0 and h > 0)

      for [{x, _, w, _}, {next, _, _, _}] <- Enum.chunk_every(row, 2, 1, :discard),
          do: assert(x + w <= next)

      top = row |> Enum.map(&elem(&1, 1)) |> Enum.min()
      for {i, _} <- shown, {_, y, _, h} = slots[i], do: assert(y + h < top)
    end

    s = Enum.reduce(1..6, desk(), &add(&2, &1))
    s = Enum.reduce(1..4, s, fn _, s -> key(s, :hide) end) |> key(:overview)
    s = key(s, {:select, 1})
    s = Enum.reduce(1..5, s, fn _, s -> key(s, {:select_side, -1}) end)

    seen =
      Enum.scan(1..3, s, fn _, s -> key(s, {:select_side, 1}) end)
      |> Enum.map(& &1.overview.selected)

    # Starting with the last one hidden.
    assert [s.overview.selected | seen] == [3, 4, 5, 6]
    # With nothing else on the screen.
    s = desk() |> add(1) |> key(:hide) |> key(:overview)
    assert %{focus: 1, windows: %{1 => %{hidden: false}}} = key(s, :accept)
  end

  test "choosing in the overview" do
    {:ok, s} =
      Policy.plan(three(), [
        {:place, 1, {10, 40, 300, 300}},
        {:place, 2, {350, 40, 300, 300}},
        {:place, 3, {690, 40, 300, 300}},
        {:focus, 1}
      ])

    o = key(s, :overview)
    v = Policy.view(o)
    assert {v.overview.selected, v.keys, v.desktop} == {1, :modal, :top}
    # Arrows, with Super or without, then Return.
    c = o |> key({:select_side, 1}) |> key({:focus, :right}) |> key({:focus, :right})
    assert c.overview.selected == 3
    assert %{overview: nil, focus: 3} = key(c, :accept)
    assert %{overview: nil, focus: 1} = key(c, :cancel)
    assert %{overview: nil, focus: 1} = key(c, :overview)
    # The mouse.
    {x, y, _, _} = v.overview.slots[2]
    at = {x + 5, y + 5}
    m = go(o, {:desktop, :motion, nil, at})
    assert m.overview.selected == 2

    assert %{overview: nil, focus: 2} =
             go(m, [{:desktop, :press, @left, at}, {:desktop, :release, @left, at}])

    assert %{overview: nil, focus: 1} = go(o, {:desktop, :press, @left, {1, 799}})
    # A hidden window is in it, and comes back when chosen.
    h = s |> go({:interact, 2}) |> key(:hide) |> key(:overview)

    %{1 => {_, y1, _, h1}, 2 => {x, y, _, high}, 3 => {_, y3, _, h3}} =
      Policy.view(h).overview.slots

    # Smaller, below the others.
    assert y > max(y1 + h1, y3 + h3) and high < min(h1, h3)
    refute go(h, {:desktop, :press, @left, {x + 5, y + 5}}).windows[2].hidden
    c = h |> key({:select, 1})
    assert c.overview.selected == 2
    assert %{focus: 2, windows: %{2 => %{hidden: false}}} = key(c, :accept)
    assert (c |> key({:select, -1})).overview.selected in [1, 3]
    # Closing, locking, opening and other shortcuts are no trouble.
    assert (c |> go({:closed, 3}) |> key(:accept)).overview == nil
    assert go(c, {:locked, true}).overview == nil
    assert add(c, 4).overview == nil
    assert %{overview: nil, windows: %{1 => %{mode: :maximized}}} = key(o, :maximize)
    assert key(desk(), :overview).overview == nil
  end

  test "moving with the keyboard" do
    s = three() |> go({:pointer, 0, 0})
    {x, y, w, h} = at(s, 3)

    m =
      s
      |> key(:move_mode)
      |> key({:select_side, 1})
      |> key({:focus, :down})
      |> go({:op_delta, 5, 6})

    assert at(m, 3) == {x + 53, y + 54, w, h}
    done = key(m, :move_mode)
    assert {done.op, at(key(done, :undo), 3)} == {nil, {x, y, w, h}}
    back = key(m, :cancel)
    assert {back.op, at(back, 3), back.history} == {nil, {x, y, w, h}, s.history}
    # From moving straight to resizing.
    assert key(m, :resize_mode).op.kind == :resize
    # Never out of sight.
    far = Enum.reduce(1..99, m, fn _, m -> key(m, {:select_side, -1}) end)
    {fx, _, _, _} = at(far, 3)
    assert fx + w > 0
    # A maximized window gets its size back, and Escape maximizes it again.
    big = key(s, :maximize)
    m = key(big, :move_mode)
    assert {_, _, ^w, ^h} = at(m, 3)
    assert %{mode: :normal, restore: nil} = m.windows[3]
    back = key(m, :cancel)
    assert {at(back, 3), back.windows[3].mode} == {at(big, 3), :maximized}
  end

  test "swapping two windows" do
    s = three()
    [r1, r2, r3] = for id <- 1..3, do: at(s, id)
    click = fn s, {x, y, _, _} -> go(s, {:desktop, :press, @left, {x + 5, y + 5}}) end
    colors = fn s -> Map.new(Policy.view(s).windows, &{&1.id, &1.color}) end
    selected = s.config.colors.selected

    s = key(s, :swap)
    assert %{cursor: :crosshair, desktop: :top, keys: :modal, outline: nil} = Policy.view(s)
    one = click.(s, r1)
    # The first one stands out while the other is chosen.
    assert colors.(one)[1] == selected and selected not in Map.values(colors.(s))
    done = click.(one, r3)
    assert {at(done, 1), at(done, 2), at(done, 3)} == {r3, r2, r1}
    assert {done.running, done.focus} == {nil, 3}
    assert selected not in Map.values(colors.(done))
    # One step for undo.
    undone = key(done, :undo)
    assert {at(undone, 1), at(undone, 3)} == {r1, r3}

    # Given up, in every way there is.
    assert key(one, :cancel).running == nil
    assert go(one, {:locked, true}).running == nil
    assert go(one, {:desktop, :press, @right, {5, 5}}).running == nil
    assert go(one, {:desktop, :press, @left, {5, 795}}).running == nil
    assert key(go(s, {:locked, true}), :swap).running == nil

    # One of them closes while the program waits: nothing moves.
    gone = one |> go({:closed, 1}) |> click.(r3)
    assert {gone.running, at(gone, 2), at(gone, 3)} == {nil, r2, r3}
    assert gone.history == s.history
  end

  test "a program that waits is plain data, and does not outlive a change to it" do
    s = three()
    {x, y, _, _} = at(s, 1)
    s = s |> key(:swap) |> go({:desktop, :press, @left, {x + 5, y + 5}})
    assert %{program: {:swap, []}, answers: [1], asks: {:pick_window, [1]}} = s.running
    assert s.running == s.running |> :erlang.term_to_binary() |> :erlang.binary_to_term()
    # Other settings are fine, other programs are not.
    assert Policy.migrate(s).running == s.running
    assert Policy.migrate(put_in(s.running.version, "older")).running == nil
    assert Policy.migrate(Map.delete(s, :running)).running == nil
  end

  test "a program may only ask for what it has said" do
    alias Slussen.Interaction

    assert Interaction.next({:swap, []}, [1, 2, {0, 0, 9, 9}, nil]) ==
             {:ask, {:plan, [{:place, 1, nil}, {:place, 2, {0, 0, 9, 9}}]}}

    assert Interaction.next({:swap, []}, [1, 2, nil, nil, {:error, "x"}]) == :done
    assert Interaction.next({:new, []}, [nil]) == {:ask, {:terminal, nil}}
    assert_raise KeyError, fn -> Interaction.next({:version, []}, []) end
  end

  test "a program in EYG, which runs outside" do
    s = three()
    [r1, r2, r3] = for id <- 1..3, do: at(s, id)
    click = fn s, {x, y, _, _} -> go(s, {:desktop, :press, @left, {x + 5, y + 5}}) end
    ask = fn s, n, request -> go(s, {:program, s.programs, {:ask, n, request}}) end
    assert Policy.view(s).programs == []
    assert Policy.view(key(s, :swap)).programs == []

    s = key(s, {:eyg, "swap.eyg"})
    assert [%{file: "swap.eyg", id: 1, answers: []}] = Policy.view(s).programs
    # A click before it has asked for anything is no answer.
    assert click.(s, r1) |> Policy.view() |> Map.get(:programs) == Policy.view(s).programs

    s = s |> ask.(1, {:pick_window, []}) |> click.(r1)
    assert hd(Policy.view(s).programs).answers == [1]
    # Neither is the same question again.
    assert ask.(s, 1, {:pick_window, []}).running == s.running
    s = s |> ask.(2, {:pick_window, [1]}) |> click.(r3)
    s = s |> ask.(3, {:rect, 1}) |> ask.(4, {:rect, 99})
    assert hd(Policy.view(s).programs).answers == [1, 3, r1, nil]

    bad = ask.(s, 5, {:plan, [{:place, 1, r3}, {:place, 99, r1}]})
    assert {:error, "no such window" <> _} = List.last(bad.running.answers)
    assert at(bad, 1) == r1
    done = ask.(s, 5, {:plan, [{:place, 1, r3}, {:place, 3, r1}]})
    assert List.last(done.running.answers) == :ok
    assert {at(done, 1), at(done, 2), at(done, 3)} == {r3, r2, r1}
    assert go(done, {:program, 1, :done}).running == nil

    # A sweep, and giving up. What was given up says no more.
    s = s |> key({:eyg, "x"}) |> ask.(1, :sweep) |> go({:desktop, :press, @left, {10, 10}})
    assert go(s, {:desktop, :release, @left, {210, 110}}).running.answers == [{10, 10, 200, 100}]
    assert go(s, {:program, 1, :done}).running == s.running
    given_up = key(s, :cancel)
    assert Policy.view(given_up).programs == []
    assert ask.(given_up, 1, {:plan, [{:place, 1, r3}]}) == given_up
    assert go(s, {:locked, true}).running == nil
    assert key(go(s, {:locked, true}), {:eyg, "x"}).running == nil
  end

  test "a program with a box: writing, a plan that is shown first, and the keyboard" do
    s = three()
    [r1, r2, r3] = for id <- 1..3, do: at(s, id)
    s = key(s, :ask)
    assert %{keys: :normal, desktop: :bottom, preview: [], programs: [program]} = Policy.view(s)
    assert %{id: id, file: {:own, "ask.eyg"}, answers: []} = program
    assert %{focused: true, rect: {x, y, w, h}} = Policy.view(s).box
    assert x in 0..20 and w < 500 and y in 30..50 and h > 0

    ask = fn s, request ->
      run(s, [{:program, id, {:ask, length(s.box.answers) + 1, request}}])
    end

    {s, []} = ask.(s, {:box, ["Hello"]})
    {s, []} = ask.(s, {:line, %{empty: "", tab: "", new: ""}})
    assert s.box.answers == [:ok]
    # Nothing to answer with yet.
    assert go(s, {:box, :return}) == s
    typed = Enum.reduce(["a", "b", " ", "å"], s, &go(&2, {:box, {:text, &1}}))
    items = Policy.view(typed).box.items
    assert ["Hello", :separator, "> ab å|", "Return: send" <> _] = items
    # Nothing to turn to.
    assert go(s, {:box, :tab}) == s
    sent = go(typed, {:box, :return})
    assert sent.box.answers == [:ok, "ab å"]
    assert go(sent, {:box, :up}).box.before == "ab å"

    {busy, [{:work, ^id, 3, {:model, []}}]} = ask.(sent, {:model, []})
    # One can go on writing, but not send.
    busy = busy |> go({:box, {:text, "x"}}) |> go({:box, :return})
    assert busy.box.before == "x"
    assert go(busy, {:program, id, {:answer, 2, :late}}) == busy
    answered = go(busy, {:program, id, {:answer, 3, :it}})
    assert List.last(answered.box.answers) == :it

    steps = [{:place, 1, {300, 300, 400, 200}}, {:hide, 2}, {:focus, 1}]
    {shown, []} = ask.(answered, {:preview, steps})
    assert List.last(shown.box.answers) == ["Hide w2", "Focus w1"]
    assert [%{id: 1, rect: {300, 300, 400, 200}}] = Policy.view(shown).preview
    # Nothing has moved, and nothing is in the way.
    assert {at(shown, 1), at(shown, 2), at(shown, 3)} == {r1, r2, r3}
    assert %{keys: :normal, desktop: :bottom} = Policy.view(shown)
    {refused, []} = ask.(shown, {:preview, [{:hide, 99}]})
    assert {:error, _} = List.last(refused.box.answers)
    assert refused.box.steps == steps
    {no, []} = ask.(shown, :sweep)
    assert {:error, _} = List.last(no.box.answers)

    # A window takes the keyboard, and the same key gives it back.
    away = go(shown, {:interact, 2})
    assert %{box: %{focused: false}, focus: 2} = Policy.view(away)
    assert %{box: %{focused: true}, programs: [%{id: ^id}]} = Policy.view(key(away, :ask))
    assert Policy.view(go(away, {:box, :focus})).box.focused
    # Other things go on beside it.
    swapping = key(away, :swap)
    assert swapping.box == away.box and swapping.running != nil

    {planned, []} = ask.(shown, {:plan, steps})
    {planned, []} = ask.(planned, {:keep, %{text: "t", code: "c"}})
    done = go(planned, {:program, id, :done})
    assert {at(done, 1), done.windows[2].hidden, done.focus} == {{300, 300, 400, 200}, true, 1}
    assert {done.box, done.agreed} == {nil, %{text: "t", code: "c"}}
    undone = key(done, :undo)
    assert {at(undone, 1), undone.windows[2].hidden} == {r1, false}

    # Escape only hides it, for a while.
    {gone, [{:later, _, {:program, ^id, {:forget, 1}} = forget}]} = run(shown, [{:box, :escape}])
    assert {at(gone, 1), gone.agreed} == {r1, nil}
    assert gone.focus_seq > shown.focus_seq
    assert %{preview: [], programs: [%{id: ^id}], box: nil} = Policy.view(gone)
    assert go(gone, {:box, {:text, "x"}}) == gone
    assert go(gone, {:box, :focus}) == gone
    again = key(gone, :ask)
    assert Policy.view(again).box == Policy.view(shown).box
    assert Policy.view(again).preview == Policy.view(shown).preview
    assert go(gone, forget).box == nil
    # Not when it has been opened since.
    assert go(again, forget) == again
    assert go(go(again, {:box, :escape}), forget).box != nil

    # The model is stopped, and is not asked while nobody looks.
    {stopped, [{:stop, ^id}, {:later, _, _}]} = run(busy, [{:box, :escape}])
    assert List.last(stopped.box.answers) == {:error, "Stopped."}
    assert go(stopped, {:program, id, {:answer, 3, :late}}) == stopped
    {stopped, []} = ask.(stopped, {:model, []})
    assert List.last(stopped.box.answers) == {:error, "Stopped."}

    # A program can also close it, and start over.
    {closed, [{:later, _, _}]} = ask.(shown, {:close, nil})
    assert {Policy.view(closed).box, List.last(closed.box.answers)} == {nil, :ok}
    {s, []} = ask.(typed, {:line, %{empty: "", tab: "", new: "start over"}})
    assert Policy.view(s).box.items |> Enum.join(" ") =~ "Ctrl+N: start over"
    s = go(s, {:box, :new})
    assert {List.last(s.box.answers), s.box.before} == {:new, ""}

    locked = go(shown, {:locked, true})
    assert %{box: nil, preview: [], keys: :locked} = Policy.view(locked)
    assert Policy.view(go(locked, {:locked, false})).box.focused == false
    assert key(go(three(), {:locked, true}), :ask).box == nil
  end

  test "a long text in the box" do
    s = three() |> key(:ask)
    id = s.programs

    ask = fn s, request ->
      go(s, {:program, id, {:ask, length(s.box.answers) + 1, request}})
    end

    line = {:line, %{empty: "do it", tab: "back", new: ""}}
    rows = for i <- 1..100, do: "  let x#{i} = #{i}"
    s = s |> ask.({:box, ["Hello"]}) |> ask.({:page, Enum.join(rows, "\n") <> "\n"}) |> ask.(line)

    page = fn s ->
      s
      |> Policy.view()
      |> Map.get(:box)
      |> Map.get(:items)
      |> Enum.split_while(&(&1 != :separator))
    end

    press = fn s, key, n -> Enum.reduce(1..n, s, fn _, s -> go(s, {:box, key}) end) end

    {seen, [:separator, "> |", foot | _]} = page.(s)
    assert foot =~ "Return: do it  Tab: back  Escape: close"
    assert List.starts_with?(rows, seen) and length(seen) > 10
    %{rect: {x, y, w, h}} = Policy.view(s).box
    assert x + w <= 1000 and y >= 30 and y + h <= 800 and h > 600
    assert s |> press.(:down, 2) |> page.() |> elem(0) |> hd() == "  let x3 = 3"
    assert press.(s, :up, 1) == s
    # All of it can be reached, without gaps.
    pages = Enum.scan(1..20, s, fn _, s -> press.(s, :page_down, 1) end)
    assert Enum.uniq(seen ++ Enum.flat_map(pages, &elem(page.(&1), 0))) == rows
    assert pages |> List.last() |> press.(:page_up, 20) |> page.() == page.(s)

    assert List.last(go(s, {:box, :tab}).box.answers) == :tab
    assert List.last(go(s, {:box, :return}).box.answers) == ""
    typed = s |> go({:box, {:text, "x"}}) |> go({:box, :return})
    assert List.last(typed.box.answers) == "x"

    # A short one takes no more room than it needs, and a wide one is cut and not lost.
    short = s |> ask.({:page, "a\n\n\tb"}) |> ask.(line)
    assert {["a", "", "  b"], [_, _, foot]} = page.(short)
    refute foot =~ "scroll"
    wide = s |> ask.({:page, "  " <> String.duplicate("ab ", 60)}) |> ask.(line)
    assert wide |> page.() |> elem(0) |> Enum.join() == "  " <> String.duplicate("ab ", 60)
    assert {["Hello"], _} = s |> ask.({:box, ["Hello"]}) |> page.()

    # From before there were pages.
    old = %{s | box: Map.drop(s.box, [:page, :top, :tab])}
    assert %{page: nil} = Policy.migrate(old).box
  end

  test "a program in EYG that opens a box after picking a window" do
    s = key(three(), {:eyg, "x"})
    id = s.programs
    s = go(s, {:program, id, {:ask, 1, {:pick_window, []}}})
    {x, y, _, _} = at(s, 3)
    s = go(s, {:desktop, :press, @left, {x + 20, y + 20}})
    assert s.running.answers == [3]
    s = go(s, {:program, id, {:ask, 2, {:box, ["x"]}}})
    assert {s.running, s.box.answers} == {nil, [3, :ok]}
    # The same key opens it again, and does not start it again.
    assert (s |> go({:box, :escape}) |> key({:eyg, "x"})).box.answers == [3, :ok]
    assert (s |> go({:box, :escape}) |> key({:eyg, "y"})).programs == id + 1
  end

  test "writing in the box" do
    alias Slussen.Box
    type = fn box, inputs -> Enum.reduce(inputs, box, &Box.input(&2, &1)) end
    box = type.(Box.new(nil, {0, 0}), [{:text, "one two  "}, :kill_word])
    assert box.before == "one "
    box = type.(box, [:left, :left, {:text, "ä"}, :right, :delete])
    assert {box.before, box.after} == {"onäe", ""}
    assert type.(box, [:home, :delete, :end, :backspace]).before == "nä"
    assert type.(box, [:kill_line]).before == ""
    assert type.(box, [:backspace, :backspace, :backspace, :backspace, :backspace]).before == ""

    assert Box.wrap("one two three", 8) == ["one two", "three"]
    assert Box.wrap("onetwothree four", 6) == ["onetwo", "three", "four"]
    assert Box.wrap("a\nb", 6) == ["a", "b"]
    # It does not grow above half of the screen.
    m = %{char: 9, row: 24, border: 2, font: 18}
    box = %{box | lines: for(i <- 1..99, do: "line #{i}")}
    %{rect: {_, _, _, h}, items: items} = Box.view(box, true, {0, 0, 1000, 800}, m)
    assert h <= 400 and "line 99" in items and "line 1" not in items
  end

  test "a plan that shows a hidden window" do
    s = three() |> key(:hide)
    assert s.windows[3].hidden
    {:ok, s} = Policy.plan(s, [{:show, 3}])
    refute s.windows[3].hidden
    assert s.focus != 3
    assert {:error, _} = Policy.plan(s, [{:hide, 99}])
  end

  test "a program can pick the window" do
    s = three() |> go({:title, 2, "a\tb\nc"})
    assert {_, [{:pick_with, "x", list}]} = run(s, [{:key, {:pick_with, "x"}}])
    assert list == "3\tx\tw3\n2\tx\ta b c\n1\tx\tw1"
    assert {_, []} = run(desk(), [{:key, {:pick_with, "x"}}])
    assert key(s, {:activate, 99}) == s
  end

  test "the list of shortcuts" do
    config =
      Slussen.Config.merge(Slussen.Config.defaults(), %{
        keys: %{"super+w" => :terminal, "super+space" => {:spawn, "x y"}, "mute" => {:spawn, "z"}},
        help: %{"super+space" => "Launcher"}
      })

    rows = Slussen.Help.rows(config)
    assert {"Super+Return, Super+W", "Terminal"} in rows
    assert {"Super+arrows", "Focus the window that way"} in rows
    assert [{_, "This list"}, {"Super+A", "Ask" <> _}, {"Super+S", _}, {"Super+T", _} | _] = rows
    assert {"Super+Shift+Left/Right", "To another monitor"} in rows
    assert {"Super+/, Super+?", "This list"} in rows
    assert {"Super+Space", "Launcher"} in rows
    assert {"Super+X, Right-click desktop", "Window menu"} in rows
    assert {"Super+left-drag", "Move"} in rows
    assert Enum.uniq_by(rows, &elem(&1, 1)) == rows
    # What belongs together is together, also with the mouse.
    texts = Enum.map(rows, &elem(&1, 1))
    at = fn start -> Enum.find_index(texts, &String.starts_with?(&1, start)) end
    order = ["Tell", "Next recent", "Previous recent", "Focus", "Move:", "Resize:"]
    order = order ++ ["Snap", "Hide", "Bring back", "Undo", "Terminal", "Launcher", "Log out"]
    order = Enum.map(order, at)
    assert order == Enum.sort(order)
    assert Enum.at(texts, at.("Move:") + 1) == "Move"
    assert List.last(texts) == "Log out"
    no_key = Slussen.Config.merge(config, %{keys: %{"super+x" => nil}})
    assert {"Right-click desktop", "Window menu"} in Slussen.Help.rows(no_key)
    refute Enum.any?(rows, fn {keys, _} -> keys =~ ~r/mute|backtab/i end)
    assert length(Slussen.Help.lines(config, 100)) == length(rows)
    assert length(Slussen.Help.lines(config, 10)) <= 10

    s = three() |> key(:help)
    {_, y, _, h} = s.menu.rect
    assert y >= 30 and y + h <= 800
    assert key(s, :help).menu == nil
    assert go(s, {:desktop, :press, @left, {500, 400}}).menu == nil
    # Another shortcut closes it and does its work.
    assert %{menu: nil, focus: 2} = s |> key(:hide)
    assert (s |> go({:locked, true}) |> key(:help)).menu == nil
  end

  test "older state gets the fields newer code needs" do
    s = three()

    old = %{
      Map.delete(s, :history)
      | windows: Map.new(s.windows, fn {id, w} -> {id, Map.drop(w, [:snap, :glide])} end)
    }

    assert Policy.migrate(old) == s |> Map.put(:history, [])
  end

  test "random events never crash it or lose track of a window" do
    :rand.seed(:exsss, {1, 2, 3})
    config = Slussen.Config.defaults()

    actions =
      Map.values(config.keys) ++
        [:cancel, :accept, {:select, 1}, {:select, -1}, :unhide, :new, :swap, {:eyg, "x"}, :ask]

    pick = &Enum.random/1
    at = fn -> {:rand.uniform(1100) - 50, :rand.uniform(900) - 50} end

    for _ <- 1..60 do
      Enum.reduce(1..150, desk(), fn n, s ->
        id = pick.([0 | Map.keys(s.windows)])

        event =
          pick.([
            {:new, n,
             %{
               identifier: "i#{n}",
               title: "t",
               app_id: nil,
               parent: pick.([nil, id]),
               hints: {0, 0, 0, 0}
             }},
            {:size, id, :rand.uniform(500), :rand.uniform(500)},
            {:closed, id},
            {:parent, id, pick.([nil | Map.keys(s.windows)])},
            {:interact, id},
            {:key, pick.(actions)},
            {:key, pick.(actions)},
            {:key,
             pick.([
               :undo,
               :overview,
               {:cycle, 1},
               :help,
               :resize_mode,
               :move_mode,
               {:select_side, 1},
               :cancel,
               {:find, "t"},
               {:snap, :left},
               {:snap, :down}
             ])},
            {:mods, pick.([0, 8])},
            {:border_press, id, pick.([1, 5, 10]), pick.([@left, @right])},
            {:op_delta, :rand.uniform(200) - 100, :rand.uniform(200) - 100},
            :op_release,
            {:grab, pick.([:move, :resize])},
            {:desktop, pick.([:press, :release, :motion]), pick.([@left, @right]), at.()},
            {:request, id,
             pick.([
               :maximize,
               :unmaximize,
               :minimize,
               {:fullscreen, nil},
               :exit_fullscreen,
               :move,
               {:resize, 5}
             ])},
            {:output, 2, {1000, 0, 800, 600}, {1000, 0, 800, 600}},
            {:output_gone, 2},
            {:locked, pick.([true, false])}
          ])

        s =
          case event do
            {:closed, 0} -> s
            {:border_press, 0, _, _} -> s
            # Its parent cannot be itself.
            {:parent, i, i} -> s
            e -> go(s, e)
          end

        ids = s.windows |> Map.keys() |> Enum.sort()
        assert Enum.sort(s.stack) == ids, inspect(event)
        assert Enum.sort(s.mru) == ids, inspect(event)

        assert s.focus == nil or (s.windows[s.focus] && not s.windows[s.focus].hidden),
               inspect(event)

        Policy.snapshot(s)
        s
      end)
    end
  end
end
