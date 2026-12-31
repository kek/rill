defmodule Slussen.Config do
  @moduledoc """
  Defaults, and the user's `~/.config/slussen/config.exs`: an Elixir file whose
  last expression is a map with the settings to change. `keys` are merged into
  the default ones (`nil` removes one), and so are both sets of `colors`, `opacity`, `pointer` and
  `help`. Everything else replaces.
  """

  def defaults do
    %{
      policy: Slussen.Policy,
      border: 4,
      # How far outside the border the mouse still grabs it.
      grab: 8,
      font: 18,
      # The size of the mouse cursor.
      cursor: 24,
      # Milliseconds; 0 turns animations off.
      animation: 160,
      terminal: "foot",
      # For Super+I, see `Slussen.Ask`: what asks for a line of text, and the model.
      prompt: "fuzzel --dmenu --prompt-only 'Windows: '",
      model: nil,
      # Which colors to use: `:light`, `:dark`, or `:auto` to follow the desktop.
      mode: :auto,
      # What each one is for is in the README.
      colors: %{
        light: %{
          focused: 0x55AAAA,
          unfocused: 0x9EEEEE,
          selected: 0x448844,
          outline: 0xDD0000,
          menu_bg: 0xEAFFEA,
          menu_fg: 0x000000,
          menu_hover: 0x448844,
          menu_hover_fg: 0xEAFFEA,
          menu_border: 0x88CC88,
          # The row of windows while Alt+Tab is held: see-through, on dark.
          switcher_bg: 0x4A4A4A,
          switcher_fg: 0xFFFFFF,
          switcher_edge: 0x808080,
          shade: 0x000000
        },
        dark: %{
          focused: 0x66BBBB,
          unfocused: 0x2C5050,
          selected: 0x88CC88,
          outline: 0xFF5555,
          menu_bg: 0x182018,
          menu_fg: 0xDDEEDD,
          menu_hover: 0x88CC88,
          menu_hover_fg: 0x101810,
          menu_border: 0x4A704A,
          switcher_bg: 0x2A2A2A,
          switcher_fg: 0xFFFFFF,
          switcher_edge: 0x606060,
          shade: 0x000000
        }
      },
      # From 0, invisible, to 1, solid.
      opacity: %{outline: 0.3, overview_shade: 0.5, switcher_shade: 0.3},
      keys: %{
        "super+return" => :terminal,
        "super+q" => :close,
        "super+h" => :hide,
        "super+shift+h" => :unhide,
        "super+m" => :move_mode,
        "super+f" => :maximize,
        "super+shift+f" => :fullscreen,
        "super+x" => :menu,
        "super+?" => :help,
        "super+/" => :help,
        "super+r" => :resize_mode,
        "super+`" => :overview,
        "super+z" => :undo,
        "super+i" => :ask,
        "super+left" => {:focus, :left},
        "super+right" => {:focus, :right},
        "super+up" => {:focus, :up},
        "super+down" => {:focus, :down},
        "super+ctrl+left" => {:snap, :left},
        "super+ctrl+right" => {:snap, :right},
        "super+ctrl+up" => {:snap, :up},
        "super+ctrl+down" => {:snap, :down},
        "super+shift+left" => {:to_output, :left},
        "super+shift+right" => {:to_output, :right},
        "super+ctrl+alt+q" => :exit,
        "alt+tab" => {:cycle, 1},
        "alt+shift+tab" => {:cycle, -1},
        "alt+backtab" => {:cycle, -1},
        "alt+shift+backtab" => {:cycle, -1},
        "alt+`" => {:cycle_app, 1},
        "alt+shift+`" => {:cycle_app, -1}
      },
      # What the list of shortcuts calls a key, when it should not guess.
      help: %{},
      # Actions that also work while the screen is locked: `{:locked, action}`.
      pointer: %{"super+left" => :move, "super+right" => :resize}
    }
  end

  def path do
    System.get_env("SLUSSEN_CONFIG") ||
      Path.join(System.get_env("XDG_CONFIG_HOME") || Path.expand("~/.config"), "slussen/config.exs")
  end

  @doc "`{:ok, config}`, or `{:error, message}` when the file does not work."
  def load(path \\ path()) do
    if File.exists?(path) do
      {user, _} = Code.eval_file(path)
      {:ok, merge(defaults(), user)}
    else
      {:ok, defaults()}
    end
  rescue
    e -> {:error, Exception.message(e)}
  catch
    kind, reason -> {:error, inspect({kind, reason})}
  end

  def merge(base, user) do
    config =
      Map.merge(base, user, fn
        k, a, b when k in [:keys, :opacity, :pointer, :help] ->
          Map.merge(a, b)

        :colors, a, b ->
          colors(a, b)

        _, _, b ->
          b
      end)

    config = %{config | keys: Map.reject(config.keys, fn {_, action} -> action == nil end)}
    # Fail here, where the old config can stay, rather than when it is used.
    for {k, _} <- config.keys, do: Slussen.Keys.parse(k)
    for {k, _} <- config.pointer, do: button(k)

    for {k, c} <- Enum.concat(config.colors.light, config.colors.dark),
        do: valid(k, c, is_integer(c) and c in 0..0xFFFFFF)

    valid(:mode, config.mode, config.mode in [:auto, :light, :dark])
    for {k, o} <- config.opacity, do: valid(k, o, is_number(o) and o >= 0 and o <= 1)
    true = is_integer(config.border) and config.border >= 0
    true = config.cursor in 1..512
    # Without the value, which has a key in it.
    model = config.model
    ok = model == nil or (is_map(model) and is_binary(model[:url]) and is_binary(model[:name]))
    ok || raise "model needs a url and a name"
    {:module, _} = Code.ensure_loaded(config.policy)
    config
  end

  @doc "The config with one set of colors, `:light` or `:dark`, as its `colors`."
  def in_mode(%{colors: %{light: _, dark: _} = colors} = config, mode),
    do: %{config | colors: colors[mode]}

  # From before there were two.
  def in_mode(config, _), do: config

  defp colors(base, user) do
    for {mode, set} <- user, reduce: base do
      base ->
        is_map_key(base, mode) || raise "colors are in `light` and `dark`, not #{inspect(mode)}"
        unknown = Map.keys(set) -- Map.keys(base[mode])
        unknown == [] || raise "no such color: #{Enum.map_join(unknown, ", ", &to_string/1)}"
        Map.update!(base, mode, &Map.merge(&1, set))
    end
  end

  defp valid(_, _, true), do: :ok
  defp valid(key, value, false), do: raise("#{key} cannot be #{inspect(value)}")

  def button(text) do
    {mods, [button]} = text |> String.split("+") |> Enum.split(-1)
    code = Map.fetch!(%{"left" => 0x110, "right" => 0x111, "middle" => 0x112}, button)
    {_, mods} = Slussen.Keys.parse(Enum.join(mods ++ ["space"], "+"))
    {code, mods}
  end
end
