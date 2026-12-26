# demo — 十四台 MediaKit 实验台（Lazarus / Free Pascal）

十四台演示都只依赖仓库内的 `..\src`、`..\dep` 与 `demo\_common`，不需要安装任何第三方组件。
其中 `_179`～`_181` 是原有的三台核心实验台（读取 exe 同目录素材），`_182`～`_190` 与 `_192` 是十台
自包含实验台（运行时由 `_common\MediaKitDemoMedia.pas` 或实验台自身即时生成合成音视频 / 光栅素材），`_191` 是
OpenGL 渲染→FFmpeg 9.0.2 编码→MediaKit 封装→FFmpeg 解码实验台（需要 FFmpeg 动态库）。

所有窗口正文不小于 12pt，窗口顶部固定显示 **PURPOSE**（用途）与 **CLICK PATH**（点击路径）。

## 构建

```powershell
# 在仓库根目录执行（pmmake 为仓库外工具，按 PATH 调用即可）
pmmake demo\pmmake.pms --dry-run
pmmake demo\pmmake.pms --build --mode=Release
```

`pmmake.pms` 会自动发现十四台 demo 的 `.lpr`：缺少 `.lpi` 时生成、已有 `.lpi` 时校正，并用
`lazbuild` 构建；产物放在 `demo\Binary\`，单元中间文件放在 `demo\Temp\dcu\`（两者都已 gitignore）。
也可以单独用 `lazbuild` 构建某个 `.lpi`。

本仓库提交源码、窗体、`.lpi` 与 pmmake 配置；Delphi 用户可在各 demo 目录直接新建 `.dpr` 工程并加入
`..\..\src`、`..\..\dep`、`..\_common` 搜索路径。

## 目录说明

- `pmmake.pms`：十四台 demo 的统一构建脚本。
- `_common/`：共享界面外壳 `MediaKitDemoBase.pas`（统一布局、日志、日志落盘、截图与自测计数）与合成素材生成器 `MediaKitDemoMedia.pas`（用正弦音和移动色块生成 MP4/MKV/FLAC）。
- `_179_MediaKit_EncodeLab/`：封装实验台（`.lpr/.lpi/.lfm/.pas`）。
- `_180_MediaKit_MoviePlayer/`：原生播放器（`.lpr/.lpi/.lfm/.pas`）。
- `_181_MediaKit_StreamLab/`：流媒体实验台（`.lpr/.lpi/.lfm/.pas`）。
- `_182_MediaKit_FormatAtlas/` ～ `_190_MediaKit_QualityLadderLab/`：九台自包含实验台（`.lpr/.lpi/.pas`，界面由共享外壳在代码中创建）。
- `_191_MediaKit_OpenGLRenderLab/`：OpenGL 渲染→FFmpeg 编码实验台（`.lpr/.lpi/_Form.pas`，额外依赖 Lazarus 的 `LazOpenGLContext` 包；右侧为实时 OpenGL 预览，运行输出 `*_gl_ffmpeg.mp4` 与 `*_gl_frame0.png`）。
- `_192_MediaKit_GIFLab/`：纯 Pascal GIF 编解码实验台（`.lpr/.lpi/_Form.pas`，共享外壳 `MediaKitDemoBase`；右侧显示解码回读的第 0 帧，运行输出 `*_192_anim.gif` 与 `*_192_still.gif`）。
- `screenshots/`：十四张 q50 JPEG 窗口截图；每张都由对应 demo 的 `-smoke` 运行产生，原图为 exe 同目录 PNG。
- 每台运行日志写到 exe 同目录的 `*_run.log`，窗口截图写到 `*_screen.png`；`-smoke` 为无人工点击的自动自测开关。

## 三台核心实验台

- **`_179_MediaKit_EncodeLab`**
  - 用途：把 H.264/H.265 + MP3 码流封装成可播放的 MP4 / MKV。
  - 点击路径：选输入素材（exe 同目录）→ `Encode MP4 (H.264 + MP3)` / `Encode MKV (H.265 + MP3)` / `Encode Both` → `Probe Outputs`。
  - 自测：`-smoke` pass=4 fail=0（2026-12-20，FPC 3.2.2 Win64 / Release）。
  - 素材：需要 exe 同目录存在 `*_h264.h264`、`*_h265.h265`、`*_mp3.mp3`（由库 API 生成，不随仓库提交）。
- **`_180_MediaKit_MoviePlayer`**
  - 用途：纯 Pascal 播放 MP4/MKV（H.264/H.265 + MP3/AAC/FLAC/Opus，MiniAudio 出声，音频主时钟同步）。
  - 点击路径：`Movie` 下拉选片 → `Open` → `Play` → 拖动 `Seek` / `Volume` → `Stop`。
  - 自测：`-smoke` pass=32 fail=0。
  - 素材：需要 exe 同目录有测试 MP4/MKV 影片（不随仓库提交）。
- **`_181_MediaKit_StreamLab`**
  - 用途：纯 Pascal RTSP / RTMP 推流与拉流（H.264/H.265/AAC/MP3/FLAC/Opus）。
  - 点击路径：选 `Protocol` 与 `Mode` → 选内置 `File` → 设 `Port`（或 `URL`）→ `Start`；`Stop` 结束常驻 Serve。
  - 自测：`-smoke` pass=4 fail=0；启动时在 exe 同目录自建 4 份启动素材。

## 十台自包含实验台

- **`_182_MediaKit_FormatAtlas`**
  - 用途：浏览 FormatCenter 注册的 12 个媒体配置，验证扩展名/MIME 查找、8 种魔数探测与编解码能力矩阵。
  - 点击路径：`Run All Checks`（或 `Detect Magic Headers`）。
  - 自测：pass=9 fail=0。
- **`_183_MediaKit_NalToolkitLab`**
  - 用途：验证 MediaKit.Stream 的 Base64/Hex 往返、4 字节长度前缀 NAL 打包与拆分、H.264/H.265 NAL 分类和参数集提取。
  - 点击路径：`Run All Checks`（或 `Base64 / Hex Only`）。
  - 自测：pass=21 fail=0。
- **`_184_MediaKit_ContainerAnatomyLab`**
  - 用途：现场编码 H.264 + MP3 的 MP4，再用 `TContainerReader` 打印轨道元数据、采样计数、关键帧标志并回读首个样本。
  - 点击路径：`Run All Checks`。
  - 自测：pass=15 fail=0。
- **`_185_MediaKit_DemuxRoundtripLab`**
  - 用途：把合成 MP4 解封装成 H.264/MP3 裸流，校验 Annex-B 起始码与 SPS/PPS，再重封装为 MKV 并重读。
  - 点击路径：`Run All Checks`。
  - 自测：pass=14 fail=0。
- **`_186_MediaKit_StreamPipelineLab`**
  - 用途：用 `TContainerFileSource → TStreamSample → TContainerStreamSink` 把 MKV（H.265 + AAC）逐采样泵入 MP4，并校验采样数与 Rewind 后重读。
  - 点击路径：`Run All Checks`。
  - 自测：pass=19 fail=0。
- **`_187_MediaKit_AudioCodecMatrixLab`**
  - 用途：把同一条合成音分别编码为 MP3（MP4）、AAC（MKV）、FLAC（原生 `.flac`）和 Opus（MKV），逐一探针与回读。
  - 点击路径：`Run All Checks`。
  - 自测：pass=20 fail=0。
- **`_188_MediaKit_RawMuxLab`**
  - 用途：先用 `ContainerDemuxFile` 得到裸流，再用 `ContainerMuxRawFilesEx`（显式 `ckMP3`）和 `ContainerMuxRawFiles`（自动探测）分别重建 MP4 与 MKV。
  - 点击路径：`Run All Checks`。
  - 自测：pass=15 fail=0。
- **`_189_MediaKit_BitstreamStatsLab`**
  - 用途：编码 H.264 + AAC 的 MP4，逐帧拆 NAL，统计帧大小最小/最大/平均、IDR/slice 数量，并检查 avcC 的 NAL 长度字段。
  - 点击路径：`Run All Checks`。
  - 自测：pass=13 fail=0。
- **`_190_MediaKit_QualityLadderLab`**
  - 用途：同一段 128x96 H.264 + MP3 分别以 QParam 22 / 30 / 38 编码，比较文件体积并验证高 QP 产物更小。
  - 点击路径：`Run All Checks`。
  - 自测：pass=9 fail=0。

- **`_192_MediaKit_GIFLab`**
  - 用途：用内置合成 6 帧动画通过 `MediaKit.GIF` 门面写出 GIF89a 动图与静态 GIF，回读全部帧逐像素比对，并验证 FormatCenter 的 `mffGIF` / `ckGIF` 注册、扩展名与 MIME 查找和能力矩阵；右侧预览解码回读的第 0 帧。
  - 点击路径：`Run All Checks`（或 `-smoke`）；运行输出 `*_192_anim.gif`（2,140 B）、`*_192_still.gif`（788 B）。
  - 自测：pass=23 fail=0。

- **`_191_MediaKit_OpenGLRenderLab`**
  - 用途：验证渲染→编码→封装→解码链路：`TDrawEngine_OpenGL` 呈现渐变+移动光条场景，`CaptureToRaster` 抓 GL 帧，FFmpeg 9.0.2 `libx264` 编 15 帧，MediaKit 封 MP4，探针校验后再由 FFmpeg 解码回 15 帧。
  - 点击路径：右侧实时 OpenGL 预览 → `Run All Checks`（或 `-smoke`）；输出 `*_gl_ffmpeg.mp4`、`*_gl_frame0.png`。
  - 自测：pass=17 fail=0（FPC 3.2.2 Win64 / Release，FFmpeg `9.0.2-full_build-www.gyan.dev`）。
  - 动态库：设置 `MEDIAKIT_FFMPEG_DIR`，或把 FFmpeg 9.0.2 的 `win64` 目录放到 exe 同级/上级 `ffmpeg` 目录。预编译包见 [FFMPEG-9.0.2-ForPascal Releases](https://github.com/PassByYou888/FFMPEG-9.0.2-ForPascal/releases)。

## 截图

每张截图都由对应 demo 的 `-smoke` 运行真实生成，原图为 PNG，此处提供 q50 JPEG 版本。

![EncodeLab](screenshots/_179_MediaKit_EncodeLab.jpg)

`_179_MediaKit_EncodeLab`：封装实验台，MP4/MKV 封装与探针（4/0）。

![MoviePlayer](screenshots/_180_MediaKit_MoviePlayer.jpg)

`_180_MediaKit_MoviePlayer`：原生播放器，打开、播放、定位、音量与停止（32/0）。

![StreamLab](screenshots/_181_MediaKit_StreamLab.jpg)

`_181_MediaKit_StreamLab`：流媒体实验台，RTSP/RTMP 推拉流闭环（4/0）。

![FormatAtlas](screenshots/_182_MediaKit_FormatAtlas.jpg)

`_182_MediaKit_FormatAtlas`：格式中心注册表、查找、魔数探测与能力矩阵（9/0）。

![NalToolkitLab](screenshots/_183_MediaKit_NalToolkitLab.jpg)

`_183_MediaKit_NalToolkitLab`：Base64/Hex、NAL 打包拆分与 H.264/H.265 参数提取（21/0）。

![ContainerAnatomyLab](screenshots/_184_MediaKit_ContainerAnatomyLab.jpg)

`_184_MediaKit_ContainerAnatomyLab`：MP4 轨道元数据、关键帧与采样回读（15/0）。

![DemuxRoundtripLab](screenshots/_185_MediaKit_DemuxRoundtripLab.jpg)

`_185_MediaKit_DemuxRoundtripLab`：解封装裸流校验并重封装为 MKV（14/0）。

![StreamPipelineLab](screenshots/_186_MediaKit_StreamPipelineLab.jpg)

`_186_MediaKit_StreamPipelineLab`：MKV 到 MP4 的帧源/帧汇管线（19/0）。

![AudioCodecMatrixLab](screenshots/_187_MediaKit_AudioCodecMatrixLab.jpg)

`_187_MediaKit_AudioCodecMatrixLab`：MP3/AAC/FLAC/Opus 四路音频编码（20/0）。

![RawMuxLab](screenshots/_188_MediaKit_RawMuxLab.jpg)

`_188_MediaKit_RawMuxLab`：裸流重封装的两个入口与自动音频探测（15/0）。

![BitstreamStatsLab](screenshots/_189_MediaKit_BitstreamStatsLab.jpg)

`_189_MediaKit_BitstreamStatsLab`：H.264 样本 NAL 类型直方图与帧大小统计（13/0）。

![QualityLadderLab](screenshots/_190_MediaKit_QualityLadderLab.jpg)

`_190_MediaKit_QualityLadderLab`：QParam 22/30/38 的质量阶梯与体积对比（9/0）。

![OpenGLRenderLab](screenshots/_191_MediaKit_OpenGLRenderLab.jpg)

`_191_MediaKit_OpenGLRenderLab`：OpenGL 渲染预览、抓帧、FFmpeg 9.0.2 编码与 MediaKit MP4 封装闭环（17/0）。

![GIFLab](screenshots/_192_MediaKit_GIFLab.jpg)

`_192_MediaKit_GIFLab`：纯 Pascal GIF87a/GIF89a 编解码、逐帧回读与格式中心接入（23/0）。

第三方与许可信息见仓库根目录 [`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md)。