defmodule Slussen.Eyg do
  @moduledoc """
  Runs an interaction that is written in [EYG](https://eyg.run), such as
  `priv/eyg/swap.eyg`, for the action `{:eyg, file}`.

  | Effect | Argument | Answer |
  |---|---|---|
  | `PickWindow` | windows that stand out meanwhile, as `[window]` | the window that is clicked on |
  | `Sweep` | `{}` | the rectangle that is swept out |
  | `Rect` | a window | where it is |
  | `Plan` | `[{window, rect}]` | `{}` when all of them could be placed, else none is moved |

  A window is a number, and a rectangle is `{x, y, width, height}`. The answers come as
  `Ok(answer)` or `Error(reason)`. There are no other effects: a program that uses one is
  refused before it runs, so what is in the file can only arrange windows.

  A program ends with text, which is shown if it is not empty.

  It waits in the same way as a `Slussen.Interaction`: as the answers it has got so far,
  with which it is run from the start.
  """

  import EygHost.Contract
  require Logger

  # For the program to get to what it asks for. The user can take any time.
  @timeout 5_000

  @doc """
  Runs it in a process of its own, since it may take long. The caller gets
  `{:program, id, event}`, where the event is `{:ask, n, request}`, with a request as in
  `Slussen.Interaction` that is number `n`, or `{:say, text}` for the user, or `:done`.
  """
  def run(id, file, code, answers) do
    to = self()
    tell = &send(to, {:program, id, &1})
    say = &tell.({:say, "#{Path.basename(file)}: #{&1}"})

    spawn(fn ->
      case next(code, answers) do
        {:ask, request} ->
          tell.({:ask, length(answers) + 1, request})

        {:done, text} ->
          if text != "", do: say.(text)
          tell.(:done)

        {:error, reason} ->
          Logger.error("#{file}: #{reason}")
          say.(reason)
          tell.(:done)
      end
    end)
  end

  @doc "What it asks for after these answers: `{:ask, request}`, `{:done, text}` or an error."
  def next(code, answers, timeout \\ @timeout) do
    at = :counters.new(1, [])

    handler = fn effect, argument ->
      :counters.add(at, 1, 1)

      case Enum.fetch(answers, :counters.get(at, 1) - 1) do
        {:ok, answer} -> answer(effect, answer)
        :error -> {:fatal, {:ask, request(effect, argument)}}
      end
    end

    case EygHost.Evaluator.run(code, effects(), handler, timeout: timeout) do
      {:error, {:ask, request}, _} -> {:ask, request}
      {:ok, %{"ok" => true, "value" => text}, _} -> {:done, if(is_binary(text), do: text, else: "")}
      {:ok, %{"error" => reason}, _} -> {:error, reason}
      {:error, :run_timeout, _} -> {:error, "it took too long"}
      {:error, :evaluator_memory_exceeded, _} -> {:error, "it used too much memory"}
      {:error, reason, _} -> {:error, inspect(reason)}
    end
  rescue
    # Such as an empty file.
    e -> {:error, Exception.message(e)}
  end

  defp effects do
    rect = record(x: integer(), y: integer(), width: integer(), height: integer())

    %{
      "PickWindow" => effect(list(integer()), integer()),
      "Sweep" => effect(record([]), rect),
      "Rect" => effect(integer(), rect),
      "Plan" => effect(list(record(window: integer(), rect: rect)), record([]))
    }
  end

  defp request("PickWindow", marked), do: {:pick_window, marked}
  defp request("Sweep", _), do: :sweep
  defp request("Rect", id), do: {:rect, id}

  defp request("Plan", places) do
    {:plan,
     for %{"window" => id, "rect" => r} <- places do
       {:place, id, {r["x"], r["y"], r["width"], r["height"]}}
     end}
  end

  defp answer(_, {:error, reason}), do: {:error, String.slice(reason, 0, 500)}
  defp answer("Plan", :ok), do: {:ok, %{}}
  defp answer("PickWindow", id), do: {:ok, id}
  defp answer("Sweep", nil), do: {:error, "too small"}
  defp answer("Rect", nil), do: {:error, "no such window"}
  defp answer(_, {x, y, w, h}), do: {:ok, %{x: x, y: y, width: w, height: h}}
end
