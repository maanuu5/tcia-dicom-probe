defmodule TciaDicomProbe do
  @moduledoc """
  Standalone probe for evaluating `:dicom` against public TCIA DICOM cohorts.
  """

  alias TciaDicomProbe.{ManifestExporter, Scanner, TciaClient}

  @doc """
  Scans `input_dir` and returns `{:ok, scan_result}` or `{:error, reason}`.
  """
  @spec scan(Path.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def scan(input_dir \\ "data", opts \\ []) do
    Scanner.scan_directory(input_dir, opts)
  end

  @doc """
  Fetches the curated TCIA series into `dest_dir`.
  """
  @spec fetch(Path.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def fetch(dest_dir \\ "data", opts \\ []) do
    TciaClient.fetch_all(TciaClient.default_series(), dest_dir, opts)
  end

  @doc """
  Scans `input_dir` and writes manifests + audit reports into `out_dir`.
  """
  @spec probe_and_export(Path.t(), Path.t(), keyword()) :: {:ok, map(), map()} | {:error, term()}
  def probe_and_export(input_dir \\ "data", out_dir \\ "output", opts \\ []) do
    with {:ok, scan_result} <- Scanner.scan_directory(input_dir, opts),
         {:ok, paths} <- ManifestExporter.export_all(scan_result, out_dir) do
      {:ok, scan_result, paths}
    end
  end
end
