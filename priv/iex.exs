# Read by the prompt of `slussenctl`, then your own ~/.iex.exs if you have one.

# Keeps what the compiler says, for Slussen.Shell to show; it would go to slussen's log.
Process.put(:elixir_code_diagnostics, {[], false})

import Slussen.WM
import Slussen.Reload, only: [reload: 0, rollback: 0]
import_file_if_available("~/.iex.exs")
