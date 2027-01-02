defmodule Slussen.Fuzzy do
  @moduledoc """
  Finds things by a few letters of them. Every word of what is written must be there, its
  letters in order but not always next to each other. Case and accents do not matter.
  """

  @doc "Those of `items` whose `text.(item)` matches, the best first, else as they came."
  def filter(items, query, text) do
    case query |> fold() |> String.split() do
      [] ->
        items

      words ->
        words = Enum.map(words, &String.graphemes/1)

        scored =
          for item <- items,
              letters = item |> text.() |> fold() |> String.graphemes(),
              score = score(words, letters),
              do: {score, item}

        scored |> Enum.sort_by(&elem(&1, 0)) |> Enum.map(&elem(&1, 1))
    end
  end

  # Lower is better, `nil` when a word is not there.
  defp score(words, letters) do
    Enum.reduce_while(words, 0, fn word, sum ->
      case best(word, letters, " ", nil) do
        nil -> {:halt, nil}
        score -> {:cont, sum + score}
      end
    end)
  end

  # How many letters are between those of the word, and a little less if a word begins there.
  defp best(_, [], _, best), do: best

  defp best([first | more] = word, [letter | rest], before, best) do
    here =
      with true <- first == letter, gaps when gaps != nil <- gaps(more, rest, 0) do
        2 * gaps + if before =~ ~r/\A[\p{L}\p{N}]/u, do: 1, else: 0
      else
        _ -> nil
      end

    # `nil` is more than any number.
    best(word, rest, letter, min(here, best))
  end

  defp gaps([], _, n), do: n
  defp gaps(_, [], _), do: nil
  defp gaps([same | more], [same | rest], n), do: gaps(more, rest, n)
  defp gaps(word, [_ | rest], n), do: gaps(word, rest, n + 1)

  defp fold(text),
    do: text |> String.normalize(:nfd) |> String.replace(~r/\p{M}/u, "") |> String.downcase()
end
