defmodule Slussen.Help do
  @moduledoc "The list of shortcuts, made from the settings in use. Pure."

  @arrows ~w(left right up down)

  @doc "Lines of text, in as many columns as it takes to stay within `max_rows`."
  def lines(config, max_rows) do
    rows = rows(config)
    count = max(1, ceil(length(rows) / max(max_rows, 1)))
    height = ceil(length(rows) / count)

    columns =
      for column <- Enum.chunk_every(rows, height) do
        wide = column |> Enum.map(fn {keys, _} -> String.length(keys) end) |> Enum.max()
        lines = for {keys, text} <- column, do: String.pad_trailing(keys, wide + 2) <> text
        width = lines |> Enum.map(&String.length/1) |> Enum.max()
        lines = Enum.map(lines, &String.pad_trailing(&1, width))
        lines ++ List.duplicate(String.duplicate(" ", width), height - length(lines))
      end

    columns |> Enum.zip_with(&Enum.join(&1, "    ")) |> Enum.map(&String.trim_trailing/1)
  end

  @doc "`{keys, what they do}`, with keys that do the same thing on one row."
  def rows(config) do
    names = Map.get(config, :help, %{})

    keys =
      for {key, action} <- config.keys,
          # The other way to type Shift+Tab, and keys with their own symbol on them.
          not String.contains?(key, "backtab"),
          String.contains?(key, "+") do
        {rank, text} = describe(action)
        {{rank, names[key] || text}, key}
      end

    drags =
      for {button, action} <- config.pointer do
        {mods, [button]} = button |> String.split("+") |> Enum.split(-1)
        {describe(action), Enum.map_join(mods, &(pretty(&1) <> "+")) <> button <> "-drag"}
      end

    mouse =
      [
        {{24, "Resize; right button moves"}, "Drag a border"},
        {describe(:menu), "Right-click desktop"}
        | drags
      ]
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    # What both a key and the mouse do is on one row.
    keys
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {what, keys} -> {what, [join(keys)]} end)
    |> Map.merge(mouse, fn _, keys, mouse -> keys ++ Enum.sort(mouse) end)
    |> Enum.sort_by(fn {{rank, text}, _} -> {rank, String.downcase(text), text} end)
    |> Enum.map(fn {{_, text}, how} -> {Enum.join(how, ", "), text} end)
  end

  defp join(keys) do
    keys
    |> Enum.map(fn key ->
      {mods, [last]} = key |> String.split("+") |> Enum.split(-1)
      {Enum.map_join(mods, &(pretty(&1) <> "+")), last}
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort()
    |> Enum.flat_map(fn {mods, keys} ->
      case Enum.split_with(@arrows, &(&1 in keys)) do
        {@arrows, _} ->
          [mods <> "arrows" | Enum.map(keys -- @arrows, &(mods <> pretty(&1)))]

        {[_, _ | _] = some, _} ->
          [
            mods <> Enum.map_join(some, "/", &pretty/1)
            | Enum.map(keys -- some, &(mods <> pretty(&1)))
          ]

        _ ->
          Enum.map(Enum.sort(keys), &(mods <> pretty(&1)))
      end
    end)
    |> Enum.join(", ")
  end

  defp pretty("comma"), do: ","
  defp pretty("plus"), do: "+"
  defp pretty("minus"), do: "-"
  defp pretty(key), do: key |> String.replace("_", " ") |> String.capitalize()

  # The number is where it goes in the list. First what one can ask for,
  defp describe({:locked, action}), do: describe(action)
  defp describe(:help), do: {0, "This list"}
  defp describe(:ask), do: {1, "Ask: say what to do with the windows"}
  defp describe(:save), do: {2, "Save what Ask did last"}
  defp describe(:tell), do: {3, "Tell: do something that is saved"}
  # then going to a window,
  defp describe({:cycle, step}) when step > 0, do: {10, "Next recent window"}
  defp describe({:cycle, _}), do: {11, "Previous recent window"}
  defp describe({:cycle_app, step}) when step > 0, do: {12, "Next window of the same program"}
  defp describe({:cycle_app, _}), do: {13, "Previous window of the same program"}
  defp describe({:focus, _}), do: {14, "Focus the window that way"}
  defp describe(:overview), do: {15, "All windows at once"}
  defp describe({:pick_with, _}), do: {16, "Pick a window"}
  # doing something with one,
  defp describe(:move_mode), do: {20, "Move: arrows or pointer, Return"}
  defp describe(:move), do: {21, "Move"}
  defp describe(:resize_mode), do: {22, "Resize: arrows, Shift+arrows or pointer, Return"}
  defp describe(:resize), do: {23, "Resize"}
  defp describe({:snap, _}), do: {25, "Snap to a half or quarter"}
  defp describe(:maximize), do: {26, "Maximize, and back"}
  defp describe(:fullscreen), do: {27, "Fullscreen, and back"}
  defp describe({:to_output, _}), do: {28, "To another monitor"}
  defp describe(:swap), do: {29, "Swap two windows: click on them"}

  defp describe({:eyg, file}),
    do: {30, file |> Path.basename(".eyg") |> String.replace("_", " ") |> String.capitalize()}

  defp describe(:hide), do: {31, "Hide"}
  defp describe(:unhide), do: {32, "Bring back"}
  defp describe(:close), do: {33, "Close"}
  defp describe(:undo), do: {34, "Undo a move, resize or hide"}
  defp describe(:menu), do: {35, "Window menu"}
  # and programs, by name.
  defp describe(:terminal), do: {40, "Terminal"}
  defp describe(:new), do: {41, "New window: sweep out its place"}
  defp describe({:find, text}), do: {42, "Go to #{text}"}
  defp describe({:find, text, _}), do: {42, "Go to #{text}, or start it"}
  defp describe({:spawn, command}), do: {42, String.slice(command, 0, 40)}
  defp describe(:exit), do: {60, "Log out"}
  defp describe(other), do: {50, other |> inspect() |> String.slice(0, 40)}
end
