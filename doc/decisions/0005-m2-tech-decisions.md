# ADR 0005：M2 阶段技术选型（分析命令、依赖采集、磁盘口径与纯内存依赖图）

- 状态：已确认
- 日期：2026-12-10

## 背景

启动 M2（依赖关系、重复安装、失效路径与磁盘占用分析）前，需要确定 4 项影响 CLI 接口、JSON 契约、磁盘口径与扫描库架构的重大决定（D10–D13）。

## 决定

1. **D10 CLI 新增命令结构**：
   - 采用 4 个平级分析子命令：`sweep-pkg deps`、`sweep-pkg duplicates`、`sweep-pkg doctor`、`sweep-pkg size`。
   - 贴近开发者对 `brew deps` / `brew doctor` 的使用直觉，也便于 AI Agent 按意图直接调用。
2. **D11 JSON 版本与 `snapshot save` 依赖采集时机**：
   - 保持 `schemaVersion: 2` 不变，仅在 `PackageRecord` 中追加可选字段 `dependencies: [String]?`，在 `DiffDocument` 中追加可选字段 `dependencyChanges: [DependencyChange]?`（符合 [json-output.md](../spec/json-output.md)“加可选字段不升版本”的约定）。
   - `snapshot save` 默认自动采集轻量依赖元数据（不默认统计磁盘占用），同时提供 `--no-deps` 选项按需跳过。
3. **D12 磁盘占用统计口径**：
   - 采用跨平台 POSIX `lstat`（不跟随符号链接）+ `(st_dev, st_ino)` 硬链接去重 + 磁盘实际分配字节（`Int64(st_blocks) * 512`），与系统 `du` 口径对齐。
   - 结合内存依赖图区分 `ownBytes`（自身占用）、`exclusiveBytes`（独占占用）、`sharedBytes`（共享依赖占用）和 `closureBytes`（依赖闭包总占用），全局总计按物理文件去重不重复计数。
4. **D13 依赖图存储与生态边界**：
   - 纯内存计算，不引入 SQLite 或 `GraphStore`，`SweepPkgCore` 继续保持零外部依赖。
   - 依赖关系覆盖 4 个生态：**Homebrew Formula**（`brew info --json=v2 --installed`）、**pip**（`.dist-info/METADATA`）、**npm**（`<installPath>/package.json`）、**RubyGems**（`gem dependency --local`）。`homebrew_cask`、`cargo`、`uv_tool` 无跨包运行期依赖图，明确标记为空。
   - 磁盘占用覆盖全部 **7 个生态**（`pip` 优先读 `.dist-info/RECORD` 逐文件精确统计，`cargo` 读 `$CARGO_HOME/.crates2.json` 统计对应二进制）。

## 考虑过的其他方案

| 编号 | 备选方案 | 为什么不选 |
| --- | --- | --- |
| D10 | 全部收在 `sweep-pkg analyze <subcmd>` 下 | 顶层命令仅 9 个，不需要多一层嵌套 |
| D11 | `snapshot save` 默认不采依赖，需 `--with-deps` | 不加参数时 `snapshot diff` 拿不到依赖变化，不利于 M4 Atomium 无缝集成 |
| D12 | 使用逻辑字节 `st_size` | 在 APFS / 稀疏文件上与 `du` 偏差大，不符合实机磁盘空间直觉 |
| D13 | 引入 SwiftSweep 的 `GraphStore`（SQLite） | 引入数据库依赖与持久化迁移成本，当前单次只读命令行分析不需要落盘图数据库 |

## 影响

- 新增 [analysis.md](../spec/analysis.md) 规格文档，并更新 `cli.md`、`json-output.md`、`snapshot-diff.md`、`architecture.md`。
- 既有 M0（v1）与 M1（v2 无依赖字段）快照保持 100% 兼容。
