defmodule Slussen.Anim do
  @moduledoc "Values that move over time: `%{from, to, start, ms}`, or just a value."

  def start(from, to, _now, ms) when from == to or ms <= 0, do: to
  def start(from, to, now, ms), do: %{from: from, to: to, start: now, ms: ms}

  def running?(%{ms: _}), do: true
  def running?(_), do: false

  @doc "Drop an animation that has ended."
  def settle(%{ms: ms} = a, now), do: if(now - a.start >= ms, do: a.to, else: a)
  def settle(v, _), do: v

  def target(%{ms: _} = a), do: a.to
  def target(v), do: v

  @doc "Aim somewhere else without starting over."
  def retarget(%{ms: _} = a, to), do: %{a | to: to}
  def retarget(_, to), do: to

  def value(%{ms: ms} = a, now) do
    t = min(max((now - a.start) / ms, 0.0), 1.0)
    # Fast first, then slowing down.
    lerp(a.from, a.to, 1 - :math.pow(1 - t, 3))
  end

  def value(v, _), do: v

  defp lerp(a, b, t) when is_tuple(a),
    do: Enum.zip_with(Tuple.to_list(a), Tuple.to_list(b), &lerp(&1, &2, t)) |> List.to_tuple()

  defp lerp(a, b, t), do: a + (b - a) * t
end
