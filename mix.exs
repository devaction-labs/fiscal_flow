defmodule FiscalFlow.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/devaction-labs/fiscal_flow"

  def project do
    [
      app: :fiscal_flow,
      version: @version,
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      elixirc_paths: elixirc_paths(Mix.env()),
      name: "fiscal_flow",
      source_url: @source_url,
      description:
        "Pure engine for fiscal automations: validates and runs tree-shaped flows " <>
          "(conditions, formulas, set/unset, per-item sub-flows, tax groups) over a JSON-like " <>
          "document. No database, no network, no eval.",
      package: [
        licenses: ["Apache-2.0"],
        files: ~w(lib mix.exs README.md CHANGELOG.md LICENSE),
        links: %{"GitHub" => @source_url, "Changelog" => @source_url <> "/blob/main/CHANGELOG.md"}
      ],
      docs: [
        main: "readme",
        extras: ["README.md", "CHANGELOG.md", "LICENSE"],
        source_ref: "v#{@version}"
      ],
      aliases: aliases()
    ]
  end

  # `mix test` inside an alias would otherwise run in :dev and abort.
  def cli do
    [preferred_envs: [precommit: :test]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  def application do
    [extra_applications: [:logger]]
  end

  defp deps do
    [
      {:decimal, "~> 2.0 or ~> 3.0"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false},
      {:stream_data, "~> 1.1", only: :test}
    ]
  end

  defp aliases do
    [
      precommit: [
        "compile --warnings-as-errors",
        "format --check-formatted",
        "credo --strict",
        "test"
      ]
    ]
  end
end
