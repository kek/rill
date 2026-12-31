defmodule Slussen.Application do
  @moduledoc false
  use Application
  require Logger

  @impl true
  def start(_, env: :test), do: Supervisor.start_link([], strategy: :one_for_one)

  def start(_, _) do
    children =
      if System.get_env("SLUSSEN_RUN") do
        children()
      else
        []
      end

    # River keeps the windows while slussen restarts.
    Supervisor.start_link(children, strategy: :one_for_one, max_restarts: 10, max_seconds: 10)
  end

  defp children,
    do: Enum.map([Slussen.Reload, {Slussen.WM, []}, Slussen.Control, Slussen.Appearance], &child/1)

  @doc "Start what new code has and the running slussen has not."
  def start_new do
    # There may be new dependencies.
    Code.append_paths(Slussen.Reload.paths())

    with pid when is_pid(pid) <- Process.whereis(Slussen.WM),
         {_, %{} = dictionary} <- {:ok, Map.new(elem(Process.info(pid, :dictionary), 1))},
         [supervisor | _] <- dictionary[:"$ancestors"] do
      known = for {id, _, _, _} <- Supervisor.which_children(supervisor), do: id

      for child <- children(),
          spec = Supervisor.child_spec(child, []),
          spec.id not in known,
          do: Supervisor.start_child(supervisor, spec)
    end

    :ok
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
