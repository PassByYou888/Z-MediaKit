# Z-MediaKit

**Z-MediaKit 是一套纯 Pascal（Delphi / Free Pascal 双兼容）的音视频媒体容器、播放与流媒体库**：
原生完成 MP4 / MKV / FLAC 的封装与解封装，直接调度仓库内置的 H.264/H.265 视频编解码与
MP3/AAC/FLAC/Opus 音频编解码，支持 RTSP/RTMP 推流与拉流，并提供一个以音频为主时钟的
A/V 同步原生播放器。既不用 FFmpeg，也不包任何 C DLL。

- 仓库结构：**`src/`（MediaKit 本体，`MediaKit.*` 14 单元 / 23,859 行）+ `dep/`（Z 系依赖闭包，444 文件）**
  + `demo/`（三台可编译运行的 Lazarus 实验台）+ `source-data/`（CodeBuilder / PRP 原始配置）
- 许可：**GPL-3.0-or-later**（第三方组件归属见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)）
- 英文文档：[`README_en.md`](README_en.md) · 面向 AI 的摘要：[`llms.txt`](llms.txt)

## 1. 这个库做什么

| 能力 | 说明 | 主要单元 |
|---|---|---|
| 容器封装 | MP4 / MKV 写入，FLAC 文件写出；音视频轨道参数、sample 写入、codec private 维护 | `MediaKit.Container`、`MediaKit.Container.Base`、`MediaKit.Container.MP4`、`MediaKit.Container.MKV`、`MediaKit.Container.FLAC` |
| 容器解封装 | MP4 / MKV / FLAC 读取、格式识别、轨道与采样索引、探针描述 | `MediaKit.Container`、`MediaKit.Container.Types` |
| 编解码调度 | H.264 / H.265、MP3 / AAC / FLAC / Opus 的 Annex-B 拆分、SPS/PPS/VPS 解析、AVCC/HEVCC/ADTS/OpusHead 构造、采样↔码流转换 | `MediaKit.Container.Codec`、`MediaKit.Container.Encode` |
| 原生播放器 | MP4/MKV 播放，视频帧解码到 `TMRaster`，音频经 MiniAudio 输出，音频主时钟同步、Seek/暂停/音量 | `MediaKit.Player` |
| 流式传输 | 帧源/帧汇抽象，Base64/Hex/NAL 打包工具，RTSP 客户端（OPTIONS/DESCRIBE/SETUP/PLAY/PAUSE/TEARDOWN、RTP 解包、TCP Interleaved），RTMP 客户端（handshake、chunk、AMF、publish/play） | `MediaKit.Stream`、`MediaKit.RTSP`、`MediaKit.RTMP`、`MediaKit.Net` |
| 格式中心 | 扩展名 / MIME / 名称 / 文件头探测到 `TMediaFileFormat` 的统一映射与编解码支持查询 | `MediaKit.FormatCenter` |

编解码能力本身来自同作者的独立库，仓库内以 `dep/`（`Z.MP3.*`、`Z.AAC.*`、`Z.FLAC.*`、`Z.Opus.*`、
`Z.h264.*`、`Z.h265.*`、`Z.MiniAudio.*`）形式提供并在 `MediaKit.Container.Codec` 中统一封装。
**FFmpeg 是独立的外部库**，不在本仓库内，仅作互操作对照对象（例如 ffprobe 核对产物）。

## 2. 仓库结构

```text
Z-MediaKit/
├─ src/                  MediaKit 本体（14 个 MediaKit.* 单元，约 2.4 万行）
│  ├─ MediaKit.Container*.pas   容器读写 / 类型 / 编解码 / 编码辅助
│  ├─ MediaKit.FormatCenter.pas 格式中心
│  ├─ MediaKit.Net.pas          原生 Socket / 轮询基础
│  ├─ MediaKit.Stream.pas       帧源帧汇与流工具
│  ├─ MediaKit.RTSP.pas         RTSP 客户端 + RTP 解包
│  ├─ MediaKit.RTMP.pas         RTMP 客户端
│  └─ MediaKit.Player.pas       原生 A/V 同步播放器
├─ dep/                  Z 系依赖闭包（444 文件，保留 Z.* 原名，详见 dep/README.md）
│  ├─ Z 基础库（Z.Core、Z.MemoryStream、Z.Json …）
│  ├─ 光栅库（Z.MemoryRaster、Z.Agg.*、Z.JLS.* 等）
│  ├─ 音频编解码（Z.MP3.*、Z.AAC.*、Z.FLAC.*、Z.Opus.*）与 Z.MiniAudio.*
│  └─ 视频编解码（Z.h264.*、Z.h265.* 及 Win64 SIMD .obj）
├─ demo/                 三台 Lazarus/FPC 实验台 + pmmake.pms + screenshots/
├─ source-data/          CodeBuilder 配置与 PRP 改名数据（审计复现用）
├─ LICENSES/             第三方许可全文
├─ THIRD_PARTY_NOTICES.md  逐文件第三方归属与许可说明
├─ LICENSE               GPL-3.0-or-later
├─ README.md / README_en.md / llms.txt
```

## 3. 快速开始

### 3.1 直接把源码加入工程

把 `src` 与 `dep` 同时加入单元搜索路径即可（仓库自带全部依赖，无需外部路径）：

```powershell
# Free Pascal 命令行示例
fpc -Mdelphi -Fu src -Fu dep -FE out your_program.dpr
```

Delphi：在工程选项的 Search path 中加入 `src;dep`；FPC/Lazarus：在 Other unit files 中加入
`src;dep`（`pmmake.pms` 已按相对路径配置好）。

### 3.2 最小示例：读取媒体文件信息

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

### 3.3 最小示例：把原生码流封装成 MP4 / MKV

```pascal
uses
  MediaKit.Container, MediaKit.Container.Types;

var
  Err: string;
begin
  // 把 H.264 Annex-B 裸流 + MP3 裸流封装为 MP4（也可换 cfMKV + ckH265）
  if not ContainerMuxRawFilesEx(cfMP4, 'in.h264', 'in.mp3', 'out.mp4',
    25, 1, ckMP3, Err) then
    WriteLn('mux failed: ', Err);
end;
```

需要逐帧写入时使用 `TContainerWriter`：`SetVideoTrack(ckH264, W, H, FPSNum, FPSDen, CodecPrivate)`
→ `SetAudioTrackMP3(44100, 2, 128)` → `AddVideoFrame` / `AddAudioFrame` → `Finish`。

### 3.4 播放器与流媒体

- 播放器：`TContainerPlayer.OpenFile` → `Play` / `Pause` / `Seek` / `SetVolume` → `Stop`，
  视频帧从 `CurrentFrame` 取 `TMRaster`，音频由 `Z.MiniAudio.Device` 输出。
- 流媒体：`MediaKit.RTSP.TRTSPClient` 与 `MediaKit.RTMP.TRtmpClient` 提供 `Pull` / `Push`，
  帧源与帧汇使用 `MediaKit.Stream` 的 `TContainerFileSource` / `TContainerStreamSink`。
  完整可运行范式见 `demo/_181_MediaKit_StreamLab`。

## 4. 构建与三台演示

```powershell
pmmake demo\pmmake.pms --dry-run
pmmake demo\pmmake.pms --build --mode=Release
```

三台演示（均为 Lazarus/FPC 工程，只依赖 `src` 与 `dep`，细节见 [`demo/README.md`](demo/README.md)）：

| 演示 | 用途 | 点击路径 | `-smoke` 结果 |
|---|---|---|---|
| `_179_MediaKit_EncodeLab` | H.264/H.265 + MP3 封装为 MP4 / MKV 并探针 | 选素材 → `Encode MP4 (H.264 + MP3)` / `Encode MKV (H.265 + MP3)` → `Probe Outputs` | pass=4 fail=0 |
| `_180_MediaKit_MoviePlayer` | 原生 MP4/MKV 播放（H.264/H.265 + 四种音频，音频主时钟同步） | `Movie` 选片 → `Open` → `Play` → 拖 `Seek`/`Volume` → `Stop` | pass=32 fail=0 |
| `_181_MediaKit_StreamLab` | RTSP / RTMP 推流拉流自测与互操作 | 选 `Protocol` 与 `Mode` → 选内置 `File` → 设 `Port`/`URL` → `Start` / `Stop` | pass=4 fail=0 |

本轮（2026-12-20）在 FPC 3.2.2 Win64 / Release 下重新导出并完成改名前基线 + 改名后复验，
两次构建均 3/3 成功，`-smoke` 结果与上表一致。素材文件（`*_h264.h264`、`*_h265.h265`、`*_mp3.mp3`、
测试影片）由演示与库 API 在 exe 同目录生成，不随仓库提交。

## 5. 状态、验证与已知边界

**已验证（2026-12-20，FPC 3.2.2 Win64，Release）**

- CodeBuilder 导出：`rules used 11, files selected 467, files copied 192, files excluded 3,
  files patched 274, directives bad 0, errors 0, RESULT: SUCCESS`；
- PRP 改名 `Z.MediaKit.*` → `MediaKit.*`：重建后 3 台 demo 编译 3/3、`-smoke` 4/0、32/0、4/0；
- 许可合规改造（AES/Int128 替换、许可头、GPL 许可文件）后再次全量构建与三台烟测通过；
- 仓库内 `src/`、`demo/` 已无 `Z.MediaKit` / `Z.MediaKit.*` 旧命名引用。

**边界与未覆盖**

- 本轮未在 Delphi 编译器下重新编译（`.lpi` 为 FPC/Lazarus 工程；Delphi 工程按 `pmmake.pms`
  约定为 `emitpaths=off` 仅保留标准设置，可由用户自建）；
- `dep/` 只包含编译闭包用到的 MiniAudio 18/36 个单元（播放器所需子集），完整 MiniAudio 栈见
  `MiniAudioPortPascal` 仓库；
- 播放器采用“先解码视频轨道到帧序列再按时钟播放”的模型，只面向常规分辨率的本地影片与自测素材；
- RTSP/RTMP 为客户端实现（Pull + Push），不含服务端监听/推流源实现（演示里的 Serve 模式是自测桩）；
- 媒体容器聚焦 MP4 / MKV / FLAC，未实现 TS、WebM、MOV 等；H.265 编码为 intra-IRAP 子集，
  不追求与 x265 完全等价；
- 仓库只做 Windows x64 实编译验证，Linux/macOS 的 MiniAudio 后端单元随 `dep/` 带入但未在 CI 上验证。

## 相关项目：Z 系音视频技术体系

Z 系音视频技术体系由**音视频应用框架**、**基础视频支持库**和**基础音频支持库**组成。各仓库之间**没有强制代码依赖**，都能单独复制使用；但在技术体系上它们同属一个整体，由上层应用框架把编解码库集结成一套完整的纯 Pascal 媒体栈。

- **音视频应用框架（上层，集结编解码库）**
  - **[Z-MediaKit](https://github.com/PassByYou888/Z-MediaKit)** —— 纯 Pascal 音视频容器、播放与流媒体框架：原生完成 MP4 / MKV / FLAC 的封装与解封装，调度 H.264 / H.265 视频编解码与 MP3 / AAC / FLAC / Opus 音频编解码（在 `dep/` 中以 `Z.*` 原名随库提供），支持 RTSP / RTMP 推流拉流和以音频为主时钟的原生播放器。
  - **[MiniAudioPortPascal](https://github.com/PassByYou888/MiniAudioPortPascal)** —— 应用级 Pascal 音频框架：把 MP3 / AAC / FLAC / Opus 四个基础音频编解码库（以 `MA.MP3.*` / `MA.AAC.*` / `MA.FLAC.*` / `MA.Opus.*` 形态）连同 MiniAudio 引擎、播放与采集、混音和空间音效集结为一套统一的 `MA.*` 音频栈。
- **基础视频支持库（视频编解码，独立仓库）**
  - **[Z-H264](https://github.com/PassByYou888/Z-H264)** —— 纯 Pascal H.264 Baseline 编解码库：Annex-B 裸流读写门面、片级并行多线程编码、多线程解码、Win64 x64 SIMD，GPL-3.0-or-later。
  - **[Z-H265](https://github.com/PassByYou888/Z-H265)** —— 纯 Pascal H.265/HEVC 帧内 IRAP 编解码库：Annex-B 裸流读写门面、16x16 CTB 帧内编码与解码、片级并行多线程和帧级批解码、Win64 x64 SIMD，GPL-3.0-or-later。
- **基础音频支持库（音频编解码，四个库互不依赖）**
  - **[Z-MP3](https://github.com/PassByYou888/Z-MP3)** —— 独立的纯 Pascal MP3 编解码库（MPEG-1 Layer III 编码器 + 解码器，支持 WAV / ID3 / Xing-LAME）。
  - **[Z-AAC](https://github.com/PassByYou888/Z-AAC)** —— 独立的纯 Pascal AAC-LC 编解码库（支持 ADTS / M4A / WAV 读写）。
  - **[Z-Flac](https://github.com/PassByYou888/Z-Flac)** —— 独立的纯 Pascal 原生 FLAC 编解码库。
  - **[Z-Opus](https://github.com/PassByYou888/Z-Opus)** —— 独立的纯 Pascal Opus（CELT-only）与 Ogg Opus 编解码库。
- **构建工具**：**[Z-PasMake / pmmake](https://github.com/PassByYou888/Z-PasMake)** —— 上述仓库的演示工程统一由 pmmake 生成与构建。

**本仓库在体系中的位置**：本仓库（Z-MediaKit）是音视频方向的**应用框架**，把**基础视频支持库** [Z-H264](https://github.com/PassByYou888/Z-H264)（`Z.h264.*`）、[Z-H265](https://github.com/PassByYou888/Z-H265)（`Z.h265.*`）与**基础音频支持库** [Z-MP3](https://github.com/PassByYou888/Z-MP3)（`Z.MP3.*`）、[Z-AAC](https://github.com/PassByYou888/Z-AAC)（`Z.AAC.*`）、[Z-Flac](https://github.com/PassByYou888/Z-Flac)（`Z.FLAC.*`）、[Z-Opus](https://github.com/PassByYou888/Z-Opus)（`Z.Opus.*`）连同 MiniAudio 播放子集（完整的音频应用框架见 [MiniAudioPortPascal](https://github.com/PassByYou888/MiniAudioPortPascal)）集结在 `dep/` 中，再叠加自己的 MP4 / MKV / FLAC 容器、原生播放器与 RTSP / RTMP 推拉流，形成完整的纯 Pascal 音视频体系。上游各库仍是可独立使用的仓库，本仓库不改变它们的独立性。

## 6. 授权与法律风险自评清单

**算法与著作权**

- [x] `src/`、`demo/`、`source-data/` 与文档为作者原创，根许可 **GPL-3.0-or-later**；
- [x] `dep/Z.AES.pas`、`dep/Z.Int128.pas` 已替换为独立编写的洁净实现（与 Z-H265 整改一致），
      不再包含来源未附许可的旧代码；
- [x] 逐文件列出了第三方派生组件：FFmpeg HEVC 派生（LGPL-2.1-or-later）、Fev/Z-H264
      （GPL-3.0-or-later）、libopus 1.5.2 移植（BSD-3-Clause）、miniaudio 移植（上游
      Unlicense/MIT-0）、AGG 2.4、pascal_jls（MIT）、CharLS（BSD-3-Clause）、JsonDataObjects（MIT）、
      mbed TLS Blowfish（Apache-2.0）、IJG、libwebp（BSD-3-Clause）、FastMD5（MPL-2.0 或
      LGPL-3.0-or-later），见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)；
- [x] 第三方许可全文位于 [`LICENSES/`](LICENSES/)；兼容性：以上许可均与 GPL-3.0-or-later 兼容；
- [ ] **未完全核实**：`dep/` 内置位图字体资源（`MemoryRaster_DefaultFont.RES` 等）原始字体许可
      未留档；`Z.Cipher.imp_TSerpent.inc` 的 Serpent 参考实现无单独许可声明。商业发布前建议补齐/
      替换（详见 THIRD_PARTY_NOTICES.md 第 2 节）。

**专利**

- H.264/AVC、H.265/HEVC、AAC、MP3 可能涉及独立专利池/专利权人（Access Advance、Via LA 等）；
  GPL 仅涉及著作权，**不授予任何专利许可**，作者不对商业分发提供 FTO 或专利保证；
- FLAC 与 Opus 设计为免版税开放标准，但专利具有地域性和时效性，亦不作绝对保证。

**外部依赖**

- [x] 本仓库不包含 FFmpeg 源码或二进制，不包含任何 x265 源码；对 FFmpeg/x265 的名称引用
      仅用于格式兼容与测试对比；
- [x] 除 `dep/` 所列组件外无其他第三方代码；`source-data/` 中保留的机器绝对路径仅为审计信息，
      不含可达凭证或私有服务信息。

## 7. 截图

| EncodeLab | MoviePlayer | StreamLab |
|---|---|---|
| ![EncodeLab](demo/screenshots/_179_MediaKit_EncodeLab.jpg) | ![MoviePlayer](demo/screenshots/_180_MediaKit_MoviePlayer.jpg) | ![StreamLab](demo/screenshots/_181_MediaKit_StreamLab.jpg) |
| `_179_MediaKit_EncodeLab`：MP4/MKV 封装与探针（4/0） | `_180_MediaKit_MoviePlayer`：原生播放器（32/0） | `_181_MediaKit_StreamLab`：RTSP/RTMP 推拉流（4/0） |

## 8. 作者与相关链接

- 作者：老张（PassByYou888），2026
- 同系已开源仓库（Z 系音视频技术体系）：[Z-H264](https://github.com/PassByYou888/Z-H264)、[Z-H265](https://github.com/PassByYou888/Z-H265)、[Z-MP3](https://github.com/PassByYou888/Z-MP3)、[Z-AAC](https://github.com/PassByYou888/Z-AAC)、[Z-Flac](https://github.com/PassByYou888/Z-Flac)、[Z-Opus](https://github.com/PassByYou888/Z-Opus)、[MiniAudioPortPascal](https://github.com/PassByYou888/MiniAudioPortPascal)
- 许可与第三方说明：[`LICENSE`](LICENSE) · [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) · [`LICENSES/`](LICENSES/)