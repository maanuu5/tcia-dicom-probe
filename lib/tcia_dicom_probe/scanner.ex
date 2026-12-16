defmodule TciaDicomProbe.Scanner do
  @moduledoc """
  Scans local DICOM files using `:dicom`, supports metadata querying/filtering,
  groups matching instances into Study/Series manifests, and audits parsing quirks.
  """

  alias Dicom.{
    CharacterSet,
    DataElement,
    DataSet,
    DeIdentification,
    Json,
    PixelData,
    SOPClass,
    Tag,
    TransferSyntax
  }

  @pixel_data_tag {0x7FE0, 0x0010}

  @expected_tags [
    {:patient_id, Tag.patient_id(), "PatientID"},
    {:study_date, Tag.study_date(), "StudyDate"},
    {:series_description, {0x0008, 0x103E}, "SeriesDescription"},
    {:instance_number, {0x0020, 0x0013}, "InstanceNumber"},
    {:modality, Tag.modality(), "Modality"},
    {:sop_class_uid, Tag.sop_class_uid(), "SOPClassUID"},
    {:transfer_syntax_uid, Tag.transfer_syntax_uid(), "TransferSyntaxUID"},
    {:specific_character_set, {0x0008, 0x0005}, "SpecificCharacterSet"}
  ]

  @image_expected_tags [
    {:rows, Tag.rows(), "Rows"},
    {:columns, Tag.columns(), "Columns"}
  ]

  @doc """
  Walks `root_dir`, parses all `.dcm` files (or regular DICOM files), applies optional
  metadata filters (`:modality`, `:body_part`, `:collection`, `:transfer_syntax_uid`, `:query`),
  and returns a structured scan & audit result map.
  """
  @spec scan_directory(Path.t(), keyword()) :: {:ok, map()} | {:error, term()}
  def scan_directory(root_dir, opts \\ []) when is_binary(root_dir) do
    if not File.dir?(root_dir) do
      {:error, {:not_a_directory, root_dir}}
    else
      files = discover_dicom_files(root_dir)
      filters = extract_filters(opts)
      full_audit? = Keyword.get(opts, :full_audit, true)

      scan_start_us = System.monotonic_time(:microsecond)

      {scanned, header_us, full_us} =
        Enum.reduce(files, {[], 0, 0}, fn path, {acc, h_acc, f_acc} ->
          {entry, h_dt, f_dt} = inspect_file(path, root_dir, full_audit?)
          {[entry | acc], h_acc + h_dt, f_acc + f_dt}
        end)

      wall_us = System.monotonic_time(:microsecond) - scan_start_us
      records = Enum.reverse(scanned)

      {parsed_ok, parse_errors} = Enum.split_with(records, &(&1.status == :ok))
      matched_records = Enum.filter(parsed_ok, &matches_filters?(&1, filters))

      series_manifests = build_series_manifests(matched_records)
      study_manifests = build_study_manifests(series_manifests)
      audit = build_audit_report(records, parse_errors, header_us, full_us, wall_us)

      {:ok,
       %{
         root_dir: Path.expand(root_dir),
         scanned_at: DateTime.utc_now() |> DateTime.to_iso8601(),
         filters: filters,
         summary: %{
           total_files_discovered: length(files),
           parsed_ok_count: length(parsed_ok),
           parse_error_count: length(parse_errors),
           matched_instance_count: length(matched_records),
           matched_series_count: length(series_manifests),
           matched_study_count: length(study_manifests),
           total_bytes: Enum.reduce(records, 0, &(&1.file_size_bytes + &2))
         },
         throughput: audit.throughput,
         studies: study_manifests,
         series: series_manifests,
         instances: matched_records,
         audit: audit
       }}
    end
  end

  @doc """
  Parses only the DICOM Part 10 header (stopping before top-level PixelData `{0x7FE0, 0x0010}`).
  """
  @spec parse_header_only(Path.t()) :: {:ok, DataSet.t()} | {:error, term()}
  def parse_header_only(file_path) when is_binary(file_path) do
    events =
      file_path
      |> Dicom.stream_parse_file()
      |> Stream.transform(0, fn event, depth ->
        case event do
          :sequence_start -> {[event], depth + 1}
          {:sequence_start, _} -> {[event], depth + 1}
          :sequence_end -> {[event], max(depth - 1, 0)}
          {:pixel_data_start, _, _} when depth == 0 -> {:halt, depth}
          {:element, %DataElement{tag: @pixel_data_tag}} when depth == 0 -> {:halt, depth}
          _ -> {[event], depth}
        end
      end)

    Dicom.P10.Stream.to_data_set(events)
  rescue
    e -> {:error, {:exception, Exception.message(e)}}
  end

  @doc """
  Parses a complete DICOM Part 10 file via `Dicom.stream_parse_file/1` +
  `Dicom.P10.Stream.to_data_set/1`, serving as a streaming fallback when
  `Dicom.parse_file/1` fails on Implicit VR undefined-length sequences.
  """
  @spec full_stream_parse(Path.t()) :: {:ok, DataSet.t()} | {:error, term()}
  def full_stream_parse(file_path) when is_binary(file_path) do
    file_path
    |> Dicom.stream_parse_file()
    |> Dicom.P10.Stream.to_data_set()
  rescue
    e -> {:error, {:exception, Exception.message(e)}}
  end

  @doc """
  Mimics DIA's naive `Stream.take_while` header stop (without sequence depth guard)
  to detect whether nested `{0x7FE0, 0x0010}` or stream truncation causes mismatches.
  """
  @spec parse_header_naive(Path.t()) :: {:ok, DataSet.t()} | {:error, term()}
  def parse_header_naive(file_path) when is_binary(file_path) do
    events =
      file_path
      |> Dicom.stream_parse_file()
      |> Stream.take_while(fn
        {:pixel_data_start, _, _} -> false
        {:element, %DataElement{tag: @pixel_data_tag}} -> false
        _ -> true
      end)

    Dicom.P10.Stream.to_data_set(events)
  rescue
    e -> {:error, {:exception, Exception.message(e)}}
  end

  @doc """
  Filters a list of instance records by metadata criteria (`:modality`, `:body_part`,
  `:collection`, `:transfer_syntax_uid`, `:query`).
  """
  @spec filter_instances([map()], map()) :: [map()]
  def filter_instances(instances, filters) when is_list(instances) and is_map(filters) do
    Enum.filter(instances, &matches_filters?(&1, filters))
  end

  defp discover_dicom_files(root_dir) do
    root_dir
    |> Path.join("**/*")
    |> Path.wildcard()
    |> Enum.filter(fn path ->
      File.regular?(path) and
        not String.starts_with?(Path.basename(path), ".") and
        (String.ends_with?(String.downcase(path), ".dcm") or dicom_file?(path))
    end)
    |> Enum.sort()
  end

  defp dicom_file?(path) do
    case File.open(path, [:read, :binary], fn io -> IO.binread(io, 132) end) do
      {:ok, <<_preamble::binary-size(128), "DICM">>} -> true
      _ -> false
    end
  end

  defp inspect_file(path, root_dir, full_audit?) do
    %File.Stat{size: file_size} = File.stat!(path)
    rel_path = Path.relative_to(path, root_dir)
    collection = infer_collection(rel_path)

    {h_us, header_res} = :timer.tc(fn -> parse_header_only(path) end)

    {f_us, full_res, fallback_res, naive_res} =
      if full_audit? do
        {full_t, f_res} = :timer.tc(fn -> safe_full_parse(path) end)

        fb_res =
          case f_res do
            {:error, _} -> full_stream_parse(path)
            _ -> :not_needed
          end

        n_res = parse_header_naive(path)
        {full_t, f_res, fb_res, n_res}
      else
        {0, nil, :skipped, nil}
      end

    case header_res do
      {:ok, ds} ->
        entry =
          build_instance_record(
            ds,
            path,
            rel_path,
            collection,
            file_size,
            h_us,
            f_us,
            full_res,
            fallback_res,
            naive_res
          )

        {entry, h_us, f_us}

      {:error, reason} ->
        entry = %{
          status: :error,
          file_path: Path.expand(path),
          relative_path: rel_path,
          collection: collection,
          file_size_bytes: file_size,
          header_parse_us: h_us,
          full_parse_us: f_us,
          error: inspect(reason),
          quirks: [%{type: :parse_error, detail: inspect(reason)}]
        }

        {entry, h_us, f_us}
    end
  end

  defp safe_full_parse(path) do
    Dicom.parse_file(path)
  rescue
    e -> {:error, {:exception, Exception.message(e)}}
  end

  defp build_instance_record(
         ds,
         path,
         rel_path,
         collection,
         file_size,
         h_us,
         f_us,
         full_res,
         fallback_res,
         naive_res
       ) do
    ts_uid = get_trimmed(ds, Tag.transfer_syntax_uid()) || "1.2.840.10008.1.2.1"
    ts_info = describe_transfer_syntax(ts_uid)
    sop_class_uid = get_trimmed(ds, Tag.sop_class_uid())
    sop_class_name = resolve_sop_class_name(sop_class_uid)
    modality = get_trimmed(ds, Tag.modality()) || "OT"

    charset_raw = get_trimmed(ds, {0x0008, 0x0005})
    charsets = parse_charsets(charset_raw)
    non_ascii_tags = find_non_ascii_tags(ds)
    missing_tags = detect_missing_tags(ds, modality, sop_class_uid)

    {json_status, json_error} = check_json_roundtrip(ds)

    {full_parse_status, full_parse_error, fallback_status, pixel_info, deid_status, deid_error} =
      analyze_full_parse(full_res, fallback_res, ts_info.compressed)

    naive_diff =
      case naive_res do
        {:error, reason} -> "naive stream_take_while error: #{inspect(reason)}"
        _ -> nil
      end

    quirks =
      collect_quirks(
        ts_info,
        missing_tags,
        charsets,
        non_ascii_tags,
        json_status,
        json_error,
        full_parse_status,
        full_parse_error,
        pixel_info,
        deid_status,
        deid_error,
        naive_diff
      )

    %{
      status: :ok,
      file_path: Path.expand(path),
      relative_path: rel_path,
      collection: collection,
      file_size_bytes: file_size,
      header_parse_us: h_us,
      full_parse_us: f_us,
      study_instance_uid: get_trimmed(ds, Tag.study_instance_uid()) || "(missing)",
      series_instance_uid: get_trimmed(ds, Tag.series_instance_uid()) || "(missing)",
      sop_instance_uid: get_trimmed(ds, Tag.sop_instance_uid()) || "(missing)",
      sop_class_uid: sop_class_uid,
      sop_class_name: sop_class_name,
      transfer_syntax_uid: ts_uid,
      transfer_syntax_name: ts_info.name,
      transfer_syntax_known: ts_info.known,
      compressed: ts_info.compressed,
      retired_transfer_syntax: ts_info.retired,
      modality: modality,
      body_part_examined: get_trimmed(ds, {0x0018, 0x0015}),
      patient_id: get_trimmed(ds, Tag.patient_id()),
      study_date: get_trimmed(ds, Tag.study_date()),
      study_description: get_trimmed(ds, {0x0008, 0x1030}),
      series_description: get_trimmed(ds, {0x0008, 0x103E}),
      series_number: get_trimmed(ds, {0x0020, 0x0011}),
      instance_number: get_trimmed(ds, {0x0020, 0x0013}),
      manufacturer: get_trimmed(ds, {0x0008, 0x0070}),
      rows: get_integer(ds, Tag.rows()),
      columns: get_integer(ds, Tag.columns()),
      number_of_frames: get_integer(ds, Tag.number_of_frames()) || 1,
      specific_character_sets: charsets,
      non_ascii_tags: non_ascii_tags,
      missing_tags: missing_tags,
      json_status: json_status,
      json_error: json_error,
      full_parse_status: full_parse_status,
      full_parse_error: full_parse_error,
      stream_fallback_status: fallback_status,
      deidentify_status: deid_status,
      deidentify_error: deid_error,
      pixel_info: pixel_info,
      quirks: quirks
    }
  end

  defp describe_transfer_syntax(uid) do
    case TransferSyntax.from_uid(uid) do
      {:ok, ts} ->
        %{known: true, name: ts.name, compressed: ts.compressed, retired: ts.retired}

      {:error, :unknown_transfer_syntax} ->
        %{known: false, name: "Unknown Transfer Syntax", compressed: false, retired: false}
    end
  end

  defp analyze_full_parse(nil, _fallback_res, _compressed?) do
    {:skipped, nil, :skipped, %{}, :skipped, nil}
  end

  defp analyze_full_parse({:error, reason}, {:ok, recovered_ds}, compressed?) do
    pixel_info = inspect_pixel_data(recovered_ds, compressed?)
    {deid_status, deid_error} = probe_deidentification(recovered_ds)
    {:error, inspect(reason), :ok, pixel_info, deid_status, deid_error}
  end

  defp analyze_full_parse({:error, reason}, {:error, _fb_err}, _compressed?) do
    {:error, inspect(reason), :error, %{}, :skipped, nil}
  end

  defp analyze_full_parse({:error, reason}, _fallback_res, _compressed?) do
    {:error, inspect(reason), :error, %{}, :skipped, nil}
  end

  defp analyze_full_parse({:ok, full_ds}, _fallback_res, compressed?) do
    pixel_info = inspect_pixel_data(full_ds, compressed?)
    {deid_status, deid_error} = probe_deidentification(full_ds)
    {:ok, nil, :not_needed, pixel_info, deid_status, deid_error}
  end

  defp inspect_pixel_data(ds, compressed?) do
    if DataSet.has_tag?(ds, @pixel_data_tag) do
      encapsulated? = PixelData.encapsulated?(ds)
      frame_count = safe_frame_count(ds)
      first_frame_status = probe_first_frame(ds, compressed?)

      %{
        has_pixel_data: true,
        encapsulated: encapsulated?,
        frame_count: frame_count,
        first_frame_probe: first_frame_status
      }
    else
      %{
        has_pixel_data: false,
        encapsulated: false,
        frame_count: 0,
        first_frame_probe: :no_pixel_data
      }
    end
  end

  defp probe_deidentification(ds) do
    with {:ok, cleaned, _local_map} <-
           DeIdentification.apply(ds, retain_uids: true, clean_descriptions: false),
         {:ok, _bin} <- Dicom.write(cleaned) do
      {:ok, nil}
    else
      {:error, reason} -> {:error, inspect(reason)}
      other -> {:error, inspect(other)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp resolve_sop_class_name(nil), do: nil

  defp resolve_sop_class_name(uid) do
    case SOPClass.name(uid) do
      {:ok, name} -> name
      {:error, _} -> nil
    end
  end

  defp safe_frame_count(ds) do
    case PixelData.frame_count(ds) do
      {:ok, count} -> count
      {:error, reason} -> inspect(reason)
    end
  rescue
    e -> Exception.message(e)
  end

  defp probe_first_frame(ds, compressed?) do
    case PixelData.frame(ds, 0) do
      {:ok, bin} ->
        %{status: :ok, bytes: byte_size(bin), compressed_payload: compressed?}

      {:error, reason} ->
        %{status: :error, reason: inspect(reason), compressed_payload: compressed?}
    end
  rescue
    e -> %{status: :exception, reason: Exception.message(e), compressed_payload: compressed?}
  end

  defp check_json_roundtrip(ds) do
    _ = Json.to_map(ds, bulk_data_uri: fn _tag, _vr -> nil end)
    {:ok, nil}
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp detect_missing_tags(ds, modality, sop_class_uid) do
    base_missing =
      @expected_tags
      |> Enum.filter(fn {_key, tag, _label} -> is_nil(get_trimmed(ds, tag)) end)
      |> Enum.map(fn {_key, _tag, label} -> label end)

    image_object? =
      modality not in ["RTSTRUCT", "SR", "KO", "PR", "REG", "RTPLAN"] and
        sop_class_uid != "1.2.840.10008.5.1.4.1.1.481.3"

    if image_object? do
      img_missing =
        @image_expected_tags
        |> Enum.filter(fn {_key, tag, _label} -> is_nil(get_integer(ds, tag)) end)
        |> Enum.map(fn {_key, _tag, label} -> label end)

      base_missing ++ img_missing
    else
      base_missing
    end
  end

  defp parse_charsets(nil), do: []

  defp parse_charsets(raw) do
    raw
    |> String.split("\\")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp find_non_ascii_tags(ds) do
    ds.elements
    |> Enum.filter(fn {_tag, %DataElement{value: val}} ->
      (is_binary(val) and not String.printable?(val)) or
        (is_binary(val) and contains_non_ascii?(val))
    end)
    |> Enum.filter(fn {_tag, %DataElement{vr: vr}} ->
      vr in [:LO, :LT, :PN, :SH, :ST, :UC, :UT, :CS]
    end)
    |> Enum.map(fn {{g, e}, %DataElement{vr: vr, value: val}} ->
      %{
        tag: format_tag({g, e}),
        vr: Atom.to_string(vr),
        valid_utf8: String.valid?(val),
        preview: inspect(binary_part(val, 0, min(byte_size(val), 40)))
      }
    end)
  end

  defp contains_non_ascii?(bin) do
    bin
    |> :binary.bin_to_list()
    |> Enum.any?(&(&1 > 127))
  end

  defp collect_quirks(
         ts_info,
         missing_tags,
         charsets,
         non_ascii_tags,
         json_status,
         json_error,
         full_parse_status,
         full_parse_error,
         pixel_info,
         deid_status,
         deid_error,
         naive_diff
       ) do
    []
    |> maybe_add_quirk(not ts_info.known, :unknown_transfer_syntax, ts_info.name)
    |> maybe_add_quirk(ts_info.compressed, :compressed_transfer_syntax, ts_info.name)
    |> maybe_add_quirk(ts_info.retired, :retired_transfer_syntax, ts_info.name)
    |> maybe_add_quirk(missing_tags != [], :missing_expected_tags, Enum.join(missing_tags, ", "))
    |> maybe_add_quirk(
      Enum.any?(charsets, &(not CharacterSet.supported?(&1))),
      :unsupported_character_set,
      Enum.join(charsets, "\\")
    )
    |> maybe_add_quirk(
      non_ascii_tags != [],
      :non_ascii_string_values,
      "#{length(non_ascii_tags)} tag(s)"
    )
    |> maybe_add_quirk(json_status == :error, :json_encoding_failure, json_error)
    |> maybe_add_quirk(full_parse_status == :error, :full_parse_failure, full_parse_error)
    |> maybe_add_quirk(deid_status == :error, :deidentification_failure, deid_error)
    |> maybe_add_quirk(
      match?(%{first_frame_probe: %{status: s}} when s != :ok, pixel_info),
      :pixel_frame_extraction_issue,
      inspect(Map.get(pixel_info, :first_frame_probe))
    )
    |> maybe_add_quirk(not is_nil(naive_diff), :stream_take_while_difference, naive_diff)
  end

  defp maybe_add_quirk(acc, false, _type, _detail), do: acc
  defp maybe_add_quirk(acc, true, type, detail), do: [%{type: type, detail: detail} | acc]

  defp build_series_manifests(records) do
    records
    |> Enum.group_by(fn r -> {r.study_instance_uid, r.series_instance_uid} end)
    |> Enum.map(fn {{study_uid, series_uid}, items} ->
      first = hd(items)
      sorted_items = Enum.sort_by(items, &parse_int_sort(&1.instance_number))

      %{
        collection: first.collection,
        study_instance_uid: study_uid,
        series_instance_uid: series_uid,
        modality: first.modality,
        series_description: first.series_description,
        study_description: first.study_description,
        study_date: first.study_date,
        body_part_examined: first.body_part_examined,
        manufacturer: first.manufacturer,
        patient_id: first.patient_id,
        instance_count: length(items),
        total_bytes: Enum.reduce(items, 0, &(&1.file_size_bytes + &2)),
        transfer_syntax_uids: items |> Enum.map(& &1.transfer_syntax_uid) |> Enum.uniq(),
        transfer_syntax_names: items |> Enum.map(& &1.transfer_syntax_name) |> Enum.uniq(),
        compressed: Enum.any?(items, & &1.compressed),
        sop_class_uids:
          items |> Enum.map(& &1.sop_class_uid) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
        sop_class_names:
          items |> Enum.map(& &1.sop_class_name) |> Enum.reject(&is_nil/1) |> Enum.uniq(),
        rows: first.rows,
        columns: first.columns,
        max_frames: items |> Enum.map(& &1.number_of_frames) |> Enum.max(fn -> 1 end),
        specific_character_sets:
          items |> Enum.flat_map(& &1.specific_character_sets) |> Enum.uniq(),
        file_paths: Enum.map(sorted_items, & &1.relative_path)
      }
    end)
    |> Enum.sort_by(fn s ->
      {s.collection, s.modality, s.study_instance_uid, s.series_instance_uid}
    end)
  end

  defp build_study_manifests(series_manifests) do
    series_manifests
    |> Enum.group_by(& &1.study_instance_uid)
    |> Enum.map(fn {study_uid, series_list} ->
      first = hd(series_list)

      %{
        collection: first.collection,
        study_instance_uid: study_uid,
        study_date: first.study_date,
        study_description: first.study_description,
        patient_id: first.patient_id,
        series_count: length(series_list),
        instance_count: Enum.reduce(series_list, 0, &(&1.instance_count + &2)),
        total_bytes: Enum.reduce(series_list, 0, &(&1.total_bytes + &2)),
        modalities: series_list |> Enum.map(& &1.modality) |> Enum.uniq() |> Enum.sort(),
        series_uids: Enum.map(series_list, & &1.series_instance_uid)
      }
    end)
    |> Enum.sort_by(& &1.study_instance_uid)
  end

  defp build_audit_report(records, parse_errors, header_us, full_us, wall_us) do
    ok_records = Enum.filter(records, &(&1.status == :ok))
    total = length(records)
    header_ms = Float.round(header_us / 1000, 2)
    full_ms = Float.round(full_us / 1000, 2)
    wall_ms = Float.round(wall_us / 1000, 2)

    header_fps = if header_us > 0, do: Float.round(total / (header_us / 1_000_000), 1), else: 0.0
    full_fps = if full_us > 0, do: Float.round(total / (full_us / 1_000_000), 1), else: 0.0

    header_ms_per_file = if total > 0, do: Float.round(header_ms / total, 3), else: 0.0
    full_ms_per_file = if total > 0, do: Float.round(full_ms / total, 3), else: 0.0

    transfer_syntaxes =
      ok_records
      |> Enum.group_by(& &1.transfer_syntax_uid)
      |> Enum.map(fn {uid, items} ->
        first = hd(items)

        %{
          uid: uid,
          name: first.transfer_syntax_name,
          known: first.transfer_syntax_known,
          compressed: first.compressed,
          retired: first.retired_transfer_syntax,
          instance_count: length(items)
        }
      end)
      |> Enum.sort_by(& &1.instance_count, :desc)

    missing_tag_counts =
      ok_records
      |> Enum.flat_map(& &1.missing_tags)
      |> Enum.frequencies()

    quirks_by_type =
      records
      |> Enum.flat_map(fn r -> Enum.map(r.quirks, &Map.put(&1, :file, r.relative_path)) end)
      |> Enum.group_by(& &1.type)
      |> Enum.map(fn {type, entries} ->
        %{
          type: type,
          count: length(entries),
          sample_details:
            entries |> Enum.map(&"#{&1.file}: #{&1.detail}") |> Enum.uniq() |> Enum.take(10)
        }
      end)
      |> Enum.sort_by(& &1.count, :desc)

    character_sets =
      ok_records
      |> Enum.flat_map(& &1.specific_character_sets)
      |> Enum.frequencies()

    multiframe_instances =
      ok_records
      |> Enum.filter(&(&1.number_of_frames > 1))
      |> Enum.map(fn r ->
        %{
          file: r.relative_path,
          modality: r.modality,
          number_of_frames: r.number_of_frames,
          rows: r.rows,
          columns: r.columns,
          compressed: r.compressed,
          pixel_info: r.pixel_info
        }
      end)

    %{
      throughput: %{
        total_files: total,
        header_parse_ms: header_ms,
        header_files_per_sec: header_fps,
        header_ms_per_file: header_ms_per_file,
        full_parse_ms: full_ms,
        full_files_per_sec: full_fps,
        full_ms_per_file: full_ms_per_file,
        wall_ms: wall_ms
      },
      recovery_and_deidentification: %{
        stream_fallback_recovered: Enum.count(ok_records, &(&1.stream_fallback_status == :ok)),
        stream_fallback_failed: Enum.count(ok_records, &(&1.stream_fallback_status == :error)),
        deidentify_ok: Enum.count(ok_records, &(&1.deidentify_status == :ok)),
        deidentify_failed: Enum.count(ok_records, &(&1.deidentify_status == :error))
      },
      parse_errors:
        Enum.map(parse_errors, fn e ->
          %{file: e.relative_path, error: e.error}
        end),
      transfer_syntaxes: transfer_syntaxes,
      character_sets: character_sets,
      missing_tag_counts: missing_tag_counts,
      multiframe_instances: multiframe_instances,
      quirks: quirks_by_type
    }
  end

  defp extract_filters(opts) do
    %{
      modality: normalize_filter(Keyword.get(opts, :modality)),
      body_part: normalize_filter(Keyword.get(opts, :body_part)),
      collection: normalize_filter(Keyword.get(opts, :collection)),
      transfer_syntax_uid: normalize_filter(Keyword.get(opts, :transfer_syntax_uid)),
      query: normalize_filter(Keyword.get(opts, :query))
    }
  end

  defp normalize_filter(nil), do: nil
  defp normalize_filter(""), do: nil
  defp normalize_filter(val), do: val |> to_string() |> String.trim() |> String.upcase()

  defp matches_filters?(record, filters) do
    match_exact?(record.modality, filters.modality) and
      match_exact?(record.body_part_examined, filters.body_part) and
      match_exact?(record.collection, filters.collection) and
      match_exact?(record.transfer_syntax_uid, filters.transfer_syntax_uid) and
      match_query?(record, filters.query)
  end

  defp match_exact?(_val, nil), do: true
  defp match_exact?(nil, _expected), do: false
  defp match_exact?(val, expected), do: String.upcase(to_string(val)) == expected

  defp match_query?(_record, nil), do: true

  defp match_query?(record, q) do
    haystack =
      [
        record.collection,
        record.modality,
        record.series_description,
        record.study_description,
        record.body_part_examined,
        record.manufacturer,
        record.sop_class_name,
        record.patient_id
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" ")
      |> String.upcase()

    String.contains?(haystack, q)
  end

  defp infer_collection(rel_path) do
    case Path.split(rel_path) do
      [first, _second | _rest] -> first
      _ -> "local"
    end
  end

  defp get_trimmed(ds, tag) do
    case DataSet.get(ds, tag) do
      val when is_binary(val) ->
        val
        |> String.trim_trailing(<<0>>)
        |> String.trim()
        |> case do
          "" -> nil
          cleaned -> cleaned
        end

      val when is_integer(val) ->
        Integer.to_string(val)

      _ ->
        nil
    end
  end

  defp get_integer(ds, tag) do
    case DataSet.decoded_value(ds, tag) do
      val when is_integer(val) ->
        val

      val when is_binary(val) ->
        case Integer.parse(String.trim(val)) do
          {int, ""} -> int
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp parse_int_sort(nil), do: 0

  defp parse_int_sort(str) do
    case Integer.parse(str) do
      {n, _} -> n
      :error -> 0
    end
  end

  defp format_tag({group, element}) do
    g = group |> Integer.to_string(16) |> String.pad_leading(4, "0")
    e = element |> Integer.to_string(16) |> String.pad_leading(4, "0")
    "(#{g},#{e})"
  end
end
