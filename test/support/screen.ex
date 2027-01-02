defmodule Slussen.Test.Screen do
  @moduledoc """
  A river without a real screen, with a mouse and keyboard to use it with.
  River only allows one window manager, so this runs slussen as its own program.
  """
  alias Slussen.Wayland.Conn

  # Just the keys the tests press.
  @keymap """
  xkb_keymap {
  xkb_keycodes { minimum = 8; maximum = 255;
    <ESC> = 9; <TAB> = 23; <Q> = 24; <RTRN> = 36; <LFSH> = 50; <X> = 53; <M> = 58; <LALT> = 64; <LWIN> = 133; <H> = 43; <F> = 41; <Z> = 52; <R> = 27; <TLDE> = 49; <LCTL> = 37; <LEFT> = 113; <N> = 57; <S> = 39; <T> = 28; <DELE> = 119; <DOWN> = 116; <RGHT> = 114; <AE07> = 16; <AE11> = 20; <AE02> = 11; <AD11> = 34; <AD02> = 25; <RALT> = 108; <BKSP> = 22; };
  xkb_types { include "complete" };
  xkb_compatibility { include "complete" };
  xkb_symbols {
    key <ESC> { [ Escape ] }; key <TAB> { [ Tab, ISO_Left_Tab ] }; key <Q> { [ q, Q ] };
    key <RTRN> { [ Return ] }; key <LFSH> { [ Shift_L ] }; key <X> { [ x, X ] }; key <M> { [ m, M ] };
    key <H> { [ h, H ] }; key <TLDE> { [ grave ] }; key <R> { [ r, R ] }; key <Z> { [ z, Z ] }; key <LCTL> { [ Control_L ] }; key <LEFT> { [ Left ] }; key <N> { [ n, N ] }; key <S> { [ s, S ] }; key <T> { [ t, T ] }; key <DELE> { [ Delete ] }; key <DOWN> { [ Down ] }; key <RGHT> { [ Right ] }; key <AE07> { [ 7, slash ] }; key <AE11> { [ plus, question ] }; key <F> { [ f, F ] };
    key <AE02> { [ 2, quotedbl, at, asciitilde ] }; key <AD11> { [ aring, Aring ] }; key <AD02> { [ w, W ] }; key <BKSP> { [ BackSpace ] }; key <RALT> { [ ISO_Level3_Shift ] };
    key <LALT> { [ Alt_L ] }; key <LWIN> { [ Super_L ] };
    modifier_map Mod5 { <RALT> }; modifier_map Shift { <LFSH> }; modifier_map Control { <LCTL> }; modifier_map Mod1 { <LALT> }; modifier_map Mod4 { <LWIN> };
  };
  };
  """
  @keys %{
    esc: 1,
    n: 49,
    s: 31,
    t: 20,
    down: 108,
    delete: 111,
    tab: 15,
    q: 16,
    return: 28,
    shift: 42,
    x: 45,
    m: 50,
    alt: 56,
    super: 125,
    h: 35,
    f: 33,
    z: 44,
    r: 19,
    grave: 41,
    ctrl: 29,
    left: 105,
    right: 106,
    # As on a Swedish keyboard: / and ? with Shift.
    seven: 8,
    plus: 12,
    w: 17,
    two: 3,
    å: 26,
    altgr: 100,
    backspace: 14
  }
  @mods %{ctrl: 4, shift: 1, alt: 8, super: 64, altgr: 128}

  def start(dir, opts \\ []) do
    root = opts[:source] || File.cwd!()
    config = opts[:config] || "%{}"
    outputs = opts[:outputs] || 1
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    File.write!("#{dir}/config.exs", config)

    File.write!("#{dir}/init.sh", """
    echo "$WAYLAND_DISPLAY" > #{dir}/display.new && mv #{dir}/display.new #{dir}/display
    export SLUSSEN_SRC=#{root}
    while :; do
      MIX_ENV=prod SLUSSEN_RUN=1 elixir -pa "$SLUSSEN_SRC/_build/prod/lib/*/ebin" --no-halt -e 'Application.ensure_all_started(:slussen, :permanent)' >> #{dir}/slussen.log 2>&1
      sleep 0.3
    done
    """)

    env = [
      {~c"XDG_RUNTIME_DIR", to_charlist(dir)},
      {~c"SLUSSEN_CONFIG", ~c"#{dir}/config.exs"},
      # Where the trash is.
      {~c"XDG_DATA_HOME", ~c"#{dir}/data"},
      {~c"WLR_BACKENDS", ~c"headless"},
      {~c"WLR_RENDERER", to_charlist(System.get_env("SLUSSEN_TEST_RENDERER", "pixman"))},
      {~c"WLR_HEADLESS_OUTPUTS", to_charlist(outputs)},
      {~c"WLR_LIBINPUT_NO_DEVICES", ~c"1"},
      {~c"WAYLAND_DISPLAY", false},
      # Or it would show notifications on the desktop of whoever runs the tests.
      {~c"DBUS_SESSION_BUS_ADDRESS", false},
      {~c"DISPLAY", false}
    ]

    # The shell ends river when the test's port closes, however that happens.
    script =
      "river -no-xwayland -c 'sh #{dir}/init.sh' > #{dir}/river.log 2>&1 & p=$!; read _; kill $p; wait $p"

    port = Port.open({:spawn_executable, "/bin/sh"}, [:binary, args: ["-c", script], env: env])

    display =
      wait(fn ->
        with {:ok, d} <- File.read("#{dir}/display"), do: String.trim(d), else: (_ -> nil)
      end)

    s = %{dir: dir, display: display, port: port}

    wait(fn ->
      match?({:ok, _}, ask(s, "view() != nil")) && ask(s, "view() != nil") == {:ok, "true"}
    end)

    Map.merge(s, input(s))
  end

  def stop(s) do
    if Port.info(s.port), do: Port.command(s.port, "\n")
    wait(fn -> not File.exists?("#{s.dir}/#{s.display}") end)
  end

  @doc "Run code in slussen, as slussenctl does."
  def ask(s, code) do
    path = "#{s.dir}/slussen-#{s.display}.sock"

    with {:ok, c} <- :gen_tcp.connect({:local, path}, 0, [:binary, active: false, packet: 4]),
         :ok <- :gen_tcp.send(c, code),
         {:ok, reply} <- :gen_tcp.recv(c, 0, 60_000) do
      :gen_tcp.close(c)
      {:ok, reply}
    end
  end

  def get(s, code) do
    {:ok, reply} = ask(s, code)
    {value, _} = Code.eval_string(reply)
    value
  end

  def wait(fun, tries \\ 200) do
    fun.() ||
      if tries > 0 do
        Process.sleep(40)
        wait(fun, tries - 1)
      else
        raise "waited too long"
      end
  end

  defp input(s) do
    {:ok, c} = Conn.connect("#{s.dir}/#{s.display}")
    {c, reg} = Conn.create(c, 1, :get_registry, [:new])
    {c, _} = Conn.create(c, 1, :sync, [:new])
    {c, globals} = globals(Conn.flush(c), [])

    global = fn i ->
      Enum.find_value(globals, fn
        {n, ^i, _} -> n
        _ -> nil
      end)
    end

    {c, seat} = Conn.bind(c, reg, global.("wl_seat"), "wl_seat", 5)

    {c, pm} =
      Conn.bind(
        c,
        reg,
        global.("zwlr_virtual_pointer_manager_v1"),
        "zwlr_virtual_pointer_manager_v1",
        2
      )

    {c, pointer} = Conn.create(c, pm, :create_virtual_pointer, [seat, :new])

    {c, km} =
      Conn.bind(
        c,
        reg,
        global.("zwp_virtual_keyboard_manager_v1"),
        "zwp_virtual_keyboard_manager_v1",
        1
      )

    {c, kb} = Conn.create(c, km, :create_virtual_keyboard, [seat, :new])
    {:ok, f} = :file.open("#{s.dir}/keymap", [:raw, :binary, :read, :write])
    :ok = :file.write(f, @keymap <> <<0>>)
    c = Conn.request(c, kb, :keymap, [1, :prim_file.get_handle(f), byte_size(@keymap) + 1])
    {:ok, agent} = Agent.start(fn -> {Conn.flush(c), []} end)
    %{agent: agent, pointer: pointer, keyboard: kb, size: nil}
  end

  defp globals(c, acc) do
    {events, c} = Conn.read(c)
    acc = acc ++ for {_, "wl_registry", :global, args} <- events, do: List.to_tuple(args)

    if Enum.any?(events, &match?({_, "wl_callback", :done, _}, &1)) do
      {c, acc}
    else
      receive(do: ({:"$socket", _, :select, _} -> globals(c, acc)))
    end
  end

  defp send_requests(s, list) do
    Agent.update(s.agent, fn {c, held} ->
      {Conn.flush(
         Enum.reduce(list, c, fn {id, name, args}, c -> Conn.request(c, id, name, args) end)
       ), held}
    end)

    Process.sleep(30)
    s
  end

  def move(s, {x, y}) do
    {w, h} = s.size || {1280, 720}

    send_requests(s, [
      {s.pointer, :motion_absolute, [time(), round(x), round(y), w, h]},
      {s.pointer, :frame, []}
    ])
  end

  def button(s, name, down?) do
    code = %{left: 0x110, right: 0x111}[name]

    send_requests(s, [
      {s.pointer, :button, [time(), code, if(down?, do: 1, else: 0)]},
      {s.pointer, :frame, []}
    ])
  end

  def click(s, name \\ :left), do: s |> button(name, true) |> button(name, false)

  def drag(s, from, to, name \\ :left) do
    {{x1, y1}, {x2, y2}} = {from, to}
    s = s |> move(from) |> button(name, true)
    for i <- 1..4, do: move(s, {x1 + (x2 - x1) * i / 4, y1 + (y2 - y1) * i / 4})
    button(s, name, false)
  end

  def key(s, name, down?) do
    held = Agent.get(s.agent, &elem(&1, 1))
    held = if down?, do: [name | held], else: List.delete(held, name)
    Agent.update(s.agent, fn {c, _} -> {c, held} end)
    mods = held |> Enum.map(&Map.get(@mods, &1, 0)) |> Enum.sum()

    send_requests(s, [
      {s.keyboard, :key, [time(), @keys[name], if(down?, do: 1, else: 0)]},
      {s.keyboard, :modifiers, [mods, 0, 0, 0]}
    ])
  end

  @doc "Press keys together: `[:super, :q]`."
  def chord(s, names) do
    for n <- names, do: key(s, n, true)
    for n <- Enum.reverse(names), do: key(s, n, false)
    s
  end

  def spawn_window(s, title, args \\ []) do
    env = [{"XDG_RUNTIME_DIR", s.dir}, {"WAYLAND_DISPLAY", s.display}]
    n = get(s, "map_size(policy_state().windows)")

    spawn(fn ->
      System.cmd(
        "foot",
        ["--config=/dev/null", "--title=#{title}", "-W", "60x16"] ++ args ++ ["sleep", "1000"],
        env: env,
        stderr_to_stdout: true
      )
    end)

    wait(fn -> get(s, "map_size(policy_state().windows)") > n && window(s, title)[:rect] end)
    window(s, title)
  end

  @doc "Lock the session, as a lock screen does. Ends when the returned process does."
  def lock(s) do
    pid =
      spawn(fn ->
        {:ok, c} = Conn.connect("#{s.dir}/#{s.display}")
        {c, reg} = Conn.create(c, 1, :get_registry, [:new])
        {c, _} = Conn.create(c, 1, :sync, [:new])
        {c, globals} = globals(Conn.flush(c), [])
        {name, i, _} = Enum.find(globals, &(elem(&1, 1) == "ext_session_lock_manager_v1"))
        {c, manager} = Conn.bind(c, reg, name, i, 1)
        {c, lock} = Conn.create(c, manager, :lock, [:new])
        c = Conn.flush(c)
        receive(do: (:unlock -> c |> Conn.request(lock, :unlock_and_destroy) |> Conn.flush()))
        Process.sleep(200)
      end)

    wait(fn -> get(s, "policy_state().locked") end)
    pid
  end

  def window(s, title),
    do:
      get(s, "policy_state().windows |> Map.values() |> Enum.find(& &1.title == #{inspect(title)})")

  def shot(s, name) do
    case System.find_executable("grim") do
      nil ->
        :skipped

      grim ->
        System.cmd(grim, ["#{s.dir}/#{name}.png"],
          env: [{"XDG_RUNTIME_DIR", s.dir}, {"WAYLAND_DISPLAY", s.display}],
          stderr_to_stdout: true
        )
    end
  end

  defp time, do: rem(System.monotonic_time(:millisecond) + 1_000_000_000_000, 0xFFFFFFFF)
end
