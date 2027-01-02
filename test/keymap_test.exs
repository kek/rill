defmodule Slussen.KeymapTest do
  use ExUnit.Case, async: true
  alias Slussen.Keymap

  # As river writes it.
  @map """
  xkb_keymap {
  xkb_keycodes "x" { minimum = 8; <AE02> = 11; <AD01> = 24; <AD11> = 34; <AD12> = 35; <BKSP> = 22; <KP7> = 79; <AD03> = 26; };
  xkb_types "complete" {
    virtual_modifiers NumLock,Alt,LevelThree;
    type "ONE_LEVEL" { modifiers= none; };
    type "TWO_LEVEL" { modifiers= Shift; map[Shift]= 2; };
    type "ALPHABETIC" { modifiers= Shift+Lock; map[Shift]= 2; map[Lock]= 2; };
    type "FOUR_LEVEL" { modifiers= Shift+LevelThree; map[Shift]= 2; map[LevelThree]= 3; map[Shift+LevelThree]= 4; };
    type "KEYPAD" { modifiers= NumLock; map[NumLock]= 2; };
  };
  xkb_symbols "x" {
    key <AE02> {	[ 0x32, 0x22, 0x40, 0xffffff ] };
    key <AD01> {
      type= "ALPHABETIC",
      symbols[1]= [ 0x71, 0x51 ],
      symbols[2]= [ 0x10006ca, 0x10006aa ]
    };
    key <AD11> {	[ 0xe5, 0xc5 ] };
    key <AD12> {	[ 0x40, 0x5e, 0x7e, 0xffffff ] };
    key <BKSP> {	[ 0xff08, 0xff08 ] };
    key <KP7> {	[ 0xff95, 0xffb7 ] };
    key <AD03> {	[ 0xfe51 ] };
    modifier_map Shift { <LFSH> };
  };
  };
  """

  test "letters, with modifiers and another layout" do
    map = Keymap.parse(@map)
    key = fn code, mods, group -> Keymap.input(map, code - 8, mods, group) end

    assert for(m <- [0, 1, 128, 129, 2], do: key.(11, m, 0)) ==
             [{:text, "2"}, {:text, "\""}, {:text, "@"}, nil, {:text, "2"}]

    assert for(m <- [0, 1, 2], do: key.(34, m, 0)) == [{:text, "å"}, {:text, "Å"}, {:text, "Å"}]
    assert key.(35, 128, 0) == {:text, "~"}
    assert key.(24, 0, 1) == {:text, <<0x6CA::utf8>>}
    # With Num Lock.
    assert {key.(79, 0, 0), key.(79, 16, 0)} == {:home, {:text, "7"}}
    assert key.(22, 0, 0) == :backspace
    # Ctrl, Alt and Super do not write. Nor do dead keys, or keys that are not there.
    assert for(m <- [4, 8, 64], do: key.(24, m, 0)) == [nil, nil, nil]
    assert {key.(26, 0, 0), key.(99, 0, 0)} == {nil, nil}
  end
end
