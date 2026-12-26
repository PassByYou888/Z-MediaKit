# source-data — original export configuration

This folder is not part of the runtime library. It records how `Z-MediaKit` was exported from the
mother tree and how the `Z.MediaKit.*` namespace was renamed to `MediaKit.*`, so the export can be
audited and replayed.

## Files

- **`codebuilder/Z-MediaKit.code_cfg`** — CodeBuilder export configuration (11 rules producing `src/`, `dep/`, `demo/`)
- **`pascal-unit-rewriter/job.json`** — Pascal Unit Rewrite job (19 Unit rules: the 14 original `Z.MediaKit.*.pas` → `MediaKit.*.pas` renames plus 5 records mapping `Z.MediaKit.GIF.*` → `MediaKit.GIF.*`; the GIF units were actually merged from the standalone Z-GIF project's `GIF.*` sources)
- **`pascal-unit-rewriter/Z-MediaKit.OX2`** — Authoring workspace model produced from the job
- **`pascal-unit-rewriter/Z-MediaKit_Model.OX2`** — Execution model passed to `PRP.exe -M:`

## Absolute paths in the configuration

`Z-MediaKit.code_cfg` and `job.json` intentionally keep the native absolute paths used at export time
(mother drive, output folder, tool temp folder), so they cannot be re-run unchanged. They serve as an
audit record: every source rule, filter list, exclusion and rename rule can be checked item by item.

## How to replay on another machine

1. Repoint `Directory`, `Output_Path`, `source_dir`, `workspace_output`, `model_output` and each
   `source` entry to paths that exist on the new machine.
2. Run `SourceCodeBuilderTool.exe --config <cfg> --check-config`,
   `SourceCodeBuilderTool.exe <cfg> <out_dir> --dry-run`, then
   `SourceCodeBuilderTool.exe <cfg> <out_dir> --log <build.log>` and confirm `errors=0`,
   `directives bad=0`, `RESULT: SUCCESS`.
3. Write `demo/pmmake.pms` in the exported tree and run a pre-rename baseline build (3/3).
4. Regenerate the OX2 models with `PascalRewriteModelCli.exe validate/build --spec job.json`, then run
   `PRP.exe -M:<..._Model.OX2> -D:<repo>` to apply the rename.
5. Run `pmmake demo\pmmake.pms --build --mode=Release` again and run `-smoke` on the three demos.

## Notes

- Export summary for this round: `rules used 11, files selected 467, files copied 192, files
  excluded 3, files patched 274, directives ok 274, directives bad 0, errors 0, RESULT: SUCCESS`.
- The 492 files in `dep/` are a dependency-closure snapshot (including the FFmpeg 9.0.2 binding, LCL OpenGL interface and FMX draw interfaces); they are not upgraded automatically from
  the mother tree. Recompute the closure and re-audit licensing when the mother tree changes.