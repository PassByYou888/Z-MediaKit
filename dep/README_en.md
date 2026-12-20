# dep — bundled Z dependency closure

`dep/` is not Z-MediaKit's own code. It is the complete dependency-closure snapshot (444 files)
required to compile `src/` and the three demos: the Z base library, the raster library (with Agg /
JPEG-LS / JPEG / WEBP), the four audio codec libraries, the MiniAudio Pascal port and the H.264 /
H.265 video codec units. Besides original units it contains several third-party components — see
[`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) and [`../LICENSES/`](../LICENSES/) for
file-level attribution and license texts.

## Why `dep/` is bundled

- `MediaKit.Container.Codec`, `MediaKit.Container.Encode` and `MediaKit.Player` wrap Z.H264, Z.H265,
  Z.MP3, Z.AAC, Z.FLAC, Z.Opus and the Z.MiniAudio device/decoder bridges directly.
- Those units in turn depend on `Z.Core`, `Z.MemoryRaster`, `Z.Agg.*`, `Z.JLS.*`,
  `Z.MemoryRaster.JPEG.*`, `Z.MemoryRaster.WEBP.*` and the rest of the Z base/raster closure.
- The repository therefore uses a two-folder layout: **`src/` (MediaKit core, `MediaKit.*`) +
  `dep/` (Z closure, original `Z.*` names)**. A fresh clone builds without any external library path.

**FFmpeg is not in this repository**: FFmpeg is an independent library/tool and is only used as an
external interoperability reference in tests (for example checking outputs with ffprobe).

## File groups (444 files)

| Source group | Files | Contents |
|---|---:|---|
| Z base closure (`Z.*` root units) | 86 | 36 `.pas` (`Z.Core`, `Z.PascalStrings`, `Z.Status`, `Z.Json`, `Z.ZDB2`, `Z.MemoryStream`, `Z.Cipher` with 20+ `.inc`, `Z.Compress`, `Z.MD5`, ...) + includes + `Z.Define.inc` + `Z.MD5_32/64.obj` |
| Raster closure | 217 | `Z.MemoryRaster*` (PNG/JPEG/WEBP/Morphology `.inc`), `Z.Agg.*`, `Z.JLS.*`, `Z.DrawEngine`, 2 font `.RES` resources |
| MiniAudio port | 19 | 18 `Z.MiniAudio.*` units (Types/Device/DeviceIntf/MP3/AAC/Flac/Opus/PcmSource/RingBuffer/Convert/ChannelConverter/Utils and 6 platform backends) + `Z.MiniAudio.Mp3.Tables.inc` |
| Z-AAC | 10 | 9 `Z.AAC.*.pas` + `Z.AAC.Tables.inc` |
| Z-Flac | 8 | 8 `Z.FLAC.*.pas` |
| Z-Opus | 20 | 14 `Z.Opus.*.pas` + 6 `.inc` tables (18 of them are libopus 1.5.2 ports/derivatives) |
| Z-MP3 | 17 | 9 `Z.MP3.*.pas` + 3 `.inc` + `mp3_sse2_win64.obj` + `.s`/`.s.in` and build scripts |
| Z-H264 | 44 | 30 `Z.h264.*.pas` + `Z.h264.Platform.inc` + 6 Win64 COFF `.obj` + 7 `.s`/`.asm` |
| Z-H265 | 23 | 14 `Z.h265.*.pas` + 3 `.inc` + 3 Win64 COFF `.obj` + 3 `.s` |
| **Total** | **444** | 296 `.pas` + 120 `.inc` + 12 `.obj` + 6 `.s` + 5 `.asm` + 2 `.RES` + `.in`/`.ps1`/`.sh` |

> Only files actually needed by the compile closure are included: the full MiniAudio library has 36
> units, while only 18 are here (device, decoder bridges and backends used by the player). The full
> MiniAudio stack is available in the standalone MiniAudioPortPascal repository.

## Naming and include conventions

- Everything in `dep/` keeps its original `Z.*` names. The 14 units in `src/` were renamed from
  `Z.MediaKit.*` to `MediaKit.*` by PRP (with `uses` references updated).
- Every `dep/` unit includes the shared define file via the same-folder relative path
  `{$I Z.Define.inc}`; `src/` units use `{$I ..\dep\Z.Define.inc}`.
- Add both `src` and `dep` to the unit search path when compiling (pmmake uses
  `unitpath = '.', '..\src', '..\dep'`).

## Licensing and maintenance

- Copyright, license texts and modification statements for third-party components (FFmpeg HEVC
  derived parts, Fev/Z-H264, libopus, miniaudio, AGG, pascal_jls, CharLS, JsonDataObjects, mbed TLS,
  IJG, libwebp, FastMD5) live in `THIRD_PARTY_NOTICES.md` and `LICENSES/`; source files retain their
  attribution headers.
- `Z.AES.pas` / `Z.Int128.pas` are independent clean-room implementations (matching the Z-H265
  compliance remediation).
- `dep/` is a snapshot computed on 2026-12-20. When the mother tree changes, recompute the closure,
  re-export and re-audit this list.