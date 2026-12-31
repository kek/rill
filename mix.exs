defmodule Slussen.MixProject do
  use Mix.Project

  def project do
    [
      app: :slussen,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      # Only for `slussenctl docs`. Not even mentioned otherwise: with `only: :dev`, mix
      # would still refuse to compile slussen where Hex is not installed.
      deps: if(Mix.env() == :dev, do: [{:ex_doc, "~> 0.40", runtime: false}], else: []),
      source_url: "https://github.com/kek/slussen",
      docs: [
        main: "readme",
        extras: ["README.md", "LICENSE"],
        source_ref: "trunk",
        formatters: ["html"],
        output: "_build/doc"
      ]
    ]
  end

  # Tests start only the parts they need.
  def application do
    [extra_applications: [:logger, :compiler, :xmerl], mod: {Slussen.Application, [env: Mix.env()]}]
  end
end
