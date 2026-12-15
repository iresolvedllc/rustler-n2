defmodule WalkingSkeletonConformance.MixProject do
  use Mix.Project

  @generated_root Path.expand("../../generated/walking_skeleton", __DIR__)

  def project do
    [
      app: :walking_skeleton_conformance,
      version: "0.1.0",
      elixir: "~> 1.15",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(),
      erlc_paths: ["src"] ++ erlc_paths(),
      deps: []
    ]
  end

  def application do
    [extra_applications: []]
  end

  defp backends, do: ["rust", "zig"]

  defp elixirc_paths do
    Enum.map(backends(), &Path.join([@generated_root, &1, "elixir"]))
  end

  defp erlc_paths do
    Enum.map(backends(), &Path.join([@generated_root, &1, "erlang"]))
  end
end
