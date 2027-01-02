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

    keys =
      keys
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.sort()
      |> Enum.map(fn {{_, text}, keys} -> {join(keys), text} end)

    mouse =
      for {button, action} <- Enum.sort(config.pointer) do
        {mods, [button]} = button |> String.split("+") |> Enum.split(-1)
        {Enum.map_join(mods, &(pretty(&1) <> "+")) <> button <> "-drag", elem(describe(action), 1)}
      end

    mouse =
      mouse ++
        [{"Drag a border", "Resize; right button moves"}, {"Right-click desktop", "Window menu"}]

    # What a key does too goes on the row of the key.
    {same, mouse} = Enum.split_with(mouse, fn {_, text} -> List.keymember?(keys, text, 1) end)

    keys =
      for {key, text} <- keys,
          do: {Enum.join([key | for({how, ^text} <- same, do: how)], ", "), text}

    keys ++ mouse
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

  # The number is where it goes in the list.
  defp describe({:locked, action}), do: describe(action)
  defp describe(:help), do: {0, "This list"}
  defp describe(:terminal), do: {1, "Terminal"}
  defp describe({:find, text}), do: {2, "Go to #{text}"}
  defp describe({:find, text, _}), do: {2, "Go to #{text}, or start it"}
  defp describe({:cycle, step}) when step > 0, do: {3, "Next recent window"}
  defp describe({:cycle, _}), do: {4, "Previous recent window"}
  defp describe({:cycle_app, step}) when step > 0, do: {3, "Next window of the same program"}
  defp describe({:cycle_app, _}), do: {4, "Previous window of the same program"}
  defp describe({:focus, _}), do: {5, "Focus the window that way"}
  defp describe(:overview), do: {4, "All windows at once"}
  defp describe({:pick_with, _}), do: {4, "Pick a window"}
  defp describe(:close), do: {6, "Close"}
  defp describe(:fullscreen), do: {7, "Fullscreen, and back"}
  defp describe(:maximize), do: {8, "Maximize, and back"}
  defp describe({:snap, _}), do: {9, "Snap to a half or quarter"}
  defp describe({:to_output, _}), do: {10, "To another monitor"}
  defp describe(:move_mode), do: {10, "Move: arrows or pointer, Return"}
  defp describe(:resize_mode), do: {10, "Resize: arrows, Shift+arrows or pointer, Return"}
  defp describe(:new), do: {1, "New window: sweep out its place"}
  defp describe(:swap), do: {10, "Swap two windows: click on them"}

  defp describe({:eyg, file}),
    do: {10, file |> Path.basename(".eyg") |> String.replace("_", " ") |> String.capitalize()}

  defp describe(:ask), do: {1, "Ask: say what to do with the windows"}
  defp describe(:hide), do: {11, "Hide"}
  defp describe(:unhide), do: {12, "Bring back"}
  defp describe(:undo), do: {13, "Undo a move, resize or hide"}
  defp describe(:menu), do: {14, "Window menu"}
  defp describe({:spawn, command}), do: {15, String.slice(command, 0, 40)}
  defp describe(:exit), do: {17, "Log out"}
  defp describe(:move), do: {16, "Move"}
  defp describe(:resize), do: {16, "Resize"}
  defp describe(other), do: {16, other |> inspect() |> String.slice(0, 40)}
end
