defmodule TciaDicomProbe.DicomFixtures do
  @moduledoc false

  alias Dicom.{DataSet, Tag, UID}

  def write_ct_series(dir, study_uid, series_uid, count \\ 2, opts \\ []) do
    File.mkdir_p!(dir)
    body_part = Keyword.get(opts, :body_part, "CHEST")
    series_desc = Keyword.get(opts, :series_desc, "Axial CT, 5.0mm")

    Enum.map(1..count, fn idx ->
      sop_uid = "#{series_uid}.#{idx}"

      ds =
        DataSet.new()
        |> put_file_meta(UID.ct_image_storage(), sop_uid)
        |> DataSet.put(Tag.sop_class_uid(), :UI, UID.ct_image_storage())
        |> DataSet.put(Tag.sop_instance_uid(), :UI, sop_uid)
        |> DataSet.put(Tag.study_instance_uid(), :UI, study_uid)
        |> DataSet.put(Tag.series_instance_uid(), :UI, series_uid)
        |> DataSet.put(Tag.modality(), :CS, "CT")
        |> DataSet.put(Tag.patient_id(), :LO, "PAT001")
        |> DataSet.put(Tag.study_date(), :DA, "20250101")
        |> DataSet.put({0x0008, 0x103E}, :LO, series_desc)
        |> DataSet.put({0x0018, 0x0015}, :CS, body_part)
        |> DataSet.put({0x0020, 0x0013}, :IS, Integer.to_string(idx))
        |> DataSet.put({0x0008, 0x0005}, :CS, "ISO_IR 100")
        |> DataSet.put(Tag.rows(), :US, 4)
        |> DataSet.put(Tag.columns(), :US, 4)
        |> DataSet.put({0x0028, 0x0100}, :US, 16)
        |> DataSet.put({0x0028, 0x0101}, :US, 16)
        |> DataSet.put({0x0028, 0x0102}, :US, 15)
        |> DataSet.put({0x0028, 0x0103}, :US, 0)
        |> DataSet.put({0x0028, 0x0002}, :US, 1)
        |> DataSet.put({0x7FE0, 0x0010}, :OW, :binary.copy(<<1, 0>>, 16))

      {:ok, bin} = Dicom.write(ds)
      path = Path.join(dir, "ct_#{idx}.dcm")
      File.write!(path, bin)
      path
    end)
  end

  def write_multiframe_seg(path, study_uid, series_uid, frames \\ 4) do
    File.mkdir_p!(Path.dirname(path))

    ds =
      DataSet.new()
      |> put_file_meta("1.2.840.10008.5.1.4.1.1.66.4", "#{series_uid}.1")
      |> DataSet.put(Tag.sop_class_uid(), :UI, "1.2.840.10008.5.1.4.1.1.66.4")
      |> DataSet.put(Tag.sop_instance_uid(), :UI, "#{series_uid}.1")
      |> DataSet.put(Tag.study_instance_uid(), :UI, study_uid)
      |> DataSet.put(Tag.series_instance_uid(), :UI, series_uid)
      |> DataSet.put(Tag.modality(), :CS, "SEG")
      |> DataSet.put(Tag.patient_id(), :LO, "PAT001")
      |> DataSet.put(Tag.study_date(), :DA, "20250101")
      |> DataSet.put({0x0008, 0x103E}, :LO, "Tumor Segmentation")
      |> DataSet.put({0x0020, 0x0013}, :IS, "1")
      |> DataSet.put(Tag.rows(), :US, 8)
      |> DataSet.put(Tag.columns(), :US, 8)
      |> DataSet.put(Tag.number_of_frames(), :IS, Integer.to_string(frames))
      |> DataSet.put({0x0028, 0x0100}, :US, 8)
      |> DataSet.put({0x0028, 0x0101}, :US, 8)
      |> DataSet.put({0x0028, 0x0102}, :US, 7)
      |> DataSet.put({0x0028, 0x0103}, :US, 0)
      |> DataSet.put({0x0028, 0x0002}, :US, 1)
      |> DataSet.put({0x7FE0, 0x0010}, :OB, :binary.copy(<<255>>, 8 * 8 * frames))

    {:ok, bin} = Dicom.write(ds)
    File.write!(path, bin)
    path
  end

  def write_implicit_vr_undefined_sq(path, study_uid, series_uid) do
    File.mkdir_p!(Path.dirname(path))
    ts_uid = pad_even_uid("1.2.840.10008.1.2")
    sop_class = pad_even_uid("1.2.840.10008.5.1.4.1.1.481.3")
    sop_inst = pad_even_uid("#{series_uid}.1")

    meta_elements =
      explicit_le_elem(0x0002, 0x0002, "UI", sop_class) <>
        explicit_le_elem(0x0002, 0x0003, "UI", sop_inst) <>
        explicit_le_elem(0x0002, 0x0010, "UI", ts_uid)

    meta_group_len =
      <<0x02, 0x00, 0x00, 0x00, "UL", 4::little-16, byte_size(meta_elements)::little-32>>

    # Minimal Implicit VR Little Endian data set with an undefined-length sequence (3006,0010)
    sq_item =
      implicit_le_elem(0x0008, 0x0016, sop_class) <>
        <<0xFE, 0xFF, 0x00, 0xE0, 8::little-32>> <>
        implicit_le_elem(0x0020, 0x000D, pad_even_uid(study_uid))

    _ = sq_item

    item_payload = implicit_le_elem(0x0020, 0x0013, "1 ")

    sq =
      <<0x06, 0x30, 0x10, 0x00, 0xFF, 0xFF, 0xFF, 0xFF>> <>
        <<0xFE, 0xFF, 0x00, 0xE0, 0xFF, 0xFF, 0xFF, 0xFF>> <>
        item_payload <>
        <<0xFE, 0xFF, 0x0D, 0xE0, 0::little-32>> <>
        <<0xFE, 0xFF, 0xDD, 0xE0, 0::little-32>>

    dataset =
      implicit_le_elem(0x0008, 0x0016, sop_class) <>
        implicit_le_elem(0x0008, 0x0018, sop_inst) <>
        implicit_le_elem(0x0008, 0x0060, "RTSTRUCT") <>
        implicit_le_elem(0x0020, 0x000D, pad_even_uid(study_uid)) <>
        implicit_le_elem(0x0020, 0x000E, pad_even_uid(series_uid)) <>
        sq

    bin = :binary.copy(<<0>>, 128) <> "DICM" <> meta_group_len <> meta_elements <> dataset
    File.write!(path, bin)
    path
  end

  def write_compressed_header_sample(path, study_uid, series_uid) do
    File.mkdir_p!(Path.dirname(path))
    ts_uid = pad_even_uid("1.2.840.10008.1.2.4.90")
    sop_class = pad_even_uid(UID.ct_image_storage())
    sop_inst = pad_even_uid("#{series_uid}.1")

    meta_elements =
      explicit_le_elem(0x0002, 0x0002, "UI", sop_class) <>
        explicit_le_elem(0x0002, 0x0003, "UI", sop_inst) <>
        explicit_le_elem(0x0002, 0x0010, "UI", ts_uid)

    meta_group_len =
      <<0x02, 0x00, 0x00, 0x00, "UL", 4::little-16, byte_size(meta_elements)::little-32>>

    dataset =
      explicit_le_elem(0x0008, 0x0016, "UI", sop_class) <>
        explicit_le_elem(0x0008, 0x0018, "UI", sop_inst) <>
        explicit_le_elem(0x0008, 0x0060, "CS", "CT") <>
        explicit_le_elem(0x0020, 0x000D, "UI", pad_even_uid(study_uid)) <>
        explicit_le_elem(0x0020, 0x000E, "UI", pad_even_uid(series_uid)) <>
        explicit_le_us(0x0028, 0x0010, 64) <>
        explicit_le_us(0x0028, 0x0011, 64) <>
        <<0xE0, 0x7F, 0x10, 0x00, "OB", 0::16, 0xFF, 0xFF, 0xFF, 0xFF>> <>
        <<0xFE, 0xFF, 0x00, 0xE0, 0::little-32>> <>
        <<0xFE, 0xFF, 0x00, 0xE0, 4::little-32, 0xFF, 0x4F, 0xFF, 0x51>> <>
        <<0xFE, 0xFF, 0xDD, 0xE0, 0::little-32>>

    bin = :binary.copy(<<0>>, 128) <> "DICM" <> meta_group_len <> meta_elements <> dataset
    File.write!(path, bin)
    path
  end

  def write_latin1_patient_name(path, study_uid, series_uid) do
    File.mkdir_p!(Path.dirname(path))

    ds =
      DataSet.new()
      |> put_file_meta(UID.mr_image_storage(), "#{series_uid}.1")
      |> DataSet.put(Tag.sop_class_uid(), :UI, UID.mr_image_storage())
      |> DataSet.put(Tag.sop_instance_uid(), :UI, "#{series_uid}.1")
      |> DataSet.put(Tag.study_instance_uid(), :UI, study_uid)
      |> DataSet.put(Tag.series_instance_uid(), :UI, series_uid)
      |> DataSet.put(Tag.modality(), :CS, "MR")
      |> DataSet.put({0x0008, 0x0005}, :CS, "ISO_IR 100")
      |> DataSet.put(Tag.patient_name(), :PN, <<"M", 0xFC, "ller^J", 0xF6, "rg">>)
      |> DataSet.put(Tag.rows(), :US, 2)
      |> DataSet.put(Tag.columns(), :US, 2)

    {:ok, bin} = Dicom.write(ds)
    File.write!(path, bin)
    path
  end

  defp put_file_meta(
         ds,
         sop_class_uid,
         sop_instance_uid,
         ts_uid \\ UID.explicit_vr_little_endian()
       ) do
    ds
    |> DataSet.put(Tag.media_storage_sop_class_uid(), :UI, sop_class_uid)
    |> DataSet.put(Tag.media_storage_sop_instance_uid(), :UI, sop_instance_uid)
    |> DataSet.put(Tag.transfer_syntax_uid(), :UI, ts_uid)
  end

  defp explicit_le_elem(group, elem, vr, value) do
    padded = pad_even_text(value)

    <<group::little-16, elem::little-16, vr::binary-size(2), byte_size(padded)::little-16,
      padded::binary>>
  end

  defp explicit_le_us(group, elem, val) do
    <<group::little-16, elem::little-16, "US", 2::little-16, val::little-16>>
  end

  defp implicit_le_elem(group, elem, value) do
    padded = pad_even_text(value)
    <<group::little-16, elem::little-16, byte_size(padded)::little-32, padded::binary>>
  end

  defp pad_even_uid(uid) when rem(byte_size(uid), 2) == 1, do: uid <> <<0>>
  defp pad_even_uid(uid), do: uid

  defp pad_even_text(val) when rem(byte_size(val), 2) == 1, do: val <> " "
  defp pad_even_text(val), do: val
end
