defmodule Slussen.AskTest do
  use ExUnit.Case, async: true
  import ExUnit.CaptureLog
  alias Slussen.{Ask, Policy}
  alias Slussen.Test.Model

  @left """
  match perform Desktop({}) {
    Error(reason) -> { reason }
    Ok({windows, border}) -> {
      match !list_pop(windows) {
        Error(_) -> { "No window is open." }
        Ok({head: w}) -> {
          let rect = {x: border, y: 34, width: 400, height: 300}
          match perform Plan([Place({window: w.window, rect: rect}), Focus(w.window)]) {
            Ok(_) -> { "" }
            Error(reason) -> { reason }
          }
        }
      }
    }
  }
  """

  defp desk(windows) do
    config = Slussen.Config.in_mode(Slussen.Config.defaults(), :light)
    s = go(Policy.new(config), {:output, 1, {0, 0, 1000, 800}, {0, 30, 1000, 770}})

    for {id, app} <- windows, reduce: s do
      s ->
        attrs = %{identifier: "w#{id}", title: "t#{id}", app_id: app, parent: nil}

        s
        |> go({:new, id, Map.put(attrs, :hints, {0, 0, 0, 0})})
        |> go({:size, id, 200, 100})
    end
  end

  defp go(s, event), do: elem(Policy.handle(s, event), 0)
  defp fenced(code), do: "Here it is:\n```eyg\n#{code}```\n"
  defp model(answers), do: %{url: Model.start(answers), name: "m", key: "k3y"}

  test "a program from the model, and what is sent to it" do
    s = desk([{1, "foot"}, {2, "secrets"}, {3, "firefox"}])
    model = model([fenced(@left)]) |> Map.put(:leave_out, ["firefox"])
    # The newest that is not left out.
    steps = [{:place, 2, {4, 34, 400, 300}}, {:focus, 2}]
    assert {:ok, ^steps, @left} = Ask.program("to the left", Policy, s, model)

    assert_receive {:asked, headers, %{"model" => "m", "messages" => [system, user]}}
    assert headers =~ "POST /v1/chat/completions"
    assert headers =~ "authorization: Bearer k3y"
    assert system["content"] =~ "perform Desktop"
    assert user["content"] =~ "to the left"
    assert user["content"] =~ "secrets"
    refute user["content"] =~ "firefox"
    refute user["content"] =~ "t3"
  end

  test "it may try again, and is told why" do
    s = desk([{1, "foot"}])
    far = String.replace(@left, "x: border", "x: 5000")
    model = model([fenced("perform Terminal({})"), fenced(far), fenced(@left)])

    log = capture_log(fn -> assert {:ok, [_, _], @left} = Ask.program("x", Policy, s, model) end)
    assert log =~ "Terminal"

    assert_receive {:asked, _, %{"messages" => [_, _]}}
    assert_receive {:asked, _, %{"messages" => [_, _, _, %{"content" => why}]}}
    assert why =~ "missing row 'Terminal'"
    assert_receive {:asked, _, %{"messages" => [_, _, _, _, _, %{"content" => why}]}}
    assert why =~ "off the screen"

    capture_log(fn ->
      bad = List.duplicate(fenced("let"), 3)
      assert {:error, "parse" <> _} = Ask.program("x", Policy, s, model(bad))
    end)
  end

  test "nothing to do, and no model" do
    assert Ask.program("x", Policy, desk([]), model([@left])) == {:say, "No window is open."}
    s = desk([{1, "foot"}])
    assert {:error, "it did not perform Plan" <> _} = Ask.rehearse(~s|""|, Policy, s)
    # It does not get to wait for the user.
    assert {:error, "type check" <> _} = Ask.rehearse("perform PickWindow([])", Policy, s)

    assert {:error, "the model's server answered 429: Busy"} =
             Ask.program("x", Policy, s, model([{429, "Busy"}]))

    capture_log(fn ->
      nowhere = %{url: "http://127.0.0.1:1/v1", name: "m"}
      assert {:error, "no answer" <> _} = Ask.program("x", Policy, s, nowhere)
    end)
  end

  test "an answer that was cut off, and the key from a command" do
    s = desk([{1, "foot"}])

    assert {:error, "the model's answer was too long" <> _} =
             Ask.program("x", Policy, s, model([:cut_off]))

    key = &Ask.with_key(%{key: &1})
    assert key.({:command, "echo k3y; echo more"}) == {:ok, %{key: "k3y"}}
    assert {:error, "No key" <> _} = key.({:command, "false"})
    assert key.("k3y") == {:ok, %{key: "k3y"}}
    assert Ask.with_key(%{}) == {:ok, %{}}
  end

  test "the example for the model works" do
    [_, code] = Regex.run(~r/```eyg\n(.*?)```/s, File.read!("priv/eyg/ask.md") |> after_example())
    s = desk([{1, "com.mitchellh.ghostty"}, {2, "Firefox"}, {3, "ghostty"}])

    assert {:ok, steps} = Ask.rehearse(code, Policy, s)

    assert Enum.sort(steps) == [
             {:place, 1, {504, 419, 492, 377}},
             {:place, 2, {4, 34, 492, 762}},
             {:place, 3, {504, 34, 492, 377}}
           ]

    assert Ask.rehearse(code, Policy, desk([{1, "x"}])) == {:say, "No browser is open."}
  end

  defp after_example(text), do: text |> String.split("# An example") |> List.last()
end
