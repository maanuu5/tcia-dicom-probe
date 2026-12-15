# `tcia-dicom-probe`

Standalone Elixir probe evaluating `:dicom` (`0.9.2`, pinned to match `KathiraveluLab/DIA`) against real, public, anonymized **TCIA (The Cancer Imaging Archive)** DICOM datasets.

It provides:
1. A reproducible TCIA NBIA Search REST API v1 sample fetcher (`mix tcia.fetch`) writing to gitignored `data/`.
2. A local DICOM header scanner with metadata querying/filtering (`mix tcia.probe`).
3. Grouped Study/Series manifest exporters (`output/series_manifest.json`, `output/series_manifest.csv`).
4. An edge-case audit report (`output/audit_report.json`, `output/audit_report.md`) capturing `:dicom 0.9.2` quirks and throughput.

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
mix tcia.probe --fetch --modality MR
```

## Public TCIA Series Tested (58 Files, 31.17 MB)

| Collection | Modality | Files | Transfer Syntax (`0002,0010`) | Dimensions | `SeriesInstanceUID` |
| :--- | :--- | ---: | :--- | :--- | :--- |
| `Adrenal-ACC-Ki67-Seg` | `CT` | 28 | Explicit VR Little Endian (`1.2.840.10008.1.2.1`) | `512x512` (1f) | `1.3.6.1.4.1.14519.5.2.1.308225634105880402367216707315096474314` |
| `ACRIN-NSCLC-FDG-PET` | `MR` | 26 | Explicit VR Little Endian (`1.2.840.10008.1.2.1`) | `256x256` (1f) | `1.3.6.1.4.1.14519.5.2.1.7009.2403.138609946819631782860535865081` |
| `Adrenal-ACC-Ki67-Seg` | `SEG` | 1 | Explicit VR Little Endian (`1.2.840.10008.1.2.1`) | `512x512` (121f) | `1.3.6.1.4.1.14519.5.2.1.306666910322083994740570837636393843028` |
| `4D-Lung` | `RTSTRUCT` | 1 | Implicit VR Little Endian (`1.2.840.10008.1.2`) | N/A | `2.25.191600649947433043625459152443029884365.11` |
| `COVID-19-AR` | `DX` | 1 | Implicit VR Little Endian (`1.2.840.10008.1.2`) | `2106x2359` (1f) | `1.3.6.1.4.1.14519.5.2.1.9999.103.2549885937948567089358251979958` |
| `LIDC-IDRI` | `SR` | 1 | Explicit VR Little Endian (`1.2.840.10008.1.2.1`) | N/A | `1.2.276.0.7230010.3.1.3.0.40365.1553324633.411829` |

## Throughput Baseline (Native WSL2 `ext4`, Elixir 1.19.7 / OTP 27)

| Mode | Total Time (ms) | Throughput (files/sec) | Avg Latency (ms/file) |
| :--- | ---: | ---: | ---: |
| Header-only streaming (`Dicom.stream_parse_file/1`) | 118.59 | 489.1 | 2.045 |
| Full parse (`Dicom.parse_file/1`, 56/58 succeeded) | 32.49 | 1784.9 | 0.560 |

## `:dicom 0.9.2` Quirks & Findings

| Finding | Observed Scope | Details & Impact on `KathiraveluLab/DIA` |
| :--- | :--- | :--- |
| `Dicom.parse_file/1` fails with `{:error, :unexpected_end}` on Implicit VR undefined-length sequences | `4D-Lung` (`RTSTRUCT`), `COVID-19-AR` (`DX`) | In `Dicom.P10.Reader`, the Implicit VR Little Endian branch passes raw `0xFFFFFFFF` directly to `read_sequence_items/4` instead of converting it to `:undefined`. Meanwhile `Dicom.stream_parse_file/1` parses all elements cleanly. DIA's `DicomReader.load_dataset/2` and `to_wado_metadata/3` use `Dicom.parse_file/1` and will fail on these objects. |
| Multi-frame `SEG` objects (`121` frames) | `Adrenal-ACC-Ki67-Seg` (`SEG`) | `NumberOfFrames = 121` with `32,768`-byte bit-packed frames (`512x512`). Confirms DIA's Mode B `/frames/1` hardcoding needs multi-frame support. |
| Missing optional header tags | `RTSTRUCT`, `DX`, `SR`, `MR` | `InstanceNumber` missing on `RTSTRUCT`; `SpecificCharacterSet` omitted on `DX` and `SR`; `BodyPartExamined` absent on `MR` and `SR`; `Rows`/`Columns` absent on `RTSTRUCT`/`SR`. |
| Trailing NUL (`<<0>>`) on `UI` values | All 58 files | `Dicom.DataSet.get/2` returns NUL-padded `UI` binaries (e.g., `TransferSyntaxUID`), requiring `String.trim_trailing(<<0>>)` before UID matching or JSON export. |
| Tuple returns on metadata helpers | `:dicom 0.9.2` API | `Dicom.SOPClass.name/1` and `Dicom.PixelData.frame_count/1` return `{:ok, value} \| {:error, reason}` tuples rather than bare values. |
| Elixir 1.19 compiler warning in `:dicom 0.9.2` | `de_identification.ex:658` | `deps/dicom/lib/dicom/de_identification.ex` emits an unreachable `[] -> ds` typing warning under Elixir 1.19. |

## Verification

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```
