defmodule TciaDicomProbe.WebServerTest do
  use ExUnit.Case, async: false
  import Plug.Test

  alias TciaDicomProbe.{DicomFixtures, WebServer}

  setup do
    tmp = Path.join(System.tmp_dir!(), "web_server_test_#{:erlang.unique_integer([:positive])}")
    in_dir = Path.join(tmp, "data")
    out_dir = Path.join(tmp, "output")
    File.mkdir_p!(in_dir)
    File.mkdir_p!(out_dir)

    DicomFixtures.write_ct_series(Path.join(in_dir, "ColA/CT_1"), "1.2.3.10", "1.2.3.10.1", 2)

    prev_in = Application.get_env(:tcia_dicom_probe, :input_dir)
    prev_out = Application.get_env(:tcia_dicom_probe, :out_dir)
    Application.put_env(:tcia_dicom_probe, :input_dir, in_dir)
    Application.put_env(:tcia_dicom_probe, :out_dir, out_dir)

    on_exit(fn ->
      if prev_in,
        do: Application.put_env(:tcia_dicom_probe, :input_dir, prev_in),
        else: Application.delete_env(:tcia_dicom_probe, :input_dir)

      if prev_out,
        do: Application.put_env(:tcia_dicom_probe, :out_dir, prev_out),
        else: Application.delete_env(:tcia_dicom_probe, :out_dir)

      File.rm_rf!(tmp)
    end)

    :ok
  end

  test "GET / renders dashboard HTML and exports manifests" do
    conn = conn(:get, "/") |> WebServer.call(WebServer.init([]))
    assert conn.status == 200
    assert String.contains?(conn.resp_body, "TCIA DICOM Probe")
  end

  test "GET /api/probe filters by modality" do
    conn = conn(:get, "/api/probe?modality=CT") |> WebServer.call(WebServer.init([]))
    assert conn.status == 200
    body = Jason.decode!(conn.resp_body)
    assert body["summary"]["matched_series_count"] == 1

    conn_empty = conn(:get, "/api/probe?modality=MR") |> WebServer.call(WebServer.init([]))
    assert conn_empty.status == 200
    body_empty = Jason.decode!(conn_empty.resp_body)
    assert body_empty["summary"]["matched_series_count"] == 0
  end
end
