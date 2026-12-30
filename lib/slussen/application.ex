defmodule Slussen.Application do
  @moduledoc false
  use Application
  require Logger

  @impl true
  def start(_, env: :test), do: Supervisor.start_link([], strategy: :one_for_one)

  def start(_, _) do
    children =
      if System.get_env("SLUSSEN_RUN") do
        [Slussen.Reload, {Slussen.WM, []}, Slussen.Control] |> Enum.map(&child/1)
      else
        []
      end

    # River keeps the windows while slussen restarts.
    Supervisor.start_link(children, strategy: :one_for_one, max_restarts: 10, max_seconds: 10)
  end

  defp child({Slussen.WM, _}), do: %{id: Slussen.WM, start: {__MODULE__, :start_wm, []}}
  defp child(other), do: other

  @doc false
  def start_wm do
    config =
      case Slussen.Config.load() do
        {:ok, config} ->
          config

        {:error, message} ->
          Logger.error("config not used: #{message}")
          Slussen.Config.defaults()
      end

    Slussen.WM.start_link(config: config)
  end
end
