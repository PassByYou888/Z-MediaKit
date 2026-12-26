# Z-MediaKit 可用大模型（ModelScope PassByYou888）

> 仓库：https://github.com/PassByYou888/Z-MediaKit ｜ 更新：2026-12-26 ｜ 适用模型：4 个
>
> 本文件由 Z 系通用大模型库存档同一数据源（zmodels.json）生成。网站存档：https://zpascal.net/models.html ｜ ModelScope 总档案：https://www.modelscope.cn/datasets/PassByYou888/z-model-library-archive

## 怎么用这份清单

- 本项目需要的大模型全部由 PassByYou888 托管在 ModelScope；下面逐个写明「在本项目中的作用」「原始发源地（上游）」「许可」与「下载命令」。
- 每个模型仓根目录的 ARCHIVE.md 是同一份单模型存档；总档案数据集为 PassByYou888/z-model-library-archive。
- 模型是可选后端 / 候选能力，本项目代码不强制绑定某一个模型；默认与候选口径见各条作用说明。

## 模型快速索引

- `frcrn-ans-cirm-16k` — 语音增强（55.3 MiB）
- `zipformer-audio-tagging` — 音频事件识别（65.2 MiB）
- `speech-eres2netv2-sv-zh-cn-16k` — 声纹识别（68.4 MiB）
- `speech-campplus-speaker-diarization-common` — 说话人日志（310.5 MiB）

## 模型清单与在本项目中的作用

### 1. FRCRN 语音降噪 16k（单麦含噪语音增强）

- ModelScope 仓库：[PassByYou888/frcrn-ans-cirm-16k](https://www.modelscope.cn/models/PassByYou888/frcrn-ans-cirm-16k)
- 在本项目的作用：音频预处理可选步骤：重采样 16k 单声道 → 降噪 → 交付识别或归档
- 模型作用（通用）：单麦克风 16k 采样率语音降噪 / 语音增强模型（FRCRN，CIRM 复数掩蔽目标）：输入含噪 wav，输出去噪后 wav；约 58 MB，CPU 可跑，适合放在 ASR 之前做前处理。
- 任务类型 / 批次：语音增强（Speech Enhancement） · 第 3 批 · 2 个文件 · 55.3 MiB
- 原始发源地（上游）：iic/speech_frcrn_ans_cirm_16k（FRCRN 语音降噪-单麦-16k） — https://www.modelscope.cn/models/iic/speech_frcrn_ans_cirm_16k
- 许可：Apache-2.0（可商用）
- 下载：`modelscope download --model PassByYou888/frcrn-ans-cirm-16k --local_dir ./models/frcrn-ans-cirm-16k`
- 单模型存档：https://www.modelscope.cn/models/PassByYou888/frcrn-ans-cirm-16k ｜ 模型仓 ARCHIVE.md ｜ 总档案 models/frcrn-ans-cirm-16k.md

### 2. Zipformer Audio Tagging（AudioSet 527 类音频事件识别）

- ModelScope 仓库：[PassByYou888/zipformer-audio-tagging](https://www.modelscope.cn/models/PassByYou888/zipformer-audio-tagging)
- 在本项目的作用：素材音频事件粗分类与检索标签（与 FFmpeg 抽取音轨配合）
- 模型作用（通用）：基于 Zipformer 的音频事件识别模型（AudioSet 527 类）：输入任意长度音频，输出 Top-K 事件标签及置信度；提供 model.int8.onnx（65 MiB，CPU 快）与 class_labels_indices.csv 标签表。
- 任务类型 / 批次：音频事件识别（Audio Event Tagging） · 第 3 批 · 2 个文件 · 65.2 MiB
- 原始发源地（上游）：k2-fsa/sherpa-onnx-zipformer-audio-tagging-2024-04-09 — https://www.modelscope.cn/models/k2-fsa/sherpa-onnx-zipformer-audio-tagging-2024-04-09
- 许可：Apache-2.0（可商用）
- 下载：`modelscope download --model PassByYou888/zipformer-audio-tagging --local_dir ./models/zipformer-audio-tagging`
- 单模型存档：https://www.modelscope.cn/models/PassByYou888/zipformer-audio-tagging ｜ 模型仓 ARCHIVE.md ｜ 总档案 models/zipformer-audio-tagging.md

### 3. ERes2NetV2 中文说话人确认 16k

- ModelScope 仓库：[PassByYou888/speech-eres2netv2-sv-zh-cn-16k](https://www.modelscope.cn/models/PassByYou888/speech-eres2netv2-sv-zh-cn-16k)
- 在本项目的作用：音频声纹比对组件
- 模型作用（通用）：阿里达摩院 3D-Speaker ERes2NetV2 中文通用说话人确认模型（约 68.4 MiB）：增强短时说话人识别，输入 16k 音频输出说话人嵌入；与 CAM++ 3D-Speaker 互补，用于声纹核验与聚类。
- 任务类型 / 批次：声纹识别（Speaker Verification） · 第 5 批 · 1 个文件 · 68.4 MiB
- 原始发源地（上游）：iic/speech_eres2netv2_sv_zh-cn_16k-common（ModelScope 上游官方 / 镜像仓） — https://www.modelscope.cn/models/iic/speech_eres2netv2_sv_zh-cn_16k-common
- 许可：Apache-2.0（可商用）
- 下载：`modelscope download --model PassByYou888/speech-eres2netv2-sv-zh-cn-16k --local_dir ./models/speech-eres2netv2-sv-zh-cn-16k`
- 单模型存档：https://www.modelscope.cn/models/PassByYou888/speech-eres2netv2-sv-zh-cn-16k ｜ 模型仓 ARCHIVE.md ｜ 总档案 models/speech-eres2netv2-sv-zh-cn-16k.md

### 4. CAM++ 说话人日志（多人对话角色区分）

- ModelScope 仓库：[PassByYou888/speech-campplus-speaker-diarization-common](https://www.modelscope.cn/models/PassByYou888/speech-campplus-speaker-diarization-common)
- 在本项目的作用：音视频对话角色区分组件
- 模型作用（通用）：阿里达摩院 CAM++ 说话人日志系统（约 325 MiB）：VAD + 分段 + CAM++ 声纹 + 聚类，自动识别对话人数并输出说话人时间段；附 ONNX 人脸/主动说话人检测组件，适合会议、客服、采访等多说话人场景。
- 任务类型 / 批次：说话人日志（Speaker Diarization） · 第 5 批 · 5 个文件 · 310.5 MiB
- 原始发源地（上游）：iic/speech_campplus_speaker-diarization_common（ModelScope 上游官方 / 镜像仓） — https://www.modelscope.cn/models/iic/speech_campplus_speaker-diarization_common
- 许可：Apache-2.0（可商用）
- 下载：`modelscope download --model PassByYou888/speech-campplus-speaker-diarization-common --local_dir ./models/speech-campplus-speaker-diarization-common`
- 单模型存档：https://www.modelscope.cn/models/PassByYou888/speech-campplus-speaker-diarization-common ｜ 模型仓 ARCHIVE.md ｜ 总档案 models/speech-campplus-speaker-diarization-common.md

## 相关链接

- 网站存档（可搜索、按任务与项目筛选）：https://zpascal.net/models.html
- ModelScope 总档案（数据集）：https://www.modelscope.cn/datasets/PassByYou888/z-model-library-archive
- ModelScope 组织主页：https://www.modelscope.cn/organization/PassByYou888
