# THIRD_PARTY_NOTICES — 第三方来源、版权与许可说明

本文档记录 `Z-MediaKit` 仓库（GitHub: `PassByYou888/Z-MediaKit`）中不属于作者
（老张 / PassByYou888）完全原创的代码、表格、算法移植与资源，以及它们各自的版权和许可。
**本文档与 `LICENSES/` 一起构成仓库的第三方许可合规材料；不是法律意见。**

## 0. 总体结论

- 本仓库以 **GPL-3.0-or-later** 分发；根目录 [`LICENSE`](LICENSE) 是完整 GPLv3 全文。
- 下列第三方组件中，能够核实的许可（LGPL-2.1-or-later、LGPL-3.0-or-later、MIT、BSD-3-Clause、
  Apache-2.0、IJG、AGG 2.4 Public License、Unlicense/MIT-0）均与 GPL-3.0-or-later 兼容；
  许可全文已放在 [`LICENSES/`](LICENSES/)。
- `src/`、`demo/`、`source-data/` 与文档为作者原创；`dep/` 是编译和演示本库所必需的依赖闭包，
  其中混合了作者原创单元（Z 基础库、光栅库、音频集成层等）、同作者已开源的音频/视频组件
  （Z-MP3、Z-AAC、Z-Flac、Z-Opus、Z-H264、Z-H265）以及多个第三方组件。**`dep/` 不是全部作者原创**。
- **本仓库不包含 FFmpeg 二进制或原生源码**。`dep/Z.FFMPEG.*.pas` / `.inc` 是作者按 FFmpeg 9.0.2
  公共 C ABI 整理的 Pascal 动态绑定（LGPL-2.1-or-later）；运行期共享库由用户从
  `FFMPEG-9.0.2-ForPascal` 仓库 Releases 另行下载，不随本仓库分发。`MediaKit.Player.pas` 注释中提到的
  `<core-lib>\ffmpeg\Z.FFMPEG.Player3.pas` 是作者本人的另一套独立库（Z 系 FFMPEG 封装），
  仅用于说明音画同步模型的设计来源。
- 在本次合规整理中，`dep/Z.AES.pas` 已采用 Z-H265 合规整改后的独立编写 clean-room 实现
  （FIPS-197 AES）；但 `dep/Z.Int128.pas` 仍保留 `eStreamSoftware/delphi-int128` 的历史来源注释
  （上游未提供 LICENSE 文件），尚未替换为 clean-room 版本，列为发布前需处理的残余风险。
- H.264/AVC、H.265/HEVC、AAC、MP3 等标准涉及独立的专利许可体系，**GPL 只涉及版权，不授予专利许可**；
  商业分发编解码器前需自行做专利许可评估（详见 README 的“专利”说明）。

## 1. 逐项归属与许可

### 1.1 Z-MediaKit 本体（`src/`、`demo/`、`source-data/`、文档）

- **文件**: `src/MediaKit.*.pas` 20 个单元（含 5 个来自同作者 Z-GIF 项目的纯 Pascal GIF 编解码单元）；`demo/` 十四台 Lazarus/FPC 实验台；`source-data/`；根文档。
- **版权**: Copyright (C) 2026 老张 (PassByYou888)。
- **许可**: GPL-3.0-or-later（与根许可相同）。
- **说明**: 纯 Pascal 容器封装/解封装（MP4 / MKV / FLAC）、编解码调度、播放器、RTSP/RTMP 流媒体层
  与三台演示工程由作者编写。`MediaKit.Player.pas` 文件头说明其音画同步模型在概念上移植自作者
  另一套库中的 `TFFMPEG_Player_Sync_Tool3`（`Z.FFMPEG.Player3.pas`，作者原创，不随本仓库分发）；
  格式细节参考公开规范（ISO/IEC 14496-12、Matroska、FLAC、RTSP/RTMP 等），未复制 FFmpeg 代码。

### 1.2 Z-H264 共享单元（`dep/Z.h264.*`）

- **文件**: `dep/Z.h264.*.pas` 30 个单元、`dep/Z.h264.Platform.inc`、6 个 Win64 COFF `.obj`、
  7 个 `.s`/`.asm` 汇编源码（`h264_simd_x64.s`、`pixel_4x4_x64.s`、`frame_x64.asm`、
  `intra_pred_x64.asm`、`motion_comp_x64.asm`、`pixel_x64.asm`、`x64inc.asm`）。
- **来源**: `Z-H264` 项目（<https://github.com/PassByYou888/Z-H264>），GPL-3.0-or-later；
  其历史来源包含 David Pethes（Fev）的 H.264 代码（GPLv3-or-later）及作者老张的 Z 框架适配。
- **许可**: GPL-3.0-or-later，与根许可相同。
- **说明**: 保留原项目版权与许可；未在本仓库中重新声明为 MIT 或其他宽松许可。
  MediaKit 的编解码单元封装并调度这些 H.264 编码器/解码器。

### 1.3 Z-H265 共享单元（`dep/Z.h265.*`）

- **文件**: `dep/Z.h265.*.pas` 14 个单元（含 `Z.h265.CABAC.pas`、`Deblock`、`Transform`、
  `IntraPred`、`Encoder`、`Decoder`、`Residual`、`Params`、`Tables` 等）、
  `dep/Z.h265.CabacDec.Data.inc`、`Z.h265.Tables.Data.inc`、`Z.h265.Tables.Idct.inc`、
  3 个 Win64 COFF `.obj` 与 3 个 `.s` 汇编源码。
- **上游版权**: FFmpeg `libavcodec/hevc_cabac.c` 文件头声明
  `Copyright (c) 2012-2013 Guillaume Martres`、`Copyright (c) 2012-2013 Gildas Cocherel`，
  FFmpeg 项目及其贡献者保留其他版权。
- **上游许可**: FFmpeg 主体为 LGPL-2.1-or-later；另经 `Z-H265` 项目
  （<https://github.com/PassByYou888/Z-H265>，GPL-3.0-or-later）整理发布。
- **许可全文**: [`LICENSES/LGPL-2.1.txt`](LICENSES/LGPL-2.1.txt)。
- **修改声明**: Z-H265 在 2026 年对上述部分进行了 Pascal 化、HEVC 8-bit 4:2:0 intra-IRAP 子集裁剪、
  接口与命名重写及 Z 框架适配；相关派生文件已在文件头保留 FFmpeg 版权与 LGPL-2.1-or-later 提示。
  修改后的文件仍受 LGPL-2.1-or-later 与 GPL-3.0-or-later 约束。

### 1.4 libopus 1.5.2 移植（`dep/Z.Opus.*`）

- **文件**: `dep/Z.Opus.Bands.pas`、`CeltDecoder.pas`、`CeltEncoder.pas`、`Cwrs.pas`、
  `EntCode.pas`、`FFT.pas`、`Mdct.pas`、`QuantBands.pas`、`Rate.pas`、`Tables.pas`、
  `Types.pas`、`VQ.pas` 及数据表 `Z.Opus.BandData.inc`、`BandsData.inc`、`CwrsData.inc`、
  `ModeData.inc`、`QuantData.inc`、`RateData.inc`（共 18 个文件，文件头已标注 libopus 来源）。
  `Z.Opus.pas` 与 `Z.Opus.Ogg.pas`（封装与 Ogg 容器）为作者原创。
- **上游版权**: Copyright 2001-2023 Xiph.Org, Skype Limited, Octasic, Jean-Marc Valin,
  Timothy B. Terriberry, CSIRO, Gregory Maxwell, Mark Borgerding, Erik de Castro Lopo,
  Mozilla, Amazon。
- **上游许可**: BSD-3-Clause（libopus 1.5.2）。许可全文
  [`LICENSES/BSD-3-Clause-libopus.txt`](LICENSES/BSD-3-Clause-libopus.txt)。
- **说明**: 不得以 Internet Society、IETF、IETF Trust 或具体贡献者名义为衍生品背书。
  Opus 专利说明见 <https://opus-codec.org/license/>。

### 1.5 Z-MP3（`dep/Z.MP3.*`）

- **文件**: `dep/Z.MP3.*.pas` 9 个单元、`Z.MP3.Filterbank.Tables.inc`、`Z.MP3.Tables.inc`、
  `Z.MP3.Simd.Obj.inc`、`mp3_sse2_win64.obj`、`mp3_sse2_win64.s`、`mp3_sse2_x64.s.in`、
  `build_obj.ps1`、`build_obj.sh`。
- **版权/来源**: 老张（PassByYou888）纯 Pascal 实现（单独发布于 Z-MP3，MIT）；
  解码器算法遵循 CC0 的 miniaudio / minimp3 血统，常量表取自其公开参考表；不含
  miniaudio / minimp3 的 C 源码或外部库。
- **许可**: MIT（原项目）；在本仓库中作为 GPL-3.0-or-later 组合作品的一部分分发，
  原 MIT 条款保留，见 [`LICENSES/MIT-Z-audio-family.txt`](LICENSES/MIT-Z-audio-family.txt)。

### 1.6 Z-AAC（`dep/Z.AAC.*`）

- **文件**: `dep/Z.AAC.*.pas` 9 个单元、`Z.AAC.Tables.inc`。
- **版权/来源**: 老张（PassByYou888）纯 Pascal AAC-LC 编解码实现（单独发布于 Z-AAC，MIT）。
  个别注释引用参考实现语义（例如 `Z.AAC.Decoder.pas` 中 TNS 反射系数转 LPC 对齐
  FFmpeg `compute_lpc_coefs` 的 `normalize=0` 语义），代码为独立编写，不含 FAAD2、fdk-aac、
  FFmpeg 源码。
- **许可**: MIT（原项目）；在本仓库中作为 GPL-3.0-or-later 组合作品的一部分分发，
  原 MIT 条款保留，见 [`LICENSES/MIT-Z-audio-family.txt`](LICENSES/MIT-Z-audio-family.txt)。

### 1.7 Z-Flac（`dep/Z.FLAC.*`）

- **文件**: `dep/Z.FLAC.*.pas` 8 个单元。
- **版权/来源**: 老张（PassByYou888）纯 Pascal FLAC 实现（单独发布于 Z-Flac，MIT），
  实现 RFC 9639 公开规范，不含 libFLAC、Xiph.Org 参考实现或 FFmpeg 源码。
- **许可**: MIT（原项目）；在本仓库中作为 GPL-3.0-or-later 组合作品的一部分分发，
  原 MIT 条款保留，见 [`LICENSES/MIT-Z-audio-family.txt`](LICENSES/MIT-Z-audio-family.txt)。

### 1.8 MiniAudio Pascal 移植（`dep/Z.MiniAudio.*`）

- **文件**: `dep/Z.MiniAudio.*.pas` 18 个单元（`Types`、`Device`、`DeviceIntf`、`MP3`、`AAC`、
  `Flac`、`Opus`、`PcmSource`、`RingBuffer`、`Convert`、`ChannelConverter`、`Utils` 及
  AAudio/ALSA/CoreAudio/Null/WASAPI/WinMM 后端）与 `Z.MiniAudio.Mp3.Tables.inc`。
- **来源**: 对 [mackron/miniaudio](https://github.com/mackron/miniaudio) 0.11.26 的纯 Pascal
  重写/移植（原移植由作者完成，单独发布于 MiniAudioPortPascal，MIT）。
- **上游许可**: miniaudio 上游采用 Unlicense（公有领域）与 MIT-0 双许可；参见
  [`LICENSES/miniaudio-upstream.txt`](LICENSES/miniaudio-upstream.txt)。
- **说明**: 编解码桥接单元调用本仓库 `dep/` 内的 Z.MP3 / Z.AAC / Z.FLAC / Z.Opus 单元；
  MediaKit 播放器使用其中的设备与四种音频解码桥接。

### 1.9 Z 基础库与光栅库闭包（`dep/Z.*`）

- **AGG / AggPasMod**: `dep/Z.Agg.*`（约 130 个单元/包含文件）。Copyright (C) 2002-2005
  Maxim Shemanarev；Pascal port Copyright (c) 2005-2006 Milan Marusinec；AggPasMod fork
  Copyright (c) 2012-2017 Christian-W. Budde。Anti-Grain Geometry 2.4 Public License，
  全文 [`LICENSES/AGG-2.4.txt`](LICENSES/AGG-2.4.txt)。原版权头保留。
- **pascal_jls**: `dep/Z.JLS.*`、`Z.MemoryRaster.pas` JPEG-LS 兼容路径。Copyright (c) 2018
  zekiguven（<https://github.com/zekiguven/pascal_jls>），MIT，见
  [`LICENSES/MIT.txt`](LICENSES/MIT.txt)。
- **CharLS 参考**: `dep/Z.JLS.BitIO.pas` 等中的 JPEG-LS 缓存算术逻辑参照 CharLS
  （<https://github.com/team-charls/charls>，BSD-3-Clause，Copyright (c) 2007, Jan de Vaan
  and Victor Derks），全文 [`LICENSES/BSD-3-Clause-CharLS.txt`](LICENSES/BSD-3-Clause-CharLS.txt)。
- **JsonDataObjects**: `dep/Z.Delphi.JsonDataObjects.pas`。Copyright (c) 2015-2016
  Andreas Hausladen，MIT，见 [`LICENSES/MIT.txt`](LICENSES/MIT.txt)。
- **mbed TLS Blowfish**: `dep/Z.Cipher.imp_TBlowfish.inc`。F 函数逐字移植自 mbed TLS
  （ARM Limited），Apache-2.0，全文 [`LICENSES/Apache-2.0.txt`](LICENSES/Apache-2.0.txt)；
  文件头已保留归属与许可提示。
- **Independent JPEG Group (IJG)**: `dep/Z.MemoryRaster.JPEG.DICT.pas` 及相关 JPEG 单元。
  Copyright (C) 1991-1998, Thomas G. Lane；Pascal 翻译/整理含 Nils Haeck（SIMDesign）记录。
  IJG License，全文 [`LICENSES/IJG.txt`](LICENSES/IJG.txt)。
- **libwebp 参考实现派生**: `dep/Z.MemoryRaster.WEBP.pas` 及 `Z.MemoryRaster.WEBP.*.inc`。
  Copyright (c) 2010, Google Inc. All rights reserved. BSD-3-Clause，全文
  [`LICENSES/BSD-3-Clause-libwebp.txt`](LICENSES/BSD-3-Clause-libwebp.txt)。不得使用
  Google 名称背书。
- **FastMD5 / MD5_Transform-x64**: `dep/Z.MD5.pas`、`dep/Z.MD5_32.obj`、`dep/Z.MD5_64.obj`。
  32 位算法 Peter Sawatzki；64 位与 Rtlabs 版本 Copyright (C) 2018-2020 Ritlabs, SRL；
  Copyright (C) 2020-2025 Maxim Masiutin。MD5_Transform-x64 为 MPL-2.0 或
  LGPL-3.0-or-later 双许可；本仓库按 LGPL-3.0-or-later 使用，全文
  [`LICENSES/LGPL-3.0.txt`](LICENSES/LGPL-3.0.txt)。文件头已保留归属提示。
- **作者原创 Z 基础单元**: 其余 `dep/Z.*.pas`（Z.Core、Z.PascalStrings、Z.Status、Z.Json、
  Z.ZDB2、Z.MemoryStream、Z.MemoryRaster、Z.DrawEngine、Z.Cipher 等）由老张（PassByYou888）
  编写，按 GPL-3.0-or-later 随本仓库分发。

### 1.10 AES / Int128 的来源现状

- `dep/Z.AES.pas`：已采用 Z-H265 合规整改后的独立编写 clean-room AES-128/192/256 实现（FIPS-197），
  文件头明确声明不使用第三方 AES 代码。
- `dep/Z.Int128.pas`：文件头仍称基于 `eStreamSoftware/delphi-int128`（上游未提供 LICENSE 文件），
  尚属来源/许可待核实残留；发布前应替换为 Z-H265 的 clean-room 版本并复测。
- 两单元随本仓库按 GPL-3.0-or-later 分发；在完成替换前，不应把 `Z.Int128.pas` 宣称为已清除风险的版本。

### 1.11 FFmpeg 9.0.2 动态绑定、LCL OpenGL 与 FMX 绘制接口

- **文件**: `dep/Z.FFMPEG.*.pas`（10 个）、`dep/Z.FFMPEG.*.inc`（14 个）、`dep/Z.DrawEngine.LCL.OpenGL.pas`、`dep/ZDrawEngineLCLOpenGL.pas/.lpk`、`dep/Z.DrawEngine.FMX.pas`、`dep/Z.DrawEngine.SlowFMX.pas`、`dep/Z.DrawEngine.ControlBoxForFMX.pas`、`dep/Z.DrawEngine.FMXCharacterMapBuilder.pas` 及其依赖的 `Z.MediaCenter.pas`、`Z.ZDB*.pas`。
- **来源**: 作者老张（PassByYou888）整理/编写的 Z 系 FFmpeg 9.0.2 绑定与绘制接口，对应公开仓库 <https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal>。
- **许可**: FFmpeg 绑定文件头声明 LGPL-2.1-or-later（与 FFmpeg 一致），许可全文见 [`LICENSES/LGPL-2.1.txt`](LICENSES/LGPL-2.1.txt)；LCL/FMX 绘制接口为作者原创 Z 系单元，随本仓库按 GPL-3.0-or-later 分发。
- **二进制边界**: 本仓库不含 FFmpeg 共享库或 `.7z` 预编译包；`FFMPEG-9.0.2-ForPascal` Releases 中的预编译二进制为 GPL v3（`--enable-gpl`、静态链接 libx264；win64 full build 另含 libx265），不改变本仓库源码的 GPL-3.0-or-later 分发口径。
- **修改声明**: `dep/` 中的绑定与接口文件仅统一了 `{$I Z.Define.inc}` 相对 include 路径，未修改协议/API 语义。

## 2. 仍需注意的来源/合规边界

1. **内置默认位图字体资源**
   - 文件：`dep/Z.MemoryRaster.Font.inc`、`dep/Z.MemoryRaster.Font.Data.inc`、
     `dep/MemoryRaster_DefaultFont.RES`、`dep/MemoryRaster_LargeFont.RES`。
   - 现状：生成自 `<core-lib>\zAI\FontBuild` 的位图字体缓存，仓库内未记录原始字体名称与许可。
     商业发布前应补充原字体许可证明，或改用许可明确的开源字体重新生成替换。
2. **Serpent / MARS / Twofish 等 AES 候选算法的参考实现提示**
   - `dep/Z.Cipher.imp_TSerpent.inc` 注释写明 S-box/数据路径取自 Anderson、Biham、Knudsen 的
     Serpent 官方参考实现；`Z.Cipher.imp_TBlowfish.inc` 已按 mbed TLS Apache-2.0 归属。
     Serpent 参考代码在源文件内没有单独许可声明，正式商业发布前应向上游确认或改写。
3. **x265 兼容性文字**
   - 本仓库不包含 x265 源码；`dep/Z.h265.*` 中关于 x265 的表述仅为码流一致性/测试对比，
     如未来引入任何 x265 派生代码，必须重评 GPLv2-only 与 GPLv3 的兼容性。
4. **标准专利**
   - H.264/AVC、H.265/HEVC、AAC、MP3 等标准存在独立于版权的专利许可池/专利权人
     （如 Access Advance、Via LA 等）；本仓库不提供专利授权或 FTO 分析，商业使用请咨询
     专业专利律师。Opus 与 FLAC 设计为免版税开放标准，但专利具有地域性和时效性，不作保证。
5. **同源仓库的许可说明**
   - 音频家族独立仓库（Z-MP3、Z-AAC、Z-Flac、Z-Opus、MiniAudioPortPascal）按 MIT / BSD
     双轨发布；在本仓库中它们作为 GPL-3.0-or-later 组合作品的一部分出现，原始 MIT / BSD
     条款继续适用于对应部分。两处表述不冲突：GPLv3 允许并入 MIT / BSD-3-Clause 代码。

## 3. 维护规则

- 新增任何第三方代码、表或资源时，必须同时更新本文件和 `LICENSES/`，并在对应源文件保留原作者
  版权与许可提示。
- 禁止把来源不明或许可不兼容的代码（尤其 GPLv2-only 的 x265 代码）粘贴进本仓库。
- `dep/` 为导出时计算出的依赖闭包快照，不从 Z 主库自动升级；升级需重算闭包并重新核对本文档。
- 本文档最后更新：2026-12-20。