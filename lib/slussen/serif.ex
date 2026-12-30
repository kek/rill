defmodule Slussen.Serif do
  @moduledoc """
  Text in Noto Serif, smooth and at any size, for the titles under the window
  pictures. Read from `priv/font` when this module is compiled; what it lacks
  comes from Noto Sans Symbols 2.
  """

  alias Slussen.TTF

  @dir Path.expand("../../priv/font", __DIR__)
  @files for f <- ["NotoSerif-Regular.ttf", "NotoSansSymbols2-Regular.ttf"], do: Path.join(@dir, f)
  for f <- @files, do: @external_resource(f)

  # Both have 1000 units to the size.
  @units 1000
  @fonts for f <- @files, do: %{units: 1000} = f |> File.read!() |> TTF.open()

  @ascent 1069
  @descent 293

  @doc "How wide `text` is at `size` pixels."
  def width(text, size), do: text |> glyphs() |> units() |> Kernel.*(size / @units)

  @doc """
  `text` in the middle of `w` x `h` pixels, with "…" when it is too long: a list
  of rows, each a list of `{how many pixels, how covered 0..255}`.
  """
  def rows(text, size, w, h) do
    k = size / @units
    glyphs = fit(glyphs(text), w / k)
    left = max((w - units(glyphs) * k) / 2, 0)
    base = round((h - (@ascent + @descent) * k) / 2 + @ascent * k)

    {marks, _} =
      Enum.reduce(glyphs, {%{}, left}, fn {advance, lines}, {marks, x} ->
        marks =
          Enum.reduce(lines, marks, fn {x0, y0, x1, y1}, marks ->
            edge(marks, x + x0 * k, base - y0 * k, x + x1 * k, base - y1 * k)
          end)

        {marks, x + advance * k}
      end)

    for y <- 0..(h - 1)//1, do: marks |> Map.get(y, []) |> Enum.sort() |> runs(0, 0.0, w)
  end

  defp glyphs(text) do
    for c <- String.to_charlist(text),
        # Joiners and the choice between text and emoji have no looks of their own.
        c not in 0x200B..0x200F and c not in 0xFE00..0xFE0F,
        do: glyph(c)
  end

  defp glyph(c), do: Enum.find_value(fonts(), &TTF.glyph(&1, c)) || TTF.glyph(hd(fonts()), 0)
  defp fonts, do: @fonts

  defp units(glyphs), do: glyphs |> Enum.map(&elem(&1, 0)) |> Enum.sum()

  defp fit(glyphs, room) do
    if units(glyphs) <= room do
      glyphs
    else
      {advance, _} = dots = glyph(?…)

      {kept, _} =
        Enum.reduce_while(glyphs, {[], advance}, fn {a, _} = g, {kept, used} ->
          if used + a <= room, do: {:cont, {[g | kept], used + a}}, else: {:halt, {kept, used}}
        end)

      Enum.reverse([dots | kept])
    end
  end

  ## Filling: every edge leaves marks in the pixels it crosses, whose running
  ## sum along a row is how much of each pixel is inside.

  defp edge(marks, _, y, _, y), do: marks

  defp edge(marks, x0, y0, x1, y1) do
    {sign, x0, y0, x1, y1} = if y0 < y1, do: {1, x0, y0, x1, y1}, else: {-1, x1, y1, x0, y0}
    slope = (x1 - x0) / (y1 - y0)

    Enum.reduce(floor(y0)..(ceil(y1) - 1)//1, marks, fn y, marks ->
      {top, bottom} = {max(y0, y), min(y1, y + 1)}
      {a, b} = {x0 + (top - y0) * slope, x0 + (bottom - y0) * slope}
      new = cross(sign * (bottom - top), min(a, b), max(a, b))
      Map.update(marks, y, new, &(new ++ &1))
    end)
  end

  # `d` is how much of the row's height it covers, going from `a` to `b`.
  defp cross(d, a, b) do
    {first, last} = {floor(a), ceil(b) - 1}

    if last <= first do
      right = d * ((a + b) / 2 - first)
      [{first, d - right}, {first + 1, right}]
    else
      # What lies to the right of the edge, pixel by pixel, and how that changes.
      {marks, before} =
        Enum.map_reduce(first..last, 0.0, fn x, before ->
          {from, to} = {max(a, x), min(b, x + 1)}
          part = (to - from) / (b - a)
          passed = (from - a) / (b - a)
          now = d * (passed + part * (x + 1 - (from + to) / 2))
          {{x, now - before}, now}
        end)

      [{last + 1, d - before} | marks]
    end
  end

  defp runs(_, x, _, w) when x >= w, do: []
  defp runs([], x, _, w), do: [{w - x, 0}]
  defp runs([{at, d} | rest], x, sum, w) when at <= x, do: runs(rest, x, sum + d, w)

  defp runs([{at, _} | _] = marks, x, sum, w) do
    to = min(at, w)
    [{to - x, round(min(abs(sum), 1.0) * 255)} | runs(marks, to, sum, w)]
  end
end
