# SweepPkg 文档

SweepPkg 是对 [SwiftSweep](https://github.com/JadeSnow7/SwiftSweep) 的一次重启。首版交付只读命令行工具 `sweep-pkg`，回答"这台机器装了哪些包、来自哪个包管理器、两次扫描之间变了什么"。开发者看文本输出，AI Agent 读 JSON 输出。

## 先读哪几份

1. [roadmap.md](roadmap.md)：分几个阶段，现在做到哪一步，还有哪些事没定。
2. [architecture.md](architecture.md)：代码分成哪几个模块，从 SwiftSweep 搬了什么。
3. [spec/](spec/)：每个功能具体怎么表现。写代码前以这里为准。

## 文档清单

| 文档 | 用途 | 状态 |
| --- | --- | --- |
| [roadmap.md](roadmap.md) | 路标图：M0–M4 的目标、交付物、完成标准，待确认事项 | 已确认 |
| [architecture.md](architecture.md) | 模块划分、依赖规则、从 SwiftSweep 提取的对照表 | 已实现 |
| [spec/cli.md](spec/cli.md) | 命令、参数、输出位置、退出码、着色与补全 | 已实现（M3） |
| [spec/json-output.md](spec/json-output.md) | 所有 `--json` 输出和快照文件的结构（v2 + v1 兼容） | 已实现（M2） |
| [spec/snapshot-diff.md](spec/snapshot-diff.md) | 快照比较规则：多环境比较、依赖变化、v1 兼容 | 已实现（M2） |
| [spec/providers.md](spec/providers.md) | 扫描适配器协议、7 个适配器、多环境发现与工具查找规则 | 已实现（M1） |
| [spec/analysis.md](spec/analysis.md) | M2 分析规格：依赖图、重复安装、失效路径、磁盘占用 | 已实现（M2） |
| [spec/v0.2.0.md](spec/v0.2.0.md) | v0.2.0 规格：星图、内存快照、Worktree、编译产物、缓存、语义磁盘树、可回收体检 | 已实现（v0.2.0） |
| [spec/v0.3.0.md](spec/v0.3.0.md) | v0.3.0 规格：环境登记簿、链接诊断与重链接、重复包治理、`ops` 受控写操作、跨生态清单复现 | 已实现（v0.3.0） |
| [acceptance/m0.md](acceptance/m0.md) | M0 真机验收记录 | 已完成 |
| [acceptance/m1.md](acceptance/m1.md) | M1 真机与双平台 CI 验收记录 | 已完成 |
| [acceptance/m2.md](acceptance/m2.md) | M2 真机与双平台 CI 验收记录 | 已完成 |
| [acceptance/m3.md](acceptance/m3.md) | M3 体验打磨与 `v0.1.0` 发布验收记录 | 已完成 |
| [acceptance/v0.2.0.md](acceptance/v0.2.0.md) | v0.2.0 真机与双平台 CI 验收记录 | 已完成 |
| [acceptance/v0.3.0.md](acceptance/v0.3.0.md) | v0.3.0 真机与双平台验收记录 | 已完成 |
| [acceptance/agent-eval.md](acceptance/agent-eval.md) | 多 Agent（Antigravity / Codex / Claude）零提示盲测报告 | 已完成 |
| [decisions/](decisions/) | ADR（Architecture Decision Record，架构决策记录），每个重大决定一份 | — |
| [notes/](notes/) | 讨论纪要存档 | — |

## 文档约定

- **状态标记**：`草案`（还在讨论）→ `已确认`（用户确认过）→ `已实现`（代码已按此实现并通过测试）。状态写在每份文档开头。
- **规格先于代码**：要改变程序行为时，先改 `spec/`，再改代码。代码和规格不一致时，视为缺陷，二选一修正。
- **ADR**：编号从 `0001` 递增，文件名 `编号-简短英文名.md`。旧 ADR 不删除；被新决定取代时，在旧文件开头标"已被 00xx 取代"。
- **纪要**：放在 `notes/`，文件名以日期开头。存档后不再修改，新的结论写进路标图、规格或 ADR。
- **图**：一律用 mermaid。
- **术语**：专业词第一次出现时在括号里加简短解释。
