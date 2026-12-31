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
