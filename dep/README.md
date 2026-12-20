# dep — Z 依赖闭包（编译与演示本库所必需）

`dep/` 不是 Z-MediaKit 的本体代码，而是编译 `src/` 与三台演示所需的完整依赖闭包快照
（444 个文件）：包括 Z 系基础库、光栅库（含 Agg / JPEG-LS / JPEG / WEBP）、四种音频编解码库、
MiniAudio Pascal 移植，以及 H.264 / H.265 视频编解码单元。除作者原创单元外还包含多个第三方组件，
**逐文件归属与许可见根目录 [`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) 与
[`../LICENSES/`](../LICENSES/)**。

## 为什么要带 `dep/`

- `MediaKit.Container.Codec` / `MediaKit.Container.Encode` / `MediaKit.Player` 直接封装
  Z.H264、Z.H265、Z.MP3、Z.AAC、Z.FLAC、Z.Opus 与 Z.MiniAudio 的设备与解码桥接；
- 这些单元又依赖 `Z.Core`、`Z.MemoryRaster`、`Z.Agg.*`、`Z.JLS.*`、`Z.MemoryRaster.JPEG.*`、
  `Z.MemoryRaster.WEBP.*` 等 Z 基础与光栅闭包；
- 因此仓库采用 **`src/`（MediaKit 本体，`MediaKit.*` 命名空间）+ `dep/`（Z 系闭包，保留 `Z.*` 原名）**
  的双目录布局，clone 后无需外部库路径即可编译。

**FFmpeg 不在本仓库内**：FFmpeg 是与 Z-MediaKit 独立的外部库/工具，本库不包含其源码或二进制，
仅在测试中作为互操作对照（例如用 ffprobe 核对输出）。

## 文件分组（444 个）

| 来源分组 | 文件数 | 内容 |
|---|---:|---|
| Z 基础闭包（`Z.*` 根目录单元） | 86 | `Z.Core`、`Z.PascalStrings`、`Z.Status`、`Z.Json`、`Z.ZDB2`、`Z.MemoryStream`、`Z.Cipher`（含 20+ `.inc`）、`Z.Compress`、`Z.MD5` 等 36 个 `.pas` + include + `Z.Define.inc` + `Z.MD5_32/64.obj` |
| 光栅库闭包（`Z.Render` 系） | 217 | `Z.MemoryRaster*`（PNG/JPEG/WEBP/Morphology 等 `.inc`）、`Z.Agg.*`、`Z.JLS.*`、`Z.DrawEngine`、字体 `.RES`（2 个） |
| MiniAudio 移植 | 19 | `Z.MiniAudio.*` 18 个单元（Types/Device/DeviceIntf/MP3/AAC/Flac/Opus/PcmSource/RingBuffer/Convert/ChannelConverter/Utils 与 6 个平台后端）+ `Z.MiniAudio.Mp3.Tables.inc` |
| Z-AAC | 10 | 9 个 `Z.AAC.*.pas` + `Z.AAC.Tables.inc` |
| Z-Flac | 8 | 8 个 `Z.FLAC.*.pas` |
| Z-Opus | 20 | 14 个 `Z.Opus.*.pas` + 6 个 `.inc` 数据表（其中 18 个文件为 libopus 1.5.2 移植/派生） |
| Z-MP3 | 17 | 9 个 `Z.MP3.*.pas` + 3 个 `.inc` + `mp3_sse2_win64.obj` + `.s`/`.s.in` 与构建脚本 |
| Z-H264 | 44 | 30 个 `Z.h264.*.pas` + `Z.h264.Platform.inc` + 6 个 Win64 COFF `.obj` + 7 个 `.s`/`.asm` |
| Z-H265 | 23 | 14 个 `Z.h265.*.pas` + 3 个 `.inc` + 3 个 Win64 COFF `.obj` + 3 个 `.s` |
| **合计** | **444** | 296 `.pas` + 120 `.inc` + 12 `.obj` + 6 `.s` + 5 `.asm` + 2 `.RES` + `.in`/`.ps1`/`.sh` 各 1 |

> 只收编译闭包实际用到的文件：例如 MiniAudio 母库共 36 个单元，此处仅 18 个（播放器所需的设备、
> 解码桥接与后端）；完整 MiniAudio 栈见独立仓库 MiniAudioPortPascal。

## 命名与 include 约定

- `dep/` 内全部保留 `Z.*` 原名，不做改名；`src/` 的 14 个单元已由 PRP 从 `Z.MediaKit.*` 统一改为
  `MediaKit.*`（`uses` 引用同步更新）。
- 所有 `dep/` 单元通过同目录相对路径 `{$I Z.Define.inc}` 引用根部的 `Z.Define.inc`；
  `src/` 单元引用 `{$I ..\dep\Z.Define.inc}`。
- 编译时把 `src` 与 `dep` 同时加入单元搜索路径（pmmake 的 `unitpath = '.', '..\src', '..\dep'`）。

## 许可与来源维护

- 第三方组件（FFmpeg HEVC 派生、Fev/Z-H264、libopus、miniaudio、AGG、pascal_jls、CharLS、
  JsonDataObjects、mbed TLS、IJG、libwebp、FastMD5）的版权、许可全文与修改声明统一收在
  根目录 `THIRD_PARTY_NOTICES.md` 与 `LICENSES/`，本目录的源文件头部也保留了对应归属提示。
- `Z.AES.pas` / `Z.Int128.pas` 已替换为独立编写的洁净实现（与 Z-H265 合规整改一致）。
- `dep/` 为 2026-12-20 闭包快照；升级母体时须重算闭包、重新导出并复核许可清单。