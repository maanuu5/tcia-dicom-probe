defmodule TciaDicomProbe.ScannerTest do
  use ExUnit.Case, async: true

  alias TciaDicomProbe.{DicomFixtures, Scanner}

  setup do
    tmp = Path.join(System.tmp_dir!(), "scanner_test_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    %{tmp: tmp}
  end

  test "scans mixed modalities, groups by study/series, and filters by metadata", %{tmp: tmp} do
    DicomFixtures.write_ct_series(Path.join(tmp, "ColA/CT_1"), "1.2.3.100", "1.2.3.100.1", 3,
      body_part: "ABDOMEN",
      series_desc: "Delayed CT, 5.0mm"
    )

    DicomFixtures.write_multiframe_seg(
      Path.join(tmp, "ColA/SEG_1/seg.dcm"),
      "1.2.3.100",
      "1.2.3.100.2",
      5
    )

    {:ok, result} = Scanner.scan_directory(tmp)

    assert result.summary.total_files_discovered == 4
    assert result.summary.parsed_ok_count == 4
    assert result.summary.parse_error_count == 0
    assert result.summary.matched_study_count == 1
    assert result.summary.matched_series_count == 2
    assert length(result.audit.multiframe_instances) == 1
    assert hd(result.audit.multiframe_instances).number_of_frames == 5

    {:ok, ct_only} = Scanner.scan_directory(tmp, modality: "CT", query: "abdomen")
    assert ct_only.summary.matched_series_count == 1
    assert ct_only.summary.matched_instance_count == 3
  end

  test "parses Implicit VR undefined-length SQ cleanly in both stream and full parse on dicom 0.9.3+",
       %{tmp: tmp} do
    path = Path.join(tmp, "ColB/RTSTRUCT_1/rt.dcm")
    DicomFixtures.write_implicit_vr_undefined_sq(path, "1.2.840.1", "1.2.840.1.1")

    {:ok, result} = Scanner.scan_directory(tmp)

    assert result.summary.parsed_ok_count == 1
    assert result.summary.parse_error_count == 0

    [instance] = result.instances
    assert instance.modality == "RTSTRUCT"
    assert instance.transfer_syntax_uid == "1.2.840.10008.1.2"
    assert instance.full_parse_status == :ok
    refute Enum.any?(instance.quirks, &(&1.type == :full_parse_failure))
    assert instance.stream_fallback_status == :not_needed
    assert instance.deidentify_status == :ok
    assert result.audit.recovery_and_deidentification.stream_fallback_recovered == 0
  end

  test "flags compressed transfer syntax and invalid DICOM files", %{tmp: tmp} do
    DicomFixtures.write_compressed_header_sample(
      Path.join(tmp, "ColC/CT_COMP/j2k.dcm"),
      "1.2.999.1",
      "1.2.999.1.1"
    )

    File.mkdir_p!(Path.join(tmp, "ColC/BAD"))
    File.write!(Path.join(tmp, "ColC/BAD/corrupt.dcm"), "not a valid dicom file")

    {:ok, result} = Scanner.scan_directory(tmp)

    assert result.summary.total_files_discovered == 2
    assert result.summary.parsed_ok_count == 1
    assert result.summary.parse_error_count == 1

    [instance] = result.instances
    assert instance.compressed == true
    assert instance.transfer_syntax_uid == "1.2.840.10008.1.2.4.90"
    assert Enum.any?(instance.quirks, &(&1.type == :compressed_transfer_syntax))
  end

  test "detects non-ASCII Latin-1 string bytes under ISO_IR 100", %{tmp: tmp} do
    DicomFixtures.write_latin1_patient_name(
      Path.join(tmp, "ColD/MR_LATIN1/mr.dcm"),
      "1.2.777.1",
      "1.2.777.1.1"
    )

    {:ok, result} = Scanner.scan_directory(tmp)
    [instance] = result.instances

    assert instance.json_status == :ok
    assert instance.specific_character_sets == ["ISO_IR 100"]
    assert Enum.any?(instance.quirks, &(&1.type == :non_ascii_string_values))
  end
end
