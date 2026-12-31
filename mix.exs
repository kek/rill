defmodule Slussen.MixProject do
  use Mix.Project

  def project do
    [
      app: :slussen,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      deps: [
        {:eyg_host, github: "kek/eyg_host", ref: "9a945b5d51866ce407f431e2113f7d52f73d98a3"},
        {:ex_doc, "~> 0.40", only: :dev, runtime: false}
      ],
      # EYG is written in Gleam, which these are for, as in the mix.exs of eyg_host.
      archives: [mix_gleam: "~> 0.6"],
      aliases: ["deps.get": [&one_at_a_time/1, "deps.get", "gleam.deps.get"]],
      prune_code_paths: false,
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

  # Otherwise mix_gleam can change a package that is still being unpacked.
  defp one_at_a_time(_) do
    if System.get_env("HEX_HTTP_CONCURRENCY") in [nil, ""],
      do: System.put_env("HEX_HTTP_CONCURRENCY", "1")
  end

  # Tests start only the parts they need.
  def application do
    [
      extra_applications: [:logger, :compiler, :xmerl, :inets, :ssl],
      mod: {Slussen.Application, [env: Mix.env()]}
    ]
  end
end
