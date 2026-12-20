# dep — Z 依赖闭包（编译与演示本库所必需）

`dep/` 不是 Z-MediaKit 的本体代码，而是编译 `src/` 与演示所需的完整依赖闭包快照（492 个文件）：
包括 Z 系基础库、光栅库（含 Agg / JPEG-LS / JPEG / WEBP）、四种音频编解码库、MiniAudio Pascal 移植、
H.264 / H.265 视频编解码单元，以及本轮加入的 FFmpeg 9.0.2 动态绑定、LCL OpenGL 接口与 Delphi FMX
绘制接口。除作者原创单元外还包含多个第三方组件，**逐文件归属与许可见根目录
[`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md) 与 [`../LICENSES/`](../LICENSES/)**。

## 为什么要带 `dep/`

- `MediaKit.Container.Codec` / `MediaKit.Container.Encode` / `MediaKit.Player` 直接封装
  Z.H264、Z.H265、Z.MP3、Z.AAC、Z.FLAC、Z.Opus 与 Z.MiniAudio 的设备与解码桥接；
- 这些单元又依赖 `Z.Core`、`Z.MemoryRaster`、`Z.Agg.*`、`Z.JLS.*`、`Z.MemoryRaster.JPEG.*`、
  `Z.MemoryRaster.WEBP.*` 等 Z 基础与光栅闭包；
- 因此仓库采用 **`src/`（MediaKit 本体，`MediaKit.*` 命名空间）+ `dep/`（Z 系闭包，保留 `Z.*` 原名）**
  的双目录布局，clone 后无需外部库路径即可编译。

**FFmpeg 是可选外部运行时**：本仓库包含 FFmpeg 9.0.2 的 Pascal 动态绑定源码（`Z.FFMPEG.*.pas` /
`.inc`，LGPL-2.1-or-later），不包含 FFmpeg 二进制或原生源码。运行时由 `MediaKit.FFmpeg` 调用
`Load_ffmpeg(dir)` 加载 7 个共享库；十平台预编译包发布在
[FFMPEG-9.0.2-ForPascal Releases](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal/releases)。

## 文件分组（492 个）

- **Z 基础闭包**：`Z.Core`、`Z.PascalStrings`、`Z.Status`、`Z.Json`、`Z.ZDB2`、`Z.MemoryStream`、`Z.Cipher`、`Z.Compress`、`Z.MD5` 及其 `.inc`、`Z.Define.inc`、`Z.MD5_32/64.obj`。
- **光栅与绘制闭包**：`Z.MemoryRaster*`（PNG/JPEG/WEBP/Morphology 等 `.inc`）、`Z.Agg.*`、`Z.JLS.*`、`Z.DrawEngine`、字体 `.RES` 资源。
- **LCL OpenGL 接口**：`Z.DrawEngine.LCL.OpenGL.pas`、`ZDrawEngineLCLOpenGL.pas/.lpk`（`TDrawEngine_OpenGL`，使用 Lazarus `LazOpenGLContext` 包）。
- **Delphi FMX 绘制接口**：`Z.DrawEngine.FMX.pas`、`Z.DrawEngine.SlowFMX.pas`、`Z.DrawEngine.ControlBoxForFMX.pas`、`Z.DrawEngine.FMXCharacterMapBuilder.pas` 及其依赖（`Z.MediaCenter.pas`、`Z.ZDB*.pas`、`Z.ZDB2.FileEncoder.pas`）。
- **FFmpeg 9.0.2 绑定**：10 个 `Z.FFMPEG.*.pas`（主绑定、Reader、Writer、ExtractTool、GPU、Pusher、Player1/2/3、DataMarshal）+ 14 个 `.inc`（类型、常量、结构、7 组 API、Binder、Loader、Channel）。
- **MiniAudio 移植**：18 个 `Z.MiniAudio.*` 单元（设备、解码桥接与 6 个平台后端）+ `Z.MiniAudio.Mp3.Tables.inc`。完整 36 单元栈见 MiniAudioPortPascal。
- **Z-AAC / Z-Flac / Z-Opus / Z-MP3**：四套独立音频编解码库的编译子集（含 libopus 1.5.2 移植与 MP3 SIMD 源）。
- **Z-H264 / Z-H265**：视频编解码单元、平台 `.inc`、Win64 COFF `.obj` 与 SIMD 汇编源。
- **FFmpeg 绑定辅助闭包**：`Z.HashHours.Templet.pas`、`Z.HashMinutes.Templet.pas`、`Z.IOThread.pas`、`Z.h264.pas`、`Z.h264.Y4M.pas`、`Z.ZDB2.Thread.pas`、`Z.ZDB2.Thread.Queue.pas`、`Z.Sound.Bass.API.pas`。

## 命名与 include 约定

- `dep/` 内全部保留 `Z.*` 原名，不做改名；`src/` 的 15 个单元已由 PRP 从 `Z.MediaKit.*` 统一改为
  `MediaKit.*`（`uses` 引用同步更新）。
- 所有 `dep/` 单元通过同目录相对路径 `{$I Z.Define.inc}` 引用根部的 `Z.Define.inc`；
  `src/` 单元引用 `{$I ..\dep\Z.Define.inc}`。
- 编译时把 `src` 与 `dep` 同时加入单元搜索路径（pmmake 的 `unitpath = '.', '..\src', '..\dep'`）。
- FMX 接口已用 Delphi 13 `dcc64` 配合官方 Z 核心源码树编译验证；`dep/` 同时包含面向 FPC 的洁净实现（如 `Z.AES`），Delphi FMX 工程需把官方 Z 核心源码与 FMX 接口一起加入搜索路径。

## 许可与来源维护

- 第三方组件（FFmpeg HEVC 派生、Fev/Z-H264、libopus、miniaudio、AGG、pascal_jls、CharLS、
  JsonDataObjects、mbed TLS、IJG、libwebp、FastMD5、FFmpeg 9.0.2 Pascal 绑定）的版权、许可全文与修改声明统一收在
  根目录 `THIRD_PARTY_NOTICES.md` 与 `LICENSES/`，本目录的源文件头部也保留了对应归属提示。
- `Z.AES.pas` / `Z.Int128.pas` 已替换为独立编写的洁净实现（与 Z-H265 合规整改一致）。
- `dep/` 为 2026-12-20 闭包快照；升级母体时须重算闭包、重新导出并复核许可清单。