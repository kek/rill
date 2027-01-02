defmodule Slussen.EygTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Slussen.Eyg

  @swap File.read!("priv/eyg/swap.eyg")
  @a {0, 0, 100, 90}
  @b {5, 6, 70, 80}

  test "swap" do
    assert Eyg.next(@swap, []) == {:ask, {:pick_window, []}}
    assert Eyg.next(@swap, [1]) == {:ask, {:pick_window, [1]}}
    assert Eyg.next(@swap, [1, 2]) == {:ask, {:rect, 1}}
    assert Eyg.next(@swap, [1, 2, @a]) == {:ask, {:rect, 2}}
    plan = {:plan, [{:place, 1, @b}, {:place, 2, @a}]}
    assert Eyg.next(@swap, [1, 2, @a, @b]) == {:ask, plan}
    assert Eyg.next(@swap, [1, 2, @a, @b, :ok]) == {:done, ""}
    # One of them is gone.
    assert {:ask, {:plan, [{:place, 1, {0, 0, 0, 0}}, _]}} = Eyg.next(@swap, [1, 2, @a, nil])
    assert Eyg.next(@swap, [1, 2, @a, nil, {:error, "bad size"}]) == {:done, "bad size"}
  end

  test "a sweep" do
    code = ~s|match perform Sweep({}) { Ok(r) -> { int_to_string(r.width) } Error(e) -> { e } }|
    code = String.replace(code, "int_to_string", "!int_to_string")
    assert Eyg.next(code, []) == {:ask, :sweep}
    assert Eyg.next(code, [@a]) == {:done, "100"}
    assert Eyg.next(code, [nil]) == {:done, "too small"}
  end

  test "what does not work" do
    # Checked before it runs: it does not get to ask for a window.
    code = "let _ = perform PickWindow([])\nperform Terminal({})"
    assert {:error, "type check failed" <> why} = Eyg.next(code, [])
    assert why =~ "Terminal"
    assert {:error, _} = Eyg.next("", [])
    assert {:error, "parse" <> _} = Eyg.next("let", [])
    forever = "let loop = !fix((self, n) -> { self(!int_add(n, 1)) })\nloop(0)"
    assert Eyg.next(forever, [], timeout: 100) == {:error, "it took too long"}
  end

  test "Tell: delete one, and do another" do
    code = File.read!("priv/eyg/tell.eyg")
    [a, b] = for n <- ["a", "b"], do: %{name: n, text: "do #{n}"}
    choose = &{:choose, %{items: &1, choose: "do it", delete: "to the trash"}}

    talk = [
      {{:box, []}, :ok},
      {{:saved, nil}, [a, b]},
      {choose.([a, b]), {:delete, "a"}},
      {{:trash, "a"}, {:error, "no"}},
      {{:box, ["Not deleted: no"]}, :ok},
      {{:saved, nil}, [a, b]},
      {choose.([a, b]), {:delete, "a"}},
      {{:trash, "a"}, :ok},
      {{:box, ["It is in the trash now."]}, :ok},
      {{:saved, nil}, [b]},
      {choose.([b]), {:chosen, "b"}},
      {{:run, "b"}, {:error, "gone"}}
    ]

    answers =
      Enum.reduce(talk, [], fn {request, answer}, answers ->
        assert Eyg.next(code, answers) == {:ask, request}
        answers ++ [answer]
      end)

    assert Eyg.next(code, answers) == {:done, "gone"}
    assert {:ask, {:box, ["Nothing is saved." <> _]}} = Eyg.next(code, [:ok, []])
    assert {:ask, {:choose, %{items: []}}} = Eyg.next(code, [:ok, [], :ok])

    # A program that a model wrote can do none of this.
    for effect <- ["Saved({})", "Run(\"a\")", "Trash(\"a\")"],
        do: assert({:error, _} = Eyg.next("perform #{effect}", [], effects: ["Desktop", "Plan"]))
  end

  test "the box of Super+A: a second try, a change, and then yes" do
    code = File.read!("priv/eyg/ask.eyg")
    m = &%{said: &1, code: "c" <> &1, answer: "a" <> &1}
    steps = [{:place, 1, @a}, {:hide, 2}]
    worked = %{steps: steps, text: ""}
    user = &{"User", &1}
    yes = %{empty: "do it", tab: "source", new: "start over"}

    talk = [
      {{:box, []}, :ok},
      {{:line, %{empty: "", tab: "", new: ""}}, "left"},
      {{:box, ["> left", "Thinking…"]}, :ok},
      {{:model, [user.("left")]}, m.("1")},
      {{:rehearse, "c1"}, {:error, "bad"}},
      {:any, m.("2")},
      {{:rehearse, "c2"}, worked},
      {{:preview, steps}, ["Hide x"]},
      {{:box, ["> left", "2", "Hide x"]}, :ok},
      {{:line, yes}, "why"},
      {:any, :ok},
      {:any, m.("3")},
      # Only an answer: the plan is still there.
      {{:rehearse, "c3"}, %{steps: [], text: "Because."}},
      {{:box, ["> left", "2", "Hide x", "> why", "Because."]}, :ok},
      {{:line, yes}, "more"},
      {:any, :ok},
      {:any, {:error, "Busy"}},
      {:any, :ok},
      # Reading the source, and back again, and then yes from there.
      {{:line, yes}, :tab},
      {{:page, "c2"}, :ok},
      {{:line, %{yes | tab: "back"}}, :tab},
      {{:box, ["> left", "2", "Hide x", "> why", "Because.", "> more", "Busy"]}, :ok},
      {{:line, yes}, :tab},
      {{:page, "c2"}, :ok},
      {{:line, %{yes | tab: "back"}}, ""},
      {{:plan, steps}, :ok},
      {{:keep, %{text: "left", code: "c2"}}, :ok},
      {{:preview, []}, []},
      {{:close, nil}, :ok},
      # Opened again, all of it is there, and the model knows what has happened.
      {{:box, ["> left", "2", "Hide x", "> why", "Because.", "> more", "Busy", "Done."]}, :ok},
      {{:line, %{yes | empty: "", tab: ""}}, "again"},
      {:any, :ok},
      {:again, {:error, "Stopped."}},
      {:any, :ok},
      # Starting over.
      {{:line, %{yes | empty: "", tab: ""}}, :new},
      {{:preview, []}, []},
      {{:box, []}, :ok},
      {{:line, %{empty: "", tab: "", new: ""}}, "new"},
      {:any, :ok}
    ]

    answers =
      for {request, answer} <- talk, reduce: [] do
        answers ->
          assert {:ask, got} = Eyg.next(code, answers)

          case request do
            :any ->
              :ok

            :again ->
              assert {"User", "(The last plan was carried out.) again"} = List.last(elem(got, 1))

            _ ->
              assert got == request
          end

          answers ++ [answer]
      end

    assert Eyg.next(code, answers) == {:ask, {:model, [user.("new")]}}
    # A window was closed meanwhile.
    until = Enum.find_index(talk, &match?({{:plan, _}, _}, &1))
    gone = Enum.take(answers, until) ++ [{:error, "gone"}, []]
    assert {:ask, {:box, lines}} = Eyg.next(code, gone)
    assert List.last(lines) == "Not possible any more: gone"
  end

  test "in a process of its own" do
    Eyg.run(7, "x/swap.eyg", @swap, [1])
    assert_receive {:program, 7, {:ask, 2, {:pick_window, [1]}}}, 5_000

    Eyg.run(8, "x/swap.eyg", @swap, [1, 2, @a, @b, :ok])
    assert_receive {:program, 8, :done}, 5_000
    refute_received {:program, _, _}

    assert capture_log(fn ->
             Eyg.run(9, "x/bad.eyg", "perform Close(1)", [])
             assert_receive {:program, 9, {:say, "bad.eyg: type check" <> _}}, 5_000
             assert_receive {:program, 9, :done}, 5_000
           end) =~ "x/bad.eyg: type check"
  end
end
