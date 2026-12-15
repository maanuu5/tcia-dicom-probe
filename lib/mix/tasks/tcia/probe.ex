defmodule Mix.Tasks.Tcia.Probe do
  @shortdoc "Scans local DICOM files, exports JSON/CSV manifests, and prints an audit report"

  @moduledoc """
  Scans a directory of DICOM files with `:dicom`, optionally filters by metadata
  (e.g. `--modality`, `--body-part`, `--collection`, `--query`), groups matching
  instances into Study/Series manifests, and writes JSON/CSV + audit reports.

  ## Usage

      mix tcia.probe
      mix tcia.probe --input data --out output
      mix tcia.probe --modality CT --query ADRENAL
      mix tcia.probe --fetch
  """

  use Mix.Task

  alias TciaDicomProbe.{ManifestExporter, Scanner, TciaClient}

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _rest, invalid} =
      OptionParser.parse(args,
        strict: [
          input: :string,
          out: :string,
          modality: :string,
          body_part: :string,
          collection: :string,
          transfer_syntax_uid: :string,
          query: :string,
          fetch: :boolean,
          fast: :boolean
        ]
      )

    if invalid != [] do
      Mix.raise("Invalid options: #{inspect(invalid)}")
    end

    input_dir = Keyword.get(opts, :input, "data")
    out_dir = Keyword.get(opts, :out, "output")

    if Keyword.get(opts, :fetch, false) do
      case TciaClient.fetch_all(TciaClient.default_series(), input_dir) do
        {:ok, _} -> :ok
        {:error, reason} -> Mix.raise("TCIA fetch failed: #{inspect(reason)}")
      end
    end

    scan_opts = [
      modality: Keyword.get(opts, :modality),
      body_part: Keyword.get(opts, :body_part),
      collection: Keyword.get(opts, :collection),
      transfer_syntax_uid: Keyword.get(opts, :transfer_syntax_uid),
      query: Keyword.get(opts, :query),
      full_audit: not Keyword.get(opts, :fast, false)
    ]

    case Scanner.scan_directory(input_dir, scan_opts) do
      {:ok, result} ->
        {:ok, paths} = ManifestExporter.export_all(result, out_dir)
        print_summary(result, paths)

      {:error, reason} ->
        Mix.raise("Scan failed: #{inspect(reason)}")
    end
  end

  defp print_summary(result, paths) do
    s = result.summary
    tp = result.throughput

    Mix.shell().info("""
    Scanned #{s.total_files_discovered} files (#{Float.round(s.total_bytes / 1_048_576, 2)} MB):
      Parsed OK: #{s.parsed_ok_count} | Errors: #{s.parse_error_count}
      Matched:   #{s.matched_study_count} studies, #{s.matched_series_count} series, #{s.matched_instance_count} instances
      Header:    #{tp.header_parse_ms} ms (#{tp.header_files_per_sec} files/sec, #{tp.header_ms_per_file} ms/file)
      Full:      #{tp.full_parse_ms} ms (#{tp.full_files_per_sec} files/sec, #{tp.full_ms_per_file} ms/file)
      Outputs:   #{paths.series_manifest_json}, #{paths.series_manifest_csv}, #{paths.audit_report_md}
    """)
  end
end
