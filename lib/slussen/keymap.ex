defmodule Slussen.Keymap do
  @moduledoc """
  Turns key codes into text, from the keymap that the compositor sends: text in the format
  of xkb, where everything is spelled out. Pure.

  Knows Shift, Caps Lock, AltGr and several layouts, but not dead keys or input methods.
  """
  import Bitwise
  alias Slussen.Keys

  # Which bits these are is a convention that all common keymaps follow.
  @mods %{
    "Shift" => 1,
    "Lock" => 2,
    "Control" => 4,
    "Mod1" => 8,
    "Alt" => 8,
    "Meta" => 8,
    "Mod2" => 16,
    "NumLock" => 16,
    "Mod3" => 32,
    "LevelFive" => 32,
    "Mod4" => 64,
    "Super" => 64,
    "Mod5" => 128,
    "LevelThree" => 128
  }
  @ctrl 4
  @alt 8
  @super 64

  @named %{
    0xFF08 => :backspace,
    0xFF09 => :tab,
    0xFF55 => :page_up,
    0xFF9A => :page_up,
    0xFF56 => :page_down,
    0xFF9B => :page_down,
    0xFF0D => :return,
    0xFF8D => :return,
    0xFF1B => :escape,
    0xFFFF => :delete,
    0xFF9F => :delete,
    0xFF50 => :home,
    0xFF95 => :home,
    0xFF57 => :end,
    0xFF9C => :end,
    0xFF51 => :left,
    0xFF96 => :left,
    0xFF53 => :right,
    0xFF98 => :right,
    0xFF52 => :up,
    0xFF97 => :up,
    0xFF54 => :down,
    0xFF99 => :down
  }
  @ctrl_keys %{
    ?w => :kill_word,
    ?u => :kill_line,
    ?a => :home,
    ?e => :end,
    ?h => :backspace,
    ?n => :new
  }

  def parse(text) do
    codes =
      for [_, name, code] <- Regex.scan(~r/<([^>]+)>\s*=\s*(\d+)\s*;/, text),
          into: %{},
          do: {name, String.to_integer(code)}

    types =
      for [_, name, body] <- Regex.scan(~r/\btype\s+"([^"]+)"\s*\{(.*?)\};/s, text),
          into: %{},
          do: {name, type(body)}

    [_, symbols] = Regex.run(~r/xkb_symbols.*?\{(.*)/s, text)

    keys =
      for [_, name, body] <- Regex.scan(~r/\bkey\s+<([^>]+)>\s*\{(.*?)\};/s, symbols),
          code = codes[name],
          into: %{},
          do: {code, groups(body)}

    %{types: types, keys: keys}
  end

  defp type(body) do
    levels =
      for [_, mods, level] <- Regex.scan(~r/map\[([^\]]+)\]\s*=\s*(?:Level)?(\d+)/, body),
          mask = mask(mods),
          into: %{},
          do: {mask, String.to_integer(level) - 1}

    [_, mods] = Regex.run(~r/modifiers\s*=\s*([^;]+);/, body)
    %{mods: mask(mods) || 0, levels: levels}
  end

  # `nil` with a modifier that nothing is known about.
  defp mask(mods) do
    mods
    |> String.split("+")
    |> Enum.map(&String.trim/1)
    |> Enum.reduce_while(0, fn
      "none", acc -> {:cont, acc}
      mod, acc -> if bit = @mods[mod], do: {:cont, acc ||| bit}, else: {:halt, nil}
    end)
  end

  # For each layout, the type if it is given, and the symbols.
  defp groups(body) do
    all = ~r/\btype\s*=\s*"([^"]+)"/ |> Regex.run(body, capture: :all_but_first)

    each =
      for [_, n, type] <- Regex.scan(~r/type\[(?:Group)?(\d+)\]\s*=\s*"([^"]+)"/, body),
          into: %{},
          do: {String.to_integer(n), type}

    lists =
      ~r/(?:^|[\s,=])\[([^\]]*)\]/
      |> Regex.scan(body, capture: :all_but_first)
      |> Enum.with_index(1)

    for {[list], n} <- lists do
      symbols = list |> String.split(",") |> Enum.map(&(&1 |> String.trim() |> symbol()))
      {each[n] || (all && hd(all)) || guess(symbols), symbols}
    end
  end

  defp symbol("0x" <> hex), do: String.to_integer(hex, 16)
  defp symbol(<<c::utf8>>), do: c
  defp symbol("U" <> hex = name), do: with(:error <- unicode(hex), do: named(name))
  defp symbol(name), do: named(name)

  defp unicode(hex) do
    case Integer.parse(hex, 16) do
      {c, ""} -> 0x1000000 + c
      _ -> :error
    end
  end

  @names %{
    "slash" => ?/,
    "question" => ??,
    "grave" => ?`,
    "equal" => ?=,
    "at" => ?@,
    "asciitilde" => ?~,
    "period" => ?.,
    "quotedbl" => ?",
    "adiaeresis" => ?ä,
    "odiaeresis" => ?ö,
    "aring" => ?å
  }

  # River writes them as numbers; names are for the few that are written by hand.
  defp named(name) do
    @names[name] || elem(Keys.parse(name), 0)
  rescue
    _ -> nil
  end

  # As xkb does when the type is not given.
  defp guess([_]), do: "ONE_LEVEL"

  defp guess([a, b | more]) do
    cond do
      more == [] and letter?(a, b) -> "ALPHABETIC"
      more == [] and keypad?([a, b]) -> "KEYPAD"
      more == [] -> "TWO_LEVEL"
      letter?(a, b) and match?([c, d | _] when c != d, more) -> four(more)
      letter?(a, b) -> "FOUR_LEVEL_SEMIALPHABETIC"
      true -> "FOUR_LEVEL"
    end
  end

  defp guess(_), do: "ONE_LEVEL"

  defp four([c, d | _]),
    do: if(letter?(c, d), do: "FOUR_LEVEL_ALPHABETIC", else: "FOUR_LEVEL_SEMIALPHABETIC")

  defp letter?(a, b) do
    with a when a != nil <- character(a), b when b != nil <- character(b) do
      a != b and String.upcase(a) == b
    else
      _ -> false
    end
  end

  defp keypad?(symbols), do: Enum.any?(symbols, &(&1 in 0xFF80..0xFFBD))

  @doc """
  What a key, with its code from `wl_keyboard`, means for a line of text: `{:text, "å"}`, a
  name such as `:backspace`, or `nil`.
  """
  def input(map, key, mods, group) do
    symbol = symbol(map, key + 8, mods, group)

    cond do
      (mods &&& @super) != 0 -> nil
      (mods &&& @ctrl) != 0 -> @ctrl_keys[symbol]
      name = @named[symbol] -> name
      (mods &&& @alt) != 0 -> nil
      text = character(symbol) -> {:text, text}
      true -> nil
    end
  end

  defp symbol(map, code, mods, group) do
    case map.keys[code] do
      groups when groups in [nil, []] ->
        nil

      groups ->
        {type, symbols} = Enum.at(groups, rem(group, length(groups)))
        type = map.types[type] || %{mods: 1, levels: %{1 => 1}}
        Enum.at(symbols, Map.get(type.levels, mods &&& type.mods, 0))
    end
  end

  defp character(c) when c in 0x20..0x7E or c in 0xA0..0xFF, do: <<c::utf8>>
  # The keypad.
  defp character(c) when c in 0xFFAA..0xFFB9, do: <<c - 0xFF80::utf8>>
  defp character(0xFFBD), do: "="
  defp character(0x20AC), do: "€"
  defp character(c) when c in 0x1000100..0x110FFFF, do: <<c - 0x1000000::utf8>>
  defp character(_), do: nil
end
