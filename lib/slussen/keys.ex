defmodule Slussen.Keys do
  @moduledoc ~S|Turns `"super+shift+q"` into `{keysym, modifiers}`.|
  import Bitwise

  @mods %{"shift" => 1, "ctrl" => 4, "alt" => 8, "super" => 64}
  @named %{
    "return" => 0xFF0D,
    "escape" => 0xFF1B,
    "tab" => 0xFF09,
    "backtab" => 0xFE20,
    "space" => 0x20,
    "backspace" => 0xFF08,
    "delete" => 0xFFFF,
    "left" => 0xFF51,
    "up" => 0xFF52,
    "right" => 0xFF53,
    "down" => 0xFF54,
    "print" => 0xFF61,
    "comma" => 0x2C,
    "plus" => 0x2B,
    "minus" => 0x2D,
    "volume_down" => 0x1008FF11,
    "mute" => 0x1008FF12,
    "volume_up" => 0x1008FF13,
    "play" => 0x1008FF14,
    "previous" => 0x1008FF16,
    "next" => 0x1008FF17,
    "mic_mute" => 0x1008FFB2,
    "brightness_up" => 0x1008FF02,
    "brightness_down" => 0x1008FF03,
    "favorites" => 0x1008FF30,
    "selective_screenshot" => 0x1008127A
  }

  def parse(text) do
    {mods, [key]} = text |> String.downcase() |> String.split("+") |> Enum.split(-1)
    {keysym(key), Enum.reduce(mods, 0, &(Map.fetch!(@mods, &1) ||| &2))}
  end

  defp keysym("0x" <> hex), do: String.to_integer(hex, 16)

  defp keysym("f" <> n = key) when n != "" do
    case Integer.parse(n) do
      {n, ""} -> 0xFFBD + n
      _ -> Map.fetch!(@named, key)
    end
  end

  # Latin-1 keysyms are the character codes, which covers å, ä and ö.
  defp keysym(<<c::utf8>>) when c in 0x20..0xFF, do: c
  defp keysym(name), do: Map.fetch!(@named, name)
end
