defmodule Mix.Tasks.Tcia.Fetch do
  @shortdoc "Fetches sample public DICOM series from TCIA into data/"

  @moduledoc """
  Downloads a curated set of public open-access TCIA DICOM series into `data/`
  using the NBIA Search REST API v1.

  ## Usage

      mix tcia.fetch
      mix tcia.fetch --force
      mix tcia.fetch --out data --series Adrenal-ACC-Ki67-Seg:1.3.6.1.4...

  ## Options

    * `--out` - Output directory for downloaded DICOM files (default: `data`)
    * `--force` - Re-download even if series files are already cached on disk
    * `--series` - Custom `COLLECTION:SERIES_UID` pair (repeatable)
  """

  use Mix.Task

  alias TciaDicomProbe.TciaClient

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _rest, invalid} =
      OptionParser.parse(args,
        strict: [out: :string, force: :boolean, series: :keep]
      )

    if invalid != [] do
      Mix.raise("Invalid options: #{inspect(invalid)}")
    end

    out_dir = Keyword.get(opts, :out, "data")
    force? = Keyword.get(opts, :force, false)
    custom_series = Keyword.get_values(opts, :series)

    specs =
      case custom_series do
        [] ->
          TciaClient.default_series()

        items ->
          Enum.map(items, &parse_series_arg!/1)
      end

    Mix.shell().info("Fetching #{length(specs)} TCIA series into #{out_dir}/...")

    case TciaClient.fetch_all(specs, out_dir, force: force?) do
      {:ok, results} ->
        total_files = Enum.reduce(results, 0, &(&1.file_count + &2))
        total_mb = Enum.reduce(results, 0, &(&1.bytes_extracted + &2)) / 1_048_576

        Enum.each(results, fn r ->
          Mix.shell().info(
            "  [#{r.status}] #{r.collection} (#{r.modality}) #{r.series_uid} -> " <>
              "#{r.file_count} files (#{Float.round(r.bytes_extracted / 1_048_576, 2)} MB, #{r.duration_ms} ms)"
          )
        end)

        Mix.shell().info(
          "Done: #{total_files} DICOM files (#{Float.round(total_mb, 2)} MB) in #{out_dir}/"
        )

      {:error, {uid, reason}} ->
        Mix.raise("Failed downloading series #{uid}: #{inspect(reason)}")
    end
  end

  defp parse_series_arg!(arg) do
    case String.split(arg, ":", parts: 2) do
      [collection, series_uid] when collection != "" and series_uid != "" ->
        %{collection: collection, modality: "CUSTOM", series_uid: series_uid}

      _ ->
        Mix.raise("Expected --series in COLLECTION:SERIES_UID format, got: #{inspect(arg)}")
    end
  end
end
