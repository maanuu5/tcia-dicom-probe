defmodule TciaDicomProbe.TciaClient do
  @moduledoc """
  Client for the public TCIA NBIA Search REST API v1.

  Fetches public open-access series metadata and downloads DICOM series ZIP
  archives into a local gitignored directory without committing binaries.
  """

  @default_base_url "https://services.cancerimagingarchive.net/nbia-api/services/v1"

  @default_series [
    %{
      collection: "Adrenal-ACC-Ki67-Seg",
      modality: "CT",
      series_uid: "1.3.6.1.4.1.14519.5.2.1.308225634105880402367216707315096474314",
      description: "Delayed phase abdominal CT series (28 instances)"
    },
    %{
      collection: "ACRIN-NSCLC-FDG-PET",
      modality: "MR",
      series_uid: "1.3.6.1.4.1.14519.5.2.1.7009.2403.138609946819631782860535865081",
      description: "Coronal post-contrast T1 MR series (26 instances)"
    },
    %{
      collection: "Adrenal-ACC-Ki67-Seg",
      modality: "SEG",
      series_uid: "1.3.6.1.4.1.14519.5.2.1.306666910322083994740570837636393843028",
      description: "Multi-frame DICOM Segmentation object (1 instance)"
    },
    %{
      collection: "4D-Lung",
      modality: "RTSTRUCT",
      series_uid: "2.25.191600649947433043625459152443029884365.11",
      description: "Radiotherapy Structure Set object (1 instance, Implicit VR LE)"
    },
    %{
      collection: "COVID-19-AR",
      modality: "DX",
      series_uid: "1.3.6.1.4.1.14519.5.2.1.9999.103.2549885937948567089358251979958",
      description: "Digital X-Ray chest AP (1 instance, Implicit VR LE, no SpecificCharacterSet)"
    },
    %{
      collection: "LIDC-IDRI",
      modality: "SR",
      series_uid: "1.2.276.0.7230010.3.1.3.0.40365.1553324633.411829",
      description: "DICOM Structured Report nodule evaluation (1 instance, no pixel data)"
    },
    %{
      collection: "Breast-Cancer-Screening-DBT",
      modality: "MG",
      series_uid: "1.2.826.0.1.3680043.8.498.66785618348005305674256553902909034786",
      description: "Digital breast tomosynthesis MG (1 instance, JPEG 2000 Lossless)"
    }
  ]

  @doc """
  Returns the curated default list of public TCIA series (~59 DICOM files total across CT, MR, SEG, RTSTRUCT).
  """
  @spec default_series() :: [map()]
  def default_series, do: @default_series

  @doc """
  Queries `/getSeries` for a collection (and optional filters like `modality`).
  """
  @spec get_series(String.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def get_series(collection, opts \\ []) when is_binary(collection) do
    params =
      [{"Collection", collection}]
      |> maybe_add_param("Modality", Keyword.get(opts, :modality))

    req = build_req(opts)

    case Req.get(req, url: "/getSeries", params: params) do
      {:ok, %Req.Response{status: 200, body: body}} when is_list(body) ->
        {:ok, body}

      {:ok, %Req.Response{status: 200, body: ""}} ->
        {:ok, []}

      {:ok, %Req.Response{status: 204}} ->
        {:ok, []}

      {:ok, %Req.Response{status: status, body: body}} ->
        {:error, {:http_error, status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Downloads a single TCIA series via `/getImage?SeriesInstanceUID=...` and extracts
  `.dcm` files into `dest_dir`.

  Skips downloading if `.dcm` files already exist in the target series directory
  unless `force: true` is passed.
  """
  @spec download_series(map() | String.t(), Path.t(), keyword()) ::
          {:ok, map()} | {:error, term()}
  def download_series(series_uid, dest_dir, opts \\ [])

  def download_series(series_uid, dest_dir, opts) when is_binary(series_uid) do
    download_series(
      %{collection: "custom", modality: "DICOM", series_uid: series_uid},
      dest_dir,
      opts
    )
  end

  def download_series(%{series_uid: series_uid} = spec, dest_dir, opts) do
    collection = Map.get(spec, :collection, "custom")
    modality = Map.get(spec, :modality, "DICOM")
    force? = Keyword.get(opts, :force, false)
    series_dir = series_output_dir(dest_dir, collection, modality, series_uid)
    existing_dcms = list_dcm_files(series_dir)

    if existing_dcms != [] and not force? do
      {:ok,
       %{
         collection: collection,
         modality: modality,
         series_uid: series_uid,
         directory: series_dir,
         file_count: length(existing_dcms),
         bytes_extracted: sum_file_sizes(existing_dcms),
         duration_ms: 0,
         status: :cached
       }}
    else
      do_download_series(spec, series_dir, opts)
    end
  end

  @doc """
  Downloads a list of TCIA series specifications into `dest_dir` and writes `fetch_manifest.json`.
  """
  @spec fetch_all([map()], Path.t(), keyword()) :: {:ok, [map()]} | {:error, term()}
  def fetch_all(series_specs \\ @default_series, dest_dir \\ "data", opts \\ []) do
    File.mkdir_p!(dest_dir)

    results =
      Enum.reduce_while(series_specs, {:ok, []}, fn spec, {:ok, acc} ->
        case download_series(spec, dest_dir, opts) do
          {:ok, info} -> {:cont, {:ok, [info | acc]}}
          {:error, reason} -> {:halt, {:error, {spec.series_uid, reason}}}
        end
      end)

    case results do
      {:ok, entries} ->
        ordered = Enum.reverse(entries)
        write_fetch_manifest(dest_dir, ordered)
        {:ok, ordered}

      {:error, _} = err ->
        err
    end
  end

  @doc false
  @spec series_output_dir(Path.t(), String.t(), String.t(), String.t()) :: Path.t()
  def series_output_dir(dest_dir, collection, modality, series_uid) do
    safe_col = sanitize_segment(collection)
    safe_mod = sanitize_segment(modality)
    short_uid = series_uid |> String.split(".") |> List.last() |> sanitize_segment()
    hash = :crypto.hash(:sha256, series_uid) |> Base.encode16(case: :lower) |> binary_part(0, 8)
    Path.join([dest_dir, safe_col, "#{safe_mod}_#{short_uid}_#{hash}"])
  end

  defp do_download_series(%{series_uid: series_uid} = spec, series_dir, opts) do
    collection = Map.get(spec, :collection, "custom")
    modality = Map.get(spec, :modality, "DICOM")

    File.rm_rf!(series_dir)
    File.mkdir_p!(series_dir)

    tmp_zip =
      Path.join(
        System.tmp_dir!(),
        "tcia_#{:erlang.unique_integer([:positive])}.zip"
      )

    req = build_req(opts)
    start_us = System.monotonic_time(:microsecond)

    result =
      try do
        case Req.get(req,
               url: "/getImage",
               params: [{"SeriesInstanceUID", series_uid}],
               into: File.stream!(tmp_zip)
             ) do
          {:ok, %Req.Response{status: 200}} ->
            extract_zip(tmp_zip, series_dir)

          {:ok, %Req.Response{status: status}} ->
            {:error, {:http_error, status}}

          {:error, reason} ->
            {:error, reason}
        end
      after
        File.rm(tmp_zip)
      end

    duration_ms = Float.round((System.monotonic_time(:microsecond) - start_us) / 1000, 2)

    case result do
      {:ok, files} ->
        {:ok,
         %{
           collection: collection,
           modality: modality,
           series_uid: series_uid,
           directory: series_dir,
           file_count: length(files),
           bytes_extracted: sum_file_sizes(files),
           duration_ms: duration_ms,
           status: :downloaded
         }}

      {:error, _} = err ->
        File.rm_rf!(series_dir)
        err
    end
  end

  defp extract_zip(zip_path, series_dir) do
    expanded_dest = Path.expand(series_dir)

    case :zip.unzip(String.to_charlist(zip_path), [:memory]) do
      {:ok, entries} ->
        files =
          entries
          |> Enum.reject(fn {name_charlist, _bin} ->
            name = List.to_string(name_charlist)
            String.ends_with?(name, "/") or String.contains?(name, "..")
          end)
          |> Enum.filter(fn {name_charlist, bin} ->
            name = List.to_string(name_charlist)

            byte_size(bin) > 0 and
              (String.ends_with?(String.downcase(name), ".dcm") or dicom_p10?(bin))
          end)
          |> Enum.with_index(1)
          |> Enum.map(fn {{name_charlist, bin}, idx} ->
            base =
              name_charlist
              |> List.to_string()
              |> Path.basename()
              |> ensure_dcm_ext(idx)

            out_path = Path.join(expanded_dest, base)
            File.write!(out_path, bin)
            out_path
          end)

        if files == [] do
          {:error, :empty_series_archive}
        else
          {:ok, files}
        end

      {:error, reason} ->
        {:error, {:zip_error, reason}}
    end
  end

  defp dicom_p10?(<<_preamble::binary-size(128), "DICM", _rest::binary>>), do: true
  defp dicom_p10?(_), do: false

  defp ensure_dcm_ext(name, idx) do
    if String.ends_with?(String.downcase(name), ".dcm") do
      name
    else
      "instance_#{idx}.dcm"
    end
  end

  defp write_fetch_manifest(dest_dir, entries) do
    payload = %{
      fetched_at: DateTime.utc_now() |> DateTime.to_iso8601(),
      source_api: @default_base_url,
      series: entries
    }

    File.write!(Path.join(dest_dir, "fetch_manifest.json"), Jason.encode!(payload, pretty: true))
  end

  defp list_dcm_files(dir) do
    if File.dir?(dir) do
      Path.wildcard(Path.join(dir, "**/*.dcm")) |> Enum.sort()
    else
      []
    end
  end

  defp sum_file_sizes(paths) do
    Enum.reduce(paths, 0, fn path, acc ->
      case File.stat(path) do
        {:ok, %File.Stat{size: size}} -> acc + size
        _ -> acc
      end
    end)
  end

  defp sanitize_segment(str) do
    str
    |> to_string()
    |> String.replace(~r/[^A-Za-z0-9._-]+/, "_")
  end

  defp maybe_add_param(params, _key, nil), do: params
  defp maybe_add_param(params, key, val), do: params ++ [{key, val}]

  defp build_req(opts) do
    base_url = Keyword.get(opts, :base_url, @default_base_url)
    extra = Keyword.get(opts, :req_options, [])

    [base_url: base_url, receive_timeout: 120_000, retry: :transient, max_retries: 2]
    |> Keyword.merge(extra)
    |> Req.new()
  end
end
