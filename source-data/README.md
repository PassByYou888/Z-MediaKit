# source-data — 可复现导出的原始配置数据

本目录不是运行库的一部分，而是记录 `Z-MediaKit` 仓库如何从母体导出、如何把
`Z.MediaKit.*` 改名为 `MediaKit.*` 的原始数据，方便审计与重放。

## 文件

- **`codebuilder/Z-MediaKit.code_cfg`** — CodeBuilder 导出配置（11 条规则，编译并导出 `src/`、`dep/`、`demo/`）
- **`pascal-unit-rewriter/job.json`** — Pascal Unit Rewrite 任务单（19 条 Unit 规则：14 条既有 `Z.MediaKit.*.pas` → `MediaKit.*.pas`，另 5 条记录 `Z.MediaKit.GIF.*` → `MediaKit.GIF.*` 的命名映射；GIF 单元实际以 Z-GIF 独立项目的 `GIF.*` 为源并入）
- **`pascal-unit-rewriter/Z-MediaKit.OX2`** — 任务单生成的编辑原版模型
- **`pascal-unit-rewriter/Z-MediaKit_Model.OX2`** — 供 `PRP.exe -M:` 使用的转换执行模型

## 配置中的绝对路径说明

`Z-MediaKit.code_cfg` 与 `job.json` 按设计保留了导出当时的原生绝对路径（母体盘符、输出目录、
工具临时目录），**因此不能直接原样重跑**。它们的作用是留下审计证据：每一条来源规则、过滤列表、
排除规则与改名规则都可逐项核对。

## 正确复现顺序（在新的机器上）

1. 把 cfg 里的 `Directory`、`Output_Path` 与 `job.json` 里的 `source_dir`、`workspace_output`、
   `model_output`、各 `source` 改到当前机器实际路径；
2. 依次执行 `SourceCodeBuilderTool.exe --config <cfg> --check-config`、
   `SourceCodeBuilderTool.exe <cfg> <out_dir> --dry-run`、
   `SourceCodeBuilderTool.exe <cfg> <out_dir> --log <build.log>`，确认 `errors=0`、
   `directives bad=0`、`RESULT: SUCCESS`；
3. 在导出目录写入 `demo/pmmake.pms`，先做改名前基线编译（3/3）；
4. 用 `PascalRewriteModelCli.exe validate/build --spec job.json` 重新生成 OX2，再用
   `PRP.exe -M:<..._Model.OX2> -D:<repo>` 改名；
5. 改名后再次 `pmmake demo\pmmake.pms --build --mode=Release` 并跑三台 demo 的 `-smoke`。

## 备注

- 本轮导出日志摘要：`rules used 11, files selected 467, files copied 192, files excluded 3,
  files patched 274, directives ok 274, directives bad 0, errors 0, RESULT: SUCCESS`。
- `dep/` 的 492 个文件是依赖闭包快照（含 FFmpeg 9.0.2 绑定、LCL OpenGL 与 FMX 绘制接口），不从母体自动升级；母体变化后须重算闭包并重新审计许可。