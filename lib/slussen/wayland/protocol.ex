defmodule Slussen.Wayland.Protocol do
  @moduledoc """
  Request and event signatures, generated from the XML in `priv/protocol` when
  this module is compiled (what `wayland-scanner` does for C).
  """

  @dir Path.expand("../../../priv/protocol", __DIR__)
  @files Path.wildcard(Path.join(@dir, "*.xml"))
  for f <- @files, do: @external_resource(f)

  # One of them has a comment before the XML declaration, which is not allowed.
  read = fn file -> String.replace(File.read!(file), ~r/<\?xml.*?\?>/s, "") end

  attr = fn {:xmlElement, _, _, _, _, _, _, attrs, _, _, _, _}, name ->
    Enum.find_value(attrs, fn a -> if elem(a, 1) == name, do: to_string(elem(a, 8)) end)
  end

  children = fn el, name ->
    for c <- elem(el, 8), elem(c, 0) == :xmlElement, elem(c, 1) == name, do: c
  end

  signature = fn el ->
    args =
      for a <- children.(el, :arg),
          do: {String.to_atom(attr.(a, :type)), attr.(a, :interface)}

    {String.to_atom(attr.(el, :name)), args}
  end

  @interfaces (for file <- @files,
                   {doc, _} =
                     :xmerl_scan.string(:binary.bin_to_list(read.(file)),
                       quiet: true
                     ),
                   i <- children.(doc, :interface),
                   into: %{} do
                 requests =
                   for {r, op} <- Enum.with_index(children.(i, :request)), into: %{} do
                     {name, args} = signature.(r)
                     {name, {op, args, attr.(r, :type) == "destructor"}}
                   end

                 events =
                   for {e, op} <- Enum.with_index(children.(i, :event)),
                       into: %{},
                       do: {op, signature.(e)}

                 {attr.(i, :name),
                  %{
                    version: String.to_integer(attr.(i, :version)),
                    requests: requests,
                    events: events
                  }}
               end)

  # Mix sees changed files by itself, but not added ones.
  def __mix_recompile__?, do: Path.wildcard(Path.join(@dir, "*.xml")) != @files

  def version(interface), do: Map.fetch!(@interfaces, interface).version

  @doc "`{opcode, args, destructor?}`"
  def request(interface, name), do: Map.fetch!(Map.fetch!(@interfaces, interface).requests, name)

  @doc "`{name, args}`"
  def event(interface, opcode), do: Map.fetch!(Map.fetch!(@interfaces, interface).events, opcode)
end
