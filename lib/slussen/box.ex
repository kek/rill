defmodule Slussen.Box do
  @moduledoc """
  The box in the upper left corner, away from notifications, that a program in EYG can have,
  see `Slussen.Eyg`: what it says, and a line to write on. Pure; `Slussen.Policy` has it in
  its state.

  Escape only hides it. The program goes on waiting, and is there when the box opens again.
  """

  @width 420
  # How many characters wide a list is.
  @list 72
  # How many characters wide a page is.
  @page 100
  # As much as one may write, in characters.
  @max 2000

  @doc "For the program `{:eyg, file, id}`, on the monitor that has the point `spot`."
  def new(program, spot) do
    %{
      program: program,
      answers: [],
      open: true,
      # How many times it has been hidden.
      hidden: 0,
      # What the program waits for: `:line`, `:work`, or `nil` when it runs.
      wait: nil,
      # The last work.
      work: nil,
      lines: [],
      # What Return does on an empty line, and what Tab and Ctrl+N do.
      hint: "",
      tab: "",
      new: "",
      # A long text instead of the lines, and the first row of it that is seen.
      page: nil,
      top: 0,
      # A list to choose from by writing some of it: `items` as `{name, text}`, and what
      # Return and Delete do. `pick` is which of those that match is marked.
      choose: nil,
      pick: 0,
      # What is before and after the cursor.
      before: "",
      after: "",
      # What was written before, newest first, and how far back in it one has gone.
      past: [],
      back: 0,
      # The plan that is shown.
      steps: [],
      spot: spot,
      seq: nil
    }
  end

  @doc "Shows a list. What is written stays, as when something in it was deleted."
  def choose(box, choose), do: clamp(%{box | wait: :choose, choose: choose, page: nil})

  defp clamp(box), do: %{box | pick: box.pick |> min(length(found(box)) - 1) |> max(0)}

  defp found(%{choose: %{items: items}} = box),
    do: Slussen.Fuzzy.filter(items, box.before <> box.after, & &1.text)

  @doc "What a click at a point answers, or `nil`."
  def click(%{wait: :choose} = box, {px, py}, area, m) do
    %{rect: {x, y, w, _}, first: first, list: {from, items}} = list(box, area, m, true)
    row = floor((py - y - m.border) / m.row) - first

    if px >= x and px < x + w and row >= 0 and row < length(items),
      do: {:chosen, Enum.at(found(box), from + row).name}
  end

  def click(_, _, _, _), do: nil

  @doc """
  Something from the keyboard. `{:line, answer, box}` when that is an answer: the text,
  `:tab` or `:new`. Needs to know the size, as `view/4` does, to scroll.
  """
  def input(%{page: page} = box, key, area, m)
      when page != nil and key in [:up, :down, :page_up, :page_down] do
    %{rows: rows, fit: fit} = page(box, area, m)
    by = %{up: -1, down: 1, page_up: 2 - fit, page_down: fit - 2}[key]
    %{box | top: (box.top + by) |> min(length(rows) - fit) |> max(0)}
  end

  def input(%{choose: %{}} = box, key, area, m)
      when key in [:up, :down, :page_up, :page_down] do
    %{list: {_, items}} = list(box, area, m, true)
    by = %{up: -1, down: 1, page_up: -length(items), page_down: length(items)}[key]
    clamp(%{box | pick: box.pick + by})
  end

  def input(%{choose: %{}} = box, key, _, _)
      when key == :return or (key == :delete and box.after == "") do
    item = Enum.at(found(box), box.pick)

    cond do
      box.wait != :choose or item == nil -> box
      key == :return -> {:line, {:chosen, item.name}, box}
      box.choose.delete != "" -> {:line, {:delete, item.name}, box}
      true -> box
    end
  end

  # The best is marked when something else is written.
  def input(%{choose: %{}} = box, key, _, _) do
    now = input(box, key)
    if now.before <> now.after == box.before <> box.after, do: now, else: %{now | pick: 0}
  end

  def input(box, key, _, _), do: input(box, key)

  def input(box, {:text, text}) do
    if String.length(box.before <> box.after) < @max,
      do: %{box | before: box.before <> text},
      else: box
  end

  def input(box, :backspace), do: %{box | before: String.slice(box.before, 0..-2//1)}
  def input(box, :delete), do: %{box | after: String.slice(box.after, 1..-1//1)}
  def input(box, :home), do: %{box | before: "", after: box.before <> box.after}
  def input(box, :end), do: %{box | before: box.before <> box.after, after: ""}
  def input(box, :kill_line), do: %{box | before: ""}
  def input(box, :kill_word), do: %{box | before: String.replace(box.before, ~r/\S*\s*\z/u, "")}

  def input(box, :left) do
    {before, moved} = String.split_at(box.before, -1)
    %{box | before: before, after: moved <> box.after}
  end

  def input(box, :right) do
    {moved, rest} = String.split_at(box.after, 1)
    %{box | before: box.before <> moved, after: rest}
  end

  def input(box, :up), do: recall(box, min(box.back + 1, length(box.past)))
  def input(box, :down), do: recall(box, max(box.back - 1, 0))

  def input(box, :return) do
    text = String.trim(box.before <> box.after)

    cond do
      box.wait != :line -> box
      text != "" -> {:line, text, %{box | before: "", after: "", back: 0, past: [text | box.past]}}
      box.hint != "" -> {:line, "", box}
      true -> box
    end
  end

  def input(%{wait: :line, tab: tab} = box, :tab) when tab != "", do: {:line, :tab, box}

  def input(%{wait: :line, new: new} = box, :new) when new != "",
    do: {:line, :new, %{box | before: "", after: "", back: 0}}

  def input(box, _), do: box

  defp recall(%{back: back} = box, back), do: box

  defp recall(box, back),
    do: %{box | back: back, before: Enum.at([""] ++ box.past, back), after: ""}

  @doc "What to draw, and where, within `area`. `metrics` is that of the menu."
  def view(%{choose: %{}} = box, focused?, area, m) do
    %{rect: rect, rows: rows, first: first, list: {from, items}} = list(box, area, m, focused?)
    hover = if items != [], do: first + box.pick - from
    %{kind: :box, items: rows, hover: hover, rect: rect, focused: focused?}
  end

  def view(%{page: page} = box, focused?, {ox, oy, _, _} = area, m) when page != nil do
    %{rows: rows, fit: fit, width: width, rest: rest} = page(box, area, m, focused?)
    # The screen may have become larger.
    top = box.top |> min(length(rows) - fit) |> max(0)
    items = Enum.slice(rows, top, fit) ++ [:separator] ++ rest
    gap = gap(m)
    rect = {ox + gap, oy + gap, width, length(items) * m.row + 2 * m.border}
    %{kind: :box, items: items, hover: nil, rect: rect, focused: focused?}
  end

  def view(box, focused?, {ox, oy, ow, oh}, m) do
    gap = gap(m)
    width = min(@width, ow - 2 * gap)
    chars = max(floor((width - 2 * m.border) / m.char) - 2, 8)
    fit = max(div(div(oh, 2) - 2 * m.border, m.row), 6)

    cursor = if focused?, do: "|", else: ""
    line = wrap("> " <> box.before <> cursor <> box.after, chars)
    # The cursor is mostly at the end.
    line = Enum.take(line, -div(fit, 2))
    foot = wrap(foot(box, focused?), chars)

    said =
      box.lines
      |> Enum.flat_map(&wrap(&1, chars))
      |> Enum.take(-(fit - length(line) - length(foot) - 1))

    items = said ++ if(said == [], do: [], else: [:separator]) ++ line ++ foot

    height = length(items) * m.row + 2 * m.border
    rect = {ox + gap, oy + gap, width, height}
    %{kind: :box, items: items, hover: nil, rect: rect, focused: focused?}
  end

  defp gap(m), do: 2 * m.border + 8

  # The line to write on is first, so that it stays where it is. `first` is the row that the
  # list begins on, and `list` the part of it that there is room for, and where that begins.
  defp list(box, {ox, oy, ow, oh}, m, focused?) do
    gap = gap(m)
    width = min(ceil((@list + 2) * m.char) + 2 * m.border, ow - 2 * gap)
    chars = max(floor((width - 2 * m.border) / m.char) - 2, 8)
    cursor = if focused?, do: "|", else: ""
    line = wrap("> " <> box.before <> cursor <> box.after, chars) |> Enum.take(-3)
    found = found(box)

    keys =
      cond do
        not focused? -> "Click here to write"
        found == [] -> "Escape: close"
        true -> choose_keys(box.choose)
      end

    nothing = if found == [] and box.choose.items != [], do: ["Nothing like that"], else: []
    below = Enum.flat_map(nothing ++ box.lines ++ [keys], &wrap(&1, chars))
    room = div(oh - 2 * gap - 2 * m.border, m.row) - length(line) - length(below) - 2
    fit = room |> min(length(found)) |> max(0)
    # The marked one is in the middle, if there is more on both sides of it.
    from = (box.pick - div(fit, 2)) |> min(length(found) - fit) |> max(0)
    items = for item <- Enum.slice(found, from, fit), do: shorten(item.text, chars)
    rows = line ++ [:separator] ++ items ++ if(items == [], do: [], else: [:separator]) ++ below

    %{
      rect: {ox + gap, oy + gap, width, length(rows) * m.row + 2 * m.border},
      rows: rows,
      first: length(line) + 1,
      list: {from, items}
    }
  end

  defp choose_keys(%{choose: choose, delete: delete}) do
    delete = if delete != "", do: "  Delete: " <> delete
    "Return: #{choose}#{delete}  Escape: close"
  end

  defp shorten(text, n),
    do: if(String.length(text) > n, do: String.slice(text, 0, n - 1) <> "…", else: text)

  # The text as rows, how many of them there is room for, and what is below it.
  defp page(box, {_, _, ow, oh}, m, focused? \\ true) do
    gap = gap(m)
    width = min(ceil((@page + 2) * m.char) + 2 * m.border, ow - 2 * gap)
    chars = max(floor((width - 2 * m.border) / m.char) - 2, 8)
    rows = for line <- String.split(box.page, ~r/\R/u), row <- cut(line, chars), do: row
    rows = rows |> Enum.reverse() |> Enum.drop_while(&(&1 == "")) |> Enum.reverse()
    cursor = if focused?, do: "|", else: ""
    line = wrap("> " <> box.before <> cursor <> box.after, chars) |> Enum.take(-3)
    fit = div(oh - 2 * gap - 2 * m.border, m.row)
    foot = &wrap(foot(box, focused?) <> &1, chars)
    # All of it, or else with room for how to scroll.
    {fit, rest} =
      case {line ++ foot.(""), line ++ foot.("  Up/Down: scroll")} do
        {rest, _} when length(rows) + length(rest) + 1 <= fit -> {length(rows), rest}
        {_, rest} -> {max(fit - length(rest) - 1, 3), rest}
      end

    %{rows: rows, fit: fit, width: width, rest: rest}
  end

  # As it is, so that one can see how code is indented.
  defp cut(line, n) do
    case line |> String.replace("\t", "  ") |> String.split_at(n) do
      {row, ""} -> [row]
      {row, rest} -> [row | cut(rest, n)]
    end
  end

  defp foot(_, false), do: "Click here or Super+A to write"

  defp foot(box, true) do
    does =
      cond do
        box.wait != :line -> nil
        String.trim(box.before <> box.after) != "" -> "Return: send"
        box.hint != "" -> "Return: " <> box.hint
        true -> "Say what to do with the windows"
      end

    tab = if box.wait == :line and box.tab != "", do: "Tab: " <> box.tab
    new = if box.wait == :line and box.new != "", do: "Ctrl+N: " <> box.new
    Enum.join(Enum.reject([does, tab, "Escape: close", new], &is_nil/1), "  ")
  end

  @doc "`text` as lines of at most `n` characters, broken between words if possible."
  def wrap(text, n) do
    for line <- String.split(text, ~r/\R/u), part <- wrap_line(line, n), do: part
  end

  defp wrap_line(line, n) do
    if String.length(line) <= n do
      [line]
    else
      {first, rest} = String.split_at(line, n)

      case Regex.run(~r/\A(.*\S)(\s+)(\S*)\z/u, first) do
        # Not so near the start that the line becomes almost empty.
        [_, kept, _, word] when byte_size(kept) > 2 and binary_part(rest, 0, 1) != " " ->
          [kept | wrap_line(word <> rest, n)]

        _ ->
          [String.trim_trailing(first) | wrap_line(String.trim_leading(rest), n)]
      end
    end
  end
end
