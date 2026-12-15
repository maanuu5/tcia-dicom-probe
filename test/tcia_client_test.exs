defmodule TciaDicomProbe.TciaClientTest do
  use ExUnit.Case, async: true

  alias TciaDicomProbe.TciaClient

  setup do
    tmp = Path.join(System.tmp_dir!(), "tcia_client_test_#{:erlang.unique_integer([:positive])}")
    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf!(tmp) end)
    %{tmp: tmp}
  end

  test "get_series parses JSON list and handles empty responses" do
    plug = fn conn ->
      case conn.query_string do
        "Collection=EMPTY" ->
          Req.Test.json(conn, "")

        _ ->
          Req.Test.json(conn, [%{"SeriesInstanceUID" => "1.2.3", "Modality" => "CT"}])
      end
    end

    assert {:ok, [%{"SeriesInstanceUID" => "1.2.3"}]} =
             TciaClient.get_series("TEST", req_options: [plug: plug])

    assert {:ok, []} = TciaClient.get_series("EMPTY", req_options: [plug: plug])
  end

  test "download_series extracts valid .dcm files from nested zip paths and caches results", %{
    tmp: tmp
  } do
    dcm_stub = :binary.copy(<<0>>, 128) <> "DICM" <> <<0x02, 0x00, 0x00, 0x00>>

    {:ok, {_name, zip_bytes}} =
      :zip.create(
        ~c"series.zip",
        [
          {~c"nested/000001.dcm", dcm_stub},
          {~c"readme.txt", "ignore"}
        ],
        [:memory]
      )

    plug = fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("application/zip")
      |> Plug.Conn.send_resp(200, zip_bytes)
    end

    spec = %{collection: "TEST", modality: "CT", series_uid: "1.2.3.4"}

    assert {:ok, info} = TciaClient.download_series(spec, tmp, req_options: [plug: plug])
    assert info.status == :downloaded
    assert info.file_count == 1
    assert File.exists?(Path.join(info.directory, "000001.dcm"))
    refute File.exists?(Path.join(info.directory, "readme.txt"))

    assert {:ok, cached} = TciaClient.download_series(spec, tmp, req_options: [plug: plug])
    assert cached.status == :cached
  end
end
