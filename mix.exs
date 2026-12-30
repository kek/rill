defmodule Slussen.MixProject do
  use Mix.Project

  def project do
    [
      app: :slussen,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      deps: []
    ]
  end

  # Tests start only the parts they need.
  def application do
    [extra_applications: [:logger, :compiler, :xmerl], mod: {Slussen.Application, [env: Mix.env()]}]
  end
end
