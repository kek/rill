defmodule Slussen.KeysTest do
  use ExUnit.Case, async: true
  alias Slussen.Keys

  test "keysyms and modifiers" do
    assert Keys.parse("super+shift+q") == {?q, 65}
    assert Keys.parse("shift+f10") == {0xFFC7, 1}
    # XF86SelectiveScreenshot, one of those made from the kernel's own codes.
    assert Keys.parse("selective_screenshot") == {0x1008127A, 0}
  end
end
