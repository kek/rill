defmodule Slussen.Box do
  @moduledoc """
  The box in the upper left corner, away from notifications, that a program in EYG can have,
  see `Slussen.Eyg`: what it says, and a line to write on. Pure; `Slussen.Policy` has it in
  its state.

  Escape only hides it. The program goes on waiting, and is there when the box opens again.
  """

  @width 420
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
