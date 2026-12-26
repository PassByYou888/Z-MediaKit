# Z-MediaKit

> **Z-series open-source navigation**: this project is part of the Z-series open-source ecosystem. Project entry [zpascal.net/capability/mediakit-streamlab.html](https://zpascal.net/capability/mediakit-streamlab.html) · Capability and download overview [zpascal.net](https://zpascal.net/) · Desktop workbench [Z-Studio](https://zpascal.net/zstudio.html) · GitHub [@PassByYou888](https://github.com/PassByYou888) · Feedback [Issues](https://github.com/PassByYou888/Z-MediaKit/issues)

> Chinese version: [README.md](README.md) | English version: [README_en.md](README_en.md)

> **Development philosophy: human-centered, AI-assisted.** All of Lao Zhang's projects follow this principle: without AI, people can still competently take over and continue the existing development. For example, you can take a repository's code and carry on development completely independently of AI, relying on the source code, documentation and standard engineering workflows; AI is a force that accelerates development, not a barrier to taking over a project.

**Z-MediaKit is a pure-Pascal (Delphi / Free Pascal) audio/video media container, playback and
streaming library.** It natively muxes and demuxes MP4 / MKV / FLAC, drives the bundled H.264/H.265
video codecs and MP3/AAC/FLAC/Opus audio codecs directly, supports RTSP/RTMP push and pull, and
ships an audio-master A/V-synchronised native player. The core container, playback and streaming
path needs no FFmpeg; the repository also ships an optional FFmpeg 9.0.2 Pascal adapter and
LCL OpenGL / Delphi FMX rendering interfaces.

- `src/` is the MediaKit core: 20 `MediaKit.*` units, including the optional `MediaKit.FFmpeg` adapter and five pure-Pascal GIF codec units.
- `dep/` is the Z dependency closure — every source file needed to build ships with the repository, including the FFmpeg 9.0.2 binding, LCL OpenGL interface and Delphi FMX draw interfaces.
- `demo/` contains 14 buildable Lazarus lab apps; 10 are fully self-contained, plus one OpenGL-render-to-FFmpeg lab.
- `source-data/` keeps the CodeBuilder config and PRP rename data for audit and replay.
- License: **GPL-3.0-or-later** (third-party attribution in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)).
- Chinese docs: [`README.md`](README.md) · AI summary: [`llms.txt`](llms.txt)

---

## 1. What this library does

- **Container muxing**: writes MP4 / MKV and native FLAC files, sets up audio/video tracks, appends samples and maintains codec-private data. Main units: `MediaKit.Container`, `MediaKit.Container.Base`, `MediaKit.Container.MP4`, `MediaKit.Container.MKV`, `MediaKit.Container.FLAC`.
- **Container demuxing**: reads MP4 / MKV / FLAC, detects the container format, indexes tracks and samples, and builds probe descriptions. Main units: `MediaKit.Container`, `MediaKit.Container.Types`.
- **Codec plumbing**: splits H.264 / H.265 Annex-B, parses SPS/PPS/VPS, builds AVCC/HEVCC/ADTS/OpusHead, converts between samples and bitstreams, and provides `TContainerEncoder` to encode rasters and PCM directly into a container. Main units: `MediaKit.Container.Codec`, `MediaKit.Container.Encode`.
- **Native player**: plays MP4/MKV, decodes video frames into `TMRaster`, sends audio through MiniAudio, and supports audio-master clock sync, seek, pause and volume. Main unit: `MediaKit.Player`.
- **Streaming**: provides frame source/sink abstractions, Base64/Hex/NAL helpers, an RTSP client (OPTIONS/DESCRIBE/SETUP/PLAY/PAUSE/TEARDOWN, RTP depacketiser, TCP interleaved) and an RTMP client (handshake, chunk, AMF, publish/play). Main units: `MediaKit.Stream`, `MediaKit.RTSP`, `MediaKit.RTMP`, `MediaKit.Net`.
- **Format centre**: maps extensions, MIME types, names and magic bytes into `TMediaFileFormat`, with codec-support queries. Main unit: `MediaKit.FormatCenter`.
- **GIF codec**: pure-Pascal GIF87a/GIF89a encoding and decoding covering the LZW code stream, global/local colour tables, exact-colour and median-cut 256-colour quantisation, Floyd-Steinberg dithering, transparency, interlacing, comments and NETSCAPE2.0 looping, delta-optimised animation (trimmed bounding boxes with unchanged pixels made transparent) and frame compositing, with pixels crossing the API as Z raster `TMRaster` instances. Main units: `MediaKit.GIF`, `MediaKit.GIF.Types`, `MediaKit.GIF.LZW`, `MediaKit.GIF.Decoder`, `MediaKit.GIF.Encoder`.
- **Optional FFmpeg 9.0.2 adapter**: `MediaKit.FFmpeg` provides `TMediaKitFFmpegEncoder` (`TMRaster` frames → FFmpeg H.264 → MediaKit MP4 mux), `TMediaKitFFmpegDecoder` (MP4 → `TMRaster` frames) and `MediaKitFFmpegLoad` dynamic-library loading and diagnostics. FFmpeg binaries are not committed; platform packages are provided as assets of this repository's [v1.0.0 Release](https://github.com/PassByYou888/Z-MediaKit/releases/tag/v1.0.0) and also from [FFMPEG-9.0.2-ForPascal Releases](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal/releases). Main unit: `MediaKit.FFmpeg`.
- **Rendering interfaces**: `dep/` includes the Lazarus/LCL OpenGL presenter (`Z.DrawEngine.LCL.OpenGL`, `ZDrawEngineLCLOpenGL`) and Delphi FMX draw interfaces (`Z.DrawEngine.FMX`, `SlowFMX`, `ControlBoxForFMX`, `FMXCharacterMapBuilder`) to feed custom-drawn scenes and captures into the encoding pipeline.

The audio/video codecs themselves are independent libraries by the same author, bundled in `dep/`
(`Z.MP3.*`, `Z.AAC.*`, `Z.FLAC.*`, `Z.Opus.*`, `Z.h264.*`, `Z.h265.*`, `Z.MiniAudio.*`) and wrapped
by `MediaKit.Container.Codec`; the GIF codec lives directly in `src/MediaKit.GIF.*` (depending on the
Z raster library in `dep/`, with no external library). FFmpeg 9.0.2 is an **optional external runtime**: the `Z.FFMPEG.*`
binding source lives in `dep/`, and the application loads seven shared libraries at run time from a
`prebuilt/<platform>` folder; nothing is linked statically and no DLL is shipped in this repository.

---

## 2. Repository layout

- `src/`: MediaKit core, 20 `MediaKit.*` units. `MediaKit.Container*.pas` covers container I/O, shared types, codec plumbing and encoding helpers; `MediaKit.GIF*.pas` is the built-in pure-Pascal GIF codec; `MediaKit.FormatCenter.pas` is the format centre; `MediaKit.Net.pas` provides native sockets and polling; `MediaKit.Stream.pas` provides frame sources/sinks and stream helpers; `MediaKit.RTSP.pas` and `MediaKit.RTMP.pas` are the two protocol clients; `MediaKit.Player.pas` is the native A/V-synchronised player; `MediaKit.FFmpeg.pas` is the FFmpeg 9.0.2 adapter.
- `dep/`: Z dependency closure, keeping the original `Z.*` names. It contains the Z base library (`Z.Core`, `Z.MemoryStream`, `Z.Json`, ...), raster library (`Z.MemoryRaster`, `Z.Agg.*`, `Z.JLS.*`, ...), audio codecs (`Z.MP3.*`, `Z.AAC.*`, `Z.FLAC.*`, `Z.Opus.*`) plus `Z.MiniAudio.*`, video codecs (`Z.h264.*`, `Z.h265.*` with Win64 SIMD `.obj` files), the FFmpeg 9.0.2 dynamic binding (`Z.FFMPEG.*.pas` / `.inc`), and LCL OpenGL / Delphi FMX draw interfaces. See [`dep/README.md`](dep/README.md) for file-level details.
- `demo/`: 14 Lazarus/FPC lab apps, the shared build script `pmmake.pms`, shared UI/media helpers in `_common/`, and 14 screenshots under `screenshots/`.
- `source-data/`: CodeBuilder configuration and PRP rename data for audit and replay.
- `LICENSES/`: full third-party licence texts; `THIRD_PARTY_NOTICES.md`: file-level attribution; `LICENSE`: GPL-3.0-or-later.
- Root documents: `README.md`, `README_en.md`, `llms.txt`.

---

## 3. Quick start

Add `src` and `dep` to the unit search path — a fresh clone contains every dependency:

```powershell
# Free Pascal example
fpc -Mdelphi -Fu src -Fu dep -FE out your_program.dpr
```

Delphi: add `src;dep` to Search path. FPC/Lazarus: add `src;dep` to Other unit files (`pmmake.pms`
already configures relative paths, including `_common` for demo projects).

### 3.1 Probe a media file

```pascal
uses
  MediaKit.Container, MediaKit.Container.Types;

var
  R: TContainerReader;
begin
  R := TContainerReader.Create;
  try
    if R.OpenFile('movie.mp4') then
      WriteLn(ContainerDescribeFile('movie.mp4'))
    else
      WriteLn('open failed: ', R.LastError);
  finally
    R.Free;
  end;
end;
```

### 3.2 Mux raw streams into MP4 / MKV

```pascal
var
  Err: string;
begin
  // H.264 Annex-B + MP3 elementary streams into MP4 (or cfMKV + ckH265)
  if not ContainerMuxRawFilesEx(cfMP4, 'in.h264', 'in.mp3', 'out.mp4',
    25, 1, ckMP3, Err) then
    WriteLn('mux failed: ', Err);
end;
```

For sample-by-sample writing use `TContainerWriter`: `SetVideoTrack(ckH264, W, H, FPSNum, FPSDen,
CodecPrivate)` → `SetAudioTrackMP3(44100, 2, 128)` → `AddVideoFrame` / `AddAudioFrame` → `Finish`.

### 3.3 Player and streaming

- Player: `TContainerPlayer.OpenFile` → `Play` / `Pause` / `Seek` / `SetVolume` → `Stop`; video
  frames come from `CurrentFrame` as `TMRaster`, audio goes through `Z.MiniAudio.Device`.
- Streaming: `MediaKit.RTSP.TRTSPClient` and `MediaKit.RTMP.TRTmpClient` expose `Pull` / `Push`;
  frame sources and sinks come from `MediaKit.Stream` (`TContainerFileSource`,
  `TContainerStreamSink`). See `demo/_181_MediaKit_StreamLab` for a full working example.

---

## 4. Build and the thirteen demos

```powershell
pmmake demo\pmmake.pms --dry-run
pmmake demo\pmmake.pms --build --mode=Release
```

Any single lab can also be built with `lazbuild`, for example:

```powershell
lazbuild demo\_187_MediaKit_AudioCodecMatrixLab\_187_MediaKit_AudioCodecMatrixLab.lpi
```

All 14 apps are Lazarus/FPC projects (`_191` also uses the `LazOpenGLContext` package) that only depend on `src`, `dep` and `demo/_common`. Every
screen uses at least 12 pt body text and prints its PURPOSE and CLICK PATH at the top. Each demo
supports an unattended `-smoke` self-test, writes `*_run.log` and `*_screen.png` next to its
executable.

### 4.1 Core labs (3 demos, external fixtures required)

- **`_179_MediaKit_EncodeLab`**: muxes H.264/H.265 + MP3 elementary streams into playable MP4 / MKV files and probes them. Click path: pick inputs next to the exe → `Encode MP4 (H.264 + MP3)` / `Encode MKV (H.265 + MP3)` / `Encode Both` → `Probe Outputs`. `-smoke`: pass=4 fail=0. Expected inputs `*_h264.h264`, `*_h265.h265`, `*_mp3.mp3` next to the exe; not committed.
- **`_180_MediaKit_MoviePlayer`**: pure-Pascal MP4/MKV playback covering H.264/H.265 and the four audio codecs MP3/AAC/FLAC/Opus, MiniAudio output and audio-master A/V sync. Click path: choose a movie in `Movie` → `Open` → `Play` → drag `Seek` / `Volume` → `Stop`. `-smoke`: pass=32 fail=0. Test movies sit next to the exe; not committed.
- **`_181_MediaKit_StreamLab`**: pure-Pascal RTSP / RTMP push and pull self-test. Click path: pick `Protocol` and `Mode` → pick a bundled `File` → set `Port` (or `URL`) → `Start`; `Stop` ends a held Serve. `-smoke`: pass=4 fail=0. Creates its four startup clips next to the exe on start.

### 4.2 Container and stream labs (10 demos, fully self-contained)

These ten apps share a window shell (`MediaKitDemoBase.pas`) and a synthetic media generator
(`MediaKitDemoMedia.pas`) under `demo/_common/`. At runtime they encode the required clips from a
sine tone and a moving colour pattern, so a fresh clone builds and runs them without any external
assets.

- **`_182_MediaKit_FormatAtlas`**: browses all 12 FormatCenter profiles and checks extension/MIME lookup, 8 magic-header detections and the codec capability matrix. Click path: `Run All Checks` (or `Detect Magic Headers`). `-smoke`: pass=9 fail=0.
- **`_183_MediaKit_NalToolkitLab`**: verifies MediaKit.Stream Base64/Hex round trips, 4-byte length-prefixed NAL pack/split, H.264/H.265 NAL classification and parameter-set extraction. Click path: `Run All Checks` (or `Base64 / Hex Only`). `-smoke`: pass=21 fail=0.
- **`_184_MediaKit_ContainerAnatomyLab`**: encodes an H.264 + MP3 MP4 in-process, then uses `TContainerReader` to print track metadata, sample counts, keyframe flags and re-read the first sample payload. Click path: `Run All Checks`. `-smoke`: pass=15 fail=0.
- **`_185_MediaKit_DemuxRoundtripLab`**: demuxes a synthetic MP4 to raw H.264/MP3, checks Annex-B start codes and SPS/PPS, then remuxes into MKV and reopens it. Click path: `Run All Checks`. `-smoke`: pass=14 fail=0.
- **`_186_MediaKit_StreamPipelineLab`**: pumps an MKV (H.265 + AAC) sample by sample through `TContainerFileSource → TStreamSample → TContainerStreamSink` into an MP4, verifying sample counts and rewind. Click path: `Run All Checks`. `-smoke`: pass=19 fail=0.
- **`_187_MediaKit_AudioCodecMatrixLab`**: encodes the same synthetic tone as MP3 (MP4), AAC (MKV), FLAC (native `.flac`) and Opus (MKV), then probes and re-reads every output. Click path: `Run All Checks`. `-smoke`: pass=20 fail=0.
- **`_188_MediaKit_RawMuxLab`**: demuxes first, then rebuilds MP4 and MKV with `ContainerMuxRawFilesEx` (explicit `ckMP3`) and `ContainerMuxRawFiles` (auto-detect). Click path: `Run All Checks`. `-smoke`: pass=15 fail=0.
- **`_189_MediaKit_BitstreamStatsLab`**: encodes an H.264 + AAC MP4, splits every frame into NALs and reports min/max/average frame sizes, IDR/slice counts and the NAL-length field in avcC. Click path: `Run All Checks`. `-smoke`: pass=13 fail=0.
- **`_190_MediaKit_QualityLadderLab`**: encodes one 128x96 H.264 + MP3 clip at QParam 22 / 30 / 38 and compares file sizes, checking that higher QP is smaller. Click path: `Run All Checks`. `-smoke`: pass=9 fail=0.
- **`_192_MediaKit_GIFLab`**: writes a built-in synthetic 6-frame clip as an animated GIF89a and a still GIF through the `MediaKit.GIF` facade, decodes every frame back for a pixel-exact comparison, and verifies FormatCenter/Container.Types registration (`mffGIF` / `ckGIF`), extension and MIME lookup and capability queries; the right pane previews decoded frame 0. Click path: `Run All Checks` (or `-smoke`). `-smoke`: pass=23 fail=0.

### 4.3 OpenGL render + FFmpeg 9.0.2 lab (1 demo)

- **`_191_MediaKit_OpenGLRenderLab`**: proves the render → encode → mux → decode chain: a procedural gradient + moving-bar scene is presented in a `TDrawEngine_OpenGL` LCL control, captured from the GL framebuffer with `CaptureToRaster`, encoded as 15 frames by FFmpeg 9.0.2 `libx264` through `TMediaKitFFmpegEncoder`, muxed to MP4 by MediaKit, probed by `TContainerReader`, then decoded back to 15 `TMRaster` frames by `TMediaKitFFmpegDecoder`. The right pane is a live OpenGL preview; the run writes `*_gl_ffmpeg.mp4` and `*_gl_frame0.png` next to the executable. Click path: `Run All Checks` (or `-smoke`). `-smoke`: pass=17 fail=0 (needs the FFmpeg 9.0.2 shared libraries; lookup order is in `MediaKit.FFmpeg.pas`, or set `MEDIAKIT_FFMPEG_DIR` / place `prebuilt/win64` in an `ffmpeg` folder near the exe).

See [`demo/README.md`](demo/README.md) for build details, folder map and per-demo screenshots.

### 4.4 GIF merge verification (2026-12-27, FPC 3.2.2 Win64 / Release)

- `src/` gains five pure-Pascal GIF units (`MediaKit.GIF.Types/LZW/Decoder/Encoder` plus the `MediaKit.GIF` facade, 2,640 code lines); `FormatCenter` gains `mffGIF` (the 12th media profile) and `Container.Types` gains `ckGIF` (`V_GIF`, `GIF ` FourCC, video codec set).
- `_192_MediaKit_GIFLab` builds and passes `-smoke`: pass=23 fail=0 (animated and still GIF output, pixel-exact round trip, `mffGIF`/`ckGIF` detection and queries; writes `_192_anim.gif` 2,140 B and `_192_still.gif` 788 B).
- The same units in the standalone Z-GIF project passed Win FPC 41/41, Linux FPC 3.2.2 29 PASS / 0 FAIL and Delphi 37 dcc64 + dcc32 (pass=3 fail=0).

### 4.5 Verification summary (2026-12-20, FPC 3.2.2 Win64 / Release)

- All 13 labs compile: 13/13 successful (2026-12-20 baseline; 14/14 after the GIF merge, see 4.4).
- All `-smoke` runs pass: the 3 core labs report 4/0, 32/0 and 4/0; the 9 self-contained labs report 135 passed and 0 failed in total; `_191_MediaKit_OpenGLRenderLab` reports 17/0 (FFmpeg `9.0.2-full_build-www.gyan.dev`, 15 GL frames captured, MediaKit probes 1 H.264 track with 15 samples, FFmpeg decodes 15 frames back).
- The 9 new self-contained labs were run from an empty local folder: each generated its own media, log and window screenshot without any asset outside the repository.
- Fixed `MediaKit.FormatCenter` extension-lookup priority: `.mp4` now resolves to the canonical `mffMP4` profile instead of being claimed by the `mffM4A` alias; `.m4a` still resolves to `mffM4A`.
- The `MediaKit.FFmpeg` adapter also passed an independent real-DLL smoke test: `libx264` encoded 15 frames at 160x120@15fps, MediaKit muxed them into MP4, and FFmpeg decoded 15 frames back.
- The LCL OpenGL and Delphi FMX draw interfaces live in `dep/`; the four FMX interface units compile with Delphi 13 Win64 (`dcc64`) against the official Z core source tree (436,005 lines, 0 errors).

---

## 5. Status, verification and known limits

**Verified (2026-12-20, FPC 3.2.2 Win64, Release)**

- CodeBuilder export: `rules used 11, files selected 467, files copied 192, files excluded 3,
  files patched 274, directives bad 0, errors 0, RESULT: SUCCESS`;
- After the PRP rename `Z.MediaKit.*` → `MediaKit.*` the rebuild passed; the suite was then extended to 13 labs and all builds and smoke runs passed;
- After the licence remediation (clean AES/Int128, attribution headers, GPL licence files) the full build and smoke runs passed again;
- No `Z.MediaKit` / `Z.MediaKit.*` references remain under `src/` or `demo/`;
- All 9 self-contained labs pass; `_187` covers the four audio codec paths across MP4/MKV/native FLAC, while `_182` covers every FormatCenter profile and detection rule;
- The FFmpeg 9.0.2 dynamic binding (`Z.FFMPEG.*`) and `MediaKit.FFmpeg` adapter are integrated and tested; `_191` closes the OpenGL → GL capture → FFmpeg encode → MediaKit MP4 → FFmpeg decode loop (17/0); the four FMX draw interface units compile with Delphi 13;
- GIF codec (2026-12-27): five pure-Pascal `src/MediaKit.GIF.*` units merged, `mffGIF` / `ckGIF` added to FormatCenter and Container.Types, `_192_MediaKit_GIFLab` builds and reports 23/0; the standalone Z-GIF project passed Win/Linux FPC and Delphi dcc64+dcc32 tests.

**Limits and not covered**

- `.lpi` labs are FPC/Lazarus projects and were not rebuilt with Delphi; the four FMX draw interface units compile with Delphi 13 Win64 (`dcc64`) against the official Z core source tree, but `dep/` also carries FPC-oriented clean-room units (such as `Z.AES`), so a Delphi FMX project must put the official Z core and these interfaces on its search path;
- `MediaKit.FFmpeg` and `_191_MediaKit_OpenGLRenderLab` are verified only on FPC 3.2.2 Win64 with the FFmpeg 9.0.2 win64 full build; OpenGL preview runs on a software rasteriser (GDI Generic) here, with no GPU acceleration claim; other platform prebuilt packages are structurally verified only;
- `dep/` carries the 18 of 36 MiniAudio units needed by the closure (player subset); the full stack lives in the MiniAudioPortPascal repository;
- The player pre-decodes the video track into a frame list before clock-paced presentation, aimed at ordinary local movies and demo fixtures;
- RTSP/RTMP are client implementations (pull + push); there is no server/listener mode (the Serve button in the demo is a self-test stub);
- Containers cover MP4 / MKV / FLAC (no TS/WebM/MOV); H.265 encoding is an intra-IRAP subset and does not aim for x265 parity;
- Only Windows x64 was actually compiled; Linux/macOS MiniAudio backends ship in `dep/` but are not exercised by CI;
- The 3 core labs still read fixtures next to the exe by design; use the 10 self-contained labs for zero-asset demos.

---

## 6. Licensing and legal risk self-check

**Algorithms and copyright**

- [x] `src/`, `demo/`, `source-data/` and docs are original work under **GPL-3.0-or-later**;
- [!] `dep/Z.AES.pas` is an independent clean-room implementation; `dep/Z.Int128.pas` still retains the historical note "Based on https://github.com/eStreamSoftware/delphi-int128" and has not yet been replaced with a clean-room version — treat this as a residual attribution risk (differs from Z-H265; see `THIRD_PARTY_NOTICES.md`);
- [x] Third-party derivatives are listed file by file: FFmpeg HEVC derived parts
      (LGPL-2.1-or-later), Fev/Z-H264 (GPL-3.0-or-later), libopus 1.5.2 port (BSD-3-Clause),
      miniaudio port (upstream Unlicense/MIT-0), AGG 2.4, pascal_jls (MIT), CharLS (BSD-3-Clause),
      JsonDataObjects (MIT), mbed TLS Blowfish (Apache-2.0), IJG, libwebp (BSD-3-Clause), FastMD5
      (MPL-2.0 or LGPL-3.0-or-later) — see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md);
- [x] License texts are in [`LICENSES/`](LICENSES/); all of the above are compatible with
      GPL-3.0-or-later;
- [ ] **Not fully verified**: the original font licence of the embedded bitmap font resources
      (`MemoryRaster_DefaultFont.RES` etc.) is not on record, and the Serpent reference
      implementation in `Z.Cipher.imp_TSerpent.inc` has no separate licence statement. Resolve or
      replace before a commercial release (see THIRD_PARTY_NOTICES.md section 2).

**Patents**

- H.264/AVC, H.265/HEVC, AAC and MP3 may involve independent patent pools/owners (Access Advance,
  Via LA, etc.); the GPL covers copyright only and grants **no patent licence**; the author provides
  no FTO or patent warranty for commercial distribution;
- FLAC and Opus are designed as royalty-free open standards, but patents are territorial and
  time-limited and no absolute guarantee is given.

**External dependencies**

- [x] The source tree contains no FFmpeg binary or native source and no x265 source; `dep/Z.FFMPEG.*` is a Pascal dynamic binding of the FFmpeg 9.0.2 public C ABI (LGPL-2.1-or-later), and runtime shared libraries are available from
      [this repository's Releases](https://github.com/PassByYou888/Z-MediaKit/releases/tag/v1.0.0) or [FFMPEG-9.0.2-ForPascal Releases](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal/releases); the FFmpeg prebuilt binaries are GPL v3 and are not distributed in the source tree;
- [x] No third-party code beyond the components listed under `dep/`; absolute machine paths kept in
      `source-data/` are audit metadata only and contain no credentials.

---

## Related projects: the Z audio/video technology family

The Z audio/video family consists of **audio/video application frameworks**, **basic video support libraries** and **basic audio support libraries**. The repositories have **no mandatory code dependency** on each other and each can be used standalone, yet they belong to one technical whole: the upper-layer application frameworks gather the codec libraries into a complete pure-Pascal media stack.

- **Audio/video application frameworks (upper layer, gathering the codec libraries)**
  - **[Z-MediaKit](https://github.com/PassByYou888/Z-MediaKit)** — pure-Pascal audio/video container, playback and streaming framework: natively muxes and demuxes MP4 / MKV / FLAC, drives the H.264 / H.265 video codecs and the MP3 / AAC / FLAC / Opus audio codecs (shipped in its `dep/` under their original `Z.*` names), and provides RTSP/RTMP push and pull plus an audio-master A/V-synchronised native player.
  - **[MiniAudioPortPascal](https://github.com/PassByYou888/MiniAudioPortPascal)** — application-level Pascal audio framework: gathers the four basic audio codec libraries (as `MA.MP3.*` / `MA.AAC.*` / `MA.FLAC.*` / `MA.Opus.*`) with the MiniAudio engine, playback/capture, mixing and spatial audio into one unified `MA.*` audio stack.
- **Basic video support libraries (video codecs, standalone repositories)**
  - **[Z-H264](https://github.com/PassByYou888/Z-H264)** — pure-Pascal H.264 Baseline codec library: Annex-B stream Reader/Writer facade, slice-parallel multithreaded encoder, multithreaded decoder, Win64 x64 SIMD, GPL-3.0-or-later.
  - **[Z-H265](https://github.com/PassByYou888/Z-H265)** — pure-Pascal H.265/HEVC intra-IRAP codec library: Annex-B stream Reader/Writer facade, 16x16-CTB intra encoder and decoder, slice-parallel multithreading and frame-batch decoding, Win64 x64 SIMD, GPL-3.0-or-later.
  - **[Z-GIF](https://github.com/PassByYou888/Z-GIF)** — pure-Pascal GIF87a/GIF89a codec library: full LZW, palette quantisation and dithering, transparency and interlacing, delta-optimised animation encoding, frame compositing, `TMRaster` facade, three LCL labs, GPL-3.0-or-later.
- **Basic audio support libraries (audio codecs, mutually independent)**
  - **[Z-MP3](https://github.com/PassByYou888/Z-MP3)** — standalone pure-Pascal MP3 codec library (MPEG-1 Layer III encoder + decoder with WAV / ID3 / Xing-LAME support).
  - **[Z-AAC](https://github.com/PassByYou888/Z-AAC)** — standalone pure-Pascal AAC-LC codec library (ADTS / M4A / WAV I/O).
  - **[Z-Flac](https://github.com/PassByYou888/Z-Flac)** — standalone pure-Pascal native FLAC codec library.
  - **[Z-Opus](https://github.com/PassByYou888/Z-Opus)** — standalone pure-Pascal Opus (CELT-only) and Ogg Opus codec library.
- **Build tool**: **[Z-PasMake / pmmake](https://github.com/PassByYou888/Z-PasMake)** — generates and builds the demo projects of these repositories.
- **Optional external runtime**: **[FFMPEG-9.0.2-ForPascal](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal)** — Pascal dynamic binding, documentation and ten-platform prebuilt shared libraries (Releases). Z-MediaKit ships the binding in `dep/` and connects it to rendering output through `MediaKit.FFmpeg`, without changing the independence of the pure-Pascal stack.

**Where this repository fits**: this repository (Z-MediaKit) is the **application framework** on the audio/video side. It gathers the **basic video support libraries** [Z-H264](https://github.com/PassByYou888/Z-H264) (`Z.h264.*`), [Z-H265](https://github.com/PassByYou888/Z-H265) (`Z.h265.*`) and [Z-GIF](https://github.com/PassByYou888/Z-GIF) (`MediaKit.GIF.*` built into `src/`) and the **basic audio support libraries** [Z-MP3](https://github.com/PassByYou888/Z-MP3) (`Z.MP3.*`), [Z-AAC](https://github.com/PassByYou888/Z-AAC) (`Z.AAC.*`), [Z-Flac](https://github.com/PassByYou888/Z-Flac) (`Z.FLAC.*`) and [Z-Opus](https://github.com/PassByYou888/Z-Opus) (`Z.Opus.*`), together with the MiniAudio playback subset (for the full audio application framework see [MiniAudioPortPascal](https://github.com/PassByYou888/MiniAudioPortPascal)), inside its `dep/`, then adds its own MP4 / MKV / FLAC containers, native player and RTSP/RTMP streaming to form a complete pure-Pascal audio/video stack. Each upstream library remains a standalone repository; this repository does not remove their independence.

---

## Technology Systems

Classified by source files:

- FFmpeg & Media Playback (S15)
- H.264 Video Codec (S13)
- H.265 / HEVC Video Codec (S14)
- Audio Codec & Speech (S16)
- Rendering & Graphics (S09)
- Core Library (S01)

---

## Code Statistics

- Code lines (non-empty, non-comment): 350,059
- Physical lines: 439,826
- Code files: 518
- Language breakdown: Pascal 348,659 (99.6%); ASM 1,166 (0.3%); Shell/Bat/PS 234 (0.1%)
- Counting rules: code lines are non-empty, non-comment lines; binaries and form/project descriptor files are excluded.

---

## Hypothetical AI Regeneration Cost Estimate

> Note: This repository was not necessarily written entirely by AI; much of the code may be human-written. The figures below are only a hypothetical budget for regenerating the entire codebase with AI from scratch, not actual expenses. Based on December 2026 API list prices (1 USD ≈ 7.1 CNY), assuming daytime work (no DeepSeek off-peak discount) and, based on statistical estimates, an average of 3 or more failed attempts per project; here we conservatively assume 3 failures (1 success + 3 failed retries = 4 attempts in total), with 5x source tokens for input and 2x for output per attempt, excluding caching and Batch discounts.
>
> No project is conjured out of thin air: every project is built through repeated failures, setbacks, and retries, which is the normal way an AI agent develops software. Before agents and the AI era became mainstream, the author also frequently overturned his own designs and architectures; each overturn was a step forward, and each overturn meant starting over from scratch. Traces of this evolution can be seen in projects such as ZServer4D and in the path from ZNet to ZNetV2.

- Source size: about 4,248,332 tokens (estimated at 3.34 characters/token)
- Estimated token consumption: about 84,966,640 input tokens, about 33,986,656 output tokens
- DeepSeek (deepseek-v4-pro daytime): about ¥1,682 ($237)
- Claude (Claude Sonnet 5.5/5.6): about ¥3,619 ($510)
- GPT (GPT-6.2 Sol): about ¥3,619 ($510)

---

## 7. Screenshots: all 14 labs, captured live

Every screenshot below was produced by the matching demo's `-smoke` run. Originals are PNG; q50 JPEG
versions are stored in the repository.

### `_179_MediaKit_EncodeLab`: MP4/MKV mux + probe (pass=4 fail=0)

![EncodeLab](demo/screenshots/_179_MediaKit_EncodeLab.jpg)

### `_180_MediaKit_MoviePlayer`: native A/V-synchronised player (pass=32 fail=0)

![MoviePlayer](demo/screenshots/_180_MediaKit_MoviePlayer.jpg)

### `_181_MediaKit_StreamLab`: RTSP/RTMP push-pull (pass=4 fail=0)

![StreamLab](demo/screenshots/_181_MediaKit_StreamLab.jpg)

### `_182_MediaKit_FormatAtlas`: format centre and magic detection (pass=9 fail=0)

![FormatAtlas](demo/screenshots/_182_MediaKit_FormatAtlas.jpg)

### `_183_MediaKit_NalToolkitLab`: NAL and byte helpers (pass=21 fail=0)

![NalToolkitLab](demo/screenshots/_183_MediaKit_NalToolkitLab.jpg)

### `_184_MediaKit_ContainerAnatomyLab`: tracks and samples anatomy (pass=15 fail=0)

![ContainerAnatomyLab](demo/screenshots/_184_MediaKit_ContainerAnatomyLab.jpg)

### `_185_MediaKit_DemuxRoundtripLab`: demux and remux round trip (pass=14 fail=0)

![DemuxRoundtripLab](demo/screenshots/_185_MediaKit_DemuxRoundtripLab.jpg)

### `_186_MediaKit_StreamPipelineLab`: source-to-sink stream pump (pass=19 fail=0)

![StreamPipelineLab](demo/screenshots/_186_MediaKit_StreamPipelineLab.jpg)

### `_187_MediaKit_AudioCodecMatrixLab`: four-codec audio matrix (pass=20 fail=0)

![AudioCodecMatrixLab](demo/screenshots/_187_MediaKit_AudioCodecMatrixLab.jpg)

### `_188_MediaKit_RawMuxLab`: two raw-mux entry points (pass=15 fail=0)

![RawMuxLab](demo/screenshots/_188_MediaKit_RawMuxLab.jpg)

### `_189_MediaKit_BitstreamStatsLab`: bitstream and NAL statistics (pass=13 fail=0)

![BitstreamStatsLab](demo/screenshots/_189_MediaKit_BitstreamStatsLab.jpg)

### `_190_MediaKit_QualityLadderLab`: QParam quality ladder (pass=9 fail=0)

![QualityLadderLab](demo/screenshots/_190_MediaKit_QualityLadderLab.jpg)

### `_191_MediaKit_OpenGLRenderLab`: OpenGL render → FFmpeg encode → MediaKit MP4 (pass=17 fail=0)

![OpenGLRenderLab](demo/screenshots/_191_MediaKit_OpenGLRenderLab.jpg)

### `_192_MediaKit_GIFLab`: pure-Pascal GIF encode/decode and format-centre integration (pass=23 fail=0)

![GIFLab](demo/screenshots/_192_MediaKit_GIFLab.jpg)

---

## 8. Author and links

- Author: Lao Zhang (PassByYou888), 2026
- Sibling repositories (the Z audio/video technology family): [Z-GIF](https://github.com/PassByYou888/Z-GIF), [Z-H264](https://github.com/PassByYou888/Z-H264), [Z-H265](https://github.com/PassByYou888/Z-H265), [Z-MP3](https://github.com/PassByYou888/Z-MP3), [Z-AAC](https://github.com/PassByYou888/Z-AAC), [Z-Flac](https://github.com/PassByYou888/Z-Flac), [Z-Opus](https://github.com/PassByYou888/Z-Opus), [MiniAudioPortPascal](https://github.com/PassByYou888/MiniAudioPortPascal), [FFMPEG-9.0.2-ForPascal](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal)
- Licensing: [`LICENSE`](LICENSE) · [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) · [`LICENSES/`](LICENSES/)

<!-- ZMODELS:START -->
## Available Models (ModelScope PassByYou888)

The local models used by this project are hosted by [PassByYou888](https://www.modelscope.cn/organization/PassByYou888) on ModelScope (4 applicable models). See [MODELS.md](MODELS.md) for each model's role in this project, upstream origin, license and download command. Web archive: [zpascal.net/models.html](https://zpascal.net/models.html).

Applicable models: `frcrn-ans-cirm-16k`, `zipformer-audio-tagging`, `speech-eres2netv2-sv-zh-cn-16k`, `speech-campplus-speaker-diarization-common`
<!-- ZMODELS:END -->
