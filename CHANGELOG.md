# 更新日志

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
