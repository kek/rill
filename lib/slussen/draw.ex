defmodule Slussen.Draw do
  @moduledoc "Draws the menu and the window switcher into ARGB pixels."

  @doc """
  `menu` is `%{items: [label], hover: index | nil}`; `w`/`h` are in physical
  pixels and `scale` maps the menu's logical sizes onto them.
  """
  def menu(menu, w, h, scale, colors, metrics) do
    border = max(1, round(metrics.border * scale))
    {cw, ch} = Slussen.Font.cell(metrics.font * scale)
    row_h = metrics.row * scale
    inner = w - 2 * border
    edge = pixel(colors.menu_border)
    side = :binary.copy(edge, border)
    line = :binary.copy(edge, w)
    rows = h - 2 * border
    items = List.to_tuple(menu.items)

    body =
      for y <- 0..(rows - 1)//1 do
        i = min(trunc(y / row_h), tuple_size(items) - 1)
        top = round(i * row_h)
        text_y = y - top - div(round(row_h) - ch, 2)
        hover? = i == menu.hover
        bg = pixel(if hover?, do: colors.menu_hover, else: colors.menu_bg)
        fg = pixel(if hover?, do: colors.menu_hover_fg, else: colors.menu_fg)

        middle =
          case elem(items, i) do
            :separator ->
              if y - top == div(round(row_h), 2),
                do: :binary.copy(edge, inner),
                else: :binary.copy(bg, inner)

            label when text_y in 0..(ch - 1)//1 ->
              pad = min(cw, inner)
              # Rounding can have taken a little of the space on the right.
              max_chars = max(div(inner - pad, cw), 0)
              text = label |> String.to_charlist() |> Enum.take(max_chars)
              bits = Slussen.Font.row(text, ch, text_y)
              glyphs = for <<b::1 <- bits>>, into: <<>>, do: if(b == 1, do: fg, else: bg)
              used = pad + div(byte_size(glyphs), 4)
              [:binary.copy(bg, pad), glyphs, :binary.copy(bg, inner - used)]

            _ ->
              :binary.copy(bg, inner)
          end

        [side, middle, side]
      end

    IO.iodata_to_binary([List.duplicate(line, border), body, List.duplicate(line, border)])
  end

  @doc "One line of text in the middle of `w` x `h` physical pixels, on nothing."
  def title(text, w, h, size, rgb) do
    <<r, g, b>> = <<rgb::24>>

    for row <- Slussen.Serif.rows(text, size, w, h), {n, cover} <- row, into: <<>> do
      # The colour is premultiplied.
      [r, g, b] = for c <- [r, g, b], do: div(c * cover + 127, 255)
      :binary.copy(<<Bitwise.bsl(cover, 24) + r * 0x10000 + g * 0x100 + b::native-32>>, n)
    end
  end

  defp pixel(rgb), do: <<0xFF000000 + rgb::native-32>>
end
