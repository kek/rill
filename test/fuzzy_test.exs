defmodule Slussen.FuzzyTest do
  use ExUnit.Case, async: true

  defp find(items, query), do: Slussen.Fuzzy.filter(items, query, & &1)

  test "finds by some of the letters, the best first" do
    items = ["Terminals to the right", "Browser on the left", "Left half", "Återställ allt"]
    assert find(items, "") == items
    assert find(items, "  ") == items
    assert find(items, "left") == ["Browser on the left", "Left half"]
    assert find(items, "trm") == ["Terminals to the right"]
    assert find(items, "ATER") == ["Återställ allt", "Terminals to the right"]
    assert find(items, "å") |> hd() == "Återställ allt"
    # Words in any order.
    assert find(items, "left brow") == ["Browser on the left"]
    assert find(items, "xyz") == []
    # A word that begins so, before letters within one, before letters here and there.
    assert find(["a b c", "xabc", "abc"], "abc") == ["abc", "xabc", "a b c"]
  end
end
