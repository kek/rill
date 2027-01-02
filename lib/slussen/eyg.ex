defmodule Slussen.Eyg do
  @moduledoc """
  Runs an interaction that is written in [EYG](https://eyg.run), such as
  `priv/eyg/swap.eyg`, for the action `{:eyg, file}`.

  | Effect | Argument | Answer |
  |---|---|---|
  | `PickWindow` | windows that stand out meanwhile, as `[window]` | the window that is clicked on |
  | `Sweep` | `{}` | the rectangle that is swept out |
  | `Rect` | a window | where it is |
  | `Desktop` | `{}` | `{windows, monitors, border}`, as in `priv/eyg/ask.md` |
  | `Plan` | steps, see below | `{}` when all of it could be done, else nothing is |

  These are for a program with a box of its own in the upper left corner of the screen, such as
  `priv/eyg/ask.eyg`. The box opens with the first of them, and closes when the program ends.
  Other windows can be used meanwhile.

  Escape only hides the box, and stops the model. The program goes on waiting. The key that
  started it opens the box again. After ten minutes without that, it is ended. With a list
  from `Choose` it ends at once.

  | Effect | Argument | Answer |
  |---|---|---|
  | `Box` | lines of text, which replace those in the box | `{}` at once |
  | `Page` | a long text, such as a program | `{}` at once. It can be scrolled, and is there until the next `Box` |
  | `Line` | `{empty, tab, new}`: what Return on an empty line, Tab and Ctrl+N do, or `""` | `Text(text)` that the user wrote, `Tab({})` or `New({})` |
  | `Close` | `{}` | `{}` at once. The box is hidden, as by Escape |
  | `Preview` | steps, as for `Plan`; none to take it away | what does not show as a place, as lines. Nothing moves |
  | `Model` | `[User(text), Model(text), …]` | `{said, code, answer}` from the model in the config, which is also told about the desktop |
  | `Rehearse` | a program | `{steps, text}`: what it would do, and how it ended |
  | `Keep` | `{text, code}` | `{}`; what Super+S saves |
  | `Saved` | `{}` | the programs next to the config, newest first, as `[{name, text}]` |
  | `Choose` | `{items, choose, delete}`: what to choose from, as from `Saved`, and what Return and Delete do, or `""` | `Chosen(name)` or `Delete(name)`. Writing finds what is like that |
  | `Run` | a name from `Saved` | only if it cannot. This program ends, and that one runs |
  | `Trash` | a name from `Saved` | `{}` when the file is in the trash |

  A program with a box cannot use `PickWindow` and `Sweep` after the box has opened.

  The steps of a plan are `Place({window, rect})`, `Focus(window)`, `Hide(window)` and
  `Show(window)`. A window is a number, and a rectangle is `{x, y, width, height}`. The answers come as
  `Ok(answer)` or `Error(reason)`. There are no other effects: a program that uses one is
  refused before it runs, so what is in the file cannot close windows, start applications, or
  read what is in a window other than its title. With `Model` it can send what it knows to the
  model in the config.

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

  @doc """
  What it asks for after these answers: `{:ask, request}`, `{:done, text}` or an error. The
  options are `timeout`, and `effects` with the names of those it may use if not all.
  """
  def next(code, answers, opts \\ []) do
    effects = if only = opts[:effects], do: Map.take(effects(), only), else: effects()
    at = :counters.new(1, [])

    handler = fn effect, argument ->
      :counters.add(at, 1, 1)

      case Enum.fetch(answers, :counters.get(at, 1) - 1) do
        {:ok, answer} -> answer(effect, answer)
        :error -> {:fatal, {:ask, request(effect, argument)}}
      end
    end

    case EygHost.Evaluator.run(code, effects, handler, timeout: opts[:timeout] || @timeout) do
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

    window =
      record(
        window: integer(),
        program: string(),
        title: string(),
        rect: rect,
        focused: boolean(),
        hidden: boolean()
      )

    desktop = record(windows: list(window), monitors: list(rect), border: integer())

    step =
      union(
        Place: record(window: integer(), rect: rect),
        Focus: integer(),
        Hide: integer(),
        Show: integer()
      )

    item = record(name: string(), text: string())

    %{
      "PickWindow" => effect(list(integer()), integer()),
      "Sweep" => effect(record([]), rect),
      "Rect" => effect(integer(), rect),
      "Desktop" => effect(record([]), desktop),
      "Plan" => effect(list(step), record([])),
      "Box" => effect(list(string()), record([])),
      "Page" => effect(string(), record([])),
      "Line" =>
        effect(
          record(empty: string(), tab: string(), new: string()),
          union(Text: string(), Tab: record([]), New: record([]))
        ),
      "Close" => effect(record([]), record([])),
      "Preview" => effect(list(step), list(string())),
      "Model" =>
        effect(
          list(union(User: string(), Model: string())),
          record(said: string(), code: string(), answer: string())
        ),
      "Rehearse" => effect(string(), record(steps: list(step), text: string())),
      "Keep" => effect(record(text: string(), code: string()), record([])),
      "Saved" => effect(record([]), list(item)),
      "Choose" =>
        effect(
          record(items: list(item), choose: string(), delete: string()),
          union(Chosen: string(), Delete: string())
        ),
      "Run" => effect(string(), record([])),
      "Trash" => effect(string(), record([]))
    }
  end

  defp request("PickWindow", marked), do: {:pick_window, marked}
  defp request("Sweep", _), do: :sweep
  defp request("Rect", id), do: {:rect, id}

  defp request("Desktop", _), do: :desktop
  defp request("Plan", steps), do: {:plan, Enum.map(steps, &step/1)}
  defp request("Box", lines), do: {:box, lines}
  defp request("Page", text), do: {:page, text}

  defp request("Line", %{"empty" => empty, "tab" => tab, "new" => new}),
    do: {:line, %{empty: empty, tab: tab, new: new}}

  defp request("Close", _), do: {:close, nil}

  defp request("Preview", steps), do: {:preview, Enum.map(steps, &step/1)}

  defp request("Model", turns),
    do: {:model, for(%{"tag" => who, "value" => text} <- turns, do: {who, text})}

  defp request("Rehearse", code), do: {:rehearse, code}
  defp request("Keep", %{"text" => text, "code" => code}), do: {:keep, %{text: text, code: code}}

  defp request("Saved", _), do: {:saved, nil}

  defp request("Choose", %{"items" => items, "choose" => choose, "delete" => delete}) do
    items = for %{"name" => name, "text" => text} <- items, do: %{name: name, text: text}
    {:choose, %{items: items, choose: choose, delete: delete}}
  end

  defp request("Run", name), do: {:run, name}
  defp request("Trash", name), do: {:trash, name}

  defp step(%{"tag" => "Place", "value" => %{"window" => id, "rect" => r}}),
    do: {:place, id, {r["x"], r["y"], r["width"], r["height"]}}

  defp step(%{"tag" => "Focus", "value" => id}), do: {:focus, id}
  defp step(%{"tag" => "Hide", "value" => id}), do: {:hide, id}
  defp step(%{"tag" => "Show", "value" => id}), do: {:show, id}

  defp answer(_, {:error, reason}), do: {:error, String.slice(reason, 0, 500)}

  defp answer(effect, :ok) when effect in ["Plan", "Box", "Page", "Keep", "Close", "Trash"],
    do: {:ok, %{}}

  defp answer(effect, value) when effect in ["Preview", "Model", "Saved"], do: {:ok, value}

  defp answer("Choose", {:chosen, name}), do: {:ok, tag("Chosen", name)}
  defp answer("Choose", {:delete, name}), do: {:ok, tag("Delete", name)}
  defp answer("Line", :tab), do: {:ok, tag("Tab", %{})}
  defp answer("Line", :new), do: {:ok, tag("New", %{})}
  defp answer("Line", text), do: {:ok, tag("Text", text)}

  defp answer("Rehearse", %{steps: steps, text: text}),
    do: {:ok, %{steps: Enum.map(steps, &tagged/1), text: text}}

  defp answer("PickWindow", id), do: {:ok, id}
  defp answer("Sweep", nil), do: {:error, "too small"}
  defp answer("Rect", nil), do: {:error, "no such window"}
  defp answer("Desktop", desktop), do: {:ok, desktop(desktop)}
  defp answer(_, rect), do: {:ok, rect(rect)}

  defp tagged({:place, id, rect}), do: tag("Place", %{window: id, rect: rect(rect)})
  defp tagged({:focus, id}), do: tag("Focus", id)
  defp tagged({:hide, id}), do: tag("Hide", id)
  defp tagged({:show, id}), do: tag("Show", id)
  defp tag(name, value), do: %{"tag" => name, "value" => value}

  @doc "What `Slussen.Policy.desktop/1` says, as a program sees it."
  def desktop(desktop) do
    %{
      windows:
        for w <- desktop.windows do
          %{
            window: w.id,
            program: w.app_id || "",
            title: String.slice(w.title || "", 0, 200),
            rect: rect(w.rect),
            focused: w.focused,
            hidden: w.hidden
          }
        end,
      monitors: for(o <- desktop.outputs, do: rect(o.area)),
      border: desktop.border
    }
  end

  defp rect({x, y, w, h}), do: %{x: x, y: y, width: w, height: h}
end
