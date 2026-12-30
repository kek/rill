defmodule Slussen.TTF do
  @moduledoc """
  The shapes in a TrueType font. No hinting, kerning or variable fonts.
  """

  @doc "The font in `file`, for `glyph/2`."
  def open(<<_::32, count::16, _::48, rest::binary>> = file) do
    tables =
      for <<tag::binary-4, _::32, at::32, size::32 <- binary_part(rest, 0, count * 16)>>,
        into: %{},
        do: {tag, binary_part(file, at, size)}

    <<_::binary-18, units::16, _::binary-30, long::16, _::binary>> = tables["head"]
    <<_::binary-34, metrics::16>> = tables["hhea"]

    offsets =
      case long do
        0 -> for <<x::16 <- tables["loca"]>>, do: 2 * x
        1 -> for <<x::32 <- tables["loca"]>>, do: x
      end

    %{
      units: units,
      map: Map.new(cmap(tables["cmap"])),
      glyf: tables["glyf"],
      loca: List.to_tuple(offsets),
      hmtx: tables["hmtx"],
      metrics: metrics
    }
  end

  @doc """
  What character `code` looks like, or nil: `{advance, lines}` in font units,
  with y upwards and curves already made into short lines. Code 0 is the box
  for characters that are missing.
  """
  def glyph(font, 0), do: shape(font, 0)
  def glyph(%{map: map} = font, code) when is_map_key(map, code), do: shape(font, map[code])
  def glyph(_, _), do: nil

  defp shape(font, id) do
    <<advance::16, _::binary>> =
      binary_part(font.hmtx, 4 * min(id, font.metrics - 1), 4)

    {advance, font |> contours(id) |> Enum.flat_map(&lines/1)}
  end

  ## Which glyph a character has (format 4: the first 65536 characters)

  defp cmap(<<_::16, count::16, rest::binary>> = table) do
    [at | _] =
      for <<_::32, at::32 <- binary_part(rest, 0, count * 8)>>,
          match?(<<4::16, _::binary>>, binary_part(table, at, 2)),
          do: at

    <<_::binary-size(^at), _::48, double::16, _::48, sub::binary>> = table
    n = div(double, 2)
    <<ends::binary-size(^double), _::16, sub::binary>> = sub
    <<starts::binary-size(^double), deltas::binary-size(^double), offsets::binary>> = sub

    for i <- 0..(n - 1),
        first = u16(starts, i),
        first != 0xFFFF,
        code <- first..u16(ends, i),
        id = id(code, first, u16(deltas, i), u16(offsets, i), offsets, i),
        id != 0,
        do: {code, id}
  end

  defp id(code, _, delta, 0, _, _), do: rem(code + delta, 65536)

  defp id(code, first, delta, offset, offsets, i) do
    case u16(offsets, i + div(offset, 2) + code - first) do
      0 -> 0
      id -> rem(id + delta, 65536)
    end
  end

  defp u16(binary, i), do: :binary.decode_unsigned(binary_part(binary, 2 * i, 2))

  ## Outlines: lists of `{x, y, on_curve?}`

  defp contours(font, id) do
    {from, to} = {elem(font.loca, id), elem(font.loca, id + 1)}

    case binary_part(font.glyf, from, to - from) do
      <<>> -> []
      <<n::16-signed, _::64, rest::binary>> when n >= 0 -> simple(n, rest)
      <<_::16, _::64, rest::binary>> -> composite(font, rest)
    end
  end

  defp simple(0, _), do: []

  defp simple(n, data) do
    size = 2 * n
    <<ends::binary-size(^size), skip::16, _::binary-size(skip), data::binary>> = data
    ends = for <<e::16 <- ends>>, do: e
    count = List.last(ends) + 1
    {flags, data} = flags(data, count, [])
    {xs, data} = coordinates(flags, data, 0x02, 0x10, 0, [])
    {ys, _} = coordinates(flags, data, 0x04, 0x20, 0, [])
    points = Enum.zip_with([xs, ys, flags], fn [x, y, f] -> {x, y, Bitwise.band(f, 1) == 1} end)

    {contours, _} =
      Enum.map_reduce(ends, {points, 0}, fn e, {points, at} ->
        {contour, points} = Enum.split(points, e + 1 - at)
        {contour, {points, e + 1}}
      end)

    contours
  end

  defp flags(data, 0, done), do: {Enum.reverse(done), data}

  defp flags(<<f, rest::binary>>, left, done) do
    if Bitwise.band(f, 0x08) != 0 do
      <<more, rest::binary>> = rest
      flags(rest, left - more - 1, List.duplicate(f, more + 1) ++ done)
    else
      flags(rest, left - 1, [f | done])
    end
  end

  defp coordinates([], data, _, _, _, done), do: {Enum.reverse(done), data}

  defp coordinates([f | flags], data, short, same, at, done) do
    {step, data} =
      case {Bitwise.band(f, short) != 0, Bitwise.band(f, same) != 0, data} do
        {true, true, <<d, rest::binary>>} -> {d, rest}
        {true, false, <<d, rest::binary>>} -> {-d, rest}
        {false, true, _} -> {0, data}
        {false, false, <<d::16-signed, rest::binary>>} -> {d, rest}
      end

    coordinates(flags, data, short, same, at + step, [at + step | done])
  end

  # Made of other glyphs, moved and perhaps scaled.
  defp composite(font, <<flags::16, id::16, rest::binary>>) do
    set? = &(Bitwise.band(flags, &1) != 0)

    {dx, dy, rest} =
      if set?.(0x01) do
        <<dx::16-signed, dy::16-signed, rest::binary>> = rest
        {dx, dy, rest}
      else
        <<dx::8-signed, dy::8-signed, rest::binary>> = rest
        {dx, dy, rest}
      end

    # Offsets, not points to line up.
    true = set?.(0x02)

    {{a, b, c, d}, rest} =
      cond do
        set?.(0x08) ->
          <<k::16-signed, rest::binary>> = rest
          {{k, 0, 0, k}, rest}

        set?.(0x40) ->
          <<a::16-signed, d::16-signed, rest::binary>> = rest
          {{a, 0, 0, d}, rest}

        set?.(0x80) ->
          <<a::16-signed, b::16-signed, c::16-signed, d::16-signed, rest::binary>> = rest
          {{a, b, c, d}, rest}

        true ->
          {{16384, 0, 0, 16384}, rest}
      end

    part =
      for contour <- contours(font, id) do
        for {x, y, on?} <- contour,
            do: {(a * x + c * y) / 16384 + dx, (b * x + d * y) / 16384 + dy, on?}
      end

    if set?.(0x20), do: part ++ composite(font, rest), else: part
  end

  ## Lines: `{x0, y0, x1, y1}`

  defp lines(points) when length(points) < 2, do: []

  defp lines(points) do
    # Between two control points there is a point on the curve that is left out.
    [{x, y, _} | _] =
      path =
      points
      |> Enum.zip(tl(points) ++ [hd(points)])
      |> Enum.flat_map(fn
        {{x, y, false} = p, {u, v, false}} -> [p, {(x + u) / 2, (y + v) / 2, true}]
        {p, _} -> [p]
      end)
      |> then(fn path ->
        {before, rest} = Enum.split_while(path, &(not elem(&1, 2)))
        rest ++ before
      end)

    walk(tl(path) ++ [{x, y, true}], {x, y}, [])
  end

  defp walk([], _, done), do: done
  defp walk([{x, y, true} | rest], from, done), do: walk(rest, {x, y}, line(from, {x, y}, done))

  defp walk([{cx, cy, false}, {x, y, true} | rest], {fx, fy} = from, done) do
    {_, done} =
      Enum.reduce(1..4, {from, done}, fn i, {last, done} ->
        t = i / 4
        {a, b, c} = {(1 - t) * (1 - t), 2 * t * (1 - t), t * t}
        # Exactly the last point at the end, or the outline does not close.
        point = {a * fx + b * cx + c * x, a * fy + b * cy + c * y}
        {point, line(last, point, done)}
      end)

    walk(rest, {x, y}, done)
  end

  # Level ones do not matter when filling.
  defp line({_, y}, {_, y}, done), do: done
  defp line({x0, y0}, {x1, y1}, done), do: [{x0, y0, x1, y1} | done]
end
