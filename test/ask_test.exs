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

  test "what is sent to the model, and what comes back" do
    s = desk([{1, "foot"}, {2, "secrets"}, {3, "firefox"}])
    model = model([fenced(@left), "```eyg\nx\n```"]) |> Map.put(:leave_out, ["firefox"])
    assert {:ok, answer} = Ask.chat([{"User", "to the left"}], Policy, s, model)
    assert answer == %{said: "Here it is:", code: @left, answer: fenced(@left)}
    # The newest that is not left out.
    steps = [{:place, 2, {4, 34, 400, 300}}, {:focus, 2}]
    assert Ask.rehearse(@left, Policy, s, model) == {:ok, steps}

    assert_receive {:asked, headers, %{"model" => "m", "messages" => [system, user]}}
    assert headers =~ "POST /v1/chat/completions"
    assert headers =~ "authorization: Bearer k3y"
    assert system["content"] =~ "perform Desktop"
    assert user["content"] =~ "to the left"
    assert user["content"] =~ "secrets"
    refute user["content"] =~ "firefox"
    refute user["content"] =~ "t3"

    # The desktop only comes with the last turn.
    turns = [{"User", "to the left"}, {"Model", answer.answer}, {"User", "wider"}]
    assert {:ok, %{said: "", code: "x\n"}} = Ask.chat(turns, Policy, s, model)
    assert_receive {:asked, _, %{"messages" => [_, one, two, three]}}
    assert {one["content"], two["role"]} == {"to the left", "assistant"}
    assert three["content"] =~ "secrets"

    # Of a long conversation only the end, which begins with the user.
    long = for i <- 1..20, who <- ["User", "Model"], do: {who, "#{who} #{i}"}
    model = model(["```eyg\nx\n```"])
    assert {:ok, _} = Ask.chat(long ++ [{"User", "last"}], Policy, s, model)
    assert_receive {:asked, _, %{"messages" => [_, first | rest]}}
    assert {first["role"], first["content"], length(rest)} == {"user", "User 16", 10}
  end

  test "what does not work" do
    s = desk([{1, "foot"}])
    assert Ask.rehearse(@left, Policy, desk([])) == {:say, "No window is open."}
    assert {:error, "it did not perform Plan" <> _} = Ask.rehearse(~s|""|, Policy, s)
    # It does not get to wait for the user, or to use the model.
    assert {:error, "type check" <> _} = Ask.rehearse("perform PickWindow([])", Policy, s)
    assert {:error, "type check" <> _} = Ask.rehearse("perform Model([])", Policy, s)
    far = String.replace(@left, "x: border", "x: 5000")
    assert {:error, why} = Ask.rehearse(far, Policy, s)
    assert why =~ "off the screen"

    say = &Ask.chat([{"User", "x"}], Policy, s, &1)
    assert {:error, "the model's server answered 429: Busy"} = say.(model([{429, "Busy"}]))
    assert {:error, "the model's answer was too long" <> _} = say.(model([:cut_off]))

    capture_log(fn ->
      assert {:error, "no answer" <> _} = say.(%{url: "http://127.0.0.1:1/v1", name: "m"})
    end)
  end

  test "giving up closes the connection, so that the server is free again" do
    {:ok, l} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(l)
    model = %{url: "http://127.0.0.1:#{port}/v1", name: "m"}
    pid = spawn(fn -> Ask.chat([{"User", "x"}], Policy, desk([]), model) end)
    {:ok, c} = :gen_tcp.accept(l, 5_000)
    {:ok, _} = :gen_tcp.recv(c, 0, 5_000)
    send(pid, :stop)
    closed = fn closed -> with {:ok, _} <- :gen_tcp.recv(c, 0, 5_000), do: closed.(closed) end
    assert closed.(closed) == {:error, :closed}
  end

  test "the key from a command" do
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
