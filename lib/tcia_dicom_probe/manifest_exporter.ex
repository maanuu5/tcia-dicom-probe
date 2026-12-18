defmodule TciaDicomProbe.ManifestExporter do
  @moduledoc """
  Exports grouped DICOM study/series manifests (JSON + CSV) and `:dicom` edge-case
  audit reports (JSON + Markdown).
  """

  @csv_headers [
    "collection",
    "study_instance_uid",
    "series_instance_uid",
    "modality",
    "series_description",
    "body_part_examined",
    "instance_count",
    "total_bytes",
    "transfer_syntax_uids",
    "transfer_syntax_names",
    "compressed",
    "sop_class_uids",
    "sop_class_names",
    "rows",
    "columns",
    "max_frames",
    "specific_character_sets",
    "sample_file_path"
  ]

  @doc """
  Writes `series_manifest.json`, `series_manifest.csv`, `audit_report.json`, and
  `audit_report.md` into `out_dir`.
  """
  @spec export_all(map(), Path.t()) :: {:ok, map()}
  def export_all(scan_result, out_dir) when is_map(scan_result) and is_binary(out_dir) do
    File.mkdir_p!(out_dir)

    json_path = Path.join(out_dir, "series_manifest.json")
    csv_path = Path.join(out_dir, "series_manifest.csv")
    audit_json_path = Path.join(out_dir, "audit_report.json")
    audit_md_path = Path.join(out_dir, "audit_report.md")

    File.write!(json_path, encode_manifest_json(scan_result))
    File.write!(csv_path, encode_series_csv(scan_result.series))
    File.write!(audit_json_path, Jason.encode!(scan_result.audit, pretty: true))
    File.write!(audit_md_path, format_audit_markdown(scan_result))

    {:ok,
     %{
       series_manifest_json: json_path,
       series_manifest_csv: csv_path,
       audit_report_json: audit_json_path,
       audit_report_md: audit_md_path
     }}
  end

  @doc """
  Encodes the study and series manifest payload as pretty JSON.
  """
  @spec encode_manifest_json(map()) :: String.t()
  def encode_manifest_json(scan_result) do
    payload = %{
      generated_at: scan_result.scanned_at,
      root_dir: scan_result.root_dir,
      filters: scan_result.filters,
      summary: scan_result.summary,
      throughput: scan_result.throughput,
      studies: scan_result.studies,
      series: scan_result.series
    }

    Jason.encode!(payload, pretty: true)
  end

  @doc """
  Encodes grouped series manifests as RFC 4180 CSV.
  """
  @spec encode_series_csv([map()]) :: String.t()
  def encode_series_csv(series_list) when is_list(series_list) do
    header_line = Enum.map_join(@csv_headers, ",", &csv_escape/1)

    rows =
      Enum.map(series_list, fn s ->
        [
          s.collection,
          s.study_instance_uid,
          s.series_instance_uid,
          s.modality,
          s.series_description,
          s.body_part_examined,
          s.instance_count,
          s.total_bytes,
          Enum.join(s.transfer_syntax_uids, ";"),
          Enum.join(s.transfer_syntax_names, ";"),
          s.compressed,
          Enum.join(s.sop_class_uids, ";"),
          Enum.join(s.sop_class_names, ";"),
          s.rows,
          s.columns,
          s.max_frames,
          Enum.join(s.specific_character_sets, ";"),
          List.first(s.file_paths)
        ]
        |> Enum.map_join(",", &csv_escape/1)
      end)

    Enum.join([header_line | rows], "\n") <> "\n"
  end

  @doc """
  Formats a concise Markdown edge-case audit report.
  """
  @spec format_audit_markdown(map()) :: String.t()
  def format_audit_markdown(%{summary: summary, throughput: tp, series: series, audit: audit}) do
    series_rows =
      Enum.map_join(series, "\n", fn s ->
        dims =
          if s.rows && s.columns, do: "#{s.rows}x#{s.columns} (#{s.max_frames}f)", else: "N/A"

        ts = Enum.join(s.transfer_syntax_names, ", ")

        "| #{s.collection} | #{s.modality} | #{s.instance_count} | #{ts} | #{dims} | `#{s.series_instance_uid}` |"
      end)

    quirk_rows =
      case audit.quirks do
        [] ->
          "_No quirks detected._"

        quirks ->
          Enum.map_join(quirks, "\n", fn q ->
            samples = Enum.join(q.sample_details, "; ")
            "| `#{q.type}` | #{q.count} | #{samples} |"
          end)
      end

    quirk_section =
      if audit.quirks == [] do
        "_No quirks detected._"
      else
        """
        | Quirk Type | Affected Files | Sample Details |
        | :--- | ---: | :--- |
        #{quirk_rows}
        """
      end

    """
    # `:dicom` #{dicom_version()} TCIA Probe Audit Report

    ## Summary
    - **Files discovered:** #{summary.total_files_discovered}
    - **Parsed OK:** #{summary.parsed_ok_count} | **Parse errors:** #{summary.parse_error_count}
    - **Matched studies / series / instances:** #{summary.matched_study_count} / #{summary.matched_series_count} / #{summary.matched_instance_count}
    - **Stream fallback recovered (`parse_file` failures):** #{audit.recovery_and_deidentification.stream_fallback_recovered}
    - **PS3.15 De-Identification + `Dicom.write` OK:** #{audit.recovery_and_deidentification.deidentify_ok} / #{summary.parsed_ok_count}

    ## Throughput
    | Mode | Total Time (ms) | Throughput (files/sec) | Avg Latency (ms/file) |
    | :--- | ---: | ---: | ---: |
    | Header-only streaming (`Dicom.stream_parse_file/1`) | #{tp.header_parse_ms} | #{tp.header_files_per_sec} | #{tp.header_ms_per_file} |
    | Full parse (`Dicom.parse_file/1`) | #{tp.full_parse_ms} | #{tp.full_files_per_sec} | #{tp.full_ms_per_file} |

    ## Series Manifest Summary
    | Collection | Modality | Files | Transfer Syntax | Dimensions | SeriesInstanceUID |
    | :--- | :--- | ---: | :--- | :--- | :--- |
    #{series_rows}

    ## Edge Cases & Quirks Found
    #{String.trim(quirk_section)}
    """
  end

  defp dicom_version, do: Application.spec(:dicom, :vsn) |> to_string()

  defp csv_escape(nil), do: ""

  defp csv_escape(value) do
    str = to_string(value)

    if String.contains?(str, [",", "\"", "\n", "\r"]) do
      "\"" <> String.replace(str, "\"", "\"\"") <> "\""
    else
      str
    end
  end
end
