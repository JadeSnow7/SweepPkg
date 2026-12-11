# 更新日志

## [0.2.0] - 2026-12-11

面向 AI 时代开发者的深度空间诊断、单次内存快照与未来 UI（依赖星图 / 语义分块磁盘图）数据底座升级（保持 JSON `schemaVersion: 2` 向后兼容）：

- 新增 `sweep-pkg graph`：导出完整依赖星图数据结构（节点、依赖/重复边、环境星团、凭真实路径验证的跨生态运行时供养关联 `clusterLinks`），并支持 `--diff <before> <after>` 离线标注快照变更态。
- 新增 `sweep-pkg memory`：跨平台单次内存状况快照（macOS `host_statistics64` + `sysctlbyname`，Linux `/proc/meminfo`，通用 `ps` Top N 进程排行）。
- 新增 `sweep-pkg worktrees`：纯只读（`GIT_OPTIONAL_LOCKS=0`）审计 Git 仓库与工作树，自动覆盖 T3 Code / Codex / Cursor 工作树目录，检查未追踪文件、未合并、未推送、`prunable` 失效记录、外接卷符号链接与 `.git` 体积。
- 新增 `sweep-pkg artifacts`：按项目特征文件识别 14 类编译产物与本地依赖，结合锁文件与闲置天数给出 `safe` / `caution` 白盒评级。
- 新增 `sweep-pkg caches`：声明式跨平台缓存注册表，覆盖包管理器缓存（Brew/npm/pnpm/Yarn/pip/uv/Cargo/SwiftPM/Xcode/Gradle/CocoaPods）与 AI Agent 缓存/历史数据/本地模型。
- 新增 `sweep-pkg disk [路径]`：基于显式栈 + POSIX `lstat` + inode 去重的语义磁盘分类树（8 大语义分类 + 小项折叠面积守恒），直接为未来 Treemap / Sunburst 图形界面供数。
- 新增 `sweep-pkg reclaim`：一站式聚合孤儿包、废弃工作树、编译产物与包/AI 缓存，自动排除嵌套重叠路径防止重复计数。
- 修复 `GemProvider` 对 Ruby 内置 `default:` 标准库路径的解析，消除 `doctor` 误报。
- 更新官方 Agent Skill [skills/sweep-pkg/SKILL.md](skills/sweep-pkg/SKILL.md) 覆盖全部 v0.2.0 能力。

## [0.1.1] - 2026-12-11

面向 AI Agent 调用效率与上下文控制的专项打磨（基于 Antigravity / Codex / Claude 三方盲测反馈，保持 JSON `schemaVersion: 2` 向后兼容）：

- 新增 `--only-env-path`：与 `--env-path` 联用时仅扫描显式指定的 Python / Node 环境，跳过宿主机其他环境自动发现，大幅缩减快照体积与耗时。
- 新增 `list --summary`：输出按适配器与环境汇总的包数量（`kind: "list_summary"`），查数量无需倒出全量包列表。
- 增强 `size [<包名>] --sort own|exclusive|closure`：支持按包名精准查询单包磁盘归因，并在 JSON 中补充 `query` 与 `sortBy` 字段。
- 新增 `snapshot save --json`：写完快照文件后向标准输出打印结构化保存摘要（`kind: "snapshot_saved"`）。
- `deps` JSON 新增 `directDependentCount` 与 `transitiveDependentCount`；`v1 vs v2` 比较产生的 `not_in_scope` 补充解释性 `detail`；在 `doctor` 与 `snapshot diff` 的 `--help` 中明确退出码语义。
- 新增官方 Agent Skill：[skills/sweep-pkg/SKILL.md](skills/sweep-pkg/SKILL.md)。

## [0.1.0] - 2026-12-11

- 只读扫描 7 个来源，覆盖 Homebrew Formula、Homebrew Cask、npm、pip、RubyGems、Cargo 和 uv Tools。
- 自动发现多个 Python 和 Node.js 环境，为每个安装实例提供稳定的 `instanceId`。
- 输出 v2 JSON，支持保存和比较快照，并兼容 v1 快照对比。
- 查看依赖图和移除影响，查找重复安装，检查失效路径并分析磁盘占用。
- 交互式终端自动着色，支持 `--no-color` 禁用着色，以及 `--strict` 用退出码报告失败或不完整的扫描。
- 提供 zsh、bash、fish 补全，支持通过 Homebrew Tap 分发 macOS arm64 和 Linux x86_64 预编译包。
