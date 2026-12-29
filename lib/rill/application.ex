defmodule Rill.Application do
  @moduledoc false
  use Application
  require Logger

  @impl true
  def start(_, env: :test), do: Supervisor.start_link([], strategy: :one_for_one)

  def start(_, _) do
    children =
      if System.get_env("RILL_RUN") do
        [Rill.Reload, {Rill.WM, []}, Rill.Control] |> Enum.map(&child/1)
      else
        []
      end

    # River keeps the windows while rill restarts.
    Supervisor.start_link(children, strategy: :one_for_one, max_restarts: 10, max_seconds: 10)
  end

  defp child({Rill.WM, _}), do: %{id: Rill.WM, start: {__MODULE__, :start_wm, []}}
  defp child(other), do: other

  @doc false
  def start_wm do
    config =
      case Rill.Config.load() do
        {:ok, config} ->
          config

        {:error, message} ->
          Logger.error("config not used: #{message}")
          Rill.Config.defaults()
      end

    Rill.WM.start_link(config: config)
  end
end
