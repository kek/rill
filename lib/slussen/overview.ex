defmodule Slussen.Overview do
  @moduledoc "Where pictures of windows go, in the overview and while switching. Pure."

  @doc """
  `windows` is `[{id, rect}]`. Returns `%{id => rect}` within `area`: all at the
  same scale, in rows, about where they were. `gap` is the space between them.
  """
  def layout([], _, _), do: %{}

  def layout(windows, {ax, ay, aw, ah}, gap) do
    {scale, rows} =
      1..length(windows)
      |> Enum.map(fn n ->
        rows = rows(windows, n)
        wide = for r <- rows, do: (aw - gap * (length(r) + 1)) / Enum.sum_by(r, &width/1)
        tall = (ah - gap * (length(rows) + 1)) / Enum.sum_by(rows, &tallest/1)
        {Enum.min([0.75, tall | wide]), rows}
      end)
      |> Enum.max_by(&elem(&1, 0))

    # Too many for the gaps to fit: tiny, but still there.
    scale = max(scale, 0.02)
    used = Enum.sum_by(rows, &(tallest(&1) * scale)) + gap * (length(rows) - 1)

    {places, _} =
      Enum.reduce(rows, {%{}, ay + (ah - used) / 2}, fn row, {places, y} ->
        high = tallest(row) * scale
        used = Enum.sum_by(row, &(width(&1) * scale)) + gap * (length(row) - 1)

        {places, _} =
          Enum.reduce(row, {places, ax + (aw - used) / 2}, fn {id, {_, _, w, h}}, {places, x} ->
            {w, h} = {w * scale, h * scale}
            rect = {round(x), round(y + (high - h) / 2), max(round(w), 1), max(round(h), 1)}
            {Map.put(places, id, rect), x + w + gap}
          end)

        {places, y + high + gap}
      end)

    places
  end

  @doc """
  The same, with the `hidden` windows as small pictures in a row of their own at
  the bottom, in the order given, and the visible ones in the space above.
  """
  def layout(visible, [], area, gap), do: layout(visible, area, gap)

  def layout(visible, hidden, {ax, ay, aw, ah}, gap) do
    n = length(hidden)
    # Closer together when there are many, so that they always fit in one row.
    between = min(gap, aw / (4 * n))
    wide = (aw - between * (n + 1)) / Enum.sum_by(hidden, &width/1)
    scale = Enum.min([0.75, wide, 0.15 * ah / tallest(hidden)])
    high = tallest(hidden) * scale
    used = Enum.sum_by(hidden, &(width(&1) * scale)) + between * (n - 1)
    # The gap below has room for the title of the chosen one.
    top = ay + ah - gap - high

    {places, _} =
      Enum.reduce(hidden, {%{}, ax + (aw - used) / 2}, fn {id, {_, _, w, h}}, {places, x} ->
        {w, h} = {w * scale, h * scale}
        # In the middle of the row, so that the arrows go through them in order.
        rect = {round(x), round(top + (high - h) / 2), max(trunc(w), 1), max(trunc(h), 1)}
        {Map.put(places, id, rect), x + w + between}
      end)

    Map.merge(places, layout(visible, {ax, ay, aw, trunc(top) - ay}, gap))
  end

  @doc """
  One row, in the order given, for `[{id, rect}]`. When not all fit it is the part
  around number `chosen`. All pictures have the same scale, so a window that is
  twice as wide as another is so here too. Returns the rect of it all, and `%{id => {rect, {x, y, width}}}`:
  the picture, and the place of its title, which is `below` high.
  """
  def row(windows, chosen, {ax, ay, aw, ah}, gap, below) do
    n = length(windows)
    wide = ((aw - gap) / n - gap) |> max(0.15 * aw) |> min(0.3 * aw)
    fits = trunc((aw - gap) / (wide + gap) + 0.001) |> max(1) |> min(n)
    first = (chosen - div(fits, 2)) |> min(n - fits) |> max(0)

    # From all of them, also those not shown, so that nothing changes size when the
    # row moves.
    scale = for({_, {_, _, w, h}} <- windows, do: min(wide / w, 0.45 * ah / h)) |> Enum.min()
    scale = min(scale, 1.0)

    sizes =
      for {_, {_, _, w, h}} <- windows,
          do: {max(round(w * scale), 1), max(round(h * scale), 1)}

    tall = sizes |> Enum.map(&elem(&1, 1)) |> Enum.max()
    left = ax + (aw - fits * wide - (fits - 1) * gap) / 2
    top = round(ay + (ah - tall - below) / 2)

    places =
      for {{{id, _}, {w, h}}, i} <-
            Enum.zip(windows, sizes) |> Enum.slice(first, fits) |> Enum.with_index(),
          x = left + i * (wide + gap),
          into: %{},
          do:
            {id,
             {{round(x + (wide - w) / 2), top + tall - h, w, h},
              {round(x), top + tall, trunc(wide)}}}

    {{round(left), top, round(fits * wide + (fits - 1) * gap), tall + below}, places}
  end

  defp rows(windows, n) do
    windows
    |> Enum.sort_by(fn {id, {_, y, _, h}} -> {y + h / 2, id} end)
    |> Enum.chunk_every(ceil(length(windows) / n))
    |> Enum.map(fn row -> Enum.sort_by(row, fn {id, {x, _, w, _}} -> {x + w / 2, id} end) end)
  end

  defp width({_, {_, _, w, _}}), do: w
  defp tallest(row), do: row |> Enum.map(fn {_, {_, _, _, h}} -> h end) |> Enum.max()
end
