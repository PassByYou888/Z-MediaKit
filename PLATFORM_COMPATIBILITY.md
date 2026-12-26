# Z-MediaKit 平台、编译器与兼容性统一规范

> 适用项目：`Z-MediaKit`（GitHub：`PassByYou888/Z-MediaKit`）
> 规范版本：Z 系 GitHub 开源项目《平台与编译器兼容性统一规范》v1.0（2026-12-21）
> 整理基线：`main` 分支提交 `a212d73`（整理前 HEAD）；证据来自仓库 README、`docs/`、`THIRD_PARTY_NOTICES.md` 与本次文件扫描。

## 1. 规范摘要

- 项目定位：Object Pascal 媒体播放、封装与渲染集成层（媒体中心 + OpenGL 实验台 + FFmpeg 适配）
- 实现语言：Object Pascal（FPC/Lazarus 为主；部分 FMX 接口用 Delphi 13 编译）
- 已验证平台与编译器：见第 3 节（只列仓库有记录者）。
- 源码设计或可移植目标：1 条，见第 4 节。
- 明确不支持或未实测：2 条，见第 4 节。
- 统一结论：Windows x64 上 FPC 3.2.2 14/14 实验台编译与 smoke 通过；Delphi 13 仅 FMX 4 单元编译；GIF 编解码单元另在 Delphi 37 dcc64+dcc32 与 Linux x86_64 FPC 3.2.2 通过（2026-12-27）；其他平台未验证。

## 2. 兼容性分级图例

- L1 运行级验证：已在目标 OS/CPU 上编译并实际运行测试、演示或自测通过。
- L2 编译级验证：已在目标 OS/CPU 上编译链接通过，但未运行或仅少量运行。
- L3 源码可用、未记录实测：源码或构建脚本面向该目标，但仓库内没有可核实的构建/运行记录；对外不宣称已支持。
- L4 明确不支持/不适用：编译期拒绝、文档明确不支持或不在项目职责范围。

## 3. 已验证环境

- Windows x64，FPC 3.2.2 Win64 / Release（2026-12-20 基线）：13/13 实验台编译成功；`-smoke` 全部通过（3 台核心台 4/0、32/0、4/0；9 台自包含台合计 135 项通过、0 失败；`_191_MediaKit_OpenGLRenderLab` 17/0）。
- Windows x64，FPC 3.2.2 Win64 / Release（2026-12-27，GIF 合并后）：14/14 实验台（新增 `_192_MediaKit_GIFLab`）编译成功，`_192` `-smoke` 23/0；独立 Z-GIF 项目同一套 GIF 单元：Win FPC 41/41、Linux x86_64 FPC 3.2.2 29 PASS / 0 FAIL（3 项外部样本 SKIP）、Delphi 37 dcc64 + dcc32（pass=3 fail=0）。
- `_191` 完成 OpenGL 渲染→抓帧→FFmpeg 编码→MediaKit MP4 封装→FFmpeg 解码完整闭环（GL 抓帧 15 帧，MediaKit 探针读到 1 条 H.264 轨道、15 个样本）。
- Delphi 13 Win64 `dcc64`：FMX 四个绘制接口单元配合官方 Z 核心树编译通过（436,005 行，0 错误）；只编译，未用 Delphi 构建 `.lpi` 实验台。

## 4. 源码设计目标、未验证平台与不支持项

源码设计或可移植目标：

- 源码与绑定按跨平台编写；FFmpeg 绑定依赖目标系统提供 FFmpeg 9.0.2 共享库，其他平台预编译包仅结构验证。

未验证或明确不支持：

- Linux、macOS、Android 等（MediaKit 主套件）：未实测；仅结构验证的预编译包不等于运行支持。GIF 编解码单元本身已在 Linux x86_64 FPC 3.2.2 实测通过（见第 3 节）。
- Delphi 全量工程/实验台：未在 Delphi 下重建。

## 5. 编译器、语言模式与构建链

- 主验证编译器：FPC 3.2.2 + Lazarus 4.8（Win64 Release）。
- Delphi 13 Win64 `dcc64` 仅验证 FMX 4 个接口单元；使用 Delphi FMX 时需把官方 Z 核心源码与此接口一起加入搜索路径。

## 6. 运行时与外部依赖

- FFmpeg 9.0.2 共享库（仅 FFmpeg 适配与 `_191` 实测需要）；BASS 等不在本仓库。
- LCL/VCL/FMX 与 OpenGL（LCL 侧用 `OpenGLContext` 或 FMX 上下文）；MiniAudio 18/36 个单元子集随 `dep/`。

## 7. 兼容性边界与已知限制

- 播放器采用“先解码视频轨道到帧序列再按时钟播放”的模型，只面向常规分辨率的本地影片与自测素材。
- `dep/` 只包含编译闭包用到的 MiniAudio 18/36 个单元子集，完整 MiniAudio 栈见 MiniAudioPortPascal。
- 其他平台与 GPU 加速未验证。

## 8. 构建与验证入口

- Lazarus / FPC：在 `demo/` 各实验台目录用 lazbuild 或 IDE 构建 `.lpi`；主验证为 `-smoke` 自动烟测。
- FFmpeg 相关项目先下载 FFmpeg 9.0.2 win64 共享库并放入运行目录/搜索路径。
- Delphi：只按 README 说明编译 FMX 接口单元，不重建 `.lpi` 实验台。

## 9. 复核记录与维护规则

- 本文件整理日期：2026-12-21；整理前基线提交：`a212d73`。
- 本次整理只新增说明文档，不改动源码、工程文件或构建脚本，不把 L2/L3 结论升级为运行级验证。
- 若在目标平台完成真实运行验证，请补充：OS 与版本、CPU 架构、编译器与版本、构建命令、运行或自测结果、日期，再把相应目标从 L2/L3 上调。
- 新增目标平台、编译器版本或条件编译分支时，须同步更新本文件与 README；若只记录理论可移植性，必须明确标注 L3 而非“已支持”。
