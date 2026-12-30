defmodule Slussen.Font do
  @moduledoc "Terminus, read from `priv/font` when this module is compiled."

  @dir Path.expand("../../priv/font", __DIR__)
  @files Path.wildcard(Path.join(@dir, "*.bdf"))
  for f <- @files, do: @external_resource(f)

  # Latin, plus the punctuation that turns up in window titles.
  keep = fn c -> c in 32..0x17F or c in 0x2010..0x2026 or c in [0x2190, 0x2192, 0x2022, 0x25CF] end

  @fonts (for file <- @files, into: %{} do
            text = File.read!(file)
            [_, w, h] = Regex.run(~r/^FONTBOUNDINGBOX (\d+) (\d+)/m, text)

            glyphs =
              for [_, code, bits] <-
                    Regex.scan(~r/^ENCODING (\d+)\n.*?^BITMAP\n(.*?)^ENDCHAR/ms, text),
                  code = String.to_integer(code),
                  keep.(code),
                  into: %{} do
                w = String.to_integer(w)

                rows =
                  for row <- String.split(bits) do
                    <<px::bitstring-size(^w), _::bitstring>> = Base.decode16!(row, case: :mixed)
                    px
                  end

                {code, List.to_tuple(rows)}
              end

            {String.to_integer(h), {String.to_integer(w), glyphs}}
          end)

  def heights, do: Map.keys(@fonts)

  @doc "The bundled size closest to `px`, as `{cell_width, cell_height}`."
  def cell(px) do
    h = Enum.min_by(heights(), &abs(&1 - px))
    {elem(@fonts[h], 0), h}
  end

  @doc "One pixel row (a bitstring) of `text`."
  def row(text, h, y) do
    {_, glyphs} = @fonts[h]
    fallback = glyphs[??]
    for c <- text, into: <<>>, do: elem(Map.get(glyphs, c, fallback), y)
  end
end
