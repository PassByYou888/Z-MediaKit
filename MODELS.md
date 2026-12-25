# Z-MediaKit 可用大模型（ModelScope PassByYou888）

> 仓库：https://github.com/PassByYou888/Z-MediaKit ｜ 更新：2026-12-25 ｜ 适用模型：2 个
>
> 本文件由 Z 系通用大模型库存档同一数据源（zmodels.json）生成。网站存档：https://zpascal.net/models.html ｜ ModelScope 总档案：https://www.modelscope.cn/datasets/PassByYou888/z-model-library-archive

## 怎么用这份清单

- 本项目需要的大模型全部由 PassByYou888 托管在 ModelScope；下面逐个写明「在本项目中的作用」「原始发源地（上游）」「许可」与「下载命令」。
- 每个模型仓根目录的 ARCHIVE.md 是同一份单模型存档；总档案数据集为 PassByYou888/z-model-library-archive。
- 模型是可选后端 / 候选能力，本项目代码不强制绑定某一个模型；默认与候选口径见各条作用说明。

## 模型快速索引

- `frcrn-ans-cirm-16k` — 语音增强（55.3 MiB）
- `zipformer-audio-tagging` — 音频事件识别（65.2 MiB）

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

## 相关链接

- 网站存档（可搜索、按任务与项目筛选）：https://zpascal.net/models.html
- ModelScope 总档案（数据集）：https://www.modelscope.cn/datasets/PassByYou888/z-model-library-archive
- ModelScope 组织主页：https://www.modelscope.cn/organization/PassByYou888
