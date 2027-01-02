# slussen

A small stacking window manager for the [river](https://codeberg.org/river/river)
compositor (0.5 or newer), in the spirit of 9wm and rio. Written in Elixir, and
made to be rewritten while it runs.

- Windows have a thin border and nothing else. Drag it with the **left** button to
  resize, with the **right** to move. Super with either button does the same from
  anywhere in a window.
- A maximized window has no border and fills the screen up to the bar.
- **Right-click the desktop** for the menu. Choose an action, then click the window
  it is for. *New* lets you sweep out where the terminal goes; a plain click leaves
  the place to slussen. *Swap* takes two windows, which change places. Hidden windows are listed at the bottom.
- **Alt+Tab** goes through windows, most recently used first. Nothing is decided
  until Alt is released, so a quick tap always goes back to the previous window.
  Hold Alt to see them in a row, as pictures with titles; the left and right arrows
  work there too. Escape cancels.
- **Alt+`** does the same with only the windows of the focused program.

| Keys | |
|---|---|
| Super+Return | terminal |
| Super+` | all windows at once, small, with hidden ones in a row at the bottom: arrows and Return, or a click |
| Super+Q | close |
| Super+H, Super+Shift+H | hide, bring back |
| Super+F, Super+Shift+F | maximize, fullscreen |
| Super+arrows | focus the nearest window that way |
| Super+Ctrl+arrows | snap to a half; left then up makes a quarter; the opposite way undoes it |
| Super+M, Super+R | move, resize with the arrows or by moving the pointer; Return or a click keeps it, Escape does not. When resizing, the arrows move the right and bottom edges, and Shift+arrows the left and top ones; for a window snapped to the right or the bottom it is the other way around there |
| Super+? or Super+/ | show all shortcuts; any key or click closes it |
| Super+Z | undo the last move, resize, snap, hide or plan |
| Super+A | say what to do with the windows, see [below](#saying-what-to-do) |
| Super+S | save what Ask did last |
| Super+T | *Tell*: find something saved, and it is done |
| Super+X | the menu, at the pointer (arrows and Return work) |
| Super+Shift+Left/Right | to another monitor |
| Super+Ctrl+Alt+Q | end the session |

Nothing needs the mouse. A key can also go to a window by name, or start the
program when there is none: `"super+b" => {:find, "firefox", "firefox"}`.

`:swap` and `:new`, as in the menu, have no keys unless you give them some:
`"super+w" => :swap`. So does an interaction of your own, see [Programs in EYG](#programs-in-eyg).

`{:pick_with, command}` lets a program such as fuzzel choose a window: it gets them
in `$SLUSSEN_WINDOWS`, one per line (id, app id and title, with tabs between), and
prints the id of the one to go to.

Settings go in `~/.config/slussen/config.exs`, an Elixir file that ends in a map. See
`lib/slussen/config.ex` for all of them, and [Colors](#colors) below. It is loaded
again when saved.

## Getting started

You need Linux and:

- [river](https://codeberg.org/river/river) 0.5 or newer. Older ones have their
  window manager built in and do not work; check with `river -version`.
- Elixir 1.18 or newer, on Erlang/OTP 27 or newer. `elixir` and `mix` must be on
  the `PATH`.
- [Gleam](https://gleam.run/getting-started/installing/), to compile the parts that run
  [EYG](#programs-in-eyg).
- [foot](https://codeberg.org/dnkl/foot), or set another `terminal` (below).

Then get slussen and start river with it, from a text console (Ctrl+Alt+F3, say):

    git clone https://github.com/kek/slussen ~/src/slussen
    cd ~/src/slussen
    mix local.hex && mix archive.install hex mix_gleam
    MIX_ENV=prod mix deps.get
    river -c ~/src/slussen/bin/slussen

The first start takes a little longer, since it compiles. Then there is an empty
screen: Super+Return opens a terminal, a right-click the menu, Super+? shows the
shortcuts, and Super+Ctrl+Alt+Q ends the session. You can also run the same command
in a terminal in another Wayland session, to try it in a window; the keys that
session uses itself will not get through.

To have it every time, put this in `~/.config/river/init`, make that executable, and
start `river` without `-c`, or choose River where you log in:

    #!/bin/sh
    # Programs to have running, each with & at the end:
    # waybar &

    # Start slussen again if it stops; the windows stay open meanwhile.
    while kill -0 "$PPID" 2>/dev/null; do
        ~/src/slussen/bin/slussen
        sleep 1
    done

Slussen only manages windows. A bar, wallpaper, launcher, notifications and screen
lock are programs of their own. The keyboard layout comes from river, which reads
`XKB_DEFAULT_LAYOUT` (for example `XKB_DEFAULT_LAYOUT=se river`).

Settings are optional. This `~/.config/slussen/config.exs` changes the terminal and
adds a launcher:

    %{
      terminal: "ghostty",
      keys: %{"super+d" => {:spawn, "fuzzel"}}
    }

### Colors

Only the ones to change are needed:

    %{
      colors: %{
        light: %{focused: 0xFF8800, shade: 0x002030},
        dark: %{focused: 0xCC6600}
      },
      opacity: %{overview_shade: 0.7}
    }

Slussen follows the desktop's light or dark setting while it runs: there is a set of
colors for each. The setting comes from the settings portal, which a program such as
[darkman](https://darkman.whynothugo.nl) provides, and slussen reads it with `busctl`
from systemd. Without those it is light. `mode: :dark` or `mode: :light` in the
settings keeps to one of them, and so does this until slussen starts again:

    slussenctl 'mode(:dark)'      # :light, or :auto to follow the desktop

Colors are `0xRRGGBB`:

| | `light` | `dark` | |
|---|---|---|---|
| `focused` | `0x55AAAA` | `0x66BBBB` | border of the window with the focus |
| `unfocused` | `0x9EEEEE` | `0x2C5050` | border of the other windows, and the shape a closed one leaves for a moment |
| `selected` | `0x448844` | `0x88CC88` | border of the window chosen in the overview or with Alt+Tab, or being moved or resized with the keyboard |
| `outline` | `0xDD0000` | `0xFF5555` | the box that shows the size of a new window |
| `menu_bg` | `0xEAFFEA` | `0x182018` | background of the menu and the list of shortcuts, and of a window without a picture in the overview or while it is being hidden |
| `menu_fg` | `0x000000` | `0xDDEEDD` | their text |
| `menu_hover` | `0x448844` | `0x88CC88` | background of the menu row under the pointer |
| `menu_hover_fg` | `0xEAFFEA` | `0x101810` | its text |
| `menu_border` | `0x88CC88` | `0x4A704A` | border and separators of the menu |
| `switcher_bg` | `0x4A4A4A` | `0x2A2A2A` | background of the row of windows while Alt+Tab is held, and of a window without a picture there |
| `switcher_fg` | `0xFFFFFF` | `0xFFFFFF` | the titles in it |
| `switcher_edge` | `0x808080` | `0x606060` | border of the windows in it that are not chosen |
| `shade` | `0x000000` | `0x000000` | dims the desktop behind the overview and Alt+Tab |

Opacity goes from 0, invisible, to 1, solid:

| `opacity` | Default | |
|---|---|---|
| `outline` | `0.3` | the box that shows the size of a new window |
| `overview_shade` | `0.5` | how much the desktop is dimmed behind the overview |
| `switcher_shade` | `0.3` | the same while Alt+Tab is held |

To have `slussenctl` everywhere, link it into a folder on your `PATH`:

    ln -s ~/src/slussen/bin/slussenctl ~/.local/bin/

## Changing it while it runs

Edit the source, then:

    bin/slussenctl reload              # compile, and load what changed
    bin/slussenctl rollback            # back to the code before that
    bin/slussenctl 'policy_state()'    # any Elixir, inside the window manager
    bin/slussenctl 'action(:maximize)'
    bin/slussenctl                     # IEx in there; Ctrl+C twice to leave
    bin/slussenctl docs                # this and the modules, in the browser

Windows stay where they are. Code that does not compile changes nothing. If the
policy crashes within a minute of a reload, the previous code is put back. If slussen
itself dies, river keeps the windows and slussen puts them back as they were.

`slussenctl` talks to a socket in `$XDG_RUNTIME_DIR` that only you can open. Anything
running as you can use it to run code, as it could in other ways already.

## Saying what to do

This is called *Ask*. Super+A opens a box in the upper left corner, where you write what to do with the windows, such as "put
the browser on the left and stack the terminals to its right". A language model writes a small
program in [EYG](#programs-in-eyg) for it, and slussen shows where the windows would go.

- Return, with nothing written, does it. Super+Z takes it back afterwards.
- Or write what to change, such as "a bit wider", and go on until it is right.
- Tab shows the program that the model wrote, and goes back.
- Escape closes the box, and nothing has moved.
- Ctrl+N starts over.

The other windows can be used meanwhile. A click on the box, or Super+A, goes back to it.

When the box is opened again, all that was said is still there, so "the same again" works. It
is forgotten after ten minutes, or when slussen restarts, and is never written to disk.

It needs a model with an API like that of OpenAI, local or not, in the config:

    model: %{
      url: "http://127.0.0.1:1234/v1",
      name: "some-model",
      # Only if it needs one: text, or a command that prints it, run each time.
      key: {:command, "pass show some-model"},
      # Programs whose windows it is not told about.
      leave_out: ["org.keepassxc.KeePassXC"]
    }

**The model is sent the titles, programs and places of all your windows** except those in
`leave_out`, also of hidden ones. It cannot do anything itself: its program runs on a copy of
the desktop, and can only place, focus, hide and show windows.

Super+S saves the program that did the last thing you said yes to, so that it can be done
again without a model. Super+T, *Tell*, lists all that are saved, the newest first. Write a few
letters to find one, in order but not always next to each other. Return or a click does it at
once, and Super+Z takes it back. Delete moves it to the trash of the desktop.

They are files next to the config, such as `browser-on-the-left.eyg`. The comment at the top
is what Tell shows, so change that to rename one. Programs
that you write yourself are there too, if you put them in the same folder.

To have one on a key of its own, put `{:eyg, file}` on it. `slussenctl 'save("columns")'`
saves the last one under a name that you choose, and prints that.

## How it is made

    river <-> Slussen.WM <-> Slussen.Policy

`Slussen.Policy` decides everything and touches nothing:

    handle(state, event) -> {state, effects}
    view(state)          -> what the screen should look like

All of it is plain data. `Slussen.WM` turns what river says into events, and makes
river match the view: it sends only differences, and animates between them. So the
policy can be swapped (`policy:` in the config) for another module, or for one that
does it in some other way.

A program that arranges windows gets `desktop()`, a snapshot, and answers with a
plan, which is checked first and then applied in one go, as one step for undo:

    plan([{:place, 3, {100, 100, 800, 600}}, {:focus, 3}, {:hide, 4}, {:show, 5}])

There is nothing else to a plan: it cannot close a window or start a program. `Slussen.Policy.plan/2` is a pure function, so plans can also be tried, and
their result compared, without a screen.

What takes more than one step is a program that asks for one thing at a time, in
`Slussen.Interaction`. This is all of *Swap*:

    def swap do
      a = perform({:pick_window, []})
      b = perform({:pick_window, [a]})
      {at_a, at_b} = {perform({:rect, a}), perform({:rect, b})}
      perform({:plan, [{:place, a, at_b}, {:place, b, at_a}]})
    end

The policy does what is asked, or waits for the user. Escape, another button or a
locked screen ends it, and the program need not know. Each program has a list of what it
may ask for: this one cannot start or close anything.

### Programs in EYG

An interaction can also be written in [EYG](https://eyg.run), in a file of its own. *Swap* is
in `priv/eyg/swap.eyg` that way too:

    let a = or(perform PickWindow([]), 0)
    let b = or(perform PickWindow([a]), 0)
    let at_a = or(perform Rect(a), nowhere)
    let at_b = or(perform Rect(b), nowhere)
    match perform Plan([Place({window: a, rect: at_b}), Place({window: b, rect: at_a})]) { ... }

Give it a key in the config:

    "super+w" => {:eyg, "~/src/slussen/priv/eyg/swap.eyg"}

The file is read each time it starts. The effects are described in `Slussen.Eyg`. `PickWindow`,
`Sweep`, `Rect`, `Desktop` and `Plan` arrange windows. `Box`, `Line`, `Page`, `Preview`, `Model`,
`Rehearse`, `Keep`, `Close`, `Saved`, `Choose`, `Run` and `Trash` are for a program with a box of
its own, as Ask and Tell, which are `ask.eyg` and `tell.eyg` in `priv/eyg`. With `Model` a program can send what it knows, such as titles, to the
model in the config.

One that asks for anything else is refused before it runs: it cannot close windows, start
applications or read files. Of files it can only list, run and put in the trash those that are
saved. A program that a model has written gets only `Desktop` and `Plan`.
What is wrong with a program is shown as a notification.

`Slussen.Wayland` speaks the Wayland protocol directly from Erlang's sockets, file
descriptors included. Requests and events are generated from the XML files in
`priv/protocol` at compile time. There is no C.
[eyg_host](https://github.com/kek/eyg_host) runs programs in EYG, and ExDoc is only for
making the documentation.

## Tests

    mix test        # 'mix test --exclude river' for only the quick ones

Most of them need no screen. The rest start a real river without one, and use a
virtual mouse and keyboard in it; they need `river` and `foot`.

Slussen is under the [MIT license](LICENSE). The protocol files in `priv/protocol`
carry their own notices.

The menu font is [Terminus](https://terminus-font.sourceforge.net), under the
license in `priv/font/OFL.TXT`. Window titles while switching are in
[Noto Serif](https://fonts.google.com/noto) and Noto Sans Symbols 2 (converted to
TrueType and with fewer characters), under the same license in `priv/font/OFL-Noto.txt`.
