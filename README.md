# Z-MediaKit

> **Z 系开源项目导航**：本项目属于 Z 系开源生态。项目入口 [zpascal.net/capability/mediakit-streamlab.html](https://zpascal.net/capability/mediakit-streamlab.html) · 能力与下载总览 [zpascal.net](https://zpascal.net/) · 桌面工作台 [Z-Studio](https://zpascal.net/zstudio.html) · 开源主页 [GitHub @PassByYou888](https://github.com/PassByYou888) · 问题反馈 [Issues](https://github.com/PassByYou888/Z-MediaKit/issues)

> 中文版：[README.md](README.md) | English version: [README_en.md](README_en.md)

> **开发理念：以人类为中心，借助 AI 的力量。** 老张的所有项目都坚持这一原则：离开 AI 之后，人类仍然可以胜任并接手现有的开发。例如，你现在使用一个仓库的代码继续开发，可以完全脱离 AI，依靠源码、文档和常规工程流程独立完成；AI 只是加速开发的力量，不是接手项目的门槛。

**Z-MediaKit 是一套纯 Pascal（Delphi / Free Pascal 双兼容）的音视频媒体容器、播放与流媒体库**：
原生完成 MP4 / MKV / FLAC 的封装与解封装，直接调度仓库内置的 H.264/H.265 视频编解码与
MP3/AAC/FLAC/Opus 音频编解码，支持 RTSP/RTMP 推流与拉流，并提供一个以音频为主时钟的
A/V 同步原生播放器。核心容器、播放与流媒体链路不依赖 FFmpeg；仓库另外提供可选的
FFmpeg 9.0.2 Pascal 绑定适配层和 LCL OpenGL / Delphi FMX 渲染接口。

- `src/` 是 MediaKit 本体，包含 20 个 `MediaKit.*` 单元（含可选的 `MediaKit.FFmpeg` 适配层与 5 个纯 Pascal GIF 编解码单元）
- `dep/` 是 Z 系依赖闭包，编译所需的第三方与同系源码（含 FFmpeg 9.0.2 绑定、LCL OpenGL 与 FMX 绘制接口）全部随仓库提供
- `demo/` 是 14 台可编译运行的 Lazarus 实验台，其中 10 台完全自包含、无需外部素材，另有 1 台 OpenGL 渲染→FFmpeg 编码实验台
- `source-data/` 保存 CodeBuilder 与 PRP 原始配置，供审计复现
- 许可：**GPL-3.0-or-later**（第三方组件归属见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)）
- 英文文档：[`README_en.md`](README_en.md) · 面向 AI 的摘要：[`llms.txt`](llms.txt)

---

## 1. 这个库做什么

- **容器封装**：写入 MP4 / MKV 以及原生 FLAC 文件，管理音视频轨道参数、sample 写入与 codec private 维护。主要单元：`MediaKit.Container`、`MediaKit.Container.Base`、`MediaKit.Container.MP4`、`MediaKit.Container.MKV`、`MediaKit.Container.FLAC`。
- **容器解封装**：读取 MP4 / MKV / FLAC，识别文件格式，按轨道和采样建立索引并生成探针描述。主要单元：`MediaKit.Container`、`MediaKit.Container.Types`。
- **编解码调度**：拆分 H.264 / H.265 Annex-B，解析 SPS/PPS/VPS，构造 AVCC/HEVCC/ADTS/OpusHead，在采样与码流之间互相转换；同时提供把光栅帧和 PCM 直接编码进容器的 `TContainerEncoder`。主要单元：`MediaKit.Container.Codec`、`MediaKit.Container.Encode`。
- **原生播放器**：播放 MP4/MKV，视频帧解码为 `TMRaster`，音频经 MiniAudio 输出，支持音频主时钟同步、Seek、暂停与音量控制。主要单元：`MediaKit.Player`。
- **流式传输**：提供帧源与帧汇抽象、Base64/Hex/NAL 打包工具，以及 RTSP 客户端（OPTIONS/DESCRIBE/SETUP/PLAY/PAUSE/TEARDOWN、RTP 解包、TCP Interleaved）和 RTMP 客户端（handshake、chunk、AMF、publish/play）。主要单元：`MediaKit.Stream`、`MediaKit.RTSP`、`MediaKit.RTMP`、`MediaKit.Net`。
- **格式中心**：把扩展名、MIME、名称和文件头特征统一映射到 `TMediaFileFormat`，并提供编解码支持查询。主要单元：`MediaKit.FormatCenter`。
- **GIF 编解码**：纯 Pascal 实现的 GIF87a/GIF89a 编码与解码，覆盖 LZW 码流、全局/局部调色板、精确颜色与中位切分量 256 色量化、Floyd-Steinberg 抖动、透明索引、隔行、注释与 NETSCAPE2.0 循环、帧差分动画优化（delta 矩形裁剪 + 未变化像素透明化）以及逐帧合成，像素直接以 Z 光栅库的 `TMRaster` 交互。主要单元：`MediaKit.GIF`、`MediaKit.GIF.Types`、`MediaKit.GIF.LZW`、`MediaKit.GIF.Decoder`、`MediaKit.GIF.Encoder`。
- **FFmpeg 9.0.2 可选适配**：`MediaKit.FFmpeg` 提供 `TMediaKitFFmpegEncoder`（`TMRaster` 帧 → FFmpeg H.264 → MediaKit MP4 封装）、`TMediaKitFFmpegDecoder`（MP4 → `TMRaster` 帧）以及 `MediaKitFFmpegLoad` 动态库加载与诊断。FFmpeg 二进制不随仓库提交；各平台预编译包已作为本仓库 [Releases v1.0.0](https://github.com/PassByYou888/Z-MediaKit/releases/tag/v1.0.0) 的附件提供，也可到 [FFMPEG-9.0.2-ForPascal Releases](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal/releases) 获取。主要单元：`MediaKit.FFmpeg`。
- **渲染接口**：`dep/` 收纳 Lazarus/LCL OpenGL 呈现接口（`Z.DrawEngine.LCL.OpenGL`、`ZDrawEngineLCLOpenGL`）与 Delphi FMX 绘制接口（`Z.DrawEngine.FMX`、`SlowFMX`、`ControlBoxForFMX`、`FMXCharacterMapBuilder`），用于把自绘画面、纹理或控件截图接入编码输出链路。

原生音视频编解码能力来自同作者的独立库，仓库内以 `dep/`（`Z.MP3.*`、`Z.AAC.*`、`Z.FLAC.*`、`Z.Opus.*`、
`Z.h264.*`、`Z.h265.*`、`Z.MiniAudio.*`）形式提供并在 `MediaKit.Container.Codec` 中统一封装；
GIF 编解码直接内置在 `src/MediaKit.GIF.*` 中（依赖 `dep/` 的 Z 光栅库，无需任何外部库）。
FFmpeg 9.0.2 作为**可选外部运行时**接入：`Z.FFMPEG.*` 动态绑定源码在 `dep/` 中，运行时从 `prebuilt/<平台>` 目录加载 7 个共享库，不会静态链接或把 DLL 打进本库。

---

## 2. 仓库结构

- `src/`：MediaKit 本体，20 个 `MediaKit.*` 单元。其中 `MediaKit.Container*.pas` 负责容器读写、类型、编解码与编码辅助；`MediaKit.GIF*.pas` 是内置纯 Pascal GIF 编解码器；`MediaKit.FormatCenter.pas` 是格式中心；`MediaKit.Net.pas` 提供原生 Socket 与轮询基础；`MediaKit.Stream.pas` 提供帧源帧汇与流工具；`MediaKit.RTSP.pas` 与 `MediaKit.RTMP.pas` 是两种协议客户端；`MediaKit.Player.pas` 是原生 A/V 同步播放器；`MediaKit.FFmpeg.pas` 是 FFmpeg 9.0.2 编解码适配层。
- `dep/`：Z 系依赖闭包，保留 `Z.*` 原名。这里包含 Z 基础库（`Z.Core`、`Z.MemoryStream`、`Z.Json` 等）、光栅库（`Z.MemoryRaster`、`Z.Agg.*`、`Z.JLS.*` 等）、音频编解码（`Z.MP3.*`、`Z.AAC.*`、`Z.FLAC.*`、`Z.Opus.*`）与 `Z.MiniAudio.*`、视频编解码（`Z.h264.*`、`Z.h265.*` 及 Win64 SIMD `.obj`）、FFmpeg 9.0.2 动态绑定（`Z.FFMPEG.*.pas` / `.inc`），以及 LCL OpenGL 与 Delphi FMX 绘制接口。逐项说明见 [`dep/README.md`](dep/README.md)。
- `demo/`：14 台 Lazarus/FPC 实验台、统一构建脚本 `pmmake.pms`、共享界面与素材工具 `_common/`，以及 14 张 `screenshots/` 截图目录。
- `source-data/`：CodeBuilder 配置与 PRP 改名数据，供审计复现。
- `LICENSES/`：第三方许可全文；`THIRD_PARTY_NOTICES.md` 是逐文件第三方归属与许可说明；`LICENSE` 为 GPL-3.0-or-later。
- 根目录文档：`README.md`、`README_en.md`、`llms.txt`。

---

## 3. 快速开始

### 3.1 直接把源码加入工程

把 `src` 与 `dep` 同时加入单元搜索路径即可（仓库自带全部依赖，无需外部路径）：

```powershell
# Free Pascal 命令行示例
fpc -Mdelphi -Fu src -Fu dep -FE out your_program.dpr
```

Delphi：在工程选项的 Search path 中加入 `src;dep`；FPC/Lazarus：在 Other unit files 中加入
`src;dep`（`pmmake.pms` 已按相对路径配置好，`_common` 也已加入演示工程搜索路径）。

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
- 流媒体：`MediaKit.RTSP.TRTSPClient` 与 `MediaKit.RTMP.TRTmpClient` 提供 `Pull` / `Push`，
  帧源与帧汇使用 `MediaKit.Stream` 的 `TContainerFileSource` / `TContainerStreamSink`。
  完整可运行范式见 `demo/_181_MediaKit_StreamLab`。

---

## 4. 构建与十三台演示

```powershell
pmmake demo\pmmake.pms --dry-run
pmmake demo\pmmake.pms --build --mode=Release
```

也可以用 `lazbuild` 单独构建任意实验台，例如：

```powershell
lazbuild demo\_187_MediaKit_AudioCodecMatrixLab\_187_MediaKit_AudioCodecMatrixLab.lpi
```

14 台实验台均为 Lazarus/FPC 工程（`_191` 额外使用 `LazOpenGLContext` 包），只依赖 `src`、`dep` 与 `demo/_common`，全部界面正文不小于 12pt，
并在窗口顶部写明用途（PURPOSE）和点击路径（CLICK PATH）。每台都支持无人工点击的 `-smoke` 自测，
运行日志写到 exe 同目录的 `*_run.log`，窗口截图写到 `*_screen.png`。

### 4.1 核心实验台（3 台，需要预置素材）

- **`_179_MediaKit_EncodeLab`**：把 H.264/H.265 + MP3 裸流封装成可播放的 MP4 / MKV 并探针。点击路径：选输入素材（exe 同目录）→ `Encode MP4 (H.264 + MP3)` / `Encode MKV (H.265 + MP3)` / `Encode Both` → `Probe Outputs`。`-smoke`：pass=4 fail=0。输入素材 `*_h264.h264`、`*_h265.h265`、`*_mp3.mp3` 需放在 exe 同目录，不随仓库提交。
- **`_180_MediaKit_MoviePlayer`**：纯 Pascal 播放 MP4/MKV，覆盖 H.264/H.265 与 MP3/AAC/FLAC/Opus 四种音频，MiniAudio 出声，音频主时钟同步。点击路径：在 `Movie` 下拉选片 → `Open` → `Play` → 拖动 `Seek` / `Volume` → `Stop`。`-smoke`：pass=32 fail=0。影片需放在 exe 同目录，不随仓库提交。
- **`_181_MediaKit_StreamLab`**：纯 Pascal RTSP / RTMP 推流与拉流自测。点击路径：选 `Protocol` 与 `Mode` → 选内置 `File` → 设 `Port`（或 `URL`）→ `Start`；`Stop` 结束常驻 Serve。`-smoke`：pass=4 fail=0。启动时会在 exe 同目录自建 4 份启动素材。

### 4.2 容器与流工具实验台（10 台，全部自包含）

这 10 台在 `demo/_common/` 中共享同一套窗口外壳（`MediaKitDemoBase.pas`）与合成素材生成器
（`MediaKitDemoMedia.pas`）：运行时用内置正弦音和移动色块即时编码所需媒体，不依赖任何外部素材，
因此克隆仓库后直接构建即可运行。

- **`_182_MediaKit_FormatAtlas`**：浏览 FormatCenter 全部 12 个媒体配置，验证扩展名/MIME 查找、8 种文件头探测和编解码能力矩阵。点击路径：`Run All Checks`（或 `Detect Magic Headers`）。`-smoke`：pass=9 fail=0。
- **`_183_MediaKit_NalToolkitLab`**：验证 MediaKit.Stream 的 Base64/Hex 往返、4 字节长度前缀 NAL 打包与拆分、H.264/H.265 NAL 分类与参数集提取。点击路径：`Run All Checks`（或 `Base64 / Hex Only`）。`-smoke`：pass=21 fail=0。
- **`_184_MediaKit_ContainerAnatomyLab`**：现场编码一段 H.264 + MP3 的 MP4，再用 `TContainerReader` 打印轨道元数据、采样数、关键帧标志并回读首帧负载。点击路径：`Run All Checks`。`-smoke`：pass=15 fail=0。
- **`_185_MediaKit_DemuxRoundtripLab`**：把合成 MP4 解封装成 H.264/MP3 裸流，校验 Annex-B 起始码与 SPS/PPS，再重封装为 MKV 并重新打开。点击路径：`Run All Checks`。`-smoke`：pass=14 fail=0。
- **`_186_MediaKit_StreamPipelineLab`**：用 `TContainerFileSource → TStreamSample → TContainerStreamSink` 把 MKV（H.265 + AAC）逐采样泵入 MP4，并校验采样数与回退读取。点击路径：`Run All Checks`。`-smoke`：pass=19 fail=0。
- **`_187_MediaKit_AudioCodecMatrixLab`**：用同一条合成音分别编码 MP3（MP4）、AAC（MKV）、FLAC（原生 `.flac`）、Opus（MKV），逐一探针回读。点击路径：`Run All Checks`。`-smoke`：pass=20 fail=0。
- **`_188_MediaKit_RawMuxLab`**：解封装后分别用 `ContainerMuxRawFilesEx`（显式 `ckMP3`）和 `ContainerMuxRawFiles`（自动探测）重建 MP4 与 MKV。点击路径：`Run All Checks`。`-smoke`：pass=15 fail=0。
- **`_189_MediaKit_BitstreamStatsLab`**：编码 H.264 + AAC 的 MP4 后逐帧拆 NAL，统计帧大小最小/最大/平均、IDR/slice 数量及 avcC 中的 NAL 长度字段。点击路径：`Run All Checks`。`-smoke`：pass=13 fail=0。
- **`_190_MediaKit_QualityLadderLab`**：同一段 128x96 H.264 + MP3 分别以 QParam 22 / 30 / 38 编码，比较文件体积并验证高 QP 产物更小。点击路径：`Run All Checks`。`-smoke`：pass=9 fail=0。
- **`_192_MediaKit_GIFLab`**：用内置合成 6 帧动画通过 `MediaKit.GIF` 门面写出 GIF89a 动图与静态 GIF，回读全部帧逐像素比对，并验证 FormatCenter 的 `mffGIF` / `ckGIF` 注册、扩展名与 MIME 查找和能力矩阵；右侧显示解码回读的第 0 帧。点击路径：`Run All Checks`（或 `-smoke`）。`-smoke`：pass=23 fail=0。

### 4.3 OpenGL 渲染与 FFmpeg 9.0.2 实验台（1 台）

- **`_191_MediaKit_OpenGLRenderLab`**：验证“渲染→编码→封装→解码”完整链路：程序生成渐变+移动光条场景，经 `TDrawEngine_OpenGL` 在 LCL OpenGL 控件中呈现，`CaptureToRaster` 抓取 GL 帧缓冲，交给 `TMediaKitFFmpegEncoder` 用 FFmpeg 9.0.2 `libx264` 编码 15 帧，再由 MediaKit 封装成 MP4，由 `TContainerReader` 探针并用 `TMediaKitFFmpegDecoder` 解码回 15 帧 `TMRaster`。窗口右侧是实时 OpenGL 预览；运行时在 exe 同目录输出 `*_gl_ffmpeg.mp4`、`*_gl_frame0.png`。点击路径：`Run All Checks`（或 `-smoke`）。`-smoke`：pass=17 fail=0（需 FFmpeg 9.0.2 动态库；查找顺序见 `MediaKit.FFmpeg.pas`，可设 `MEDIAKIT_FFMPEG_DIR` 或把 `prebuilt/win64` 放到 exe 同级/上级的 `ffmpeg` 目录）。

更多构建、目录和逐台截图说明见 [`demo/README.md`](demo/README.md)。

### 4.4 GIF 合并验证（2026-12-27，FPC 3.2.2 Win64 / Release）

- `src/` 新增 5 个纯 Pascal GIF 单元（`MediaKit.GIF.Types/LZW/Decoder/Encoder` + 门面 `MediaKit.GIF`，共 2,640 代码行），`FormatCenter` 增加 `mffGIF`（第 12 个媒体配置），`Container.Types` 增加 `ckGIF`（`V_GIF`、`GIF ` FourCC、视频 codec 集合）。
- `_192_MediaKit_GIFLab` 编译并 `-smoke` 通过：pass=23 fail=0（6 帧动图与静态图写出、逐帧 0 像素差、`mffGIF`/`ckGIF` 检测与查询全部通过，输出 `_192_anim.gif` 2,140 B / `_192_still.gif` 788 B）。
- GIF 独立项目 Z-GIF 的同一套单元已通过 Win FPC 41/41、Linux FPC 3.2.2 29 PASS / 0 FAIL、Delphi 37 dcc64 与 dcc32 校验（pass=3 fail=0）。

### 4.5 本轮验证结果（2026-12-20，FPC 3.2.2 Win64 / Release）

- 13 台实验台全部编译成功（13/13，2026-12-20 基线；GIF 合并后 14/14，见 4.4）。
- `-smoke` 全部通过：3 台核心台为 4/0、32/0、4/0；9 台自包含台合计 135 项通过、0 失败；`_191_MediaKit_OpenGLRenderLab` 为 17/0（FFmpeg 版本 `9.0.2-full_build-www.gyan.dev`，GL 抓帧 15 帧，MediaKit 探针读到 1 条 H.264 轨道、15 个样本，FFmpeg 解码回 15 帧）。
- 新增的 9 台自包含实验台在本地临时目录从零运行，自动生成媒体、输出日志与窗口截图，不依赖仓库外素材。
- 修复 `MediaKit.FormatCenter` 的扩展名查找优先级：现在 `.mp4` 先命中规范扩展名 `mffMP4`，不会再被 `mffM4A` 的别名抢先匹配；`.m4a` 仍返回 `mffM4A`。
- `MediaKit.FFmpeg` 适配层通过独立的真实 DLL 烟测：`libx264` 编码 160x120@15fps 的 15 帧并封装 MP4，再由 FFmpeg 解码回 15 帧。
- LCL OpenGL 与 Delphi FMX 绘制接口源码已纳入 `dep/`；FMX 四个接口单元在 Delphi 13 Win64（`dcc64`）下配合官方 Z 核心树编译通过（436,005 行，0 错误）。

---

## 5. 状态、验证与已知边界

**已验证（2026-12-20，FPC 3.2.2 Win64，Release）**

- CodeBuilder 导出：`rules used 11, files selected 467, files copied 192, files excluded 3,
  files patched 274, directives bad 0, errors 0, RESULT: SUCCESS`；
- PRP 改名 `Z.MediaKit.*` → `MediaKit.*` 后重建通过，随后扩展为 13 台实验台并完成全量构建与烟测；
- 许可合规改造（AES/Int128 替换、许可头、GPL 许可文件）后再次全量构建与烟测通过；
- 仓库内 `src/`、`demo/` 已无 `Z.MediaKit` / `Z.MediaKit.*` 旧命名引用；
- 逐帧自包含的 9 台新实验台全部通过，其中 `_187` 覆盖 MP4/MKV/原生 FLAC 的四种音频编解码路径，`_182` 覆盖 FormatCenter 的全部配置与探测规则；
- FFmpeg 9.0.2 动态绑定（`Z.FFMPEG.*`）与适配层 `MediaKit.FFmpeg` 已接入并实测通过；`_191` 完成 OpenGL 渲染→抓帧→FFmpeg 编码→MediaKit MP4 封装→FFmpeg 解码的完整闭环（17/0）；FMX 四个绘制接口单元在 Delphi 13 下编译通过；
- GIF 编解码（2026-12-27）：`src/MediaKit.GIF.*` 5 个纯 Pascal 单元并入，`FormatCenter` / `Container.Types` 增加 `mffGIF` / `ckGIF`，`_192_MediaKit_GIFLab` 编译通过且 `-smoke` 23/0；独立 Z-GIF 项目通过 Win/Linux FPC 与 Delphi dcc64+dcc32 多平台测试。

**边界与未覆盖**

- `.lpi` 实验台为 FPC/Lazarus 工程，未在 Delphi 下重建；FMX 四个绘制接口单元已在 Delphi 13 Win64（`dcc64`）配合官方 Z 核心源码树编译通过，但 `dep/` 同时包含面向 FPC 的洁净实现（如 `Z.AES`），Delphi FMX 工程需把官方 Z 核心与此接口一起加入搜索路径；
- `MediaKit.FFmpeg` 与 `_191_MediaKit_OpenGLRenderLab` 目前只在 FPC 3.2.2 Win64 + FFmpeg 9.0.2 win64 full build 上实测；OpenGL 预览在本机为软件光栅（GDI Generic），不承诺 GPU 加速性能；其他平台预编译包仅完成结构验证；
- `dep/` 只包含编译闭包用到的 MiniAudio 18/36 个单元（播放器所需子集），完整 MiniAudio 栈见
  `MiniAudioPortPascal` 仓库；
- 播放器采用“先解码视频轨道到帧序列再按时钟播放”的模型，只面向常规分辨率的本地影片与自测素材；
- RTSP/RTMP 为客户端实现（Pull + Push），不含服务端监听/推流源实现（演示里的 Serve 模式是自测桩）；
- 媒体容器聚焦 MP4 / MKV / FLAC，未实现 TS、WebM、MOV 等；H.265 编码为 intra-IRAP 子集，
  不追求与 x265 完全等价；
- 仓库只做 Windows x64 实编译验证，Linux/macOS 的 MiniAudio 后端单元随 `dep/` 带入但未在 CI 上验证；
- 3 台核心实验台仍按原约定读取 exe 同目录素材；需要“一键零素材”演示时请使用 10 台自包含实验台。

---

## 6. 授权与法律风险自评清单

**算法与著作权**

- [x] `src/`、`demo/`、`source-data/` 与文档为作者原创，根许可 **GPL-3.0-or-later**；
- [!] `dep/Z.AES.pas` 已为独立编写的洁净实现；`dep/Z.Int128.pas` 仍保留“Based on https://github.com/eStreamSoftware/delphi-int128”的历史来源注释，尚未替换为洁净实现，列为残余归属风险（与 Z-H265 的替换状态不同；详见 `THIRD_PARTY_NOTICES.md`）；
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

- [x] 本仓库源码树不包含 FFmpeg 二进制或原生源码，也不包含任何 x265 源码；`dep/Z.FFMPEG.*` 是按 FFmpeg 9.0.2 公共 C ABI 整理的 Pascal 动态绑定（LGPL-2.1-or-later），运行期共享库可从
      [本仓库 Releases](https://github.com/PassByYou888/Z-MediaKit/releases/tag/v1.0.0) 或 [FFMPEG-9.0.2-ForPascal Releases](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal/releases) 获取；FFmpeg 预编译二进制为 GPL v3，不随仓库源码树分发；
- [x] 除 `dep/` 所列组件外无其他第三方代码；`source-data/` 中保留的机器绝对路径仅为审计信息，
      不含可达凭证或私有服务信息。

---

## 相关项目：Z 系音视频技术体系

Z 系音视频技术体系由**音视频应用框架**、**基础视频支持库**和**基础音频支持库**组成。各仓库之间**没有强制代码依赖**，都能单独复制使用；但在技术体系上它们同属一个整体，由上层应用框架把编解码库集结成一套完整的纯 Pascal 媒体栈。

- **音视频应用框架（上层，集结编解码库）**
  - **[Z-MediaKit](https://github.com/PassByYou888/Z-MediaKit)** —— 纯 Pascal 音视频容器、播放与流媒体框架：原生完成 MP4 / MKV / FLAC 的封装与解封装，调度 H.264 / H.265 视频编解码与 MP3 / AAC / FLAC / Opus 音频编解码（在 `dep/` 中以 `Z.*` 原名随库提供），支持 RTSP / RTMP 推流拉流和以音频为主时钟的原生播放器。
  - **[MiniAudioPortPascal](https://github.com/PassByYou888/MiniAudioPortPascal)** —— 应用级 Pascal 音频框架：把 MP3 / AAC / FLAC / Opus 四个基础音频编解码库（以 `MA.MP3.*` / `MA.AAC.*` / `MA.FLAC.*` / `MA.Opus.*` 形态）连同 MiniAudio 引擎、播放与采集、混音和空间音效集结为一套统一的 `MA.*` 音频栈。
- **基础视频支持库（视频编解码，独立仓库）**
  - **[Z-H264](https://github.com/PassByYou888/Z-H264)** —— 纯 Pascal H.264 Baseline 编解码库：Annex-B 裸流读写门面、片级并行多线程编码、多线程解码、Win64 x64 SIMD，GPL-3.0-or-later。
  - **[Z-H265](https://github.com/PassByYou888/Z-H265)** —— 纯 Pascal H.265/HEVC 帧内 IRAP 编解码库：Annex-B 裸流读写门面、16x16 CTB 帧内编码与解码、片级并行多线程和帧级批解码、Win64 x64 SIMD，GPL-3.0-or-later。
  - **[Z-GIF](https://github.com/PassByYou888/Z-GIF)** —— 纯 Pascal GIF87a/GIF89a 编解码库：完整 LZW、调色板量化与抖动、透明与隔行、delta 优化动画编码、逐帧合成、`TMRaster` 门面，3 台 LCL 实验台，GPL-3.0-or-later。
- **基础音频支持库（音频编解码，四个库互不依赖）**
  - **[Z-MP3](https://github.com/PassByYou888/Z-MP3)** —— 独立的纯 Pascal MP3 编解码库（MPEG-1 Layer III 编码器 + 解码器，支持 WAV / ID3 / Xing-LAME）。
  - **[Z-AAC](https://github.com/PassByYou888/Z-AAC)** —— 独立的纯 Pascal AAC-LC 编解码库（支持 ADTS / M4A / WAV 读写）。
  - **[Z-Flac](https://github.com/PassByYou888/Z-Flac)** —— 独立的纯 Pascal 原生 FLAC 编解码库。
  - **[Z-Opus](https://github.com/PassByYou888/Z-Opus)** —— 独立的纯 Pascal Opus（CELT-only）与 Ogg Opus 编解码库。
- **构建工具**：**[Z-PasMake / pmmake](https://github.com/PassByYou888/Z-PasMake)** —— 上述仓库的演示工程统一由 pmmake 生成与构建。
- **可选外部运行时**：**[FFMPEG-9.0.2-ForPascal](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal)** —— FFmpeg 9.0.2 的 Pascal 动态绑定、文档与十平台预编译共享库（Releases 下载）。Z-MediaKit 在 `dep/` 中随附该绑定，并通过 `MediaKit.FFmpeg` 接入渲染输出链路；不改变核心纯 Pascal 栈的独立性。

**本仓库在体系中的位置**：本仓库（Z-MediaKit）是音视频方向的**应用框架**，把**基础视频支持库** [Z-H264](https://github.com/PassByYou888/Z-H264)（`Z.h264.*`）、[Z-H265](https://github.com/PassByYou888/Z-H265)（`Z.h265.*`）、[Z-GIF](https://github.com/PassByYou888/Z-GIF)（`MediaKit.GIF.*` 内置于 `src/`）与**基础音频支持库** [Z-MP3](https://github.com/PassByYou888/Z-MP3)（`Z.MP3.*`）、[Z-AAC](https://github.com/PassByYou888/Z-AAC)（`Z.AAC.*`）、[Z-Flac](https://github.com/PassByYou888/Z-Flac)（`Z.FLAC.*`）、[Z-Opus](https://github.com/PassByYou888/Z-Opus)（`Z.Opus.*`）连同 MiniAudio 播放子集（完整的音频应用框架见 [MiniAudioPortPascal](https://github.com/PassByYou888/MiniAudioPortPascal)）集结在 `dep/` 中，再叠加自己的 MP4 / MKV / FLAC 容器、原生播放器与 RTSP / RTMP 推拉流，形成完整的纯 Pascal 音视频体系。上游各库仍是可独立使用的仓库，本仓库不改变它们的独立性。

---

## 技术体系构成

按项目源码文件归类：

- FFmpeg 与媒体播放体系（S15）
- H.264 视频编解码体系（S13）
- H.265 / HEVC 视频编解码体系（S14）
- 音频编解码与语音体系（S16）
- 渲染与图形体系（S09）
- 基础库体系（S01）

---

## 代码量统计

- 代码行（非空、非注释）：350,059 行
- 物理行：439,826 行
- 代码文件：518 个
- 语言构成：Pascal 348,659 行（99.6%）；ASM 1,166 行（0.3%）；Shell/Bat/PS 234 行（0.1%）
- 统计口径：代码行为非空且非注释行，不统计二进制、窗体与工程描述文件。

---

## AI 重生成成本假设估算

> 说明：本仓库代码不一定是全部由 AI 生成，很多可能由人工编写；以下仅为“如果本项目全部代码由 AI 从零重新生成”的假设性估算，不代表实际发生费用。价格按 2026 年 12 月 API 标价（1 美元 ≈ 7.1 元人民币）；假设白天工作（不使用 DeepSeek 夜间空闲折扣），按统计学估算，平均每个项目会失败 3 次以上；这里按 3 次失败保守计算（1 次成功 + 3 次失败重试，共 4 次尝试），每轮尝试按源码 token 的输入 5 倍、输出 2 倍计算，不含缓存与 Batch 折扣。
>
> 所有项目都不是凭空造出来的，而是在反反复复的失败、跌倒与重试中不断尝试做出来的，这也是 AI 智能体开发项目的常态。在智能体与 AI 时代普及之前，作者经常推翻自己的设计与架构；每一次推翻都是一次进步，每一次推翻也都是从头再来。大家可以从 ZServer4D，以及从 ZNet 到 ZNetV2 等项目的演进中看到这种蛛丝马迹。

- 源码规模：约 4,248,332 tokens（按 3.34 字符/token 抽样换算）
- 假设 token 消耗：输入约 84,966,640 tokens、输出约 33,986,656 tokens
- DeepSeek（deepseek-v4-pro 白天价）：约 ¥1,682（$237）
- Claude（Claude Sonnet 5.5/5.6）：约 ¥3,619（$510）
- GPT（GPT-6.2 Sol）：约 ¥3,619（$510）

---

## 7. 截图：14 台实验台全部实拍

所有截图均由对应实验台的 `-smoke` 运行真实生成，原图为 PNG，仓库内提供 q50 JPEG 版本。

### `_179_MediaKit_EncodeLab`：MP4/MKV 封装与探针（pass=4 fail=0）

![EncodeLab](demo/screenshots/_179_MediaKit_EncodeLab.jpg)

### `_180_MediaKit_MoviePlayer`：原生 A/V 同步播放器（pass=32 fail=0）

![MoviePlayer](demo/screenshots/_180_MediaKit_MoviePlayer.jpg)

### `_181_MediaKit_StreamLab`：RTSP/RTMP 推拉流（pass=4 fail=0）

![StreamLab](demo/screenshots/_181_MediaKit_StreamLab.jpg)

### `_182_MediaKit_FormatAtlas`：格式中心与魔数探测（pass=9 fail=0）

![FormatAtlas](demo/screenshots/_182_MediaKit_FormatAtlas.jpg)

### `_183_MediaKit_NalToolkitLab`：NAL 与字节工具（pass=21 fail=0）

![NalToolkitLab](demo/screenshots/_183_MediaKit_NalToolkitLab.jpg)

### `_184_MediaKit_ContainerAnatomyLab`：容器轨道与采样解剖（pass=15 fail=0）

![ContainerAnatomyLab](demo/screenshots/_184_MediaKit_ContainerAnatomyLab.jpg)

### `_185_MediaKit_DemuxRoundtripLab`：解封装与重封装往返（pass=14 fail=0）

![DemuxRoundtripLab](demo/screenshots/_185_MediaKit_DemuxRoundtripLab.jpg)

### `_186_MediaKit_StreamPipelineLab`：帧源到帧汇的流式泵（pass=19 fail=0）

![StreamPipelineLab](demo/screenshots/_186_MediaKit_StreamPipelineLab.jpg)

### `_187_MediaKit_AudioCodecMatrixLab`：四种音频编解码矩阵（pass=20 fail=0）

![AudioCodecMatrixLab](demo/screenshots/_187_MediaKit_AudioCodecMatrixLab.jpg)

### `_188_MediaKit_RawMuxLab`：裸流重封装双入口（pass=15 fail=0）

![RawMuxLab](demo/screenshots/_188_MediaKit_RawMuxLab.jpg)

### `_189_MediaKit_BitstreamStatsLab`：码流与 NAL 统计（pass=13 fail=0）

![BitstreamStatsLab](demo/screenshots/_189_MediaKit_BitstreamStatsLab.jpg)

### `_190_MediaKit_QualityLadderLab`：QParam 质量阶梯（pass=9 fail=0）

![QualityLadderLab](demo/screenshots/_190_MediaKit_QualityLadderLab.jpg)

### `_191_MediaKit_OpenGLRenderLab`：OpenGL 渲染→FFmpeg 编码→MediaKit MP4（pass=17 fail=0）

![OpenGLRenderLab](demo/screenshots/_191_MediaKit_OpenGLRenderLab.jpg)

### `_192_MediaKit_GIFLab`：纯 Pascal GIF 编码/解码与格式中心接入（pass=23 fail=0）

![GIFLab](demo/screenshots/_192_MediaKit_GIFLab.jpg)

---

## 8. 作者与相关链接

- 作者：老张（PassByYou888），2026
- 同系已开源仓库（Z 系音视频技术体系）：[Z-GIF](https://github.com/PassByYou888/Z-GIF)、[Z-H264](https://github.com/PassByYou888/Z-H264)、[Z-H265](https://github.com/PassByYou888/Z-H265)、[Z-MP3](https://github.com/PassByYou888/Z-MP3)、[Z-AAC](https://github.com/PassByYou888/Z-AAC)、[Z-Flac](https://github.com/PassByYou888/Z-Flac)、[Z-Opus](https://github.com/PassByYou888/Z-Opus)、[MiniAudioPortPascal](https://github.com/PassByYou888/MiniAudioPortPascal)
- 许可与第三方说明：[`LICENSE`](LICENSE) · [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) · [`LICENSES/`](LICENSES/)

<!-- ZMODELS:START -->
## 可用大模型（ModelScope PassByYou888）

本项目的本地大模型由 [PassByYou888](https://www.modelscope.cn/organization/PassByYou888) 托管在 ModelScope，共 4 个适用模型；每个模型在本项目中的作用、原始发源地（上游）、许可与下载命令见 [MODELS.md](MODELS.md)，网站存档见 [zpascal.net/models.html](https://zpascal.net/models.html)。

适用模型：`frcrn-ans-cirm-16k`、`zipformer-audio-tagging`、`speech-eres2netv2-sv-zh-cn-16k`、`speech-campplus-speaker-diarization-common`
<!-- ZMODELS:END -->
