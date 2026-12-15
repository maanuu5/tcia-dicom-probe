defmodule Mix.Tasks.Tcia.Serve do
  @shortdoc "Starts a local web dashboard for TCIA DICOM Probe results"

  @moduledoc """
  Starts an interactive Bandit + Plug dashboard to inspect scanned TCIA series,
  filter metadata, download JSON/CSV manifests, and review `:dicom` quirks.

  ## Usage

      mix tcia.serve
      mix tcia.serve --port 4040 --input data --out output
  """

  use Mix.Task

  alias TciaDicomProbe.WebServer

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _rest, invalid} =
      OptionParser.parse(args,
        strict: [port: :integer, input: :string, out: :string]
      )

    if invalid != [] do
      Mix.raise("Invalid options: #{inspect(invalid)}")
    end

    port = Keyword.get(opts, :port, 4040)
    input_dir = Keyword.get(opts, :input, "data")
    out_dir = Keyword.get(opts, :out, "output")

    Application.put_env(:tcia_dicom_probe, :input_dir, input_dir)
    Application.put_env(:tcia_dicom_probe, :out_dir, out_dir)

    case WebServer.start_link(port: port) do
      {:ok, _pid} ->
        Mix.shell().info("TCIA DICOM Probe dashboard listening at http://localhost:#{port}")
        Process.sleep(:infinity)

      {:error, reason} ->
        Mix.raise("Failed to start server on port #{port}: #{inspect(reason)}")
    end
  end
end
