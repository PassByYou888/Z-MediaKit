# dep — bundled Z dependency closure

`dep/` is not Z-MediaKit's own code. It is the complete dependency-closure snapshot (492 files)
required to compile `src/` and the demos: the Z base library, the raster library (with Agg / JPEG-LS /
JPEG / WEBP), the four audio codec libraries, the MiniAudio Pascal port, the H.264 / H.265 video codec
units, and the FFmpeg 9.0.2 dynamic binding, LCL OpenGL interface and Delphi FMX draw interfaces added
in this round. Besides original units it contains several third-party components — see
[`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) and [`../LICENSES/`](../LICENSES/) for
file-level attribution and license texts.

## Why `dep/` is bundled

- `MediaKit.Container.Codec`, `MediaKit.Container.Encode` and `MediaKit.Player` wrap Z.H264, Z.H265,
  Z.MP3, Z.AAC, Z.FLAC, Z.Opus and the Z.MiniAudio device/decoder bridges directly.
- Those units in turn depend on `Z.Core`, `Z.MemoryRaster`, `Z.Agg.*`, `Z.JLS.*`,
  `Z.MemoryRaster.JPEG.*`, `Z.MemoryRaster.WEBP.*` and the rest of the Z base/raster closure.
- The repository therefore uses a two-folder layout: **`src/` (MediaKit core, `MediaKit.*`) +
  `dep/` (Z closure, original `Z.*` names)**. A fresh clone builds without any external library path.

**FFmpeg is an optional external runtime**: this repository contains the FFmpeg 9.0.2 Pascal dynamic
binding source (`Z.FFMPEG.*.pas` / `.inc`, LGPL-2.1-or-later) but no FFmpeg binaries or native source.
At runtime `MediaKit.FFmpeg` calls `Load_ffmpeg(dir)` to open seven shared libraries; ten-platform
prebuilt packages are published at
[FFMPEG-9.0.2-ForPascal Releases](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal/releases).

## File groups (492 files)

- **Z base closure**: `Z.Core`, `Z.PascalStrings`, `Z.Status`, `Z.Json`, `Z.ZDB2`, `Z.MemoryStream`, `Z.Cipher`, `Z.Compress`, `Z.MD5`, includes, `Z.Define.inc`, `Z.MD5_32/64.obj`.
- **Raster and draw closure**: `Z.MemoryRaster*` (PNG/JPEG/WEBP/Morphology includes), `Z.Agg.*`, `Z.JLS.*`, `Z.DrawEngine`, font `.RES` resources.
- **LCL OpenGL interface**: `Z.DrawEngine.LCL.OpenGL.pas`, `ZDrawEngineLCLOpenGL.pas/.lpk` (`TDrawEngine_OpenGL`, uses the Lazarus `LazOpenGLContext` package).
- **Delphi FMX draw interfaces**: `Z.DrawEngine.FMX.pas`, `Z.DrawEngine.SlowFMX.pas`, `Z.DrawEngine.ControlBoxForFMX.pas`, `Z.DrawEngine.FMXCharacterMapBuilder.pas` and their dependencies (`Z.MediaCenter.pas`, `Z.ZDB*.pas`, `Z.ZDB2.FileEncoder.pas`).
- **FFmpeg 9.0.2 binding**: ten `Z.FFMPEG.*.pas` units (main binding, Reader, Writer, ExtractTool, GPU, Pusher, Player1/2/3, DataMarshal) and 14 `.inc` files (types, constants, structs, seven API groups, binder, loader, channel).
- **MiniAudio port**: 18 `Z.MiniAudio.*` units (device, decoder bridges, six platform backends) + `Z.MiniAudio.Mp3.Tables.inc`. The full 36-unit stack lives in MiniAudioPortPascal.
- **Z-AAC / Z-Flac / Z-Opus / Z-MP3**: compilation subsets of the four standalone audio codec libraries (including the libopus 1.5.2 port and MP3 SIMD sources).
- **Z-H264 / Z-H265**: video codec units, platform `.inc` files, Win64 COFF `.obj` files and SIMD assembly sources.
- **FFmpeg binding support closure**: `Z.HashHours.Templet.pas`, `Z.HashMinutes.Templet.pas`, `Z.IOThread.pas`, `Z.h264.pas`, `Z.h264.Y4M.pas`, `Z.ZDB2.Thread.pas`, `Z.ZDB2.Thread.Queue.pas`, `Z.Sound.Bass.API.pas`.

## Naming and include conventions

- Everything in `dep/` keeps its original `Z.*` names. The 15 units in `src/` were renamed from
  `Z.MediaKit.*` to `MediaKit.*` by PRP (with `uses` references updated).
- Every `dep/` unit includes the shared define file via the same-folder relative path
  `{$I Z.Define.inc}`; `src/` units use `{$I ..\dep\Z.Define.inc}`.
- Add both `src` and `dep` to the unit search path when compiling (pmmake uses
  `unitpath = '.', '..\src', '..\dep'`).
- The FMX interfaces were compiled with Delphi 13 `dcc64` against the official Z core source tree; `dep/` also carries FPC-oriented clean-room units (such as `Z.AES`), so a Delphi FMX project must put the official Z core and these interfaces on its search path.

## Licensing and maintenance

- Copyright, license texts and modification statements for third-party components (FFmpeg HEVC
  derived parts, Fev/Z-H264, libopus, miniaudio, AGG, pascal_jls, CharLS, JsonDataObjects, mbed TLS,
  IJG, libwebp, FastMD5, FFmpeg 9.0.2 Pascal binding) live in `THIRD_PARTY_NOTICES.md` and
  `LICENSES/`; source files retain their attribution headers.
- `Z.AES.pas` / `Z.Int128.pas` are independent clean-room implementations (matching the Z-H265
  compliance remediation).
- `dep/` is a snapshot computed on 2026-12-20. When the mother tree changes, recompute the closure,
  re-export and re-audit this list.