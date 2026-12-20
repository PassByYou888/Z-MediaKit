# demo — 三台 MediaKit 实验台（Lazarus / Free Pascal）

三台演示都只依赖仓库内的 `..\src` 与 `..\dep`，不需要安装任何第三方组件。

## 构建

```powershell
# 在仓库根目录执行（pmmake 为仓库外工具，按 PATH 调用即可）
pmmake demo\pmmake.pms --dry-run
pmmake demo\pmmake.pms --build --mode=Release
```

`pmmake.pms` 会自动发现三台 demo 的 `.lpr`：缺少 `.lpi` 时生成、已有 `.lpi` 时校正，并用
`lazbuild` 构建；产物放在 `demo\Binary\`，单元中间文件放在 `demo\Temp\dcu\`（两者都已 gitignore）。

本仓库只提交源码、窗体与 pmmake 配置；构建后运行 `pmmake` 会在各 demo 目录生成 `.lpi`
（首次导出已生成并随仓库提交，重复构建时由 pmmake 校正）。Delphi 用户可在各 demo 目录直接新建
`.dpr` 工程并加入 `..\..\src`、`..\..\dep` 搜索路径。

## 三台 demo 一览

| 工程 | 用途 | 点击路径 | 自测（`-smoke`） |
|---|---|---|---|
| `_179_MediaKit_EncodeLab` | 把 H.264/H.265 + MP3 码流封装成可播放的 MP4 / MKV | 选输入素材（exe 同目录）→ `Encode MP4 (H.264 + MP3)` / `Encode MKV (H.265 + MP3)` / `Encode Both` → `Probe Outputs` | pass=4 fail=0 |
| `_180_MediaKit_MoviePlayer` | 纯 Pascal 播放 MP4/MKV（H.264/H.265 + MP3/AAC/FLAC/Opus，MiniAudio 出声，音频主时钟同步） | `Movie` 下拉选片 → `Open` → `Play` → 拖动 `Seek` / `Volume` → `Stop` | pass=32 fail=0 |
| `_181_MediaKit_StreamLab` | 纯 Pascal RTSP / RTMP 推流与拉流（H.264/H.265/AAC/MP3/FLAC/Opus） | 选 `Protocol` 与 `Mode` → 选内置 `File` → 设 `Port`（或 `URL`）→ `Start`；`Stop` 结束常驻 Serve | pass=4 fail=0 |

- 每台运行日志写到 exe 同目录的 `*_run.log`，窗口截图写到 `*_screen.png`。
- `-smoke` 为无人工点击的自动自测开关；上面的通过数是 2026-12-20 在 FPC 3.2.2 Win64 / Release 下实测结果。
- `_179` 需要 exe 同目录存在 `*_h264.h264`、`*_h265.h265`、`*_mp3.mp3` 素材（由库 API 生成，
  不随仓库提交）；`_180` 需要 exe 同目录有 MP4/MKV 影片（同样不随仓库提交）；
  `_181` 启动时会在 exe 同目录自建 4 份启动素材。

## 截图

每张截图都由对应 demo 的 `-smoke` 运行产生，原图为 PNG，此处提供 q50 JPEG 版本。

![EncodeLab](screenshots/_179_MediaKit_EncodeLab.jpg)

`_179_MediaKit_EncodeLab`：封装实验台完成 4 项烟测（MP4/MKV 封装 + 探针）。

![MoviePlayer](screenshots/_180_MediaKit_MoviePlayer.jpg)

`_180_MediaKit_MoviePlayer`：原生播放器 32 项烟测（打开、播放、定位、音量、停止）。

![StreamLab](screenshots/_181_MediaKit_StreamLab.jpg)

`_181_MediaKit_StreamLab`：流媒体实验台 4 项烟测（RTSP/RTMP 推拉流闭环）。

## 目录说明

| 路径 | 说明 |
|---|---|
| `pmmake.pms` | 三台 demo 的统一构建脚本 |
| `_179_MediaKit_EncodeLab/` | 封装实验台 `.lpr/.lpi/.lfm/.pas` |
| `_180_MediaKit_MoviePlayer/` | 播放器 `.lpr/.lpi/.lfm/.pas` |
| `_181_MediaKit_StreamLab/` | 流媒体实验台 `.lpr/.lpi/.lfm/.pas` |
| `screenshots/` | 三张 q50 JPEG 窗口截图 |

第三方与许可信息见仓库根目录 [`../THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md)。