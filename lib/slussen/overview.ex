defmodule Slussen.Overview do
  @moduledoc "Where each window goes when all of them are shown at once. Pure."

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

  defp rows(windows, n) do
    windows
    |> Enum.sort_by(fn {id, {_, y, _, h}} -> {y + h / 2, id} end)
    |> Enum.chunk_every(ceil(length(windows) / n))
    |> Enum.map(fn row -> Enum.sort_by(row, fn {id, {x, _, w, _}} -> {x + w / 2, id} end) end)
  end

  defp width({_, {_, _, w, _}}), do: w
  defp tallest(row), do: row |> Enum.map(fn {_, {_, _, _, h}} -> h end) |> Enum.max()
end
