# demo — fourteen MediaKit lab applications (Lazarus / Free Pascal)

All fourteen demos depend only on `..\src`, `..\dep` and `demo\_common` from this repository — no
third-party packages need to be installed. `_179`–`_181` are the three original core labs (they read
fixtures next to the executable); `_182`–`_190` and `_192` are ten self-contained labs whose media is
generated at runtime by `_common\MediaKitDemoMedia.pas` or by the lab itself; `_191` is the OpenGL render → FFmpeg 9.0.2
encode → MediaKit mux → FFmpeg decode lab (needs the FFmpeg shared libraries).

Every screen uses at least 12 pt body text and shows **PURPOSE** and **CLICK PATH** at the top.

## Build

```powershell
# run from the repository root (pmmake is an external tool resolved from PATH)
pmmake demo\pmmake.pms --dry-run
pmmake demo\pmmake.pms --build --mode=Release
```

`pmmake.pms` discovers the fourteen `.lpr` files: it generates a missing `.lpi` or corrects an existing
one, then builds with `lazbuild`. Outputs go to `demo\Binary\` and compiler intermediates to
`demo\Temp\dcu\` (both are gitignored). A single lab can also be built directly with `lazbuild`
using its `.lpi`.

The repository commits sources, forms, `.lpi` files and the pmmake script. Delphi users can create a
`.dpr` project in each demo folder and add `..\..\src`, `..\..\dep` and `..\_common` to the search path.

## Folder map

- `pmmake.pms`: shared build script for all fourteen demos.
- `_common/`: shared window shell `MediaKitDemoBase.pas` (layout, logging, live/final log, screenshot and smoke counters) and synthetic media generator `MediaKitDemoMedia.pas` (sine tone + moving colour pattern encoded into MP4/MKV/FLAC).
- `_179_MediaKit_EncodeLab/`: encode lab (`.lpr/.lpi/.lfm/.pas`).
- `_180_MediaKit_MoviePlayer/`: native player (`.lpr/.lpi/.lfm/.pas`).
- `_181_MediaKit_StreamLab/`: streaming lab (`.lpr/.lpi/.lfm/.pas`).
- `_182_MediaKit_FormatAtlas/` through `_190_MediaKit_QualityLadderLab/`: nine self-contained labs (`.lpr/.lpi/.pas`; their UI is created in code by the shared shell).
- `_191_MediaKit_OpenGLRenderLab/`: OpenGL render → FFmpeg encode lab (`.lpr/.lpi/_Form.pas`, also needs the Lazarus `LazOpenGLContext` package; live OpenGL preview on the right, writes `*_gl_ffmpeg.mp4` and `*_gl_frame0.png`).
- `_192_MediaKit_GIFLab/`: pure-Pascal GIF codec lab (`.lpr/.lpi/_Form.pas` on the shared `MediaKitDemoBase` shell; previews decoded frame 0 on the right, writes `*_192_anim.gif` and `*_192_still.gif`).
- `screenshots/`: fourteen q50 JPEG window screenshots, each produced by the matching demo's `-smoke` run from its PNG original.
- Every demo writes `*_run.log` and `*_screen.png` next to the exe; `-smoke` runs the unattended self-test.

## The three core labs

- **`_179_MediaKit_EncodeLab`**
  - Purpose: mux native H.264/H.265 + MP3 streams into playable MP4 / MKV files.
  - Click path: pick inputs in the exe folder → `Encode MP4 (H.264 + MP3)` / `Encode MKV (H.265 + MP3)` / `Encode Both` → `Probe Outputs`.
  - Smoke: pass=4 fail=0 (2026-12-20, FPC 3.2.2 Win64 / Release).
  - Fixtures: expects `*_h264.h264`, `*_h265.h265`, `*_mp3.mp3` next to the exe (produced by the library API; not committed).
- **`_180_MediaKit_MoviePlayer`**
  - Purpose: pure-Pascal MP4/MKV playback (H.264/H.265 + MP3/AAC/FLAC/Opus, MiniAudio output, audio-master A/V sync).
  - Click path: choose a movie in `Movie` → `Open` → `Play` → drag `Seek` / `Volume` → `Stop`.
  - Smoke: pass=32 fail=0.
  - Fixtures: expects test MP4/MKV movies next to the exe (not committed).
- **`_181_MediaKit_StreamLab`**
  - Purpose: pure-Pascal RTSP / RTMP push and pull for H.264/H.265/AAC/MP3/FLAC/Opus.
  - Click path: pick `Protocol` and `Mode` → pick a bundled `File` → set `Port` (or `URL`) → `Start`; `Stop` ends a held Serve.
  - Smoke: pass=4 fail=0; creates four startup clips next to the exe on start.

## The ten self-contained labs

- **`_182_MediaKit_FormatAtlas`**
  - Purpose: browse all 12 FormatCenter profiles and verify extension/MIME lookup, 8 magic-header detections and the codec capability matrix.
  - Click path: `Run All Checks` (or `Detect Magic Headers`).
  - Smoke: pass=9 fail=0.
- **`_183_MediaKit_NalToolkitLab`**
  - Purpose: verify MediaKit.Stream Base64/Hex round trips, 4-byte length-prefixed NAL pack/split, H.264/H.265 NAL classification and parameter-set extraction.
  - Click path: `Run All Checks` (or `Base64 / Hex Only`).
  - Smoke: pass=21 fail=0.
- **`_184_MediaKit_ContainerAnatomyLab`**
  - Purpose: encode an H.264 + MP3 MP4 in-process, then use `TContainerReader` to print track metadata, sample counts, keyframe flags and re-read the first sample.
  - Click path: `Run All Checks`.
  - Smoke: pass=15 fail=0.
- **`_185_MediaKit_DemuxRoundtripLab`**
  - Purpose: demux a synthetic MP4 to raw H.264/MP3, check Annex-B start codes and SPS/PPS, then remux into MKV and reopen it.
  - Click path: `Run All Checks`.
  - Smoke: pass=14 fail=0.
- **`_186_MediaKit_StreamPipelineLab`**
  - Purpose: pump an MKV (H.265 + AAC) sample by sample through `TContainerFileSource → TStreamSample → TContainerStreamSink` into an MP4, checking sample counts and rewind re-read.
  - Click path: `Run All Checks`.
  - Smoke: pass=19 fail=0.
- **`_187_MediaKit_AudioCodecMatrixLab`**
  - Purpose: encode the same synthetic tone as MP3 (MP4), AAC (MKV), FLAC (native `.flac`) and Opus (MKV), then probe and re-read every output.
  - Click path: `Run All Checks`.
  - Smoke: pass=20 fail=0.
- **`_188_MediaKit_RawMuxLab`**
  - Purpose: demux first, then rebuild MP4 and MKV with `ContainerMuxRawFilesEx` (explicit `ckMP3`) and `ContainerMuxRawFiles` (auto-detect).
  - Click path: `Run All Checks`.
  - Smoke: pass=15 fail=0.
- **`_189_MediaKit_BitstreamStatsLab`**
  - Purpose: encode an H.264 + AAC MP4, split every frame into NALs and report min/max/average frame sizes, IDR/slice counts and the NAL-length field in avcC.
  - Click path: `Run All Checks`.
  - Smoke: pass=13 fail=0.
- **`_190_MediaKit_QualityLadderLab`**
  - Purpose: encode one 128x96 H.264 + MP3 clip at QParam 22 / 30 / 38 and compare file sizes, checking that higher QP is smaller.
  - Click path: `Run All Checks`.
  - Smoke: pass=9 fail=0.

- **`_192_MediaKit_GIFLab`**
  - Purpose: writes a built-in synthetic 6-frame clip as an animated GIF89a and a still GIF through the `MediaKit.GIF` facade, decodes every frame back pixel-exact, and checks FormatCenter `mffGIF` / `ckGIF` registration, extension and MIME lookup and capability queries; the right pane previews decoded frame 0.
  - Click path: `Run All Checks` (or `-smoke`); writes `*_192_anim.gif` (2,140 B) and `*_192_still.gif` (788 B).
  - Smoke: pass=23 fail=0.

- **`_191_MediaKit_OpenGLRenderLab`**
  - Purpose: prove the render → encode → mux → decode chain: `TDrawEngine_OpenGL` presents a gradient + moving-bar scene, `CaptureToRaster` grabs the GL frame, FFmpeg 9.0.2 `libx264` encodes 15 frames, MediaKit muxes MP4, the reader probes it, and FFmpeg decodes 15 frames back.
  - Click path: right-hand live OpenGL preview → `Run All Checks` (or `-smoke`); outputs `*_gl_ffmpeg.mp4` and `*_gl_frame0.png`.
  - Smoke: pass=17 fail=0 (FPC 3.2.2 Win64 / Release, FFmpeg `9.0.2-full_build-www.gyan.dev`).
  - Shared libraries: set `MEDIAKIT_FFMPEG_DIR`, or place FFmpeg 9.0.2 `win64` in an `ffmpeg` folder next to the exe or its parent. Prebuilt packages: [FFMPEG-9.0.2-ForPascal Releases](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal/releases).

## Screenshots

Each screenshot was produced by the matching demo's `-smoke` run. Originals are PNG; q50 JPEG
versions are provided here.

![EncodeLab](screenshots/_179_MediaKit_EncodeLab.jpg)

`_179_MediaKit_EncodeLab`: mux lab passing 4 smoke checks (MP4/MKV mux + probe).

![MoviePlayer](screenshots/_180_MediaKit_MoviePlayer.jpg)

`_180_MediaKit_MoviePlayer`: native player passing 32 smoke checks (open, play, seek, volume, stop).

![StreamLab](screenshots/_181_MediaKit_StreamLab.jpg)

`_181_MediaKit_StreamLab`: streaming lab passing 4 smoke checks (RTSP/RTMP push-pull loop).

![FormatAtlas](screenshots/_182_MediaKit_FormatAtlas.jpg)

`_182_MediaKit_FormatAtlas`: format registry, lookups, magic detection and capability matrix (9/0).

![NalToolkitLab](screenshots/_183_MediaKit_NalToolkitLab.jpg)

`_183_MediaKit_NalToolkitLab`: Base64/Hex, NAL pack/split and H.264/H.265 parameter extraction (21/0).

![ContainerAnatomyLab](screenshots/_184_MediaKit_ContainerAnatomyLab.jpg)

`_184_MediaKit_ContainerAnatomyLab`: MP4 track metadata, keyframes and sample re-reads (15/0).

![DemuxRoundtripLab](screenshots/_185_MediaKit_DemuxRoundtripLab.jpg)

`_185_MediaKit_DemuxRoundtripLab`: demux validation and MKV remux round trip (14/0).

![StreamPipelineLab](screenshots/_186_MediaKit_StreamPipelineLab.jpg)

`_186_MediaKit_StreamPipelineLab`: MKV-to-MP4 frame source/sink pipeline (19/0).

![AudioCodecMatrixLab](screenshots/_187_MediaKit_AudioCodecMatrixLab.jpg)

`_187_MediaKit_AudioCodecMatrixLab`: MP3/AAC/FLAC/Opus four-codec audio encode matrix (20/0).

![RawMuxLab](screenshots/_188_MediaKit_RawMuxLab.jpg)

`_188_MediaKit_RawMuxLab`: two raw-mux entry points and raw-audio auto-detect (15/0).

![BitstreamStatsLab](screenshots/_189_MediaKit_BitstreamStatsLab.jpg)

`_189_MediaKit_BitstreamStatsLab`: H.264 sample NAL histograms and frame-size statistics (13/0).

![QualityLadderLab](screenshots/_190_MediaKit_QualityLadderLab.jpg)

`_190_MediaKit_QualityLadderLab`: QParam 22/30/38 quality ladder and size comparison (9/0).

![OpenGLRenderLab](screenshots/_191_MediaKit_OpenGLRenderLab.jpg)

`_191_MediaKit_OpenGLRenderLab`: OpenGL render preview, GL capture, FFmpeg 9.0.2 encode and MediaKit MP4 mux loop (17/0).

![GIFLab](screenshots/_192_MediaKit_GIFLab.jpg)

`_192_MediaKit_GIFLab`: pure-Pascal GIF87a/GIF89a encode/decode, pixel-exact frame round trip and format-centre integration (23/0).

See [`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) for third-party and licence details.