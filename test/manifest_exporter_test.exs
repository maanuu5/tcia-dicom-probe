defmodule TciaDicomProbe.ManifestExporterTest do
  use ExUnit.Case, async: true

  alias TciaDicomProbe.{DicomFixtures, ManifestExporter, Scanner}

  setup do
    tmp = Path.join(System.tmp_dir!(), "exporter_test_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    %{tmp: tmp}
  end

  test "exports JSON, escaped CSV, and Markdown audit reports", %{tmp: tmp} do
    in_dir = Path.join(tmp, "in")
    out_dir = Path.join(tmp, "out")

    DicomFixtures.write_ct_series(Path.join(in_dir, "ColA/CT_1"), "1.2.3.1", "1.2.3.1.1", 2,
      series_desc: ~s(Axial, "Chest" 5mm)
    )

    {:ok, scan} = Scanner.scan_directory(in_dir)
    {:ok, paths} = ManifestExporter.export_all(scan, out_dir)

    assert File.exists?(paths.series_manifest_json)
    assert File.exists?(paths.series_manifest_csv)
    assert File.exists?(paths.audit_report_json)
    assert File.exists?(paths.audit_report_md)

    decoded = paths.series_manifest_json |> File.read!() |> Jason.decode!()
    assert decoded["summary"]["matched_series_count"] == 1
    assert hd(decoded["series"])["instance_count"] == 2

    csv = File.read!(paths.series_manifest_csv)
    assert String.contains?(csv, ~s("Axial, ""Chest"" 5mm"))

    md = File.read!(paths.audit_report_md)
    assert String.contains?(md, "TCIA Probe Audit Report")
    assert String.contains?(md, "ColA")
  end
end
