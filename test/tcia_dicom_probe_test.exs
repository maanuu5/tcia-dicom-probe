defmodule TciaDicomProbeTest do
  use ExUnit.Case, async: true

  test "default_series includes diverse public TCIA modalities" do
    modalities =
      TciaDicomProbe.TciaClient.default_series()
      |> Enum.map(& &1.modality)
      |> MapSet.new()

    assert MapSet.subset?(
             MapSet.new(["CT", "MR", "SEG", "RTSTRUCT", "DX", "SR", "MG"]),
             modalities
           )
  end
end
