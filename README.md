# `tcia-dicom-probe`

Standalone Elixir probe evaluating `:dicom` (`~> 0.9.3`, initially benchmarked on `0.9.2` to match `KathiraveluLab/DIA`) against real, public, anonymized **TCIA (The Cancer Imaging Archive)** DICOM datasets.

It provides:
1. A reproducible TCIA NBIA Search REST API v1 sample fetcher (`mix tcia.fetch`) writing to gitignored `data/`.
2. A local DICOM header scanner with metadata querying/filtering (`mix tcia.probe`), streaming fallback recovery, and PS3.15 de-identification checks.
3. Grouped Study/Series manifest exporters (`output/series_manifest.json`, `output/series_manifest.csv`).
4. An edge-case audit report (`output/audit_report.json`, `output/audit_report.md`) and an interactive web dashboard (`mix tcia.serve`).

## Quick Start

```bash
mix deps.get
mix tcia.fetch && mix tcia.probe
mix tcia.serve   # opens interactive dashboard on http://localhost:4040
```

Optional metadata filtering examples:

```bash
mix tcia.probe --modality CT
mix tcia.probe --query ADRENAL --out output_adrenal
mix tcia.probe --fetch --modality MG
```

## Public TCIA Series Tested (59 Files, 33.39 MB)

| Collection | Modality | Files | Transfer Syntax (`0002,0010`) | Dimensions | `SeriesInstanceUID` |
| :--- | :--- | ---: | :--- | :--- | :--- |
| `Adrenal-ACC-Ki67-Seg` | `CT` | 28 | Explicit VR Little Endian (`1.2.840.10008.1.2.1`) | `512x512` (1f) | `1.3.6.1.4.1.14519.5.2.1.308225634105880402367216707315096474314` |
| `ACRIN-NSCLC-FDG-PET` | `MR` | 26 | Explicit VR Little Endian (`1.2.840.10008.1.2.1`) | `256x256` (1f) | `1.3.6.1.4.1.14519.5.2.1.7009.2403.138609946819631782860535865081` |
| `Adrenal-ACC-Ki67-Seg` | `SEG` | 1 | Explicit VR Little Endian (`1.2.840.10008.1.2.1`) | `512x512` (121f) | `1.3.6.1.4.1.14519.5.2.1.306666910322083994740570837636393843028` |
| `4D-Lung` | `RTSTRUCT` | 1 | Implicit VR Little Endian (`1.2.840.10008.1.2`) | N/A | `2.25.191600649947433043625459152443029884365.11` |
| `COVID-19-AR` | `DX` | 1 | Implicit VR Little Endian (`1.2.840.10008.1.2`) | `2106x2359` (1f) | `1.3.6.1.4.1.14519.5.2.1.9999.103.2549885937948567089358251979958` |
| `LIDC-IDRI` | `SR` | 1 | Explicit VR Little Endian (`1.2.840.10008.1.2.1`) | N/A | `1.2.276.0.7230010.3.1.3.0.40365.1553324633.411829` |
| `Breast-Cancer-Screening-DBT` | `MG` | 1 | JPEG 2000 Lossless Only (`1.2.840.10008.1.2.4.90`) | `2457x1996` (21f) | `1.2.826.0.1.3680043.8.498.66785618348005305674256553902909034786` |

## Throughput Baseline (Native WSL2 `ext4`, `:dicom 0.9.3`, Elixir 1.19.7 / OTP 27)

| Mode | Total Time (ms) | Throughput (files/sec) | Avg Latency (ms/file) |
| :--- | ---: | ---: | ---: |
| Header-only streaming (`Dicom.stream_parse_file/1`) | 177.81 | 331.8 | 3.014 |
| Full parse (`Dicom.parse_file/1`, 59/59 succeeded) | 28.59 | 2064.0 | 0.485 |

## `:dicom` Findings & Upstream Resolution

| Finding | Observed Scope | Details & Status |
| :--- | :--- | :--- |
| `Dicom.parse_file/1` failed on Implicit VR undefined-length sequences in `0.9.2` (**fixed in `0.9.3`**) | `4D-Lung` (`RTSTRUCT`), `COVID-19-AR` (`DX`) | On `:dicom 0.9.2`, `Dicom.P10.Reader` passed raw `0xFFFFFFFF` to `read_sequence_items/4` instead of `:undefined`, returning `{:error, :unexpected_end}` on valid `pydicom`-verified files ([issue #5](https://github.com/Balneario-de-Cofrentes/dicom/issues/5)). Fixed upstream via [Balneario-de-Cofrentes/dicom#6](https://github.com/Balneario-de-Cofrentes/dicom/pull/6) and released in `v0.9.3`; full-parse failures drop from `2` to `0` (`59/59` OK, `59/59` PS3.15 de-identification + `Dicom.write/1` OK). |
| Compressed multi-frame `MG` (`21` frames) | `Breast-Cancer-Screening-DBT` (`MG`) | Uses `1.2.840.10008.1.2.4.90` (`JPEG 2000 Lossless Only`) with `21` encapsulated frames (`109,728`-byte codestream for frame 1) and no `SeriesDescription`. |
| Multi-frame `SEG` object (`121` frames) | `Adrenal-ACC-Ki67-Seg` (`SEG`) | `NumberOfFrames = 121` with `32,768`-byte bit-packed frames (`512x512`). Confirms DIA Mode B `/frames/1` hardcoding needs multi-frame support. |
| Missing optional header tags | `RTSTRUCT`, `DX`, `SR`, `MG`, `MR` | `InstanceNumber` missing on `RTSTRUCT`; `SeriesDescription` missing on `MG`; `SpecificCharacterSet` omitted on `DX` and `SR`; `BodyPartExamined` absent on `MR` and `SR`; `Rows`/`Columns` absent on `RTSTRUCT`/`SR`. |
| Trailing NUL (`<<0>>`) on `UI` values | All 59 files | `Dicom.DataSet.get/2` returns NUL-padded `UI` binaries (e.g., `TransferSyntaxUID`), requiring `String.trim_trailing(<<0>>)` before UID matching or JSON export. |
| Tuple returns on metadata helpers | `:dicom` API | `Dicom.SOPClass.name/1` and `Dicom.PixelData.frame_count/1` return `{:ok, value} \| {:error, reason}` tuples rather than bare values. |

## Verification

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```
