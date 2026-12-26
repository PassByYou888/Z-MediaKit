# Z-MediaKit 许可协议统一说明

> 适用项目：`Z-MediaKit`（GitHub：`PassByYou888/Z-MediaKit`）
> 规范版本：Z 系 GitHub 开源项目《许可协议统一规范》v1.0（2026-12-21）
> 整理基线：`main` 分支提交 `a212d73`（整理前 HEAD）；本文件只汇总许可事实，不替代根 `LICENSE` 与第三方许可原文，也不构成法律意见。

## 1. 结论速览

- 项目定位：Object Pascal 媒体播放、封装与渲染集成层（媒体中心 + OpenGL 实验台 + FFmpeg 适配）
- 根许可：**GPL-3.0-or-later**
- SPDX 标识：`GPL-3.0-or-later`
- 版权归属：Copyright (C) 2026 老张（PassByYou888）；第三方版权归各权利人
- 根许可全文：`LICENSE`（完整 GPLv3 全文）
- 第三方材料登记：`THIRD_PARTY_NOTICES.md` 逐项清单 + `LICENSES/` 许可全文
- 许可结构：GPL-3.0-or-later 主许可 + 第三方与同作者音视频组件原许可（已登记）
- 商业分发关注度：**中**。第三方已登记并附全文，AES 已洁净替换；`Z.Int128` 历史来源未清、FFmpeg 动态库与编解码专利需自行合规。

## 2. 原创部分与许可范围

`src/`、`demo/`、`source-data/` 与文档为作者原创（其中 `src/MediaKit.GIF.*` 5 个纯 Pascal GIF 编解码单元来自同作者 Z-GIF 项目，GPL-3.0-or-later）；`dep/` 为编译与演示所需的依赖闭包，混合了作者原创单元、同作者音视频组件（Z-MP3、Z-AAC、Z-Flac、Z-Opus、Z-H264、Z-H265）与第三方组件。

## 3. 第三方组件与派生来源

- 同作者音视频组件：Z-MP3、Z-AAC、Z-Flac、Z-Opus（含 libopus 1.5.2 BSD-3-Clause 移植）、Z-H264（含 Fev H.264 GPLv3-or-later 来源）、Z-H265（含 FFmpeg LGPL-2.1-or-later 派生）。
- 图形与图像闭包：AGG 2.4 / AggPasMod、pascal_jls（MIT）、CharLS 参考（BSD-3-Clause）、IJG JPEG、libwebp 派生（BSD-3-Clause，Google）。
- 基础组件：JsonDataObjects（MIT）、mbed TLS Blowfish（Apache-2.0）、MD5 汇编（MPL-2.0 或 LGPL-3.0-or-later）、MiniAudio 0.11.26（Unlicense / MIT-0）、libopus（BSD-3-Clause）。
- `dep/Z.FFMPEG.*.pas`/`.inc` 是作者按 FFmpeg 9.0.2 公共 C ABI 整理的 Pascal 动态绑定（LGPL-2.1-or-later）；FFmpeg 共享库由用户从 `FFMPEG-9.0.2-ForPascal` Releases 另行下载，不随仓库分发。
- `dep/Z.AES.pas` 已采用洁净实现；`dep/Z.Int128.pas` 仍保留 eStreamSoftware/delphi-int128 历史来源注释，列为残余风险。

## 4. 非代码资产、预编译产物与外部依赖

- `dep/` 中内置字体、`miniaudio`、libopus 等按 `LICENSES/` 各全文；演示截图与测试媒体为自包含生成。
- 不随仓 FFmpeg 二进制或原生源码；FFmpeg 9.0.2 win64 full build 只用于外部实测。

## 5. 专利、标准与名称

- H.264/AVC、H.265/HEVC、AAC、MP3 等涉及独立专利许可体系；GPL 只涉及版权，不授予专利许可。
- 商业分发编解码器或播放器前需自行做专利评估。

## 6. 分发义务与使用前自评

- 分发源码或二进制前：保留 `LICENSE`、版权声明与源文件头归属；随分发附带仓库现有 `THIRD_PARTY_NOTICES.md` 与 `LICENSES/` 中的第三方声明与全文。如项目为 GPL 许可，须按 GPLv3 提供对应源码并沿用同一许可。
- 修改第三方文件时：保留原版权头与许可声明，并注明修改内容与日期。
- 商业分发、闭源集成、应用商店或硬件内置前：逐项核对第 3、4、5 节的第三方条款与专利状态；GPL 项目不得把衍生作品改为闭源专有许可。
- 不接受任一残余风险时：先替换相关组件或取得授权，否则不要使用或分发。

## 7. 残余风险与待办

- `dep/Z.Int128.pas` 历史来源与许可未闭合。
- `MediaKit.FFmpeg` 与 `_191_MediaKit_OpenGLRenderLab` 仅在 FPC 3.2.2 Win64 + FFmpeg 9.0.2 win64 full build 实测；其他平台预编译包只完成结构验证。
- OpenGL 预览本机为软件光栅（GDI Generic），不承诺 GPU 加速性能。
- Delphi FMX 四个绘制接口单元仅编译通过；`.lpi` 实验台未在 Delphi 下重建。

## 8. 维护规则

- 根 `LICENSE` 是根许可的唯一权威文本；本文件只做汇总，冲突时以根许可与第三方原文为准。
- 新增或升级第三方代码、资源、预编译产物时，同步更新 `THIRD_PARTY_NOTICES.md`、`LICENSES/`、源文件头与本文件。
- 第三方许可不得被根许可覆盖或重写；不得删除上游版权头与许可文本。
- 修改本文件须更新整理日期与基线提交。

## 9. 声明

本文件不构成法律意见，不提供专利 FTO 分析，也不构成权利无瑕疵担保。采用前请按自身使用场景核对全部许可原文；有商业或合规疑问时咨询专业律师。
